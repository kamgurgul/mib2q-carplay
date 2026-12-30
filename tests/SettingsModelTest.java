package com.luka.carplay.connectivity;

import de.audi.atip.base.IFrameworkAccess;
import de.audi.atip.hmi.event.KeyEvent;
import de.audi.atip.hmi.model.ChoiceModel;
import de.audi.atip.hmi.view.Screen;
import de.audi.atip.i18n.ILanguageManager;
import de.audi.atip.i18n.Language;
import de.audi.atip.model.ConnectivityModelBank;
import de.audi.tghu.connectivity.hmi.evohigh.FontFactory;
import de.esolutions.hmi.widgets.audi.base.AbstractWidget;
import de.esolutions.hmi.widgets.audi.base.eal.IWrappedFont;
import de.esolutions.hmi.widgets.audi.evo.ScreenWidgetEVO;
import de.esolutions.hmi.widgets.audi.evo.widgets.ContainerController;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.MenuController;
import de.esolutions.hmi.widgets.audi.evo.widgets.menu.MenuItemController;

import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.util.Arrays;
import java.util.HashSet;
import java.util.Properties;

/** Use Audi's actual model bank; retain stock IDs and register all added controls. */
public final class SettingsModelTest {
    private static void testMenu(Object log) throws Exception {
        Field texts = CarPlaySettingsUi.class.getDeclaredField("TEXT_KEYS");
        texts.setAccessible(true);
        String[] keys = (String[]) texts.get(null);
        Properties english = CarPlaySettingsTest.load("en");
        if (keys.length != english.size() || !english.keySet().equals(new HashSet<String>(Arrays.asList(keys))))
            throw new AssertionError("MMI text IDs differ from packaged settings keys");

        Object languages =
                Proxy.newProxyInstance(
                        SettingsModelTest.class.getClassLoader(),
                        new Class[] {ILanguageManager.class},
                        (proxy, method, args) -> new Language(-1, "en_US", "en", "English", 0, java.util.Locale.US));
        IFrameworkAccess fw =
                (IFrameworkAccess)
                        Proxy.newProxyInstance(
                                SettingsModelTest.class.getClassLoader(),
                                new Class[] {IFrameworkAccess.class},
                                (proxy, method, args) -> {
                                    if (method.getName().equals("getLogChannel")) return log;
                                    if (method.getName().equals("getLanguageMgr")) return languages;
                                    if (method.getReturnType() == int.class) return 1;
                                    if (method.getReturnType() == boolean.class) return false;
                                    return null;
                                });
        AbstractWidget.setFrameworkAccess(fw);
        Field fonts = FontFactory.class.getDeclaredField("fontArrays");
        fonts.setAccessible(true);
        fonts.set(null, new IWrappedFont[7][0]);
        ScreenWidgetEVO screen = new ScreenWidgetEVO(2500140);
        ContainerController main = new ContainerController();
        MenuController menu = new MenuController();
        main.add(menu);
        screen.add(main, 1);
        CarPlaySettingsUi.Factory factory = new CarPlaySettingsUi.Factory(fw);
        Method build = factory.getClass().getDeclaredMethod("buildCarPlaySettingsScreen", Screen.class, int.class);
        build.setAccessible(true);
        build.invoke(factory, screen, 0);
        int position = 0;
        for (CarPlaySettingsUi.Category page : CarPlaySettingsUi.CATEGORIES) {
            if (!page.visible(WirelessSettings.installed(), AudioSettings.INCLUDED)) continue;
            MenuItemController entry = (MenuItemController) menu.getChild(position);
            if (entry.getType() != MenuItemController.TYPE_SUBMENU || entry.getLabelId() != page.title)
                throw new AssertionError("category " + position);
            entry.keyPressed(new KeyEvent(null, KeyEvent.KEY_PRESSED, 17, 0));
            if (menu.getChildrenSize() != page.keys.length) throw new AssertionError("page size " + position);
            for (int i = 0; i < page.keys.length; i++) {
                if (menu.getChild(i) != screen.findViews(2500500 + page.keys[i])[0])
                    throw new AssertionError("unbound setting " + page.keys[i]);
                if (page.keys[i] == CarPlaySettings.AA_DAYNIGHT) {
                    MenuItemController theme = (MenuItemController) menu.getChild(i);
                    String[] labels = {"Night", "Day", "Follow MMI", "Automatic (experimental)"};
                    if (theme.getType() != MenuItemController.TYPE_COMBO_BOX
                            || theme.getTextIds().length != labels.length)
                        throw new AssertionError("Android Auto map theme selector");
                    for (int j = 0; j < labels.length; j++)
                        if (!labels[j].equals(factory.getText(theme.getTextIds()[j])))
                            throw new AssertionError("Android Auto theme label " + j);
                }
            }
            KeyEvent back = new KeyEvent(null, KeyEvent.KEY_PRESSED, KeyEvent.KEY_BACK, 0);
            ((MenuItemController) menu.getChild(page.keys.length - 1)).keyPressed(back);
            if (!back.isConsumed() || menu.getChild(position) != entry) throw new AssertionError("Back " + position);
            position++;
        }
        MenuItemController favorites = (MenuItemController) menu.getChild(position);
        if (favorites.getLabelId() != CarPlaySettingsUi.TEXT_FAV_BUTTONS) throw new AssertionError("favorites entry");
        MenuItemController footer = (MenuItemController) menu.getChild(position + 1);
        if (menu.getChildrenSize() != position + 2
                || footer.isFocusable()
                || !factory.getText(footer.getLabelId())
                        .equals("Version " + CarPlaySettings.onUnit().installedVersion()))
            throw new AssertionError("version footer");
        favorites.keyPressed(new KeyEvent(null, KeyEvent.KEY_PRESSED, 17, 0));
        MenuItemController refresh = (MenuItemController) menu.getChild(0);
        if (refresh.getLabelId() != CarPlaySettingsUi.TEXT_FAV_REFRESH) throw new AssertionError("app picker");
        refresh.keyPressed(new KeyEvent(null, KeyEvent.KEY_PRESSED, KeyEvent.KEY_BACK, 0));
        if (menu.getChild(position) != favorites) throw new AssertionError("Back from app picker");
    }

    public static void main(String[] args) throws Exception {
        java.lang.reflect.Constructor ctor =
                Class.forName("com.luka.carplay.rgd.BAPBridge$SilentLogChannel").getDeclaredConstructor();
        ctor.setAccessible(true);
        final Object log = ctor.newInstance();
        de.audi.atip.hmi.model.AbstractModelBank.initLogging(
                (de.audi.atip.log.LogChannelFactory)
                        java.lang.reflect.Proxy.newProxyInstance(
                                SettingsModelTest.class.getClassLoader(),
                                new Class[] {de.audi.atip.log.LogChannelFactory.class},
                                new java.lang.reflect.InvocationHandler() {
                                    public Object invoke(Object p, java.lang.reflect.Method m, Object[] args) {
                                        return log;
                                    }
                                }));
        ConnectivityModelBank stock = new ConnectivityModelBank();
        ConnectivityModelBank bank = CarPlaySettingsUi.newBank();
        int[] oldIds = stock.getAllModelIds(), ids = bank.getAllModelIds();
        if (ids.length != oldIds.length + CarPlaySettings.COUNT) throw new AssertionError("model count");
        for (int i = 0; i < oldIds.length; i++) {
            if (ids[i] != oldIds[i]) throw new AssertionError("stock model moved");
            if (oldIds[i] >= 2500500 && oldIds[i] < 2500500 + CarPlaySettings.COUNT)
                throw new AssertionError("model ID collision");
        }
        boolean[] seen = new boolean[CarPlaySettings.COUNT];
        for (CarPlaySettingsUi.Category page : CarPlaySettingsUi.CATEGORIES) {
            if (page.keys.length == 0 || !page.visible(true, true)) throw new AssertionError("empty or hidden page");
            for (int key : page.keys) {
                if (seen[key]) throw new AssertionError("duplicate setting " + key);
                seen[key] = true;
                if (page.visible(false, true) == WirelessSettings.isWirelessKey(key)
                        || page.visible(true, false) == AudioSettings.isAudioKey(key))
                    throw new AssertionError("incorrect optional page for " + key);
                CarPlaySettingsUi.labelOffset(key);
            }
        }
        for (int key = 0; key < seen.length; key++) if (!seen[key]) throw new AssertionError("missing setting " + key);
        if (CarPlaySettingsUi.CATEGORIES[0].keys[1] != CarPlaySettings.ALWAYS_DARK)
            throw new AssertionError("dark mode position");
        java.lang.reflect.Field dark = CarPlaySettingsUi.class.getDeclaredField("alwaysDark");
        dark.setAccessible(true);
        for (boolean enabled : new boolean[] {false, true, false}) {
            dark.setBoolean(null, enabled);
            if (!CarPlaySettingsUi.carPlayNightMode(true) || CarPlaySettingsUi.carPlayNightMode(false) != enabled)
                throw new AssertionError("CarPlay day/night override " + enabled);
        }
        for (int key = 0; key < CarPlaySettings.COUNT; key++) {
            ChoiceModel m = (ChoiceModel) bank.getModel(2500500 + key);
            if (m.getValue() != CarPlaySettings.defaultValue(key)) throw new AssertionError("default " + key);
            if (bank.getModel(2500500 + key) != m) throw new AssertionError("model recreated");
        }
        testMenu(log);
        System.out.println(
                "SettingsModelTest: stock IDs preserved, all "
                        + CarPlaySettings.COUNT
                        + " choice models registered, version, categories, favorites and Back PASS");
    }
}
