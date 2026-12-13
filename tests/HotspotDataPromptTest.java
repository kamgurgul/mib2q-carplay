package de.audi.app.data.core.online;

public final class HotspotDataPromptTest {
    public static void main(String[] args) {
        for (int error = -1; error <= 23; error++) {
            boolean stock = (error >= 1 && error <= 15) || error == 18;
            boolean local = stock && error != 3;
            if (ApplicationErrorHandlerHotspot.shouldPresent(error, false) != stock
                    || ApplicationErrorHandlerHotspot.shouldPresent(error, true) != local) {
                throw new AssertionError("Unexpected WLAN popup decision for error " + error);
            }
        }
        System.out.println("Hotspot data prompt checks passed");
    }
}
