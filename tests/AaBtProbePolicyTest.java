package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import org.dsi.ifc.bluetooth.DSIBluetooth;
import org.dsi.ifc.bluetooth.TrustedDevice;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;

/**
 * Save 030: a phone recorded under known=aa: / last_used=aa: in wireless_policy.conf must go straight to
 * /tmp/aa_bt_probe without firing a CarPlay iAP2 probe first, and must never have its Bluetooth profiles blocked by
 * CarPlayBtProfileGuard.
 */
public final class AaBtProbePolicyTest {
    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    static DSIBluetooth noopDsi() {
        return (DSIBluetooth)
                Proxy.newProxyInstance(
                        DSIBluetooth.class.getClassLoader(),
                        new Class[] {DSIBluetooth.class},
                        new InvocationHandler() {
                            public Object invoke(Object proxy, Method m, Object[] args) {
                                Class r = m.getReturnType();
                                if (r == Boolean.TYPE) return Boolean.FALSE;
                                if (r == Integer.TYPE) return new Integer(0);
                                if (r == Long.TYPE) return new Long(0L);
                                return null;
                            }
                        });
    }

    static void writeText(File f, String s) throws Exception {
        FileOutputStream out = new FileOutputStream(f);
        try {
            out.write(s.getBytes("ISO-8859-1"));
        } finally {
            out.close();
        }
    }

    static String readText(File f) throws Exception {
        if (!f.exists()) return null;
        FileInputStream in = new FileInputStream(f);
        try {
            byte[] buf = new byte[4096];
            int n = in.read(buf);
            return n > 0 ? new String(buf, 0, n, "ISO-8859-1") : "";
        } finally {
            in.close();
        }
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        File root = new File(args[0]);
        root.mkdirs();
        File policy = new File(root, "policy");
        File settings = new File(root, "settings");
        File fallback = new File(root, "fallback");
        File rfcomm = new File(root, "rfcomm");
        File ready = new File(root, "ready");
        File cpProbe = new File(rfcomm.getPath() + ".probe");
        File aaProbe = new File(rfcomm.getPath() + ".aa_probe");

        writeText(
                policy,
                "version=1\n"
                        + "wireless=1\n"
                        + "wireless_aa=1\n"
                        + "last_used=aa:02:00:00:AA:00:01\n"
                        + "known=bt:02:00:00:BB:00:02\n"
                        + "known=aa:02:00:00:AA:00:01\n");
        writeText(settings, "wireless_carplay=1\nwireless_aa=1\n");
        writeText(ready, "1\n");

        DSIBluetooth dsi = noopDsi();
        try {
            CarPlayBtProfileGuard.configurePathsForTest(
                    policy.getPath(), settings.getPath(), fallback.getPath(), rfcomm.getPath(), ready.getPath());
            CarPlayBtProfileGuard.setCarPlayActiveForTest(0);

            String pixelMac = "01:00:AA:00:00:02";
            check(!CarPlayBtProfileGuard.isBlockedDevice(pixelMac), "known aa: peer must never be BT-profile blocked");
            check(
                    CarPlayBtProfileGuard.isBlockedDevice("02:00:BB:00:00:02"),
                    "known bt: CarPlay peer remains recognized");

            TrustedDevice pixel = new TrustedDevice();
            pixel.deviceName = "Pixel 6";
            pixel.deviceAddress = pixelMac;
            pixel.activeServiceTypes = DSIBluetooth.SERVICETYPE_TELEPHONY_HFP;

            CarPlayBtProfileGuard.handleTrustedDevices(dsi, new TrustedDevice[] {pixel}, 1, 200000L);

            check(!cpProbe.exists(), "known aa: peer must not emit CarPlay bt_probe: " + readText(cpProbe));
            String aaLine = readText(aaProbe);
            check(
                    aaLine != null && aaLine.startsWith(pixelMac + " "),
                    "known aa: peer must emit aa_bt_probe immediately: " + aaLine);
            check(aaProbe.delete(), "consume initial probe");
            CarPlayBtProfileGuard.suppressNewProbeForMac("aa:02:00:00:AA:00:01");
            CarPlayBtProfileGuard.handleTrustedDevices(dsi, new TrustedDevice[] {pixel}, 1, 300000L);
            check(!aaProbe.exists() && !cpProbe.exists(), "Delete must survive a stale policy snapshot");
            pixel.activeServiceTypes = 0;
            CarPlayBtProfileGuard.handleTrustedDevices(dsi, new TrustedDevice[] {pixel}, 1, 301000L);
            pixel.activeServiceTypes = DSIBluetooth.SERVICETYPE_TELEPHONY_HFP;
            CarPlayBtProfileGuard.handleTrustedDevices(dsi, new TrustedDevice[] {pixel}, 1, 302000L);
            check(aaProbe.exists(), "a fresh BT connection can pair again");
        } finally {
            CarPlayBtProfileGuard.configurePathsForTest(null, null, null, null);
        }
        System.out.println("AaBtProbePolicyTest: OK");
    }
}
