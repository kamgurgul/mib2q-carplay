package com.luka.carplay.connectivity;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.util.Iterator;
import java.util.Properties;

/** Round-trip the actual GEM files, including old manual overrides and failed writes. */
public final class CarPlaySettingsTest {
    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    static void write(File file, String text) throws Exception {
        FileOutputStream out = new FileOutputStream(file);
        out.write(text.getBytes("UTF-8"));
        out.close();
    }

    private static void checkAaThemes(CarPlaySettings s, File root) throws Exception {
        File theme = new File(root, "root/aa_cluster.daynight");
        int key = CarPlaySettings.AA_DAYNIGHT;
        check(CarPlaySettings.choices(key) == 4 && s.get(key) == 0, "AA defaults to Night");
        write(theme, "");
        check(s.get(key) == 2, "GEM ON follows MMI");
        write(theme, "\n");
        check(s.get(key) == 2, "old MMI ON follows MMI");
        write(theme, "auto-bad\n");
        check(s.get(key) == 0, "unknown theme falls back to Night");
        String[] records = {null, "day\n", "\n", "auto\n"};
        for (int i = 1; i < records.length; i++) {
            s.set(key, i);
            check(
                    new String(java.nio.file.Files.readAllBytes(theme.toPath()), "UTF-8").equals(records[i]),
                    "AA hook theme record " + i);
        }
        s.set(key, 0);
        check(!theme.exists() && !CarPlaySettings.changesMapUrl(key), "Night clears AA override only");
    }

    public static void main(String[] args) throws Exception {
        File root = new File(args[0], "app"), tmp = new File(args[0], "tmp");
        check(new File(root, "root").mkdirs() && tmp.mkdirs(), "test directories");
        CarPlaySettings s = new CarPlaySettings(root, tmp);
        for (int key = 0; key < CarPlaySettings.COUNT; key++) {
            check(s.get(key) == CarPlaySettings.defaultValue(key), "default " + key);
            for (int value = 0; value < CarPlaySettings.choices(key); value++) {
                s.set(key, value);
                check(new CarPlaySettings(root, tmp).get(key) == value, "persist " + key + ":" + value);
            }
            s.set(key, CarPlaySettings.defaultValue(key));
        }
        check(root.list().length == 1 && new File(root, "root").list().length == 0, "defaults remove overrides");
        checkAaThemes(s, root);
        check(
                java.util.Arrays.equals(AudioSettings.upmixPayload(), new byte[] {3, 1, 1, 0, 0, 0, 0}),
                "neutral controls");
        AudioSettings.setAmpModeForTest("external", 17);
        check(AudioSettings.upmixPayload()[6] == 1, "Bose identification");
        AudioSettings.setAmpModeForTest("external_512", 21);
        AudioSettings.onSelected(CarPlaySettings.CENTER, 2);
        AudioSettings.onSelected(CarPlaySettings.BASS, 0);
        AudioSettings.onSelected(CarPlaySettings.SEAT, 1);
        AudioSettings.onSelected(CarPlaySettings.MATCH, 1);
        AudioSettings.onSelected(CarPlaySettings.PEAK, 1);
        check(java.util.Arrays.equals(AudioSettings.upmixPayload(), new byte[] {3, 2, 0, 1, 1, 1, 0}), "J525 controls");
        File version = new File(root, "root/hooks/carplay.version");
        check(version.getParentFile().mkdirs(), "version directory");
        check(s.installedVersion().equals(com.luka.carplay.core.CarPlayApp.BUILD_ID), "build fallback");
        write(version, "2.3.4\n");
        check(s.installedVersion().equals("2.3.4"), "installed release");
        File layout = new File(root, "root/mibr-carplay111-nav.maneuverLayout");
        write(layout, "rightAligned\n");
        check(s.get(CarPlaySettings.LAYOUT) == 3, "GEM/manual right");
        write(layout, "topAligned\n");
        check(s.get(CarPlaySettings.LAYOUT) == 2, "top layout");
        write(layout, "none\n");
        check(s.get(CarPlaySettings.LAYOUT) == 0, "app default");
        write(new File(root, "root/mibr-carplay111-nav.showSpeedLimit"), "user\n");
        check(s.get(CarPlaySettings.SPEED) == 2, "retain phone-setting override");
        write(new File(root, "carplay_rgd.disabled"), "");
        check(s.get(CarPlaySettings.GUIDANCE) == 0, "GEM guidance off");
        write(new File(tmp, "carplay_rgd.disabled"), "");
        s.set(CarPlaySettings.GUIDANCE, 1);
        check(s.get(CarPlaySettings.GUIDANCE) == 1, "clear both guidance disable files");
        s.requestMapRefresh();
        check(new File(tmp, "mibr-alt111-show-only").exists(), "hook refresh");
        /* Hardware decoder: off for either phone type, persistent or for this boot, shows as
         * off; ON clears all four markers and the start records (GEM "HW decoder ON"). */
        File aaBoot = new File(tmp, "altscreen_render.aa.hwdecode.off");
        File starts = new File(tmp, "altscreen_render.hwdecode.off.starts");
        write(aaBoot, "");
        write(starts, "3 1 0\n");
        check(s.get(CarPlaySettings.HW_DECODER) == 0, "renderer's boot marker shows as software");
        s.set(CarPlaySettings.HW_DECODER, 1);
        check(
                !aaBoot.exists() && !starts.exists() && s.get(CarPlaySettings.HW_DECODER) == 1,
                "ON = fresh hardware try");
        s.set(CarPlaySettings.HW_DECODER, 0);
        check(
                new File(root, "root/altscreen_render.hwdecode.off").exists()
                        && new File(root, "root/altscreen_render.aa.hwdecode.off").exists(),
                "OFF for both phone types");
        s.set(CarPlaySettings.HW_DECODER, 1);
        /* Frame rate: 30 (no file) or 60; a hand-set value shows as the nearer one. */
        File fps = new File(root, "root/mibr-carplay111-fps");
        check(
                CarPlaySettings.choices(CarPlaySettings.FPS) == 2
                        && CarPlaySettings.fpsValue(0) == 30
                        && CarPlaySettings.fpsValue(1) == 60,
                "30 or 60 only");
        s.set(CarPlaySettings.FPS, 1);
        check(
                new String(java.nio.file.Files.readAllBytes(fps.toPath()), "UTF-8").equals("60\n"),
                "60 written for the hooks");
        s.set(CarPlaySettings.FPS, 0);
        check(!fps.exists(), "30 = default, no file");
        write(fps, "24\n");
        check(s.get(CarPlaySettings.FPS) == 0, "hand-set 24 shows as 30");
        write(fps, "50\n");
        check(s.get(CarPlaySettings.FPS) == 1, "hand-set 50 shows as 60");
        write(fps, "junk\n");
        check(s.get(CarPlaySettings.FPS) == 0, "garbled = default");
        check(fps.delete(), "cleanup");
        try {
            s.set(CarPlaySettings.LAYOUT, 4);
            throw new AssertionError("invalid choice accepted");
        } catch (IllegalArgumentException expected) {
        }
        CarPlaySettings missing = new CarPlaySettings(new File(root, "missing"), tmp);
        try {
            missing.set(CarPlaySettings.ETA, 1);
            throw new AssertionError("failed write accepted");
        } catch (java.io.IOException expected) {
            check(missing.get(CarPlaySettings.ETA) == 0, "failed write changed state");
        }

        String[] langs = {
            "ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "hu", "it", "ja", "ms", "nb", "nl", "pl", "pt", "ro",
            "ru", "sl", "sv", "tr", "uk", "zh", "zh_HK"
        };
        Properties english = load("en");
        check(english.size() == 127, "all UI text keys present");
        /* Wireless CarPlay & Wireless Android Auto (1.6): on by default (off markers); Car Wi-Fi Internet an on marker. */
        check(
                s.get(CarPlaySettings.WIRELESS) == 1
                        && s.get(CarPlaySettings.WIRELESS_AA) == 1
                        && s.get(CarPlaySettings.WIFI_INTERNET) == 0,
                "wireless defaults");
        s.set(CarPlaySettings.WIRELESS, 0);
        s.set(CarPlaySettings.WIRELESS_AA, 0);
        s.set(CarPlaySettings.WIFI_INTERNET, 1);
        check(
                new File(root, "root/carplay_wireless.off").exists()
                        && new File(root, "root/aa_wireless.off").exists()
                        && new File(root, "root/carplay_wifi_internet").exists(),
                "wireless marker files");
        s.set(CarPlaySettings.WIRELESS, 1);
        s.set(CarPlaySettings.WIRELESS_AA, 1);
        s.set(CarPlaySettings.WIFI_INTERNET, 0);
        check(
                !new File(root, "root/carplay_wireless.off").exists()
                        && !new File(root, "root/aa_wireless.off").exists()
                        && !new File(root, "root/carplay_wifi_internet").exists(),
                "wireless defaults remove the markers");
        for (int i = 0; i < langs.length; i++) {
            Properties p = load(langs[i]);
            check(p.keySet().equals(english.keySet()), "complete " + langs[i]);
            check(
                    "30".equals(p.getProperty("fps30")) && "60".equals(p.getProperty("fps60")),
                    "frame rates " + langs[i]);
            check(p.getProperty("key_menu.hint").contains("MENU"), "MENU shortcut " + langs[i]);
            check(p.getProperty("console_keys.hint").contains("Android Auto"), "shared shortcuts " + langs[i]);
            check(p.getProperty("key_playing_radio").contains("RADIO"), "Android Auto radio " + langs[i]);
            check(p.getProperty("aa_map").contains("Android Auto"), "Android Auto map " + langs[i]);
            for (Iterator it = english.keySet().iterator(); it.hasNext(); ) {
                String key = (String) it.next();
                check(p.getProperty(key).trim().length() > 0, "empty " + langs[i] + ":" + key);
                check(SettingsTexts.get(langs[i], key).equals(p.getProperty(key)), "lookup " + langs[i] + ":" + key);
            }
        }
        check(SettingsTexts.get("da_DK", "always_dark").equals("Altid mørk"), "Danish accents");
        check(SettingsTexts.get("no_NO", "aa_map").equals(load("nb").getProperty("aa_map")), "Norwegian locale");
        check(SettingsTexts.get("pl_PL", "title").equals(load("pl").getProperty("title")), "MMI Polish locale");
        for (String locale : new String[] {"zh_TW", "zh-HK", "zh-MO", "zh-Hant-TW", "zh_Hant"})
            check(
                    SettingsTexts.get(locale, "title").equals(load("zh_HK").getProperty("title")),
                    "traditional Chinese " + locale);
        check(SettingsTexts.get("zh-Hans", "title").equals(load("zh").getProperty("title")), "simplified Chinese");
        check(SettingsTexts.get("xx", "title").equals(english.getProperty("title")), "unsupported locale fallback");
        System.out.println(
                "CarPlaySettingsTest: GEM parity, persistence, failure handling and 25 translation bundles PASS");
    }

    static Properties load(String lang) throws Exception {
        InputStream in =
                SettingsTexts.class.getResourceAsStream("/com/luka/carplay/connectivity/" + lang + ".properties");
        check(in != null, "packaged " + lang);
        Properties p =
                new Properties() {
                    public synchronized Object put(Object key, Object value) {
                        check(!containsKey(key), "duplicate " + lang + ":" + key);
                        return super.put(key, value);
                    }
                };
        try (java.io.BufferedInputStream data = new java.io.BufferedInputStream(in)) {
            // Properties.load silently drops the backslash in a Python-style hex escape.
            data.mark(Integer.MAX_VALUE);
            int previous = -1;
            for (int c; (c = data.read()) != -1; previous = c)
                if (previous == '\\' && c == 'x') throw new AssertionError("invalid hex escape in " + lang);
            data.reset();
            p.load(data);
        }
        return p;
    }
}
