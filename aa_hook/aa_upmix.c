/* SPDX-License-Identifier: GPL-3.0-or-later
 * Android Auto SCENE trial. Copy a bounded amount of stereo PCM from packets or QSA writes, render on a
 * separate thread and measure the output. The stock GAL renderer is still the only writer.
 */
#include "aa_upmix.h"
#include "aa_hook.h"
#ifdef AA_ROUTE_LAB
#include "aa_route.h"
#include "aa_playout.h"
#endif
#include "../hook/audio/stereo_upmix.h"
#include <stdio.h>
#include <string.h>
#include <time.h>

enum { PACKET_FRAMES = 2048, PERIOD = 768, QUEUE_SIZE = 4, CHANNEL_MAX = 8 };
#ifdef AA_ROUTE_LAB
static struct aa_playout playout;
typedef char period_matches_playout[PERIOD == (int)AA_FRAMES ? 1 : -1];
#endif
struct packet {
    unsigned stream, frames, drops, sequence;
    int16_t samples[PACKET_FRAMES * 2];
};

static pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t available = PTHREAD_COND_INITIALIZER;
static pthread_t worker;
static struct packet queue[QUEUE_SIZE];
static unsigned head, queued, drops;
static int running, closing, summary_pending;

struct renderer {
    struct spa_stereo_upmix scene;
    int16_t input[PERIOD * 2];
    int32_t output[PERIOD * CHANNEL_MAX];
    unsigned channels, stream, filled, periods, resets, late, peak[CHANNEL_MAX];
    uint64_t worst_us;
};
/* Keep the FFT state and scratch buffers off the QNX thread stack. */
static struct renderer render;
static struct scene_mask_weights weights SMASK_ALIGN16;

static uint64_t now_us(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) return 0;
    return (uint64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

static int init_scene(const char *path, unsigned channels) {
    struct spa_stereo_upmix_config config;
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    int ok = fread(&weights, 1, sizeof(weights), f) == sizeof(weights) && fgetc(f) == EOF && !ferror(f);
    fclose(f);
    if (!ok) return 0;
    memset(&render, 0, sizeof(render));
    render.channels = channels;
    spa_stereo_upmix_default_config(&config);
    config.backend = SPA_STEREO_UPMIX_SCENE;
    config.level = SPA_UPMIX_LEVEL_NATURAL;
    spa_stereo_upmix_config_set_vehicle_scene(&config);
    spa_stereo_upmix_config_set_profile(&config,
                                        channels == 8 ? SPA_UPMIX_PROFILE_CLEAR_512 : SPA_UPMIX_PROFILE_STOCK_51);
    spa_stereo_upmix_config_set_output_channels(&config, channels);
    spa_stereo_upmix_config_set_lfe(&config, 1);
    spa_stereo_upmix_config_set_scene_mask_blob(&config, &weights, sizeof(weights));
    return config.scene_mask_blob && spa_stereo_upmix_init(&render.scene, &config) == SPA_STEREO_UPMIX_OK;
}

#ifdef AA_OUTPUT_LAB
#define RENDER_MODE "output"
#else
#define RENDER_MODE "shadow"
#endif

static void report(unsigned lost) {
#ifdef AA_ROUTE_LAB
    aa_route_report();
#ifndef AA_OUTPUT_LAB
    pthread_mutex_lock(&mutex);
    unsigned ready = playout.ready, fallback = playout.fallback, stale = playout.stale, pending = playout.filled;
    pthread_mutex_unlock(&mutex);
    aa_log("audio.playout shadow delay_frames=%u ready=%u fallback=%u stale=%u pending=%u lead_periods=%u", AA_DELAY,
           ready, fallback, stale, pending, AA_LEAD);
#endif
#endif
    const unsigned *p = render.peak;
    aa_log("audio.upmix " RENDER_MODE " channels=%u periods=%u pending=%u drops=%u resets=%u late=%u worst_us=%llu "
           "peak_q31=%u,%u,%u,%u,%u,%u,%u,%u",
           render.channels, render.periods, render.filled, lost, render.resets, render.late,
           (unsigned long long)render.worst_us, p[0], p[1], p[2], p[3], p[4], p[5], p[6], p[7]);
}

/* The measured 8192-byte packets span 2 2/3 device periods. Carry the remainder across
 * packets, but never across a restart, seek or missing packet. */
static int consume(const struct packet *packet, unsigned last_drops) {
    if (render.stream && (packet->stream != render.stream || packet->drops != last_drops)) {
        render.filled = 0;
        render.resets++;
        if (spa_stereo_upmix_reset(&render.scene) != SPA_STEREO_UPMIX_OK) return 0;
    }
    render.stream = packet->stream;
    for (unsigned pos = 0; pos < packet->frames;) {
        unsigned n = PERIOD - render.filled;
        if (n > packet->frames - pos) n = packet->frames - pos;
        memcpy(render.input + 2 * render.filled, packet->samples + 2 * pos, n * 2 * sizeof(int16_t));
        pos += n;
        render.filled += n;
        if (render.filled < PERIOD) continue;
        render.filled = 0;
        uint64_t start = now_us();
        if (spa_stereo_upmix_process_s16_to_s32(&render.scene, render.input, PERIOD, render.output, PERIOD) !=
            SPA_STEREO_UPMIX_OK)
            return 0;
        uint64_t end = now_us();
        if (!start || end < start) return 0;
        if (end - start > render.worst_us) render.worst_us = end - start;
        if (end - start > 16000) render.late++;
        for (unsigned i = 0; i < PERIOD * render.channels; i++) {
            int32_t v = render.output[i];
            unsigned magnitude = v < 0 ? (unsigned)-(int64_t)v : (unsigned)v;
            unsigned ch = i % render.channels;
            if (magnitude > render.peak[ch]) render.peak[ch] = magnitude;
        }
#ifdef AA_ROUTE_LAB
        pthread_mutex_lock(&mutex);
        aa_playout_publish(&playout, packet->stream, packet->sequence, render.output, render.channels, now_us());
        pthread_mutex_unlock(&mutex);
#endif
        render.periods++;
        if (render.periods == 8 || render.periods % 512 == 0) report(packet->drops);
    }
    return 1;
}

static void *run(void *unused) {
    unsigned last_drops = 0;
    (void)unused;
    for (;;) {
        struct packet packet;
        pthread_mutex_lock(&mutex);
        while (!queued && !closing && !summary_pending) pthread_cond_wait(&available, &mutex);
        if (summary_pending && !queued) {
            summary_pending = 0;
            pthread_mutex_unlock(&mutex);
            report(__atomic_load_n(&drops, __ATOMIC_RELAXED));
            continue;
        }
        if (!queued) {
            pthread_mutex_unlock(&mutex);
            break;
        }
        packet = queue[head];
        head = (head + 1) % QUEUE_SIZE;
        queued--;
        pthread_mutex_unlock(&mutex);
        if (!consume(&packet, last_drops)) {
#ifdef AA_ROUTE_LAB
            aa_route_enable(0);
#endif
            aa_log("audio.upmix disabled reason=render");
            return NULL;
        }
        last_drops = packet.drops;
    }
    return NULL;
}

void aa_upmix_start(const char *model, unsigned channels) {
    pthread_attr_t attr;
    if (running) return;
    if ((channels != 6 && channels != 8) || !model || !init_scene(model, channels)) {
        aa_log("audio.upmix disabled reason=config");
        return;
    }
#ifdef AA_ROUTE_LAB
    if (spa_stereo_upmix_scene_latency_frames(&render.scene.config) != SPA_SCENE_LATENCY_FRAMES) {
        aa_log("audio.upmix disabled reason=latency");
        return;
    }
    memset(&playout, 0, sizeof(playout));
#endif
    head = queued = drops = closing = summary_pending = 0;
    if (pthread_attr_init(&attr)) return;
    if (!pthread_attr_setstacksize(&attr, 256 * 1024) && !pthread_create(&worker, &attr, run, NULL)) running = 1;
    pthread_attr_destroy(&attr);
#ifdef AA_ROUTE_LAB
    if (running) aa_route_enable(1);
#endif
    aa_log("audio.upmix %s channels=%u", running ? RENDER_MODE : "disabled reason=worker", channels);
}

#ifdef AA_ROUTE_LAB
void aa_upmix_route_summary(void) {
    if (pthread_mutex_trylock(&mutex)) return;
    summary_pending = 1;
    pthread_cond_signal(&available);
    pthread_mutex_unlock(&mutex);
}

#ifdef AA_OUTPUT_LAB
/* Snapshot a period without keeping the worker locked over a QSA write. */
int aa_upmix_read(unsigned epoch, unsigned sequence, int32_t *pcm, uint64_t deadline_us) {
    if (pthread_mutex_trylock(&mutex)) return 0;
    const struct aa_slot *slot = &playout.slots[sequence % (AA_LEAD + 1)];
    int ready =
        playout.stream == epoch && slot->sequence == sequence && slot->ready_us && slot->ready_us <= deadline_us;
    if (ready) memcpy(pcm, slot->pcm, sizeof(slot->pcm));
    pthread_mutex_unlock(&mutex);
    return ready;
}
#endif

/* Only frames QSA actually consumed enter the timing trial. Do not retry a
 * short write here. GAL owns the remainder. Any gap forces a new epoch. */
int aa_upmix_accepted(unsigned epoch, const void *pcm, size_t bytes, uint64_t deadline_us) {
    if (!epoch || !pcm || !bytes || bytes % 4 || bytes > QUEUE_SIZE * PERIOD * 4 || pthread_mutex_trylock(&mutex)) {
        __atomic_add_fetch(&drops, 1u, __ATOMIC_RELAXED);
        return 0;
    }
    if (closing) {
        pthread_mutex_unlock(&mutex);
        return 0;
    }
    if (playout.stream != epoch) {
        head = queued = 0;
        aa_playout_reset(&playout, epoch);
    }
    if ((playout.filled + bytes / 4) / PERIOD > QUEUE_SIZE - queued) {
        __atomic_add_fetch(&drops, 1u, __ATOMIC_RELAXED);
        pthread_mutex_unlock(&mutex);
        return 0;
    }
    const unsigned char *src = pcm;
    while (bytes) {
        if (!playout.filled) playout.deadline_us = deadline_us;
        size_t n = (PERIOD - playout.filled) * 4;
        if (n > bytes) n = bytes;
        memcpy(playout.input + 2 * playout.filled, src, n);
        playout.filled += n / 4;
        src += n;
        bytes -= n;
        if (playout.filled == PERIOD) {
#ifdef AA_OUTPUT_LAB
            /* The writer already selected and submitted the output. */
            playout.sequence++;
#else
            /* Exercise the output buffer only. GAL has already written stereo. */
            (void)aa_playout_tick(&playout, render.channels);
#endif
            struct packet *slot = &queue[(head + queued) % QUEUE_SIZE];
            slot->stream = epoch;
            slot->sequence = playout.sequence;
            slot->frames = PERIOD;
            slot->drops = __atomic_load_n(&drops, __ATOMIC_RELAXED);
            memcpy(slot->samples, playout.input, sizeof(playout.input));
            queued++;
            playout.filled = 0;
            pthread_cond_signal(&available);
        }
    }
    pthread_mutex_unlock(&mutex);
    return 1;
}
#else
void aa_upmix_submit(unsigned stream, const unsigned char *pcm, unsigned bytes) {
    if (!running) return;
    if (!stream || !pcm || !bytes || bytes % 4 || bytes > sizeof(queue[0].samples) || pthread_mutex_trylock(&mutex)) {
        drops++;
        return;
    }
    if (queued == QUEUE_SIZE) {
        drops++;
    } else {
        struct packet *slot = &queue[(head + queued) % QUEUE_SIZE];
        slot->stream = stream;
        slot->frames = bytes / 4;
        slot->drops = drops;
        memcpy(slot->samples, pcm, bytes);
        queued++;
        pthread_cond_signal(&available);
    }
    pthread_mutex_unlock(&mutex);
}

#endif

void aa_upmix_finish(void) {
    if (!running) return;
#ifdef AA_ROUTE_LAB
    aa_route_enable(0);
#endif
    pthread_mutex_lock(&mutex);
    closing = 1;
    pthread_cond_signal(&available);
    pthread_mutex_unlock(&mutex);
    pthread_join(worker, NULL);
    running = 0;
    report(__atomic_load_n(&drops, __ATOMIC_RELAXED));
#ifdef AA_ROUTE_LAB
    memset(&playout, 0, sizeof(playout));
#endif
    memset(queue, 0, sizeof(queue));
    memset(&render, 0, sizeof(render));
}
