package com.luka.carplay.core;

import com.luka.carplay.connectivity.AudioSettings;
import com.luka.carplay.connectivity.CarPlaySettingsUi;
import com.luka.carplay.connectivity.SettingsTexts;
import com.luka.carplay.tone.SoundControlUi;

import java.io.File;
import java.io.FileOutputStream;
import java.io.InputStream;
import java.util.Iterator;
import java.util.Properties;

/**
 * Spatial Audio / UpMix settings in this fork: the installer's env file, which rows are usable, the 3-choice UpMix
 * mapping, SoundControlUi amplifier capabilities (luka-dev UpmixSettingTest), and the packaged translations of both
 * bundles. Run with the jar and the stock jar.
 */
public final class UpmixSettingTest {
    static final String[] LANGS = {
        "ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "hu", "it", "ja", "ms", "nb", "nl", "pl", "pt", "ro",
        "ru", "sl", "sv", "tr", "uk", "zh", "zh_HK"
    };
    static final String[] AUDIO_KEYS = {
        "spatial",
        "spatial.hint",
        "spatial.hint_512",
        "upmix",
        "upmix.hint",
        "upmix.hint_512",
        "upmix_normal",
        "upmix_intense",
        "audio_unavailable"
    };

    static void check(boolean ok, String why) {
        if (!ok) throw new AssertionError(why);
    }

    static String env(String body) throws Exception {
        File f = File.createTempFile("carplay_audio", ".env");
        f.deleteOnExit();
        FileOutputStream out = new FileOutputStream(f);
        out.write(body.getBytes("ISO-8859-1"));
        out.close();
        return f.getPath();
    }

    static Properties load(String bundle, String lang) throws Exception {
        InputStream in =
                SettingsTexts.class.getResourceAsStream("/com/luka/carplay/" + bundle + "/" + lang + ".properties");
        check(in != null, "packaged " + bundle + "/" + lang);
        Properties p = new Properties();
        p.load(in);
        in.close();
        return p;
    }

    public static void main(String[] args) throws Exception {
        /* The installer's audio profile (custom.sh writes carplay_audio.env, carplay_startup.sh sources it). */
        check("external".equals(AudioSettings.readAmpMode(env("export AUDIO_AMP_MODE=external\n"))), "export line");
        check(
                "external_512".equals(AudioSettings.readAmpMode(env("# audio\nAUDIO_AMP_MODE=\"external_512\"\n"))),
                "quoted");
        check(
                "internal"
                        .equals(
                                AudioSettings.readAmpMode(
                                        env("export AUDIO_FOO=1\r\nexport AUDIO_AMP_MODE=internal\r\n"))),
                "CRLF");
        check(AudioSettings.readAmpMode("/nonexistent/carplay_audio.env") == null, "no file");
        check(AudioSettings.readHookPolicy(env("export AUDIO_AMP_MODE=external\n")), "external processes");
        check(AudioSettings.readHookPolicy(env("export AUDIO_AMP_MODE=external_512\n")), "5.1.2 processes");
        check(!AudioSettings.readHookPolicy(env("export AUDIO_AMP_MODE=internal\n")), "internal bypass");
        check(!AudioSettings.readHookPolicy(env("export AUDIO_AMP_MODE=stock\n")), "stock driver bypass");
        check(!AudioSettings.readHookPolicy("/nonexistent/carplay_audio.env"), "no audio stage: bypass");

        /* Rows usable only with an external amplifier the hook processes for. */
        check(!CarPlaySettingsUi.available(), "unreported amp must start disabled");
        AudioSettings.setAmpModeForTest("external", 4);
        check(CarPlaySettingsUi.available() && !CarPlaySettingsUi.isAmp512(), "external B&O");
        AudioSettings.setAmpModeForTest("external_512", 21);
        check(CarPlaySettingsUi.available() && CarPlaySettingsUi.isAmp512(), "upgraded 5.1.2");
        AudioSettings.setAmpModeForTest("internal", 21);
        check(!CarPlaySettingsUi.available(), "installer said internal: hook bypasses");
        AudioSettings.setAmpModeForTest("external", 3);
        check(!CarPlaySettingsUi.available(), "car reports an internal amplifier");
        AudioSettings.setAmpModeForTest("external", -1);
        check(!CarPlaySettingsUi.available(), "amplifier not reported yet");

        /* 3 choices, 1:1 with the hook levels: Off 0, Normal 1, Intense 2 (the default). */
        for (int i = 0; i < 3; i++) {
            check(CarPlaySettingsUi.choiceToLevel(i) == i && CarPlaySettingsUi.levelToChoice(i) == i, "choice " + i);
        }
        check(CarPlaySettingsUi.LEVEL_OFF == 0 && CarPlaySettingsUi.LEVEL_INTENSE == 2, "hook levels");
        check(
                CarPlaySettingsUi.currentLevel() == CarPlaySettingsUi.LEVEL_INTENSE,
                "UpMix default Intense, as the hook");
        check(CarPlaySettingsUi.isSpatialEnabled(), "Spatial Audio default on, as the hook");

        // Not internal: unknown (-1), audio management (0), external amplifiers.
        int[] external = {-1, 0, 4, 5, 17, 18, 19, 20, 21, 22, 23};
        // Subwoofer 0..0 -> -9..+9 unlock only on external MOST amps; internal DSP (1..3) and an
        // unknown amp (-1 / 0) obey the dataset range (issue #94: 8RM = 0x0122 = 3, no subwoofer)
        for (int t = -1; t <= 3; t++)
            if (SoundControlUi.subwooferSupported(t))
                throw new AssertionError("internal/unknown amp " + t + " obeys dataset");
        for (int i = 0; i < external.length; i++)
            if (external[i] > 3 && !SoundControlUi.subwooferSupported(external[i]))
                throw new AssertionError("sub expected for " + external[i]);

        // Unknown/audio management must not expose controls before internal-amp detection.
        for (int t = -1; t <= 3; t++)
            if (SoundControlUi.surroundSupported(t)) throw new AssertionError("no surround on internal/unknown " + t);
        for (int i = 0; i < external.length; i++)
            if (external[i] > 3 && !SoundControlUi.surroundSupported(external[i]))
                throw new AssertionError("surround expected for " + external[i]);

        // VNC / GALA / AudioPilot widget & range per amplifier hardware:
        //   - Bose (17, 18, 19): boolean AudioPilot checkbox (vncMaxLevel = 0, soundSystemChoice = 4)
        //   - Internal DSP (1..3) and Alpine B&O / Bentley (4, 5): 0..7 rotary (vncMaxLevel = 7)
        //   - B&O Adv / Bentley Adv / Burmester (21, 22, 23): 0..24 rotary (vncMaxLevel = 24)
        int[] boseAmps = {17, 18, 19};
        for (int i = 0; i < boseAmps.length; i++) {
            if (!SoundControlUi.boseAudioPilotAmp(boseAmps[i]))
                throw new AssertionError("bose expected for " + boseAmps[i]);
            if (!SoundControlUi.separateThreeDGatingAmp(boseAmps[i]))
                throw new AssertionError("separate 3D gate expected for bose " + boseAmps[i]);
            if (SoundControlUi.vncMaxLevel(boseAmps[i]) != 0)
                throw new AssertionError("bose vncMax 0 for " + boseAmps[i]);
            if (SoundControlUi.vncDefaultLevel(boseAmps[i]) != 1)
                throw new AssertionError("bose default 1 for " + boseAmps[i]);
            if (SoundControlUi.soundSystemChoice(boseAmps[i], 3) != 4)
                throw new AssertionError("bose choice 4 for " + boseAmps[i]);
        }
        int[] rotary7Amps = {1, 2, 3, 4, 5};
        for (int i = 0; i < rotary7Amps.length; i++) {
            if (SoundControlUi.boseAudioPilotAmp(rotary7Amps[i]))
                throw new AssertionError("not bose " + rotary7Amps[i]);
            if (SoundControlUi.separateThreeDGatingAmp(rotary7Amps[i]))
                throw new AssertionError("Alpine B&O / internal gates 3D via PosX=3 Row 0 " + rotary7Amps[i]);
            if (SoundControlUi.vncMaxLevel(rotary7Amps[i]) != 7)
                throw new AssertionError("vncMax 7 for " + rotary7Amps[i]);
            if (SoundControlUi.vncDefaultLevel(rotary7Amps[i]) != 2)
                throw new AssertionError("vncDefault 2 for " + rotary7Amps[i]);
        }
        int[] rotary24Amps = {21, 22, 23};
        for (int i = 0; i < rotary24Amps.length; i++) {
            if (SoundControlUi.boseAudioPilotAmp(rotary24Amps[i]))
                throw new AssertionError("not bose " + rotary24Amps[i]);
            if (!SoundControlUi.separateThreeDGatingAmp(rotary24Amps[i]))
                throw new AssertionError("separate 3D gate expected for B&O Adv " + rotary24Amps[i]);
            if (SoundControlUi.vncMaxLevel(rotary24Amps[i]) != 24)
                throw new AssertionError("vncMax 24 for " + rotary24Amps[i]);
            if (SoundControlUi.vncDefaultLevel(rotary24Amps[i]) != 12)
                throw new AssertionError("vncDefault 12 for " + rotary24Amps[i]);
            if (SoundControlUi.soundSystemChoice(rotary24Amps[i], 10) != 6)
                throw new AssertionError("adv choice 6 for " + rotary24Amps[i]);
        }
        if (SoundControlUi.soundSystemChoice(-1, 0) != 0) throw new AssertionError("choice 0 preserved");
        if (SoundControlUi.soundSystemChoice(-1, 4) != 4 || SoundControlUi.soundSystemChoice(-1, 8) != 4)
            throw new AssertionError("Bose / Porsche Bose -> 4");
        if (SoundControlUi.soundSystemChoice(-1, 5) != 5 || SoundControlUi.soundSystemChoice(-1, 9) != 5)
            throw new AssertionError("Alpine B&O / Bentley -> 5");
        if (SoundControlUi.soundSystemChoice(-1, 6) != 6
                || SoundControlUi.soundSystemChoice(-1, 7) != 6
                || SoundControlUi.soundSystemChoice(-1, 10) != 6)
            throw new AssertionError("B&O Adv / Burmester / Bentley Adv -> 6");

        /* Translations: the audio rows in every CarPlay settings bundle, and the Sound menu bundle
         * complete in every language (this fork never patches lang_data.zip). */
        Properties toneEn = load("tone", "en");
        check(toneEn.size() == 34, "tone texts: " + toneEn.size());
        for (int i = 0; i < LANGS.length; i++) {
            Properties cm = load("connectivity", LANGS[i]);
            for (int k = 0; k < AUDIO_KEYS.length; k++) {
                String v = cm.getProperty(AUDIO_KEYS[k]);
                check(v != null && v.length() > 0, "connectivity " + LANGS[i] + ":" + AUDIO_KEYS[k]);
            }
            Properties tone = load("tone", LANGS[i]);
            check(tone.keySet().equals(toneEn.keySet()), "complete tone/" + LANGS[i]);
            for (Iterator it = tone.keySet().iterator(); it.hasNext(); ) {
                String key = (String) it.next();
                check(tone.getProperty(key).length() > 0, "empty tone/" + LANGS[i] + ":" + key);
            }
        }
        check(
                SettingsTexts.find(SettingsTexts.TONE, "uk_UA", "1001010")
                        .equals(load("tone", "uk").getProperty("1001010")),
                "Ukrainian MMI locale");
        check(SettingsTexts.find(SettingsTexts.TONE, "xx", "1001006").equals("Sound processing"), "English fallback");
        check(SettingsTexts.find(SettingsTexts.TONE, "de", "999") == null, "not a tone text");

        System.out.println(
                "UpmixSettingTest: installer audio profile, usable rows, UpMix mapping, amplifier capabilities, "
                        + LANGS.length
                        + " languages PASS");
    }
}
