package com.luka.carplay.core;

import static com.luka.carplay.core.UsbAndroidAutoHandoverTest.*;

import com.luka.carplay.connectivity.CarPlaySettingsServer;
import com.luka.carplay.framework.Log;

import de.audi.app.connectivity.manager.contents.CoMaDeviceSmartphone;
import de.audi.app.terminalmode.SmartphoneManager.SmartphoneType;
import de.audi.app.terminalmode.device.*;
import de.audi.atip.interapp.terminalmode.TerminalModeDevice;
import de.audi.atip.utils.dispatching.IDispatcher;

import java.io.File;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.util.Hashtable;
import java.util.LinkedList;

public final class SmartphoneDeleteTest implements TMDeviceControl.IDeviceControlToDeviceManager, IDispatcher {
    public void execute(Runnable task) {
        task.run();
    }

    public ICancelable execute(Runnable task, long delay) {
        throw new AssertionError("unexpected delay");
    }

    public boolean isDispatchThread() {
        return true;
    }

    private TMDeviceControl removed;

    public void deleteMe(TMDeviceControl control) {
        removed = control;
    }

    public void notifyAboutChange(TMDevice device, String property) {}

    public void requestActivation(TMDeviceControl control) {}

    public void requestOtherModeActivation(TMDeviceControl control) {}

    public void requestDeactivation(TMDeviceControl control) {}

    static Field field(Class owner, String name) throws Exception {
        Field f = owner.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    static boolean connected(String address, boolean active) throws Exception {
        TMDeviceID id = new TMDeviceID(address, SmartphoneType.ANDROIDAUTO2);
        TerminalModeDevice phone = new TerminalModeDevice(id, "Phone", 2, active, true, true);
        CoMaDeviceSmartphone row = new CoMaDeviceSmartphone(phone, phone.getDeviceUniqueId());
        return field(CoMaDeviceSmartphone.class, "isAttached").getBoolean(row);
    }

    void dispatch(String address, SmartphoneType type, TMDevice.ConnectionState state, String key) throws Exception {
        TMDevice device = new TMDevice(new TMDeviceID(address, type));
        field(TMDevice.class, "connectionState").set(device, state);
        RecordingControl control = newControl();
        field(TMDeviceControl.class, "tmDevice").set(control, device);
        field(TMDeviceControl.class, "deviceControlToDeviceManager").set(control, this);
        removed = null;
        LinkedList events =
                (LinkedList)
                        field(CarPlaySettingsServer.class, "pendingEvents").get(CarPlaySettingsServer.getInstance());
        check(events.isEmpty(), "unexpected queued event");
        if (key == null) {
            check(!TransportDevicePolicy.interceptAttachedDelete(this, control), "expected stock deletion");
            check(removed == null && events.isEmpty(), "stock action must not forget a peer");
            return;
        }
        field(TMDeviceControl.class, "dispatcher").set(control, this);
        control.deleteFromPersistence();
        check(removed == control, "dispatcher must remove only the selected control");
        check(
                events.size() == 1
                        && new String((byte[]) events.removeFirst(), "UTF-8").equals("forget_peer=" + key + "\n---\n"),
                "exact SI forget event");
        check(TransportDevicePolicy.shouldIgnoreAutoActivation(device), "stale activation suppressed");
    }

    /* Forgotten phones: expired marks go away on the next delete, and a burst of deletes stays bounded. */
    static void forgottenMarksBounded() throws Exception {
        Hashtable marks = (Hashtable) field(TransportDevicePolicy.class, "forgottenTombstones").get(null);
        Method mark =
                TransportDevicePolicy.class.getDeclaredMethod(
                        "markForgotten", new Class[] {String.class, String.class});
        mark.setAccessible(true);
        marks.clear();
        for (int i = 0; i < 80; i++) marks.put("expired_" + i, new Long(System.currentTimeMillis() - 1000L));
        mark.invoke(null, new Object[] {"fresh", null});
        check(marks.size() == 1 && marks.containsKey("fresh"), "expired marks pruned, size=" + marks.size());
        for (int i = 10; i < 110; i++) mark.invoke(null, new Object[] {"burst_" + i, "bt:burst_" + i});
        check(marks.size() <= 64, "marks bounded, size=" + marks.size());
        check(marks.containsKey("burst_109") && marks.containsKey("bt:burst_109"), "newest marks kept");
        marks.clear();
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        String aa = "aa:02:00:00:AA:00:01", cp = "bt:02:00:00:BB:00:02";
        File file = new File(args[0]);
        writeText(file, "version=1\nknown=" + aa + "\nlast_used=" + cp + "\n");
        TransportDevicePolicy.setPolicyPathForTest(file.getPath());
        String digest = TransportDevicePolicy.siWirelessUniqueId(aa);
        String usb = "0123456789abcdef0123456789abcdef";
        check(!connected(digest, false), "idle wireless menu offers Delete");
        check(connected(digest, true) && connected(usb, false), "active and USB menus preserved");
        SmartphoneDeleteTest test = new SmartphoneDeleteTest();
        test.dispatch(usb, SmartphoneType.ANDROIDAUTO2, TMDevice.ConnectionState.ATTACHED, null);
        test.dispatch("aa:02:00:00:XX:00:01", SmartphoneType.ANDROIDAUTO2, TMDevice.ConnectionState.ATTACHED, null);
        test.dispatch(cp, SmartphoneType.ANDROIDAUTO2, TMDevice.ConnectionState.ATTACHED, null);
        test.dispatch(digest, SmartphoneType.ANDROIDAUTO2, TMDevice.ConnectionState.CONNECTING, null);
        test.dispatch(cp, SmartphoneType.CARPLAY, TMDevice.ConnectionState.ACTIVE, null);
        test.dispatch(digest, SmartphoneType.ANDROIDAUTO2, TMDevice.ConnectionState.ATTACHED, aa);
        test.dispatch(
                TransportDevicePolicy.siWirelessUniqueId(cp),
                SmartphoneType.CARPLAY,
                TMDevice.ConnectionState.NOT_ATTACHED,
                cp);
        test.dispatch(aa.toLowerCase(), SmartphoneType.ANDROIDAUTO2, TMDevice.ConnectionState.NOT_ATTACHED, aa);
        forgottenMarksBounded();
        System.out.println("SmartphoneDeleteTest: OK");
    }
}
