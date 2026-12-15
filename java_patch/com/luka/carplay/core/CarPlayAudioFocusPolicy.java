/*
 * Policy for CarPlay entertainment audio focus persistence and cold-boot silence.
 *
 * Stock TerminalMode skips storing 43/48 in its persistent audio source slot
 * (namespace 1008, key 2) and releases focus back to lastAudioContext (typically
 * FM Tuner) whenever playback stops or at disconnect/shutdown.  Keeping CarPlay
 * audio remembered across ignition cycles requires:
 *   1. Persisting our own marker (namespace 1009, key 1017, registered in
 *      FlushValuesDict) while CarPlay owns focus 43/48;
 *   2. Claiming entertainment audio focus 48 at AudioManager startup (before
 *      Tuner plays, or immediately silencing Tuner if it started first) when
 *      the persisted marker identifies CarPlay as the last audio source;
 *   3. Clearing the marker immediately on an explicit manual switch to a
 *      non-CarPlay audio source (Radio/Media), or after a 5 s grace following a
 *      genuine mid-drive disconnect so ignition-off teardown preserves CarPlay.
 *
 * Copyright (c) 2026 LuKa (@LuKa_dev)
 */
package com.luka.carplay.core;

import com.luka.carplay.framework.Log;
import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.audio.IAudioManager;
import de.audi.app.terminalmode.device.TMDevice;
import de.audi.app.terminalmode.dsi.AbstractDispatcherRunnable;
import de.audi.atip.audio.IAudioFocusManager;
import de.audi.atip.base.IFrameworkAccess;
import de.audi.atip.start.ILastmodeHandler;
import de.audi.atip.storage.IStorageAccess;
import de.audi.tghu.storage.FlushValuesDict;

public final class CarPlayAudioFocusPolicy {
    private static final String TAG = "AudioFocusPolicy";
    public static final int STORAGE_NAMESPACE = 1009;
    public static final int KEY_LAST_AUDIO_CARPLAY = 1017;
    public static final long DISCONNECT_CLEAR_DELAY_MS = 5000L;
    private static final long BOOT_ACK_WINDOW_MS = 3000L;
    private static final int APP_TERMINALMODE_UI = 43;
    private static final int APP_TERMINALMODE_AUDIO = 48;

    private static final Object LOCK = new Object();
    private static boolean storageRegistered;
    private static IContext context;
    private static IAudioManager audioManager;
    private static int cachedPersistedFlag = -1;
    private static boolean bootHoldPending;
    private static boolean awaitingBootFocusAck;
    private static boolean bootStaleFocusAbsorbed;
    private static long bootAckDeadlineMs;
    private static long suppressDisconnectClearUntilMs;
    private static int disconnectClearGen;
    private static boolean triggeredFirstAudio;

    private CarPlayAudioFocusPolicy() { }

    /** Reset static state for headless unit tests. */
    public static void resetForTest() {
        synchronized (LOCK) {
            context = null;
            audioManager = null;
            cachedPersistedFlag = -1;
            bootHoldPending = false;
            awaitingBootFocusAck = false;
            bootStaleFocusAbsorbed = false;
            bootAckDeadlineMs = 0L;
            suppressDisconnectClearUntilMs = 0L;
            disconnectClearGen++;
            triggeredFirstAudio = false;
        }
    }

    // TerminalMode owns 43 and 48 for both CarPlay and Android Auto. A focus
    // notification can arrive before activation or after a device has gone.
    private static int projectionOwner(IContext ctx) {
        try {
            TMDevice device = ctx.getDeviceManager().getActiveDevice();
            if (device != null) {
                if (device.isAndroidAutoDevice()) return CarPlayApp.OWNER_ANDROID_AUTO;
                return device.isCarplayDevice() ? CarPlayApp.OWNER_CARPLAY : -1;
            }
        } catch (Throwable ignored) { }
        return CarPlayApp.sessionOwner();
    }

    /** Called at the start of stock AudioManager.init(). */
    public static void onAudioManagerInit(IContext ctx, IAudioManager mgr) {
        if (!com.luka.carplay.connectivity.AudioSettings.INCLUDED) return;
        if (!storageRegistered) {
            storageRegistered = true;
            try {
                FlushValuesDict.register(STORAGE_NAMESPACE, KEY_LAST_AUDIO_CARPLAY);
            } catch (Throwable t) {
                Log.w(TAG, "FlushValuesDict register failed: " + t);
            }
        }
        int stored = readStoredFlag(ctx);
        int lmAudio = readLastmodeAudio(ctx);
        int owner = projectionOwner(ctx);
        boolean shouldHoldBoot = stored == 1
                && (owner == CarPlayApp.OWNER_NONE || owner == CarPlayApp.OWNER_CARPLAY);
        synchronized (LOCK) {
            context = ctx;
            audioManager = mgr;
            cachedPersistedFlag = stored;
            bootHoldPending = shouldHoldBoot;
            awaitingBootFocusAck = false;
            bootStaleFocusAbsorbed = false;
            bootAckDeadlineMs = 0L;
            suppressDisconnectClearUntilMs = 0L;
            disconnectClearGen++;
            triggeredFirstAudio = false;
        }
        if (stored == 1 && !shouldHoldBoot) {
            // Another projection is already active. Drop the old marker even
            // if TerminalMode never sends a new focus callback.
            onAudioFocusChanged(APP_TERMINALMODE_AUDIO, true, mgr);
        }
        if (shouldHoldBoot) {
            Log.i(TAG, "cold-boot hold armed (stored=" + stored + " lmAudio=" + lmAudio + ")");
        }
        if (shouldHoldBoot && lmAudio == APP_TERMINALMODE_AUDIO) {
            triggerFirstAudioOnce(ctx);
        }
    }

    /** Called when AudioManager$3 binds the real IAudioFocusManager. */
    public static void onAudioFocusManagerBound(IAudioFocusManager focusMgr, IAudioManager mgr) {
        if (focusMgr == null) {
            return;
        }
        if (focusMgr.getClass().getName().endsWith("NullAudioFocusManager")) {
            return;
        }
        IContext ctx;
        boolean claimBootFocus;
        synchronized (LOCK) {
            ctx = context;
            if (mgr != null) {
                audioManager = mgr;
            }
            claimBootFocus = bootHoldPending;
            if (claimBootFocus) {
                bootHoldPending = false;
                awaitingBootFocusAck = true;
                bootAckDeadlineMs = System.currentTimeMillis() + BOOT_ACK_WINDOW_MS;
            }
        }
        if (claimBootFocus) {
            int owner = projectionOwner(ctx);
            if (owner != CarPlayApp.OWNER_NONE && owner != CarPlayApp.OWNER_CARPLAY) {
                onAudioFocusChanged(APP_TERMINALMODE_AUDIO, true, mgr);
                return;
            }
        }
        if (claimBootFocus && ctx != null && readLastmodeAudio(ctx) == APP_TERMINALMODE_AUDIO) {
            triggerFirstAudioOnce(ctx);
        }
        if (claimBootFocus && mgr != null) {
            Log.i(TAG, "claiming entertainment audio focus 48 at boot (silence until CarPlay)");
            try {
                mgr.requestAudioFocus();
            } catch (Throwable t) {
                Log.w(TAG, "requestAudioFocus at boot failed: " + t);
            }
        }
    }

    /** Called at the end of AudioManager$AudioFocusClient$1.run() for terminal 0. */
    public static void onAudioFocusChanged(int appId, boolean isTerminalMode, IAudioManager mgr) {
        IContext ctx;
        synchronized (LOCK) {
            ctx = context;
            if (ctx == null || (mgr != null && audioManager != mgr)) return;
        }
        boolean terminal = isTerminalMode || appId == APP_TERMINALMODE_UI || appId == APP_TERMINALMODE_AUDIO;
        int owner = terminal ? projectionOwner(ctx) : CarPlayApp.OWNER_NONE;
        // A boot claim acknowledging itself must never create a new marker.
        if (terminal && owner == CarPlayApp.OWNER_NONE) {
            synchronized (LOCK) {
                if (context == ctx) {
                    // Once the boot request settles, a radio selection is real.
                    awaitingBootFocusAck = false;
                    bootAckDeadlineMs = 0L;
                }
            }
            return;
        }
        boolean isCpAudio = terminal && owner == CarPlayApp.OWNER_CARPLAY;
        try {
            com.luka.carplay.tone.SoundProcessingProfiles.onAudioFocusSourceChanged(isCpAudio);
        } catch (Throwable ignored) { }
        int persistTarget = -1;
        synchronized (LOCK) {
            if (ctx != context) return;
            if (isCpAudio) {
                bootHoldPending = false;
                awaitingBootFocusAck = false;
                bootStaleFocusAbsorbed = false;
                bootAckDeadlineMs = 0L;
                suppressDisconnectClearUntilMs = 0L;
                disconnectClearGen++;
                if (cachedPersistedFlag != 1) {
                    cachedPersistedFlag = 1;
                    persistTarget = 1;
                }
            } else {
                long now = System.currentTimeMillis();
                if (!terminal && !bootStaleFocusAbsorbed
                        && (bootHoldPending || (awaitingBootFocusAck && now < bootAckDeadlineMs))) {
                    /* Initial LastmodeHandler$2 callback while boot claim is in flight: preserve flag. */
                    bootStaleFocusAbsorbed = true;
                    return;
                }
                bootHoldPending = false;
                awaitingBootFocusAck = false;
                bootStaleFocusAbsorbed = false;
                bootAckDeadlineMs = 0L;
                if (!terminal && now < suppressDisconnectClearUntilMs) {
                    /* Disconnect release scheduled a delayed clear in case MMI is shutting down. */
                    return;
                }
                suppressDisconnectClearUntilMs = 0L;
                disconnectClearGen++;
                if (cachedPersistedFlag != 0) {
                    cachedPersistedFlag = 0;
                    persistTarget = 0;
                }
            }
        }
        if (persistTarget != -1) {
            writeStoredFlag(ctx, persistTarget);
            Log.i(TAG, "persisted lastAudioCarPlay=" + persistTarget + " (appId=" + appId + ")");
        }
    }

    /** TerminalMode can keep focus across a change of phone without sending a fresh 48 event. */
    public static void onProjectionActivated(IContext ctx) {
        try {
            IAudioManager mgr = ctx.getAudioManager();
            if (mgr != null && mgr.hasAudioFocus()) onAudioFocusChanged(APP_TERMINALMODE_AUDIO, true, mgr);
        } catch (Throwable t) {
            Log.w(TAG, "could not check projection focus: " + t);
        }
    }

    /** Re-sync current entertainment audio focus into SoundProcessingProfiles on CarPlay activate. */
    public static void syncCurrentFocusToSoundProfiles() {
        IAudioManager mgr;
        synchronized (LOCK) {
            mgr = audioManager;
        }
        if (mgr == null) return;
        try {
            if (mgr.hasAudioFocus()) {
                com.luka.carplay.tone.SoundProcessingProfiles.onAudioFocusSourceChanged(true);
            }
        } catch (Throwable ignored) {}
    }

    /** Called by ReleaseAudioFocus immediately before releasing to lastAudioContext on real disconnect. */
    public static void onDisconnectRelease(IContext ctx) {
        final int gen;
        IContext targetCtx;
        synchronized (LOCK) {
            if (ctx != null) {
                context = ctx;
            }
            targetCtx = context;
            suppressDisconnectClearUntilMs = System.currentTimeMillis() + DISCONNECT_CLEAR_DELAY_MS;
            gen = ++disconnectClearGen;
        }
        if (targetCtx == null || targetCtx.getDispatcher() == null) {
            return;
        }
        try {
            targetCtx.getDispatcher().execute(
                new AbstractDispatcherRunnable("CarPlayAudioFocusPolicy.disconnectClear") {
                    public void run() {
                        clearFlagOnDisconnectTimer(gen);
                    }
                },
                DISCONNECT_CLEAR_DELAY_MS
            );
        } catch (Throwable t) {
            Log.w(TAG, "schedule disconnectClear failed: " + t);
        }
    }

    /** Called at the start of stock AudioManager.deinit(). */
    public static void onAudioManagerDeinit() {
        synchronized (LOCK) {
            bootHoldPending = false;
            awaitingBootFocusAck = false;
            bootStaleFocusAbsorbed = false;
            bootAckDeadlineMs = 0L;
            suppressDisconnectClearUntilMs = 0L;
            disconnectClearGen++;
            triggeredFirstAudio = false;
            context = null;
            audioManager = null;
        }
    }

    private static void clearFlagOnDisconnectTimer(int gen) {
        IContext ctx;
        synchronized (LOCK) {
            if (gen != disconnectClearGen || context == null) {
                return;
            }
            ctx = context;
            suppressDisconnectClearUntilMs = 0L;
            if (cachedPersistedFlag == 0) {
                return;
            }
            cachedPersistedFlag = 0;
        }
        writeStoredFlag(ctx, 0);
        Log.i(TAG, "cleared lastAudioCarPlay=0 after sustained non-shutdown disconnect");
    }

    private static void triggerFirstAudioOnce(IContext ctx) {
        synchronized (LOCK) {
            if (triggeredFirstAudio) {
                return;
            }
            triggeredFirstAudio = true;
        }
        try {
            IFrameworkAccess fw = ctx != null ? ctx.getFramework() : null;
            ILastmodeHandler lm = fw != null ? fw.getLastmodeHandler() : null;
            if (lm != null) {
                lm.triggerFirstAudio(ctx.getTerminalId());
                Log.i(TAG, "triggered first audio for TerminalModeAudio (48)");
            }
        } catch (Throwable t) {
            Log.w(TAG, "triggerFirstAudio failed: " + t);
        }
    }

    private static int readLastmodeAudio(IContext ctx) {
        try {
            IFrameworkAccess fw = ctx != null ? ctx.getFramework() : null;
            ILastmodeHandler lm = fw != null ? fw.getLastmodeHandler() : null;
            if (lm != null) {
                return lm.getLastmodeAudio(ctx.getTerminalId());
            }
        } catch (Throwable ignored) { }
        return -1;
    }

    private static int readStoredFlag(IContext ctx) {
        try {
            IFrameworkAccess fw = ctx != null ? ctx.getFramework() : null;
            IStorageAccess storage = fw != null ? fw.getStorageMgr() : null;
            if (storage != null) {
                return storage.getInt(STORAGE_NAMESPACE, KEY_LAST_AUDIO_CARPLAY, 0);
            }
        } catch (Throwable ignored) { }
        return 0;
    }

    private static void writeStoredFlag(IContext ctx, int value) {
        try {
            IFrameworkAccess fw = ctx != null ? ctx.getFramework() : null;
            IStorageAccess storage = fw != null ? fw.getStorageMgr() : null;
            if (storage != null) {
                storage.setInt(STORAGE_NAMESPACE, KEY_LAST_AUDIO_CARPLAY, value);
            }
        } catch (Throwable t) {
            Log.w(TAG, "writeStoredFlag failed: " + t);
        }
    }
}
