/* Single-finger MMI touchpad movement produces speed-adaptive DPAD ticks.
 * Knob selection and touchscreen input use the stock DSI paths.
 * Java 1.4 / Foundation 1.1. Copyright (c) 2026 LuKa (@LuKa_dev). */
package com.luka.carplay.input;

import com.luka.carplay.framework.Log;

public class TouchpadController {

    private static final String TAG = "InputCtrl";

    /* --- DPAD tuning (touchpad units) ---
     *
     * The MMI touchpad reports roughly 0..1023 × 0..767.  Threshold
     * adapts to finger speed so the user gets
     *   — fast swipe  → ~150 u/tick (wide sweep, many items/stroke)
     *   — slow drag   → ~200 u/tick (precise, one item per deliberate
     *                                 finger motion; avoids double-
     *                                 jumping when the user is aiming).
     * Linear interpolation between the two regimes based on the
     * instantaneous per-sample speed (units per 100 ms).
     * DEAD_ZONE=30 swallows tiny wiggles before the first tick fires;
     * after arm, only the current adaptive threshold matters.
     *
     * Stock knows pads of 1024 and of 256 units (by keyboard type, see
     * AbstractTerminalModeConfiguration.getSquareTouchPadResolution).  A 256
     * pad is scaled to these units: unscaled, a full swipe earned one tick
     * (issue #126). */
    private static final int DPAD_THRESHOLD_FAST = 150;
    private static final int DPAD_THRESHOLD_SLOW = 200;
    /* Speed axis is "touchpad units per 100 ms" (integer; no doubles in
     * the hot path).  Samples arrive
     * every ~30 ms so speeds in the 30..400 range are typical. */
    private static final int SPEED_FAST = 300; /* ≥ → full sweep */
    private static final int SPEED_SLOW = 100; /* ≤ → full precision */
    private static final int DPAD_DEAD_ZONE = 30;
    private static final int FINE_RESOLUTION = 1024;
    private static final int COARSE_RESOLUTION = 256;

    /* Key codes the TouchSink knows how to translate back to Audi Key
     * objects.  Values are intentionally not the internal getKeyId()
     * numbers — the DSI patch owns the mapping, we just name the
     * semantic direction. */
    public static final int KEY_DPAD_LEFT = 1;
    public static final int KEY_DPAD_RIGHT = 2;
    public static final int KEY_DPAD_UP = 3;
    public static final int KEY_DPAD_DOWN = 4;

    /* ============================================================
     * TouchSink — implemented by the DSI patch.  Routes dpad button
     * events back through the stock DSI bridge's postButtonEvent.
     * ============================================================ */
    public interface TouchSink {
        /**
         * DPAD tick — KEY_DPAD_* constant above. The sink emits a press/release pair back-to-back; the controller never
         * distinguishes the two phases, they're implementation detail of the DSI bridge's postButtonEvent.
         */
        void postDpad(int keyCode);
    }

    /* ============================================================
     * Singleton
     * ============================================================ */
    private static final TouchpadController INSTANCE = new TouchpadController();

    public static TouchpadController getInstance() {
        return INSTANCE;
    }

    private TouchpadController() {}

    /* ============================================================
     * State (access synchronised on 'this')
     * ============================================================ */
    private TouchSink sink;

    /* touchpad anchor for relative dpad accumulation */
    private int lastTpX = 0;
    private int lastTpY = 0;
    private int prevCount = 0; /* previous finger count */

    /* dpad accumulators — signed; |accum| > threshold → emit tick */
    private int accumDx = 0;
    private int accumDy = 0;
    private boolean dpadArmed = false; /* true after we've left DEAD_ZONE */
    private long lastSampleMs = 0; /* timestamp of prev one-finger sample */
    private int padScale = 1; /* raw coordinate -> 1024-unit pad */
    private boolean finePadSeen = false; /* a coordinate no 256 pad can send: stock's answer is wrong here */

    /* ============================================================
     * Wiring
     * ============================================================ */
    public synchronized void setTouchSink(TouchSink s) {
        resetTouchState();
        this.sink = s;
        if (s != null) {
            warnedDpad = false;
            refreshEnabled();
        }
    }

    /* Switch (GEM "Touchpad as D-pad ON / OFF"): with this marker the MMI touchpad goes to the
     * phone exactly as stock forwards it (raw touchpad input); read at every CarPlay start and
     * at every touchpad finger-down, so the menu applies from the next touch. */
    public static final String OFF_MARKER = "/mnt/app/carplay_touchpad_dpad.off";
    private static volatile boolean dpadEnabled = true;

    /** False: the caller forwards touchpad fingers the stock way instead of calling us. */
    public static boolean isDpadEnabled() {
        return dpadEnabled;
    }

    /** Re-reads the switch. Callers do this only at a gesture start, never mid-drag. */
    public static void refreshEnabled() {
        boolean on = true;
        try {
            on = !new java.io.File(OFF_MARKER).exists();
        } catch (Throwable t) {
            /* keep the default */
        }
        if (on != dpadEnabled) Log.i(TAG, "touchpad as D-pad " + (on ? "ON" : "OFF (stock touchpad input)"));
        dpadEnabled = on;
    }

    /* ============================================================
     * Public API — called from DSI patch
     * ============================================================ */

    /** Finger-down: stock's resolution of this pad. Anything but the coarse pad keeps the raw coordinates. */
    public synchronized void onGestureStart(int resolution) {
        padScale = resolution == COARSE_RESOLUTION && !finePadSeen ? FINE_RESOLUTION / COARSE_RESOLUTION : 1;
    }

    public synchronized void onOneFinger(int rawX, int rawY) {
        if (padScale != 1 && (rawX > COARSE_RESOLUTION || rawY > COARSE_RESOLUTION)) {
            finePadSeen = true;
            padScale = 1;
            prevCount = 0; /* anchor again in raw units */
            Log.w(TAG, "touchpad reports " + rawX + "/" + rawY + " on a 256-unit pad: coordinates not scaled");
        }
        int tpX = rawX * padScale;
        int tpY = rawY * padScale;
        long now = System.currentTimeMillis();

        if (prevCount != 1) {
            /* Entering one-finger.  Anchor without emit; reset
             * accumulators so previous drift doesn't leak in. */
            lastTpX = tpX;
            lastTpY = tpY;
            prevCount = 1;
            accumDx = 0;
            accumDy = 0;
            dpadArmed = false;
            lastSampleMs = now;
            return;
        }

        int dx = tpX - lastTpX;
        int dy = tpY - lastTpY;
        lastTpX = tpX;
        lastTpY = tpY;

        /* Dominant axis per sample: a vertical swipe with a little sideways drift must not
         * build up accumDx into a phantom left/right at the end of a list
         * (luka-dev MHI2Q-2026-10-29). */
        if ((dx < 0 ? -dx : dx) >= (dy < 0 ? -dy : dy)) accumDx += dx;
        else accumDy += dy;

        /* DEAD_ZONE gate: suppress emits until the cumulative drift
         * since touch-down exceeds it on either axis.  Once armed,
         * subsequent ticks use only the adaptive threshold. */
        if (!dpadArmed) {
            int absX = accumDx < 0 ? -accumDx : accumDx;
            int absY = accumDy < 0 ? -accumDy : accumDy;
            if (absX < DPAD_DEAD_ZONE && absY < DPAD_DEAD_ZONE) {
                lastSampleMs = now;
                return;
            }
            dpadArmed = true;
        }

        /* Adaptive threshold: compute speed from THIS sample's delta
         * and time.  Per-sample only — no EMA, no history window —
         * because CarPlay element-picking needs responsive feedback
         * to finger speed change; a smoothed speed would lag the
         * user's intent by one or two samples.
         *
         * Units-per-100-ms is chosen to keep integer arithmetic in
         * the same scale as the thresholds (150..200), so the linear
         * interpolation reads naturally. */
        int dtMs = (int) (now - lastSampleMs);
        if (dtMs <= 0) dtMs = 1;
        /* Clamp long gaps: if the touchpad driver held a sample back
         * (e.g. during OS jank), we don't want that to register as
         * "very slow" and force max precision on a fast gesture. */
        if (dtMs > 200) dtMs = 200;
        int stepDist = (dx < 0 ? -dx : dx) + (dy < 0 ? -dy : dy);
        int speed = stepDist * 100 / dtMs;
        lastSampleMs = now;

        int threshold;
        if (speed >= SPEED_FAST) {
            threshold = DPAD_THRESHOLD_FAST;
        } else if (speed <= SPEED_SLOW) {
            threshold = DPAD_THRESHOLD_SLOW;
        } else {
            /* Linear interp: threshold = FAST + (SLOW−FAST) * (1 − t)
             * where t = (speed − SLOW) / (FAST − SLOW). */
            int range = SPEED_FAST - SPEED_SLOW;
            int pos = speed - SPEED_SLOW;
            int bonus = (range - pos) * (DPAD_THRESHOLD_SLOW - DPAD_THRESHOLD_FAST) / range;
            threshold = DPAD_THRESHOLD_FAST + bonus;
        }

        /* Emit as many ticks as the accumulators earned.  Loop so a
         * fast swipe across the whole pad can traverse several items
         * in one sample.  Threshold is fixed for this loop iteration
         * even though each emit subtracts from the accumulator — the
         * speed belongs to THIS sample, not the stride we're walking. */
        while (true) {
            int absX = accumDx < 0 ? -accumDx : accumDx;
            int absY = accumDy < 0 ? -accumDy : accumDy;
            if (absX < threshold && absY < threshold) break;
            if (absX >= threshold) {
                if (accumDx < 0) {
                    emitDpad(KEY_DPAD_LEFT);
                    accumDx += threshold;
                } else {
                    emitDpad(KEY_DPAD_RIGHT);
                    accumDx -= threshold;
                }
            }
            if (absY >= threshold) {
                if (accumDy < 0) {
                    emitDpad(KEY_DPAD_UP);
                    accumDy += threshold;
                } else {
                    emitDpad(KEY_DPAD_DOWN);
                    accumDy -= threshold;
                }
            }
        }
    }

    public synchronized void onTouchEnd() {
        resetTouchState();
    }

    /* ============================================================
     * Private helpers
     * ============================================================ */

    private void resetTouchState() {
        lastTpX = 0;
        lastTpY = 0;
        prevCount = 0;
        accumDx = 0;
        accumDy = 0;
        dpadArmed = false;
        lastSampleMs = 0;
    }

    private void emitDpad(int key) {
        if (sink != null) {
            sink.postDpad(key);
        } else {
            warnNullSinkOnce();
        }
    }

    /* Null-sink warning — once per sink reset, so a silent drop isn't
     * invisible in the log. */
    private boolean warnedDpad = false;

    private void warnNullSinkOnce() {
        if (!warnedDpad) {
            warnedDpad = true;
            Log.w(
                    TAG,
                    "TouchSink not installed yet; dropping dpad event. " + "DSI patch constructor may not have run.");
        }
    }
}
