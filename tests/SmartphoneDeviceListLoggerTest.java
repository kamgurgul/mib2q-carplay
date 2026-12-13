package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import org.dsi.ifc.smartphoneintegration.Device;

/**
 * SI device-list diagnostics: stock method bits and connection types are named, personal identifiers stay out of the
 * line, and odd input never throws into the HMI.
 */
public final class SmartphoneDeviceListLoggerTest {
    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    public static void main(String[] args) {
        Log.setLevel(-1);
        check("CARPLAY".equals(SmartphoneDeviceListLogger.methods(2)), SmartphoneDeviceListLogger.methods(2));
        check("GAL".equals(SmartphoneDeviceListLogger.methods(8)), "GAL");
        check("GAL|CARLIFE".equals(SmartphoneDeviceListLogger.methods(40)), SmartphoneDeviceListLogger.methods(40));
        check("CARPLAY|CARPLAYVERIFIED".equals(SmartphoneDeviceListLogger.methods(6)), "carplay verified");
        check("NONE".equals(SmartphoneDeviceListLogger.methods(0)), "none");
        check("MIRRORLINK|0x100".equals(SmartphoneDeviceListLogger.methods(0x101)), "unknown bits shown");
        check(
                "WLAN".equals(SmartphoneDeviceListLogger.type(2)) && "?7".equals(SmartphoneDeviceListLogger.type(7)),
                "types");

        // The two phones of saves 024/025: the iPhone and the Pixel's wireless Android Auto device.
        Device[] list = {
            new Device(1, "iPhone", 2, "bt:02:AA:BB:CC:DD:EE", 4),
            new Device(2, "Android Auto", 2, "aa:02:11:22:33:44:55", 32),
            null
        };
        String text = SmartphoneDeviceListLogger.describe(list, 1);
        check(text.startsWith("device list valid=1 n=3 "), text);
        check(text.indexOf("[id=1 type=WLAN method=0x4 CARPLAYVERIFIED]") >= 0, text);
        check(text.indexOf("[id=2 type=WLAN method=0x20 CARLIFE]") >= 0, text);
        check(text.indexOf("02:") < 0 && text.indexOf("iPhone") < 0 && text.indexOf("Android Auto") < 0, text);
        check(text.endsWith(" [null]"), text);
        check("device list valid=0 null".equals(SmartphoneDeviceListLogger.describe(null, 0)), "null list");

        // Never throws, whatever the HMI hands over.
        SmartphoneDeviceListLogger.onDiscoveredDevices(list, 1);
        SmartphoneDeviceListLogger.onDiscoveredDevices(list, 1);
        SmartphoneDeviceListLogger.onDiscoveredDevices(null, 0);
        SmartphoneDeviceListLogger.onConnectionState(2, 1, 32, 1);
        SmartphoneDeviceListLogger.start(null);
        System.out.println("SmartphoneDeviceListLoggerTest: OK");
    }
}
