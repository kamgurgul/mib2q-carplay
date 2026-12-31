package com.luka.carplay.core;

import com.luka.carplay.connectivity.CarPlayBtProfileGuard;
import com.luka.carplay.connectivity.CarPlaySettingsServer;
import com.luka.carplay.connectivity.CarPlaySettingsUi;
import com.luka.carplay.framework.Log;

import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.device.TMDevice;
import de.audi.app.terminalmode.device.TMDeviceControl;
import de.audi.app.terminalmode.dsi.carplay.CarplayDSILifecycleController;
import de.audi.atip.utils.generics.GIterator;
import de.audi.atip.utils.generics.GList;
import de.audi.atip.utils.statemachine.StateMachine;

import org.dsi.ifc.smartphoneintegration.Device;

import java.io.BufferedReader;
import java.io.File;
import java.io.FileInputStream;
import java.io.InputStreamReader;
import java.util.Hashtable;

/**
 * Presentation, initial checkbox defaults, and USB CarPlay handover / charge-only policy. SI owns identities,
 * availability and connection methods.
 */
public final class TransportDevicePolicy {
    private static final String TAG = "TransportPolicy";

    /** Matches stock DeviceManager.getSmartphoneTypes: CARPLAY (2) | CARPLAYVERIFIED (4). */
    private static final int CARPLAY_MASK = 6;

    private static final int USB = 1;
    private static final int WLAN = 2;
    private static final int REMEMBER_CHOICE = 3200034;
    private static final String WIRELESS_ADDR_PREFIX = "bt:";
    private static final String WIRELESS_AA_PREFIX = "aa:";
    private static final String POLICY_PATH = "/mnt/persist/carplay/wireless_policy.conf";
    private static final Hashtable transports = new Hashtable();
    private static volatile String policyPathOverride;
    private static String cachedPolicyPath;
    private static long cachedPolicyMtime = -1L;
    private static long cachedPolicyLen = -1L;
    private static Hashtable cachedKnown = new Hashtable();
    private static Hashtable cachedDenied = new Hashtable();
    private static Hashtable cachedAllWireless = new Hashtable();
    private static Hashtable cachedDigestToBtKey = new Hashtable();
    private static final Hashtable forgottenTombstones = new Hashtable();
    private static final long FORGOTTEN_TOMBSTONE_MS = 15000L;
    private static final int MAX_FORGOTTEN_TOMBSTONES = 64;

    // RFC 1321 MD5 constants for matching stock SI DataProxy::addUniqueID (0x16EEF4):
    // MD5(uint16_le(vid=0x05ac) || uint16_le(pid=0x0000) || ascii_key).
    // Self-contained Java 1.4 implementation avoids JCA provider assumptions on J9 Foundation 1.1.
    private static final int[] MD5_SHIFT = {
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21
    };
    private static final int[] MD5_K = {
        0xd76aa478, 0xe8c7b756, 0x242070db, 0xc1bdceee,
        0xf57c0faf, 0x4787c62a, 0xa8304613, 0xfd469501,
        0x698098d8, 0x8b44f7af, 0xffff5bb1, 0x895cd7be,
        0x6b901122, 0xfd987193, 0xa679438e, 0x49b40821,
        0xf61e2562, 0xc040b340, 0x265e5a51, 0xe9b6c7aa,
        0xd62f105d, 0x02441453, 0xd8a1e681, 0xe7d3fbc8,
        0x21e1cde6, 0xc33707d6, 0xf4d50d87, 0x455a14ed,
        0xa9e3e905, 0xfcefa3f8, 0x676f02d9, 0x8d2a4c8a,
        0xfffa3942, 0x8771f681, 0x6d9d6122, 0xfde5380c,
        0xa4beea44, 0x4bdecfa9, 0xf6bb4b60, 0xbebfbc70,
        0x289b7ec6, 0xeaa127fa, 0xd4ef3085, 0x04881d05,
        0xd9d4d039, 0xe6db99e5, 0x1fa27cf8, 0xc4ac5665,
        0xf4292244, 0x432aff97, 0xab9423a7, 0xfc93a039,
        0x655b59c3, 0x8f0ccc92, 0xffeff47d, 0x85845dd1,
        0x6fa87e4f, 0xfe2ce6e0, 0xa3014314, 0x4e0811a1,
        0xf7537e82, 0xbd3af235, 0x2ad7d2bb, 0xeb86d391
    };
    private static final char[] HEX = "0123456789abcdef".toCharArray();

    private TransportDevicePolicy() {}

    /** Test hook: redirect wireless_policy.conf lookup (null restores default persist path). */
    public static synchronized void setPolicyPathForTest(String path) {
        policyPathOverride = path;
        cachedPolicyPath = null;
        cachedPolicyMtime = -1L;
        cachedPolicyLen = -1L;
        cachedKnown = new Hashtable();
        cachedDenied = new Hashtable();
        cachedAllWireless = new Hashtable();
        cachedDigestToBtKey = new Hashtable();
        forgottenTombstones.clear();
    }

    /**
     * Compute the 32-char lowercase hex MD5 that stock MHI2Q smartphone_integrator DataProxy::addUniqueID (0x16EEF4)
     * publishes as Device.deviceAddress for a WLAN phone: MD5(uint16_le(vid) || uint16_le(pid) || ISO-8859-1 key).
     * Wireless CarPlay uses VID 0x05ac / PID 0x0000; Wireless Android Auto (aa:) uses VID 0x18d1 / PID 0x2d00.
     */
    public static String siWirelessUniqueId(String key) {
        if (key == null || key.length() == 0) return null;
        if (key.length() >= 3 && key.substring(0, 3).equalsIgnoreCase(WIRELESS_AA_PREFIX)) {
            return siWirelessUniqueId(key, 0x18d1, 0x2d00);
        }
        return siWirelessUniqueId(key, 0x05ac, 0x0000);
    }

    private static String siWirelessUniqueId(String key, int vid, int pid) {
        if (key == null || key.length() == 0) return null;
        byte[] keyBytes;
        try {
            keyBytes = key.getBytes("ISO-8859-1");
        } catch (Throwable t) {
            return null;
        }
        int msgLen = 4 + keyBytes.length;
        int numBlocks = ((msgLen + 8) >>> 6) + 1;
        byte[] buf = new byte[numBlocks << 6];
        buf[0] = (byte) (vid & 0xff);
        buf[1] = (byte) ((vid >>> 8) & 0xff);
        buf[2] = (byte) (pid & 0xff);
        buf[3] = (byte) ((pid >>> 8) & 0xff);
        System.arraycopy(keyBytes, 0, buf, 4, keyBytes.length);
        buf[msgLen] = (byte) 0x80;
        long bitLen = ((long) msgLen) << 3;
        int lenOff = buf.length - 8;
        for (int i = 0; i < 8; i++) {
            buf[lenOff + i] = (byte) ((bitLen >>> (i << 3)) & 0xffL);
        }
        int a0 = 0x67452301;
        int b0 = 0xefcdab89;
        int c0 = 0x98badcfe;
        int d0 = 0x10325476;
        int[] m = new int[16];
        for (int blk = 0; blk < buf.length; blk += 64) {
            for (int j = 0; j < 16; j++) {
                int o = blk + (j << 2);
                m[j] =
                        (buf[o] & 0xff)
                                | ((buf[o + 1] & 0xff) << 8)
                                | ((buf[o + 2] & 0xff) << 16)
                                | ((buf[o + 3] & 0xff) << 24);
            }
            int a = a0, b = b0, c = c0, d = d0;
            for (int i = 0; i < 64; i++) {
                int f, g;
                if (i < 16) {
                    f = (b & c) | ((~b) & d);
                    g = i;
                } else if (i < 32) {
                    f = (d & b) | ((~d) & c);
                    g = (5 * i + 1) & 15;
                } else if (i < 48) {
                    f = b ^ c ^ d;
                    g = (3 * i + 5) & 15;
                } else {
                    f = c ^ (b | (~d));
                    g = (7 * i) & 15;
                }
                int tmp = a + f + MD5_K[i] + m[g];
                int s = MD5_SHIFT[i];
                int rot = (tmp << s) | (tmp >>> (32 - s));
                a = d;
                d = c;
                c = b;
                b = b + rot;
            }
            a0 += a;
            b0 += b;
            c0 += c;
            d0 += d;
        }
        char[] out = new char[32];
        int[] words = {a0, b0, c0, d0};
        int pos = 0;
        for (int w = 0; w < 4; w++) {
            int v = words[w];
            for (int b = 0; b < 4; b++) {
                int bv = (v >>> (b << 3)) & 0xff;
                out[pos++] = HEX[bv >>> 4];
                out[pos++] = HEX[bv & 0x0f];
            }
        }
        return new String(out);
    }

    private static void recordPolicyKey(Hashtable set, Hashtable digestMap, String key) {
        if (key == null) return;
        String trimmed = key.trim();
        if (trimmed.length() == 0) return;
        String lower = trimmed.toLowerCase();
        set.put(lower, Boolean.TRUE);
        if (digestMap != null) digestMap.put(lower, trimmed);
        String digest = siWirelessUniqueId(trimmed);
        if (digest != null) {
            set.put(digest, Boolean.TRUE);
            if (digestMap != null) digestMap.put(digest, trimmed);
        }
        if (trimmed.length() > 3
                && (trimmed.substring(0, 3).equalsIgnoreCase(WIRELESS_ADDR_PREFIX)
                        || trimmed.substring(0, 3).equalsIgnoreCase(WIRELESS_AA_PREFIX))) {
            String prefix = trimmed.substring(0, 3).toLowerCase();
            String canonical = prefix + trimmed.substring(3).toUpperCase();
            if (!canonical.equals(trimmed)) {
                String canonicalDigest = siWirelessUniqueId(canonical);
                if (canonicalDigest != null) {
                    set.put(canonicalDigest, Boolean.TRUE);
                    if (digestMap != null) digestMap.put(canonicalDigest, trimmed);
                }
            }
        }
    }

    private static void loadPolicyLocked(boolean force) {
        String override = policyPathOverride;
        String path = override != null ? override : POLICY_PATH;
        File file = new File(path);
        if (!file.isFile()) {
            cachedPolicyPath = path;
            cachedPolicyMtime = -1L;
            cachedPolicyLen = -1L;
            cachedKnown = new Hashtable();
            cachedDenied = new Hashtable();
            cachedAllWireless = new Hashtable();
            cachedDigestToBtKey = new Hashtable();
            return;
        }
        long mtime = file.lastModified();
        long len = file.length();
        if (!force && path.equals(cachedPolicyPath) && mtime == cachedPolicyMtime && len == cachedPolicyLen) {
            return;
        }
        Hashtable known = new Hashtable();
        Hashtable denied = new Hashtable();
        Hashtable all = new Hashtable();
        Hashtable digestMap = new Hashtable();
        BufferedReader reader = null;
        try {
            reader = new BufferedReader(new InputStreamReader(new FileInputStream(file), "ISO-8859-1"));
            String line;
            while ((line = reader.readLine()) != null) {
                line = line.trim();
                if (line.startsWith("denied=")) {
                    String k = line.substring(7).trim();
                    recordPolicyKey(denied, null, k);
                    recordPolicyKey(all, digestMap, k);
                } else if (line.startsWith("known=")) {
                    String k = line.substring(6).trim();
                    recordPolicyKey(known, null, k);
                    recordPolicyKey(all, digestMap, k);
                } else if (line.startsWith("last_used=")) {
                    String k = line.substring(10).trim();
                    recordPolicyKey(known, null, k);
                    recordPolicyKey(all, digestMap, k);
                }
            }
        } catch (Throwable t) {
            known = new Hashtable();
            denied = new Hashtable();
            all = new Hashtable();
            digestMap = new Hashtable();
        } finally {
            try {
                if (reader != null) reader.close();
            } catch (Throwable ignored) {
            }
        }
        cachedPolicyPath = path;
        cachedPolicyMtime = mtime;
        cachedPolicyLen = len;
        cachedKnown = known;
        cachedDenied = denied;
        cachedAllWireless = all;
        cachedDigestToBtKey = digestMap;
    }

    /**
     * True if {@code address} is recorded in wireless_policy.conf as known= or last_used= and NOT listed in denied=.
     * Matches both raw bt: keys and the 32-char MD5 uniqueID published by stock SI DataProxy::addUniqueID (0x16EEF4).
     */
    public static synchronized boolean isKnownWirelessAddress(String address) {
        if (address == null) return false;
        String target = address.trim().toLowerCase();
        if (target.length() == 0) return false;
        if (isForgottenAddress(target)) return false;
        loadPolicyLocked(true);
        if (cachedDenied.containsKey(target)) return false;
        return cachedKnown.containsKey(target);
    }

    /**
     * Never mutate the DSI object shared with other native/HMI listeners. Tracks USB vs WLAN transport per
     * deviceAddress while preserving clean device names (Connection Manager renders native Wi-Fi / USB icons via
     * SmartphoneTransportIcons).
     */
    public static synchronized Device presentation(Device source) {
        if (source == null) return null;
        boolean carplay = (source.connectionMethod & CARPLAY_MASK) != 0;
        if (source.deviceAddress != null && source.deviceAddress.length() > 0) {
            if (carplay && (source.connectionType == USB || source.connectionType == WLAN)) {
                if (transports.size() < 100 || transports.containsKey(source.deviceAddress)) {
                    transports.put(source.deviceAddress, new Integer(source.connectionType));
                }
            } else {
                transports.remove(source.deviceAddress);
            }
        }
        return new Device(
                source.deviceID,
                source.deviceName,
                source.connectionType,
                source.deviceAddress,
                source.connectionMethod);
    }

    /**
     * True if the device address belongs to Wireless CarPlay (recorded WLAN, bt: prefix, or SI addUniqueID MD5 hash
     * matching a persisted wireless_policy.conf entry).
     */
    public static synchronized boolean isWirelessAddress(String address) {
        if (address == null || address.length() == 0) return false;
        Integer transport = (Integer) transports.get(address);
        if (transport != null) return transport.intValue() == WLAN;
        if (address.length() >= 3
                && (address.substring(0, 3).equalsIgnoreCase(WIRELESS_ADDR_PREFIX)
                        || address.substring(0, 3).equalsIgnoreCase(WIRELESS_AA_PREFIX))) {
            return true;
        }
        if (address.length() == 32) {
            String lower = address.toLowerCase();
            loadPolicyLocked(false);
            if (cachedAllWireless.containsKey(lower)) return true;
            /* Force one reload on a miss: QNX lastModified() has 1s granularity, so a
             * same-second replacement of wireless_policy.conf with equal byte length could
             * otherwise stay hidden and misclassify Wireless CarPlay as wired. */
            loadPolicyLocked(true);
            return cachedAllWireless.containsKey(lower);
        }
        return false;
    }

    private static String extractAddress(String key) {
        if (key == null || key.length() == 0) return null;
        String marker = "address=";
        int start = key.indexOf(marker);
        if (start >= 0) {
            start += marker.length();
            int end = key.indexOf(',', start);
            if (end < 0) end = key.indexOf(']', start);
            return end > start ? key.substring(start, end) : key.substring(start);
        }
        return key;
    }

    /** Parse a CoMaRow COLUMN_KEY ("TMDeviceID [address=..., smartphoneType=...]") or raw address. */
    public static boolean isWirelessDeviceKey(String key) {
        String addr = extractAddress(key);
        return addr != null && isWirelessAddress(addr);
    }

    /** Show Delete for idle wireless phones while retaining stock USB and active-session properties. */
    public static boolean isSmartphonePropertyConnected(boolean isAttached, String addressOrKey, boolean isActive) {
        return isAttached && (isActive || resolveWirelessBtKey(addressOrKey) == null);
    }

    /** Resolve an SI uniqueID MD5 digest, COLUMN_KEY or raw peer to a validated aa: or bt: SDK key. */
    public static synchronized String resolveWirelessBtKey(String addressOrKey) {
        String addr = extractAddress(addressOrKey);
        if (addr == null) return null;
        String trimmed = addr.trim();
        String key = trimmed;
        if (trimmed.length() == 32) {
            String lower = trimmed.toLowerCase();
            loadPolicyLocked(false);
            key = (String) cachedDigestToBtKey.get(lower);
            if (key == null) {
                loadPolicyLocked(true);
                key = (String) cachedDigestToBtKey.get(lower);
            }
            // A previously removed phone may still have a saved HMI row and a trusted BT device.
            if (key == null) key = CarPlayBtProfileGuard.findSdkKeyForAddress(trimmed);
        }
        if (key == null || key.length() != 20) return null;
        String prefix = key.substring(0, 3).toLowerCase();
        if (!prefix.equals(WIRELESS_ADDR_PREFIX) && !prefix.equals(WIRELESS_AA_PREFIX)) return null;
        String mac = CarPlayBtProfileGuard.normalizeCanonicalMac(key.substring(3));
        return mac == null ? null : prefix + mac;
    }

    private static void pruneForgottenTombstonesLocked(long now) {
        if (forgottenTombstones.isEmpty()) return;
        java.util.Enumeration keys = forgottenTombstones.keys();
        java.util.Vector expired = null;
        while (keys.hasMoreElements()) {
            Object k = keys.nextElement();
            Long until = (Long) forgottenTombstones.get(k);
            if (until == null || now >= until.longValue()) {
                if (expired == null) expired = new java.util.Vector();
                expired.addElement(k);
            }
        }
        if (expired != null) {
            for (int i = 0; i < expired.size(); i++) {
                forgottenTombstones.remove(expired.elementAt(i));
            }
        }
        while (forgottenTombstones.size() > MAX_FORGOTTEN_TOMBSTONES - 3) {
            Object oldestKey = null;
            long oldestUntil = Long.MAX_VALUE;
            java.util.Enumeration rem = forgottenTombstones.keys();
            while (rem.hasMoreElements()) {
                Object k = rem.nextElement();
                Long u = (Long) forgottenTombstones.get(k);
                long uv = u != null ? u.longValue() : Long.MIN_VALUE;
                if (oldestKey == null || uv < oldestUntil) {
                    oldestKey = k;
                    oldestUntil = uv;
                }
            }
            if (oldestKey == null) break;
            forgottenTombstones.remove(oldestKey);
        }
    }

    private static synchronized void markForgotten(String addr, String btKey) {
        long now = System.currentTimeMillis();
        pruneForgottenTombstonesLocked(now);
        Long until = new Long(now + FORGOTTEN_TOMBSTONE_MS);
        if (addr != null && addr.length() > 0) {
            String lower = addr.trim().toLowerCase();
            forgottenTombstones.put(lower, until);
            cachedKnown.remove(lower);
        }
        if (btKey != null && btKey.length() > 0) {
            String lowerBt = btKey.trim().toLowerCase();
            forgottenTombstones.put(lowerBt, until);
            cachedKnown.remove(lowerBt);
            String md5 = siWirelessUniqueId(btKey);
            if (md5 != null) {
                forgottenTombstones.put(md5, until);
                cachedKnown.remove(md5);
            }
        }
    }

    private static synchronized void clearForgotten(String addr) {
        if (addr == null || addr.length() == 0) return;
        String lower = addr.trim().toLowerCase();
        forgottenTombstones.remove(lower);
        String btKey = resolveWirelessBtKey(addr);
        if (btKey != null) {
            forgottenTombstones.remove(btKey.trim().toLowerCase());
            String md5 = siWirelessUniqueId(btKey);
            if (md5 != null) forgottenTombstones.remove(md5);
        }
    }

    private static synchronized boolean isForgottenAddress(String addr) {
        if (addr == null || addr.length() == 0) return false;
        String lower = addr.trim().toLowerCase();
        Long until = (Long) forgottenTombstones.get(lower);
        if (until == null) return false;
        if (System.currentTimeMillis() >= until.longValue()) {
            forgottenTombstones.remove(lower);
            return false;
        }
        return true;
    }

    private static synchronized boolean isForgottenDevice(TMDevice device) {
        if (device == null || !(device.isCarplayDevice() || device.isAndroidAutoDevice())) return false;
        return isForgottenAddress(device.getUniqueID().address);
    }

    /**
     * Both MMI menus dispatch deleteFromPersistence. Stock only resets approval for an attached idle phone, and
     * deleting a detached row alone leaves the wireless reconnect policy intact.
     */
    public static boolean interceptAttachedDelete(
            TMDeviceControl.IDeviceControlToDeviceManager deviceManager, TMDeviceControl control) {
        if (control == null || deviceManager == null) return false;
        TMDevice device = control.getTmDevice();
        if (device == null || !(device.isCarplayDevice() || device.isAndroidAutoDevice())) return false;
        TMDevice.ConnectionState cs = device.connectionState();
        if (cs != TMDevice.ConnectionState.ATTACHED && cs != TMDevice.ConnectionState.NOT_ATTACHED) return false;
        String addr = device.getUniqueID().address;
        String key = resolveWirelessBtKey(addr);
        if (key == null || !key.startsWith(device.isCarplayDevice() ? WIRELESS_ADDR_PREFIX : WIRELESS_AA_PREFIX))
            return false;
        markForgotten(addr, key);
        CarPlayBtProfileGuard.suppressNewProbeForMac(key);
        CarPlaySettingsServer.getInstance().sendEvent("forget_peer=" + key + "\n---\n");
        deviceManager.deleteMe(control);
        Log.i(TAG, "Forgot inactive wireless phone");
        return true;
    }

    private static synchronized boolean wireless(TMDevice device) {
        if (device == null || !device.isCarplayDevice()) return false;
        return isWirelessAddress(device.getUniqueID().address);
    }

    /* SI -> HMI DSI connection states (TMDeviceControl.setConnectionStateByDSIState). */
    public static final int DSI_STATE_DISCONNECTED = 0;
    public static final int DSI_STATE_CONNECTED = 1;
    public static final int DSI_STATE_STARTED = 2;
    public static final int DSI_STATE_STOPPED = 3;
    /* Stock TMDeviceControl$SM message codes sent for DSI CONNECTED (1) and STARTED (2). */
    private static final int SM_MSG_CONNECTED = 5;
    private static final int SM_MSG_STARTED = 6;

    /** Wireless TMDeviceControl -> Integer last SI DSI state while SI reports a live session. */
    private static final Hashtable liveDsiStates = new Hashtable();

    /** Wireless TMDeviceControl -> its stock StateMachine (captured inside TMDeviceControl). */
    private static final Hashtable controlMachines = new Hashtable();

    public static boolean isReadyForConnectState(Object state) {
        return state != null && state.getClass().getName().endsWith("$ReadyForConnect");
    }

    /**
     * SI reported STARTED while HMI already fell back to ReadyForConnect (stock ActivatingSubsystem 10 s timeout, e.g.
     * dio_manager admitted before uap0 was up). Stock ReadyForConnect has no connectionStateStarted(), so STARTED is
     * dropped and CarPlay streams with no HMI screen.
     */
    public static boolean shouldReplayConnectedBeforeStarted(
            int dsiState, boolean readyForConnect, boolean wirelessCarPlay) {
        return wirelessCarPlay && readyForConnect && dsiState == DSI_STATE_STARTED;
    }

    /**
     * Manual/auto activation in ReadyForConnect while SI already owns a live session for this phone: stock Connecting
     * would call DSI.connectDevice, which SI ignores for its active device, and then expire CONNECTING_TIMEOUT (30 s)
     * and drop CarPlay.
     */
    public static boolean shouldResumeLiveSession(int lastDsiState, boolean readyForConnect, boolean wirelessCarPlay) {
        return wirelessCarPlay
                && readyForConnect
                && (lastDsiState == DSI_STATE_CONNECTED || lastDsiState == DSI_STATE_STARTED);
    }

    private static boolean inReadyForConnect(StateMachine sm) {
        try {
            return sm != null && isReadyForConnectState(sm.getCurrentState());
        } catch (Throwable t) {
            return false;
        }
    }

    /**
     * Inserted at the top of stock TMDeviceControl.setConnectionStateByDSIState(int). The stock switch still runs
     * afterwards, so a replayed CONNECTED is queued before its STARTED.
     */
    public static void observeDsiConnectionState(TMDeviceControl control, StateMachine sm, int state) {
        if (control == null || sm == null) return;
        TMDevice device = control.getTmDevice();
        if (!wireless(device)) {
            liveDsiStates.remove(control);
            controlMachines.remove(control);
            return;
        }
        if (state == DSI_STATE_CONNECTED || state == DSI_STATE_STARTED) {
            liveDsiStates.put(control, new Integer(state));
            controlMachines.put(control, sm);
        } else {
            liveDsiStates.remove(control);
            controlMachines.remove(control);
        }
        if (shouldReplayConnectedBeforeStarted(state, inReadyForConnect(sm), true)) {
            Log.i(
                    TAG,
                    "SI STARTED while HMI is in ReadyForConnect for "
                            + device.getUniqueID().address
                            + "; replaying CONNECTED -> ActivatingSubsystem");
            sm.sendMessage(SM_MSG_CONNECTED);
        }
    }

    /** Inserted at the top of stock ReadyForConnect.activate(). True = handled (skip Connecting). */
    public static boolean interceptReadyActivate(TMDeviceControl control) {
        if (control == null) return false;
        TMDevice device = control.getTmDevice();
        if (!wireless(device)) return false;
        Integer last = (Integer) liveDsiStates.get(control);
        StateMachine sm = (StateMachine) controlMachines.get(control);
        if (last == null || sm == null) return false;
        int lastState = last.intValue();
        if (!shouldResumeLiveSession(lastState, inReadyForConnect(sm), true)) return false;
        Log.i(
                TAG,
                "Activation while SI session is live (DSI state "
                        + lastState
                        + ") for "
                        + device.getUniqueID().address
                        + "; resuming without DSI.connectDevice");
        sm.sendMessage(SM_MSG_CONNECTED);
        if (lastState == DSI_STATE_STARTED) {
            sm.sendMessage(SM_MSG_STARTED);
        }
        return true;
    }

    private static String normalizePhoneName(String name) {
        if (name == null) return "";
        String t = name.trim();
        if (t.length() == 0) return "";
        StringBuffer sb = new StringBuffer(t.length());
        boolean prevSpace = false;
        for (int i = 0; i < t.length(); i++) {
            char c = t.charAt(i);
            if (c == '\u2018' || c == '\u2019') c = '\'';
            if (Character.isWhitespace(c)) {
                if (!prevSpace) {
                    sb.append(' ');
                    prevSpace = true;
                }
            } else {
                sb.append(Character.toLowerCase(c));
                prevSpace = false;
            }
        }
        return sb.toString();
    }

    private static boolean isGenericPhoneName(String norm) {
        return norm.length() == 0
                || "iphone".equals(norm)
                || "apple iphone".equals(norm)
                || "apple inc.-iphone".equals(norm);
    }

    private static boolean samePhoneName(String a, String b) {
        String na = normalizePhoneName(a);
        String nb = normalizePhoneName(b);
        return !isGenericPhoneName(na) && na.equals(nb);
    }

    /**
     * True when a plugged-in wired USB CarPlay phone should take over from the currently active session. When Wireless
     * CarPlay is active, only auto-switch if the plugged-in USB phone shares the same unique address or has a matching
     * non-generic phone name (same phone -> wired handover; different phone, generic "iPhone", or unknown name -> keep
     * Wireless CarPlay running, USB charge-only).
     */
    public static boolean shouldHandoverToUsb(TMDevice usbDevice, TMDevice activeDevice) {
        if (!isWiredCarPlayDevice(usbDevice) || !CarPlaySettingsUi.isUsbCarPlayEnabled()) {
            return false;
        }
        de.audi.app.terminalmode.device.TMDeviceID activeUid = activeDevice != null ? activeDevice.getUniqueID() : null;
        if (activeDevice != null
                && activeDevice.isValid()
                && activeDevice.isCarplayDevice()
                && activeUid != null
                && isWirelessAddress(activeUid.address)) {
            de.audi.app.terminalmode.device.TMDeviceID usbUid = usbDevice.getUniqueID();
            String usbAddr = usbUid != null ? usbUid.address : null;
            if (usbAddr != null
                    && activeUid.address != null
                    && usbAddr.length() > 0
                    && usbAddr.equalsIgnoreCase(activeUid.address)) {
                return true;
            }
            return samePhoneName(activeDevice.getDevicename(), usbDevice.getDevicename());
        }
        return true;
    }

    /** True for a wired USB CarPlay iPhone (never WLAN / bt:, never Android Auto / MirrorLink). */
    public static synchronized boolean isWiredCarPlayDevice(TMDevice device) {
        if (device == null || !device.isCarplayDevice()) return false;
        return !isWirelessAddress(device.getUniqueID().address);
    }

    /** True for a wired USB Android Auto phone (never WLAN / aa:, never CarPlay / CarLife). */
    public static synchronized boolean isWiredAndroidAutoDevice(TMDevice device) {
        if (device == null || !device.isAndroidAutoDevice()) return false;
        return !isWirelessAddress(device.getUniqueID().address);
    }

    /**
     * Save 035: readyForActivation can fire for the departing wireless GAL row before SI removes it. SI ignores that
     * connect for two seconds, leaving the HMI in Connecting. Mirror that interval only on automatic activation of the
     * same phone. The daemon can still admit a fresh TCP connection and the user can still select a phone.
     */
    public static final class WirelessAaDisconnect {
        private String address;
        private long ended;

        public synchronized void released(TMDevice previous, long now) {
            if (previous != null && previous.isAndroidAutoDevice()) {
                String key = previous.getUniqueID().address;
                if (isWirelessAddress(key)) {
                    address = key;
                    ended = now;
                }
            }
        }

        public synchronized boolean suppress(TMDevice candidate, long now) {
            if (address == null) return false;
            if (now < ended || now - ended >= 2000L) {
                address = null;
                return false;
            }
            return candidate != null
                    && candidate.isAndroidAutoDevice()
                    && address.equalsIgnoreCase(candidate.getUniqueID().address);
        }
    }

    /**
     * True when USB CarPlay is disabled (charge-only mode) and this is a wired USB CarPlay iPhone: ignore
     * auto-activation without calling SI.disconnectDevice (no iPod).
     */
    public static boolean shouldIgnoreAutoActivation(TMDevice device) {
        if (isForgottenDevice(device)) return true;
        return isWiredCarPlayDevice(device) && !CarPlaySettingsUi.isUsbCarPlayEnabled();
    }

    /**
     * Intercepts manual Connection Manager tap in TMInterAppHandler.tryToActivateDevice: - Wired USB CarPlay while USB
     * CarPlay = Off: ignore so tapping a charging iPhone never kills an active Wireless CarPlay session or hangs HMI
     * for 30 s. - Already-known Wireless CarPlay phone: mark DISCLAIMER_ACCEPTED + stored and activate directly without
     * re-showing the first-time disclaimer dialog.
     */
    public static boolean interceptManualActivation(TMDeviceControl control) {
        if (control == null) return false;
        TMDevice device = control.getTmDevice();
        if (device == null) return false;
        if (shouldIgnoreAutoActivation(device)) {
            if (isWiredCarPlayDevice(device)) {
                Log.i(TAG, "Ignoring manual USB CarPlay tap while USB CarPlay is disabled (charge-only)");
            }
            return true;
        }
        if (wireless(device)) {
            clearForgotten(device.getUniqueID().address);
        }
        if (wireless(device)
                && CarPlaySettingsUi.isWirelessCarPlayEnabled()
                && isKnownWirelessAddress(device.getUniqueID().address)) {
            Log.i(TAG, "Direct manual activation for known wireless device " + device.getUniqueID().address);
            control.setUserAcceptState(TMDevice.UserAcceptState.DISCLAIMER_ACCEPTED)
                    .setStoreUserAcceptState(true)
                    .activateDevice();
            return true;
        }
        return false;
    }

    /**
     * True when NewDeviceHMIHandler must NOT flash the "Do you want to activate CarPlay? Yes/No" popup: - Wired USB
     * CarPlay while USB CarPlay is disabled (charge-only mode). - Already-known Wireless CarPlay phone (in
     * wireless_policy.conf known=/last_used= and not denied=) while Wireless CarPlay is enabled: wireless-daemon
     * activates it directly via SI_ACTIVATE_PHONE, so HMI's INITIAL-state popup would otherwise flash briefly on
     * reboot.
     */
    public static boolean shouldIgnoreNewDevicePopup(TMDevice device) {
        if (shouldIgnoreAutoActivation(device)) return true;
        if (wireless(device)
                && CarPlaySettingsUi.isWirelessCarPlayEnabled()
                && isKnownWirelessAddress(device.getUniqueID().address)) {
            Log.i(
                    TAG,
                    "Suppressing repeat CarPlay activation popup for known wireless device "
                            + device.getUniqueID().address);
            return true;
        }
        return false;
    }

    /**
     * Called from AutomaticDeviceActivator$EventListener.readyForActivation when another TerminalMode device is already
     * active (e.g. Wireless CarPlay running when USB is plugged in). Stock called deactivateDevice() ->
     * SI.disconnectDevice(usbId) -> SI released the iPhone to media (iPod), stealing audio focus. Instead: - USB
     * CarPlay = On: activate the wired USB device (clean handover to full Wired CarPlay). - USB CarPlay = Off:
     * charge-only (do nothing; keep Wireless CarPlay running, zero iPod).
     */
    public static void handleAlreadyActive(TMDeviceControl control, TMDevice device) {
        if (control == null) return;
        if (isWiredCarPlayDevice(device)) {
            if (shouldHandoverToUsb(device, CarPlayApp.activeDevice())) {
                Log.i(TAG, "USB CarPlay handover: activating wired device over active session");
                control.activateDevice();
            } else {
                Log.i(TAG, "USB handover skipped: keeping USB iPhone charge-only (no iPod)");
            }
            return;
        }
        if (isWiredAndroidAutoDevice(device)) {
            Log.i(TAG, "USB Android Auto handover: activating wired device over active session");
            control.activateDevice();
            return;
        }
        control.deactivateDevice();
    }

    /**
     * Called from AutomaticDeviceActivator$LastModeTracker.readyForActivation when a non-lastmode device arrives during
     * the 20 s boot lastmode window (no device is active yet). Never call deactivateDevice() on a wired CarPlay iPhone
     * (that triggers SI -> iPod takeover) or wired Android Auto phone (that calls SI.disconnectDevice), and never
     * prematurely activateDevice() here because LastModeTracker only transitions to startNormalOperation() on
     * ConnectionState.ACTIVE and would stay registered & race with the real lastmode device during ACTIVATING. Stock
     * LastModeTracker's timer activates the skipped USB device cleanly (with startNormalOperation()) if lastmode does
     * not arrive.
     */
    public static void handleLastModeSkipped(TMDeviceControl control, TMDevice device) {
        if (control == null) return;
        if (isWiredCarPlayDevice(device)) {
            Log.i(TAG, "LastModeTracker: deferring wired USB iPhone without iPod deactivateDevice");
            return;
        }
        if (isWiredAndroidAutoDevice(device)) {
            Log.i(TAG, "LastModeTracker: deferring wired USB Android Auto without disconnectDevice");
            return;
        }
        control.deactivateDevice();
    }

    /**
     * Called at the top of stock CarPlayDSIManager$2.execute (Audio_Media: Normal -> Paused). Skips enqueuing
     * AbstractRequestModeChangeAudio during an active/recent CarPlay call or Siri session so the CommandList never
     * stalls 200 ms waiting for a suppressed "audio paused" response or rolls back TMState on timeout.
     */
    public static boolean shouldSuppressAudioPaused() {
        return CarplayDSILifecycleController.shouldKeepAudioFocusOnRelease();
    }

    /**
     * Guard PhysicalDevice.disconnectDevice before calling SI.disconnectDevice(id). For a wired USB CarPlay iPhone that
     * is idle (never connected, OR returned to ATTACHED/NOT_ATTACHED after a failed Connecting or
     * CleaningUpAndDisconnecting left a stale PhysicalDevice.CONNECTED entry), SI.disconnectDevice(id) hands the iPhone
     * over to media (iPod) via ISmartphoneMedia. Block that iPod fallback so USB stays either full CarPlay or
     * charge-only. Active Wired CarPlay sessions, Wireless CarPlay, and non-CarPlay devices (Android Auto, MirrorLink,
     * CarLife) pass through untouched.
     */
    public static boolean allowDisconnectDevice(
            Device device, TMDeviceControl control, Object previousState, Object connectedSentinel) {
        if (device != null && device.connectionType == USB && (device.connectionMethod & CARPLAY_MASK) != 0) {
            boolean wasConnected = (previousState != null && previousState == connectedSentinel);
            if (!wasConnected) {
                Log.i(TAG, "Blocked idle USB disconnectDevice(id=" + device.deviceID + ") to prevent iPod takeover");
                return false;
            }
            TMDevice tm = control != null ? control.getTmDevice() : null;
            TMDevice.ConnectionState cs = tm != null ? tm.connectionState() : null;
            if (cs != null
                    && !cs.is(TMDevice.ConnectionState.ACTIVE)
                    && !cs.is(TMDevice.ConnectionState.ACTIVATING)
                    && !cs.is(TMDevice.ConnectionState.CONNECTED)
                    && !cs.is(TMDevice.ConnectionState.CONNECTING)) {
                Log.i(
                        TAG,
                        "Blocked stale-CONNECTED USB disconnectDevice(id="
                                + device.deviceID
                                + ", state="
                                + cs
                                + ") to prevent iPod takeover");
                return false;
            }
        }
        return true;
    }

    /**
     * Called before the initial popup becomes visible, never on Yes/No. Stock handlers still read the checkbox and
     * persist the user's choice. Pre-check "Remember" for wireless CarPlay devices when Wireless CarPlay is enabled.
     */
    public static void prepareDisclaimer(IContext context, TMDevice device) {
        if (wireless(device)) {
            clearForgotten(device.getUniqueID().address);
            if (CarPlaySettingsUi.isWirelessCarPlayEnabled()) {
                context.getChoiceModel(REMEMBER_CHOICE).setValue(1);
            }
        }
    }

    /** A mixed-device popup keeps the stock default. */
    public static void preparePopup(IContext context, GList devices) {
        if (devices == null || devices.isEmpty()) return;
        if (!CarPlaySettingsUi.isWirelessCarPlayEnabled()) return;
        GIterator iterator = devices.iterator();
        while (iterator.hasNext()) if (!wireless((TMDevice) iterator.next())) return;
        context.getChoiceModel(REMEMBER_CHOICE).setValue(1);
    }
}
