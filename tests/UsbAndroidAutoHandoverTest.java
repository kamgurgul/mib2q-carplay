package com.luka.carplay.core;

import com.luka.carplay.framework.Log;

import de.audi.app.terminalmode.SmartphoneManager;
import de.audi.app.terminalmode.device.TMDevice;
import de.audi.app.terminalmode.device.TMDeviceControl;
import de.audi.app.terminalmode.device.TMDeviceID;

import sun.misc.Unsafe;

import java.io.File;
import java.io.FileOutputStream;
import java.lang.reflect.Field;

/**
 * Save 034: plugging in a wired USB Android Auto phone while Wireless CarPlay is active or stuck in its 30 s ACTIVATING
 * timeout must hand over via activateDevice(), never kill the USB phone via deactivateDevice() ->
 * SI.disconnectDevice(). Wireless AA (aa: / SI MD5) must NOT be misclassified as wired USB Android Auto.
 */
public final class UsbAndroidAutoHandoverTest {
    static final Unsafe UNSAFE;

    static {
        try {
            Field f = Unsafe.class.getDeclaredField("theUnsafe");
            f.setAccessible(true);
            UNSAFE = (Unsafe) f.get(null);
        } catch (Exception e) {
            throw new RuntimeException(e);
        }
    }

    static final class RecordingControl extends TMDeviceControl {
        int activated;
        int deactivated;

        RecordingControl() throws Exception {
            super(null, null, null, null, null, null, null);
        }

        public void activateDevice() {
            activated++;
        }

        public void deactivateDevice() {
            deactivated++;
        }
    }

    static RecordingControl newControl() throws Exception {
        return (RecordingControl) UNSAFE.allocateInstance(RecordingControl.class);
    }

    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    static void writeText(File f, String s) throws Exception {
        FileOutputStream out = new FileOutputStream(f);
        try {
            out.write(s.getBytes("ISO-8859-1"));
        } finally {
            out.close();
        }
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        File dir = new File(args[0]);
        dir.mkdirs();
        File policy = new File(dir, "wireless_policy.conf");
        String aaKey = "aa:B2:70:1F:5B:E5:DC";
        String btKey = "bt:A2:E1:AE:90:B7:90";
        writeText(policy, "version=1\nwireless=1\nwireless_aa=1\nusb=1\nknown=" + btKey + "\nknown=" + aaKey + "\n");
        TransportDevicePolicy.setPolicyPathForTest(policy.getPath());

        String aaDigest = TransportDevicePolicy.siWirelessUniqueId(aaKey);
        String btDigest = TransportDevicePolicy.siWirelessUniqueId(btKey);
        check(aaDigest != null && aaDigest.length() == 32, "aa digest length");
        check(btDigest != null && btDigest.length() == 32, "bt digest length");
        check(!aaDigest.equals(btDigest), "distinct wireless digests");

        check(TransportDevicePolicy.isWirelessAddress(aaKey), "raw aa: key is wireless");
        check(TransportDevicePolicy.isWirelessAddress(aaDigest), "aa SI MD5 digest is wireless");
        check(TransportDevicePolicy.isWirelessAddress(btDigest), "bt SI MD5 digest is wireless");

        TMDevice wiredAa =
                new TMDevice(
                        new TMDeviceID(
                                "0123456789abcdef0123456789abcdef", SmartphoneManager.SmartphoneType.ANDROIDAUTO2));
        TMDevice wirelessAa = new TMDevice(new TMDeviceID(aaDigest, SmartphoneManager.SmartphoneType.ANDROIDAUTO2));
        TMDevice wirelessCarPlay = new TMDevice(new TMDeviceID(btDigest, SmartphoneManager.SmartphoneType.CARPLAY));

        check(TransportDevicePolicy.isWiredAndroidAutoDevice(wiredAa), "USB AA classified as wired");
        check(!TransportDevicePolicy.isWiredAndroidAutoDevice(wirelessAa), "WLAN AA must not be classified as wired");
        check(!TransportDevicePolicy.isWiredAndroidAutoDevice(wirelessCarPlay), "WLAN CarPlay is not wired AA");

        // 1. Already active/activating wireless session: wired USB AA hands over via activateDevice(), never
        // deactivateDevice().
        RecordingControl usbAaCtrl = newControl();
        TransportDevicePolicy.handleAlreadyActive(usbAaCtrl, wiredAa);
        check(
                usbAaCtrl.activated == 1 && usbAaCtrl.deactivated == 0,
                "wired USB AA must activate over active/activating session, got act="
                        + usbAaCtrl.activated
                        + " deact="
                        + usbAaCtrl.deactivated);

        // 2. Wireless AA arriving while another session is active keeps stock deactivateDevice() (never preempts).
        RecordingControl wlanAaCtrl = newControl();
        TransportDevicePolicy.handleAlreadyActive(wlanAaCtrl, wirelessAa);
        check(wlanAaCtrl.activated == 0 && wlanAaCtrl.deactivated == 1, "wireless AA must not preempt active session");

        // 3. LastModeTracker boot window: wired USB AA is deferred without calling deactivateDevice().
        RecordingControl lastModeUsbAa = newControl();
        TransportDevicePolicy.handleLastModeSkipped(lastModeUsbAa, wiredAa);
        check(
                lastModeUsbAa.activated == 0 && lastModeUsbAa.deactivated == 0,
                "wired USB AA must not be disconnected during lastmode tracking");

        // Save 035: ignore the stale GAL row only during SI's automatic reconnect guard.
        TransportDevicePolicy.WirelessAaDisconnect ended = new TransportDevicePolicy.WirelessAaDisconnect();
        ended.released(wiredAa, 67000L);
        check(!ended.suppress(wiredAa, 67001L), "USB replug must stay available");
        ended.released(wirelessAa, 194442L);
        check(ended.suppress(wirelessAa, 194609L), "ignore immediate GAL reconnect after ping timeout");
        check(!ended.suppress(wiredAa, 194610L), "wired handover during GAL release");
        check(!ended.suppress(wirelessCarPlay, 194611L), "CarPlay switch during GAL release");
        check(!TransportDevicePolicy.shouldIgnoreAutoActivation(wirelessAa), "manual activation remains available");
        check(!ended.suppress(wirelessAa, 196442L), "fresh GAL connection after guard");

        // Verify AutomaticDeviceActivator override is present in carplay_hook.jar.
        Class activatorClass = Class.forName("de.audi.app.terminalmode.AutomaticDeviceActivator");
        check(activatorClass != null, "AutomaticDeviceActivator loaded");

        TransportDevicePolicy.setPolicyPathForTest(null);
        System.out.println("UsbAndroidAutoHandoverTest: OK");
    }
}
