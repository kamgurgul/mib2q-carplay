/*
 * RgdModule — phone route-guidance feature (CarPlay and Android Auto) as a CarPlayApp Module.
 *
 * Adapter over the ported RouteGuidance/BAPBridge chain.  start() implements the
 * proven retry-until-ready gate: CombiBAPServiceNavi (and the ClusterService BAP
 * listener it drives) appears a beat after CarPlay activate, so we return false
 * until the service is registered — CarPlayApp.startRetry() calls us again.
 *
 * Copyright (c) 2026 LuKa (@LuKa_dev)
 */
package com.luka.carplay.core;

import com.luka.carplay.framework.Log;
import com.luka.carplay.rgd.RouteGuidance;

import de.audi.atip.interapp.combi.bap.navi.CombiBAPServiceNavi;

import java.io.File;

final class RgdModule implements Module {

    private static final String TAG = "RgdModule";
    /* Runtime kill-switch for route guidance (the cluster maneuver arrow, HUD and
     * BAP takeover). Present => this module stays inert; CarPlay video (AltScreen,
     * ctx 81) and the rest of the patch keep working. Same idiom as the verbose
     * marker: read at every CarPlay session start, so creating/removing it takes
     * effect on the next phone reconnect — no reboot. Persistent marker survives a
     * reboot; the /tmp one does not. */
    private static final String[] DISABLE_MARKERS = {"/mnt/app/carplay_rgd.disabled", "/tmp/carplay_rgd.disabled"};
    private static final File PER_ROUTE = new File("/mnt/app/root/carplay_rgd_per_route");
    private boolean sessionTakeover;
    private RouteGuidance rg;
    private FrameworkRef.ServiceHandle naviHandle;

    private static boolean routeGuidanceDisabled() {
        for (int i = 0; i < DISABLE_MARKERS.length; i++) {
            try {
                if (new File(DISABLE_MARKERS[i]).exists()) return true;
            } catch (Throwable t) {
                /* never let a marker probe break startup */
            }
        }
        return false;
    }

    static boolean useSessionTakeover(int owner, File perRoute) {
        if (owner != CarPlayApp.OWNER_CARPLAY) return false;
        try {
            return !perRoute.exists();
        } catch (Throwable t) {
            return true;
        }
    }

    public String name() {
        return "rgd";
    }

    public boolean start(FrameworkRef fw) {
        if (fw == null || !fw.isReady()) return false; /* framework not up → retry */
        if (!ScreenModule.isPlatformSupported(fw)) {
            Log.w(TAG, "disabled on unsupported G24 cluster");
            return true;
        }
        if (routeGuidanceDisabled()) {
            /* Report started so CarPlayApp stops retrying; do NOT engage the BAP
             * takeover, so stock route guidance is left alone and the cluster is
             * free for CarPlay video. If a session was already running, stop it. */
            stop();
            Log.w(TAG, "route guidance disabled by marker; skipping BAP takeover");
            return true;
        }

        if (naviHandle == null) naviHandle = fw.getServiceHandle(CombiBAPServiceNavi.class);
        Object navi = naviHandle != null ? naviHandle.service() : null;
        if (navi == null) {
            return false;
        }

        /* Init + subscribe ONCE.  Guard against re-running rg.init() on a retry (it builds a
         * fresh BAPBridge each call → would re-wrap the gate every retry).  rg.start() is
         * idempotent (returns early if already running). */
        if (rg == null) {
            int owner = CarPlayApp.sessionOwner();
            sessionTakeover = useSessionTakeover(owner, PER_ROUTE);
            RouteGuidance r = new RouteGuidance(owner == CarPlayApp.OWNER_CARPLAY && !sessionTakeover);
            if (!r.init(navi)) {
                /* BAPBridge init (ClusterService) not ready */
                return false;
            }
            rg = r;
        }
        /* Keep the same policy across startup retries. In per-route mode onStart()
         * claims guidance and onRouteEnd() returns it to Audi, as on Android Auto. */
        if (sessionTakeover && !rg.engageTakeover()) return false;
        if (!rg.isRunning()) rg.start();
        return true;
    }

    public void stop() {
        RouteGuidance current = rg;
        FrameworkRef.ServiceHandle handle = naviHandle;
        rg = null;
        naviHandle = null;
        try {
            if (current != null) {
                try {
                    current.stop();
                } finally {
                    current.disengageTakeover();
                }
            }
        } finally {
            if (handle != null) {
                handle.release();
            }
        }
    }
}
