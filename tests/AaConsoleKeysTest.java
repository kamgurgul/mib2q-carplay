package com.luka.carplay.aa;

import com.luka.carplay.connectivity.CarPlaySettingsUi;
import com.luka.carplay.core.CarPlayApp;
import com.luka.carplay.input.ConsoleKeyCarPlay;

import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.smartphone.androidauto2.nav.AndroidAuto2NavHandler;
import de.audi.app.terminalmode.statemachine.IStateHandler;
import de.audi.app.terminalmode.statemachine.Resource;
import de.audi.app.terminalmode.statemachine.ResourceOwner;
import de.audi.app.terminalmode.statemachine.TMState;
import de.audi.atip.hmi.model.AbstractModelBank;
import de.audi.atip.hmi.model.ButtonListener;
import de.audi.atip.hmi.model.ButtonModel;
import de.audi.atip.hmi.model.RgiButtonAccess;
import de.audi.atip.log.LogChannel;
import de.audi.atip.log.LogChannelFactory;
import de.esolutions.fw.util.commons.job.DispatcherBase;
import de.esolutions.fw.util.commons.job.Job;

import org.dsi.ifc.androidauto2.DSIAndroidAuto2;

import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Proxy;
import java.util.ArrayDeque;
import java.util.HashMap;

/** Issue #114. Real Audi button models, with a controllable screen owner and dispatcher. */
public final class AaConsoleKeysTest {
    private static final HashMap<Integer, ButtonModel> models = new HashMap<>();
    private static final ArrayDeque<Runnable> jobs = new ArrayDeque<>();
    private static final TMState state = new TMState();
    private static final DispatcherBase dispatcher =
            new DispatcherBase(null, null, null, null) {
                public Job execute(Object job, long delay) {
                    check(delay > 0, "busy loop");
                    jobs.add((Runnable) job);
                    return null;
                }
            };
    private static LogChannel log;
    private static int flips, typed;
    private static String events = "";
    private static boolean failSwitch;

    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what + " flips=" + flips + " typed=" + typed + " events=" + events);
    }

    private static void set(Class<?> type, String field, Object value) throws Exception {
        Field f = type.getDeclaredField(field);
        f.setAccessible(true);
        f.set(null, value);
    }

    private static <T> T stub(Class<T> type) {
        return type.cast(
                Proxy.newProxyInstance(
                        type.getClassLoader(),
                        new Class[] {type},
                        (p, m, args) -> {
                            if (type == LogChannelFactory.class) return log;
                            switch (m.getName()) {
                                case "getCurrentState":
                                    return state;
                                case "getDispatcher":
                                    return dispatcher;
                                case "getModel":
                                    return models.get(args[0]);
                                case "getChoiceModel":
                                    check(args[0].equals(4095), "wrong switch");
                                    if (failSwitch) throw new IllegalStateException("missing model");
                                    break;
                                case "getValue":
                                    return flips % 2;
                                case "setValue":
                                    flips++;
                                    check(args[0].equals(flips % 2), "toggle");
                                    break;
                                case "postButtonEvent":
                                    events += args[0] + "/" + args[1] + " ";
                                    break;
                                case "keyTyped":
                                    typed++;
                                    break;
                            }
                            return m.getReturnType().isInterface() ? stub(m.getReturnType()) : null;
                        }));
    }

    private static ButtonListener press(int id) {
        ButtonListener b = RgiButtonAccess.getListener(models.get(id));
        b.keyPressed(id, 33, 0);
        b.keyTyped(id, 33, 0);
        return b;
    }

    private static void tap(int id) {
        press(id).keyReleased(id, 33, 0);
    }

    private static void drain() {
        for (int i = 0; !jobs.isEmpty(); i++) {
            check(i < 40, "unbounded screen wait");
            jobs.remove().run();
        }
    }

    private static void expectButton(int code) {
        check(events.equals(code + "/0 " + code + "/1 "), "expected button " + code);
        events = "";
    }

    public static void main(String[] args) throws Exception {
        Constructor<?> c = Class.forName("com.luka.carplay.rgd.BAPBridge$SilentLogChannel").getDeclaredConstructor();
        c.setAccessible(true);
        log = (LogChannel) c.newInstance();
        AbstractModelBank.initLogging(stub(LogChannelFactory.class));
        for (int id : new int[] {114, 115, 116, 118, 119}) {
            ButtonModel b = new ButtonModel(id);
            b.setButtonListener(stub(ButtonListener.class));
            models.put(id, b);
        }
        set(CarPlayApp.class, "owner", CarPlayApp.OWNER_ANDROID_AUTO);
        set(CarPlayApp.class, "active", true);
        ConsoleKeyCarPlay.setUrlRequester(url -> {
            throw new AssertionError("CarPlay URL " + url);
        });
        AaConsoleKeys.setActive(true);
        check(AaConsoleKeys.current() == null, "missing DSI");
        IContext ctx = stub(IContext.class);
        new AndroidAuto2NavHandler(log, stub(DSIAndroidAuto2.class), stub(IStateHandler.class), ctx);
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.MAINUNIT);
        tap(116);
        check(flips == 1 && events.isEmpty() && typed == 0, "NAV should only request foreground");
        jobs.remove().run();
        check(events.isEmpty(), "posted before foreground");
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.DEVICE);
        drain();
        expectButton(65538);
        tap(118);
        expectButton(65540);
        tap(114);
        expectButton(65537);
        tap(119);
        expectButton(65539);
        tap(115);
        check(typed == 1 && flips == 1, "MENU defaults to stock");
        set(CarPlaySettingsUi.class, "actions", new int[] {1, 0, 2, 0, 5, 3, 1});
        tap(119);
        expectButton(65537);
        tap(115);
        expectButton(3);
        tap(114);
        check(typed == 2, "Off");
        state.setAccessRestricted(Resource.SCREEN, true);
        tap(116);
        check(typed == 3 && events.isEmpty(), "restricted");
        state.setAccessRestricted(Resource.SCREEN, false);
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.MAINUNIT);
        tap(115);
        check(typed == 4 && flips == 1, "offscreen MENU");
        ButtonListener b = press(116);
        Field time = b.getClass().getDeclaredField("pressMs");
        time.setAccessible(true);
        time.setLong(b, time.getLong(b) - 700);
        b.keyReleased(116, 33, 0);
        check(typed == 5 && flips == 1, "hold for Audi");
        tap(116);
        tap(118);
        check(flips == 2, "double flip");
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.DEVICE);
        drain();
        expectButton(65540);
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.MAINUNIT);
        tap(116);
        set(CarPlaySettingsUi.class, "consoleKeysEnabled", false);
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.DEVICE);
        drain();
        check(events.isEmpty(), "disabled while opening");
        set(CarPlaySettingsUi.class, "consoleKeysEnabled", true);
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.MAINUNIT);
        tap(116);
        drain();
        check(events.isEmpty() && flips == 4, "timeout");
        failSwitch = true;
        tap(116);
        check(typed == 6 && jobs.isEmpty(), "missing switch falls back");
        failSwitch = false;
        tap(116);
        AaConsoleKeys.setActive(false);
        AaConsoleKeys.setActive(true);
        state.setOwnerForResource(Resource.SCREEN, ResourceOwner.DEVICE);
        drain();
        check(flips == 5 && events.isEmpty(), "queued across reconnect");
        set(CarPlaySettingsUi.class, "actions", new int[] {0, 0, 2, 4, 5, 4, 0});
        b = press(116);
        expectButton(65538);
        b.keyReleased(116, 33, 0);
        check(events.isEmpty(), "immediate shortcut repeated on release");
        set(CarPlaySettingsUi.class, "actions", new int[] {0, 0, 2, 4, 5, 4, 1});
        b = press(116);
        set(CarPlayApp.class, "owner", CarPlayApp.OWNER_CARPLAY);
        b.keyReleased(116, 33, 0);
        check(typed == 7 && events.isEmpty(), "released after handover");
        AaConsoleKeys.setActive(false);
        set(CarPlayApp.class, "active", false);
        tap(116);
        check(typed == 8 && events.isEmpty(), "disconnected");
        ConsoleKeyCarPlay.uninstall(ctx.getFramework());
        System.out.println("AaConsoleKeysTest: foreground, Android shortcuts, Audi fallback, hold and handover PASS");
    }
}
