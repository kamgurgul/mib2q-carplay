package com.luka.carplay.core;

import de.audi.app.terminalmode.device.TMDeviceID;
import de.audi.atip.interapp.terminalmode.TerminalModeDevice;

/** One transport lookup per active phone. Late results belong only to the old device. */
public final class PhoneReminder implements Runnable {
    private final String address;
    private volatile boolean wireless;

    private PhoneReminder(String address) {
        this.address = address;
    }

    /** Called by the MMI's reminder listener. Never read the persistent SI policy on its thread. */
    public static PhoneReminder update(PhoneReminder previous, TerminalModeDevice device) {
        if (device == null || !device.isActive()) return null;
        int method = device.getConnectionMethod();
        if (method != TerminalModeDevice.CONN_METHOD_CARPLAY && method != TerminalModeDevice.CONN_METHOD_ANDROIDAUTO)
            return null;
        Object token = device.getToken();
        if (!(token instanceof TMDeviceID)) return null;
        String address = ((TMDeviceID) token).address;
        if (address == null || address.length() == 0) return null;
        if (previous != null && previous.address.equals(address)) return previous;
        PhoneReminder current = new PhoneReminder(address);
        try {
            Thread worker = new Thread(current, "phone-reminder");
            worker.setDaemon(true);
            worker.start();
            return current;
        } catch (Throwable unavailable) {
            return null;
        }
    }

    public void run() {
        try {
            wireless = TransportDevicePolicy.isWirelessAddress(address);
        } catch (Throwable unavailable) {
            // Keep the stock sound when transport cannot be confirmed.
        }
    }

    public static boolean requiresSound(boolean active, PhoneReminder current) {
        return active && (current == null || !current.wireless);
    }
}
