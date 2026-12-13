/*
 * Video focus of the Android Auto cluster sink, two uses:
 *
 *   Pause while hidden (opt-in, experimental; marker cluster_video.pause_hidden, shared with
 *   the CarPlay hook):
 *   Java writes /tmp/aa_cluster_hidden ("1\n" while the cockpit shows no phone map: another
 *   VC tab, or the Audi map picked with a long roller press). The sink then reports NATIVE
 *   focus, so the phone stops drawing and encoding the cluster display, and PROJECTED again
 *   when the map is back. The renderer keeps the last picture meanwhile.
 *
 *   Key-frame refocus (on by default from 1.6, off with aa_cluster.keyframe_refocus_off; the
 *   1.5 opt-in aa_cluster.keyframe_refocus is no longer read): Android Auto sends a key frame
 *   only every minute or two. When the renderer needs one the tee no longer holds (it asked
 *   over the back-channel, or reconnected after the cached key frame was dropped for the
 *   byte budget), the sink reports NATIVE and 200 ms later PROJECTED focus, which makes
 *   the phone restart the stream with a key frame (car log 001 of issue #79: the cockpit
 *   map back ~4 s after a switch to the MMI instead of about a minute). At most once every
 *   10 s, and again after that only while the renderer still has no key frame.
 *
 * With the pause marker absent and the refocus opt-out present, nothing here sends anything.
 * Receiver thread only (the cluster frame callback and routeMessage), the thread the receiver
 * itself sends from; the stock setVideoFocus(mode, unsolicited) queues the notification.
 * Theme changes in a running session dropped the phone's session (issue #19); focus is a
 * different message, and in #79's log 001 (A4 B9, P5092, through a wireless adapter) two
 * bounces kept the session. Without it every switch between Android Auto and the MMI froze
 * the cockpit map for about a minute, so 1.6 turns it on and keeps the opt-out.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "aa_hook.h"

#include <stdio.h>
#include <string.h>
#include <time.h>

#define FOCUS_PROJECTED 1
#define FOCUS_NATIVE    2
#ifndef FOCUS_CHECK_MS              /* host tests run these faster */
#define FOCUS_CHECK_MS 300u
#endif
#ifndef REFOCUS_GAP_MS
#define REFOCUS_GAP_MS 10000u
#endif
#ifndef REFOCUS_BACK_MS
#define REFOCUS_BACK_MS 200u
#endif
/* While a renderer waits for a key frame the tee raises the request on every writer pass, so
 * it is seen at every check; a request after this long without one starts a new wait. */
#ifndef WANT_QUIET_MS
#define WANT_QUIET_MS 2000u
#endif

static uint64_t focus_now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000u + (uint64_t)(t.tv_nsec / 1000000L);
}

/* Java's record: "1\n" hidden, "0\n" (or no file) shown. */
static int focus_hidden(void) {
    char v[4] = {0};
    FILE *f = fopen(AA_HIDDEN_PATH, "r");
    if (!f) return 0;
    if (!fgets(v, sizeof(v), f)) v[0] = 0;
    fclose(f);
    return v[0] == '1';
}

/* The sink answered the phone's setup and reported PROJECTED focus (secondary_setup). Until
 * then the tick sends nothing: a NATIVE sent first would be overridden by that PROJECTED
 * while this module still believed the stream paused. */
static void *focus_ready_sink;
/* Session state, receiver thread only. */
static void *cur;
static uint64_t next_check, back_at, last_refocus, last_wanted;
static int paused;

/* A setup is the start of a session whatever the tick saw of the last one's end (the sink
 * object is reused, and a closed channel is only noticed by a tick that runs while it is
 * closed): the phone is on PROJECTED now, so nothing is paused or in a bounce. */
void aa_focus_setup_done(void *sink) {
    focus_ready_sink = sink;
    cur = sink;
    next_check = back_at = 0;
    paused = 0;
}

int aa_focus_is_paused(void *sink) {
    return sink && sink == cur && focus_ready_sink == sink && ((const unsigned char *)sink)[4] && paused;
}

void aa_focus_tick(void *sink, aa_set_focus_fn set_focus) {
    uint64_t now;
    int want_pause, wanted, new_wait = 0;
    if (!sink || !set_focus) return;
    if (sink != cur || !((const unsigned char *)sink)[4]) {   /* new session or channel closed */
        cur = ((const unsigned char *)sink)[4] ? sink : NULL;
        next_check = back_at = 0;
        paused = 0;                       /* a new sink starts PROJECTED (secondary_setup) */
        if (!cur) {
            focus_ready_sink = NULL;
            return;
        }
    }
    if (focus_ready_sink != sink) return; /* before its setup */
    now = focus_now_ms();
    if (back_at && now >= back_at) {
        back_at = 0;
        if (!paused) {
            set_focus(sink, FOCUS_PROJECTED, 1);
            aa_debug("focus.refocus projected (key frame expected)");
        }
    }
    if (now < next_check) return;
    next_check = now + FOCUS_CHECK_MS;

    want_pause = aa_marker(AA_MARKER_PAUSE_HIDDEN) && focus_hidden();
    if (want_pause != paused) {
        paused = want_pause;
        back_at = 0;
        set_focus(sink, paused ? FOCUS_NATIVE : FOCUS_PROJECTED, 1);
        /* A resume restarts the stream with a key frame, like a bounce: no bounce on top of
         * it while the renderer still waits for that key frame (the request stands until then). */
        if (!paused) last_refocus = now;
        aa_debug("focus.%s cluster map %s", paused ? "pause" : "resume",
                 paused ? "hidden on the cockpit -> native" : "shown again -> projected");
    }
    /* The tee's request stands while the renderer still needs a key frame and clears once one
     * has reached it. It used to be a one-shot kept here until served: a request raised in the
     * ~0.3 s the phone took to restart the stream after a bounce was then served 10 s later,
     * after the key frame had come, and restarted the stream a second time for nothing
     * (issue #79, car log 001: focus.refocus at 404.2 s and again at 414.2 s). */
    wanted = aa_tee_keyframe_wanted();
    if (wanted) {
        new_wait = !last_wanted || now - last_wanted > WANT_QUIET_MS;
        last_wanted = now;
    }
    if (!wanted) return;
    if (paused || back_at) return;    /* a resume / bounce is under way: it brings one */
    if (aa_marker(AA_MARKER_REFOCUS_OFF)) {
        /* One line per wait (until 1.6 the first 8 checks of the gal process, so later waits did
         * not show). The tee logs its end: tee.client keyframe after N ms. Issue #79: every
         * switch between Android Auto and the MMI restarts gal's main decoder, the cluster
         * decoder yields, and the cockpit map stands still for this whole wait. */
        if (new_wait)
            aa_debug("focus.keyframe_wanted (refocus off: %s present, waiting for the phone's next"
                     " one; GEM 'Android Auto cluster key frame on demand' turns it back on)",
                     AA_MARKER_REFOCUS_OFF);
        return;
    }
    /* Inside the gap: if the renderer still waits when the gap is over, ask again. */
    if (last_refocus && now - last_refocus < REFOCUS_GAP_MS) return;
    last_refocus = now;
    back_at = now + REFOCUS_BACK_MS;
    set_focus(sink, FOCUS_NATIVE, 1);
    aa_debug("focus.refocus native for %u ms (renderer needs a key frame)", REFOCUS_BACK_MS);
}
