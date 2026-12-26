package com.luka.carplay.aa;

import de.audi.app.sdsmanager.apps.terminalmode.TerminalModeSDSHandler;
import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.SDSAppHandler;
import de.audi.app.terminalmode.SmartphoneManager.SmartphoneType;
import de.audi.app.terminalmode.smartphone.IDSISmartphoneManager;
import de.audi.app.terminalmode.smartphone.ISpeechRequestHandler;
import de.audi.app.terminalmode.statemachine.Application;
import de.audi.app.terminalmode.statemachine.ApplicationOwner;
import de.audi.app.terminalmode.statemachine.IStateHandler;
import de.audi.app.terminalmode.statemachine.TMState;
import de.audi.atip.interapp.terminalmode.TerminalModeAppState;
import de.audi.atip.interapp.terminalmode.TerminalModeDevice;
import de.audi.atip.log.LogChannel;
import de.audi.tghu.command.Command;
import de.audi.tghu.command.ICommandList;

import sun.misc.Unsafe;

import java.lang.reflect.Constructor;
import java.lang.reflect.Field;
import java.lang.reflect.Proxy;

/** Exercise Audi's actual short-release command with a recording long-press handler. */
public final class AaVoiceShortcutTest {
    private static SmartphoneType phone = SmartphoneType.ANDROIDAUTO2;
    private static final TMState state = new TMState();
    private static String events = "";

    private static class Keys extends SDSAppHandler {
        Keys() {
            super(null, null, null, null, null);
        }

        public void pttLongDetected() {
            events += "long ";
        }

        public void pttReleasedAfterLongPress() {
            events += "release ";
        }
    }

    private static <T> T stub(Class<T> type) {
        return type.cast(
                Proxy.newProxyInstance(
                        type.getClassLoader(),
                        new Class[] {type},
                        (p, m, args) -> {
                            switch (m.getName()) {
                                case "getCurrentState":
                                    return state;
                                case "getSmartphoneDSIManager":
                                    return stub(IDSISmartphoneManager.class);
                                case "getSmartphoneType":
                                    return phone;
                                default:
                                    events += m.getName() + " ";
                                    return null;
                            }
                        }));
    }

    private static void set(Class<?> owner, Object instance, String name, Object value) throws Exception {
        Field field = owner.getDeclaredField(name);
        field.setAccessible(true);
        field.set(instance, value);
    }

    private static void route(TerminalModeSDSHandler handler, int method, boolean active, boolean expected) {
        handler.updateActiveDeviceState(new TerminalModeDevice(null, "Phone", method, active, true, true));
        if (handler.isTerminalModeSpeechActive() != expected) throw new AssertionError("routing for " + method);
    }

    private static void release(Command command, ApplicationOwner owner, String expected) {
        state.setOwnerForApplication(Application.SPEECH, owner);
        events = "";
        command.execute();
        if (!events.equals(expected + "commandFinished "))
            throw new AssertionError("expected " + expected + "got " + events);
    }

    public static void main(String[] args) throws Exception {
        Field f = Unsafe.class.getDeclaredField("theUnsafe");
        f.setAccessible(true);
        Unsafe unsafe = (Unsafe) f.get(null);
        Constructor<?> silent =
                Class.forName("com.luka.carplay.rgd.BAPBridge$SilentLogChannel").getDeclaredConstructor();
        silent.setAccessible(true);
        LogChannel log = (LogChannel) silent.newInstance();
        TerminalModeSDSHandler handler = (TerminalModeSDSHandler) unsafe.allocateInstance(TerminalModeSDSHandler.class);
        set(TerminalModeSDSHandler.class, handler, "lc", log);
        Keys keys = (Keys) unsafe.allocateInstance(Keys.class);
        set(SDSAppHandler.class, keys, "stateHandler", stub(IStateHandler.class));
        set(SDSAppHandler.class, keys, "speechRequestHandler", stub(ISpeechRequestHandler.class));
        Constructor<?> ctor =
                Class.forName(SDSAppHandler.class.getName() + "$PTTReleasedAfterShortPress")
                        .getDeclaredConstructor(SDSAppHandler.class, LogChannel.class, IContext.class);
        ctor.setAccessible(true);
        Command command = (Command) ctor.newInstance(keys, log, stub(IContext.class));
        command.setCommandList(stub(ICommandList.class));

        int aa = TerminalModeDevice.CONN_METHOD_ANDROIDAUTO;
        route(handler, aa, true, false);
        release(command, ApplicationOwner.NOBODY, "cancelPrewarm ");
        handler.updateAppStates(
                new TerminalModeAppState[] {new TerminalModeAppState(TerminalModeAppState.APP_SPEECH, true)});
        route(handler, aa, true, true);
        handler.updateAppStates(new TerminalModeAppState[0]);
        AaVoiceShortcut.setEnabled(true);
        route(handler, aa, true, true);
        release(command, ApplicationOwner.NOBODY, "long release ");
        release(command, ApplicationOwner.DEVICE, "abortActiveSpeechSession ");
        release(command, ApplicationOwner.MAINUNIT, "");
        route(handler, aa, false, false);
        route(handler, TerminalModeDevice.CONN_METHOD_CARPLAY, true, false);
        phone = SmartphoneType.CARPLAY;
        release(command, ApplicationOwner.NOBODY, "cancelPrewarm ");
        route(handler, TerminalModeDevice.CONN_METHOD_CARLIFE, true, false);
        AaVoiceShortcut.setEnabled(false);
        route(handler, aa, true, false);
        System.out.println("AaVoiceShortcutTest: opt-in, tap, active/busy speech and device changes PASS");
    }
}
