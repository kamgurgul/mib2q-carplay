/* SPDX-License-Identifier: GPL-3.0-or-later
 * One simulated 16 ms device period per 768 accepted stereo frames. The caller
 * serializes access. No device I/O, allocation, or dependence on packet size.
 */
#ifndef AA_PLAYOUT_H
#define AA_PLAYOUT_H

#include <stdint.h>
#include <string.h>
#include "../hook/audio/stereo_upmix.h"

enum {
    AA_FRAMES = 768,
    /* GAL submits 2048 frames at a time. Allow a complete write between the end of
     * an input period and the first frame of its output: (4 - 1) * 768 >= 2048. */
    AA_LEAD = 4,
    AA_DELAY = AA_LEAD * AA_FRAMES + SPA_SCENE_LATENCY_FRAMES,
    AA_SAMPLES = AA_FRAMES * SPA_STEREO_UPMIX_MAX_OUTPUT_CHANNELS
};

struct aa_slot {
    unsigned sequence;
    uint64_t ready_us;
    int32_t pcm[AA_SAMPLES];
};

struct aa_playout {
    struct aa_slot slots[AA_LEAD + 1];
    unsigned stream, sequence, pos, filled;
    uint64_t deadline_us;
    int16_t input[AA_FRAMES * 2];
    int16_t dry[AA_DELAY * 2];
    unsigned ready, fallback, stale;
};

/* A generation change invalidates partial input, delayed stereo, and in-flight DSP. */
static inline void aa_playout_reset(struct aa_playout *q, unsigned stream) {
    q->stream = stream;
    q->sequence = q->pos = q->filled = 0;
    for (unsigned i = 0; i < AA_LEAD + 1; ++i) q->slots[i].sequence = 0;
    memset(q->dry, 0, sizeof(q->dry));
}

static inline void aa_playout_publish(struct aa_playout *q, unsigned stream, unsigned sequence, const int32_t *pcm,
                                      unsigned channels, uint64_t ready_us) {
    if (stream != q->stream || !sequence || sequence > q->sequence || q->sequence - sequence >= AA_LEAD) {
        q->stale++;
        return;
    }
    struct aa_slot *slot = &q->slots[sequence % (AA_LEAD + 1)];
    memcpy(slot->pcm, pcm, AA_FRAMES * channels * sizeof(*pcm));
    slot->ready_us = ready_us;
    slot->sequence = sequence;
}

/* Return the output for this tick and advance the dry delay even on wet ticks.
 * A late DSP block can never shift the timeline or replace a later block. */
static inline const int32_t *aa_playout_tick(struct aa_playout *q, unsigned channels) {
    unsigned want = ++q->sequence > AA_LEAD ? q->sequence - AA_LEAD : 0;
    struct aa_slot *slot = &q->slots[want % (AA_LEAD + 1)];
    int wet = want && slot->sequence == want && slot->ready_us && slot->ready_us <= q->deadline_us;
    if (want && !wet && slot->sequence == want) q->stale++;
    if (wet)
        q->ready++;
    else {
        if (want) q->fallback++;
        memset(slot->pcm, 0, AA_FRAMES * channels * sizeof(int32_t));
    }
    for (unsigned i = 0; i < AA_FRAMES; ++i) {
        int16_t *d = q->dry + q->pos * 2;
        if (!wet) {
            slot->pcm[i * channels] = (int32_t)d[0] * 65536;
            slot->pcm[i * channels + 1] = (int32_t)d[1] * 65536;
        }
        d[0] = q->input[2 * i];
        d[1] = q->input[2 * i + 1];
        if (++q->pos == AA_DELAY) q->pos = 0;
    }
    slot->sequence = 0;
    return slot->pcm;
}
#endif
