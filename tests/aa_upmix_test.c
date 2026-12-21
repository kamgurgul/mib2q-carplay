/* SPDX-License-Identifier: GPL-3.0-or-later */
#include "../aa_hook/aa_upmix.c"
#include "../aa_hook/aa_audio_probe.h"
#include <assert.h>
#include <stdarg.h>
#include <unistd.h>

#define MODEL      "models/scene-masknet-c/scene_masknet_c.bin"
#define SEND(data) aa_audio_packet(5, data, sizeof(data))

static unsigned char media[10 + PACKET_FRAMES * 4];
static const unsigned char setup[] = {0x80, 0, 8, 1};
static const unsigned char start[] = {0x80, 1, 8, 0, 16, 0};
static const unsigned char stop[] = {0x80, 2};
static char sink;
static int rendered;

void aa_log(const char *fmt, ...) {
    va_list ap;
    if (strncmp(fmt, "audio.upmix ", 12)) return;
    char line[512];
    va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    if (strstr(line, "channels=8 periods=2 pending=512 ")) rendered = 1;
    puts(line);
}

static void open_media(unsigned rate, unsigned bits, unsigned channels, unsigned codec) {
    aa_audio_config(&sink, 0, rate, bits, channels);
    aa_audio_discovery(&sink, 5, codec);
    aa_audio_open(5, 5);
    SEND(setup);
    SEND(start);
}

static void test_gate(void) {
    /* Hold the consumer stopped to inspect exactly what crosses the queue. */
    const unsigned char other[] = {0x80, 1, 8, 0, 16, 1};
    const unsigned char encoded[] = {0x80, 0, 8, 2};
    const unsigned char invalid[] = {0x80, 1, 8};
    running = 1;
    open_media(48000, 16, 6, 1);
    SEND(media);
    open_media(44100, 16, 2, 1);
    SEND(media);
    open_media(48000, 24, 2, 1);
    SEND(media);
    open_media(48000, 16, 2, 2);
    SEND(media);
    open_media(48000, 16, 2, 1);
    SEND(encoded);
    SEND(start);
    SEND(media);
    SEND(setup);
    SEND(other);
    SEND(media);
    SEND(start);
    SEND(invalid);
    SEND(media);
    SEND(start);
    aa_audio_packet(6, media, sizeof(media));
    assert(!queued && !drops);

    media[9] = 2;
    media[10] = 55;
    SEND(media);
    media[10] = 0;
    assert(queued == 1 && queue[0].samples[0] == 55 && queue[0].frames == PACKET_FRAMES);
    media[9] = 1;
    SEND(media);
    assert(queue[1].stream != queue[0].stream);
    SEND(stop);
    SEND(media);
    assert(queued == 2);
    SEND(start);
    media[9] = 3;
    SEND(media);
    assert(queue[2].stream != queue[1].stream);
    aa_audio_packet(5, media, sizeof(media) - 1);
    aa_upmix_submit(1, media, sizeof(media));
    assert(queued == 3 && drops == 2);
    pthread_mutex_lock(&mutex);
    SEND(media);
    pthread_mutex_unlock(&mutex);
    assert(drops == 3);
    SEND(media);
    SEND(media);
    assert(queued == QUEUE_SIZE && drops == 4 && queue[3].drops == 3);
    aa_audio_shutdown();
    SEND(media);
    assert(drops == 4);
    running = 0;
}

static void test_periods(unsigned channels) {
    static struct packet p;
    unsigned seed = 42;
    assert(init_scene(MODEL, channels));
    p.stream = 1;
    p.frames = PACKET_FRAMES;
    for (unsigned i = 0; i < 24; i++) {
        for (unsigned j = 0; j < 2 * PACKET_FRAMES; j++) {
            seed = 1664525u * seed + 1013904223u;
            p.samples[j] = (int16_t)((int)(seed >> 18) - 8192);
        }
        assert(consume(&p, 0));
        assert(render.periods * PERIOD + render.filled == (i + 1) * PACKET_FRAMES);
    }
    assert(render.periods == 64 && !render.filled && !render.resets);
    for (unsigned i = 0; i < channels; i++) assert(render.peak[i]);
    assert(!!render.peak[6] == (channels == 8) && !!render.peak[7] == (channels == 8));
    report(0);

    /* A partial period and the SCENE delay line must never bleed into a new session. */
    assert(consume(&p, 0) && render.filled == 512);
    memset(p.samples, 0, sizeof(p.samples));
    p.stream++;
    assert(consume(&p, 0) && render.filled == 512 && render.resets == 1);
    for (unsigned i = 0; i < PERIOD * channels; i++) assert(!render.output[i]);
    p.drops = 1;
    assert(consume(&p, 0) && render.filled == 512 && render.resets == 2);
    p.drops = 0;
}

int main(void) {
    test_gate();
    test_periods(6);
    test_periods(8);
    aa_upmix_start(MODEL, 2);
    assert(!running);
    aa_upmix_start("tests/aa_upmix_test.c", 8);
    assert(!running);
    aa_upmix_start(MODEL, 8);
    assert(running);
    open_media(48000, 16, 2, 1);
    /* A try-lock can miss while the new worker enters its condition wait. */
    for (unsigned i = 0; i < 10; i++) {
        SEND(media);
        if (drops == i) break;
        usleep(1000);
    }
    aa_audio_shutdown();
    aa_upmix_finish();
    assert(!running && !queued && rendered);
    puts("aa_upmix_test: PCM selection, router isolation, 5.1/5.1.2, periods, resets and shutdown PASS");
    return 0;
}
