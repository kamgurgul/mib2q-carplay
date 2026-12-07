package com.luka.carplay.connectivity;

/* Lifecycle test stub: the real guard needs DSIBluetooth. Counts what CarPlayApp tells it. */
public final class CarPlayBtProfileGuard {
    public static int activated, deactivated;

    public static synchronized void onCarPlayActivated() {
        activated++;
    }

    public static synchronized void onCarPlayDeactivated() {
        deactivated++;
    }

    public static synchronized int activated() {
        return activated;
    }

    public static synchronized int deactivated() {
        return deactivated;
    }
}
