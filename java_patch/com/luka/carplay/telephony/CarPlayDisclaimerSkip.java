/*
 * CarPlayDisclaimerSkip - skips the HU's "Your iPhone is in Apple CarPlay mode" popup
 * and switches the MMI to Apple CarPlay.
 *
 * With CarPlay active the HU puts up "Your iPhone is in Apple CarPlay mode" (phone state
 * telCarPlayDisclaimer_compound, 300553) whenever the phone app is entered.  Its button is
 * SWITCH_TO_CARPLAY_BUTTON, which stock CoMaCarplayHandler turns into a flip of
 * SWITCH_TO_TERMINAL_MODE_CHOICE (4095); system mediator 76 maps that change to event
 * 2000 SWITCH_TO_TERMINAL_MODE, which the system root state takes to CarPlay (state 253).
 *
 * Phone entry paths (CarPlaySystemSMM transition 833, CarPlayPhoneSMM's guarded entries, and
 * CarPlayPhoneSMM entering the popup state by any route, including the phone app's deep history
 * bringing a remembered popup back, issue #69) call openPhone().  It asks the phone for its Phone
 * screen (mobilephone:) and flips 4095, each once per entry and per terminal.  An entry ends when
 * the popup state exits, or after a bounded timeout when a guarded transition never enters it:
 *   - a guard followed by the enter action sends both once, so the two flips cannot cancel out;
 *   - a guard without a working framework still lets the enter action complete the flip;
 *   - an exit during an in-flight call cannot be overwritten when the old call completes;
 *   - console keys, presets and other terminals never suppress it.
 * Those other callers use press(), where a second press within a second is dropped.
 *
 * Copyright (c) 2026 LuKa (@LuKa_dev)
 */
package com.luka.carplay.telephony;

import com.luka.carplay.framework.Log;
import com.luka.carplay.input.ConsoleKeyCarPlay;

import de.audi.atip.base.IFrameworkAccess;
import de.audi.atip.hmi.modelaccess.ChoiceModelApp;

public final class CarPlayDisclaimerSkip {
    private static final String TAG = "Telephony";
    private static final int SWITCH_TO_TERMINAL_MODE_CHOICE = 4095;
    private static final long REPRESS_GUARD_MS = 1000;
    /* Fallback expiry only if a guarded transition never enters or exits state 300553. */
    private static final long ABANDON_TIMEOUT_MS = 5000;
    private static final int MAX_TERMINALS = 4;

    private static long lastPress;
    private static boolean pressInFlight;

    /* Per-terminal state tracking Phone URL dispatch and 4095 switch independently across
     * checkGuard -> execEnterAction, invalidated by entryGen++ on execExitAction(300553). */
    private static final int[] entryGen = new int[MAX_TERMINALS];
    private static final long[] entryStartedAt = new long[MAX_TERMINALS];
    private static final boolean[] entryUrlSent = new boolean[MAX_TERMINALS];
    private static final boolean[] entrySwitchSent = new boolean[MAX_TERMINALS];
    private static final boolean[] entryUrlInFlight = new boolean[MAX_TERMINALS];
    private static final boolean[] entrySwitchInFlight = new boolean[MAX_TERMINALS];
    private static final IFrameworkAccess[] pendingSwitchFramework = new IFrameworkAccess[MAX_TERMINALS];
    private static final String[] pendingSwitchSource = new String[MAX_TERMINALS];

    private CarPlayDisclaimerSkip() {}

    private static int terminalSlot(int terminal) {
        return (terminal >= 0 && terminal < MAX_TERMINALS) ? terminal : 0;
    }

    /** Clears the per-terminal Phone disclaimer entry state when state 300553 exits. */
    public static void onPhoneDisclaimerExit(int terminal) {
        int slot = terminalSlot(terminal);
        synchronized (CarPlayDisclaimerSkip.class) {
            entryGen[slot]++;
            entryStartedAt[slot] = 0L;
            entryUrlSent[slot] = false;
            entrySwitchSent[slot] = false;
            entryUrlInFlight[slot] = false;
            entrySwitchInFlight[slot] = false;
            pendingSwitchFramework[slot] = null;
            pendingSwitchSource[slot] = null;
        }
    }

    /**
     * The CarPlay phone disclaimer is about to be entered on {@code terminal} by {@code source}: request CarPlay Phone
     * ("mobilephone:") once per entry and unconditionally flip 4095.
     */
    public static void openPhone(IFrameworkAccess framework, String source) {
        openPhone(framework, 0, source);
    }

    public static void openPhone(IFrameworkAccess framework, int terminal, String source) {
        int slot = terminalSlot(terminal);
        long now = System.currentTimeMillis();
        int myGen;
        boolean needUrl;
        boolean needSwitch = false;
        synchronized (CarPlayDisclaimerSkip.class) {
            long started = entryStartedAt[slot];
            if (!entryUrlInFlight[slot]
                    && !entrySwitchInFlight[slot]
                    && started != 0L
                    && (now < started || now - started >= ABANDON_TIMEOUT_MS)) {
                entryGen[slot]++;
                entryStartedAt[slot] = 0L;
                entryUrlSent[slot] = false;
                entrySwitchSent[slot] = false;
                pendingSwitchFramework[slot] = null;
                pendingSwitchSource[slot] = null;
            }
            needUrl = !entryUrlSent[slot] && !entryUrlInFlight[slot];
            if (!entrySwitchSent[slot] && framework != null) {
                if (!entrySwitchInFlight[slot]) {
                    needSwitch = true;
                } else {
                    /* An overlapping failing guard is in flight: hand it this valid framework
                     * so the 4095 switch completes if the in-flight attempt fails. */
                    pendingSwitchFramework[slot] = framework;
                    pendingSwitchSource[slot] = source;
                }
            }
            if (!needUrl && !needSwitch) return;
            if (entryStartedAt[slot] == 0L) {
                entryStartedAt[slot] = now;
            }
            myGen = entryGen[slot];
            if (needUrl) entryUrlInFlight[slot] = true;
            if (needSwitch) entrySwitchInFlight[slot] = true;
        }

        if (needUrl) {
            boolean urlOk = false;
            try {
                urlOk = ConsoleKeyCarPlay.perform(ConsoleKeyCarPlay.ACTION_PHONE);
            } catch (Throwable t) {
                Log.w(TAG, "CarPlay Phone request failed (" + source + "): " + t);
            }
            synchronized (CarPlayDisclaimerSkip.class) {
                if (entryGen[slot] == myGen) {
                    if (urlOk) entryUrlSent[slot] = true;
                    entryUrlInFlight[slot] = false;
                    if (!entryUrlSent[slot] && !entrySwitchSent[slot] && !entrySwitchInFlight[slot]) {
                        entryStartedAt[slot] = 0L;
                    }
                }
            }
        }

        if (needSwitch) {
            IFrameworkAccess curFw = framework;
            String curSrc = source;
            while (curFw != null) {
                synchronized (CarPlayDisclaimerSkip.class) {
                    if (entryGen[slot] != myGen) {
                        break;
                    }
                }
                boolean switchOk = flipChoice4095(curFw, curSrc);
                curFw = null;
                synchronized (CarPlayDisclaimerSkip.class) {
                    if (entryGen[slot] != myGen) {
                        break;
                    }
                    if (switchOk) {
                        entrySwitchSent[slot] = true;
                        pendingSwitchFramework[slot] = null;
                        pendingSwitchSource[slot] = null;
                        entrySwitchInFlight[slot] = false;
                        break;
                    }
                    if (pendingSwitchFramework[slot] != null) {
                        curFw = pendingSwitchFramework[slot];
                        curSrc = pendingSwitchSource[slot];
                        pendingSwitchFramework[slot] = null;
                        pendingSwitchSource[slot] = null;
                    } else {
                        entrySwitchInFlight[slot] = false;
                        if (!entryUrlSent[slot] && !entryUrlInFlight[slot]) {
                            entryStartedAt[slot] = 0L;
                        }
                        break;
                    }
                }
            }
        }
    }

    /**
     * Console keys, AppLinks presets, and VC dial: flip SWITCH_TO_TERMINAL_MODE_CHOICE (4095) with a 1s global guard
     * (only committed on success).
     */
    public static void press(IFrameworkAccess framework, String source) {
        if (framework == null) return;
        long now = System.currentTimeMillis();
        synchronized (CarPlayDisclaimerSkip.class) {
            if (pressInFlight || (lastPress != 0L && now >= lastPress && now - lastPress < REPRESS_GUARD_MS)) {
                Log.i(TAG, "CarPlay popup skip already pressed (" + source + ")");
                return;
            }
            pressInFlight = true;
        }
        boolean ok = flipChoice4095(framework, source);
        long done = System.currentTimeMillis();
        synchronized (CarPlayDisclaimerSkip.class) {
            pressInFlight = false;
            if (ok) lastPress = done; /* a failed press must not block the next one */
        }
    }

    private static boolean flipChoice4095(IFrameworkAccess framework, String source) {
        if (framework == null) return false;
        try {
            ChoiceModelApp m = framework.getHmiServiceApp().getChoiceModel(SWITCH_TO_TERMINAL_MODE_CHOICE);
            if (m != null) {
                m.setValue(m.getValue() == 0 ? 1 : 0);
                Log.i(TAG, "CarPlay popup skipped (" + source + ") -> Apple CarPlay");
                return true;
            }
        } catch (Throwable t) {
            Log.w(TAG, "CarPlay popup skip failed (" + source + "): " + t); /* stock popup stays */
        }
        return false;
    }

    /**
     * The state ID a state machine exports under {@code label} (its parallel extStateLabelList / extStateIDList), or 0
     * when it has none. State IDs are module-based (phone 300000+), so 0 never names a real state.
     */
    static int stateForLabel(String[] labels, int[] ids, String label) {
        if (labels == null || ids == null || label == null) return 0;
        int n = labels.length < ids.length ? labels.length : ids.length;
        for (int i = 0; i < n; i++) {
            if (label.equals(labels[i])) return ids[i] > 0 ? ids[i] : 0;
        }
        return 0;
    }
}
