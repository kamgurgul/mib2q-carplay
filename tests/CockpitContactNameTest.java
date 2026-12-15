package com.luka.carplay.telephony;

import com.luka.carplay.bus.CarplayBus;

import de.audi.atip.interapp.combi.bap.phone.CombiBAPServicePhone;
import de.audi.atip.interapp.combi.bap.phone.data.CombiBAPCallInfo;
import de.audi.atip.interapp.combi.bap.phone.data.CombiBAPCallStackEntry;
import de.audi.atip.interapp.combi.bap.phone.data.CombiBAPFavoriteNumberEntry;
import de.audi.atip.interapp.combi.bap.phone.data.FsgSetup;
import de.vw.mib.bap.datatypes.BAPString;
import de.vw.mib.bap.stream.ByteArrayStream;

import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.Arrays;

public final class CockpitContactNameTest {
    private static void equal(Object expected, Object actual) {
        if (!expected.equals(actual)) throw new AssertionError("Unexpected cockpit label or dial target");
    }

    private static void wireName(BAPString field, String label, String expected) throws Exception {
        ByteArrayStream stream = new ByteArrayStream();
        // US/EU and CN have different return types for the same setter.
        BAPString.class.getMethod("setContent", String.class).invoke(field, label);
        field.serialize(stream);
        byte[] wire = stream.toByteArray();
        byte[] payload = expected.getBytes("UTF-8");
        if ((wire[0] & 255) != payload.length || !Arrays.equals(payload, Arrays.copyOfRange(wire, 1, wire.length)))
            throw new AssertionError("Unexpected stock BAP name bytes");
    }

    public static void main(String[] args) throws Exception {
        final CombiBAPCallStackEntry[][] recents = {null};
        final CombiBAPFavoriteNumberEntry[][] favorites = {null};
        final CombiBAPCallInfo[][] calls = {null};
        final String[] dialed = {""};
        final int[] dialResult = {-1};
        CombiBAPServicePhone stock =
                (CombiBAPServicePhone)
                        Proxy.newProxyInstance(
                                CockpitContactNameTest.class.getClassLoader(),
                                new Class[] {CombiBAPServicePhone.class},
                                (p, method, values) -> {
                                    if (method.getName().equals("updateCombinedNumbers"))
                                        recents[0] = (CombiBAPCallStackEntry[]) values[0];
                                    if (method.getName().equals("updateFavoriteList"))
                                        favorites[0] = (CombiBAPFavoriteNumberEntry[]) values[0];
                                    if (method.getName().equals("updateCallInfo"))
                                        calls[0] = (CombiBAPCallInfo[]) values[0];
                                    if (method.getName().equals("dialNumberResult"))
                                        dialResult[0] = ((Integer) values[0]).intValue();
                                    return null;
                                });
        GatedPhoneService service = new GatedPhoneService(stock);
        service.updateFsgSetup(new FsgSetup.Builder().setMobileConnectionType(5).build());
        Method lists = GatedPhoneService.class.getDeclaredMethod("setLists", CarplayBus.Data.class);
        lists.setAccessible(true);
        byte[] frame =
                ("r.n:n:3\nr.0.a:s:100\nr.0.b:s: Ana\u2764\ufe0f \n"
                                + "r.1.a:s:101\nr.1.b:s:👩🏽‍⚕️🇷🇴✌🏽❤‍🔥\n"
                                + "r.2.a:s:102\nr.2.b:s: Ana \n"
                                + "f.n:n:2\nf.0.a:s:200\nf.0.b:s:#️⃣☝🏽👁‍🗨\n"
                                + "f.1.a:s:201\nf.1.b:s:  Éva  🇷🇴  Иван  \n")
                        .getBytes("UTF-8");
        lists.invoke(service, CarplayBus.parseText(frame, frame.length));
        equal("Ana", recents[0][0].getPbName());
        equal("", recents[0][1].getPbName());
        equal("101", recents[0][1].getTelNumber());
        equal("", favorites[0][0].getName());
        equal("200", favorites[0][0].getTelNumber());
        equal("Éva Иван", favorites[0][1].getName());
        wireName(new BAPString(100), recents[0][0].getPbName(), "Ana");
        wireName(new BAPString(100), favorites[0][1].getName(), "Éva Иван");

        System.out.println("CockpitContactNameTest: emoji and multilingual BAP labels PASS");
    }
}
