package com.luka.carplay.core;

import com.luka.carplay.aa.VcMapViewGate;
import com.luka.carplay.framework.Log;

import de.audi.app.terminalmode.IContext;
import de.audi.atip.base.IFrameworkAccess;
import de.audi.atip.hmi.HMIService;
import de.audi.atip.hmi.view.IDisplayManager;

import java.io.File;
import java.lang.reflect.*;
import java.util.ArrayList;
import java.util.List;

/**
 * Issue #75: terminal 1 (the cluster encoder) stays stock's unless a phone session needs one of our contexts, and is
 * handed back with stock's own context and rate. Until 1.6 the first session start forced ctx 74 at 30 fps and never
 * handed back, so the encoder ran at 30 fps on the shared video core until the next reboot (Japanese DTV dropped frames
 * after one Android Auto session, also with the cluster map off).
 *
 * <p>Issue #138: a Virtual Cockpit's stock HMI never sets a rate, so the hand-back there leaves the encoder off. 1.6 to
 * 1.9 set 10 fps, which kept it running until the next reboot. Also the opt-out that never takes ctx 80.
 *
 * <p>Runs the real ScreenModule worker against a display manager that records every write. White-box: relies by
 * reflection on ScreenModule.mapPreference / stockCtxRequest / stockRateRequest and NavReadyMarker.started. Update this
 * test when any of them is renamed.
 */
public final class ScreenClusterHandbackTest {
    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    static final List<String> writes = new ArrayList<String>();
    static volatile int physical = 74;
    static volatile Runnable onHandbackSwitch;

    static IDisplayManager recorder() {
        return (IDisplayManager)
                Proxy.newProxyInstance(
                        IDisplayManager.class.getClassLoader(),
                        new Class<?>[] {IDisplayManager.class},
                        (p, m, a) -> {
                            String n = m.getName();
                            if (n.equals("switchContext") && (Integer) a[1] == ScreenModule.TERMINAL_CLUSTER) {
                                physical = (Integer) a[0];
                                synchronized (writes) {
                                    writes.add("ctx " + a[0]);
                                    writes.notifyAll();
                                }
                                Runnable hook = onHandbackSwitch;
                                if (hook != null && (Integer) a[0] == ScreenModule.CTX_STOCK_CLUSTER) {
                                    onHandbackSwitch = null;
                                    hook.run();
                                }
                            } else if (n.equals("setUpdateRate") && (Integer) a[0] == ScreenModule.TERMINAL_CLUSTER) {
                                synchronized (writes) {
                                    writes.add("fps " + a[1]);
                                    writes.notifyAll();
                                }
                            } else if (n.equals("getCurrentContextID")) {
                                return physical;
                            }
                            if (m.getReturnType() == Integer.TYPE) return 0;
                            if (m.getReturnType() == Boolean.TYPE) return false;
                            return null;
                        });
    }

    static <T> T proxy(Class<T> type, String getter, Object result) {
        return type.cast(
                Proxy.newProxyInstance(
                        type.getClassLoader(),
                        new Class<?>[] {type},
                        (p, method, args) -> {
                            if (method.getName().equals(getter)) return result;
                            if (method.getReturnType() == Integer.TYPE) return 0;
                            if (method.getReturnType() == Boolean.TYPE) return false;
                            if (method.getReturnType() == Long.TYPE) return 0L;
                            return null;
                        }));
    }

    static FrameworkRef framework(IDisplayManager dm) {
        HMIService hmi = proxy(HMIService.class, "getDisplayManager", dm);
        IFrameworkAccess fw = proxy(IFrameworkAccess.class, "getHMIService", hmi);
        return new FrameworkRef(proxy(IContext.class, "getFramework", fw));
    }

    static FrameworkRef mostFramework(IDisplayManager dm) {
        IFrameworkAccess base = framework(dm).framework();
        IFrameworkAccess access =
                (IFrameworkAccess)
                        Proxy.newProxyInstance(
                                IFrameworkAccess.class.getClassLoader(),
                                new Class<?>[] {IFrameworkAccess.class},
                                (p, method, args) -> {
                                    if (method.getName().equals("getSysConst") && (Integer) args[0] == 541) return 1;
                                    return method.invoke(base, args);
                                });
        return new FrameworkRef(proxy(IContext.class, "getFramework", access));
    }

    static void staticField(String name, Object value) throws Exception {
        Field f = ScreenModule.class.getDeclaredField(name);
        f.setAccessible(true);
        f.set(null, value);
    }

    static Object getStaticField(String name) throws Exception {
        Field f = ScreenModule.class.getDeclaredField(name);
        f.setAccessible(true);
        return f.get(null);
    }

    static void waitUnowned(String why) throws Exception {
        long deadline = System.currentTimeMillis() + 3000L;
        while (ScreenModule.ownsClusterTerminal() && System.currentTimeMillis() < deadline) Thread.sleep(20L);
        check(!ScreenModule.ownsClusterTerminal(), why);
    }

    /** Waits until the worker has written exactly `expected` (in order), then takes them. */
    static void expect(String why, String... expected) throws Exception {
        long deadline = System.currentTimeMillis() + 3000L;
        synchronized (writes) {
            while (writes.size() < expected.length && System.currentTimeMillis() < deadline) writes.wait(50L);
        }
        Thread.sleep(300L); /* nothing more may follow (the 180 ms bounce included) */
        synchronized (writes) {
            String got = writes.toString();
            check(
                    got.equals(java.util.Arrays.asList(expected).toString()),
                    why + ": expected " + java.util.Arrays.asList(expected) + ", got " + got);
            writes.clear();
        }
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        File dir = new File(args[0]);
        dir.mkdirs();
        staticField("mapPreference", new ClusterMapPreference(new File(dir, "cluster_map_source")));
        Field watching = NavReadyMarker.class.getDeclaredField("started");
        watching.setAccessible(true);
        watching.setBoolean(null, true);

        ScreenModule screen = new ScreenModule();
        FrameworkRef fw = framework(recorder());

        /* The issue's repro: phone connects, no route, no cluster video (map off). Nothing may
         * touch terminal 1: no ctx 74, no 30 fps, neither at connect nor at disconnect. */
        check(screen.start(fw), "screen start");
        expect("session start wrote terminal 1");
        check(!ScreenModule.ownsClusterTerminal(), "a session on stock owns terminal 1");
        check(
                ScreenModule.admitStockContext(72) && ScreenModule.admitStockRate(10),
                "stock's own cluster writes blocked while the session stays on stock");
        screen.stop();
        expect("disconnect of a stock-only session wrote terminal 1");

        /* A phone route: ownership from the moment ctx 80 is wanted, encoder at 30 fps there. */
        check(screen.start(fw), "screen restart");
        ScreenModule.setNavActive(true);
        check(ScreenModule.ownsClusterTerminal(), "not owned before the first switch (View race)");
        expect("take-over for the maneuver overlay", "ctx 72", "ctx 80", "fps 30");

        /* Stock keeps asking while we own terminal 1: recorded, not applied.  setKDKVisible
         * re-sends the CURRENT context (ours) - never recorded as stock's. */
        check(!ScreenModule.admitStockContext(77), "stock context applied over ctx 80");
        check(!ScreenModule.admitStockContext(ScreenModule.CTX_CLUSTER), "re-sent ctx 80 applied");
        check(!ScreenModule.admitStockRate(1), "stock rate applied over our 30 fps");

        /* Route over (VC KDK already hidden): stock's last context and rate, not 74 at 30 fps. */
        ScreenModule.setNavActive(false);
        expect("hand-back after the route", "fps 0", "ctx 77", "fps 1");
        check(!ScreenModule.ownsClusterTerminal(), "terminal 1 still owned after the hand-back");
        check(ScreenModule.admitStockContext(74), "stock blocked after the hand-back");
        screen.stop();
        expect("disconnect after a hand-back wrote terminal 1 again");

        /* Cluster video on a unit where stock never asked for anything this boot (the A4/A5-class
         * cluster sets no rate at all): ctx 74 with the encoder off, neither 10 fps nor our 30. */
        staticField("stockCtxRequest", Integer.valueOf(-1));
        staticField("stockRateRequest", Integer.valueOf(-1));
        check(screen.start(fw), "screen start (video)");
        ScreenModule.setAltScreenActive(true);
        expect("take-over for the phone map video", "ctx 72", "ctx 81", "fps 30");
        screen.stop();
        expect("hand-back at disconnect", "fps 0", "ctx 74");
        check(!ScreenModule.ownsClusterTerminal(), "terminal 1 still owned after disconnect");

        /* Transient 81 -> 74 before the worker ever switches away from stock: ownership must be
         * released without touching terminal 1 (no forced rate write). */
        Object lock = getStaticField("LOCK");
        check(screen.start(fw), "screen start (transient)");
        synchronized (lock) {
            ScreenModule.setAltScreenActive(true);
            check(ScreenModule.ownsClusterTerminal(), "transient 81 did not claim ownership");
            ScreenModule.setAltScreenActive(false);
        }
        waitUnowned("transient 81 -> 74 leaked ownsTerminal");
        expect("transient 81 -> 74 with no blocked stock call wrote terminal 1");

        /* Transient 81 -> 74 with a stock context blocked during that window: replay ONLY that stock
         * context (still no forced setUpdateRate). */
        synchronized (lock) {
            ScreenModule.setAltScreenActive(true);
            check(!ScreenModule.admitStockContext(72), "stock ctx 72 not blocked during transient ownership");
            ScreenModule.setAltScreenActive(false);
        }
        expect("transient 81 -> 74 replayed blocked stock ctx only", "ctx 72");
        waitUnowned("transient 81 -> 74 with blocked ctx leaked ownsTerminal");
        screen.stop();
        expect("stop after transient ownership wrote terminal 1");

        /* Stock writes arriving while handBack() is in flight stay blocked (ownsTerminal still
         * held) and are applied before ownership is released. */
        staticField("stockCtxRequest", Integer.valueOf(-1));
        staticField("stockRateRequest", Integer.valueOf(-1));
        check(screen.start(fw), "screen start (mid-handback)");
        ScreenModule.setAltScreenActive(true);
        expect("take-over before mid-handback test", "ctx 72", "ctx 81", "fps 30");
        final boolean[] midBlocked = new boolean[2];
        onHandbackSwitch =
                () -> {
                    midBlocked[0] = !ScreenModule.admitStockContext(76);
                    midBlocked[1] = !ScreenModule.admitStockRate(1);
                };
        screen.stop();
        expect("mid-handback stock writes replayed before release", "fps 0", "ctx 74", "fps 0", "ctx 76", "fps 1");
        check(midBlocked[0] && midBlocked[1], "mid-handback stock writes were not held under ownsTerminal");
        waitUnowned("terminal 1 still owned after mid-handback replay");

        /* #138, "Turn arrow on the Audi map" OFF: guidance over the Audi map never takes terminal 1 and the
         * layers stay stock's. The phone map still gets its arrow, and its end leaves the encoder off. */
        staticField("stockCtxRequest", Integer.valueOf(-1));
        staticField("stockRateRequest", Integer.valueOf(-1));
        File arrowOff = new File(dir, "cluster_audi_arrow.off");
        System.setProperty("carplay.cluster.audiArrowOffFile", arrowOff.getPath());
        check(arrowOff.createNewFile() || arrowOff.isFile(), "marker not created");
        check(screen.start(fw), "screen start (arrow off)");
        ScreenModule.setRouteGuidanceActive(true);
        ScreenModule.setNavActive(true);
        expect("guidance with the arrow off wrote terminal 1");
        check(!ScreenModule.ownsClusterTerminal(), "guidance with the arrow off owns terminal 1");
        check(!ScreenModule.isNavActive(), "the patch's maneuver layers shown over stock's context");
        check(ScreenModule.isRouteGuidanceShown(), "route-info press lost with the arrow off");
        check(VcMapViewGate.onStockGalState(null, true), "GAL state held back without a chosen Audi map");
        ScreenModule.setAltScreenActive(true);
        expect("phone map during guidance, arrow off", "ctx 72", "ctx 82", "fps 30");
        check(ScreenModule.isNavActive(), "no maneuver layers over the phone map");
        ScreenModule.onSteeringWheelLongPress();
        expect("Audi map chosen during guidance, arrow off", "fps 0", "ctx 74");
        check(!ScreenModule.isNavActive(), "maneuver layers kept after the phone map left");
        check(!VcMapViewGate.onStockGalState(null, true), "mobile-device layout covered the chosen Audi map");
        ScreenModule.setNavActive(false);
        check(VcMapViewGate.onStockGalState(null, true), "GAL gate kept after the route");
        ScreenModule.onSteeringWheelLongPress();
        expect("phone map again, no route", "ctx 72", "ctx 81", "fps 30");
        screen.stop();
        expect("disconnect, arrow off", "fps 0", "ctx 74");
        /* The switch is read at the next session start, not in a running one. */
        check(arrowOff.delete(), "marker not removed");
        check(!ScreenModule.isNavActive(), "navActive leaked past disconnect");
        check(screen.start(fw), "screen start (arrow on again)");
        ScreenModule.setNavActive(true);
        expect("arrow back on", "ctx 72", "ctx 80", "fps 30");
        screen.stop();
        expect("disconnect, arrow on", "fps 0", "ctx 74");
        ScreenModule.setRouteGuidanceActive(false);

        /* #122: a colour MOST display has a single map window and no VC KDK
         * backings. Exercise the worker without publishing to the unit's /tmp. */
        for (int variant : new int[] {0, 1, 2}) {
            IFrameworkAccess access = proxy(IFrameworkAccess.class, "getSysConst", variant);
            FrameworkRef platform = new FrameworkRef(proxy(IContext.class, "getFramework", access));
            check(
                    ScreenModule.usesMostMap(platform, CarPlayApp.OWNER_ANDROID_AUTO) == (variant == 1),
                    "wrong AA profile for sysConst 541=" + variant);
            check(
                    ScreenModule.usesMostMap(platform, CarPlayApp.OWNER_CARPLAY) == (variant == 1),
                    "wrong CarPlay profile for sysConst 541=" + variant);
            check(!ScreenModule.usesMostMap(platform, CarPlayApp.OWNER_NONE), "MOST enabled without a session");
        }
        staticField("stockCtxRequest", Integer.valueOf(-1));
        staticField("stockRateRequest", Integer.valueOf(-1));
        File marker = new File(dir, "cluster_most");
        System.setProperty("carplay.cluster.mostFile", marker.getPath());
        Field owner = CarPlayApp.class.getDeclaredField("owner");
        Field active = CarPlayApp.class.getDeclaredField("active");
        owner.setAccessible(true);
        active.setAccessible(true);
        owner.setInt(null, CarPlayApp.OWNER_CARPLAY);
        active.setBoolean(null, true);
        check(screen.start(mostFramework(recorder())), "CarPlay screen start (MOST)");
        check(ScreenModule.isMostMap() && marker.isFile(), "CarPlay did not request the MOST window");
        ScreenModule.setNavActive(true);
        expect("guidance without video claimed MOST");
        ScreenModule.setAltScreenActive(true);
        expect("MOST with guidance", "ctx 72", "ctx 81", "fps 10");
        ScreenModule.onSteeringWheelLongPress();
        expect("MOST Audi map choice", "fps 0", "ctx 72", "fps 10");
        check(!VcMapViewGate.onStockGalState(null, true), "mobile-device warning covered the Audi map");
        ScreenModule.onSteeringWheelLongPress();
        expect("MOST phone map choice", "ctx 72", "ctx 81", "fps 10");
        ScreenModule.setNavActive(false);
        expect("ending guidance interrupted MOST video");
        ScreenModule.setNavActive(true);
        ScreenModule.setAltScreenActive(false);
        expect("MOST video lost during guidance", "fps 0", "ctx 72", "fps 10");
        ScreenModule.setAltScreenActive(true);
        expect("MOST video resumed", "ctx 72", "ctx 81", "fps 10");
        check(!ScreenModule.admitStockContext(76) && !ScreenModule.admitStockRate(1), "MOST stock requests leaked");
        screen.stop();
        expect("MOST hand-back", "fps 0", "ctx 76", "fps 1");
        check(VcMapViewGate.onStockGalState(null, true), "MOST gate leaked after disconnect");
        check(screen.start(fw) && !ScreenModule.isMostMap(), "MOST profile leaked into Virtual Cockpit");
        screen.stop();
        active.setBoolean(null, false);
        owner.setInt(null, CarPlayApp.OWNER_NONE);

        System.out.println(
                "ScreenClusterHandbackTest: stock-only session writes nothing, take-over at "
                        + "30 fps, stock's context/rate restored, encoder off when stock set no rate, transient "
                        + "release, mid-handback replay, arrow off the Audi map, MOST PASS");
    }
}
