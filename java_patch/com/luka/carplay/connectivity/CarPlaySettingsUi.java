/* Native Connection Manager settings, adapted from luka-dev/mib2q-carplay-rgi
 * MHI2Q-2026-10-29 (df73e061). Screen/drawer integration Copyright (c) 2026 LuKa
 * (@LuKa_dev). File-backed controls and packaged translations Copyright (c) 2026.
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
package com.luka.carplay.connectivity;

import com.luka.carplay.core.CarPlayApp;
import com.luka.carplay.framework.Log;

import de.audi.atip.base.IFrameworkAccess;
import de.audi.atip.hmi.IDrawerContextConnectivity;
import de.audi.atip.hmi.model.ChoiceModel;
import de.audi.atip.hmi.model.HMIModel;
import de.audi.atip.hmi.model.listener.DefaultChoiceListener;
import de.audi.atip.hmi.view.HMIView;
import de.audi.atip.hmi.view.IDrawerController;
import de.audi.atip.hmi.view.Screen;
import de.audi.atip.model.ConnectivityModelBank;
import de.audi.tghu.connectivity.hmi.evohigh.ConnectivityScreenFactory;
import de.audi.tghu.connectivity.hmi.evohigh.FontFactory;
import de.esolutions.hmi.widgets.audi.base.AbstractScreenWidget;
import de.esolutions.hmi.widgets.audi.base.AbstractWidget;
import de.esolutions.hmi.widgets.audi.base.ScreenMainArea;
import de.esolutions.hmi.widgets.audi.base.StringUtility;
import de.esolutions.hmi.widgets.audi.base.widgets.AbstractWidgetController;
import de.esolutions.hmi.widgets.audi.evo.PropertyObject;
import de.esolutions.hmi.widgets.audi.evo.high.widgets.AbstractRendererHigh;
import de.esolutions.hmi.widgets.audi.evo.high.widgets.CompositeRendererHigh;
import de.esolutions.hmi.widgets.audi.evo.widgets.DrawerController;
import de.esolutions.hmi.widgets.audi.evo.widgets.LabelController;
import de.esolutions.hmi.widgets.audi.evo.widgets.TitleBarWidget;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.InfolineController;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.InfolineTimerController;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.MenuController;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.MenuItemController;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.MultiLineMenuItemController;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.util.List;

public final class CarPlaySettingsUi {
    private static final String TAG = "CarPlaySettings";
    private static final int MODEL_FIRST = 2500500;
    public static final int TEXT_TITLE = 2501500;
    private static final int DRAWER_CM_OPT = 2500001;
    private static final int SCREEN_ABOUT_CARPLAY = 2500140;
    private static final int EVENT_ABOUT_CARPLAY = 2500228;
    private static final int EVENT_WLAN_SETTINGS = 2500073;
    private static final int INTERNAL_ID_OPT_CARPLAY = 2500271;
    private static final int[] SUBMENU_BITMAPS = new int[] {39, 39, 39, 39};
    private static final int[] COMBO_BITMAPS = createComboBitmaps();
    private static final CarPlaySettings settings = CarPlaySettings.onUnit();
    private static final ChoiceModel[] models = new ChoiceModel[CarPlaySettings.COUNT];
    private static final String[] LABELS = {
        "map",
        "layout",
        "guidance",
        "cards",
        "preview",
        "turn",
        "eta",
        "speed",
        "compass",
        "wide",
        "aa_map",
        "aa_daynight",
        "pause",
        "hwdec",
        "fps",
        "wireless",
        "wifi_internet",
        "console_keys",
        "wireless_aa",
        "timing",
        "hold_stock",
        "key_menu",
        "key_nav",
        "key_media",
        "key_tel",
        "key_radio",
        "spatial",
        "upmix",
        "always_dark",
        "center",
        "bass",
        "seat",
        "match",
        "peak"
    };
    /* text offsets: title=0, label/hint pairs=1..30 (keys 0..14), choice labels=31..43, then
     * the label/hint pairs of later keys; labelOffset() finds a key's label by name. */
    private static final String[] TEXT_KEYS = {
        "title",
        "map",
        "map.hint",
        "layout",
        "layout.hint",
        "guidance",
        "guidance.hint",
        "cards",
        "cards.hint",
        "preview",
        "preview.hint",
        "turn",
        "turn.hint",
        "eta",
        "eta.hint",
        "speed",
        "speed.hint",
        "compass",
        "compass.hint",
        "wide",
        "wide.hint",
        "aa_map",
        "aa_map.hint",
        "aa_daynight",
        "aa_daynight.hint",
        "pause",
        "pause.hint",
        "hwdec",
        "hwdec.hint",
        "fps",
        "fps.hint",
        "default",
        "left",
        "top",
        "right",
        "hidden",
        "map_settings",
        "next",
        "follow",
        "off",
        "on",
        "phone",
        "fps30",
        "fps60",
        /* 1.6 wireless CarPlay: appended so every older offset stays put. */
        "wireless",
        "wireless.hint",
        "wifi_internet",
        "wifi_internet.hint",
        "console_keys",
        "console_keys.hint",
        "wireless_aa",
        "wireless_aa.hint",
        "timing",
        "timing.hint",
        "hold_stock",
        "hold_stock.hint",
        "key_menu",
        "key_menu.hint",
        "key_nav",
        "key_nav.hint",
        "key_media",
        "key_media.hint",
        "key_tel",
        "key_tel.hint",
        "key_radio",
        "key_radio.hint",
        "early",
        "medium",
        "late",
        "key_home",
        "key_maps",
        "key_media_app",
        "key_playing",
        "key_phone",
        "fav_buttons",
        "fav_buttons_hint",
        "fav_refresh",
        "fav_refresh_hint",
        "fav_refresh_disabled_hint",
        "fav_switch_phone_hint",
        "fav_apps_header",
        "fav_hold_hint",
        "fav_empty",
        "fav_empty_disconnected_hint",
        "fav_empty_enhanced_hint",
        "fav_empty_refresh_hint",
        /* 1.7 Spatial Audio and UpMix (luka-dev hook/audio), appended: older offsets stay put. */
        "spatial",
        "spatial.hint",
        "spatial.hint_512",
        "upmix",
        "upmix.hint",
        "upmix.hint_512",
        "upmix_normal",
        "upmix_intense",
        "audio_unavailable",
        "always_dark",
        "always_dark.hint",
        "version",
        "category.display",
        "category.guidance",
        "category.wireless",
        "category.keys",
        "category.audio",
        "category.android",
        "category.video",
        "upmix_natural",
        "center",
        "center.hint",
        "bass",
        "bass.hint",
        "seat",
        "seat.hint",
        "match",
        "match.hint",
        "peak",
        "peak.hint",
        "trim_less",
        "trim_flat",
        "trim_more",
        "seat_all",
        "seat_left",
        "seat_right",
        "key_playing_radio",
        "aa_theme_night",
        "aa_theme_day",
        "aa_theme_mmi",
        "aa_theme_auto"
    };
    private static final int[][] CHOICES = {
        null,
        {31, 32, 33, 34},
        null,
        {35, 36},
        {37, 38, 35},
        null,
        null,
        {39, 40, 41},
        {39, 40, 41},
        null,
        null,
        {
            textOffset("aa_theme_night"),
            textOffset("aa_theme_day"),
            textOffset("aa_theme_mmi"),
            textOffset("aa_theme_auto")
        },
        null,
        null,
        {42, 43},
        null,
        null,
        null,
        null,
        {66, 67, 68},
        null,
        {39, 69, 70, 71, 72, 73},
        {39, 69, 70, 71, 72, 73},
        {39, 69, 70, 71, 72, 73},
        {39, 69, 70, 71, 72, 73},
        {39, 69, 70, 71, textOffset("key_playing_radio"), 73},
        null,
        {39, 92, 93, textOffset("upmix_natural")},
        null,
        {textOffset("trim_less"), textOffset("trim_flat"), textOffset("trim_more")},
        {textOffset("trim_less"), textOffset("trim_flat"), textOffset("trim_more")},
        {textOffset("seat_all"), textOffset("seat_left"), textOffset("seat_right")},
        null,
        null
    };
    private static final Object pendingLock = new Object();
    private static final int[] pending = new int[CarPlaySettings.COUNT];
    private static Thread worker;

    static {
        for (int i = 0; i < pending.length; i++) pending[i] = -1;
    }

    private CarPlaySettingsUi() {}

    static final class Category {
        final int title;
        final int[] keys;

        Category(String name, int[] keys) {
            this.title = TEXT_TITLE + textOffset("category." + name);
            this.keys = keys;
        }

        boolean visible(boolean wireless, boolean audio) {
            // Optional features each occupy a whole page.
            if (WirelessSettings.isWirelessKey(keys[0])) return wireless;
            if (AudioSettings.isAudioKey(keys[0])) return audio;
            return true;
        }
    }

    // Display order is independent of the model IDs and the on-disk settings.
    static final Category[] CATEGORIES = {
        new Category(
                "display",
                new int[] {
                    CarPlaySettings.MAP, CarPlaySettings.ALWAYS_DARK, CarPlaySettings.LAYOUT,
                    CarPlaySettings.TURN, CarPlaySettings.ETA, CarPlaySettings.SPEED,
                    CarPlaySettings.COMPASS, CarPlaySettings.WIDE
                }),
        new Category(
                "guidance",
                new int[] {
                    CarPlaySettings.GUIDANCE,
                    CarPlaySettings.CARDS,
                    CarPlaySettings.PREVIEW,
                    CarPlaySettings.PREVIEW_TIMING
                }),
        new Category(
                "wireless",
                new int[] {CarPlaySettings.WIRELESS, CarPlaySettings.WIRELESS_AA, CarPlaySettings.WIFI_INTERNET}),
        new Category(
                "keys",
                new int[] {
                    CarPlaySettings.CONSOLE_KEYS,
                    CarPlaySettings.HOLD_STOCK,
                    CarPlaySettings.MENU,
                    CarPlaySettings.NAV,
                    CarPlaySettings.MEDIA,
                    CarPlaySettings.TEL,
                    CarPlaySettings.RADIO
                }),
        new Category(
                "audio",
                new int[] {
                    CarPlaySettings.SPATIAL,
                    CarPlaySettings.UPMIX,
                    CarPlaySettings.CENTER,
                    CarPlaySettings.BASS,
                    CarPlaySettings.SEAT,
                    CarPlaySettings.MATCH,
                    CarPlaySettings.PEAK
                }),
        new Category("android", new int[] {CarPlaySettings.AA_MAP, CarPlaySettings.AA_DAYNIGHT}),
        new Category("video", new int[] {CarPlaySettings.PAUSE_HIDDEN, CarPlaySettings.HW_DECODER, CarPlaySettings.FPS})
    };

    /** TEXT_KEYS index of a setting's label; its hint follows it. */
    static int labelOffset(int key) {
        return textOffset(LABELS[key]);
    }

    static int textOffset(String name) {
        for (int i = 1; i < TEXT_KEYS.length; i++) if (TEXT_KEYS[i].equals(name)) return i;
        throw new IllegalStateException("no text for " + name);
    }

    /* ---- Wireless CarPlay (luka-dev MHI2Q-2026-12-06): the names upstream's
     * CarPlayBtProfileGuard and TransportDevicePolicy call; state lives in WirelessSettings. */
    public static boolean isWirelessCarPlayEnabled() {
        return WirelessSettings.isWirelessEnabled();
    }

    public static boolean isWirelessAaEnabled() {
        return WirelessSettings.isWirelessAaEnabled();
    }

    /** USB CarPlay is not a setting in this fork: wired CarPlay (and the HW301 dongle) stay on. */
    public static boolean isUsbCarPlayEnabled() {
        return true;
    }

    public static boolean isWifiInternetEnabled() {
        return WirelessSettings.isWifiInternetEnabled();
    }

    public static void setHfpCallActive(boolean active) {
        WirelessSettings.setHfpCallActive(active);
    }

    public static void setPowerStandby(boolean standby) {
        WirelessSettings.setPowerStandby(standby);
    }

    public static boolean isPowerStandby() {
        return WirelessSettings.isPowerStandby();
    }

    /* ---- Spatial Audio / UpMix (luka-dev hook/audio): the names upstream's tone classes
     * (Sound -> Sound effects -> Sound processing) call; state lives in AudioSettings. */
    public static final int LEVEL_OFF = CarPlaySettings.UPMIX_OFF;
    public static final int LEVEL_NORMAL = CarPlaySettings.UPMIX_NORMAL;
    public static final int LEVEL_INTENSE = CarPlaySettings.UPMIX_INTENSE;
    public static final int LEVEL_NATURAL = CarPlaySettings.UPMIX_NATURAL;
    public static final int CHOICE_OFF = 0, CHOICE_NORMAL = 1, CHOICE_INTENSE = 2, CHOICE_NATURAL = 3;

    /** Keep the original three indices stable for the Sound menu and stored files. */
    public static int levelToChoice(int level) {
        if (level == LEVEL_NATURAL) return CHOICE_NATURAL;
        if (level <= LEVEL_OFF) return CHOICE_OFF;
        return level >= LEVEL_INTENSE ? CHOICE_INTENSE : CHOICE_NORMAL;
    }

    public static int choiceToLevel(int choice) {
        if (choice == CHOICE_NATURAL) return LEVEL_NATURAL;
        if (choice <= CHOICE_OFF) return LEVEL_OFF;
        return choice >= CHOICE_INTENSE ? LEVEL_INTENSE : LEVEL_NORMAL;
    }

    public static boolean available() {
        return AudioSettings.available();
    }

    public static int currentLevel() {
        return AudioSettings.currentLevel();
    }

    public static boolean isAmp512() {
        return AudioSettings.isAmp512();
    }

    public static boolean isSpatialEnabled() {
        return AudioSettings.isSpatialEnabled();
    }

    /** UpMix level picked in the tone menu (HMI thread). */
    public static void select(int level) {
        AudioSettings.selectUpmix(level);
    }

    public static int storedSoundProcessing() {
        return AudioSettings.storedSoundProcessing();
    }

    public static void storeSoundProcessing(int on) {
        AudioSettings.storeSoundProcessing(on);
    }

    public static IFrameworkAccess getFramework() {
        return AudioSettings.framework();
    }

    private static volatile boolean alwaysDark = settings.get(CarPlaySettings.ALWAYS_DARK) != 0;

    public static boolean carPlayNightMode(boolean mmiNight) {
        return alwaysDark || mmiNight;
    }

    private static volatile boolean consoleKeysEnabled = settings.get(CarPlaySettings.CONSOLE_KEYS) != 0;
    private static volatile int[] actions = readActions();

    private static int[] readActions() {
        return new int[] {
            settings.get(CarPlaySettings.MENU),
            0,
            settings.get(CarPlaySettings.NAV),
            settings.get(CarPlaySettings.MEDIA),
            settings.get(CarPlaySettings.TEL),
            settings.get(CarPlaySettings.RADIO),
            settings.get(CarPlaySettings.HOLD_STOCK)
        };
    }

    public static int keyAction(int key) {
        return consoleKeysEnabled && key >= 0 && key < 6 ? actions[key] : 0;
    }

    public static boolean isKeyHoldStock() {
        return actions[6] != 0;
    }

    public static boolean isConsoleKeysEnabled() {
        return consoleKeysEnabled;
    }

    public static ConnectivityModelBank newBank() {
        return new Bank();
    }

    public static ConnectivityScreenFactory newFactory(IFrameworkAccess fw) {
        return new Factory(fw);
    }

    static void refresh() {
        for (int i = 0; i < models.length; i++) {
            synchronized (pendingLock) {
                if (models[i] != null && pending[i] < 0) models[i].setValue(settings.get(i));
            }
        }
        actions = readActions();
        consoleKeysEnabled = settings.get(CarPlaySettings.CONSOLE_KEYS) != 0;
    }

    /** Coalesce rapid choices; filesystem/mount/sync work never blocks the HMI thread. */
    static void select(int key, int value) {
        if (!CarPlaySettings.valid(key, value)) return;
        if (AudioSettings.isAudioKey(key)) {
            AudioSettings.onSelected(key, value);
            if (models[key] != null) models[key].setValue(value);
            if (!AudioSettings.persists()) return;
        }
        synchronized (pendingLock) {
            pending[key] = value;
            if (worker == null) {
                Thread t =
                        new Thread(
                                new Runnable() {
                                    public void run() {
                                        applyPending();
                                    }
                                },
                                "carplay-settings");
                t.setDaemon(true);
                t.start();
                worker = t;
            }
        }
    }

    private static void applyPending() {
        for (; ; ) {
            int key = -1, value = -1;
            synchronized (pendingLock) {
                for (int i = 0; i < pending.length; i++)
                    if (pending[i] >= 0) {
                        key = i;
                        value = pending[i];
                        break;
                    }
                if (key < 0) {
                    worker = null;
                    return;
                }
            }
            try {
                // Fixed argv only. GEM uses the same mount before editing these files.
                int rc =
                        execShell(
                                "unset LD_PRELOAD; PATH=/proc/boot:/bin:/usr/bin:/usr/sbin:/sbin;"
                                        + " mount -uw /mnt/app >/dev/null 2>&1");
                if (rc != 0) {
                    Log.w(TAG, "mount -uw /mnt/app failed (rc=" + rc + "); skipping save for " + LABELS[key]);
                    continue;
                }
                settings.set(key, value);
                if (CarPlaySettings.changesMapUrl(key)) settings.requestMapRefresh();
                if (key == CarPlaySettings.GUIDANCE) CarPlayApp.onRouteGuidanceSettingsChanged();
                if (key >= CarPlaySettings.HOLD_STOCK && key <= CarPlaySettings.RADIO) actions = readActions();
                if (key == CarPlaySettings.ALWAYS_DARK) {
                    alwaysDark = value != 0;
                    CarPlayApp.refreshNightMode();
                }
                if (key == CarPlaySettings.PREVIEW || key == CarPlaySettings.PREVIEW_TIMING)
                    com.luka.carplay.rgd.RouteGuidance.onPreviewSettingsChanged();
                if (WirelessSettings.isWirelessKey(key)) WirelessSettings.onSettingsChanged();
                if (key == CarPlaySettings.CONSOLE_KEYS) {
                    consoleKeysEnabled = (value != 0);
                    if (value != 0) com.luka.carplay.input.ConsoleKeyCarPlay.install(CarPlayApp.framework());
                    else com.luka.carplay.input.ConsoleKeyCarPlay.uninstall(CarPlayApp.framework());
                }
                int syncRc = execShell("unset LD_PRELOAD; PATH=/proc/boot:/bin:/usr/bin; sync >/dev/null 2>&1");
                if (syncRc != 0) {
                    Log.w(TAG, "sync returned rc=" + syncRc + " after saving " + LABELS[key]);
                }
                Log.i(TAG, LABELS[key] + "=" + value);
            } catch (Throwable t) {
                Log.w(TAG, "Could not save " + LABELS[key] + ": " + t);
            } finally {
                boolean settled;
                synchronized (pendingLock) {
                    if (pending[key] == value) pending[key] = -1;
                    settled = pending[key] < 0;
                    if (models[key] != null && settled) models[key].setValue(settings.get(key));
                }
                /* A save that failed keeps the old value: the hook follows the file. */
                if (settled && AudioSettings.isAudioKey(key)) AudioSettings.onStored(key, settings.get(key));
            }
        }
    }

    private static int execShell(String command) throws IOException, InterruptedException {
        Process p = Runtime.getRuntime().exec(new String[] {"/bin/sh", "-c", command});
        try {
            return p.waitFor();
        } finally {
            closeQuietly(p.getInputStream());
            closeQuietly(p.getErrorStream());
            closeQuietly(p.getOutputStream());
        }
    }

    private static void closeQuietly(InputStream s) {
        if (s != null) {
            try {
                s.close();
            } catch (IOException ignored) {
            }
        }
    }

    private static void closeQuietly(OutputStream s) {
        if (s != null) {
            try {
                s.close();
            } catch (IOException ignored) {
            }
        }
    }

    private static int[] createComboBitmaps() {
        int[] b = new int[44];
        for (int i = 0; i < 42; i++) b[i] = 127;
        b[42] = 129;
        b[43] = 332;
        return b;
    }

    static final class Bank extends ConnectivityModelBank {
        Bank() {
            int need = MODEL_FIRST % 100000 + CarPlaySettings.COUNT;
            if (models.length < need) {
                HMIModel[] grown = new HMIModel[need];
                System.arraycopy(models, 0, grown, 0, models.length);
                models = grown;
            }
            int n = modelIDs.length;
            int[] ids = new int[n + CarPlaySettings.COUNT];
            System.arraycopy(modelIDs, 0, ids, 0, n);
            for (int k = 0; k < CarPlaySettings.COUNT; k++) ids[n + k] = MODEL_FIRST + k;
            modelIDs = ids;
        }

        protected synchronized void createModel(int index) {
            final int key = index - MODEL_FIRST % 100000;
            if (key < 0 || key >= CarPlaySettings.COUNT) {
                super.createModel(index);
                return;
            }
            if (models[index] != null) return;
            final ChoiceModel m = new ChoiceModel(MODEL_FIRST + key);
            m.setValue(settings.get(key));
            m.setChoiceListener(
                    new DefaultChoiceListener() {
                        public void itemSelected(int id, int value, int unused, int terminal) {
                            if (!CarPlaySettings.valid(key, value)) return;
                            try {
                                m.setValue(value);
                                select(key, value);
                            } catch (Throwable t) {
                                Log.w(TAG, "Selection failed: " + t);
                                m.setValue(settings.get(key));
                            }
                        }
                    });
            models[index] = m;
            CarPlaySettingsUi.models[key] = m;
        }
    }

    public static final int TEXT_FAV_BUTTONS = TEXT_TITLE + 74;
    public static final int TEXT_FAV_BUTTONS_HINT = TEXT_TITLE + 75;
    public static final int TEXT_FAV_REFRESH = TEXT_TITLE + 76;
    public static final int TEXT_FAV_REFRESH_HINT = TEXT_TITLE + 77;
    public static final int TEXT_FAV_REFRESH_DISABLED_HINT = TEXT_TITLE + 78;
    public static final int TEXT_FAV_SWITCH_PHONE_HINT = TEXT_TITLE + 79;
    public static final int TEXT_FAV_APPS_HEADER = TEXT_TITLE + 80;
    public static final int TEXT_FAV_HOLD_HINT = TEXT_TITLE + 81;
    public static final int TEXT_FAV_EMPTY = TEXT_TITLE + 82;
    public static final int TEXT_FAV_EMPTY_DISCONNECTED_HINT = TEXT_TITLE + 83;
    public static final int TEXT_FAV_EMPTY_ENHANCED_HINT = TEXT_TITLE + 84;
    public static final int TEXT_FAV_EMPTY_REFRESH_HINT = TEXT_TITLE + 85;

    static void updateScreenTitle(AbstractScreenWidget screen, int titleTextId) {
        if (screen == null) return;
        TitleBarWidget titleBar = findTitleBar(screen);
        if (titleBar == null) return;
        if (applyTitleText(titleBar, titleBar.getTitleWidgets(), titleTextId, false)) return;
        if (applyTitleText(titleBar, titleBar.getBreadcrumbWidgets(), titleTextId, true)) return;
        for (int j = 0; j < titleBar.getChildrenSize(); j++) {
            AbstractWidget w = titleBar.getChild(j);
            if (setLabelTextId(titleBar, w, titleTextId, false)) return;
        }
    }

    public static int getScreenBreadcrumbTextId(AbstractScreenWidget screen) {
        if (screen == null) return -1;
        TitleBarWidget titleBar = findTitleBar(screen);
        if (titleBar == null) return -1;
        List crumbs = titleBar.getBreadcrumbWidgets();
        if (crumbs == null) return -1;
        for (int i = 0; i < crumbs.size(); i++) {
            Object w = crumbs.get(i);
            if (w instanceof LabelController) {
                int[] ids = ((LabelController) w).getTextIds();
                if (ids != null && ids.length > 0) return ids[0];
            }
        }
        return -1;
    }

    public static int getScreenTitleTextId(AbstractScreenWidget screen) {
        if (screen == null) return -1;
        TitleBarWidget titleBar = findTitleBar(screen);
        if (titleBar == null) return -1;
        List titles = titleBar.getTitleWidgets();
        if (titles == null) return -1;
        for (int i = 0; i < titles.size(); i++) {
            Object w = titles.get(i);
            if (w instanceof LabelController) {
                int[] ids = ((LabelController) w).getTextIds();
                if (ids != null && ids.length > 0) return ids[0];
            }
        }
        return -1;
    }

    /** Copies of the textId arrays of every breadcrumb label (multi-slot ChoiceModel and Media/Radio crumbs). */
    public static int[][] getScreenBreadcrumbTextIds(AbstractScreenWidget screen) {
        if (screen == null) return null;
        TitleBarWidget titleBar = findTitleBar(screen);
        if (titleBar == null) return null;
        List crumbs = titleBar.getBreadcrumbWidgets();
        if (crumbs == null || crumbs.isEmpty()) return null;
        int[][] saved = new int[crumbs.size()][];
        for (int i = 0; i < crumbs.size(); i++) {
            Object w = crumbs.get(i);
            if (w instanceof LabelController) {
                int[] ids = ((LabelController) w).getTextIds();
                if (ids != null) {
                    int[] copy = new int[ids.length];
                    System.arraycopy(ids, 0, copy, 0, ids.length);
                    saved[i] = copy;
                }
            }
        }
        return saved;
    }

    public static void restoreScreenTitleAndBreadcrumbs(
            AbstractScreenWidget screen, int titleTextId, int[][] savedBreadcrumbs) {
        if (screen == null) return;
        TitleBarWidget titleBar = findTitleBar(screen);
        if (titleBar == null) return;
        if (savedBreadcrumbs != null) {
            List crumbs = titleBar.getBreadcrumbWidgets();
            if (crumbs != null) {
                int count = Math.min(crumbs.size(), savedBreadcrumbs.length);
                for (int i = 0; i < count; i++) {
                    if (savedBreadcrumbs[i] != null) {
                        int[] copy = new int[savedBreadcrumbs[i].length];
                        System.arraycopy(savedBreadcrumbs[i], 0, copy, 0, copy.length);
                        setLabelTextIds(titleBar, (AbstractWidget) crumbs.get(i), copy);
                    }
                }
            }
        }
        if (applyTitleText(titleBar, titleBar.getTitleWidgets(), titleTextId, false)) return;
        for (int j = 0; j < titleBar.getChildrenSize(); j++) {
            AbstractWidget w = titleBar.getChild(j);
            if (setLabelTextId(titleBar, w, titleTextId, false)) return;
        }
    }

    /**
     * Capture full textId arrays for EVERY breadcrumb LabelController (multi-slot ChoiceModel + secondary Media/Radio
     * crumbs).
     */
    public static void updateScreenTitleAndBreadcrumb(
            AbstractScreenWidget screen, int titleTextId, int breadcrumbTextId) {
        if (screen == null) return;
        TitleBarWidget titleBar = findTitleBar(screen);
        if (titleBar == null) return;
        if (breadcrumbTextId > 0) {
            /* Update ALL breadcrumb labels and preserve multi-slot ChoiceModel array lengths. */
            applyTitleText(titleBar, titleBar.getBreadcrumbWidgets(), breadcrumbTextId, true);
        }
        if (applyTitleText(titleBar, titleBar.getTitleWidgets(), titleTextId, false)) return;
        for (int j = 0; j < titleBar.getChildrenSize(); j++) {
            AbstractWidget w = titleBar.getChild(j);
            if (setLabelTextId(titleBar, w, titleTextId, false)) return;
        }
    }

    private static TitleBarWidget findTitleBar(AbstractScreenWidget screen) {
        ScreenMainArea area = screen.getTitleArea();
        AbstractWidgetController titleArea = area != null ? area.getScreenAreaWidget() : null;
        if (titleArea != null && titleArea.getChildrenSize() > 0 && titleArea.getChild(0) instanceof TitleBarWidget) {
            return (TitleBarWidget) titleArea.getChild(0);
        }
        for (int i = 0; i < screen.getChildrenSize(); i++) {
            AbstractWidget child = screen.getChild(i);
            if (child instanceof TitleBarWidget) {
                return (TitleBarWidget) child;
            }
            if (child instanceof AbstractWidgetController) {
                AbstractWidgetController ctrl = (AbstractWidgetController) child;
                if (ctrl.getChildrenSize() > 0 && ctrl.getChild(0) instanceof TitleBarWidget) {
                    return (TitleBarWidget) ctrl.getChild(0);
                }
            }
        }
        return null;
    }

    private static boolean applyTitleText(TitleBarWidget titleBar, List widgets, int titleTextId, boolean updateAll) {
        if (widgets == null) return false;
        boolean updated = false;
        for (int i = 0; i < widgets.size(); i++) {
            if (setLabelTextId(titleBar, (AbstractWidget) widgets.get(i), titleTextId, updateAll)) {
                updated = true;
                if (!updateAll) return true;
            }
        }
        return updated;
    }

    private static boolean setLabelTextId(
            TitleBarWidget titleBar, AbstractWidget w, int titleTextId, boolean preserveSlots) {
        if (!(w instanceof LabelController)) return false;
        LabelController lbl = (LabelController) w;
        int len = 1;
        if (preserveSlots) {
            int[] cur = lbl.getTextIds();
            if (cur != null && cur.length > 1) len = cur.length;
        }
        int[] next = new int[len];
        for (int i = 0; i < len; i++) next[i] = titleTextId;
        return setLabelTextIds(titleBar, lbl, next);
    }

    private static boolean setLabelTextIds(TitleBarWidget titleBar, AbstractWidget w, int[] ids) {
        if (!(w instanceof LabelController) || ids == null) return false;
        LabelController lbl = (LabelController) w;
        lbl.setTextIds(ids);
        if (lbl.isConnected()) {
            lbl.updateContent();
            titleBar.invalidateChildrenBounds();
        }
        return true;
    }

    static final class Factory extends ConnectivityScreenFactory {
        private final String version = settings.installedVersion();

        Factory(IFrameworkAccess fw) {
            super(fw);
        }

        public IDrawerController[] getOptionDrawers(int terminal) {
            IDrawerController[] drawers = super.getOptionDrawers(terminal);
            if (drawers != null) {
                for (int i = 0; i < drawers.length; i++) {
                    if (drawers[i] instanceof DrawerController
                            && ((DrawerController) drawers[i]).getID() == DRAWER_CM_OPT) {
                        try {
                            patchOptionDrawer((DrawerController) drawers[i], terminal);
                        } catch (Throwable t) {
                            Log.w(TAG, "Drawer: " + t);
                        }
                    }
                }
            }
            return drawers;
        }

        protected Screen createScreen(int id, int terminal) {
            Screen s = super.createScreen(id, terminal);
            if (id == SCREEN_ABOUT_CARPLAY) {
                try {
                    buildCarPlaySettingsScreen(s, terminal);
                } catch (Throwable t) {
                    Log.w(TAG, "Screen: " + t);
                }
            }
            return s;
        }

        public Screen getScreen(int id, int terminal) {
            if (id == SCREEN_ABOUT_CARPLAY) refresh();
            return super.getScreen(id, terminal);
        }

        public String getText(int id) {
            String dynamic = AppLinksSettingsMenu.getDynamicText(id);
            if (dynamic != null) return dynamic;
            if (id >= TEXT_TITLE && id < TEXT_TITLE + TEXT_KEYS.length) {
                String language = "en";
                try {
                    de.audi.atip.i18n.Language l =
                            getFramework().getLanguageMgr().getCurrentLanguage("LANG_COMPONENT_HMI");
                    if (l != null && l.getLocale() != null) language = l.getLocale().toString();
                } catch (Throwable t) {
                    /* English before language service starts */
                }
                String key = TEXT_KEYS[id - TEXT_TITLE];
                String label = SettingsTexts.get(language, key);
                return "version".equals(key) ? label + " " + version : label;
            }
            return super.getText(id);
        }

        public int getTextStatus(int id) {
            if (AppLinksSettingsMenu.hasDynamicText(id)) return 8;
            return id >= TEXT_TITLE && id < TEXT_TITLE + TEXT_KEYS.length ? 8 : super.getTextStatus(id);
        }

        public String getAltText(int id) {
            if (AppLinksSettingsMenu.hasDynamicText(id) || (id >= TEXT_TITLE && id < TEXT_TITLE + TEXT_KEYS.length))
                return getText(id);
            return super.getAltText(id);
        }

        public int getAltTextStatus(int id) {
            if (AppLinksSettingsMenu.hasDynamicText(id) || (id >= TEXT_TITLE && id < TEXT_TITLE + TEXT_KEYS.length))
                return 8;
            return super.getAltTextStatus(id);
        }

        private void patchOptionDrawer(DrawerController drawer, int terminal) {
            Object main = drawer.getDrawerMain();
            if (!(main instanceof AbstractWidgetController)) return;
            AbstractWidgetController mainCtrl = (AbstractWidgetController) main;
            if (mainCtrl.getChildrenSize() == 0) return;
            AbstractWidget first = mainCtrl.getChild(0);
            if (!(first instanceof MenuController)) return;
            MenuController menu = (MenuController) first;

            MenuItemController oldCarPlayItem = null;
            MenuItemController refSubmenuItem = null;
            List children = menu.getChildren();
            for (int i = 0; i < children.size(); i++) {
                Object child = children.get(i);
                if (child instanceof MenuItemController) {
                    MenuItemController mi = (MenuItemController) child;
                    if (mi.getEvent() == EVENT_ABOUT_CARPLAY) {
                        oldCarPlayItem = mi;
                    } else if (mi.getEvent() == EVENT_WLAN_SETTINGS) {
                        refSubmenuItem = mi;
                    }
                }
            }

            MenuItemController item = new MenuItemController();
            CompositeRendererHigh r = new CompositeRendererHigh(item);
            item.setRenderer(r);
            item.setBitmaps(
                    refSubmenuItem != null && refSubmenuItem.getBitmapIndices() != null
                            ? refSubmenuItem.getBitmapIndices()
                            : SUBMENU_BITMAPS);
            r.setFonts(
                    refSubmenuItem != null
                                    && refSubmenuItem.getRenderer() instanceof AbstractRendererHigh
                                    && ((AbstractRendererHigh) refSubmenuItem.getRenderer()).getFonts() != null
                            ? ((AbstractRendererHigh) refSubmenuItem.getRenderer()).getFonts()
                            : FontFactory.getFonts(0, terminal, this.getFramework()));
            item.setEvent(EVENT_ABOUT_CARPLAY);
            item.setLabelId(TEXT_TITLE);
            item.setGlassplateInsetsBottom(6);
            item.setGlassplateInsetsTop(7);
            item.setInternalID(INTERNAL_ID_OPT_CARPLAY);
            item.setType(MenuItemController.TYPE_SUBMENU);
            item.setWidgetID(1);

            if (refSubmenuItem != null) {
                int idx = menu.getChildren().indexOf(refSubmenuItem);
                menu.addWithPosition(item, idx + 1);
            } else {
                menu.add(item);
            }
            if (oldCarPlayItem != null) {
                menu.remove(oldCarPlayItem);
            }

            PropertyObject[] props = drawer.getPropertyObjects();
            if (props != null) {
                PropertyObject newProp =
                        new PropertyObject(
                                item,
                                1,
                                -2,
                                -2,
                                new int[] {IDrawerContextConnectivity.CONTEXT_CONNECTIVITY_CONNECTIVITY},
                                null,
                                null,
                                null,
                                null);
                boolean replaced = false;
                PropertyObject[] updated = new PropertyObject[props.length];
                for (int i = 0; i < props.length; i++) {
                    if (oldCarPlayItem != null && props[i] != null && props[i].getWidget() == oldCarPlayItem) {
                        updated[i] = newProp;
                        replaced = true;
                    } else {
                        updated[i] = props[i];
                    }
                }
                if (!replaced) {
                    PropertyObject[] grown = new PropertyObject[props.length + 1];
                    System.arraycopy(updated, 0, grown, 0, updated.length);
                    grown[grown.length - 1] = newProp;
                    updated = grown;
                }
                drawer.setPropertyObjects(updated);
            }
        }

        private MenuItemController createSetting(AppLinksSettingsMenu nav, int terminal, int key) {
            int label = TEXT_TITLE + labelOffset(key);
            boolean audio = AudioSettings.isAudioKey(key);
            int hint =
                    label
                            + ((key == CarPlaySettings.SPATIAL || key == CarPlaySettings.UPMIX)
                                            && AudioSettings.isAmp512()
                                    ? 2
                                    : 1);
            /* Only the 5.1.2 Spatial Audio checkbox carries the Dolby badge. */
            MenuItemController item = nav.createSettingItem(key == CarPlaySettings.SPATIAL && AudioSettings.isAmp512());
            CompositeRendererHigh r = new CompositeRendererHigh(item);
            item.setRenderer(r);
            item.setModelID(MODEL_FIRST + key);
            item.setLabelId(label);
            item.setInfolineTextIdEnabled(hint);
            item.setHasInfolineDisclaimer(false);
            item.setGlassplateInsetsBottom(6);
            item.setGlassplateInsetsTop(7);
            item.setInternalID(key >= CarPlaySettings.CENTER ? 2509980 + key - CarPlaySettings.CENTER : 2509910 + key);
            item.setWidgetID(1);
            if (CHOICES[key] == null) {
                r.setFonts(FontFactory.getFonts(0, terminal, getFramework()));
                item.setMapping(new int[][] {{0}, {1}});
                item.setType(MenuItemController.TYPE_CHECKBOX);
            } else {
                r.setFonts(FontFactory.getFonts(3, terminal, getFramework()));
                item.setBitmaps(COMBO_BITMAPS);
                int[] texts = new int[CHOICES[key].length];
                for (int i = 0; i < texts.length; i++) texts[i] = TEXT_TITLE + CHOICES[key][i];
                item.setTextIds(texts);
                item.setType(MenuItemController.TYPE_COMBO_BOX);
            }
            if (audio) {
                item.setInfolineTextIdsDisabled(
                        new int[] {
                            audio
                                            && key >= CarPlaySettings.CENTER
                                            && key <= CarPlaySettings.SEAT
                                            && AudioSettings.available()
                                    ? hint
                                    : TEXT_TITLE + textOffset("audio_unavailable")
                        });
                AudioSettings.registerRow(key, item);
            }
            return item;
        }

        private void buildCarPlaySettingsScreen(Screen s, int terminal) {
            AbstractScreenWidget screen = (AbstractScreenWidget) s;
            updateScreenTitle(screen, TEXT_TITLE);

            Object mainArea = screen.getMainArea();
            if (!(mainArea instanceof AbstractWidgetController)) return;
            AbstractWidgetController mainCtrl = (AbstractWidgetController) mainArea;
            MenuController menu = null;
            for (int i = 0; i < mainCtrl.getChildrenSize(); i++) {
                if (mainCtrl.getChild(i) instanceof MenuController) {
                    menu = (MenuController) mainCtrl.getChild(i);
                    break;
                }
            }
            if (menu == null) return;

            // Remove stock static "About CarPlay" multiline text item
            List children = menu.getChildren();
            for (int i = children.size() - 1; i >= 0; i--) {
                Object c = children.get(i);
                if (c instanceof MultiLineMenuItemController || c instanceof MenuItemController) {
                    menu.remove((AbstractWidget) c);
                }
            }

            InfolineTimerController timer = menu.getInfolineTimer();
            if (timer != null) {
                timer.setStartTimerAutomatically(true);
            }
            InfolineController infoline = menu.getInfoline();
            if (infoline != null && infoline.getInfolineRenderer() != null) {
                infoline.getInfolineRenderer().setAutoWrap(StringUtility.WRAP_MODE_STANDARD);
            }

            boolean wireless = WirelessSettings.installed();
            AppLinksSettingsMenu nav = new AppLinksSettingsMenu(getFramework(), screen, menu, terminal);
            int position = 0;
            for (int i = 0; i < CATEGORIES.length; i++) {
                Category category = CATEGORIES[i];
                if (!category.visible(wireless, AudioSettings.INCLUDED)) continue;
                MenuItemController[] rows = new MenuItemController[category.keys.length];
                for (int j = 0; j < rows.length; j++) {
                    int key = category.keys[j];
                    rows[j] = createSetting(nav, terminal, key);
                    registerScreenView(screen, MODEL_FIRST + key, rows[j]);
                }
                menu.addWithPosition(nav.createMainEntryItem(category.title, -1, 2509940 + i, rows), position++);
            }
            menu.addWithPosition(
                    nav.createMainEntryItem(TEXT_FAV_BUTTONS, TEXT_FAV_BUTTONS_HINT, 2509950, null), position++);
            menu.addWithPosition(nav.createSectionHeader(TEXT_TITLE + textOffset("version"), 2509939, false), position);
        }

        private static void registerScreenView(AbstractScreenWidget screen, int modelId, HMIView item) {
            int[] ids = screen.getViewIDs();
            if (ids == null) ids = new int[0];
            HMIView[][] views = new HMIView[ids.length + 1][];
            int[] nids = new int[ids.length + 1];
            int o = 0;
            boolean placed = false;
            for (int k = 0; k < ids.length; k++) {
                if (!placed && ids[k] > modelId) {
                    nids[o] = modelId;
                    views[o++] = new HMIView[] {item};
                    placed = true;
                }
                nids[o] = ids[k];
                views[o++] = screen.findViews(ids[k]);
            }
            if (!placed) {
                nids[o] = modelId;
                views[o] = new HMIView[] {item};
            }
            screen.setViews(nids, views);
        }
    }
}
