/* maneuver_render's idle sleep: a frame owed to a lost cluster window must not spin the loop. */
#include "../maneuver_render/idle_wait.h"
#include <stdio.h>

static int failures;
static void check(int got, int want, const char *what) {
    if (got == want) return;
    fprintf(stderr, "FAIL %s: %d ms, want %d\n", what, got, want);
    failures++;
}

int main(void) {
    /*                        rendered owed ready active heartbeat */
    check(render_idle_wait_ms(1, 0, 1, 1, 1000), 0, "after a drawn frame");
    check(render_idle_wait_ms(0, 1, 1, 0, 1000), 0, "owed frame with a surface is drawn at once");
    check(render_idle_wait_ms(0, 1, 0, 0, 1000), 100, "owed frame without a surface sleeps between retries");
    check(render_idle_wait_ms(0, 1, 0, 1, 40), 40, "the heartbeat still goes out on time");
    check(render_idle_wait_ms(0, 0, 1, 0, 1000), 500, "idle");
    check(render_idle_wait_ms(0, 0, 1, 1, 1000), 100, "transition running");
    check(render_idle_wait_ms(0, 0, 1, 0, 0), 1, "heartbeat due now never blocks forever or spins");
    if (failures) return 1;
    printf("render_idle_wait_test: owed, lost-window, idle and heartbeat waits PASS\n");
    return 0;
}
