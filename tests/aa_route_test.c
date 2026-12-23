/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <assert.h>
#include <dlfcn.h>
#include <errno.h>
#include <stdarg.h>
#include <stdio.h>
#include <sys/asoundlib.h>
#include "../aa_hook/aa_audio_probe.h"
#include "../aa_hook/aa_upmix.c"

/* Use the stock test geometry types. Only the name field is used by this probe. */
typedef struct {
    char name[80];
} snd_pcm_info_t;
static void *fake_symbol(void *, const char *);
#define dlsym fake_symbol
#include "../aa_hook/aa_route.c"
#undef dlsym

static snd_pcm_t music, speech;
static int params_rc, nested, native_calls;
static ssize_t accepted;
static const void *last_buf;
static size_t last_n;
static const char *device = "mpl6_gal_ent";
static int16_t input[AA_FRAMES * 2];
static int32_t frame[AA_SAMPLES];

static unsigned reported;
void aa_log(const char *fmt, ...) {
    if (!strstr(fmt, "audio.upmix shadow channels=%u periods=")) return;
    va_list ap;
    va_start(ap, fmt);
    (void)va_arg(ap, unsigned);
    reported = va_arg(ap, unsigned);
    va_end(ap);
}

static int info(snd_pcm_t *h, snd_pcm_info_t *p) {
    strcpy(p->name, h == &music ? device : "ann1_int_nav");
    errno = EINVAL;
    return 0;
}

static int params(snd_pcm_t *h, snd_pcm_channel_params_t *p) {
    if (nested) {
        nested = 0;
        assert(!snd_pcm_channel_params(h, p));
        nested = 1;
    }
    errno = ERANGE;
    return params_rc;
}

static ssize_t write_pcm(snd_pcm_t *h, const void *buf, size_t n) {
    if (nested) {
        nested = 0;
        ssize_t rc = snd_pcm_write(h, buf, n);
        nested = 1;
        return rc;
    }
    native_calls++;
    last_buf = buf;
    last_n = n;
    errno = EIO;
    return accepted;
}

static int close_pcm(snd_pcm_t *h) {
    (void)h;
    return 0;
}
static int boundary(snd_pcm_t *h, int ch) {
    (void)h;
    return ch;
}
static void *fake_symbol(void *scope, const char *name) {
    (void)scope;
    if (!strcmp(name, "snd_pcm_info")) return info;
    if (strstr(name, "params")) return params;
    if (strstr(name, "write")) return write_pcm;
    if (strstr(name, "close")) return close_pcm;
    if (strstr(name, "prepare") || strstr(name, "flush")) return boundary;
    assert(0);
    return NULL;
}

static void test_queue(unsigned width) {
    static struct aa_playout q;
    memset(&q, 0, sizeof(q));
    aa_playout_reset(&q, 2);
    assert(AA_LEAD == 4 && AA_DELAY == 4096);
    /* Accept the slowest render from capture 002, then force a stall. */
    for (unsigned period = 1; period <= AA_LEAD + 8; period++) {
        for (unsigned i = 0; i < AA_FRAMES; i++) {
            q.input[2 * i] = (int16_t)((period - 1) * AA_FRAMES + i + 1);
            q.input[2 * i + 1] = -q.input[2 * i];
        }
        if (period == AA_LEAD + 1) {
            for (unsigned i = 0; i < AA_FRAMES * width; i++) frame[i] = (int32_t)i * 256;
            aa_playout_publish(&q, 2, 1, frame, width, 17122);
        }
        q.deadline_us = (period - 1) * 16000;
        const int32_t *out = aa_playout_tick(&q, width);
        if (period == AA_LEAD + 1) {
            assert(!memcmp(out, frame, AA_FRAMES * width * sizeof(int32_t)));
            continue;
        }
        /* Delayed L/R follows the same timeline, including after a wet period. */
        for (unsigned i = 0; i < AA_FRAMES; i++) {
            int sample = (int)((period - 1) * AA_FRAMES + i + 1) - AA_DELAY;
            if (sample < 0) sample = 0;
            assert(out[i * width] == sample * 65536 && out[i * width + 1] == -sample * 65536);
            for (unsigned ch = 2; ch < width; ch++) assert(!out[i * width + ch]);
        }
        if (period == AA_LEAD + 2) aa_playout_publish(&q, 2, 2, frame, width, q.deadline_us + 1);
    }
    assert(q.ready == 1 && q.fallback == 7 && q.stale == 1);
    aa_playout_reset(&q, 3);
    memset(q.input, 0, sizeof(q.input));
    aa_playout_publish(&q, 2, 1, frame, width, 17122);
    for (unsigned i = 0; i <= AA_LEAD; i++) {
        const int32_t *out = aa_playout_tick(&q, width);
        for (unsigned j = 0; j < AA_FRAMES * width; j++) assert(!out[j]);
    }
    assert(q.stale == 2);
    /* A block completed while QSA was blocked misses the pre-write deadline. */
    aa_playout_reset(&q, 4);
    for (unsigned i = 0; i < AA_LEAD; i++) aa_playout_tick(&q, width);
    q.deadline_us = AA_LEAD * 16000;
    aa_playout_publish(&q, 4, 1, frame, width, q.deadline_us + 1);
    const int32_t *miss = aa_playout_tick(&q, width);
    assert(q.stale == 3 && q.ready == 1);
    for (unsigned j = 0; j < AA_FRAMES * width; j++) assert(!miss[j]);
}

/* Capture 003 totals through the last summary. Each write is accepted as one
 * batch. Only then can the worker start the two or three complete periods.
 * The cadence and render times here are synthetic, independent of host speed. */
static void test_gal_batches(unsigned width) {
    static const unsigned write_counts[] = {1143, 2664, 1953};
    static const int16_t pcm[2048 * 2] = {0};
    uint64_t start = 1000000;
    head = queued = drops = closing = 0;
    render.channels = width;
    memset(&playout, 0, sizeof(playout));
    for (unsigned session = 0; session < 3; session++) {
        unsigned previous = playout.ready;
        for (unsigned w = 0; w < write_counts[session]; w++) {
            assert(aa_upmix_accepted(session + 1, pcm, sizeof(pcm), start));
            assert(queued == (w % 3 == 0 ? 2u : 3u));
            uint64_t completion = start + 1000;
            while (queued) {
                const struct packet *p = &queue[head];
                assert(p->stream == session + 1 && p->frames == AA_FRAMES);
                completion += 4000;
                aa_playout_publish(&playout, p->stream, p->sequence, frame, width, completion);
                head = (head + 1) % QUEUE_SIZE;
                queued--;
            }
            start += 42667;
        }
        assert(!playout.filled && playout.sequence == write_counts[session] * 2048 / AA_FRAMES);
        assert(playout.ready - previous == playout.sequence - AA_LEAD);
    }
    assert(playout.ready == 15348 && !playout.fallback && !playout.stale && !drops);

    /* Output period 6 starts during write 2 and ends during write 3. A result
     * published after write 2 starts must miss even if available by write 3. */
    assert(aa_upmix_accepted(4, pcm, sizeof(pcm), 1000));
    aa_playout_publish(&playout, 4, 1, frame, width, 2000);
    queued = 0;
    assert(aa_upmix_accepted(4, pcm, sizeof(pcm), 43667));
    assert(playout.sequence == 5 && playout.filled == 256);
    aa_playout_publish(&playout, 4, 2, frame, width, 43668);
    for (unsigned seq = 3; seq <= 5; seq++) aa_playout_publish(&playout, 4, seq, frame, width, 50000);
    queued = 0;
    assert(aa_upmix_accepted(4, pcm, sizeof(pcm), 86334));
    assert(playout.ready == 15351 && playout.fallback == 1 && playout.stale == 1);
}

static void test_route(unsigned width) {
    static const unsigned char setup[] = {0x80, 0, 8, 1}, start[] = {0x80, 1, 8, 0, 16, 0}, stop[] = {0x80, 2};
    static const unsigned char packet[10 + 8192] = {0};
    static char sink;
    snd_pcm_channel_params_t p = {0};
    p.channel = SND_PCM_CHANNEL_PLAYBACK;
    p.mode = SND_PCM_MODE_BLOCK;
    p.format.interleave = 1;
    p.format.rate = 48000;
    p.format.voices = 2;
    p.format.format = SND_PCM_SFMT_S16_LE;
    p.buf.block.frag_size = sizeof(input);
    assert(init_scene("models/scene-masknet-c/scene_masknet_c.bin", width));
    /* Drive the worker explicitly to make stalls and ordering deterministic. */
    head = queued = drops = closing = writes = short_writes = failures = 0;
    memset(&playout, 0, sizeof(playout));
    aa_audio_config(&sink, 0, 48000, 16, 2);
    aa_audio_discovery(&sink, 5, 1);
    aa_audio_open(5, 5);
    aa_audio_packet(5, setup, sizeof(setup));
    aa_audio_packet(5, start, sizeof(start));
    aa_audio_packet(5, packet, sizeof(packet));
    assert(!queued);
    assert(!snd_pcm_plugin_params(&music, &p) && !media);
    aa_route_enable(1);
    device = "mpl6_gal_ent_alt";
    assert(!snd_pcm_plugin_params(&music, &p) && !media);
    device = "mpl6_gal_ent";
    p.format.rate = 44100;
    assert(!snd_pcm_plugin_params(&music, &p) && !media);
    p.format.rate = 48000;
    p.format.voices = 6;
    assert(!snd_pcm_plugin_params(&music, &p) && !media);
    p.format.voices = 2;
    params_rc = -EINVAL;
    assert(snd_pcm_plugin_params(&music, &p) == -EINVAL && !media);
    params_rc = 0;
    nested = 1;
    assert(!snd_pcm_plugin_params(&music, &p) && errno == ERANGE && media == &music && api == PLUGIN);
    assert(!snd_pcm_plugin_params(&speech, &p) && media == &music);
    accepted = sizeof(input);
    assert(snd_pcm_plugin_write(&speech, input, sizeof(input)) == accepted && !queued);
    for (unsigned i = 0; i < AA_FRAMES * 2; i++) input[i] = (int16_t)(i * 197);
    native_calls = 0;
    accepted = sizeof(input) / 2;
    assert(snd_pcm_plugin_write(&music, input, sizeof(input)) == accepted && errno == EIO);
    assert(last_buf == input && last_n == sizeof(input) && native_calls == 1);
    assert(playout.filled == AA_FRAMES / 2 && !queued);
    assert(snd_pcm_plugin_write(&music, input + AA_FRAMES, accepted) == accepted);
    assert(queued == 1 && !memcmp(queue[head].samples, input, sizeof(input)));
    assert(short_writes == 1 && writes == 2);
    accepted = sizeof(input);
    for (unsigned i = 0; i < 12; i++) {
        struct packet copy = queue[head];
        head = (head + 1) % QUEUE_SIZE;
        queued--;
        assert(consume(&copy, 0));
        assert(snd_pcm_plugin_write(&music, input, sizeof(input)) == accepted && queued == 1);
    }
    assert(playout.ready == 13 - AA_LEAD && !playout.fallback);
    assert(!snd_pcm_plugin_flush(&music, 0));
    assert(snd_pcm_plugin_write(&music, input, sizeof(input)) == accepted && playout.sequence == 1);
    accepted = -1;
    assert(snd_pcm_plugin_write(&music, input, sizeof(input)) == -1 && errno == EIO && failures == 1);
    accepted = sizeof(input);
    pthread_mutex_lock(&mutex);
    assert(snd_pcm_plugin_write(&music, input, sizeof(input)) == accepted && drops == 1);
    pthread_mutex_unlock(&mutex);
    nested = 0;
    assert(!snd_pcm_channel_params(&music, &p) && api == RAW);
    assert(snd_pcm_write(&music, input, sizeof(input)) == accepted && playout.sequence == 1);
    aa_audio_packet(5, stop, sizeof(stop));
    assert(snd_pcm_write(&music, input, sizeof(input)) == accepted && playout.sequence == 1);
    assert(!snd_pcm_close(&music) && !media);
    aa_route_enable(0);
    aa_audio_shutdown();

    /* Also exercise the actual worker, including draining on shutdown. */
    reported = 0;
    aa_upmix_start("models/scene-masknet-c/scene_masknet_c.bin", width);
    assert(running && enabled);
    aa_route_stream(1);
    assert(!snd_pcm_channel_params(&music, &p));
    for (unsigned attempt = 0; attempt < 100; ++attempt) {
        unsigned before = LOAD(drops);
        assert(snd_pcm_write(&music, input, sizeof(input)) == accepted);
        if (LOAD(drops) == before) break;
    }
    aa_route_stream(0);
    aa_upmix_route_summary();
    aa_upmix_finish();
    assert(reported == 1 && !enabled && !running && !media);
}

int main(void) {
    for (unsigned width = 6; width <= 8; width += 2) {
        test_queue(width);
        test_gal_batches(width);
        test_route(width);
    }
    puts("aa_route_test: capture 003 batches, media isolation, short writes, deadlines, delayed stereo, resets PASS");
    return 0;
}
