import com.luka.carplay.cluster.ClusterLayerController;
import com.luka.carplay.core.ScreenModule;
import com.luka.carplay.framework.Log;

import de.audi.tghu.fwhmi.IDisplayManagerKombiControl;

import java.lang.reflect.*;
import java.util.*;

/** Exercise real layer writes/context decisions with the VC's recovered event sequence. */
public final class ClusterKdkSyncTest implements InvocationHandler {
    final Map opacity = new HashMap();
    int cropWidth;
    int videoX = -1, videoY = -1;

    static void check(boolean b, String message) {
        if (!b) throw new AssertionError(message);
    }

    static void field(String name, Object value) throws Exception {
        Field f = ScreenModule.class.getDeclaredField(name);
        f.setAccessible(true);
        f.set(null, value);
    }

    public Object invoke(Object proxy, Method method, Object[] args) {
        if (method.getName().equals("setPosition") && (Integer) args[0] == 99) {
            videoX = (Integer) args[2];
            videoY = (Integer) args[3];
        }
        if (method.getName().equals("setOpacity")) opacity.put(args[0], args[2]);
        if (method.getName().equals("setCropping")) cropWidth = ((Integer) args[4]).intValue();
        Class type = method.getReturnType();
        if (type == Boolean.TYPE) return Boolean.FALSE;
        if (type == Integer.TYPE) return Integer.valueOf(0);
        return null;
    }

    int opacity(int id) {
        return ((Integer) opacity.get(Integer.valueOf(id))).intValue();
    }

    void visible(int maneuver, int sport, int popup) {
        check(
                opacity(98) == maneuver && opacity(101) == sport && opacity(102) == popup,
                "unexpected opacity: " + opacity);
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        ClusterKdkSyncTest capture = new ClusterKdkSyncTest();
        IDisplayManagerKombiControl dm =
                (IDisplayManagerKombiControl)
                        Proxy.newProxyInstance(
                                ClusterKdkSyncTest.class.getClassLoader(),
                                new Class[] {IDisplayManagerKombiControl.class},
                                capture);
        field("platformSupported", Boolean.TRUE);
        field("connected", Boolean.TRUE);
        field("navActive", Boolean.TRUE);
        ClusterLayerController.bind(dm, 1);
        field("mostAndroidAuto", Boolean.TRUE);
        field("altScreenActive", Boolean.TRUE);
        field("smallScreenViewArea", Boolean.TRUE);
        ClusterLayerController.reapply();
        check(capture.videoX == 0 && capture.videoY == 0, "MOST map must fill the window at 0,0");
        check(capture.opacity.size() == 1 && capture.opacity(99) == 100, "MOST must touch only video without a layout");
        field("altScreenActive", Boolean.FALSE);
        ClusterLayerController.reapply();
        check(capture.opacity.size() == 1 && capture.opacity(99) == 0, "MOST video not hidden");
        field("mostAndroidAuto", Boolean.FALSE);
        field("smallScreenViewArea", Boolean.FALSE);
        capture.opacity.clear();
        ClusterLayerController.onVcPresentation(true);
        ClusterLayerController.onVcVisibility(true);
        check(capture.opacity.isEmpty(), "do not show a popup until the actual KDK layout is known");
        ClusterLayerController.apply(dm, 1, null, false, 0, false);
        capture.visible(100, 0, 100);
        // View request is not the stage event; it must not expose the destination rectangle.
        field("smallScreenViewArea", Boolean.TRUE); // target: boolean view-area flag
        ClusterLayerController.reapply();
        capture.visible(100, 0, 100);
        ClusterLayerController.onVcVisibility(false);
        capture.visible(0, 0, 0);
        check(ScreenModule.isNavActive(), "View fade must preserve active-route context");
        ClusterLayerController.onVcPresentation(false);
        capture.visible(0, 0, 0);
        check(capture.cropWidth == 328, "VC midpoint moves hidden inTube crop");
        ClusterLayerController.onVcVisibility(true);
        capture.visible(100, 100, 0);
        // Duplicate callbacks and replays must not reveal the other backing.
        ClusterLayerController.onVcPresentation(false);
        ClusterLayerController.reapply();
        capture.visible(100, 100, 0);
        ClusterLayerController.onVcVisibility(false);
        ClusterLayerController.onVcPresentation(true);
        capture.visible(0, 0, 0);
        ClusterLayerController.onVcVisibility(true);
        capture.visible(100, 0, 100);
        ScreenModule.setNavActive(false);
        check(ScreenModule.isNavActive(), "route end retains context until VC hide");
        ClusterLayerController.reapply();
        capture.visible(100, 0, 100);
        // A restarted route cancels pending release; later View hide cannot stop it.
        ScreenModule.setNavActive(true);
        ClusterLayerController.onVcVisibility(false);
        check(ScreenModule.isNavActive(), "restart cancels old release");
        ClusterLayerController.onVcVisibility(true);
        ScreenModule.setNavActive(false);
        ClusterLayerController.onVcVisibility(false);
        capture.visible(0, 0, 0);
        check(!ScreenModule.isNavActive(), "VC hide releases ended route");
        ClusterLayerController.onVcVisibility(true);
        capture.visible(0, 0, 0);
        check(!ScreenModule.isNavActive(), "late visibility cannot resurrect ended route");
        // Stock-only connected session (terminal 1 not owned) must preserve stock backing opacity.
        field("ownsTerminal", Boolean.FALSE);
        ClusterLayerController.apply(dm, 1, null, true, 100, true);
        capture.visible(0, 100, 0);
        // Release restores the stock hint-selected backing, not the CarPlay destination.
        field("ownsTerminal", Boolean.TRUE);
        field("connected", Boolean.FALSE); // target: no altscreen videoAvailable
        ClusterLayerController.apply(dm, 1, null, true, 100, true);
        capture.visible(0, 100, 0);
        System.out.println(
                "ClusterKdkSyncTest: VC hide/midpoint/show, route end/restart, stale show, stock restore PASS");
    }
}
