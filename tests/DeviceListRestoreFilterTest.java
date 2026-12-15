package de.audi.app.terminalmode.device;

import com.luka.carplay.connectivity.SavedPhoneListCleanup;
import com.luka.carplay.framework.Log;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.File;

/**
 * The patched restore filter of the MMI's saved smartphone list, on real stock TMDevice entries decoded from the stock
 * storage format: stale wireless Android Auto / CarLife entries are dropped (CarLife "Android Auto" always, the rest
 * once), everything else is restored.
 */
public final class DeviceListRestoreFilterTest {
    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    /** One entry in TMDevice.writeToStream / TMDevice.CREATOR format. */
    static TMDevice saved(String address, String type, String name, String accept, boolean disclaimer)
            throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        DataOutputStream out = new DataOutputStream(bytes);
        out.writeUTF(address);
        out.writeUTF(type);
        out.writeBoolean(name != null);
        if (name != null) out.writeUTF(name);
        out.writeUTF(accept);
        out.writeBoolean(disclaimer);
        out.writeBoolean(true);
        out.flush();
        DataInputStream in = new DataInputStream(new ByteArrayInputStream(bytes.toByteArray()));
        return (TMDevice) TMDevice.CREATOR.readFromStream(in);
    }

    static boolean restored(TMDevice d) {
        return new DeviceManager$2(null).apply((Object) d);
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        check(
                DeviceManager$2.class.getDeclaredFields()[0].getName().equals("owner"),
                "the hook jar's filter must shadow the stock anonymous class");
        File root = new File(args[0]);
        root.mkdirs();
        File marker = new File(root, "hmi_phone_list_cleanup.v1");
        marker.delete();

        TMDevice iphone = saved("5f0c0e1d2a", "CARPLAY", "iPhone", "DISCLAIMER_ACCEPTED", true);
        TMDevice active = saved("bt:001122334455", "CARPLAY", "Tom\u2019s iPhone", "DISCLAIMER_ACCEPTED", true);
        TMDevice same = saved("001", "CARPLAY", "Tom's  iPhone", "DISCLAIMER_ACCEPTED", true);
        TMDevice other = saved("002", "CARPLAY", "Jane's iPhone", "DISCLAIMER_ACCEPTED", true);
        check(com.luka.carplay.core.TransportDevicePolicy.shouldHandoverToUsb(same, active), "same iPhone handover");
        check(!com.luka.carplay.core.TransportDevicePolicy.shouldHandoverToUsb(other, active), "passenger USB");
        check(!com.luka.carplay.core.TransportDevicePolicy.shouldHandoverToUsb(iphone, active), "generic USB name");
        TMDevice carlife = saved("0123456789abcdef0123456789abcdef", "CARLIFE", "Android Auto", "INITIAL", false);
        TMDevice otherCarlife = saved("7788", "CARLIFE", "Baidu phone", "INITIAL", false);
        TMDevice wirelessAa =
                saved("0123456789abcdef0123456789abcdef", "ANDROIDAUTO2", "Android Auto", "DISCLAIMER_ACCEPTED", true);
        TMDevice genericAa = saved("99aa", "ANDROIDAUTO2", "Android", "INITIAL", false);
        TMDevice wiredPixel = saved("1234", "ANDROIDAUTO2", "Pixel 6", "DISCLAIMER_ACCEPTED", true);
        TMDevice unknown = saved("dead", "UNKNOWN", "x", "INITIAL", false);
        TMDevice unnamed = saved("beef", "ANDROIDAUTO2", null, "INITIAL", false);
        check(
                carlife.isCarlifeDevice() && wirelessAa.isAndroidAutoDevice() && iphone.isCarplayDevice(),
                "entries decode to the stock phone types");

        try {
            // First HMI start with this build: one-time cleanup, marker written.
            SavedPhoneListCleanup.resetForTest(marker.getPath());
            check(restored(iphone), "CarPlay entry restored");
            check(marker.isFile(), "one-time cleanup writes its marker before dropping anything");
            check(!restored(carlife), "CarLife 'Android Auto' entry dropped");
            check(!restored(otherCarlife), "every CarLife entry dropped once");
            check(!restored(wirelessAa), "wireless 'Android Auto' entry dropped once");
            check(!restored(genericAa), "generic 'Android' entry dropped once");
            check(restored(wiredPixel), "wired phone saved under its model name restored");
            check(restored(unnamed), "Android Auto entry without a name restored");
            check(!restored(unknown), "stock rule: UNKNOWN type never restored");
            check(!new DeviceManager$2(null).apply((Object) null), "null entry not restored");
            check(!new DeviceManager$2(null).apply("not a device"), "foreign object not restored");

            // Next start: marker present, only the always-on rule remains.
            SavedPhoneListCleanup.resetForTest(marker.getPath());
            check(!restored(carlife), "CarLife 'Android Auto' entry always dropped");
            check(restored(otherCarlife), "other CarLife entries restored after the one-time cleanup");
            check(restored(wirelessAa), "wireless Android Auto entry restored after the one-time cleanup");
            check(restored(genericAa), "'Android' entry restored after the one-time cleanup");
            check(restored(iphone) && restored(wiredPixel), "other entries restored");

            // Marker cannot be written: the one-time cleanup is skipped, not repeated each start.
            File blocker = new File(root, "not-a-dir");
            blocker.delete();
            check(blocker.createNewFile(), "create blocker file");
            SavedPhoneListCleanup.resetForTest(new File(blocker, "marker").getPath());
            check(restored(wirelessAa) && restored(otherCarlife), "no marker, no one-time cleanup");
            check(!restored(carlife), "always-on rule still applies without a marker");
            blocker.delete();
        } finally {
            SavedPhoneListCleanup.resetForTest(null);
            marker.delete();
        }
        System.out.println("DeviceListRestoreFilterTest: OK");
    }
}
