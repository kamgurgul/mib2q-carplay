#include "alt111.h"
#include <string.h>

static uint64_t after(uint64_t now, unsigned delay) {
    return UINT64_MAX - now < delay ? UINT64_MAX : now + delay;
}

static void cancel(struct alt111_control *c) {
    memset(&c->pending, 0, sizeof(c->pending));
    c->deadline_ms = c->retry_at_ms = 0;
    c->failures = c->exhausted = 0;
}

int alt111_control_init(struct alt111_control *c, unsigned view_count) {
    if (!c || !view_count || view_count > ALT111_MAX_VIEWS) return ALT111_INVALID;
    memset(c, 0, sizeof(*c));
    c->view_count = view_count;
    c->acknowledged_view = -1;
    return ALT111_OK;
}

uint64_t alt111_control_begin(struct alt111_control *c) {
    cancel(c);
    ++c->session;
    c->active = 1;
    c->shown_ack = c->may_be_visible = c->reacquiring = c->flip = c->reshow_pending = 0;
    c->acknowledged_view = -1;
    c->keyframe_wanted = c->keyframe_done = 0;
    c->stop_ack_ms = 0;
    c->stop_rearms = 0;
    return c->session;
}

int alt111_control_end(struct alt111_control *c, uint64_t session) {
    if (!c->active || session != c->session) return ALT111_STALE;
    cancel(c);
    c->active = c->shown_ack = c->may_be_visible = c->reacquiring = c->flip = c->reshow_pending = 0;
    c->acknowledged_view = -1;
    return ALT111_OK;
}

int alt111_control_intent(struct alt111_control *c, unsigned visible, unsigned view) {
    if (visible > 1 || view >= c->view_count) return ALT111_INVALID;
    if (c->desired == visible && c->desired_view == view) return ALT111_OK;
    /* View changes coalesce behind the existing transaction. A visibility
     * change cancels it; may_be_visible ensures a sent SHOW gets a later STOP. */
    if (c->desired != visible) {
        if (c->pending.type == ALT111_CMD_STOP) c->shown_ack = 0;
        cancel(c);
        c->reacquiring = c->flip = c->reshow_pending = 0;
    } else if (c->exhausted) {
        cancel(c);
    }
    if (c->desired != visible) {
        /* A new hidden period starts with a fresh re-arm budget. */
        c->stop_ack_ms = 0;
        c->stop_rearms = 0;
    }
    c->desired = visible;
    c->desired_view = view;
    return ALT111_OK;
}

int alt111_control_assume_visible(struct alt111_control *c, uint64_t session) {
    if (!c->active || session != c->session) return ALT111_STALE;
    c->may_be_visible = 1;
    if (!c->desired && c->exhausted) cancel(c);
    return ALT111_OK;
}

int alt111_control_note_frame(struct alt111_control *c, uint64_t session, uint64_t now_ms) {
    if (!c->active || session != c->session) return ALT111_STALE;
    if (c->desired) return ALT111_WAIT;                       /* frames are wanted */
    if (c->may_be_visible || c->pending.type == ALT111_CMD_STOP) return ALT111_WAIT;
    if (c->stop_ack_ms && (now_ms < c->stop_ack_ms || now_ms - c->stop_ack_ms < ALT111_STOP_DRAIN_MS))
        return ALT111_WAIT;                                   /* in-flight frames after the STOP */
    if (c->stop_rearms >= ALT111_STOP_REARM_MAX) return ALT111_BUSY;
    ++c->stop_rearms;
    c->may_be_visible = 1;
    if (c->exhausted) cancel(c);
    return ALT111_OK;
}

int alt111_control_keyframe(struct alt111_control *c, uint64_t session) {
    if (!c->active || session != c->session) return ALT111_STALE;
    if (!c->desired) return ALT111_WAIT;
    ++c->keyframe_wanted;
    return ALT111_OK;
}

int alt111_control_reacquire(struct alt111_control *c, uint64_t session) {
    if (!c->active || session != c->session) return ALT111_STALE;
    if (!c->desired) return ALT111_WAIT;
    /*
     * Repeated automatic impulses stay bounded. An explicit reacquire after
     * retry exhaustion is different: it is a new validated/operator ownership
     * event and must be allowed to clear the exhausted transaction.
     */
    if (c->reacquiring && !c->exhausted) return ALT111_BUSY;
    cancel(c);
    c->reacquiring = 1;
    c->reshow_pending = 0;
    return ALT111_OK;
}

int alt111_control_reshow(struct alt111_control *c, uint64_t session, unsigned flip) {
    if (!c->active || session != c->session) return ALT111_STALE;
    if (!c->desired) return ALT111_WAIT;
    /* A pending command completes as usual; SHOW follows it. Like an explicit
     * reacquire, this new event may clear an exhausted transaction. */
    if (c->exhausted) cancel(c);
    /* Even a SHOW still due would repeat the URL; the flipped one goes first.
     * A burst sets the flag once, so it gives one flipped SHOW. */
    if (flip) {
        c->flip = 1;
        c->reshow_pending = 0;
        return ALT111_OK;
    }
    /* A non-flipped SHOW already in flight was built with the previous URL;
     * queue one follow-up SHOW once it finishes. */
    if (c->pending.type == ALT111_CMD_SHOW && !c->pending.flip) {
        c->reshow_pending = 1;
        return ALT111_OK;
    }
    /* A SHOW still due (not yet sent) builds its URL when it is sent. */
    if (c->reacquiring || !c->shown_ack) return ALT111_OK;
    c->shown_ack = 0;
    return ALT111_OK;
}

int alt111_control_complete(struct alt111_control *c, uint64_t session, uint64_t request, int success,
                            uint64_t now_ms) {
    struct alt111_command cmd = c->pending;
    if (!c->active || session != c->session || cmd.type == ALT111_CMD_NONE || cmd.request != request)
        return ALT111_STALE;
    memset(&c->pending, 0, sizeof(c->pending));
    if (now_ms >= c->deadline_ms) success = 0;
    /* The flipped URL only makes the next SHOW a change. Failed or not (the
     * phone may have applied it), the real SHOW follows; no second flip. */
    if (cmd.flip) c->flip = c->shown_ack = 0;
    if (!success) {
        if (cmd.type == ALT111_CMD_SHOW && !cmd.flip) c->reshow_pending = 0;
        ++c->failures;
        c->exhausted = c->failures >= ALT111_ATTEMPTS;
        c->retry_at_ms = after(now_ms, ALT111_RETRY_MS);
        return ALT111_OK;
    }
    c->failures = c->exhausted = 0;
    c->retry_at_ms = 0;
    switch (cmd.type) {
    case ALT111_CMD_SHOW:
        c->may_be_visible = 1;
        if (cmd.flip) break;
        if (c->reshow_pending) {
            c->reshow_pending = 0;
            c->shown_ack = 0;
            c->reacquiring = 0;
            c->acknowledged_view = -1;
            break;
        }
        c->shown_ack = 1;
        c->reacquiring = 0;
        /*
         * A single-view profile already declares initialViewArea=0 in /info.
         * Do not make an unnecessary updateViewArea(0) command gate decoder
         * resynchronization. Multi-view profiles still require an explicit
         * view acknowledgement after SHOW.
         */
        c->acknowledged_view = c->view_count == 1 ? (int)c->desired_view : -1;
        ++c->keyframe_wanted;
        break;
    case ALT111_CMD_STOP:
        c->shown_ack = c->may_be_visible = 0;
        c->stop_ack_ms = now_ms ? now_ms : 1;
        c->acknowledged_view = -1;
        if (c->reacquiring == 1) c->reacquiring = 2;
        break;
    case ALT111_CMD_VIEW: c->acknowledged_view = (int)cmd.view; break;
    case ALT111_CMD_KEYFRAME: c->keyframe_done = cmd.keyframe_demand; break;
    default: break;
    }
    return ALT111_OK;
}

int alt111_control_next(struct alt111_control *c, uint64_t now_ms, struct alt111_command *out) {
    enum alt111_command_type type = ALT111_CMD_NONE;
    if (!out) return ALT111_INVALID;
    memset(out, 0, sizeof(*out));
    if (!c->active) return ALT111_WAIT;
    if (c->pending.type != ALT111_CMD_NONE) {
        if (now_ms < c->deadline_ms) return ALT111_WAIT;
        (void)alt111_control_complete(c, c->session, c->pending.request, 0, now_ms);
    }
    if (c->exhausted || now_ms < c->retry_at_ms) return ALT111_WAIT;
    if (!c->desired) {
        if (c->may_be_visible) type = ALT111_CMD_STOP;
    } else if (c->reacquiring == 1)
        type = ALT111_CMD_STOP;
    else if (!c->shown_ack || c->flip)
        type = ALT111_CMD_SHOW;
    else if (c->acknowledged_view != (int)c->desired_view)
        type = ALT111_CMD_VIEW;
    else if (c->keyframe_done != c->keyframe_wanted)
        type = ALT111_CMD_KEYFRAME;
    if (type == ALT111_CMD_NONE) return ALT111_WAIT;
    c->pending.type = type;
    c->pending.session = c->session;
    c->pending.request = ++c->sequence;
    c->pending.view = c->desired_view;
    c->pending.keyframe_demand = c->keyframe_wanted;
    c->pending.flip = type == ALT111_CMD_SHOW && c->flip;
    c->deadline_ms = after(now_ms, ALT111_COMMAND_TIMEOUT_MS);
    if (type == ALT111_CMD_SHOW)
        c->may_be_visible = 1;
    else if (type == ALT111_CMD_STOP)
        c->shown_ack = 0;
    *out = c->pending;
    return ALT111_OK;
}
