package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import org.dsi.ifc.bluetooth.DSIBluetooth;
import org.dsi.ifc.bluetooth.ReconnectInfo;

import java.io.File;
import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.List;

/**
 * CarPlay BT beacon: an accessible-mode switch waits while stock Bluetooth reconnects a phone (ReconnectInfo indicator
 * bits 2|4, as AbstractReconnectInfo.setReconnecting reads them), is issued when the reconnect ends, and goes ahead
 * after RECONNECT_BEACON_MAX_DEFER_MS anyway.
 */
public final class BtBeaconReconnectDeferTest {
    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    static final List MODES = new ArrayList();

    static DSIBluetooth recordingDsi() {
        return (DSIBluetooth)
                Proxy.newProxyInstance(
                        DSIBluetooth.class.getClassLoader(),
                        new Class[] {DSIBluetooth.class},
                        new InvocationHandler() {
                            public Object invoke(Object proxy, Method m, Object[] args) {
                                if ("setAccessibleMode".equals(m.getName())) MODES.add(args[0]);
                                Class r = m.getReturnType();
                                if (r == Boolean.TYPE) return Boolean.FALSE;
                                if (r == Integer.TYPE) return new Integer(0);
                                if (r == Long.TYPE) return new Long(0L);
                                return null;
                            }
                        });
    }

    static ReconnectInfo indicator(int value) {
        return new ReconnectInfo(value, new String[] {"iPhone"}, new int[] {2});
    }

    static String modes() {
        return MODES.toString();
    }

    static void fresh(File root, int carPlayActive) {
        CarPlayBtProfileGuard.configurePathsForTest(
                new File(root, "policy").getPath(),
                new File(root, "settings").getPath(),
                new File(root, "fallback").getPath(),
                new File(root, "rfcomm").getPath());
        CarPlayBtProfileGuard.setCarPlayActiveForTest(carPlayActive);
        MODES.clear();
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        File root = new File(args[0]);
        root.mkdirs();
        DSIBluetooth dsi = recordingDsi();
        Integer discoverable = new Integer(DSIBluetooth.AM_GENERAL_ACCESSIBLE);
        Integer connectableOnly = new Integer(DSIBluetooth.AM_CONNECTABLE_ONLY);
        long t = 1000000L;
        try {
            // Enable: held while stock Bluetooth reconnects, issued when it is done.
            fresh(root, 0);
            CarPlayBtProfileGuard.handleBtState(dsi, DSIBluetooth.BTSTATE_ON, 1, t);
            CarPlayBtProfileGuard.handleReconnectIndicator(dsi, indicator(2), 1, t + 1);
            CarPlayBtProfileGuard.handleAccessibleMode(dsi, DSIBluetooth.AM_CONNECTABLE_ONLY, false, 1, t + 2);
            check(MODES.isEmpty(), "enable must wait for the stock reconnect: " + modes());
            CarPlayBtProfileGuard.syncBeaconMode(dsi, t + 2000);
            check(MODES.isEmpty(), "a recheck during the reconnect still waits: " + modes());
            CarPlayBtProfileGuard.handleReconnectIndicator(dsi, indicator(0), 1, t + 3000);
            check(
                    MODES.size() == 1 && discoverable.equals(MODES.get(0)),
                    "enable issued once the reconnect ends: " + modes());

            // Disable at CarPlay activation inside a new reconnect: held, then issued at the cap.
            CarPlayBtProfileGuard.handleAccessibleMode(dsi, DSIBluetooth.AM_GENERAL_ACCESSIBLE, true, 1, t + 3100);
            CarPlayBtProfileGuard.handleReconnectIndicator(dsi, indicator(4), 1, t + 20000);
            CarPlayBtProfileGuard.setCarPlayActiveForTest(1);
            CarPlayBtProfileGuard.syncBeaconMode(dsi, t + 20001);
            check(MODES.size() == 1, "disable must wait for the stock reconnect: " + modes());
            CarPlayBtProfileGuard.syncBeaconMode(
                    dsi, t + 20001 + CarPlayBtProfileGuard.RECONNECT_BEACON_MAX_DEFER_MS - 1);
            check(MODES.size() == 1, "still within the cap: " + modes());
            CarPlayBtProfileGuard.syncBeaconMode(dsi, t + 20001 + CarPlayBtProfileGuard.RECONNECT_BEACON_MAX_DEFER_MS);
            check(
                    MODES.size() == 2 && connectableOnly.equals(MODES.get(1)),
                    "a reconnect that never ends cannot hold the switch past the cap: " + modes());

            // Indicator values without the reconnecting bits, or not valid, never defer.
            fresh(root, 0);
            CarPlayBtProfileGuard.handleBtState(dsi, DSIBluetooth.BTSTATE_ON, 1, t);
            CarPlayBtProfileGuard.handleReconnectIndicator(dsi, indicator(1), 1, t + 1);
            CarPlayBtProfileGuard.handleReconnectIndicator(dsi, indicator(2), 0, t + 2);
            CarPlayBtProfileGuard.handleReconnectIndicator(dsi, null, 1, t + 3);
            CarPlayBtProfileGuard.handleAccessibleMode(dsi, DSIBluetooth.AM_CONNECTABLE_ONLY, false, 1, t + 4);
            check(
                    MODES.size() == 1 && discoverable.equals(MODES.get(0)),
                    "no reconnect in progress: switch at once: " + modes());

            // A new DSI session (configure/reset) forgets an old reconnect state.
            fresh(root, 0);
            CarPlayBtProfileGuard.handleReconnectIndicator(dsi, indicator(6), 1, t);
            fresh(root, 0);
            CarPlayBtProfileGuard.handleBtState(dsi, DSIBluetooth.BTSTATE_ON, 1, t + 10);
            CarPlayBtProfileGuard.handleAccessibleMode(dsi, DSIBluetooth.AM_CONNECTABLE_ONLY, false, 1, t + 11);
            check(MODES.size() == 1, "reset clears the reconnect state: " + modes());
        } finally {
            CarPlayBtProfileGuard.configurePathsForTest(null, null, null, null);
        }
        System.out.println("BtBeaconReconnectDeferTest: OK");
    }
}
