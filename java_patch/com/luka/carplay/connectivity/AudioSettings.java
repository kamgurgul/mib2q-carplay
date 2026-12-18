/* Spatial Audio and UpMix for the MMI: the audio half of luka-dev's CarPlaySettingsUi
 * (MHI2Q, hook/audio), Copyright (c) 2026 LuKa (@LuKa_dev). Fork adaptation Copyright (c) 2026.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * The two switches live in this fork's file-backed CarPlaySettings (SPATIAL, UPMIX: GEM-style
 * files under /mnt/app/root), not in HMI storage as upstream.  The hook only learns them over
 * CarplayBus: sticky CMD_SPATIAL / CMD_UPMIX at HMI start and on every change, replayed to each
 * hook that connects later.  Whether they change any sound is the hook's call, from what the
 * installer wrote to ENV_FILE (amplifier and audio driver); the rows are greyed out otherwise.
 * Upstream's tone classes (com.luka.carplay.tone) call the CarPlaySettingsUi names, which
 * delegate here.  Java 1.4 / Foundation 1.1.
 */
package com.luka.carplay.connectivity;

import com.luka.carplay.bus.CarplayBus;
import com.luka.carplay.framework.Log;
import com.luka.carplay.tone.SoundControlUi;
import com.luka.carplay.tone.SoundProcessingProfiles;

import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.audio.IAudioManager;
import de.audi.atip.base.IFrameworkAccess;
import de.audi.atip.hmi.event.EventDispatcher;
import de.audi.atip.hmi.event.RunnableEvent;
import de.audi.atip.interapp.audio.AmplifierListener;
import de.audi.atip.storage.IStorageAccess;
import de.audi.tghu.storage.FlushValuesDict;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.MenuItemController;

import java.io.FileInputStream;

public final class AudioSettings {
    // build_java.sh sets this to false in the generated AUDIO=0 source.
    public static final boolean INCLUDED = true;

    private static final String TAG = "AudioSettings";

    /** Written by the installer (custom.sh, audio stage), sourced by carplay_startup.sh. */
    public static final String ENV_FILE = "/mnt/app/root/hooks/carplay_audio.env";

    /* "Sound processing" (the amplifier's own surround switch) as the owner left it: upstream's
     * key in the Sound app's HMI storage namespace, which SoundProcessingProfiles reads too. */
    private static final int NAMESPACE = 1009;
    private static final int KEY_SOUND_PROCESSING = 1008;

    private static final CarPlaySettings settings = CarPlaySettings.onUnit();
    private static volatile IFrameworkAccess fw;

    /** Stock AmplifierListener type: -1 unknown, 0 audio management, 1..3 internal, above external. */
    private static volatile int amplifier = -1;

    /** -1 not read yet, 0 the hook bypasses every sample, 1 it processes (external amplifier). */
    private static volatile int hookPolicy = -1;

    /** -1 not read yet, 0 stock 5.1 amplifier, 1 upgraded 5.1.2 (AUDIO_AMP_MODE=external_512). */
    private static volatile int amp512Policy = -1;

    private static volatile int currentSpatial = CarPlaySettings.defaultValue(CarPlaySettings.SPATIAL);
    private static volatile int currentLevel = CarPlaySettings.defaultValue(CarPlaySettings.UPMIX);
    private static final MenuItemController[] rows = new MenuItemController[CarPlaySettings.COUNT];
    private static final int[] tuning = {1, 1, 0, 0, 0};
    private static boolean initialized;

    /** Tests: choices stay in memory (no mount, no file, no revert from the settings worker). */
    private static volatile boolean persist = true;

    /** TerminalMode component init (and so boot) can run again; one amplifier listener is enough. */
    private static boolean amplifierWatched;

    private AudioSettings() {}

    /** HMI start (CarPlayApp.startTransport): stored values to the hook, amplifier watch. Never throws. */
    public static void boot(IFrameworkAccess framework) {
        if (!INCLUDED) return;
        try {
            fw = framework;
            try {
                SoundControlUi.setFramework(framework);
                SoundProcessingProfiles.setFramework(framework);
            } catch (Throwable t) {
                Log.w(TAG, "sound profiles: " + t);
            }
            try {
                FlushValuesDict.register(NAMESPACE, KEY_SOUND_PROCESSING);
            } catch (Throwable t) {
                Log.w(TAG, "flush key not registered: " + t);
            }
            synchronized (AudioSettings.class) {
                if (!amplifierWatched) amplifierWatched = watchAmplifier(framework);
            }
            currentSpatial = settings.get(CarPlaySettings.SPATIAL);
            synchronized (AudioSettings.class) {
                currentLevel = settings.get(CarPlaySettings.UPMIX);
                for (int i = 0; i < tuning.length; i++) tuning[i] = settings.get(CarPlaySettings.CENTER + i);
                initialized = true;
            }
            sendSpatial(currentSpatial);
            sendUpmix();
            try {
                SoundProcessingProfiles.sendAudioHeightCfgToHook();
            } catch (Throwable ignored) {
            }
            Log.i(
                    TAG,
                    "boot spatial="
                            + currentSpatial
                            + " upmix="
                            + currentLevel
                            + " hook="
                            + (hookProcessesAudio() ? "processes" : "bypass")
                            + (isAmp512() ? " amp=5.1.2" : ""));
        } catch (Throwable t) {
            Log.w(TAG, "boot failed: " + t);
        }
    }

    private static boolean watchAmplifier(IFrameworkAccess framework) {
        try {
            framework
                    .getBundleCxt()
                    .registerService(
                            AmplifierListener.class.getName(),
                            new AmplifierListener() {
                                public void updateAmplifier(int type) {
                                    synchronized (AudioSettings.class) {
                                        amplifier = type;
                                        if (initialized) sendUpmix();
                                    }
                                    try {
                                        SoundControlUi.updateAmplifier(type);
                                    } catch (Throwable t) {
                                        Log.w(TAG, "sound controls: " + t);
                                    }
                                    requestRowsEnabledState();
                                    Log.i(
                                            TAG,
                                            "amplifier "
                                                    + type
                                                    + (available()
                                                            ? " (audio controls enabled)"
                                                            : " (audio controls disabled)"));
                                }
                            },
                            null);
            return true;
        } catch (Throwable t) {
            Log.w(TAG, "amplifier not watched, audio controls stay disabled: " + t);
            return false;
        }
    }

    public static IFrameworkAccess framework() {
        IFrameworkAccess f = fw;
        if (f == null) {
            try {
                f = SoundControlUi.getFramework();
            } catch (Throwable ignored) {
            }
        }
        return f;
    }

    /* ---- state the tone classes read ---- */

    public static int currentLevel() {
        return currentLevel;
    }

    public static boolean isSpatialEnabled() {
        return currentSpatial != 0;
    }

    /** External amplifier reported by the car and audio processing enabled by the installer. */
    public static boolean available() {
        return INCLUDED && amplifier > 3 && hookProcessesAudio();
    }

    public static boolean isAmp512() {
        int p = amp512Policy;
        if (p < 0) {
            p = "external_512".equals(readAmpMode(ENV_FILE)) ? 1 : 0;
            amp512Policy = p;
        }
        return p == 1;
    }

    /**
     * The hook's own view: AUDIO_AMP_MODE external or external_512 in ENV_FILE. No file (no audio stage installed) or
     * any other mode means the hook bypasses every sample.
     */
    static boolean hookProcessesAudio() {
        int p = hookPolicy;
        if (p < 0) {
            p = readHookPolicy(ENV_FILE) ? 1 : 0;
            hookPolicy = p;
            if (p == 0) Log.i(TAG, "hook audio policy is bypass (" + ENV_FILE + "); audio controls disabled");
        }
        return p == 1;
    }

    public static boolean readHookPolicy(String path) {
        String mode = readAmpMode(path);
        return "external".equals(mode) || "external_512".equals(mode);
    }

    /** Value of the "AUDIO_AMP_MODE=" line (with or without export), or null. */
    public static String readAmpMode(String path) {
        FileInputStream in = null;
        try {
            in = new FileInputStream(path);
            byte[] buf = new byte[4096];
            int n = 0, r;
            while (n < buf.length && (r = in.read(buf, n, buf.length - n)) > 0) n += r;
            String text = new String(buf, 0, n, "ISO-8859-1");
            int at = 0;
            while (at < text.length()) {
                int end = text.indexOf('\n', at);
                if (end < 0) end = text.length();
                String line = text.substring(at, end).trim();
                if (line.startsWith("export ")) line = line.substring(7).trim();
                if (line.startsWith("AUDIO_AMP_MODE=")) {
                    String v = line.substring(15).trim();
                    if (v.length() >= 2 && (v.charAt(0) == '"' || v.charAt(0) == '\''))
                        v = v.substring(1, v.length() - 1);
                    return v;
                }
                at = end + 1;
            }
            return null;
        } catch (Throwable t) {
            return null;
        } finally {
            try {
                if (in != null) in.close();
            } catch (Throwable ignored) {
            }
        }
    }

    public static void keepInMemoryForTest() {
        persist = false;
    }

    static boolean persists() {
        return persist;
    }

    /** Tests: pretend the installer wrote this mode. */
    public static void setAmpModeForTest(String mode, int amplifierType) {
        hookPolicy = "external".equals(mode) || "external_512".equals(mode) ? 1 : 0;
        amp512Policy = "external_512".equals(mode) ? 1 : 0;
        amplifier = amplifierType;
    }

    /**
     * A CarPlay session started or ended (CarPlayApp, outside its lock). On start the profiles also learn who holds
     * entertainment audio now; CarPlayAudioFocusPolicy reports changes.
     */
    public static void onCarPlaySession(Object context, boolean carPlay) {
        if (carPlay && context instanceof IContext) {
            IAudioManager audio = ((IContext) context).getAudioManager();
            if (audio != null) SoundProcessingProfiles.onAudioFocusSourceChanged(audio.hasAudioFocus());
        }
        SoundProcessingProfiles.onCarPlayConnected(carPlay);
    }

    /* ---- changes ---- */

    /** UpMix level from the tone menu (SoundProcessingProfiles.setCp20Upmix). */
    public static void selectUpmix(int level) {
        if (!CarPlaySettings.valid(CarPlaySettings.UPMIX, level)) return;
        CarPlaySettingsUi.select(CarPlaySettings.UPMIX, level); // as the row: hook now, file by the worker
    }

    /**
     * A Spatial/UpMix row or the tone menu picked a value: the hook hears it now, the file is written by the settings
     * worker. HMI thread.
     */
    static synchronized void onSelected(int key, int value) {
        if (!CarPlaySettings.valid(key, value)) return;
        if (key == CarPlaySettings.SPATIAL) {
            if (currentSpatial == value) return;
            currentSpatial = value;
            sendSpatial(value);
            try {
                SoundProcessingProfiles.onAudioFormatPolicyChanged();
            } catch (Throwable ignored) {
            }
            Log.i(TAG, "spatial " + value);
        } else if (key == CarPlaySettings.UPMIX) {
            if (currentLevel == value) return;
            currentLevel = value;
            sendUpmix();
            requestRowsEnabledState();
            try {
                SoundProcessingProfiles.onUpmixChangedExternally(value);
            } catch (Throwable ignored) {
            }
            Log.i(TAG, "upmix " + value);
        } else if (isAudioKey(key)) {
            int i = key - CarPlaySettings.CENTER;
            if (tuning[i] == value) return;
            tuning[i] = value;
            sendUpmix();
        }
    }

    /** The settings worker settled on the stored value (a failed save keeps the old one). */
    static void onStored(int key, int value) {
        onSelected(key, value);
    }

    private static void sendSpatial(int enable) {
        boolean sent = CarplayBus.getInstance().sendStickyBinary(CarplayBus.CMD_SPATIAL, new byte[] {(byte) enable});
        if (!sent) Log.i(TAG, "spatial " + enable + " queued for the next hook connect");
    }

    /* One sticky snapshot so reconnects cannot lose a trim or a change of amplifier. */
    static synchronized byte[] upmixPayload() {
        byte[] data = new byte[7];
        data[0] = (byte) currentLevel;
        for (int i = 0; i < tuning.length; i++) data[i + 1] = (byte) tuning[i];
        data[6] = (byte) (SoundControlUi.boseAudioPilotAmp(amplifier) ? 1 : 0);
        return data;
    }

    private static void sendUpmix() {
        boolean sent = CarplayBus.getInstance().sendStickyBinary(CarplayBus.CMD_UPMIX, upmixPayload());
        if (!sent) Log.i(TAG, "upmix " + currentLevel + " queued for the next hook connect");
    }

    /* ---- the Sound app's own "Sound processing" switch (HMI storage, as upstream) ---- */

    public static int storedSoundProcessing() {
        try {
            IFrameworkAccess f = framework();
            IStorageAccess s = f != null ? f.getStorageMgr() : null;
            int v = s != null ? s.getInt(NAMESPACE, KEY_SOUND_PROCESSING, 1) : 1;
            return v == 0 ? 0 : 1;
        } catch (Throwable t) {
            return 1;
        }
    }

    public static void storeSoundProcessing(int on) {
        try {
            IFrameworkAccess f = framework();
            if (f != null) f.getStorageMgr().setInt(NAMESPACE, KEY_SOUND_PROCESSING, on != 0 ? 1 : 0);
            else Log.w(TAG, "sound processing not stored: no framework yet");
        } catch (Throwable t) {
            Log.w(TAG, "store sound processing failed: " + t);
        }
    }

    /* ---- the Audio category ---- */

    static boolean isAudioKey(int key) {
        return key == CarPlaySettings.SPATIAL || key == CarPlaySettings.UPMIX
                || (key >= CarPlaySettings.CENTER && key <= CarPlaySettings.PEAK);
    }

    /** HMI thread, while the CarPlay settings screen is built. */
    static void registerRow(int key, MenuItemController item) {
        if (!isAudioKey(key)) return;
        rows[key] = item;
        try {
            item.setEnabled(available() && active(key));
        } catch (Throwable t) {
            Log.w(TAG, "row state: " + t);
        }
    }

    /** Amplifier callbacks come from outside the HMI thread: apply the latest state there. */
    static void requestRowsEnabledState() {
        try {
            if (rows[CarPlaySettings.SPATIAL] == null) return;
            IFrameworkAccess f = fw;
            if (f == null || f.getHMIService() == null) return;
            EventDispatcher dispatcher = f.getHMIService().getEventDispatcher();
            if (dispatcher == null) return;
            Runnable sync =
                    new Runnable() {
                        public void run() {
                            syncRowsEnabledState();
                        }
                    };
            if (dispatcher.isDispatchThread()) sync.run();
            else dispatcher.postEvent(new RunnableEvent(sync));
        } catch (Throwable t) {
            Log.w(TAG, "audio rows update not scheduled: " + t);
        }
    }

    static boolean active(int key) {
        return key < CarPlaySettings.CENTER || key > CarPlaySettings.SEAT || currentLevel != CarPlaySettings.UPMIX_OFF;
    }

    /** HMI thread. A disabled row keeps its value, focus and bindings. */
    static void syncRowsEnabledState() {
        try {
            boolean enabled = available();
            for (int k = 0; k < rows.length; k++)
                if (rows[k] != null) rows[k].setEnabled(enabled && active(k));
        } catch (Throwable t) {
            Log.w(TAG, "audio rows update failed: " + t);
        }
    }
}
