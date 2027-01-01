/*
 * ScreenModule — instrument-cluster (LVDS2 / terminal 1) CONTEXT MANAGER.
 *
 * Virtual Cockpit can composite a maneuver over either map (80/82). A colour MOST
 * cluster has no KDK backings 101/102. Both phone types only take terminal 1 there
 * for live phone video (81), leaving BAP guidance independent of the picture.
 *
 * Terminal 1 belongs to stock until a session needs one of OUR contexts (80/81/82), and is
 * handed back as soon as it does not (issue #75).  A session that never leaves stock
 * writes nothing to terminal 1.  While we own it, stock's context and update-rate
 * requests are recorded (DisplayManagerMIB2High) but not applied; the hand-back applies
 * the last ones.  The cluster encoder (videoencoderservice, QC OMX H.264 on the video core
 * that the main screen's decoders share) runs at 30 fps only on our contexts.  Until 1.6 the
 * first session start forced ctx 74 + 30 fps and never handed back, so the encoder ran at 30 fps
 * until the next reboot, also with the Android Auto cluster map off: Japanese DTV dropped frames
 * after one Android Auto session.  Stock never asks for more than 10 fps on terminal 1, and on a
 * Virtual Cockpit it asks for none: the encoder is off until we start it, so the hand-back turns
 * it off again (issue #138; 1.6 to 1.9 left it at 10 fps, which kept the DTV frame drops).
 *
 * The context tables (dc[80]) are declared to the native compositor at init in
 * DisplayManagerMIB2High; getMappedInternalContext is identity on MIB2High, so
 * switchContext(80) lands on exactly that declared context.
 *
 * There is exactly ONE persistent worker for the module lifetime and it is the SOLE
 * caller of DisplayManager.switchContext/setUpdateRate.  Single writer => two
 * switches can never race the bounce+settle, and no stale per-session worker can
 * exist.  start()/stop() only publish the desired context; the worker converges the
 * cluster to it.
 */
package com.luka.carplay.core;

import com.luka.carplay.bus.CarplayBus;
import com.luka.carplay.framework.Log;

import de.audi.atip.hmi.view.IDisplayManager;
import de.audi.tghu.fwhmi.IDisplayManagerKombiControl;

public final class ScreenModule implements Module {

    private static final String TAG = "Screen";

    public static final int TERMINAL_CLUSTER = 1; /* LVDS2 */
    public static final int CTX_CLUSTER = 80; /* nav active: {98 maneuver, 101/102 backing, 33 stock map} */
    /* AltScreen: CarPlay's OWN map video (displayable 99, altscreen_render). */
    public static final int CTX_CLUSTER_VIDEO = 81; /* {99} video only */
    public static final int CTX_CLUSTER_VIDEO_NAV = 82; /* {98,101,102,99} video + maneuver */
    public static final int CTX_STOCK_CLUSTER = 74;
    private static final int CTX_BOUNCE = 72; /* kombi map — never ours; forces a real ctx change */
    private static final int BOUNCE_SLEEP_MS = 180; /* preContextSwitchHook settle (proven driver) */
    private static final long CONTEXT_RECONCILE_MS = 250L;
    private static final int CLUSTER_FPS =
            30; /* cluster encoder rate on OUR contexts; MOST/encoder may cap below this */
    /* Colour MOST cluster only: stock CombiMapController's FPS_FULL, the highest rate stock asks for
     * on terminal 1 (10/1/0).  Our MOST picture runs at it, and it is the hand-back rate there when
     * stock has not set one yet this boot.  See stockRate() for the Virtual Cockpit. */
    private static final int STOCK_CLUSTER_FPS = 10;
    /* GEM "Turn arrow on the Audi map" OFF (issue #138): ctx 80 is never taken, so phone guidance over
     * the Audi map leaves the cluster encoder alone.  Read at every session start. */
    private static final String AUDI_ARROW_OFF_FILE = "/mnt/app/root/cluster_audi_arrow.off";
    private static final int KOMBI_TYPE_G24 = 4;

    private static final Object LOCK = new Object();
    private IDisplayManager dm; /* current DisplayManager (guarded by LOCK); stable across sessions */
    private Thread worker; /* the ONE persistent switch worker (guarded by LOCK) */
    private static volatile Thread contextWriterThread;

    /* true while the cluster is on OUR context (set AFTER the physical switch completes). */
    private static volatile boolean clusterActive = false;
    private static volatile boolean platformSupported = true;
    private boolean enabled;

    /**
     * True from start() (BEFORE any switch) until stop() — i.e. this returns our *intent* to own the cluster for the
     * whole session, not the applied state. CombiMapController's View-pin reads THIS: pinning on the applied state
     * leaves a ~180ms window during the first switch where a View press could steal terminal 1 to the stock map (worker
     * then thinks it still owns ctx → stuck). Intent-based pin closes that window from t0.
     */
    public static boolean isConnected() {
        return platformSupported && connected;
    }

    /**
     * DisplayManagerMIB2High uses this to distinguish our serialized 72/80/74 writes from stock screen-controller
     * requests while CarPlay owns terminal 1.
     */
    public static boolean isClusterContextWriterThread() {
        return Thread.currentThread() == contextWriterThread;
    }

    /**
     * True while terminal 1 is ours: from the moment one of our contexts is desired (before the first switch, so a View
     * press during the ~180 ms bounce cannot take terminal 1 back) until the worker has handed it back to stock. A
     * connected session that stays on stock does not own it, so stock drives the cluster exactly as without the patch.
     */
    public static boolean ownsClusterTerminal() {
        return platformSupported && ownsTerminal;
    }

    /**
     * DisplayManagerMIB2High: a stock controller asks for a terminal-1 context. Recorded for the hand-back (stock
     * contexts only: setKDKVisible re-sends the CURRENT context, which may be ours). True = apply it now; false = we
     * own terminal 1, keep it until the hand-back.
     */
    public static boolean admitStockContext(int ctx) {
        synchronized (LOCK) {
            if (ctx >= 0 && ctx < CTX_CLUSTER) stockCtxRequest = ctx;
            if (!ownsClusterTerminal()) return true;
            if (ctx >= 0 && ctx < CTX_CLUSTER) stockCtxBlocked = true;
            return false;
        }
    }

    /**
     * DisplayManagerMIB2High: a stock controller sets the terminal-1 update rate. Recorded for the hand-back; true =
     * apply it now; false = we own terminal 1 (our contexts run at 30).
     */
    public static boolean admitStockRate(int fps) {
        synchronized (LOCK) {
            if (fps >= 0) stockRateRequest = fps;
            if (!ownsClusterTerminal()) return true;
            if (fps >= 0) stockRateBlocked = true;
            return false;
        }
    }

    static boolean isPlatformSupported(FrameworkRef fw) {
        try {
            return fw != null && fw.framework() != null && fw.framework().getKombiType() != KOMBI_TYPE_G24;
        } catch (Throwable t) {
            return true;
        } /* only an explicit G24 value disables the feature */
    }

    /* desiredCtx is published by republish(), currentCtx is what the worker last
     * applied. Both are guarded by LOCK. */
    private static int desiredCtx = CTX_STOCK_CLUSTER;
    /* CTX_STOCK_CLUSTER = terminal 1 is stock's (boot, and after every hand-back); -1 = unknown
     * after a failed or abandoned write of ours, so the worker hands back to stock again. */
    private static int currentCtx = CTX_STOCK_CLUSTER;
    /* See ownsClusterTerminal(). Set with an OUR desiredCtx (LOCK), cleared by the hand-back. */
    private static volatile boolean ownsTerminal = false;
    /* Last terminal-1 context / update rate a stock controller asked for, -1 = none this boot. */
    private static volatile int stockCtxRequest = -1;
    private static volatile int stockRateRequest = -1;
    /* True when a stock write was actually blocked while ownsTerminal was set (guarded by LOCK). */
    private static boolean stockCtxBlocked = false;
    private static boolean stockRateBlocked = false;
    private static volatile boolean connected = false;
    private static volatile boolean navActive = false;
    /* A phone route owns BAP route guidance (published together with navActive). */
    private static volatile boolean routeGuidanceActive = false;
    private static volatile boolean altScreenActive = false; /* altscreen_render live video */
    /* Retain the profile through stop() for the asynchronous stock hand-back. */
    private static volatile boolean mostMap;
    /* False = no maneuver plane over the Audi map (AUDI_ARROW_OFF_FILE). Kept through stop() like mostMap. */
    private static volatile boolean audiArrow = true;
    private static boolean navHidePending;
    /* Driver's long-press choice survives phone sessions and car restarts. Loaded once so
     * reconnecting while a save is pending cannot replace the latest choice with stale disk state. */
    private static ClusterMapPreference mapPreference = ClusterMapPreference.onUnit();
    /* VC map tab (BAP MapViewAndOrientation lvdsMapIsVisible). -1 until the VC reports it.
     * Cockpit state, not session state: start()/stop() leave it alone. */
    private static volatile int vcMainMap = -1;
    /* Last "phone map hidden" state handed to the hooks, -1 = none since the hook's hello. */
    private static int lastHiddenSent = -1;
    /* Recorded at start() so stop() can flush hidden/RGI=0 even after CarPlayApp cleared active/owner. */
    private static int sessionOwner = CarPlayApp.OWNER_NONE;

    /** True for any of OUR CarPlay cluster contexts (drift-reconciled at 250 ms). */
    private static boolean isOurCarPlayContext(int c) {
        return c == CTX_CLUSTER || c == CTX_CLUSTER_VIDEO || c == CTX_CLUSTER_VIDEO_NAV;
    }

    /** Recompute desiredCtx from connected/navActive and wake the worker. Caller must NOT hold LOCK. */
    private static void republish() {
        synchronized (LOCK) {
            if (connected && isAltScreenShown()) {
                /* The phone map is live. Only the VC can composite a maneuver over it. */
                desiredCtx = navActive && !mostMap ? CTX_CLUSTER_VIDEO_NAV : CTX_CLUSTER_VIDEO;
            } else if (connected && navActive && !mostMap && audiArrow) {
                desiredCtx = CTX_CLUSTER; /* stock map + maneuver overlay */
            } else {
                desiredCtx = CTX_STOCK_CLUSTER;
            }
            if (isOurCarPlayContext(desiredCtx)) ownsTerminal = true; /* the hand-back clears it */
            sendRgiStateLocked();
            publishHiddenLocked();
            LOCK.notifyAll();
        }
        /* On MOST, or with the arrow off the Audi map, a saved Audi map can stay on stock throughout
         * guidance, with no context switch to update the GAL gate at route end or disconnect. */
        if ((mostMap || !audiArrow) && !ownsTerminal)
            com.luka.carplay.aa.VcMapViewGate.onClusterVideoShown(keepAudiMapVisible());
    }

    /** The driver's Audi map is on stock's own context during phone guidance, where ctx 80 would hold the GAL gate. */
    private static boolean keepAudiMapVisible() {
        if (!connected || !mapPreference.isStockMap()) return false;
        return mostMap ? navActive || altScreenActive : !audiArrow && navActive;
    }

    private static boolean readAudiArrow() {
        try {
            return !new java.io.File(System.getProperty("carplay.cluster.audiArrowOffFile", AUDI_ARROW_OFF_FILE))
                    .exists();
        } catch (Throwable t) {
            return true;
        }
    }

    /**
     * The cockpit shows no phone map: another VC tab, or the Audi map picked with a long roller press. The hooks pause
     * the cluster stream for it only with their opt-in marker (/mnt/app/root/cluster_video.pause_hidden); without it
     * this is information only.
     */
    private static boolean phoneMapHiddenLocked() {
        return connected && (mapPreference.isStockMap() || vcMainMap == 0);
    }

    private static int effectiveOwnerLocked() {
        if (sessionOwner != CarPlayApp.OWNER_NONE) return sessionOwner;
        return connected ? CarPlayApp.sessionOwner() : CarPlayApp.OWNER_NONE;
    }

    /**
     * CarPlay: CMD_ALT_HIDDEN to the AltScreen hook. Android Auto: /tmp/aa_cluster_hidden for the gal hook (no bus
     * peer). Only on change; the hook's hello resets the latch. Caller holds LOCK.
     */
    private static void publishHiddenLocked() {
        int hidden = phoneMapHiddenLocked() ? 1 : 0;
        if (hidden == lastHiddenSent) return;
        int owner = effectiveOwnerLocked();
        boolean sent;
        if (owner == CarPlayApp.OWNER_CARPLAY) {
            sent = CarplayBus.getInstance().sendBinary(CarplayBus.CMD_ALT_HIDDEN, new byte[] {(byte) hidden});
        } else if (owner == CarPlayApp.OWNER_ANDROID_AUTO) {
            sent = com.luka.carplay.aa.AaClusterView.publishHidden(hidden == 1);
        } else {
            sent = false;
        }
        if (sent) lastHiddenSent = hidden;
    }

    /**
     * Mirror the confirmed RGI presentation to the CarPlay hook; the AltScreen hook picks the Maps cluster URL from it:
     * the app's own turn card + ETA while our BAP/KDK presentation is idle (Waze, no route), the bare map once it is
     * live, so guidance never shows twice. Caller holds LOCK so edges cannot reorder; CarplayBus.sendBinary only
     * enqueues. The hook ignores repeats. Re-sent on the hook's hello, since a respawned hook starts at "off". (Ported
     * from luka-dev/mib2q-carplay-rgi AltScreenModule.)
     */
    private static boolean sendRgiStateLocked() {
        if (effectiveOwnerLocked() != CarPlayApp.OWNER_CARPLAY) return false; /* Android Auto has no stream 111 */
        boolean rgi = connected && navActive;
        return CarplayBus.getInstance().sendBinary(CarplayBus.CMD_ALT_RGI, new byte[] {(byte) (rgi ? 1 : 0)});
    }

    private static final CarplayBus.Listener HELLO_LISTENER =
            new CarplayBus.Listener() {
                public void onFrame(int type, int flags, byte[] payload, int len) {
                    synchronized (LOCK) {
                        sendRgiStateLocked();
                        lastHiddenSent = -1; /* a respawned hook starts at "shown" */
                        publishHiddenLocked();
                    }
                    /* ...and at the wide view: the cockpit's layout before /info (issue #68). Outside
                     * LOCK: the layer controller's APPLY_LOCK path calls back into this class. */
                    com.luka.carplay.cluster.ClusterLayerController.sendAltViewAreaToNewHook();
                }
            };

    /**
     * Fed by AltScreenModule from altscreen_render's liveness signal. When the CarPlay video plane (99) is producing
     * frames the cluster switches to the video context; when it stops we fall back to the stock-map maneuver context
     * (or plain stock).
     */
    public static void setAltScreenActive(boolean active) {
        synchronized (LOCK) {
            if (active && !connected) return;
            if (altScreenActive == active) return;
            altScreenActive = active;
        }
        if (mostMap) Log.i(TAG, "MOST video " + (active ? "live" : "stopped"));
        else Log.i(TAG, "altScreen video " + (active ? "live -> ctx 81/82" : "stopped -> ctx 74/80"));
        republish();
    }

    public static boolean isAltScreenActive() {
        return altScreenActive;
    }

    /** Phone video is live and the driver has not covered it with the stock map. */
    public static boolean isAltScreenShown() {
        return altScreenActive && !mapPreference.isStockMap();
    }

    public static boolean isMostMap() {
        return mostMap;
    }

    static boolean usesMostMap(FrameworkRef fw, int owner) {
        if (owner != CarPlayApp.OWNER_ANDROID_AUTO && owner != CarPlayApp.OWNER_CARPLAY) return false;
        try {
            return de.audi.tghu.navi.app.util.Util.isClusterMapMOST(fw.framework());
        } catch (Throwable t) {
            Log.w(TAG, "MOST map detection failed: " + t);
            return false;
        }
    }

    /* Runs on the module startup worker. The cluster hardware is fixed for the
     * boot. Keep the RAM marker across reconnects, including renderer restarts. */
    private static void publishMostWindow(int owner) {
        try {
            // Both renderer sources read the original Android Auto trial marker.
            new java.io.FileOutputStream(System.getProperty("carplay.cluster.mostFile", "/tmp/aa_cluster_most"))
                    .close();
            String source = owner == CarPlayApp.OWNER_CARPLAY ? "CarPlay" : "Android Auto";
            Log.i(TAG, source + " MOST map: window 99 800x298, ctx 81, 10 fps");
        } catch (Throwable t) {
            Log.w(TAG, "MOST window marker failed, keeping Audi map: " + t);
        }
    }

    /**
     * Long press of the left steering-wheel roller. Toggles the cluster between the phone map and the stock Audi map.
     * Picking the Audi map is ignored until the phone video is actually live, so a press during native-nav startup
     * cannot stick the cluster on the stock map before the phone map has been seen. Going back to the phone map always
     * works: with the pause option the Audi map hides the phone map, the hook stops its stream, the video is no longer
     * live, and this press is what restarts it.
     */
    public static void onSteeringWheelLongPress() {
        boolean stock;
        synchronized (LOCK) {
            if (!platformSupported || !connected || (!altScreenActive && !mapPreference.isStockMap())) {
                Log.i(
                        TAG,
                        "MFW long press ignored: connected="
                                + connected
                                + " video="
                                + altScreenActive
                                + " stockMap="
                                + mapPreference.isStockMap());
                return;
            }
            stock = !mapPreference.isStockMap();
            mapPreference.select(stock);
        }
        Log.i(TAG, "MFW long press: cluster -> " + (stock ? "stock map" : "phone map"));
        republish();
        com.luka.carplay.cluster.ClusterLayerController.reapply();
    }

    /** Fed by ScreenCombiBAPListener.updateMapVisibility() with the accepted stock value. */
    public static void onVcMainMapVisibility(boolean visible) {
        int v = visible ? 1 : 0;
        if (vcMainMap == v) return;
        vcMainMap = v;
        Log.i(TAG, "VC main map visible=" + visible);
        synchronized (LOCK) {
            publishHiddenLocked();
        }
    }

    /** -1 unknown, 0 another cockpit tab, 1 VC map tab. */
    public static int vcMainMapState() {
        return vcMainMap;
    }

    /**
     * Presentation latch, not merely route intent. RouteGuidance may set true only after the BAP presentation has
     * started (bap.onStart()); the renderer's FRAME_READY is not waited for. Navigation owns the context; VC alone
     * controls KDK opacity. On route end, retain the composition until VC withdraws visibility (Fct44), without a
     * guessed timer.
     */
    public static void setNavActive(boolean active) {
        synchronized (LOCK) {
            navHidePending =
                    !mostMap && !active && navActive && com.luka.carplay.cluster.ClusterLayerController.isKdkVisible();
            navActive = active || navHidePending;
        }
        republish();
    }

    /**
     * Called after the layer controller has applied the received Fct44 visibility. A View fade-out must not release
     * context while the route remains active.
     */
    public static void onVcKdkVisibility(boolean visible) {
        boolean release = false;
        synchronized (LOCK) {
            if (!visible && navHidePending) {
                navHidePending = false;
                navActive = false;
                release = true;
            }
        }
        if (release) republish();
    }

    /**
     * The cluster-layer visibility gate read by CombiMapController. It follows the confirmed BAP presentation and,
     * after route end, VC's own KDK withdrawal; never a stray stock KDK bit. With the arrow switched off the Audi map,
     * the layers stay stock's until the phone map is up.
     */
    public static boolean isNavActive() {
        return navActive && (mostMap || audiArrow || isAltScreenShown());
    }

    /**
     * RouteGuidance: a route's BAP presentation is up (true) or ended (false), independent of the overlay context.
     * Gates the steering-wheel route-info toggle (issue #9: in native-arrow mode navActive stays false, so every press
     * was dropped).
     */
    public static void setRouteGuidanceActive(boolean active) {
        routeGuidanceActive = active;
    }

    /** Route guidance shown on the VC by either arrow mode. */
    public static boolean isRouteGuidanceShown() {
        return navActive || routeGuidanceActive;
    }

    /* ------------------------------------------------------------
     * Cluster map view size (Audi View button / NAV_VIEW_SIZE_CHOICE).
     * There is no CarPlay video to resize on this branch; the flag drives only LOCAL geometry —
     * which KDK stage (popup/in-tube) and which native map plane (33/58) the maneuver overlay must
     * follow.  No hook command is sent.
     * ------------------------------------------------------------ */
    public static final int VIEWAREA_FULLSCREEN = 0;
    public static final int VIEWAREA_SMALLSCREEN = 1;
    private static volatile boolean smallScreenViewArea = false;
    private static volatile ViewAreaModeListener viewAreaModeListener;

    /** Lightweight notification for consumers whose cluster presentation differs by view area. */
    public interface ViewAreaModeListener {
        void onViewAreaModeChanged(int mode);
    }

    public static boolean isSmallScreenViewArea() {
        return smallScreenViewArea;
    }

    public static void setViewAreaModeListener(ViewAreaModeListener listener) {
        viewAreaModeListener = listener;
    }

    public static void clearViewAreaModeListener(ViewAreaModeListener listener) {
        if (viewAreaModeListener == listener) viewAreaModeListener = null;
    }

    /** Called by the stock NAV_VIEW_SIZE_CHOICE model: value 0=fullscreen, value 1=smallscreen. */
    public static void setViewAreaMode(int mode) {
        boolean small = (mode == VIEWAREA_SMALLSCREEN);
        if (smallScreenViewArea == small) return;
        smallScreenViewArea = small;
        ViewAreaModeListener listener = viewAreaModeListener;
        if (listener != null) {
            try {
                listener.onViewAreaModeChanged(small ? VIEWAREA_SMALLSCREEN : VIEWAREA_FULLSCREEN);
            } catch (Throwable t) {
                Log.w(TAG, "viewArea listener failed: " + t);
            }
        }
    }

    /* ------------------------------------------------------------
     * Route-info toggle (steering-wheel OK press).
     * Flips the cluster route-info text line between the next turn-to street and the
     * trip summary (ETA / arrival clock + remaining).  Driven by SteeringWheelInputModule.
     * ------------------------------------------------------------ */

    /** Route-info toggle seam driven by the raw MFW left-roller press listener. */
    public interface InfoModeListener {
        void onInfoModeToggle();
    }

    private static volatile InfoModeListener infoModeListener;

    public static void setInfoModeListener(InfoModeListener listener) {
        infoModeListener = listener;
    }

    public static void clearInfoModeListener(InfoModeListener listener) {
        if (infoModeListener == listener) infoModeListener = null;
    }

    /**
     * Raw DSI key 40 (left steering-wheel roller press). SteeringWheelInputModule already gates this callback to the
     * confirmed VC map tab; the toggle is meaningful only with active RGI.
     */
    public static void onSteeringWheelOkPressed() {
        if (!isConnected() || !isRouteGuidanceShown()) return;
        InfoModeListener listener = infoModeListener;
        if (listener == null) return;
        listener.onInfoModeToggle();
    }

    public String name() {
        return "screen";
    }

    public boolean start(FrameworkRef fw) {
        NavReadyMarker.watch(); /* releases the renderers (carplay_monitor.sh) */
        if (fw == null || !fw.isReady() || fw.framework() == null) return false;
        if (!isPlatformSupported(fw)) {
            platformSupported = false;
            enabled = false;
            Log.w(TAG, "disabled: G24 cluster has no ctx 80 maneuver composition");
            return true;
        }
        platformSupported = true;
        enabled = true;

        IDisplayManager d = null;
        try {
            if (fw.framework().getHMIService() != null) {
                d = fw.framework().getHMIService().getDisplayManager();
            }
        } catch (Throwable t) {
        }
        if (d == null) return false; /* DM not up yet → retry */
        int owner = CarPlayApp.sessionOwner();
        boolean most = usesMostMap(fw, owner);
        if (most) {
            publishMostWindow(owner);
            if (owner == CarPlayApp.OWNER_ANDROID_AUTO) com.luka.carplay.aa.AaClusterView.publish(true, "MOST", 0, 0);
        }
        if (d instanceof IDisplayManagerKombiControl) {
            com.luka.carplay.cluster.ClusterLayerController.bind((IDisplayManagerKombiControl) d, TERMINAL_CLUSTER);
        }

        boolean arrow = readAudiArrow();
        /* Publish the new session target before a new worker can observe currentCtx. */
        synchronized (LOCK) {
            /* A new DisplayManager (the first session, in practice the same object afterwards) is
             * stock's: the session starts on stock and the worker writes nothing until one of our
             * contexts is wanted (issue #75: no ctx 74 + 30 fps at connect). */
            if (dm != d) {
                dm = d;
                currentCtx = CTX_STOCK_CLUSTER;
                ownsTerminal = false;
                stockCtxBlocked = false;
                stockRateBlocked = false;
            }
            sessionOwner = owner;
            mostMap = most;
            audiArrow = arrow;
            connected = true;
            navActive = false;
            routeGuidanceActive = false;
            altScreenActive = false;
            navHidePending = false;
            desiredCtx = CTX_STOCK_CLUSTER;
            sendRgiStateLocked(); /* navActive is false here: reset the hook's URL state */
            lastHiddenSent = -1; /* a new session: publish the cockpit's state again */
            publishHiddenLocked();
        }
        CarplayBus.getInstance().on(CarplayBus.EVT_HELLO, HELLO_LISTENER);
        synchronized (LOCK) {
            /* Create the single persistent worker once; recreate only if it never started or died.
             * Assign the field ONLY after start() succeeds so a throw leaves worker==null for retry. */
            if (worker == null || !worker.isAlive()) {
                Thread w =
                        new Thread(
                                new Runnable() {
                                    public void run() {
                                        switchLoop();
                                    }
                                },
                                "carplay-cluster-switch");
                w.setDaemon(true);
                w.start();
                worker = w;
            }
            LOCK.notifyAll();
        }
        Log.i(
                TAG,
                "ready (DisplayManager acquired, cluster stays stock's until needed, saved map: "
                        + (mapPreference.isStockMap() ? "Audi" : "phone")
                        + (arrow ? "" : ", turn arrow on the Audi map OFF")
                        + ")");
        return true;
    }

    public void stop() {
        if (!enabled) return;
        enabled = false;
        /* Disconnect: publish stock (74); the single persistent worker restores it.  We deliberately
         * do NOT kill the worker or null dm — the worker being the sole always-live DM writer is what
         * makes stale-worker races impossible (no per-session worker to outlive its session). */
        synchronized (LOCK) {
            connected = false;
            navActive = false;
            routeGuidanceActive = false;
            altScreenActive = false;
            navHidePending = false;
        }
        CarplayBus.getInstance().off(CarplayBus.EVT_HELLO);
        republish();
        boolean reapplyLayers;
        synchronized (LOCK) {
            if (!connected) sessionOwner = CarPlayApp.OWNER_NONE;
            reapplyLayers = (currentCtx == CTX_STOCK_CLUSTER && !ownsTerminal);
        }
        if (reapplyLayers) {
            com.luka.carplay.cluster.ClusterLayerController.reapply();
        }
    }

    /* ============================================================
     * Switch worker — the single serialized DM writer.
     * ============================================================ */

    private void switchLoop() {
        contextWriterThread = Thread.currentThread();
        while (true) {
            int target;
            IDisplayManager d;
            boolean reconcileOnly = false;
            boolean releaseOnly = false;
            synchronized (LOCK) {
                while (dm == null) {
                    try {
                        LOCK.wait();
                    } catch (InterruptedException e) {
                        /* persistent worker */
                    }
                }
                if (desiredCtx == currentCtx) {
                    if (desiredCtx == CTX_STOCK_CLUSTER && ownsTerminal) {
                        /* A transient 80/81/82 claimed ownership and returned to stock before the
                         * worker ever switched terminal 1 away from stock. Release ownership and
                         * replay only stock requests actually blocked during that window. */
                        releaseOnly = true;
                    } else {
                        try {
                            if (isOurCarPlayContext(desiredCtx)) LOCK.wait(CONTEXT_RECONCILE_MS);
                            else LOCK.wait();
                        } catch (InterruptedException e) {
                            /* persistent worker */
                        }
                        if (dm == null || desiredCtx != currentCtx) continue;
                        if (desiredCtx == CTX_STOCK_CLUSTER && ownsTerminal) continue;
                        if (!isOurCarPlayContext(desiredCtx)) continue;
                        reconcileOnly = true;
                    }
                }
                target = desiredCtx;
                d = dm;
            }
            if (releaseOnly) {
                releaseUnappliedOwnership(d);
                continue;
            }
            if (reconcileOnly) {
                int actual;
                try {
                    actual = d.getCurrentContextID(TERMINAL_CLUSTER);
                } catch (Throwable t) {
                    Log.w(TAG, "context reconcile read failed: " + t);
                    continue;
                }
                if (actual != target) {
                    boolean retry = false;
                    synchronized (LOCK) {
                        if (dm == d && desiredCtx == target && currentCtx == target) {
                            currentCtx = -1;
                            retry = true;
                            LOCK.notifyAll();
                        }
                    }
                    if (retry)
                        Log.w(TAG, "physical context drift actual=" + actual + " desired=" + target + " -> reconcile");
                }
                continue;
            }
            applySwitch(target, d);
        }
    }

    /* What the last hand-back wrote (worker thread only). */
    private int handedCtx = -1;
    private int handedFps = -1;

    private static int stockContext() {
        int c = stockCtxRequest;
        return c >= 0 ? c : (mostMap ? CTX_BOUNCE : CTX_STOCK_CLUSTER);
    }

    /**
     * Stock's last rate. Without one: 0 on a Virtual Cockpit. Stock CombiMapController sets a rate only on a cluster
     * whose KDK is not built from displayables (sysConst 541 != 2), and until a session takes terminal 1 the encoder
     * sends no frame at all (eight saves that cover the whole boot). 10 fps there is a running encoder stock never
     * started (issue #138).
     */
    private static int stockRate() {
        int r = stockRateRequest;
        return r >= 0 ? r : (mostMap ? STOCK_CLUSTER_FPS : 0);
    }

    /** Terminal 1 back to stock's last request: encoder stopped, stock's context, stock's rate. */
    private void handBack(IDisplayManager d) {
        int ctx = stockContext();
        int fps = stockRate();
        d.setUpdateRate(TERMINAL_CLUSTER, 0);
        try {
            d.switchContext(ctx, TERMINAL_CLUSTER, null);
        } finally {
            if (fps != 0) d.setUpdateRate(TERMINAL_CLUSTER, fps);
        }
        handedCtx = ctx;
        handedFps = fps;
        Log.i(
                TAG,
                "cluster handed back to stock: ctx "
                        + ctx
                        + (stockCtxRequest >= 0 ? " (stock's last request)" : " (no stock request yet)")
                        + " at "
                        + fps
                        + " fps"
                        + (stockRateRequest >= 0
                                ? " (stock's)"
                                : fps == 0 ? " (stock set none: encoder off)" : " (stock full rate)"));
    }

    /**
     * Release ownsTerminal after a transient 80/81/82 desiredCtx reverted to stock before the worker ever wrote
     * terminal 1. Replays only stock writes actually blocked during that window, without touching the rate when we
     * never changed it.
     */
    private void releaseUnappliedOwnership(IDisplayManager d) {
        boolean released = false;
        try {
            while (true) {
                int replayCtx = -1;
                int replayFps = -1;
                synchronized (LOCK) {
                    if (dm != d || isOurCarPlayContext(desiredCtx)) return;
                    if (!stockCtxBlocked && !stockRateBlocked) {
                        ownsTerminal = false;
                        released = true;
                        break;
                    }
                    if (stockCtxBlocked) {
                        replayCtx = stockCtxRequest;
                        stockCtxBlocked = false;
                    }
                    if (stockRateBlocked) {
                        replayFps = stockRateRequest;
                        stockRateBlocked = false;
                    }
                }
                if (replayCtx >= 0) d.switchContext(replayCtx, TERMINAL_CLUSTER, null);
                if (replayFps >= 0) d.setUpdateRate(TERMINAL_CLUSTER, replayFps);
            }
        } catch (Throwable t) {
            Log.w(TAG, "transient ownership release failed: " + t);
            synchronized (LOCK) {
                if (dm == d && !isOurCarPlayContext(desiredCtx)) currentCtx = -1;
            }
            try {
                Thread.sleep(BOUNCE_SLEEP_MS);
            } catch (InterruptedException ie) {
                Thread.currentThread().interrupt();
            }
        }
        if (released) {
            com.luka.carplay.cluster.ClusterLayerController.reapply();
        }
    }

    /**
     * Perform ONE context switch (bounce + settle + select). Only this thread ever writes the DM, so there is no
     * cross-worker race; the loop re-runs if desiredCtx changed during the settle. Note: a stop()/start() landing in
     * the tiny window between the post-sleep recheck and the switchContext write can still cause ONE transient physical
     * write before the next loop restores the newly-desired ctx — it is self-healing. Closing it fully needs LOCK held
     * across a DSI IPC call → deadlock risk, not worth it for a cosmetic transient on connect/disconnect.
     */
    private void applySwitch(int ctx, IDisplayManager d) {
        try {
            if (ctx != CTX_STOCK_CLUSTER) {
                int from;
                synchronized (LOCK) {
                    from = currentCtx;
                }
                /* Bounce only when terminal 1 was stock's (or unknown after a failed write).
                 * 80/81/82 already have it running; a ctx 72 detour flashes the stock map
                 * and disowns planes 98 and 99. */
                if (from == CTX_STOCK_CLUSTER || from < 0) {
                    int bounce = (ctx != CTX_BOUNCE) ? CTX_BOUNCE : CTX_STOCK_CLUSTER;
                    d.switchContext(bounce, TERMINAL_CLUSTER, null);
                    try {
                        Thread.sleep(BOUNCE_SLEEP_MS);
                    } catch (InterruptedException ie) {
                        Thread.currentThread().interrupt();
                    }
                    /* Coalesce: if the desired target or the DM changed during the settle, abandon THIS
                     * switch (cluster is on the bounce ctx) and let the loop apply the latest desired. */
                    synchronized (LOCK) {
                        if (dm != d || desiredCtx != ctx) {
                            currentCtx = -1;
                            Log.i(TAG, "switch(" + ctx + ") superseded during bounce → " + desiredCtx);
                            return;
                        }
                    }
                }
                d.switchContext(ctx, TERMINAL_CLUSTER, null);
                d.setUpdateRate(TERMINAL_CLUSTER, mostMap ? STOCK_CLUSTER_FPS : CLUSTER_FPS);
                clusterActive = true;
            } else {
                /* Hand terminal 1 back to stock (issue #75): the context and rate stock last
                 * asked for, not ctx 74 at our 30 fps, which kept the cluster encoder at 30 fps
                 * on the shared video core until the next reboot. Stop before the switch as
                 * before. 0 fps stays only where stock never started the encoder (stockRate()).
                 * Keep ownsTerminal held until handBack matches the latest stock request, so no
                 * blocked stock write can be lost or race with a second handBack(). */
                while (true) {
                    synchronized (LOCK) {
                        stockCtxBlocked = false;
                        stockRateBlocked = false;
                    }
                    handBack(d);
                    synchronized (LOCK) {
                        if (dm != d || isOurCarPlayContext(desiredCtx)) break;
                        if (!stockCtxBlocked
                                && !stockRateBlocked
                                && handedCtx == stockContext()
                                && handedFps == stockRate()) {
                            ownsTerminal = false;
                            break;
                        }
                    }
                }
                clusterActive = false;
            }
            synchronized (LOCK) {
                if (dm == d) currentCtx = ctx;
            }
            /* Context composition is now final: replay the last KDK popup geometry so a
             * navActive edge cannot leave planes 98/101/102 at their previous opacity. */
            com.luka.carplay.cluster.ClusterLayerController.reapply();
            /* Android Auto: keep the VC in its map view while plane 99 is on terminal 1, and
             * while the driver picked the Audi map with a long press (ctx 80). Forwarding
             * setGALState(true) there showed the Audi map for a moment, then the empty
             * "navigation on mobile device" layout, which also hid plane 99 after the next
             * long press (car logs 2026-11-03, saves 001/002). */
            com.luka.carplay.aa.VcMapViewGate.onClusterVideoShown(
                    ctx == CTX_CLUSTER_VIDEO
                            || ctx == CTX_CLUSTER_VIDEO_NAV
                            || (mapPreference.isStockMap() && ctx != CTX_STOCK_CLUSTER)
                            || keepAudiMapVisible());
            Log.i(TAG, "cluster -> ctx " + ctx + " (active=" + clusterActive + ")");
        } catch (Throwable t) {
            Log.w(TAG, "switch(" + ctx + ") failed: " + t);
            synchronized (LOCK) {
                if (dm == d) currentCtx = -1;
            }
            /* Throttle the retry: the bounce write and the stock path have no settle sleep, so a
             * persistently-throwing switchContext would otherwise hot-spin (busy loop + log flood). */
            try {
                Thread.sleep(BOUNCE_SLEEP_MS);
            } catch (InterruptedException ie) {
                Thread.currentThread().interrupt();
            }
        }
    }
}
