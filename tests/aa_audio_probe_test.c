/* SPDX-License-Identifier: GPL-3.0-or-later
 * Synthetic media setup/start/stop, timestamped data and ACKs. No recordings required.
 */
#include "../aa_hook/aa_hook.h"
#include "../aa_hook/aa_audio_probe.h"
#undef NDEBUG
#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>

static char trace[32768];
static unsigned lines;

void aa_log(const char *fmt, ...) {
    va_list ap;
    size_t off = strlen(trace);
    int n;
    va_start(ap, fmt);
    n = vsnprintf(trace + off, sizeof(trace) - off, fmt, ap);
    va_end(ap);
    assert(n > 0 && (size_t)n + 2 <= sizeof(trace) - off);
    strcat(trace, "\n");
    lines++;
}

#define PACKET(ch, msg) aa_audio_packet(ch, msg, sizeof(msg))

int main(void) {
    static const unsigned char setup[] = {0x80, 0, 8, 1};
    /* Extensions precede the known fields. Session 130 is a multi-byte varint. */
    static const unsigned char start[] = {0x80, 1, 0x22, 2, 8, 0, 16, 1, 8, 0x82, 1};
    static const unsigned char restart[] = {0x80, 1, 8, 0, 16, 0};
    static const unsigned char stop[] = {0x80, 2};
    static const unsigned char bad_wire[] = {0x80, 1, 8, 0, 18, 0};
    static const unsigned char bad_tail[] = {0x80, 1, 8, 1, 16, 2, 34, 127};
    static const unsigned char bad_index[] = {0x80, 1, 8, 1, 16, 128, 128, 128, 128, 16};
    static const unsigned char frame[] = {0, 0, 0, 0, 0, 1, 0, 0, 0, 2, 's', 'e', 'c', 'r', 'e', 't'};
    unsigned char other[sizeof(frame)];
    char a = 0, b = 0;
    unsigned before, i;

    aa_audio_config(&a, 0, 48000, 16, 2);
    aa_audio_config(&a, 1, 48000, 16, 6);
    aa_audio_discovery(&a, 4, 1);
    aa_audio_discovery(&b, 5, 2);
    aa_audio_open(4, 17);
    aa_audio_open(5, 18);
    assert(strstr(trace, "audio.config slot=0 index=1 rate=48000 bits=16 channels=6"));
    assert(strstr(trace, "audio.discovery slot=0 service=4 codec=1"));
    before = lines;
    PACKET(4, start); /* service id is not the channel id */
    PACKET(17, frame);
    aa_audio_packet(17, NULL, 4);
    assert(lines == before);
    PACKET(17, setup);
    PACKET(17, start);
    assert(strstr(trace, "audio.setup channel=17 codec=1"));
    assert(strstr(trace, "audio.start channel=17 session=130 index=1"));
    PACKET(17, frame);
    for (i = 0; i < sizeof(start); i++) aa_audio_packet(17, start, i);
    for (i = 0; i <= 10; i++) aa_audio_packet(17, frame, i);
    PACKET(17, bad_wire);
    PACKET(17, bad_index);
    PACKET(17, bad_tail);
    assert(strstr(trace, "audio.invalid") && !strstr(trace, "reason=restart"));
    memcpy(other, frame, sizeof(frame));
    other[9] = 1;
    PACKET(17, other);
    assert(other[9] == 1 && !memcmp(other + 10, frame + 10, 6));
    PACKET(17, frame);
    aa_audio_ack(&a, 129, 100);
    aa_audio_ack(&b, 130, 100);
    aa_audio_ack(&a, 130, 2);
    PACKET(17, stop);
    assert(strstr(trace, "reason=stop channel=17 session=130 packets=3 bytes=18 first_pts=4294967298 "
                         "last_pts=4294967298 pts_backwards=1 ack_frames=2"));
    assert(strstr(trace, "max_pts_step=1\n"));
    assert(!strstr(trace, "secret"));

    PACKET(18, start);
    PACKET(18, restart);
    assert(strstr(trace, "reason=restart channel=18 session=130"));
    aa_audio_open(5, 19);
    assert(strstr(trace, "reason=rebind channel=18 session=0"));
    aa_audio_open(99, 17);
    before = lines;
    PACKET(17, start);
    PACKET(18, start);
    assert(lines == before);
    PACKET(19, restart);
    for (i = 0; i < 512; i++) PACKET(19, frame);
    assert(strstr(trace, "packets=512 bytes=3072"));
    aa_audio_shutdown();
    assert(strstr(trace, "reason=shutdown channel=19 session=0"));
    before = lines;
    aa_audio_open(5, 19);
    PACKET(19, start);
    aa_audio_shutdown();
    assert(lines == before);

    aa_audio_discovery(&a, 2, 1);
    aa_audio_open(2, 3);
    PACKET(3, restart);
    aa_audio_discovery(&b, 2, 1);
    assert(strstr(trace, "reason=replaced channel=3"));
    aa_audio_open(2, 3);
    PACKET(3, restart);
    aa_audio_ack(&b, 0, 3);
    PACKET(3, stop);
    assert(strstr(trace, "ack_frames=3 "));
    for (i = 0; i < 1024; i++) PACKET(3, bad_tail);
    assert(lines == 128);
    puts("aa_audio_probe_test: offers, selection, malformed controls, PTS, ACKs, reuse and log cap PASS");
    return 0;
}
