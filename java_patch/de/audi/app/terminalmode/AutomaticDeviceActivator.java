/*
 * Overrides stock de.audi.app.terminalmode.AutomaticDeviceActivator to wire up
 * TransportDevicePolicy.shouldIgnoreAutoActivation(), handleAlreadyActive(), and
 * handleLastModeSkipped().
 *
 * Without this override, whenever Wireless CarPlay (id=1) or Wireless Android Auto is
 * active or stuck in its 30 s ACTIVATING timeout after a disconnect, plugging in a wired
 * USB Android Auto or CarPlay phone hits stock EventListener.readyForActivation()'s
 * "already active -> deactivateDevice()" branch, which immediately calls SI.disconnectDevice()
 * and kills the wired USB phone (saves 033, 034).
 *
 * Java 1.4 source (target Foundation 1.1 / J9).
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
package de.audi.app.terminalmode;

import com.luka.carplay.core.TransportDevicePolicy;

import de.audi.app.terminalmode.device.IActiveDeviceStateListener;
import de.audi.app.terminalmode.device.IDeviceManager;
import de.audi.app.terminalmode.device.TMDevice;
import de.audi.app.terminalmode.events.DefaultEventListener;
import de.audi.app.terminalmode.events.IEventBus;
import de.audi.atip.log.LogChannel;
import de.audi.atip.storage.IStorageAccess;
import de.audi.atip.utils.collections.Optional;
import de.audi.atip.utils.collections.Predicate;
import de.audi.atip.utils.generics.GList;
import de.audi.atip.utils.generics.Generics;
import de.audi.atip.utils.reactive.properties.Preference;
import de.audi.atip.utils.reactive.properties.StorageAccessPreferencesFactory;
import de.esolutions.fw.util.commons.job.DispatcherBase;
import de.esolutions.fw.util.commons.job.Job;

public class AutomaticDeviceActivator implements ITerminalModeComponent {
    private static final String LOGCLASS = "AutomaticDeviceActivator";
    public static final long LASTMODE_TRACKING_DURATION = 20000L;
    private static final String LASTMODE_ID_SEPARATOR_SYMBOL = "#";
    private static final String NO_LASTMODE_ID = "no_lastmode_id";

    private final LogChannel logger;
    private final IDeviceManager deviceManager;
    private final ITerminalModeConfiguration configuration;
    private final ActiveDeviceStateListener activeDeviceListener;
    private final IEventBus eventBus;
    private volatile TMDevice activeDevice = TMDevice.INVALID;
    private final TransportDevicePolicy.WirelessAaDisconnect wirelessAaDisconnect =
            new TransportDevicePolicy.WirelessAaDisconnect();
    private final EventListener eventListener;
    private final LastModeTracker lastModeEventListener;
    private final Preference activeDevicePreference;
    private final DispatcherBase dispatcher;

    public AutomaticDeviceActivator(
            LogChannel logger,
            ITerminalModeConfiguration configuration,
            IDeviceManager deviceManager,
            IEventBus eventBus,
            IStorageAccess storageAccess,
            DispatcherBase dispatcher) {
        this.logger = logger;
        this.deviceManager = deviceManager;
        this.configuration = configuration;
        this.eventBus = eventBus;
        this.activeDevicePreference =
                StorageAccessPreferencesFactory.create(logger, storageAccess)
                        .createStringPreference("activeDevicePreference", 1008, 3, NO_LASTMODE_ID);
        this.dispatcher = dispatcher;
        this.activeDeviceListener = new ActiveDeviceStateListener();
        this.eventListener = new EventListener();
        this.lastModeEventListener = new LastModeTracker();
    }

    public void init() {
        this.deviceManager.addActiveDeviceListener(this.activeDeviceListener);
        if (!this.configuration.isAutoConnect()) {
            this.lastModeEventListener.startLastmodeTracking();
        } else {
            this.eventBus.registerListener(this.eventListener);
        }
    }

    public void deinit() {
        this.lastModeEventListener.stopLastmodeTracking();
        this.deviceManager.removeActiveDeviceListener(this.activeDeviceListener);
        this.eventBus.unregisterListener(this.eventListener);
    }

    private String getLastModeId(TMDevice device, boolean addressOnly) {
        if (addressOnly) {
            return device.getUniqueID().address;
        }
        return device.getUniqueID().address + LASTMODE_ID_SEPARATOR_SYMBOL + device.smartphoneType().ordinal();
    }

    private class ActiveDeviceStateListener implements IActiveDeviceStateListener {
        public void updateActiveDeviceState(TMDevice device) {
            if (!device.isValid()) {
                wirelessAaDisconnect.released(activeDevice, System.currentTimeMillis());
            }
            AutomaticDeviceActivator.this.activeDevice = device;
            if (AutomaticDeviceActivator.this.activeDevice.isActive()) {
                AutomaticDeviceActivator.this.activeDevicePreference.store(
                        AutomaticDeviceActivator.this.getLastModeId(device, false));
            }
        }
    }

    private final class EventListener extends DefaultEventListener {
        public void readyForActivation(TMDevice device) {
            if (wirelessAaDisconnect.suppress(device, System.currentTimeMillis())
                    || TransportDevicePolicy.shouldIgnoreAutoActivation(device)) {
                return;
            }
            boolean eligible =
                    device.userAcceptState().is(TMDevice.UserAcceptState.DISCLAIMER_ACCEPTED)
                            || AutomaticDeviceActivator.this.configuration.isAutoConnect();
            if (!eligible) {
                return;
            }
            if (!AutomaticDeviceActivator.this.activeDevice.isValid()) {
                String lastMode = (String) AutomaticDeviceActivator.this.activeDevicePreference.get();
                int sep = lastMode.lastIndexOf(LASTMODE_ID_SEPARATOR_SYMBOL);
                String lastAddr = sep == -1 ? lastMode : lastMode.substring(0, sep);
                if (lastMode.equals(NO_LASTMODE_ID)
                        || !lastAddr.equals(device.getUniqueID().address)
                        || lastMode.equals(AutomaticDeviceActivator.this.getLastModeId(device, false))) {
                    AutomaticDeviceActivator.this.logger.log(
                            1000000,
                            "<!> [%1.EventListener.readyForActivation] Activate known detected device %2 as %3",
                            LOGCLASS,
                            device,
                            (long) device.smartphoneType().ordinal());
                    AutomaticDeviceActivator.this.deviceManager.control(device).activateDevice();
                }
            } else {
                AutomaticDeviceActivator.this.logger.log(
                        1000000,
                        "[%1.EventListener.readyForActivation] already active - %2",
                        LOGCLASS,
                        AutomaticDeviceActivator.this.activeDevice);
                AutomaticDeviceActivator.this.logger.log(
                        1000000,
                        "<!> [%1.EventListener.readyForActivation] cannot be activated right now - %2",
                        LOGCLASS,
                        device);
                TransportDevicePolicy.handleAlreadyActive(
                        AutomaticDeviceActivator.this.deviceManager.control(device), device);
            }
        }
    }

    private class LastModeTracker extends DefaultEventListener implements IActiveDeviceStateListener {
        private volatile Job lastModeTimer = new Job("");
        private final GList devicesSkippedDuringLastmodeTracking = Generics.newArrayList();

        public void updateActiveDeviceState(TMDevice device) {
            if (device.isActive()) {
                startNormalOperation();
            }
        }

        public void stopLastmodeTracking() {
            this.lastModeTimer.cancel();
            AutomaticDeviceActivator.this.eventBus.unregisterListener(this);
            AutomaticDeviceActivator.this.deviceManager.removeActiveDeviceListener(this);
            this.devicesSkippedDuringLastmodeTracking.clear();
        }

        public void startLastmodeTracking() {
            AutomaticDeviceActivator.this.deviceManager.addActiveDeviceListener(
                    AutomaticDeviceActivator.this.lastModeEventListener);
            AutomaticDeviceActivator.this.eventBus.registerListener(
                    AutomaticDeviceActivator.this.lastModeEventListener);
            this.lastModeTimer =
                    AutomaticDeviceActivator.this.dispatcher.execute(
                            new Runnable() {
                                public void run() {
                                    Optional candidate =
                                            LastModeTracker.this.devicesSkippedDuringLastmodeTracking
                                                    .fluent()
                                                    .tryFind(
                                                            new Predicate() {
                                                                public boolean apply(Object obj) {
                                                                    TMDevice d = (TMDevice) obj;
                                                                    return d.connectionState()
                                                                                    .is(TMDevice.ConnectionState.ATTACHED)
                                                                            && d.userAcceptState()
                                                                                    .is(TMDevice.UserAcceptState
                                                                                            .DISCLAIMER_ACCEPTED);
                                                                }
                                                            });
                                    if (candidate.exists()) {
                                        TMDevice skipped = (TMDevice) candidate.get();
                                        if (!TransportDevicePolicy.shouldIgnoreAutoActivation(skipped)) {
                                            AutomaticDeviceActivator.this.logger.log(
                                                    1000000,
                                                    "<!> [%1.LastModeHandler.lastModeTimer.run] Activate device which was skipped during lastmode tracking - %2",
                                                    LOGCLASS,
                                                    candidate);
                                            AutomaticDeviceActivator.this.deviceManager
                                                    .control(skipped)
                                                    .activateDevice();
                                        }
                                    }
                                    AutomaticDeviceActivator.this.logger.log(
                                            1000000,
                                            "[%1.LastModeHandler.lastModeTimer.run] Last mode tracking is finished. Resuming normal operation.",
                                            LOGCLASS);
                                    LastModeTracker.this.startNormalOperation();
                                }
                            },
                            LASTMODE_TRACKING_DURATION);
        }

        public void readyForActivation(TMDevice device) {
            if (TransportDevicePolicy.shouldIgnoreAutoActivation(device)) {
                return;
            }
            boolean eligible =
                    device.userAcceptState().is(TMDevice.UserAcceptState.DISCLAIMER_ACCEPTED)
                            || AutomaticDeviceActivator.this.configuration.isAutoConnect();
            if (!eligible) {
                return;
            }
            String lastMode = (String) AutomaticDeviceActivator.this.activeDevicePreference.get();
            String typeOrd = String.valueOf(device.smartphoneType().ordinal());
            int sep = lastMode.lastIndexOf(LASTMODE_ID_SEPARATOR_SYMBOL);
            boolean addressOnly =
                    sep == -1 || sep != lastMode.length() - typeOrd.length() - 1;
            boolean matches =
                    lastMode.equals(AutomaticDeviceActivator.this.getLastModeId(device, addressOnly))
                            || lastMode.equals(NO_LASTMODE_ID);
            if (matches) {
                AutomaticDeviceActivator.this.logger.log(
                        1000000,
                        "<!> [%1.LastModeHandler.readyForActivation] Activate lastmode device %2",
                        LOGCLASS,
                        device);
                AutomaticDeviceActivator.this.deviceManager.control(device).activateDevice();
                startNormalOperation();
            } else {
                AutomaticDeviceActivator.this.logger.log(
                        1000000,
                        "<!> [%1.LastModeHandler.readyForActivation] device ready, but we are waiting for lastmode (%2) - %3",
                        LOGCLASS,
                        lastMode,
                        device);
                this.devicesSkippedDuringLastmodeTracking.add(device);
                TransportDevicePolicy.handleLastModeSkipped(
                        AutomaticDeviceActivator.this.deviceManager.control(device), device);
            }
        }

        private void startNormalOperation() {
            stopLastmodeTracking();
            AutomaticDeviceActivator.this.dispatcher.execute(
                    new Runnable() {
                        public void run() {
                            AutomaticDeviceActivator.this.eventBus.registerListener(
                                    AutomaticDeviceActivator.this.eventListener);
                        }
                    });
        }
    }
}
