/*
 * Host test for aa_hook/aa_focus.c: with the refocus opt-out and no pause marker nothing is
 * sent; with the pause marker a hidden cockpit map gives NATIVE focus and a shown one
 * PROJECTED; with no markers at all (the 1.6 default, issue #79) a key-frame request bounces
 * the focus (NATIVE, then PROJECTED), at most once per gap and never while paused; a new sink
 * starts from scratch. With the opt-out a key-frame wait logs one line, however long the
 * renderer keeps asking (issue #79: the 1.5 cap of 8 lines per gal process hid every wait
 * after the first). The tee's request
 * is a level (it stands until a key frame reaches the renderer): a request answered inside
 * the gap is not served again when the gap is over (issue #79, car log 001: a second bounce
 * 10 s after the first), one still standing is, and a resume counts as a bounce.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#undef NDEBUG
#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static char pause_path[512], refocus_off_path[512], hidden_path[512];
#define AA_MARKER_PAUSE_HIDDEN pause_path
#define AA_MARKER_REFOCUS_OFF  refocus_off_path
#define AA_HIDDEN_PATH         hidden_path
#define FOCUS_CHECK_MS         20u
#define REFOCUS_GAP_MS         300u
#define REFOCUS_BACK_MS        40u
#define WANT_QUIET_MS          150u
#include "../aa_hook/aa_focus.c"

static int wait_logs;
int aa_verbose = 1;
void aa_log(const char *fmt, ...) {
    if (!strncmp(fmt, "focus.keyframe_wanted", 21)) wait_logs++;
}
int aa_marker(const char *path) {
    return access(path, F_OK) == 0;
}
static int wanted;                      /* the tee's level: the renderer still needs a key frame */
int aa_tee_keyframe_wanted(void) {
    return wanted;
}

static int calls, last_mode;
static void fake_focus(void *sink, int mode, int unsolicited) {
    (void)sink;
    assert(unsolicited == 1);
    calls++;
    last_mode = mode;
}

static void put(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    assert(f && fputs(text, f) >= 0 && fclose(f) == 0);
}

/* Tick for ms milliseconds, every 5 ms, as the receiver thread would. */
static void run(void *sink, unsigned ms) {
    unsigned t;
    for (t = 0; t < ms; t += 5) {
        aa_focus_tick(sink, fake_focus);
        usleep(5000);
    }
}

int main(int argc, char **argv) {
    unsigned char sink[32] = {0}, sink2[32] = {0};
    int i;
    assert(argc == 2);
    snprintf(pause_path, sizeof(pause_path), "%s/pause", argv[1]);
    snprintf(refocus_off_path, sizeof(refocus_off_path), "%s/refocus_off", argv[1]);
    snprintf(hidden_path, sizeof(hidden_path), "%s/hidden", argv[1]);
    unlink(pause_path);
    unlink(refocus_off_path);
    unlink(hidden_path);
    sink[4] = 1;
    sink2[4] = 1;          /* channel open */

    /* Refocus opted out, no pause marker: hidden map and key-frame requests change nothing. */
    put(refocus_off_path, "");
    aa_focus_setup_done(sink);
    put(hidden_path, "1\n");
    wanted = 1;
    run(sink, 100);
    assert(calls == 0);
    assert(wait_logs == 1);

    /* Opted out: a wait that lasts logs one line, not one per check, and a request after a
     * quiet spell is a new wait that logs again - also after the 8th. */
    wanted = 0;
    usleep(300000);
    wanted = 1;
    run(sink, 250);
    assert(calls == 0 && wait_logs == 2);
    for (i = 0; i < 8; i++) {
        wanted = 0;
        usleep(300000);
        wanted = 1;
        run(sink, 30);
    }
    assert(calls == 0 && wait_logs == 10);

    /* Pause marker: hidden -> NATIVE, shown -> PROJECTED, once each. */
    assert(!aa_focus_is_paused(sink));
    put(pause_path, "");
    run(sink, 100);
    assert(calls == 1 && last_mode == 2 && aa_focus_is_paused(sink));
    wanted = 1;                         /* paused: no refocus, also by default */
    unlink(refocus_off_path);
    run(sink, 100);
    assert(calls == 1);
    put(hidden_path, "0\n");
    run(sink, 100);
    assert(calls == 2 && last_mode == 1 && !aa_focus_is_paused(sink)); /* resume brings a key frame */
    wanted = 0;                             /* ... and it came */
    usleep(300000);
    run(sink, 60);
    assert(calls == 2);

    /* Refocus, on by default (no opt-out file): NATIVE, then PROJECTED after the bounce. */
    calls = 0;
    wanted = 1;
    run(sink, 120);
    assert(calls == 2 && last_mode == 1);
    /* Issue #79, car log 001: the renderer still asks while the phone restarts the stream
     * (~0.3 s), then the key frame reaches it inside the gap. Nothing is sent again, not even
     * when the gap is over (1.5 bounced a second time 10 s later). */
    run(sink, 60);
    assert(calls == 2);
    wanted = 0;
    usleep(300000);
    run(sink, 120);
    assert(calls == 2);
    /* A renderer that still has no key frame when the gap is over is asked for again. */
    wanted = 1;
    run(sink, 120);
    assert(calls == 4 && last_mode == 1);
    run(sink, 60);
    assert(calls == 4);                 /* inside the gap: wait */
    usleep(300000);
    run(sink, 120);
    assert(calls == 6 && last_mode == 1);
    wanted = 0;

    /* A new sink does nothing before its setup (its own PROJECTED would override a NATIVE
     * sent first), then starts from scratch. */
    calls = 0;
    put(hidden_path, "1\n");
    run(sink2, 60);
    assert(calls == 0);
    aa_focus_setup_done(sink2);
    run(sink2, 60);
    assert(calls == 1 && last_mode == 2 && aa_focus_is_paused(sink2)); /* paused on the new sink */
    /* The same sink set up again with no tick in between that saw its channel closed (the
     * next phone session): the phone is on PROJECTED again, so a still hidden map pauses it
     * once more instead of being taken for already paused. */
    aa_focus_setup_done(sink2);
    assert(!aa_focus_is_paused(sink2));
    run(sink2, 60);
    assert(calls == 2 && last_mode == 2 && aa_focus_is_paused(sink2));
    sink2[4] = 0;
    assert(!aa_focus_is_paused(sink2));
    run(sink2, 40);
    assert(calls == 2);                     /* closed channel: nothing sent */

    unlink(pause_path);
    unlink(refocus_off_path);
    unlink(hidden_path);
    printf("aa_focus_test: opted out = nothing sent, one log line per key-frame wait, pause while "
           "hidden, refocus bounce by default, an answered request not served again (#79), a standing one "
           "asked again after the gap, no refocus while paused or on a resume, nothing before "
           "setup, a new setup starts over PASS\n");
    return 0;
}
