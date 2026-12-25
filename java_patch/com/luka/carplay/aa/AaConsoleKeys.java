/* Android Auto console shortcuts (#114). Java 1.4 / Foundation 1.1.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
package com.luka.carplay.aa;

import com.luka.carplay.connectivity.CarPlaySettingsUi;
import com.luka.carplay.core.CarPlayApp;
import com.luka.carplay.framework.Log;
import com.luka.carplay.input.ConsoleKeyCarPlay;

import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.dsi.AbstractDispatcherRunnable;
import de.audi.app.terminalmode.statemachine.IStateHandler;
import de.audi.app.terminalmode.statemachine.Resource;
import de.audi.app.terminalmode.statemachine.TMState;
import de.audi.atip.hmi.modelaccess.ChoiceModelApp;
import de.audi.atip.model.ICoreSystemModelBank;

import org.dsi.ifc.androidauto2.Constants;
import org.dsi.ifc.androidauto2.DSIAndroidAuto2;

public final class AaConsoleKeys {
    private static final String TAG = "AaConsole";
    private static IContext context;
    private static IStateHandler states;
    private static DSIAndroidAuto2 dsi;
    private static boolean active;
    private static volatile AaConsoleKeys session;

    private final IContext ctx;
    private final IStateHandler handler;
    private final DSIAndroidAuto2 buttons;
    private Shortcut pending; // guarded by this

    private AaConsoleKeys(IContext ctx, IStateHandler handler, DSIAndroidAuto2 buttons) {
        this.ctx = ctx;
        this.handler = handler;
        this.buttons = buttons;
    }

    // The DSI proxy belongs to the subsystem. The active device can already exist when it is built.
    static synchronized void bind(IContext ctx, IStateHandler handler, DSIAndroidAuto2 buttons) {
        context = ctx;
        states = handler;
        dsi = buttons;
        refresh();
    }

    static synchronized void setActive(boolean connected) {
        if (active == connected) return;
        active = connected;
        refresh();
    }

    private static void refresh() {
        session = null;
        if (!active || context == null || states == null || dsi == null) return;
        try {
            if (CarPlaySettingsUi.isConsoleKeysEnabled()) ConsoleKeyCarPlay.install(context.getFramework());
            session = new AaConsoleKeys(context, states, dsi);
        } catch (Throwable t) {
            Log.w(TAG, "install failed: " + t);
        }
    }

    public static AaConsoleKeys current() {
        return CarPlayApp.isAndroidAutoActive() ? session : null;
    }

    public boolean accepts(int key) {
        return accepts(key, handler.getCurrentState());
    }

    private boolean accepts(int key, TMState state) {
        return state != null
                && !state.isAccessRestricted(Resource.SCREEN)
                && (key != ConsoleKeyCarPlay.KEY_MENU || state.isResourceOwnerDevice(Resource.SCREEN));
    }

    private static int button(int key, int action) {
        switch (action) {
            case ConsoleKeyCarPlay.ACTION_HOME:
                return Constants.BUTTON_HOME;
            case ConsoleKeyCarPlay.ACTION_MAPS:
                return Constants.BUTTON_NAVIGATION;
            case ConsoleKeyCarPlay.ACTION_MEDIA:
                return Constants.BUTTON_MEDIA;
            case ConsoleKeyCarPlay.ACTION_NOWPLAYING:
                return key == ConsoleKeyCarPlay.KEY_RADIO ? Constants.BUTTON_RADIO : Constants.BUTTON_MEDIA;
            case ConsoleKeyCarPlay.ACTION_PHONE:
                return Constants.BUTTON_TEL;
            default:
                return Constants.BUTTON_UNKNOWN;
        }
    }

    public boolean open(int key, int action) {
        int code = button(key, action);
        if (current() != this || code == Constants.BUTTON_UNKNOWN) return false;
        TMState state = handler.getCurrentState();
        if (!accepts(key, state)) return false;
        Shortcut next = new Shortcut(key, action, code);
        boolean visible = state.isResourceOwnerDevice(Resource.SCREEN);
        boolean requestScreen;
        synchronized (this) {
            requestScreen = pending == null;
            pending = visible ? null : next;
        }
        if (visible) {
            next.send();
        } else {
            // The stock change mediator opens the active phone and negotiates video focus.
            // Two flips before the mediator runs can cancel each other. Keep only the newest destination.
            try {
                if (requestScreen) {
                    ChoiceModelApp model =
                            ctx.getFramework()
                                    .getHmiServiceApp()
                                    .getChoiceModel(ICoreSystemModelBank.SWITCH_TO_TERMINAL_MODE_CHOICE);
                    model.setValue(model.getValue() == 0 ? 1 : 0);
                    Log.i(TAG, "requested Android Auto foreground");
                }
                next.schedule();
            } catch (Throwable t) {
                clear(next);
                Log.w(TAG, "foreground request failed: " + t);
                return false;
            }
        }
        return true;
    }

    private synchronized boolean clear(Shortcut shortcut) {
        if (pending != shortcut) return false;
        pending = null;
        return true;
    }

    // GAL can reject keys before projection owns the screen. Never wait on the HMI callback.
    private final class Shortcut extends AbstractDispatcherRunnable {
        private final int key, action, code;
        private int attempts;

        Shortcut(int key, int action, int code) {
            super("AndroidAuto.consoleKey");
            this.key = key;
            this.action = action;
            this.code = code;
        }

        void schedule() {
            ctx.getDispatcher().execute(this, 50L);
        }

        public void run() {
            synchronized (AaConsoleKeys.this) {
                if (pending != this) return;
            }
            try {
                TMState state = handler.getCurrentState();
                if (current() != AaConsoleKeys.this
                        || !accepts(key, state)
                        || CarPlaySettingsUi.keyAction(key) != action) {
                    clear(this);
                    return;
                }
                if (state.isResourceOwnerDevice(Resource.SCREEN)) {
                    if (clear(this)) send();
                } else if (++attempts < 30) {
                    schedule();
                    return;
                } else {
                    Log.w(TAG, "foreground timeout for " + ConsoleKeyCarPlay.keyName(key));
                }
            } catch (Throwable t) {
                Log.w(TAG, "shortcut failed: " + t);
            }
            clear(this);
        }

        void send() {
            buttons.postButtonEvent(code, Constants.BUTTONSTATE_PRESSED);
            buttons.postButtonEvent(code, Constants.BUTTONSTATE_RELEASED);
            Log.i(TAG, ConsoleKeyCarPlay.keyName(key) + " posted button " + code);
        }
    }
}
