/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <assert.h>
#include <stdio.h>
#include <stdarg.h>
#include "../aa_hook/aa_meter.c"

static unsigned windows;
void aa_log(const char *fmt, ...) {
    char line[1024];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(line, sizeof(line), fmt, ap);
    va_end(ap);
    assert(!strstr(line, "nan") && !strstr(line, "inf"));
    if (strstr(line, "mode=")) windows++;
}

int main(void) {
    static struct meter_packet p;
    p.epoch = 1;
    p.wide = 1;
    p.frames = 480;
    for (unsigned i = 0; i < p.frames; i++) {
        double x = 0.1 * sin(2 * 3.141592653589793 * i / 48);
        p.input[i * 2] = p.input[i * 2 + 1] = (int16_t)lround(x * 32768);
        p.output[i * 8] = (int32_t)lround(x * 2147483648.0);
        p.output[i * 8 + 1] = -p.output[i * 8];
        p.output[i * 8 + 3] = INT32_MIN; /* LFE must not contribute to LUFS. */
    }
    for (unsigned i = 0; i < 100; i++) analyze(&p);
    /* Reference stereo sine, 48 kHz, -20 dBFS peak. FFmpeg ebur128 gives -20.0 LUFS. */
    assert(stats.frames == 48000 && fabs(loudness(stats.energy[0], 10) + 20) < 0.1);
    assert(fabs(loudness(stats.energy[1], 10) + 20) < 0.1);
    assert(fabs(db(stats.channel[0].power / stats.frames) + 23.01) < 0.01);
    assert(fabs(correlation(0) - 1) < 1e-8 && fabs(correlation(2) + 1) < 1e-8);
    assert(correlation(6) == 0 && stats.channel[5].full == 48000);
    assert(stats.channel[0].bands[1] > stats.channel[0].bands[0]);
    assert(stats.channel[0].bands[1] > stats.channel[0].bands[2]);
    for (unsigned i = 100; i < 1000; i++) analyze(&p);
    assert(windows == 1 && !stats.frames);
    memset(&p, 0, sizeof(p));
    p.epoch = 2;
    p.frames = 480;
    for (unsigned i = 0; i < 100; i++) analyze(&p);
    assert(loudness(stats.energy[0], 10) == -160 && correlation(0) == 0);
    p.lost = 2048;
    p.input[0] = INT16_MIN;
    p.input[1] = INT16_MAX;
    analyze(&p);
    assert(windows == 2 && stats.frames == 480 && stats.channel[0].full == 1 && stats.channel[1].full == 1);
    assert(loudness(stats.energy[0], 0) == -160);
    pthread_mutex_lock(&lock);
    aa_meter_submit(2, p.input, NULL, 128);
    pthread_mutex_unlock(&lock);
    assert(!count && lost_frames == 128);
    for (unsigned i = 0; i < DEPTH + 1; i++) aa_meter_submit(2, p.input, NULL, 480);
    assert(count == DEPTH && lost_frames == 608);
    puts("aa_meter_test: LUFS, stereo correlation, peaks, band levels, silence, window resets and overload PASS");
    return 0;
}
