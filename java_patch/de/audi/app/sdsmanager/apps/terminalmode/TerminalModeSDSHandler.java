/*
 * Replaces the stock TerminalModeSDSHandler (byte-identical on MU1316, MU1329 and MU1003):
 * optional steering-wheel voice shortcuts for CarPlay and Android Auto.
 *
 * Stock SDSHMIListener.handlePTTShort() starts the native speech dialog unless this handler
 * reports terminal-mode speech as active; only then does it hand the short press to
 * TerminalMode (notifyExternalSDSKeyListeners(1) -> SDSAppHandler).  Reporting speech as
 * active for an opted-in connection routes the short press there. SDSAppHandler ends an
 * active session or, with speech free, calls cancelPrewarm(). CarPlaySpeechRequestHandler
 * and AaVoiceShortcut use that branch to start the respective phone assistant.
 *
 * Copyright (c) 2026 LuKa (@LuKa_dev)
 */
package de.audi.app.sdsmanager.apps.terminalmode;

import de.audi.app.sdsmanager.common.Logger;
import de.audi.atip.interapp.terminalmode.DefaultTerminalModeUpdateListener;
import de.audi.atip.interapp.terminalmode.TerminalModeAppState;
import de.audi.atip.interapp.terminalmode.TerminalModeDevice;
import de.audi.atip.log.LogChannel;

public class TerminalModeSDSHandler extends DefaultTerminalModeUpdateListener implements ITerminalModeSDSHandler {
    private final LogChannel lc = Logger.getHMILog();
    private volatile boolean terminalModeDeviceActive = false;
    private volatile boolean terminalModeSpeechActive = false;
    private volatile int connectionMethod = TerminalModeDevice.CONN_METHOD_UNKNOWN;

    public void updateActiveDeviceState(TerminalModeDevice terminalmodedevice) {
        boolean flag = terminalmodedevice.isActive();
        this.lc.log(10000000, "TerminalModeSDSHandler#updateActiveDeviceState: terminal mode device active: %1!", flag);
        if (!flag) {
            this.terminalModeSpeechActive = false;
        }

        this.connectionMethod = flag ? terminalmodedevice.getConnectionMethod() : TerminalModeDevice.CONN_METHOD_UNKNOWN;
        this.terminalModeDeviceActive = flag;
    }

    public boolean isTerminalModeDeviceActive() {
        return this.terminalModeDeviceActive;
    }

    public void updateAppStates(TerminalModeAppState[] aterminalmodeappstate) {
        for (int i = 0; i < aterminalmodeappstate.length; i++) {
            TerminalModeAppState terminalmodeappstate = aterminalmodeappstate[i];
            if (terminalmodeappstate != null) {
                this.lc.log(10000000, "TerminalModeSDSHandler#updateAppStates: %1!", terminalmodeappstate.toString());
                if (terminalmodeappstate.getAppId() == 3 && terminalmodeappstate.isRunningOnDevice()) {
                    this.terminalModeSpeechActive = true;
                    return;
                }
            }
        }

        this.lc
            .log(10000000, "TerminalModeSDSHandler#updateAppStates: Currently no SDS running on terminal mode device!");
        this.terminalModeSpeechActive = false;
    }

    /** A running phone speech app always retains stock handling, regardless of either switch. */
    public boolean isTerminalModeSpeechActive() {
        return this.terminalModeDeviceActive && (this.terminalModeSpeechActive
            || (this.connectionMethod == TerminalModeDevice.CONN_METHOD_CARPLAY
                && com.luka.carplay.core.SiriShortPress.isEnabled())
            || (this.connectionMethod == TerminalModeDevice.CONN_METHOD_ANDROIDAUTO
                && com.luka.carplay.aa.AaVoiceShortcut.isEnabled()));
    }
}
