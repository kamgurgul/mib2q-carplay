package com.luka.carplay.core;

import com.luka.carplay.bus.CarplayBus;
import com.luka.carplay.framework.Log;
import com.luka.carplay.rgd.BAPBridge;
import com.luka.carplay.rgd.RouteGuidance;

import java.io.File;
import java.lang.reflect.Field;

/** Exercise the real bus parser with a recording bridge, without starting an HU session. */
public final class GuidancePolicyTest {
    private static final class Bridge extends BAPBridge {
        int starts, ends;

        public boolean onStart() {
            starts++;
            return true;
        }

        public void onRouteEnd() {
            ends++;
        }

        public boolean update(RouteGuidance.State state) {
            return true;
        }
    }

    private static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    private static void set(RouteGuidance rg, String name, Object value) throws Exception {
        Field field = RouteGuidance.class.getDeclaredField(name);
        field.setAccessible(true);
        field.set(rg, value);
    }

    private static void send(RouteGuidance rg, String text) throws Exception {
        byte[] bytes = text.getBytes("UTF-8");
        rg.onFrame(CarplayBus.EVT_RGD_UPDATE, 0, bytes, bytes.length);
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        File marker = File.createTempFile("rgd_per_route", ".test");
        try {
            check(!RgdModule.useSessionTakeover(CarPlayApp.OWNER_CARPLAY, marker), "CarPlay opt-in");
            check(!RgdModule.useSessionTakeover(CarPlayApp.OWNER_ANDROID_AUTO, marker), "AA with marker");
            check(marker.delete(), "remove marker");
            check(RgdModule.useSessionTakeover(CarPlayApp.OWNER_CARPLAY, marker), "CarPlay default");
            check(!RgdModule.useSessionTakeover(CarPlayApp.OWNER_ANDROID_AUTO, marker), "AA default");
        } finally {
            marker.delete();
        }

        RouteGuidance rg = new RouteGuidance(true);
        Bridge bridge = new Bridge();
        set(rg, "bap", bridge);
        set(rg, "running", Boolean.TRUE);
        send(rg, "current_road:s:Main\nvisible_in_app:n:1\nsource_supports_rg:n:1\n");
        check(bridge.starts == 0, "opening a map cancelled Audi guidance");
        send(rg, "route_state:n:1\nmaneuver_count:n:1\n");
        send(rg, "visible_in_app:n:0\n");
        check(bridge.starts == 1 && bridge.ends == 0, "route lost in background");
        send(rg, "route_state:n:0\n");
        send(rg, "visible_in_app:n:1\n");
        check(bridge.starts == 1 && bridge.ends == 1, "Audi guidance did not regain ownership");
        send(rg, "route_state:n:1\n");
        check(bridge.starts == 2, "second route did not acquire guidance");
        System.out.println("GuidancePolicyTest: PASS");
    }
}
