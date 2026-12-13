/*
 * Drops stale wireless Android Auto / CarLife entries from the MMI's saved smartphone list.
 *
 * The stock HMI keeps every smartphone it has seen (TMDevice: SI address + phone type + name +
 * disclaimer state) in its own storage (StreamableStorageContainer 1008), restores them all at
 * every start (DeviceManager.readAndInitDevicesFromStorage) and has no way to delete one. While
 * the SI adapter announced wireless Android Auto with the CarLife method bit (head-unit saves
 * 024-026), the MMI saved the phone as a Baidu CarLife device, next to "Android Auto" entries
 * from the failed attempts. SI itself forgets them; the MMI list kept showing them.
 *
 * The patched restore filter (de.audi.app.terminalmode.device.DeviceManager$2) asks keep() for
 * each saved entry. Dropped entries are not restored, and the stock TMDeviceStorekeeper rewrites
 * the storage from the restored list as soon as it attaches, so they are gone for good.
 *   - always: CarLife entries named "Android Auto" (only that adapter bug made them);
 *   - once (first HMI start with this build, remembered by a marker in /mnt/persist/carplay):
 *     every CarLife entry, and Android Auto entries named "Android Auto" (the wireless daemon's
 *     name for wireless phones) or "Android". A phone that comes back is added again by the
 *     stock code; the MMI then asks for the Android Auto disclaimer once more.
 * CarPlay entries and wired Android phones saved under their own model name are kept.
 *
 * Java 1.4 / Foundation 1.1. Never throws into the HMI: on any error the entry is kept.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import java.io.File;
import java.io.FileOutputStream;

public final class SavedPhoneListCleanup {
    private static final String TAG = "PhoneList";
    public static final String DEFAULT_MARKER_PATH = "/mnt/persist/carplay/hmi_phone_list_cleanup.v1";

    /** Device name the wireless daemon gives every wireless Android Auto phone in SI. */
    static final String WIRELESS_AA_NAME = "Android Auto";

    static final String GENERIC_ANDROID_NAME = "Android";
    static final String TYPE_ANDROID_AUTO = "ANDROIDAUTO2";
    static final String TYPE_CARLIFE = "CARLIFE";

    private static final Object LOCK = new Object();
    private static String markerPath = DEFAULT_MARKER_PATH;

    /** Null until the first saved entry of this HMI start is seen. */
    private static Boolean oneShot;

    private SavedPhoneListCleanup() {}

    /**
     * Whether a saved MMI smartphone entry should be restored.
     *
     * @param type stock SmartphoneType name (CARPLAY, ANDROIDAUTO2, CARLIFE, UNKNOWN)
     */
    public static boolean keep(String type, String name) {
        boolean keep = true;
        try {
            keep = decide(type, name, oneShotThisStart());
        } catch (Throwable e) {
            /* keep the stock behaviour */
        }
        return keep;
    }

    /** Pure rule; see the class comment. */
    static boolean decide(String type, String name, boolean oneShot) {
        boolean carlife = TYPE_CARLIFE.equals(type);
        boolean wirelessName = WIRELESS_AA_NAME.equals(name);
        if (carlife && wirelessName) return false;
        if (!oneShot) return true;
        if (carlife) return false;
        return !(TYPE_ANDROID_AUTO.equals(type) && (wirelessName || GENERIC_ANDROID_NAME.equals(name)));
    }

    /**
     * True for every entry of the first HMI start that finds no marker. The marker is written before the first entry is
     * dropped; when it cannot be written the one-time cleanup is skipped, so it can never repeat at every start.
     */
    static boolean oneShotThisStart() {
        synchronized (LOCK) {
            if (oneShot == null) {
                boolean run = false;
                File marker = new File(markerPath);
                if (!marker.exists()) {
                    run = writeMarker(marker);
                    Log.w(
                            TAG,
                            run
                                    ? "one-time cleanup of stale Android Auto/CarLife entries"
                                    : "cannot write " + markerPath + "; one-time cleanup skipped");
                }
                oneShot = run ? Boolean.TRUE : Boolean.FALSE;
            }
            return oneShot.booleanValue();
        }
    }

    private static boolean writeMarker(File marker) {
        FileOutputStream out = null;
        try {
            File dir = marker.getParentFile();
            if (dir != null && !dir.isDirectory()) dir.mkdirs();
            out = new FileOutputStream(marker);
            out.write(("cleaned " + System.currentTimeMillis() + "\n").getBytes("ISO-8859-1"));
            out.close();
            out = null;
            return marker.exists();
        } catch (Throwable e) {
            return false;
        } finally {
            if (out != null)
                try {
                    out.close();
                } catch (Throwable e) {
                    /* ignore */
                }
        }
    }

    /** Test hook: point the marker elsewhere and forget this start's decision. */
    public static void resetForTest(String path) {
        synchronized (LOCK) {
            markerPath = path == null ? DEFAULT_MARKER_PATH : path;
            oneShot = null;
        }
    }
}
