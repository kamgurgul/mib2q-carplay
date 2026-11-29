/*
 * ClusterLayerController — the single owner of the CarPlay cluster plane geometry.
 *
 * Extracted out of the stock CombiMapController so the stock class carries only a one-line call-out
 * (patch footprint = minimal, survives a firmware re-decompile).  All CarPlay cluster-plane policy
 * lives here:
 *
 *   98  = maneuver_render window (Software, 328x181)   — our RGI maneuver
 *   101 = stock 987 KDK backing  (Image, 328x180)      — sport/full size
 *   102 = stock 987 KDK backing  (Image, 210x153)      — popup size
 *
 * CarPlay ownership/navigation gates eligibility; VC FctID44 gates actual visibility,
 * and VC FctID54 selects the KDK stage. The requested View mode never reveals a layer.
 * Stock hints are retained for restoration when CarPlay releases the cluster.  ctx 80/81 (ScreenModule) already removes the layers from composition on nav-off; the
 * opacity=0 here is the belt to that suspenders.
 *
 * Geometry comes from the terminal's active stock Layout.  This is important on B9: Classic and
 * Sport use different in-tube anchors/crops, and the stock skin switch changes the Layout object at
 * runtime.  We cache primitive values rather than the Layout itself so reapply() remains safe after
 * a context transition.
 *
 * Copyright (c) 2026 LuKa (@LuKa_dev)
 */
package com.luka.carplay.cluster;

import com.luka.carplay.framework.Log;

import de.audi.tghu.fwhmi.IDisplayManagerKombiControl;
import de.esolutions.hmi.widgets.audi.base.Layout;

public final class ClusterLayerController {

    /* CarPlay cluster displayables (see dc[80] = {98,101,102,99} in DisplayManagerMIB2High). */
    private static final int MANEUVER = 98; /* maneuver_render (Software) */
    private static final int BACKING_SPORT = 101; /* 987 KDK backing, 328x180 */
    private static final int BACKING_POPUP = 102; /* 987 KDK backing, 210x153 */
    private static final int VIDEO = 99; /* altscreen_render CarPlay map video */
    /* Stock CombiMapController/Layout slots.  Names describe the KDK stage, not the skin: the
     * in-tube values themselves differ between LayoutMIB2HighB9 and LayoutMIB2HighB9Sport. */
    private static final int LC_IN_TUBE_X = 58, LC_IN_TUBE_Y = 59;
    private static final int LC_POPUP_X = 60, LC_POPUP_Y = 61;
    private static final int LC_POPUP_CROP_X = 118, LC_POPUP_CROP_Y = 119;
    private static final int LC_POPUP_CROP_W = 120, LC_POPUP_CROP_H = 121;
    private static final int LC_IN_TUBE_CROP_X = 122, LC_IN_TUBE_CROP_Y = 123;
    private static final int LC_IN_TUBE_CROP_W = 124, LC_IN_TUBE_CROP_H = 125;
    /* Stock map-only offset: applied to the map planes (and so to our video plane
     * 99, which replaces them in ctx 81/82), never to the KDK panel. */
    private static final int LC_SMALL_STAGE_DX = 80, LC_SMALL_STAGE_DY = 81;
    /* Map origin stock uses for displayables 33/58 (CombiMapController.positionMap).
     * Plane 99 stands in for those planes, so it takes the same origin. */
    private static final int LC_MAP_X = 108, LC_MAP_Y = 109;
    private static final Object LOCK = new Object();
    private static final Object APPLY_LOCK = new Object();
    private static IDisplayManagerKombiControl lastDm;
    private static int lastTerminal;
    private static boolean lastStockPopup = true;
    private static boolean vcPopup = true;
    private static boolean haveVcStage;
    private static boolean vcVisible;
    private static boolean haveVcVisibility;
    private static boolean lastStockVisible;
    private static int lastStockOpacity;
    /* Safe fallback used only before stock CombiMapController publishes its live Layout. */
    private static Geometry lastGeometry =
            new Geometry(984, 139, 1091, 110, 59, 27, 210, 153, 0, 0, 328, 180, -476, 0, 0, 26, "fallback-sport");
    private static boolean haveLayout;
    private static boolean errorLogged;
    private static String lastAppliedSignature;
    private static volatile ViewportListener viewportListener;
    /* Last VC layout sent to the AltScreen hook (CMD_ALT_ZONE), -1 = none this video session. */
    private static int lastZoneSent = -1;
    /* GEM "Try to fix map centering" (experimental, issue #68): a marker file. A VIEW press
     * centres a map that stayed off-centre since connect, and all the phone gets from it is a
     * real ViewArea change and the change back. With the marker, the same pair goes out
     * shortly after the cluster video appears. Checked each time the video appears. */
    static String viewBounceFile = "/mnt/app/carplay_map_recenter";
    private static final long VIEW_BOUNCE_DELAY_MS = 1000;
    /* Between the two changes; VIEW presses that worked were 310 to 850 ms apart. */
    private static final long VIEW_BOUNCE_GAP_MS = 700;
    /* Guarded by APPLY_LOCK. Every other view change or video stop cancels a pending bounce. */
    private static int viewBounceGeneration;

    public interface ViewportListener {
        void onManeuverViewportChanged();
    }

    public static void setViewportListener(ViewportListener listener) {
        viewportListener = listener;
    }

    public static void clearViewportListener(ViewportListener listener) {
        if (viewportListener == listener) viewportListener = null;
    }

    /**
     * Source pixels actually visible on VC, in the renderer's 328x181 frame. Use the same stage selection and crop as
     * applyNow(), without moving the plane.
     */
    public static int[] maneuverViewport() {
        synchronized (LOCK) {
            boolean popup = haveVcStage ? vcPopup : lastStockPopup;
            Geometry g = lastGeometry;
            return popup
                    ? new int[] {g.popupCropX, g.popupCropY, g.popupCropW, g.popupCropH}
                    : new int[] {g.inTubeCropX, g.inTubeCropY, g.inTubeCropW, g.inTubeCropH};
        }
    }

    private ClusterLayerController() {}

    private static final class Geometry {
        final int inTubeX, inTubeY, popupX, popupY;
        final int popupCropX, popupCropY, popupCropW, popupCropH;
        final int inTubeCropX, inTubeCropY, inTubeCropW, inTubeCropH;
        final int smallStageDX, smallStageDY;
        final int mapX, mapY;
        final String layoutName;

        Geometry(
                int inTubeX,
                int inTubeY,
                int popupX,
                int popupY,
                int popupCropX,
                int popupCropY,
                int popupCropW,
                int popupCropH,
                int inTubeCropX,
                int inTubeCropY,
                int inTubeCropW,
                int inTubeCropH,
                int smallStageDX,
                int smallStageDY,
                int mapX,
                int mapY,
                String layoutName) {
            this.inTubeX = inTubeX;
            this.inTubeY = inTubeY;
            this.popupX = popupX;
            this.popupY = popupY;
            this.popupCropX = popupCropX;
            this.popupCropY = popupCropY;
            this.popupCropW = popupCropW;
            this.popupCropH = popupCropH;
            this.inTubeCropX = inTubeCropX;
            this.inTubeCropY = inTubeCropY;
            this.inTubeCropW = inTubeCropW;
            this.inTubeCropH = inTubeCropH;
            this.smallStageDX = smallStageDX;
            this.smallStageDY = smallStageDY;
            this.mapX = mapX;
            this.mapY = mapY;
            this.layoutName = layoutName;
        }

        boolean sameValues(Geometry other) {
            return other != null
                    && inTubeX == other.inTubeX
                    && inTubeY == other.inTubeY
                    && popupX == other.popupX
                    && popupY == other.popupY
                    && popupCropX == other.popupCropX
                    && popupCropY == other.popupCropY
                    && popupCropW == other.popupCropW
                    && popupCropH == other.popupCropH
                    && inTubeCropX == other.inTubeCropX
                    && inTubeCropY == other.inTubeCropY
                    && inTubeCropW == other.inTubeCropW
                    && inTubeCropH == other.inTubeCropH
                    && smallStageDX == other.smallStageDX
                    && smallStageDY == other.smallStageDY
                    && mapX == other.mapX
                    && mapY == other.mapY;
        }
    }

    private static Geometry geometryFrom(Layout layout) {
        return new Geometry(
                layout.getIntegerConstant(LC_IN_TUBE_X),
                layout.getIntegerConstant(LC_IN_TUBE_Y),
                layout.getIntegerConstant(LC_POPUP_X),
                layout.getIntegerConstant(LC_POPUP_Y),
                layout.getIntegerConstant(LC_POPUP_CROP_X),
                layout.getIntegerConstant(LC_POPUP_CROP_Y),
                layout.getIntegerConstant(LC_POPUP_CROP_W),
                layout.getIntegerConstant(LC_POPUP_CROP_H),
                layout.getIntegerConstant(LC_IN_TUBE_CROP_X),
                layout.getIntegerConstant(LC_IN_TUBE_CROP_Y),
                layout.getIntegerConstant(LC_IN_TUBE_CROP_W),
                layout.getIntegerConstant(LC_IN_TUBE_CROP_H),
                layout.getIntegerConstant(LC_SMALL_STAGE_DX),
                layout.getIntegerConstant(LC_SMALL_STAGE_DY),
                layout.getIntegerConstant(LC_MAP_X),
                layout.getIntegerConstant(LC_MAP_Y),
                layout.getClass().getName());
    }

    /** Seed/cache the exact OEM geometry even before the first KDK model delta. */
    public static void updateLayout(IDisplayManagerKombiControl dm, int terminal, Layout layout) {
        if (dm == null || layout == null) return;
        Geometry geometry;
        try {
            geometry = geometryFrom(layout);
        } catch (Throwable t) {
            Log.w("ClusterLayers", "layout read failed: " + t);
            return;
        }
        boolean changed;
        synchronized (LOCK) {
            changed = !geometry.sameValues(lastGeometry) || !geometry.layoutName.equals(lastGeometry.layoutName);
            lastDm = dm;
            lastTerminal = terminal;
            lastGeometry = geometry;
            haveLayout = true;
        }
        if (changed) {
            ViewportListener listener = viewportListener;
            if (listener != null) {
                try {
                    listener.onManeuverViewportChanged();
                } catch (Throwable t) {
                    Log.w("ClusterLayers", "viewport listener failed: " + t);
                }
            }
            Log.i(
                    "ClusterLayers",
                    "layout="
                            + geometry.layoutName
                            + " inTube=("
                            + geometry.inTubeX
                            + ","
                            + geometry.inTubeY
                            + ") crop=("
                            + geometry.inTubeCropX
                            + ","
                            + geometry.inTubeCropY
                            + ","
                            + geometry.inTubeCropW
                            + "x"
                            + geometry.inTubeCropH
                            + ") popup=("
                            + geometry.popupX
                            + ","
                            + geometry.popupY
                            + ") crop=("
                            + geometry.popupCropX
                            + ","
                            + geometry.popupCropY
                            + ","
                            + geometry.popupCropW
                            + "x"
                            + geometry.popupCropH
                            + ")"
                            + " smallStage=("
                            + geometry.smallStageDX
                            + ","
                            + geometry.smallStageDY
                            + ")");
        }
    }

    /**
     * Cold-boot fallback before the first stock KDK model update. The first real update replaces the conservative popup
     * geometry with the authoritative popup/in-tube layout.
     */
    public static void bind(IDisplayManagerKombiControl dm, int terminal) {
        synchronized (LOCK) {
            if (lastDm != dm) {
                lastStockVisible = false;
                lastStockOpacity = 0;
            }
            lastDm = dm;
            lastTerminal = terminal;
            haveLayout = true;
        }
    }

    /** Single source for acknowledged KDK visibility, independent of CarPlay sessions. */
    public static boolean isKdkVisible() {
        synchronized (LOCK) {
            return haveVcVisibility ? vcVisible : lastStockVisible && lastStockOpacity > 0;
        }
    }

    /** Receive accepted FctID44 state before the stock listener sends its Status response. */
    public static void onVcVisibility(boolean visible) {
        synchronized (LOCK) {
            vcVisible = visible;
            haveVcVisibility = true;
        }
        Log.i("ClusterLayers", "VC Fct44 KDK visible=" + visible);
        reapply();
        com.luka.carplay.core.ScreenModule.onVcKdkVisibility(visible);
    }

    /** Receive VC FctID54, emitted at the stage animation midpoint. */
    public static void onVcPresentation(boolean largeMapView) {
        boolean changed;
        synchronized (LOCK) {
            changed = !haveVcStage || vcPopup != largeMapView;
            vcPopup = largeMapView;
            haveVcStage = true;
        }
        Log.i("ClusterLayers", "VC Fct54 KDK stage=" + (largeMapView ? "popup" : "inTube"));
        reapply();
        if (changed) {
            ViewportListener listener = viewportListener;
            if (listener != null) {
                try {
                    listener.onManeuverViewportChanged();
                } catch (Throwable t) {
                    Log.w("ClusterLayers", "viewport listener failed: " + t);
                }
            }
        }
    }

    /**
     * Cache stock hints for normal-navigation restoration. CarPlay uses the same VC visibility/presentation inputs,
     * captured before stock availability can mask them.
     */
    public static void apply(
            IDisplayManagerKombiControl dm,
            int terminal,
            Layout layout,
            boolean stockVisible,
            int stockOpacity,
            boolean inTube) {
        updateLayout(dm, terminal, layout);
        synchronized (LOCK) {
            lastDm = dm;
            lastTerminal = terminal;
            lastStockPopup = !inTube;
            lastStockVisible = stockVisible;
            lastStockOpacity = stockOpacity;
            haveLayout = true;
        }
        reapply();
    }

    /** Re-apply the last stock KDK geometry after ScreenModule changes ctx 80/81. */
    public static void reapply() {
        synchronized (APPLY_LOCK) {
            reapplySerialized();
        }
    }

    private static void reapplySerialized() {
        IDisplayManagerKombiControl dm;
        int terminal;
        boolean stockVisible;
        int stockOpacity;
        Geometry geometry;
        synchronized (LOCK) {
            if (!haveLayout || lastDm == null) return;
            dm = lastDm;
            terminal = lastTerminal;
            stockVisible = lastStockVisible;
            stockOpacity = lastStockOpacity;
            geometry = lastGeometry;
        }
        applyNow(dm, terminal, geometry, stockVisible, stockOpacity);
    }

    private static void applyNow(
            IDisplayManagerKombiControl dm, int terminal, Geometry geometry, boolean stockVisible, int stockOpacity) {
        boolean popup;
        boolean stockPopup;
        boolean carplayOwnsCluster = com.luka.carplay.core.ScreenModule.isConnected();
        boolean ownsTerminal = com.luka.carplay.core.ScreenModule.ownsClusterTerminal();
        int permittedOpacity;
        synchronized (LOCK) {
            stockPopup = lastStockPopup;
            popup = carplayOwnsCluster && haveVcStage ? vcPopup : lastStockPopup;
            permittedOpacity = haveVcVisibility ? (vcVisible ? 100 : 0) : (stockVisible ? stockOpacity : 0);
        }
        /* Do NOT apply the layout's small-stage offset (80/81) here.  Stock adds it to the map
         * planes 33/58 only; the KDK panel and its backing have no view-size dependency at all
         * (positionKDKBackgrounds / handleKdkDualTerminal read no view size).  Moving the panel
         * by -476 in Sport singlescreen was measured on the car to break a view that stock keeps
         * correct.  The offset is logged below for diagnosis, never applied. */
        boolean navActive = com.luka.carplay.core.ScreenModule.isNavActive();
        int carplayOpacity = carplayOwnsCluster && navActive ? permittedOpacity : 0;
        /* Plane 99 (CarPlay map video) replaces the stock map planes 33/58 in ctx
         * 81/82, so it takes the stock map origin AND the small-stage offset stock
         * applies to those planes. Its visibility follows the VIDEO, not navActive:
         * ctx 81 is video with no maneuver. Nothing else in the patch touches 99,
         * so without this it keeps its default opacity/position and the cluster
         * shows only the maneuver overlay. */
        boolean videoActive = carplayOwnsCluster && com.luka.carplay.core.ScreenModule.isAltScreenShown();
        boolean smallStage = com.luka.carplay.core.ScreenModule.isSmallScreenViewArea();
        int videoX = geometry.mapX + (smallStage ? geometry.smallStageDX : 0);
        int videoY = geometry.mapY + (smallStage ? geometry.smallStageDY : 0);
        logDecision(geometry, popup, carplayOpacity, videoActive, videoX, videoY);
        if (com.luka.carplay.core.CarPlayApp.isAndroidAutoActive()) {
            /* Android Auto: the gal hook reads the layout from a file (no bus peer). */
            com.luka.carplay.aa.AaClusterView.publish(popup, geometry.layoutName, geometry.smallStageDX, geometry.mapY);
        } else if (com.luka.carplay.core.CarPlayApp.isActive()) {
            sendAltViewArea(videoActive, popup, geometry.smallStageDX != 0);
        } else {
            lastZoneSent = -1;
        }
        try {
            /* Applied on every path below, including the early returns. */
            if (videoActive) {
                dm.setPosition(VIDEO, terminal, videoX, videoY);
                dm.setOpacity(VIDEO, terminal, 100);
            } else {
                dm.setOpacity(VIDEO, terminal, 0);
            }
            /* 101/102 are shared with the stock KDK renderer.  Restore the last stock model
             * whenever CarPlay is disconnected or does not own terminal 1 (stock-only session);
             * otherwise native Audi navigation's backing stays transparent until an unrelated KDK delta. */
            if (!carplayOwnsCluster || (!navActive && !ownsTerminal)) {
                dm.setOpacity(MANEUVER, terminal, 0);
                if (stockVisible) {
                    dm.setOpacity(stockPopup ? BACKING_POPUP : BACKING_SPORT, terminal, stockOpacity);
                    dm.setOpacity(stockPopup ? BACKING_SPORT : BACKING_POPUP, terminal, 0);
                } else {
                    dm.setOpacity(BACKING_SPORT, terminal, 0);
                    dm.setOpacity(BACKING_POPUP, terminal, 0);
                }
                errorLogged = false;
                return;
            }
            if (!navActive) {
                dm.setOpacity(MANEUVER, terminal, 0);
                dm.setOpacity(BACKING_SPORT, terminal, 0);
                dm.setOpacity(BACKING_POPUP, terminal, 0);
                errorLogged = false;
                return;
            }
            // One composition path for both stock stages; visibility is independent.
            int cx = popup ? geometry.popupCropX : geometry.inTubeCropX;
            int cy = popup ? geometry.popupCropY : geometry.inTubeCropY;
            int cw = popup ? geometry.popupCropW : geometry.inTubeCropW;
            int ch = popup ? geometry.popupCropH : geometry.inTubeCropH;
            int dx = popup ? geometry.popupX : geometry.inTubeX;
            int dy = popup ? geometry.popupY : geometry.inTubeY;
            int backing = popup ? BACKING_POPUP : BACKING_SPORT;
            int otherBacking = popup ? BACKING_SPORT : BACKING_POPUP;
            dm.setCropping(MANEUVER, terminal, cx, cy, cw, ch, dx, dy, cw, ch);
            dm.setOpacity(MANEUVER, terminal, carplayOpacity);
            dm.setPosition(backing, terminal, dx, dy);
            dm.setOpacity(backing, terminal, carplayOpacity);
            dm.setOpacity(otherBacking, terminal, 0);
            errorLogged = false;
        } catch (Throwable t) {
            /* Never throw into HMI/DM threads, but keep the first failure diagnosable. */
            if (!errorLogged) {
                errorLogged = true;
                Log.w("ClusterLayers", "apply failed: " + t);
            }
        }
    }

    /**
     * CarPlay cluster video only: tell the hook which VC layout is showing so iOS keeps the puck inside the visible map
     * (ViewArea 0 = wide map, 1 = classic small window between the dials, 2 = Sport small map left of the rev counter).
     * VC FctID 54 drives {@code popup}: large map = wide. A small-stage offset (Sport: -476) shifts plane 99 in the
     * small map, so that skin needs its own SafeArea. Serialized by APPLY_LOCK; re-sent for every new video session.
     */
    private static void sendAltViewArea(boolean videoActive, boolean popup, boolean shiftedSmallMap) {
        if (!videoActive) {
            lastZoneSent = -1;
            viewBounceGeneration++;
            return;
        }
        int zone = altZone(popup, shiftedSmallMap);
        if (zone == lastZoneSent) return;
        boolean videoStart = lastZoneSent == -1;
        viewBounceGeneration++;
        boolean sent = sendAltZone(zone);
        if (sent) lastZoneSent = zone;
        Log.i(
                "ClusterLayers",
                "AltScreen view area -> "
                        + altZoneName(zone)
                        + (sent ? "" : " (bus send dropped, retried on the next change)"));
        if (sent && videoStart) scheduleViewBounce();
    }

    static boolean viewBounceEnabled(String path) {
        return new java.io.File(path).exists();
    }

    /** Called under APPLY_LOCK. The waits run on their own thread: callers must not block. */
    private static void scheduleViewBounce() {
        if (!viewBounceEnabled(viewBounceFile)) return;
        final int generation = viewBounceGeneration;
        Log.i("ClusterLayers", "view bounce: in " + VIEW_BOUNCE_DELAY_MS + " ms");
        Thread t =
                new Thread(
                        new Runnable() {
                            public void run() {
                                runViewBounce(generation, VIEW_BOUNCE_DELAY_MS);
                            }
                        },
                        "carplay-view-bounce");
        t.setDaemon(true);
        t.start();
    }

    /**
     * Send the phone another ViewArea, then the visible one again. Only the phone is told; the cockpit's own view does
     * not change.
     */
    private static void runViewBounce(int generation, long delayMs) {
        try {
            Thread.sleep(delayMs);
            synchronized (APPLY_LOCK) {
                if (generation != viewBounceGeneration) {
                    Log.i("ClusterLayers", "view bounce: cancelled, the view or video changed");
                    return;
                }
                int other = lastZoneSent == 0 ? 2 : 0;
                if (!sendAltZone(other)) {
                    Log.i("ClusterLayers", "view bounce: bus send dropped, skipped");
                    return;
                }
                Log.i("ClusterLayers", "view bounce: -> " + altZoneName(other));
            }
            Thread.sleep(VIEW_BOUNCE_GAP_MS);
            synchronized (APPLY_LOCK) {
                /* A newer change already told the phone the right view, or the next video
                 * start sends it. */
                if (generation != viewBounceGeneration) {
                    Log.i("ClusterLayers", "view bounce: not restored, the view or video changed");
                    return;
                }
                int zone = lastZoneSent;
                boolean sent = sendAltZone(zone);
                if (!sent) lastZoneSent = -1;
                Log.i(
                        "ClusterLayers",
                        "view bounce: back -> "
                                + altZoneName(zone)
                                + (sent ? "" : " (bus send dropped, retried on the next change)"));
            }
        } catch (InterruptedException e) {
            Log.i("ClusterLayers", "view bounce: interrupted");
        }
    }

    /** CMD_ALT_ZONE mode: 0=full, 1=sport, 2=classic. */
    private static int altZone(boolean popup, boolean shiftedSmallMap) {
        return popup ? 0 : (shiftedSmallMap ? 1 : 2);
    }

    private static String altZoneName(int zone) {
        return zone == 0 ? "wide (0)" : zone == 1 ? "sport (2)" : "classic (1)";
    }

    private static boolean sendAltZone(int zone) {
        return com.luka.carplay.bus.CarplayBus.getInstance()
                .sendBinary(com.luka.carplay.bus.CarplayBus.CMD_ALT_ZONE, new byte[] {(byte) zone, 0, 0});
    }

    /**
     * A new CarPlay hook (bus HELLO, once per phone session) starts at the wide view and builds the phone's /info about
     * 1.5 s later. Tell it the cockpit's layout now, so /info declares that view as initialViewArea and the phone lays
     * out its first cluster frame for the visible map, as it does after a VIEW press (issue #68). Until 1.5 the layout
     * went out only once video was live, so a classic or Sport cockpit started on the wide SafeArea. The hook keeps it
     * for the session; the send at video start repeats it and changes nothing. Same stage source as {@link
     * #maneuverViewport()}: the VC's FctID 54, which arrives with or without a CarPlay session.
     */
    public static void sendAltViewAreaToNewHook() {
        synchronized (APPLY_LOCK) {
            boolean popup;
            Geometry geometry;
            boolean layoutKnown;
            synchronized (LOCK) {
                popup = haveVcStage ? vcPopup : lastStockPopup;
                geometry = lastGeometry;
                layoutKnown = haveLayout;
            }
            if (com.luka.carplay.core.CarPlayApp.isAndroidAutoActive()) return;
            viewBounceGeneration++; /* a new session: nothing pending belongs to it */
            /* Without the stock layout the small map's skin is a guess: leave the hook's wide default. */
            if (!popup && !layoutKnown) {
                Log.i("ClusterLayers", "AltScreen view area for the new session: layout unknown, hook keeps wide (0)");
                return;
            }
            int zone = altZone(popup, geometry.smallStageDX != 0);
            boolean sent = sendAltZone(zone);
            Log.i(
                    "ClusterLayers",
                    "AltScreen view area for the new session (initialViewArea) -> "
                            + altZoneName(zone)
                            + (sent ? "" : " (bus send dropped, sent again at video start)"));
        }
    }

    /**
     * One line per distinct geometry decision — the exact numbers written to the DM. Every Classic/Sport/singlescreen
     * bug so far was a guess about which branch ran; this makes it readable in /tmp/carplay_java.log instead. Logged
     * only when the tuple changes.
     */
    private static void logDecision(
            Geometry g, boolean popup, int opacity, boolean videoActive, int videoX, int videoY) {
        int cropX = popup ? g.popupCropX : g.inTubeCropX;
        int cropY = popup ? g.popupCropY : g.inTubeCropY;
        int cropW = popup ? g.popupCropW : g.inTubeCropW;
        int cropH = popup ? g.popupCropH : g.inTubeCropH;
        int dstX = popup ? g.popupX : g.inTubeX;
        int dstY = popup ? g.popupY : g.inTubeY;

        String line =
                "apply "
                        + g.layoutName
                        + " view="
                        + (com.luka.carplay.core.ScreenModule.isSmallScreenViewArea() ? "single" : "full")
                        + " stage="
                        + (popup ? "popup" : "inTube")
                        + " backing="
                        + (popup ? BACKING_POPUP : BACKING_SPORT)
                        + " opacity="
                        + opacity
                        + " src=("
                        + cropX
                        + ","
                        + cropY
                        + " "
                        + cropW
                        + "x"
                        + cropH
                        + ")"
                        + " dst=("
                        + dstX
                        + ","
                        + dstY
                        + ")"
                        + " smallStageOffset=("
                        + g.smallStageDX
                        + ","
                        + g.smallStageDY
                        + ") [not applied to KDK]"
                        + " video="
                        + (videoActive ? "on" : "off")
                        + " videoDst=("
                        + videoX
                        + ","
                        + videoY
                        + ")";

        /* Every value that can change the picture is in the line, so comparing the line itself
         * is the dedup key. */
        synchronized (LOCK) {
            if (line.equals(lastAppliedSignature)) return;
            lastAppliedSignature = line;
        }
        Log.i("ClusterLayers", line);
    }
}
