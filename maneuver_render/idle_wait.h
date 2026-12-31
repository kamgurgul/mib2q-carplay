#ifndef MANEUVER_IDLE_WAIT_H
#define MANEUVER_IDLE_WAIT_H

/*
 * How long the render loop may sleep on the command socket after one iteration.
 * 0 = run the next iteration at once.
 *
 * A frame that is owed (dirty) is drawn without a sleep only while there is a
 * surface to draw on. With the window lost, the recreate is throttled and may
 * fail for a while: without a sleep the loop would retry as fast as the CPU
 * allows and log every attempt.
 */
#define RENDER_IDLE_WAIT_MAX_MS 500
#define RENDER_BUSY_WAIT_MAX_MS 100

static inline int render_idle_wait_ms(int rendered, int frame_owed, int surface_ready, int active, int heartbeat_ms) {
    int wait_ms = heartbeat_ms < RENDER_IDLE_WAIT_MAX_MS ? heartbeat_ms : RENDER_IDLE_WAIT_MAX_MS;
    if (rendered || (frame_owed && surface_ready)) return 0;
    if ((active || frame_owed) && wait_ms > RENDER_BUSY_WAIT_MAX_MS) wait_ms = RENDER_BUSY_WAIT_MAX_MS;
    return wait_ms > 0 ? wait_ms : 1;
}

#endif /* MANEUVER_IDLE_WAIT_H */
