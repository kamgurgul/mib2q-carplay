package com.luka.carplay.input;

import com.luka.carplay.framework.Log;

/**
 * Touch cursor switches, as marker files written by the GEM menu (default: cursor off, so the touchpad stays a D-pad).
 *
 * <ul>
 *   <li>{@link #CURSOR_MARKER} present: the touchpad drives the cursor ring on the CarPlay screen. Read once per
 *       CarPlay session, because a cursor session also tells the phone it has a touchscreen (see {@code
 *       CarplayDSILifecycleController.startService}); a change applies from the next connection.
 *   <li>{@link #SPEED_FILE}: cursor speed 0 = very slow, 1 = slow, 2 = normal (default), 3 = fast. Re-read at every
 *       touchpad finger-down.
 * </ul>
 *
 * The cursor also needs the patched touchpad widget (tools/java/TouchpadWidgetPatch.java), which leaves {@link
 * #WIDGET_PATCHED} in the jar. Without it the touchpad events never reach the cursor, so the cursor stays off and the
 * D-pad keeps working.
 */
public final class TouchCursorSettings {
    private static final String TAG = "TouchCursor";
    public static final String CURSOR_MARKER = "/mnt/app/carplay_touch_cursor";
    public static final String SPEED_FILE = "/mnt/app/carplay_touch_cursor_speed";
    static final String WIDGET_PATCHED = "/com/luka/carplay/input/touchpad_widget.patched";

    /** Same gains as luka-dev's Cursor Speed setting (Very Slow, Slow, Normal, Fast). */
    private static final double[] GAINS = {0.36, 0.54, 0.72, 0.96};

    private static final int SPEED_DEFAULT = 2;

    private static volatile boolean cursorSession;
    private static volatile int speed = SPEED_DEFAULT;

    private TouchCursorSettings() {}

    /** True for a CarPlay session started with the cursor switched on. */
    public static boolean isCursorMode() {
        return cursorSession;
    }

    /** Same as {@link #isCursorMode()}; reads better at the DSI touch seam. */
    public static boolean isCursorSession() {
        return cursorSession;
    }

    public static double gain() {
        int i = speed;
        return GAINS[i >= 0 && i < GAINS.length ? i : SPEED_DEFAULT];
    }

    /** At CarPlay session start: decides whether this session uses the cursor. */
    public static synchronized boolean refreshForSession() {
        boolean wanted = exists(CURSOR_MARKER);
        boolean patched = TouchCursorSettings.class.getResource(WIDGET_PATCHED) != null;
        cursorSession = wanted && patched;
        refresh();
        Log.i(
                TAG,
                "session: touchpad "
                        + (cursorSession ? "cursor" : "D-pad")
                        + (wanted && !patched
                                ? " (cursor switched on, but the touchpad widget is not patched" + " for this firmware)"
                                : "")
                        + ", cursor speed "
                        + speed);
        return cursorSession;
    }

    /** At a touchpad finger-down: re-reads the speed. Returns true when it changed. */
    public static synchronized boolean refresh() {
        int s = parseSpeed(readFirstLine(SPEED_FILE));
        boolean changed = s != speed;
        if (changed) Log.i(TAG, "cursor speed " + s);
        speed = s;
        return changed;
    }

    /** At session end: the next session decides again. */
    public static void endSession() {
        cursorSession = false;
    }

    static int parseSpeed(String text) {
        if (text == null) return SPEED_DEFAULT;
        String t = text.trim();
        if (t.length() != 1) return SPEED_DEFAULT;
        int v = t.charAt(0) - '0';
        return v >= 0 && v < GAINS.length ? v : SPEED_DEFAULT;
    }

    private static boolean exists(String path) {
        try {
            return new java.io.File(path).exists();
        } catch (Throwable t) {
            return false;
        }
    }

    private static String readFirstLine(String path) {
        java.io.BufferedReader r = null;
        try {
            java.io.File f = new java.io.File(path);
            if (!f.exists()) return null;
            r = new java.io.BufferedReader(new java.io.FileReader(f));
            return r.readLine();
        } catch (Throwable t) {
            return null;
        } finally {
            if (r != null) {
                try {
                    r.close();
                } catch (java.io.IOException ignored) {
                }
            }
        }
    }
}
