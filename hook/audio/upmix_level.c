/*
 * upmix_level.c — the MMI "CarPlay settings" audio controls, hook side.
 *
 * Java owns the settings (stock HMI persistence, java_patch com/luka/carplay/
 * connectivity/CarPlaySettingsUi.java) and replays sticky CMD_UPMIX [level, center, bass, seat, match, peak, bose]
 * and CMD_SPATIAL [u8 enable] over CarplayBus on every hook connect and on live
 * UI changes.  The scene instances pick spa_upmix_level up on their own thread
 * (audio_hook.c); this file never touches audio state.
 *
 * Copyright (c) 2026 LuKa (@LuKa_dev)
 */
#include "audio_hook.h"
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include "stereo_upmix.h"
#include "../framework/bus.h"
#include "../framework/logging.h"

DEFINE_LOG_MODULE(UPMIX);

static const char *const kLevelNames[SPA_UPMIX_LEVEL_COUNT] = {
    "off", "normal", "intense", "natural"
};

static void upmix_on_cmd(uint16_t type, uint8_t flags, const uint8_t *payload, uint32_t len, void *ctx)
{
    int level;
    unsigned tuning = SPA_TUNE_NEUTRAL;
    (void)type; (void)flags; (void)ctx;
    if ((len != 1u && len != 7u) || payload[0] >= SPA_UPMIX_LEVEL_COUNT ||
        (len == 7u && (payload[1] > 2 || payload[2] > 2 || payload[3] > 2 ||
                       payload[4] > 1 || payload[5] > 1 || payload[6] > 1))) {
        LOG_WARN(LOG_MODULE, "CMD_UPMIX rejected len=%u level=%u", (unsigned)len, len ? payload[0] : 0u);
        return;
    }
    if (len == 7u)
        tuning = payload[1] | (payload[2] << 2) | (payload[3] << 4) |
                 (payload[4] << 6) | (payload[5] << 7) | (payload[6] << 8);
    __atomic_store_n(&spa_tuning, tuning, __ATOMIC_RELEASE);
    level = (int)payload[0];
    __atomic_store_n(&spa_upmix_level, level, __ATOMIC_RELEASE);
    spa_settings_mark_received(1);
    LOG_WARN(LOG_MODULE, "upmix level %s (from CarplayBus)", kLevelNames[level]);
}

static void audio_format_to_bus(uint8_t fmt)
{
    bus_send(EVT_AUDIO_FORMAT, BUS_FLAG_STICKY | BUS_FLAG_BINARY, &fmt, 1u);
}

static void spatial_on_cmd(uint16_t type, uint8_t flags, const uint8_t *payload, uint32_t len, void *ctx)
{
    int enable;
    (void)type; (void)flags; (void)ctx;
    if (len < 1u || payload[0] > 1u) {
        LOG_WARN(LOG_MODULE, "CMD_SPATIAL rejected len=%u enable=%u", (unsigned)len, len ? payload[0] : 0u);
        return;
    }
    enable = payload[0] ? 1 : 0;
    __atomic_store_n(&spa_spatial_enable, enable, __ATOMIC_RELEASE);
    spa_settings_mark_received(2);
    LOG_WARN(LOG_MODULE, "spatial audio %s (from CarplayBus)",
             enable ? "on" : "off");
}

static void audio_cfg_on_cmd(uint16_t type, uint8_t flags, const uint8_t *payload, uint32_t len, void *ctx)
{
    int h20, h51;
    (void)type; (void)flags; (void)ctx;
    if (len < 2u || payload[0] > 1u || payload[1] > 1u) {
        LOG_WARN(LOG_MODULE, "CMD_AUDIO_CFG rejected len=%u", (unsigned)len);
        return;
    }
    h20 = payload[0] ? 1 : 0;
    h51 = payload[1] ? 1 : 0;
    __atomic_store_n(&spa_height_20, h20, __ATOMIC_RELEASE);
    __atomic_store_n(&spa_height_51, h51, __ATOMIC_RELEASE);
    spa_settings_mark_received(4);
    LOG_WARN(LOG_MODULE, "audio height cfg h20=%d h51=%d (from CarplayBus)",
             h20, h51);
}

/* Publish only on the bus timer, never from a decoder or QSA callback.
 * A quiet second changes the label to idle. No audio or track data leaves the DSP. */
#ifndef AUDIO_STATUS
#define AUDIO_STATUS "/tmp/carplay_audio.status"
#endif
void spa_audio_status_tick(void)
{
    static unsigned last;
    static char published[384];
    unsigned blocks = __atomic_load_n(&spa_diag_blocks, __ATOMIC_ACQUIRE);
    int quiet = last == blocks;
    unsigned route = __atomic_load_n(&spa_diag_route, __ATOMIC_RELAXED);
    unsigned level = __atomic_load_n(&spa_upmix_level, __ATOMIC_ACQUIRE);
    unsigned tune = __atomic_load_n(&spa_tuning, __ATOMIC_RELAXED);
    unsigned input = route & 15u, output = (route >> 4) & 15u;
    char text[sizeof(published)];
    int fd, n;
    last = blocks;
    n = snprintf(text, sizeof(text),
        "media=%s input=%s output=%uch rate=48000Hz\n"
        "upmix=%s guard_bypass=%u match=%u peak=%u\n"
        "center_step=%d bass_step=%d seat=%s spatial=%d height20=%d height51=%d\n"
        "buffered_rail_catches=%u peak_attacks=%u\n",
        quiet ? "idle (last route)" : (route & 256u) ? "buffered" : "realtime",
        input == 8 ? "5.1.2" : input == 6 ? "5.1" : input == 2 ? "2.0" : "-",
        output, kLevelNames[level], !!(route & 512u), !!(tune & SPA_TUNE_MATCH),
        !!(tune & SPA_TUNE_PEAK), (int)(tune & 3u) - 1, (int)((tune >> 2) & 3u) - 1,
        (tune & 16u) ? "left" : (tune & 32u) ? "right" : "all",
        __atomic_load_n(&spa_spatial_enable, __ATOMIC_ACQUIRE),
        __atomic_load_n(&spa_height_20, __ATOMIC_ACQUIRE),
        __atomic_load_n(&spa_height_51, __ATOMIC_ACQUIRE),
        __atomic_load_n(&spa_diag_over, __ATOMIC_RELAXED),
        __atomic_load_n(&spa_diag_limited, __ATOMIC_RELAXED));
    if (n <= 0 || (size_t)n >= sizeof(text)) return;
    if (!strcmp(text, published) && access(AUDIO_STATUS, F_OK) == 0) return;
    unlink(AUDIO_STATUS ".new");
    fd = open(AUDIO_STATUS ".new", O_CREAT | O_EXCL | O_WRONLY, 0644);
    if (fd < 0) return;
    int ok = write(fd, text, (size_t)n) == n;
    if (close(fd) == 0 && ok && rename(AUDIO_STATUS ".new", AUDIO_STATUS) == 0) {
        memcpy(published, text, (size_t)n + 1);
        return;
    }
    unlink(AUDIO_STATUS ".new");
}

static void upmix_init(void)
{
    bus_set_sticky(EVT_AUDIO_FORMAT, true);
    bus_set_policy(EVT_AUDIO_FORMAT, BUS_POLICY_LOSSY);
    bus_on(CMD_UPMIX, upmix_on_cmd, NULL);
    bus_on(CMD_SPATIAL, spatial_on_cmd, NULL);
    bus_on(CMD_AUDIO_CFG, audio_cfg_on_cmd, NULL);
    spa_audio_format_set_notifier(audio_format_to_bus);
    LOG_WARN(LOG_MODULE, "audio ctrl listeners registered (defaults: upmix=%s spatial=%d h20=%d h51=%d)%s",
             kLevelNames[spa_upmix_level],
             spa_spatial_enable,
             spa_height_20,
             spa_height_51,
             spa_audio_external_amp() ? "" : " -- inactive: no external amplifier");
}

static void upmix_shutdown(void)
{
    unlink(AUDIO_STATUS);
    spa_audio_format_set_notifier(NULL);
    bus_off(CMD_AUDIO_CFG);
    bus_off(CMD_UPMIX);
    bus_off(CMD_SPATIAL);
}

const hook_module_def_t upmix_level_module_def = {
    .name = "upmix_level",
    .priority = HOOK_PRIORITY_LOW,
    .on_init = upmix_init,
    .on_shutdown = upmix_shutdown,
};
