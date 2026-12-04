package com.luka.carplay.telephony;

import com.luka.carplay.bus.CarplayBus;

import de.audi.atip.interapp.combi.bap.phone.CombiBAPServicePhone;
import de.audi.atip.interapp.combi.bap.phone.data.FsgSetup;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;

/**
 * VC register state from hook/telephony's EVT_TEL_COMM, through the real GatedPhoneService: each iAP2
 * RegistrationStatus maps as stock maps DSI, airplane mode is not registered, and a status not reported since the
 * hook's reset (registration -1) is home, not "not registered"; the packet data type is "unknown" (0xFF) as stock sends
 * without data info, not "no data service"; the lock state is NoLock while CarPlay owns the phone tab, stock's "SIM not
 * available" held and replayed.
 */
public final class GatedPhoneCommTest {
    static int lastReg = -2, lastNet = -2, lastData = -2, lastLock = -2;
    static boolean[] lastSupport;

    static void check(boolean b, String m) {
        if (!b) throw new AssertionError(m);
    }

    static void comm(GatedPhoneService g, String text, int want) throws Exception {
        byte[] raw = text.getBytes("UTF-8");
        Method set = GatedPhoneService.class.getDeclaredMethod("setComm", new Class[] {CarplayBus.Data.class});
        set.setAccessible(true);
        lastReg = lastNet = lastData = -2;
        set.invoke(g, new Object[] {CarplayBus.parseText(raw, raw.length)});
        check(lastReg == want, "\"" + text.replace('\n', ' ') + "\" -> RegisterState " + lastReg + ", want " + want);
        /* NetworkType 0 unknown; PacketDataNetworkType 0xFF unknown, never 0 "no data service". */
        check(
                lastNet == 0 && lastData == 0xFF,
                "network/packet data type " + lastNet + "/" + lastData + ", want 0/255");
    }

    static String frame(int signal, int registration, boolean airplane) {
        return "signal:i:"
                + signal
                + "\nregistration:i:"
                + registration
                + "\nairplane:b:"
                + airplane
                + "\ncarrier:s:\nbattery:i:-1\ncharging:i:-1\n";
    }

    public static void main(String[] args) throws Exception {
        CombiBAPServicePhone real =
                (CombiBAPServicePhone)
                        Proxy.newProxyInstance(
                                GatedPhoneCommTest.class.getClassLoader(),
                                new Class[] {CombiBAPServicePhone.class},
                                new InvocationHandler() {
                                    public Object invoke(Object p, Method m, Object[] a) {
                                        if (m.getName().equals("updateLockState"))
                                            lastLock = ((Integer) a[0]).intValue();
                                        if (m.getName().equals("updateMobileServiceSupport"))
                                            lastSupport = (boolean[]) a[0];
                                        if (m.getName().equals("updateRegisterState")) {
                                            lastReg = ((Integer) a[0]).intValue();
                                            lastNet = ((Integer) a[1]).intValue();
                                            lastData = ((Integer) a[2]).intValue();
                                        }
                                        return null;
                                    }
                                });
        GatedPhoneService g = new GatedPhoneService(real);
        /* No Bluetooth phone: stock says SIM not available (8), which reaches the VC as is. */
        g.updateLockState(8);
        check(lastLock == 8, "stock lock state before CarPlay: " + lastLock);
        g.updateFsgSetup(
                FsgSetup.builder()
                        .setAppleLinkConnectionPossible(true)
                        .setMobileConnectionType(5)
                        .build()); /* CarPlay: gate on */
        /* CarPlay: lock state supported and NoLock, as stock sends for a phone with a working SIM. */
        check(lastLock == 0, "VC lock state with CarPlay: " + lastLock + ", want 0 (NoLock)");
        check(
                lastSupport != null && lastSupport[CombiBAPServicePhone.MOBILE_SERVICE_SUPPORT_LOCK_STATE],
                "lock state not marked supported");
        g.updateLockState(8);
        check(lastLock == 0, "stock lock state reached the VC while CarPlay owns the phone tab");

        int[][] map = {{0, 0}, {1, 0}, {2, 2}, {3, 3}, {4, 1}, {5, 4}, {6, 0}};
        for (int i = 0; i < map.length; i++) comm(g, frame(3, map[i][0], false), map[i][1]);
        comm(g, frame(3, 4, true), 0); /* airplane mode */
        comm(g, frame(3, -1, false), 1); /* signal only after a reset */
        comm(g, frame(-1, -1, false), 1); /* nothing reported yet */
        comm(g, frame(-1, -1, true), 0);
        /* CarPlay ends: stock's lock state comes back. */
        g.updateFsgSetup(FsgSetup.builder().setMobileConnectionType(3).build());
        check(lastLock == 8, "stock lock state not replayed after CarPlay: " + lastLock);
        System.out.println(
                "GatedPhoneCommTest: iAP2 registration mapped as stock, airplane not registered, "
                        + "unreported status shown as home, packet data unknown, NoLock while gated PASS");
    }
}
