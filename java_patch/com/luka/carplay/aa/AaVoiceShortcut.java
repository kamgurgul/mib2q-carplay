package com.luka.carplay.aa;

import com.luka.carplay.framework.Log;

import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.SmartphoneManager.SmartphoneType;
import de.audi.app.terminalmode.smartphone.ISpeechRequestHandler;
import de.audi.atip.interapp.ISDSKeyInterceptor;

/** Optional steering-wheel voice shortcut. Only the AA metadata worker probes the marker. */
public final class AaVoiceShortcut {
    static final String MARKER = "/mnt/app/root/aa_voice_short.on";
    private static volatile boolean enabled;

    private AaVoiceShortcut() {}

    static void setEnabled(boolean on) {
        enabled = on;
    }

    public static boolean isEnabled() {
        return enabled;
    }

    // The short-release command can be queued across a device change.
    private static boolean isAndroidAuto(IContext context) {
        try {
            return context.getSmartphoneDSIManager().getSmartphoneType() == SmartphoneType.ANDROIDAUTO2;
        } catch (Throwable unavailable) {
            return false;
        }
    }

    /** SmartphonePatch calls this only when the stock short-release command finds speech free. */
    public static void onIdleRelease(ISpeechRequestHandler speech, ISDSKeyInterceptor keys, IContext context) {
        if (!enabled || !isAndroidAuto(context)) {
            speech.cancelPrewarm();
            return;
        }
        try {
            // The long-press command sends the AA voice key and assigns SPEECH to the phone.
            keys.pttLongDetected();
            keys.pttReleasedAfterLongPress();
        } catch (Throwable t) {
            Log.w("AaVoice", "short press failed: " + t);
        }
    }
}
