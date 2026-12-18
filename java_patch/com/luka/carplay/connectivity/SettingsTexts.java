/* Packaged MMI translations. No changes to Audi's lang_data.zip.
 * Copyright (c) 2026; SPDX-License-Identifier: GPL-3.0-or-later */
package com.luka.carplay.connectivity;

import de.audi.atip.base.IFrameworkAccess;

import java.io.InputStream;
import java.util.Hashtable;
import java.util.Properties;

public final class SettingsTexts {
    /** CarPlay settings (connectivity/) and the Sound menu's processing texts (tone/). */
    public static final String CONNECTIVITY = "connectivity", TONE = "tone";

    private static final Hashtable cache = new Hashtable();

    private SettingsTexts() {}

    public static synchronized String get(String locale, String key) {
        String text = find(CONNECTIVITY, locale, key);
        return text == null ? key : text;
    }

    /** The text in the MMI language, else English, else null. */
    public static synchronized String find(String bundle, String locale, String key) {
        String text = table(bundle, language(locale)).getProperty(key);
        if (text == null) text = table(bundle, "en").getProperty(key);
        return text;
    }

    /** Locale of the HMI language ("en" before the language service starts). */
    public static String hmiLocale(IFrameworkAccess fw) {
        try {
            de.audi.atip.i18n.Language l = fw.getLanguageMgr().getCurrentLanguage("LANG_COMPONENT_HMI");
            if (l != null && l.getLocale() != null) return l.getLocale().toString();
        } catch (Throwable t) {
            /* English before the language service starts */
        }
        return "en";
    }

    static String language(String locale) {
        if (locale == null) return "en";
        locale = locale.replace('-', '_');
        if (locale.startsWith("zh_HK")
                || locale.startsWith("zh_TW")
                || locale.startsWith("zh_MO")
                || locale.startsWith("zh_Hant")) return "zh_HK";
        int end = locale.indexOf('_');
        String language = end < 0 ? locale : locale.substring(0, end);
        if ("no".equals(language)) return "nb";
        // Restrict resource names, also providing an English fallback for other MMI languages.
        String supported = "|en|de|ru|uk|es|fr|it|nl|pl|pt|cs|tr|zh|ar|da|el|fi|hu|ja|ms|nb|ro|sl|sv|";
        return supported.indexOf("|" + language + "|") >= 0 ? language : "en";
    }

    private static Properties table(String bundle, String language) {
        String name = bundle + "/" + language;
        Properties p = (Properties) cache.get(name);
        if (p != null) return p;
        p = new Properties();
        InputStream in = SettingsTexts.class.getResourceAsStream("/com/luka/carplay/" + name + ".properties");
        try {
            if (in != null) p.load(in);
        } catch (java.io.IOException e) {
            /* fall back to English */
        } finally {
            if (in != null)
                try {
                    in.close();
                } catch (java.io.IOException e) {
                }
        }
        cache.put(name, p);
        return p;
    }
}
