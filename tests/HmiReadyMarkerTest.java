package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import java.io.File;
import java.io.FileInputStream;

/**
 * The wireless-daemon's HMI-ready marker: a timestamp line, rewritten on re-init, removed on deinit, and no exception
 * into the HMI lifecycle when /tmp cannot be written.
 */
public final class HmiReadyMarkerTest {
    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    static String read(File f) throws Exception {
        FileInputStream in = new FileInputStream(f);
        try {
            byte[] b = new byte[64];
            int n = in.read(b);
            return n < 0 ? "" : new String(b, 0, n, "ISO-8859-1");
        } finally {
            in.close();
        }
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        check(
                "/tmp/carplay_hmi_ready".equals(HmiReadyMarker.DEFAULT_PATH),
                "the daemon's HmiStartupGate reads /tmp/carplay_hmi_ready");
        File root = new File(args[0]);
        root.mkdirs();
        File marker = new File(root, "carplay_hmi_ready");
        marker.delete();
        try {
            HmiReadyMarker.setPathForTest(marker.getPath());
            HmiReadyMarker.clear();
            check(!marker.exists(), "clear without a marker creates nothing");

            long before = System.currentTimeMillis();
            HmiReadyMarker.publish();
            check(marker.exists(), "init must publish the marker");
            String text = read(marker);
            check(text.endsWith("\n"), "one line: " + text);
            long stamp = Long.parseLong(text.trim());
            check(stamp >= before && stamp <= System.currentTimeMillis(), "timestamp " + stamp);

            HmiReadyMarker.publish();
            check(marker.exists() && read(marker).endsWith("\n"), "a re-init rewrites the marker");

            HmiReadyMarker.clear();
            check(!marker.exists(), "deinit must remove the marker");

            File unwritable = new File(new File(root, "missing-dir"), "carplay_hmi_ready");
            HmiReadyMarker.setPathForTest(unwritable.getPath());
            HmiReadyMarker.publish();
            HmiReadyMarker.clear();
            check(!unwritable.exists(), "an unwritable path is skipped without an exception");
        } finally {
            HmiReadyMarker.setPathForTest(null);
            marker.delete();
        }
        System.out.println("HmiReadyMarkerTest: OK");
    }
}
