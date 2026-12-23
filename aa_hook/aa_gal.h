/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef AA_GAL_H
#define AA_GAL_H
#include <stddef.h>
#include <stdint.h>
#include <sys/asoundlib.h>

/* Same QNX PCM SAD wire layout used by CarPlay. Keep non-geometry fields. */
struct gal_sad {
    uint8_t media, asad, cgms, codec, width, pad[3];
    uint32_t rate;
    uint8_t bits, reserved[3];
    uint32_t bitrate, tail;
};
typedef char check_size[sizeof(struct gal_sad) == 24 ? 1 : -1];

static inline void gal_set_pcm(struct gal_sad *value, unsigned channels) {
    value->media = 0;
    value->codec = 1;
    value->asad = channels == 8 ? 0xff : channels == 6 ? 0xfc : 0xc0;
    value->rate = 48000;
    value->width = value->bits = channels == 2 ? 16 : 24;
    value->bitrate = 48000 * channels * value->bits;
}

static inline int gal_sad_equal(const struct gal_sad *a, const struct gal_sad *b) {
    return a->asad == b->asad && a->width == b->width && a->rate == b->rate && a->bitrate == b->bitrate &&
           a->bits == b->bits && a->media == b->media && a->codec == b->codec && a->cgms == b->cgms;
}

/* QSA reports inclusive hardware limits. The plugin may convert channels,
 * so a matching client setup alone cannot establish native support. */
static inline int gal_contains(int low, int high, int value) {
    return low > 0 && low <= value && value <= high;
}

static inline const char *gal_caps_issue(const snd_pcm_channel_info_t *caps, int channels) {
    if (!gal_contains(caps->min_voices, caps->max_voices, channels)) return "device_voices";
    if (!gal_contains(caps->min_rate, caps->max_rate, 48000)) return "device_rate";
    if (!(caps->formats & (1u << SND_PCM_SFMT_S32_LE))) return "device_format";
    if (!gal_contains(caps->min_fragment_size, caps->max_fragment_size, 768 * channels * 4)) return "device_fragment";
    return NULL;
}
#endif
