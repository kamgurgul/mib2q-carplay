package de.audi.app.data.core.online;

import com.luka.carplay.connectivity.WirelessSettings;
import de.audi.atip.timer.Timer;
import de.audi.atip.timer.TimerListener;

/* The stock WLAN branch of AbstractErrorHandler.action(). Filter a projection-only
 * hotspot's missing-SIM warning here, before stock enters the online-check context
 * and marks a popup as shown. Audi connect and foreground data requests have their
 * own handlers. Keep the P5152 hotspot timer, reconnect and roaming rules. */
class ApplicationErrorHandlerHotspot extends AbstractApplicationErrorHandler implements TimerListener {
    private static final String TIMER_NAME = "ErrorHandlerHotspotTimer";
    private final AnnoyingOrange orange;
    private final Timer wlanTimer;
    private boolean isActive, errorShown, isErrorStable, roamingDeactivatedShown;
    private int errorWlan;

    ApplicationErrorHandlerHotspot(AnnoyingOrange orange) {
        this.orange = orange;
        wlanTimer = new Timer(TIMER_NAME, 30000L, true, this);
    }

    private static boolean isStableError(int error) {
        return (error >= OnlineErrorState.ERROR_SIM_STATE_PIN_REQUIRED
                        && error <= OnlineErrorState.ERROR_SIM_STATE_FAILURE)
                || error == OnlineErrorState.ERROR_GENERAL_PERMISSION_MANUAL
                || error == OnlineErrorState.ERROR_GENERAL_PERMISSION_NEVER;
    }

    void updateErrorState(int mmi, int wlan) {
        wlanTimer.cancel();
        errorWlan = wlan;
        errorShown = false;
        isErrorStable = isStableError(wlan);
        if (!isErrorStable) wlanTimer.start();
        if (wlan != OnlineErrorState.ERROR_NONE && wlan != OnlineErrorState.ERROR_PERMISSION_CONFIRMED
                && wlan != OnlineErrorState.ERROR_ROAMING_DEACTIVATED) roamingDeactivatedShown = false;
    }

    void updateApplicationState(int context, boolean wlan, boolean dataOnly) {
        isActive = wlan && context != OnlineApplicationState.CONTEXT_CHECK
                && context != OnlineApplicationState.CONTEXT_UNLOCK;
    }

    void notifyErrorShown(int app, int error) {
        if (app == AbstractErrorHandler.WLAN
                || (error == errorWlan && error != OnlineErrorState.ERROR_GENERAL_PERMISSION_MANUAL)) {
            errorShown = true;
        }
        if (error == OnlineErrorState.ERROR_ROAMING_DEACTIVATED) roamingDeactivatedShown = true;
    }

    static boolean shouldPresent(int error, boolean localOnly) {
        // Screen 2500048 (ONLINEERRORNOPHONE) offers connecting a phone or inserting a SIM.
        if (localOnly && error == OnlineErrorState.ERROR_SIM_STATE_NA) return false;
        return (error >= OnlineErrorState.ERROR_SIM_STATE_NAD_OFF
                        && error <= OnlineErrorState.ERROR_GENERAL_PERMISSION_NEVER)
                || error == OnlineErrorState.ERROR_ROAMING_DEACTIVATED;
    }

    boolean isActionRequired() {
        return isActive && isErrorStable && !errorShown
                && shouldPresent(errorWlan, WirelessSettings.isProjectionHotspotOnly())
                && orange.isStartupOverAndClampOn()
                && (isStableError(errorWlan) || !orange.isReconnect())
                && (errorWlan != OnlineErrorState.ERROR_ROAMING_DEACTIVATED || !roamingDeactivatedShown);
    }

    void roamingSettingDeactivatedByUser() {
        roamingDeactivatedShown = true;
    }

    public void fireTimer(Timer timer) {
        if (TIMER_NAME.equals(timer.getName())) {
            isErrorStable = true;
            orange.retriggerErrorPresentation();
        }
    }

    public void cancelTimer(Timer timer) {}
}
