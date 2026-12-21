package com.luka.carplay.core;

import static com.luka.carplay.core.UsbAndroidAutoHandoverTest.*;

import de.audi.app.terminalmode.SmartphoneManager.SmartphoneType;
import de.audi.app.terminalmode.device.TMDeviceID;
import de.audi.app.wirelesscharging.core.IWirelessChargingApplication;
import de.audi.app.wirelesscharging.core.ReminderPopupHandler;
import de.audi.atip.interapp.terminalmode.TerminalModeDevice;

import java.io.File;
import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;

/** Exercise the generated reminder classes with the real terminal-mode token type. */
public final class PhoneReminderTest {
    private static final Class<?> HANDLER = ReminderPopupHandler.class;
    private static final int CARPLAY = TerminalModeDevice.CONN_METHOD_CARPLAY;
    private static final int AA = TerminalModeDevice.CONN_METHOD_ANDROIDAUTO;

    private static Field field(String name) throws Exception {
        Field f = HANDLER.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    private static Method method(String name) throws Exception {
        Method m = HANDLER.getDeclaredMethod(name);
        m.setAccessible(true);
        return m;
    }

    private static TerminalModeDevice device(String address, int method, boolean active) {
        SmartphoneType type = method == AA ? SmartphoneType.ANDROIDAUTO2 : SmartphoneType.CARPLAY;
        return new TerminalModeDevice(new TMDeviceID(address, type), "Phone", method, active, true, true);
    }

    public static void main(String[] args) throws Exception {
        String bt = "bt:A2:E1:AE:90:B7:90";
        String aa = "aa:B2:70:1F:5B:E5:DC";
        File policy = new File(args[0]);
        writeText(policy, "known=" + bt + "\nknown=" + aa + "\n");
        TransportDevicePolicy.setPolicyPathForTest(policy.getPath());
        Object handler = UNSAFE.allocateInstance(HANDLER);
        Constructor<?> log = Class.forName("com.luka.carplay.rgd.BAPBridge$SilentLogChannel").getDeclaredConstructor();
        log.setAccessible(true);
        field("log").set(handler, log.newInstance());
        // Avoid requesting extended vehicle power during a host-side state update.
        field("isPopupReminderShowing").setBoolean(handler, true);
        field("wlcApp")
                .set(
                        handler,
                        Proxy.newProxyInstance(
                                HANDLER.getClassLoader(),
                                new Class[] {IWirelessChargingApplication.class},
                                (p, m, a) -> m.getName().equals("isWLCInfoPopupEnabled")));
        Class<?> listenerClass = Class.forName(HANDLER.getName() + "$ReminderTMUpdateListener");
        Constructor<?> ctor = listenerClass.getDeclaredConstructor(HANDLER);
        ctor.setAccessible(true);
        Object listener = ctor.newInstance(handler);
        Method update = listenerClass.getMethod("updateActiveDeviceState", TerminalModeDevice.class);
        update.setAccessible(true);
        Method sound = method("isSoundReminderRequired");
        Method popup = method("isPopupReminderRequired");
        Field tray = field("chargingInfo");
        Field usb = field("isDeviceConnectedViaUsbAndBT");
        for (String key : new String[] {bt, aa}) {
            int method = key.equals(bt) ? CARPLAY : AA;
            for (String address : new String[] {key, TransportDevicePolicy.siWirelessUniqueId(key)}) {
                update.invoke(listener, device(address, method, true));
                for (int i = 0; i < 200 && (Boolean) sound.invoke(handler); i++) Thread.sleep(5);
                check(!(Boolean) sound.invoke(handler), "wireless sound " + address);
                check((Boolean) popup.invoke(handler), "wireless popup");
                for (int state : new int[] {3, 4, 5}) {
                    tray.setInt(handler, state);
                    check((Boolean) sound.invoke(handler), "phone box " + state);
                }
                tray.setInt(handler, 0);
                usb.setBoolean(handler, true);
                check((Boolean) sound.invoke(handler), "USB and Bluetooth");
                usb.setBoolean(handler, false);
                update.invoke(listener, device("0123456789abcdef0123456789abcdef", method, true));
                check((Boolean) sound.invoke(handler), "wired handover");
                update.invoke(listener, device(address, method, false));
                check(!(Boolean) sound.invoke(handler) && !(Boolean) popup.invoke(handler), "disconnected");
            }
        }
        update.invoke(listener, device(bt, TerminalModeDevice.CONN_METHOD_CARLIFE, true));
        check((Boolean) sound.invoke(handler), "unrelated terminal mode");
        update.invoke(listener, new TerminalModeDevice(null, "Phone", AA, true, true, true));
        check((Boolean) sound.invoke(handler), "unknown transport");
        System.out.println("PhoneReminderTest: wireless CP/AA, popup, tray, USB, handover and unknown transport PASS");
    }
}
