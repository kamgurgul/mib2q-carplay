/* Tells the wireless-daemon that the HMI can take a CarPlay session.
 *
 * CarplayDSILifecycleController.init() runs once per TerminalMode bundle start
 * (TerminalModeActivator.start -> TerminalModeApplication.init -> every component's init(),
 * CarPlayDSIManager among them), and startDSI() there opens the DSICarplay service tracker and
 * registers the HMI's DSICarplay listener. The daemon holds its cold-boot connect until it sees
 * this marker or the stock /tmp/startupFinishedFlag (on some units only ~60 s after boot), or
 * its 35 s fallback runs out.
 *
 * Staleness: /tmp is a RAM disk, so a reboot always starts without the marker, and deinit()
 * (bundle stop) removes it. Only an HMI crash without a reboot can leave it behind. The daemon
 * reads it only while its startup gate is closed, the first 35 s of a bridge session; the gate
 * of a session already running stays open across an HMI restart anyway. A stale marker matters
 * only if the btstack bridge reconnects while the HMI is down, and then costs what the 35 s
 * fallback would a little later.
 *
 * Java 1.4 / Foundation 1.1. Never throws.
 * Copyright (c) 2026; SPDX-License-Identifier: GPL-3.0-or-later
 */
package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import java.io.File;
import java.io.FileOutputStream;

public final class HmiReadyMarker {
    private static final String TAG = "HmiReadyMarker";
    public static final String DEFAULT_PATH = "/tmp/carplay_hmi_ready";
    private static volatile String path = DEFAULT_PATH;

    private HmiReadyMarker() {}

    /** Test seam: null restores the default path. */
    public static void setPathForTest(String p) {
        path = p != null ? p : DEFAULT_PATH;
    }

    /** The HMI's DSICarplay controller is listening: write "<epoch ms>\n". */
    public static void publish() {
        String target = path;
        FileOutputStream out = null;
        try {
            /* /tmp (/dev/shmem) refuses rename(); the daemon only checks that the file exists. */
            out = new FileOutputStream(target);
            out.write((System.currentTimeMillis() + "\n").getBytes("ISO-8859-1"));
            out.flush();
            Log.i(TAG, "HMI CarPlay controller ready: " + target);
        } catch (Throwable t) {
            Log.w(TAG, "cannot write " + target + ": " + t);
        } finally {
            try {
                if (out != null) out.close();
            } catch (Throwable t) {
                /* ignore */
            }
        }
    }

    /** The controller stops listening: remove the marker so a re-init publishes a fresh one. */
    public static void clear() {
        String target = path;
        try {
            File f = new File(target);
            if (f.exists() && !f.delete()) Log.w(TAG, "cannot remove " + target);
        } catch (Throwable t) {
            Log.w(TAG, "cannot remove " + target + ": " + t);
        }
    }
}
