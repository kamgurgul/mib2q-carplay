package com.luka.carplay.telephony;

import com.luka.carplay.bus.CarplayBus;
import com.luka.carplay.core.CarPlayApp;

import de.audi.atip.interapp.combi.bap.phone.CombiBAPServicePhone;
import de.audi.atip.interapp.combi.bap.phone.data.CallStartTime;
import de.audi.atip.interapp.combi.bap.phone.data.CombiBAPCallState;
import de.audi.atip.interapp.combi.bap.phone.data.FsgSetup;

import org.dsi.ifc.carplay.CallState;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;

/**
 * CarPlay calls on the VC phone tab: dio_manager's orphaned call entries (a call first keyed by number, then by
 * CallUUID) are hidden, a hang-up never leaves "Ending call", and the 1 s watchdog clears a call iOS never reports as
 * ended.
 */
public final class GatedPhoneCallsTest {
    static CombiBAPCallState first;
    static int lastAction;
    static int shown = -1, hangupResult = -1, disconnectReasons;

    static void check(boolean b, String m) {
        if (!b) throw new AssertionError(m);
    }

    static CallState call(String number, int status, int direction, String uuid) {
        return new CallState(number, "", status, direction, uuid);
    }

    static void wireless(String text) throws Exception {
        check(
                CarplayBus.getInstance()
                        .injectLocal(CarplayBus.EVT_TEL_CALLS, CarplayBus.FLAG_STICKY, text.getBytes("UTF-8")),
                "wireless listener");
    }

    /* The stock CallStartTime packs the hours in 4 bits: a longer call stays at 15:59:59 instead of wrapping to 0. */
    static void callTime(long hours, int wantHours, int wantMinutes) throws Exception {
        Method m = GatedPhoneService.class.getDeclaredMethod("elapsed", new Class[] {Long.TYPE});
        m.setAccessible(true);
        CallStartTime t = (CallStartTime) m.invoke(null, new Object[] {new Long(hours * 3600L * 1000L)});
        check(t.getHours() == wantHours && t.getMinutes() == wantMinutes, hours + " h call shown as " + t);
    }

    public static void main(String[] args) throws Exception {
        callTime(2, 2, 0);
        callTime(15, 15, 0);
        callTime(16, 15, 59);
        callTime(20, 15, 59);
        CombiBAPServicePhone real =
                (CombiBAPServicePhone)
                        Proxy.newProxyInstance(
                                GatedPhoneCallsTest.class.getClassLoader(),
                                new Class[] {CombiBAPServicePhone.class},
                                new InvocationHandler() {
                                    public Object invoke(Object p, Method m, Object[] a) {
                                        if (m.getName().equals("updateCallStates")) {
                                            CombiBAPCallState[] s = (CombiBAPCallState[]) a[0];
                                            int n = 0;
                                            for (int i = 0; s != null && i < s.length; i++) if (s[i] != null) n++;
                                            shown = n;
                                            first = n == 0 ? null : s[0];
                                        } else if (m.getName().equals("hangupCallResult")) {
                                            hangupResult = ((Integer) a[0]).intValue();
                                        } else if (m.getName().equals("updateDisconnectReason")) {
                                            disconnectReasons++;
                                        }
                                        return null;
                                    }
                                });
        GatedPhoneService g = new GatedPhoneService(real);
        GatedPhoneService.telSink =
                new GatedPhoneService.TelSink() {
                    public boolean send(byte[] cmd) {
                        lastAction = cmd[0];
                        return true;
                    }
                };
        g.updateFsgSetup(
                FsgSetup.builder()
                        .setAppleLinkConnectionPossible(true)
                        .setMobileConnectionType(5)
                        .build()); /* CarPlay: gate on */
        final int OUT = 1, DISC = 0, ACTIVE = 1, CONNECTING = 3;

        /* Outgoing call: dialling without a CallUUID, then answered with one. dio_manager keeps
         * both entries; only the keyed one is real. */
        GatedPhoneService.onCarPlayCalls(new CallState[] {call("+48600123456", CONNECTING, OUT, "")});
        check(shown == 1, "dialling call shown");
        GatedPhoneService.onCarPlayCalls(
                new CallState[] {call("+48600123456", CONNECTING, OUT, ""), call("+48600123456", ACTIVE, OUT, "U1")});
        check(shown == 1, "keyless orphan next to the keyed call hidden, shown=" + shown);

        /* iOS ends it: the keyed entry disconnects, the orphan would stay forever. */
        GatedPhoneService.onCarPlayCalls(
                new CallState[] {call("+48600123456", CONNECTING, OUT, ""), call("+48600123456", DISC, OUT, "U1")});
        check(shown == 0, "orphan hidden after the call ended, shown=" + shown);
        GatedPhoneService.onCarPlayCalls(new CallState[] {call("+48600123456", CONNECTING, OUT, "")});
        check(shown == 0, "orphan stays hidden in later updates");

        /* An empty update resets the filter: the next call to the same number shows. */
        GatedPhoneService.onCarPlayCalls(new CallState[0]);
        GatedPhoneService.onCarPlayCalls(new CallState[] {call("+48600123456", CONNECTING, OUT, "")});
        check(shown == 1, "new call after a reset shown");

        /* Hang-up from the VC: always OK. No update from iOS -> the watchdog clears the call. */
        hangupResult = -1;
        check(GatedPhoneService.onVcAction(GatedPhoneService.ACT_HANGUP, null), "hangup handled");
        check(hangupResult == 0, "hangup result OK, got " + hangupResult);
        Thread.sleep(GatedPhoneService.HANGUP_WATCHDOG_MS + 500L);
        check(shown == 0, "watchdog cleared the stale call, shown=" + shown);

        /* A CallStateUpdate before the watchdog fires cancels it. */
        GatedPhoneService.onCarPlayCalls(new CallState[0]);
        GatedPhoneService.onCarPlayCalls(new CallState[] {call("+48600999888", ACTIVE, OUT, "U2")});
        GatedPhoneService.onVcAction(GatedPhoneService.ACT_HANGUP, null);
        GatedPhoneService.onCarPlayCalls(new CallState[] {call("+48600999888", ACTIVE, OUT, "U2")});
        Thread.sleep(GatedPhoneService.HANGUP_WATCHDOG_MS + 500L);
        check(shown == 1, "update after the hang-up keeps the call, shown=" + shown);

        /* Hang-up with nothing live: still OK, no stuck "Ending call". */
        GatedPhoneService.onCarPlayCalls(new CallState[0]);
        hangupResult = -1;
        GatedPhoneService.onVcAction(GatedPhoneService.ACT_HANGUP, null);
        check(hangupResult == 0 && shown == 0, "idle hang-up OK");

        /* The stock HFP disconnect reason is not forwarded while the tab shows CarPlay calls. */
        g.updateDisconnectReason(3);
        check(disconnectReasons == 0, "disconnect reason forwarded while gated");
        /* The native wireless session supplies iAP2 snapshots instead of DSI calls. */
        for (String field : new String[] {"owner", "active", "activeWireless", "activeEstablished"}) {
            java.lang.reflect.Field f = CarPlayApp.class.getDeclaredField(field);
            f.setAccessible(true);
            if (field.equals("owner")) f.setInt(null, CarPlayApp.OWNER_CARPLAY);
            else f.setBoolean(null, true);
        }
        GatedPhoneService.setCommands(n -> check(n.equals("123"), "dial destination"));
        check(GatedPhoneService.onVcDialAdb("123", "Test"), "wireless VC dial");
        String outgoing = "c.n:i:1\nc.0.id:s:A\nc.0.num:s:123\nc.0.name:s:Test\nc.0.dir:i:1\nc.0.st:i:";
        wireless(outgoing + "3\n");
        check(shown == 1 && first.getCallState() == 3 && !first.isCallOptionAcceptCallEnabled(), "dialing");
        wireless(outgoing + "1\n");
        GatedPhoneService.onCarPlayCalls(new CallState[0]);
        check(shown == 1 && first.getCallState() == 2 && first.isCallOptionCallHoldEnabled(), "active controls");
        check(GatedPhoneService.hasActiveCalls() && GatedPhoneService.dropStockPhoneKey(14), "wireless gate");
        GatedPhoneService.onVcAction(GatedPhoneService.ACT_HOLD, null);
        check(lastAction == 2, "hold via iAP2");
        wireless(outgoing + "2\n");
        check(first.isCallOptionResumeCallEnabled(), "held controls");
        GatedPhoneService.onVcAction(GatedPhoneService.ACT_HANGUP, null);
        check(lastAction == 4, "hangup via iAP2");
        wireless("c.n:i:0\n");
        check(shown == 0 && !GatedPhoneService.hasActiveCalls(), "wireless ended");
        wireless("c.n:i:1\nc.0.st:i:3\nc.0.dir:i:0\n");
        check(first.isCallOptionAcceptCallEnabled(), "incoming controls");
        wireless("c.n:i:2\nc.0.st:i:1\nc.0.dir:i:1\n");
        check(first.isCallOptionAcceptCallEnabled(), "partial snapshot ignored");
        wireless("c.n:i:0\n");
        System.out.println("GatedPhoneCallsTest: wireless dial, active, hold, hangup and incoming controls PASS");
        System.out.println(
                "GatedPhoneCallsTest: orphaned keyless/keyed entries hidden, reset, "
                        + "hang-up always OK, watchdog clears and is cancelled by an update PASS");
    }
}
