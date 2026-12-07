/* Adapted from luka-dev MHI2Q-2026-10-29. Copyright (c) 2026 LuKa (@LuKa_dev).
 * SPDX-License-Identifier: GPL-3.0-or-later */
import com.luka.carplay.bus.CarplayBus;
import com.luka.carplay.core.CarPlayApp;
import com.luka.carplay.coverart.CoverArt;

import java.lang.reflect.Field;

public class CoverArtClearTest {
    private static int calls;

    private static void require(boolean okay) {
        if (!okay) throw new AssertionError();
    }

    private static void event(CoverArt art, String text) throws Exception {
        byte[] bytes = text.getBytes("UTF-8");
        art.onFrame(CarplayBus.EVT_COVERART, 0, bytes, bytes.length);
    }

    private static void setCarPlayActive(boolean active) throws Exception {
        Field owner = CarPlayApp.class.getDeclaredField("owner");
        owner.setAccessible(true);
        Field activeField = CarPlayApp.class.getDeclaredField("active");
        activeField.setAccessible(true);
        owner.setInt(null, active ? CarPlayApp.OWNER_CARPLAY : CarPlayApp.OWNER_NONE);
        activeField.setBoolean(null, active);
    }

    public static void main(String[] args) throws Exception {
        CoverArt art = CoverArt.getInstance();
        Field running = CoverArt.class.getDeclaredField("running");
        running.setAccessible(true);
        running.setBoolean(art, true);
        Field callback = CoverArt.class.getDeclaredField("callback");
        callback.setAccessible(true);
        callback.set(
                art,
                new CoverArt.Callback() {
                    public void onNewCoverArt(String path, int id) {
                        calls++;
                        require(id == art.getArtId() && path.equals(art.getPath()));
                    }
                });
        setCarPlayActive(false);
        event(art, "crc:n:99\npath:s:" + CoverArt.COVERART_PATH + "\n");
        require(calls == 0 && !art.hasCoverArt());
        setCarPlayActive(true);
        try {
            event(art, "crc:n:123\npath:s:" + CoverArt.COVERART_PATH + "\n");
            require(calls == 1 && art.hasCoverArt());
            event(art, "crc:n:0\npath:s:\n");
            require(calls == 1 && art.hasCoverArt());
            event(art, "crc:n:0\nclear:n:1\npath:s:\n");
            require(calls == 2 && !art.hasCoverArt() && art.getArtId() == 0 && art.getPath().length() == 0);
            event(art, "crc:n:0\nclear:n:1\npath:s:\n");
            require(calls == 2);
            event(art, "crc:n:456\npath:s:\n");
            require(calls == 2 && !art.hasCoverArt());
            event(art, "crc:n:123\npath:s:" + CoverArt.COVERART_PATH + "\n");
            require(calls == 3 && art.hasCoverArt());
        } finally {
            setCarPlayActive(false);
        }
        System.out.println("Cover art explicit empty update, CRC reset, duplicate and coherent callback PASS");
    }
}
