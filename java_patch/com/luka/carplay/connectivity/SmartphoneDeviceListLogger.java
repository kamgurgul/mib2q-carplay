/*
 * Read-only diagnostics of what the smartphone integrator (SI) tells the MMI.
 *
 * In verbose mode, logs device IDs, connection types and method bits when the list
 * changes, and device connection-state transitions.
 * Why: in head-unit saves 024/025 the MMI started a wireless Android Auto phone as Baidu
 * CarLife ([SI] connectDevice: id=2, method=[32|CARLIFE] comes from the MMI), and the stock
 * HMI derives a phone's type only from the connection method SI publishes
 * (DeviceManager.getSmartphoneTypes: 2|4 CarPlay, 8 Android Auto, 32 CarLife). This shows
 * what SI actually publishes. A standalone DSI listener next to the stock one: it calls no
 * request method and replaces no stock class.
 *
 * Java 1.4 / Foundation 1.1. Never throws into the HMI.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import de.audi.atip.base.IFrameworkAccess;

import org.dsi.ifc.smartphoneintegration.DSISmartphoneIntegration;
import org.dsi.ifc.smartphoneintegration.DSISmartphoneIntegrationListener;
import org.dsi.ifc.smartphoneintegration.Device;
import org.osgi.framework.BundleContext;
import org.osgi.framework.ServiceReference;
import org.osgi.util.tracker.ServiceTracker;
import org.osgi.util.tracker.ServiceTrackerCustomizer;

public final class SmartphoneDeviceListLogger {
    private static final String TAG = "SIDevices";
    private static final int[] ATTRS = {
        DSISmartphoneIntegration.ATTR_DISCOVEREDDEVICES, DSISmartphoneIntegration.ATTR_DEVICECONNECTIONSTATE
    };
    private static final Object LOCK = new Object();
    private static ServiceTracker tracker;
    private static String lastList;

    private SmartphoneDeviceListLogger() {}

    private static final DSISmartphoneIntegrationListener LISTENER =
            new DSISmartphoneIntegrationListener() {
                public void updateDiscoveredDevices(Device[] devices, int validFlag) {
                    onDiscoveredDevices(devices, validFlag);
                }

                public void updateDeviceConnectionState(int deviceId, int state, int method, int validFlag) {
                    onConnectionState(deviceId, state, method, validFlag);
                }

                public void responseFactorySettings(int a, boolean b) {}

                public void updateSWaPStatus(int a, int b) {}

                public void updateUSBResetActive(boolean a, int b) {}

                public void updateAppConnectContextRequested(boolean a, int b) {}

                public void asyncException(int code, String msg, int requestType) {}
            };

    /** Track the stock DSISmartphoneIntegration service. Never throws. */
    public static void start(IFrameworkAccess fw) {
        if (fw == null) return;
        try {
            final BundleContext bc = fw.getBundleCxt();
            if (bc == null) return;
            ServiceTracker t;
            synchronized (LOCK) {
                if (tracker != null) return;
                t =
                        new ServiceTracker(
                                bc,
                                DSISmartphoneIntegration.class.getName(),
                                new ServiceTrackerCustomizer() {
                                    public Object addingService(ServiceReference ref) {
                                        Object svc = bc.getService(ref);
                                        if (svc instanceof DSISmartphoneIntegration) {
                                            try {
                                                ((DSISmartphoneIntegration) svc).setNotification(ATTRS, LISTENER);
                                                Log.i(TAG, "listening to SI device lists");
                                            } catch (Throwable e) {
                                                Log.w(TAG, "setNotification failed: " + e);
                                            }
                                        }
                                        return svc;
                                    }

                                    public void modifiedService(ServiceReference ref, Object svc) {}

                                    public void removedService(ServiceReference ref, Object svc) {
                                        if (svc instanceof DSISmartphoneIntegration) {
                                            try {
                                                ((DSISmartphoneIntegration) svc).clearNotification(ATTRS, LISTENER);
                                            } catch (Throwable e) {
                                                /* ignore */
                                            }
                                        }
                                        try {
                                            bc.ungetService(ref);
                                        } catch (Throwable e) {
                                            /* ignore */
                                        }
                                    }
                                });
                tracker = t;
            }
            t.open();
        } catch (Throwable e) {
            Log.w(TAG, "start: " + e);
        }
    }

    /** Public/testable: log a published device list when it differs from the last one. */
    public static void onDiscoveredDevices(Device[] devices, int validFlag) {
        try {
            if (!Log.isInfoEnabled()) return;
            String text = describe(devices, validFlag);
            synchronized (LOCK) {
                if (text.equals(lastList)) return;
                lastList = text;
            }
            Log.i(TAG, text);
        } catch (Throwable e) {
            /* diagnostics only */
        }
    }

    /** Public/testable: log one device connection-state change. */
    public static void onConnectionState(int deviceId, int state, int method, int validFlag) {
        try {
            if (!Log.isInfoEnabled()) return;
            Log.i(
                    TAG,
                    "connection state id="
                            + deviceId
                            + " state="
                            + state
                            + " method=0x"
                            + Integer.toHexString(method)
                            + " "
                            + methods(method)
                            + " valid="
                            + validFlag);
        } catch (Throwable e) {
            /* diagnostics only */
        }
    }

    static String describe(Device[] devices, int validFlag) {
        StringBuffer sb = new StringBuffer("device list valid=").append(validFlag);
        if (devices == null) return sb.append(" null").toString();
        sb.append(" n=").append(devices.length);
        for (int i = 0; i < devices.length; i++) {
            Device d = devices[i];
            if (d == null) {
                sb.append(" [null]");
                continue;
            }
            sb.append(" [id=")
                    .append(d.deviceID)
                    .append(" type=")
                    .append(type(d.connectionType))
                    .append(" method=0x")
                    .append(Integer.toHexString(d.connectionMethod))
                    .append(' ')
                    .append(methods(d.connectionMethod))
                    .append(']');
        }
        return sb.toString();
    }

    /** Stock CONNECTIONTYPE_* names. */
    static String type(int t) {
        switch (t) {
            case 0:
                return "OTHER";
            case 1:
                return "USB";
            case 2:
                return "WLAN";
            default:
                return "?" + t;
        }
    }

    /** Stock CONNECTIONMETHOD_* bit names. */
    static String methods(int m) {
        StringBuffer sb = new StringBuffer();
        String[] names = {"MIRRORLINK", "CARPLAY", "CARPLAYVERIFIED", "GAL", "CARPLAY_WRONG_PORT", "CARLIFE"};
        for (int bit = 0; bit < names.length; bit++) {
            if ((m & (1 << bit)) != 0) {
                if (sb.length() > 0) sb.append('|');
                sb.append(names[bit]);
            }
        }
        int rest = m & ~0x3f;
        if (rest != 0) {
            if (sb.length() > 0) sb.append('|');
            sb.append("0x").append(Integer.toHexString(rest));
        }
        return sb.length() == 0 ? "NONE" : sb.toString();
    }
}
