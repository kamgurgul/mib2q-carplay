/* SPDX-License-Identifier: GPL-3.0-or-later
 * Emulator test only. Exercise a stock stereo client on both sides of the
 * multichannel trial. No hardware installation, routing or focus requests.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/asoundlib.h>
#ifdef __QNXNTO__
#include <devctl.h>
#endif

enum { FRAMES = 768, RATE = 48000, PLAY = SND_PCM_CHANNEL_PLAYBACK };
#define GAL_NAME "mpl6_gal_ent"

#include "../../aa_hook/aa_gal.h"

static int metadata(snd_pcm_t *pcm, unsigned channels) {
    struct gal_sad want = {0}, got = {0};
    int fd = snd_pcm_file_descriptor(pcm, PLAY);
    if (fd < 0 || devctl(fd, 0x4018fa00, &want, sizeof(want), NULL)) return 0;
    gal_set_pcm(&want, channels);
    if (devctl(fd, (int)0x8018fa01u, &want, sizeof(want), NULL) || devctl(fd, 0x4018fa00, &got, sizeof(got), NULL))
        return 0;
    printf("GAL SAD mask=%#x width=%u bitrate=%u\n", got.asad, got.width, (unsigned)got.bitrate);
    return gal_sad_equal(&got, &want);
}

/* A low-amplitude bipolar marker in one slot at a time, surrounded by zeros.
 * Eight periods per slot, with zero DC and valid left-aligned 24-bit values. */
static int markers(snd_pcm_t *pcm, int channels) {
    static int32_t wide[FRAMES * 8];
    static int16_t stereo[FRAMES * 2];
    int period, i;
    size_t bytes = channels == 2 ? sizeof(stereo) : FRAMES * channels * sizeof(int32_t);
    for (period = 0; period < channels * 8; period++) {
        int ch = period / 8;
        memset(stereo, 0, sizeof(stereo));
        memset(wide, 0, sizeof(wide));
        if (period % 8 < 4) {
            for (i = 0; i < FRAMES; i++) {
                int sample = (i % 96 < 48) ? 128 : -128;
                if (channels == 2)
                    stereo[i * channels + ch] = (int16_t)sample;
                else
                    wide[i * channels + ch] = sample * 65536;
            }
        }
        const void *buf = channels == 2 ? (const void *)stereo : (const void *)wide;
        if (snd_pcm_plugin_write(pcm, buf, bytes) != (ssize_t)bytes) return 0;
    }
    return 1;
}

static int trial(int device_channels, int client_channels) {
    snd_pcm_t *pcm = NULL;
    snd_pcm_info_t info = {0};
    snd_pcm_channel_info_t caps = {0};
    snd_pcm_channel_params_t p = {0};
    snd_pcm_channel_setup_t s = {0};
    int ok = 0;
    int expected_format = client_channels == 2 ? SND_PCM_SFMT_S16_LE : SND_PCM_SFMT_S32_LE;
    int bytes = FRAMES * client_channels * (client_channels == 2 ? 2 : 4);
    const char *stage = "open";
    if (snd_pcm_open(&pcm, 0, 4, SND_PCM_OPEN_PLAYBACK) || !pcm) goto done;
    stage = "device";
    if (snd_pcm_info(pcm, &info) || memcmp(info.name, GAL_NAME, sizeof(GAL_NAME))) goto done;
    snd_pcm_plugin_set_disable(pcm, PLUGIN_DISABLE_MMAP);
    stage = "caps";
    caps.channel = PLAY;
    if (snd_pcm_channel_info(pcm, &caps)) goto done;
    printf("GAL caps voices=%d..%d rate=%d..%d frag=%d..%d formats=%#x\n", caps.min_voices, caps.max_voices,
           caps.min_rate, caps.max_rate, caps.min_fragment_size, caps.max_fragment_size, (unsigned)caps.formats);
    stage = gal_caps_issue(&caps, device_channels);
    if (stage) goto done;
    stage = "params";
    p.channel = PLAY;
    p.mode = SND_PCM_MODE_BLOCK;
    p.start_mode = SND_PCM_START_FULL;
    p.stop_mode = SND_PCM_STOP_STOP;
    p.format.interleave = 1;
    p.format.format = expected_format;
    p.format.rate = RATE;
    p.format.voices = client_channels;
    p.buf.block.frag_size = bytes;
    p.buf.block.frags_min = 1;
    p.buf.block.frags_max = 8;
    if (snd_pcm_plugin_params(pcm, &p)) goto done;
    stage = "metadata";
    if (!metadata(pcm, client_channels)) goto done;
    stage = "prepare";
    if (snd_pcm_plugin_prepare(pcm, PLAY)) goto done;
    stage = "readback";
    s.channel = PLAY;
    if (snd_pcm_plugin_setup(pcm, &s) || s.mode != SND_PCM_MODE_BLOCK || s.format.rate != RATE ||
        s.format.format != expected_format || s.format.voices != client_channels || s.format.interleave != 1 ||
        s.buf.block.frag_size != bytes)
        goto done;
    stage = "markers";
    ok = markers(pcm, client_channels);
done:
    if (pcm) {
        if (ok && snd_pcm_plugin_playback_drain(pcm)) {
            ok = 0;
            stage = "drain";
        }
        if (snd_pcm_close(pcm)) {
            ok = 0;
            stage = "close";
        }
    }
    printf("GAL client=%d device=%d %s\n", client_channels, device_channels, ok ? "drained" : stage);
    return ok;
}

int main(int argc, char **argv) {
    if (argc != 2 || (strcmp(argv[1], "6") && strcmp(argv[1], "8"))) return 2;
    int channels = argv[1][0] - '0';
    int before = trial(channels, 2);
    int wide = trial(channels, channels);
    int after = trial(channels, 2);
    printf("GAL bench stereo_before=%d wide=%d stereo_after=%d\n", before, wide, after);
    return before && wide && after ? 0 : 1;
}
