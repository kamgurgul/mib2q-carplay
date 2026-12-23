/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <assert.h>
#include <sys/types.h>
#include <sys/asoundlib.h>
typedef struct {
    char name[80];
} snd_pcm_info_t;
static int snd_pcm_open(snd_pcm_t **, int, int, int);
static int snd_pcm_info(snd_pcm_t *, snd_pcm_info_t *);
static void snd_pcm_plugin_set_disable(snd_pcm_t *, int);
static int snd_pcm_channel_info(snd_pcm_t *, snd_pcm_channel_info_t *);
static int snd_pcm_plugin_params(snd_pcm_t *, snd_pcm_channel_params_t *);
static int snd_pcm_file_descriptor(snd_pcm_t *, int);
static int devctl(int, int, void *, size_t, int *);
static int snd_pcm_plugin_prepare(snd_pcm_t *, int);
static int snd_pcm_plugin_setup(snd_pcm_t *, snd_pcm_channel_setup_t *);
static ssize_t snd_pcm_plugin_write(snd_pcm_t *, const void *, size_t);
static int snd_pcm_plugin_playback_drain(snd_pcm_t *);
static int snd_pcm_close(snd_pcm_t *);

#define main probe_main
#include "../tools/aa-lab/gal_probe.c"
#undef main

enum fault { OK, WRONG_DEVICE, STEREO_CAPS, BAD_SAD, BAD_FRAG, SHORT_WRITE, NO_DRAIN, RECOVERY_FAILURE };
static enum fault fault;
static int width, client, opens, closes, reads, periods, drained;
static snd_pcm_t device;
static snd_pcm_channel_params_t params;
static struct gal_sad sad;

static int snd_pcm_open(snd_pcm_t **p, int card, int index, int mode) {
    assert(opens == closes && card == 0 && index == 4 && mode == SND_PCM_OPEN_PLAYBACK);
    client = ++opens == 2 ? width : 2;
    reads = periods = 0;
    *p = &device;
    return 0;
}

static int snd_pcm_info(snd_pcm_t *p, snd_pcm_info_t *info) {
    assert(p == &device);
    strcpy(info->name, opens == 2 && fault == WRONG_DEVICE ? "mpl5_dio_ent" : "mpl6_gal_ent");
    return 0;
}

static void snd_pcm_plugin_set_disable(snd_pcm_t *p, int flags) {
    assert(p == &device && flags == PLUGIN_DISABLE_MMAP);
}

static int snd_pcm_channel_info(snd_pcm_t *p, snd_pcm_channel_info_t *info) {
    assert(p == &device && info->channel == PLAY);
    info->min_voices = width == 6 ? 2 : width;
    info->max_voices = opens == 2 && fault == STEREO_CAPS ? 2 : width;
    info->min_rate = info->max_rate = RATE;
    info->formats = 1u << SND_PCM_SFMT_S32_LE;
    info->min_fragment_size = info->min_voices * 3072;
    info->max_fragment_size = info->max_voices * 3072;
    return 0;
}

static int snd_pcm_plugin_params(snd_pcm_t *p, snd_pcm_channel_params_t *a) {
    assert(p == &device && a->channel == PLAY && a->mode == SND_PCM_MODE_BLOCK);
    assert(a->format.voices == client && a->format.rate == 48000 && a->format.interleave == 1);
    assert(a->format.format == (client == 2 ? SND_PCM_SFMT_S16_LE : SND_PCM_SFMT_S32_LE));
    assert(a->buf.block.frag_size == (client == 2 ? 3072 : client * 3072));
    params = *a;
    return opens == 3 && fault == RECOVERY_FAILURE ? -1 : 0;
}

static int snd_pcm_file_descriptor(snd_pcm_t *p, int channel) {
    assert(p == &device && channel == PLAY);
    return 7;
}

static int devctl(int fd, int cmd, void *data, size_t n, int *out) {
    assert(fd == 7 && n == 24 && !out);
    if (cmd == 0x4018fa00) {
        struct gal_sad *r = data;
        *r = sad;
        if (++reads == 2 && opens == 2 && fault == BAD_SAD) r->asad = 0xc0;
    } else {
        assert((unsigned)cmd == 0x8018fa01u && reads == 1);
        sad = *(struct gal_sad *)data;
        assert(sad.cgms == 3 && sad.tail == 42 && sad.reserved[2] == 9);
        assert(sad.media == 0 && sad.codec == 1 && sad.rate == 48000);
        assert(sad.asad == (client == 2 ? 0xc0 : client == 6 ? 0xfc : 0xff));
        assert(sad.width == (client == 2 ? 16 : 24) && sad.bits == sad.width);
        assert(sad.bitrate == 48000u * client * sad.bits);
    }
    return 0;
}

static int snd_pcm_plugin_prepare(snd_pcm_t *p, int channel) {
    assert(p == &device && channel == PLAY && reads == 2);
    return 0;
}

static int snd_pcm_plugin_setup(snd_pcm_t *p, snd_pcm_channel_setup_t *s) {
    assert(p == &device && s->channel == PLAY);
    s->mode = params.mode;
    s->format = params.format;
    s->buf.block = params.buf.block;
    if (opens == 2 && fault == BAD_FRAG) s->buf.block.frag_size = 3072;
    return 0;
}

static ssize_t snd_pcm_plugin_write(snd_pcm_t *p, const void *buf, size_t n) {
    assert(p == &device && n == (size_t)params.buf.block.frag_size);
    assert(opens != 2 || fault == OK || fault >= SHORT_WRITE);
    for (int i = 0; i < FRAMES * client; ++i) {
        int value = periods % 8 < 4 && i % client == periods / 8 ? (i / client % 96 < 48 ? 128 : -128) : 0;
        if (client == 2)
            assert(((const int16_t *)buf)[i] == value);
        else
            assert(((const int32_t *)buf)[i] == value * 65536);
    }
    periods++;
    return opens == 2 && fault == SHORT_WRITE ? n - 4 : n;
}

static int snd_pcm_plugin_playback_drain(snd_pcm_t *p) {
    assert(p == &device && periods == client * 8);
    if (opens == 2 && fault == NO_DRAIN) return -1;
    drained |= 1 << (opens - 1);
    return 0;
}

static int snd_pcm_close(snd_pcm_t *p) {
    assert(p == &device);
    closes++;
    return 0;
}

int main(void) {
    char *args[] = {"gal_probe", "7", NULL};
    assert(probe_main(2, args) == 2 && !opens);
    for (width = 6; width <= 8; width += 2) {
        args[1] = width == 6 ? "6" : "8";
        for (fault = OK; fault <= RECOVERY_FAILURE; ++fault) {
            opens = closes = drained = 0;
            sad = (struct gal_sad){.cgms = 3, .tail = 42, .reserved = {0, 0, 9}};
            assert(probe_main(2, args) == (fault == OK ? 0 : 1));
            assert(opens == 3 && closes == 3);
            assert(drained == (fault == OK ? 7 : fault == RECOVERY_FAILURE ? 3 : 5));
        }
    }
    return 0;
}
