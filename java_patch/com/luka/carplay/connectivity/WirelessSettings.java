/* Wireless CarPlay without a dongle (luka-dev MHI2Q-2026-12-06): what the HMI tells the
 * wireless-daemon.
 *
 * The daemon connects to CarPlaySettingsServer (127.0.0.1:19811) and receives one snapshot on
 * connect and one per change:
 *   wireless_carplay  MMI setting "Wireless CarPlay" (CarPlaySettings.WIRELESS)
 *   usb_carplay       always 1 here: wired CarPlay stays on (the HW301 dongle is a USB phone too)
 *   wifi_internet     MMI setting "Car Wi-Fi Internet" (CarPlaySettings.WIFI_INTERNET)
 *   auto_connect      always 1 (upstream removed the switch)
 *   hfp_active        a native Bluetooth call is running (ExternalEventsListener)
 *   standby           MMI power standby (CarPlayBtProfileGuard)
 * Without the HMI the daemon runs on the same defaults, except hfp_active and standby.
 *
 * Nothing starts unless the installer put the wireless stack on the unit.
 * Java 1.4 / Foundation 1.1.
 * Copyright (c) 2026; SPDX-License-Identifier: GPL-3.0-or-later
 */
package com.luka.carplay.connectivity;

import com.luka.carplay.framework.Log;

import java.io.File;

public final class WirelessSettings {
    private static final String TAG = "WirelessSettings";
    /* Installed only when the unit's btstack, SI and AirPlay receiver passed the checks. */
    private static final String DAEMON = "/mnt/app/root/hooks/wireless-daemon";
    private static final CarPlaySettings settings = CarPlaySettings.onUnit();

    private static volatile int wireless = 1, wirelessAa = 1, wifiInternet = 0, hfpActive = 0, standby = 0;
    private static volatile boolean started = false;

    private WirelessSettings() {}

    public static boolean installed() {
        return new File(DAEMON).exists();
    }

    public static boolean isWirelessKey(int key) {
        return key == CarPlaySettings.WIRELESS
                || key == CarPlaySettings.WIFI_INTERNET
                || key == CarPlaySettings.WIRELESS_AA;
    }

    /** HMI boot: read the settings, start the push server and the Bluetooth guard. Never throws. */
    public static synchronized void boot(de.audi.atip.base.IFrameworkAccess fw) {
        if (started) return;
        try {
            if (!installed()) {
                Log.i(TAG, "wireless CarPlay not installed; settings server not started");
                return;
            }
            reload();
            CarPlaySettingsServer.getInstance().start();
            started = true;
            publish();
            Log.i(TAG, "settings server on :" + CarPlaySettingsServer.PORT + " " + format());
            try {
                CarPlayBtProfileGuard.start(fw);
            } catch (Throwable t) {
                Log.w(TAG, "Bluetooth guard: " + t);
            }
            if (Log.isInfoEnabled()) SmartphoneDeviceListLogger.start(fw);
        } catch (Throwable t) {
            Log.w(TAG, "boot: " + t);
        }
    }

    private static void reload() {
        wireless = settings.get(CarPlaySettings.WIRELESS);
        wirelessAa = settings.get(CarPlaySettings.WIRELESS_AA);
        wifiInternet = settings.get(CarPlaySettings.WIFI_INTERNET);
    }

    /** After the MMI changed a wireless setting (CarPlaySettingsUi worker thread). */
    public static void onSettingsChanged() {
        reload();
        publish();
        try {
            CarPlayBtProfileGuard.onSettingsChanged();
        } catch (Throwable t) {
            /* guard not running */
        }
    }

    public static boolean isWirelessEnabled() {
        return wireless != 0;
    }

    public static boolean isWirelessAaEnabled() {
        return wirelessAa != 0;
    }

    /** Local projection can use WLAN without a phone or SIM providing an Internet uplink. */
    public static boolean isProjectionHotspotOnly() {
        return started && wifiInternet == 0 && (wireless != 0 || wirelessAa != 0);
    }

    public static boolean isWifiInternetEnabled() {
        return wifiInternet != 0;
    }

    public static void setHfpCallActive(boolean active) {
        int v = active ? 1 : 0;
        if (hfpActive == v) return;
        hfpActive = v;
        publish();
    }

    public static void setPowerStandby(boolean on) {
        int v = on ? 1 : 0;
        if (standby == v) return;
        standby = v;
        publish();
    }

    public static boolean isPowerStandby() {
        return standby != 0;
    }

    /** The snapshot the daemon parses (wireless/daemon/src/settings_client.rs). */
    public static String format() {
        return "wireless_carplay="
                + (wireless != 0 ? 1 : 0)
                + "\nwireless_aa="
                + (wirelessAa != 0 ? 1 : 0)
                + "\nusb_carplay=1"
                + "\nwifi_internet="
                + (wifiInternet != 0 ? 1 : 0)
                + "\nauto_connect=1"
                + "\nhfp_active="
                + (hfpActive != 0 ? 1 : 0)
                + "\nstandby="
                + (standby != 0 ? 1 : 0)
                + "\n---\n";
    }

    public static void publish() {
        if (!started) return;
        try {
            CarPlaySettingsServer.getInstance().publish(format());
        } catch (Throwable t) {
            Log.w(TAG, "publish: " + t);
        }
    }
}
