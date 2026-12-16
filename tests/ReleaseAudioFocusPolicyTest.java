import com.luka.carplay.core.CarPlayApp;
import com.luka.carplay.core.CarPlayAudioFocusPolicy;

import de.audi.app.terminalmode.IContext;
import de.audi.app.terminalmode.ITerminalLogger;
import de.audi.app.terminalmode.SmartphoneManager;
import de.audi.app.terminalmode.audio.IAudioManager;
import de.audi.app.terminalmode.device.IDeviceManager;
import de.audi.app.terminalmode.device.TMDevice;
import de.audi.app.terminalmode.device.TMDeviceID;
import de.audi.app.terminalmode.dsi.carplay.CarplayDSILifecycleController;
import de.audi.app.terminalmode.statemachine.IStateHandler;
import de.audi.app.terminalmode.statemachine.Resource;
import de.audi.app.terminalmode.statemachine.ResourceOwner;
import de.audi.app.terminalmode.statemachine.TMState;
import de.audi.app.terminalmode.statemachine.commands.ReleaseAudioFocus;
import de.audi.atip.base.IFrameworkAccess;
import de.audi.atip.log.LogChannel;
import de.audi.atip.storage.IStorageAccess;
import de.audi.tghu.command.ICommandList;
import de.esolutions.fw.util.commons.job.DispatcherBase;
import de.esolutions.fw.util.commons.job.Job;

import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/**
 * This fork's ReleaseAudioFocus with luka-dev's CarPlayAudioFocusPolicy: entertainment focus leaving CarPlay (or no
 * device) arms the policy's 5 s clear of the last-source marker before the stock release; Android Auto does not. The
 * marker survives when the MMI shuts down inside those 5 s.
 */
public final class ReleaseAudioFocusPolicyTest {
    private static final LogChannel LOG =
            new LogChannel() {
                public void log(
                        int a,
                        String b,
                        Object c,
                        Object d,
                        Object e,
                        Object f,
                        long g,
                        long h,
                        long i,
                        int j,
                        Throwable k) {}

                public void log(
                        int a,
                        int b,
                        Object c,
                        Object d,
                        Object e,
                        Object f,
                        long g,
                        long h,
                        long i,
                        int j,
                        Throwable k) {}
            };

    interface Call {
        Object run(String method, Object[] args) throws Exception;
    }

    private static <T> T proxy(Class<T> type, Call call) {
        return type.cast(
                Proxy.newProxyInstance(
                        type.getClassLoader(),
                        new Class<?>[] {type},
                        (p, m, a) -> {
                            if (m.getName().equals("toString")) return type.getName();
                            if (m.getName().equals("hashCode")) return System.identityHashCode(p);
                            if (m.getName().equals("equals")) return p == a[0];
                            return call.run(m.getName(), a);
                        }));
    }

    private static int checks;

    private static void check(boolean ok, String msg) {
        if (!ok) throw new AssertionError(msg);
        checks++;
    }

    private static final Map<String, Integer> storage = new HashMap<>();
    private static final List<Runnable> delayed = new ArrayList<>();
    private static final List<Long> delays = new ArrayList<>();
    private static final TMDevice[] active = new TMDevice[1];
    private static final boolean[] focus = new boolean[1];
    private static int released;
    private static int finished;
    private static final String KEY =
            CarPlayAudioFocusPolicy.STORAGE_NAMESPACE + ":" + CarPlayAudioFocusPolicy.KEY_LAST_AUDIO_CARPLAY;

    public static void main(String[] args) throws Exception {
        IStorageAccess store =
                proxy(
                        IStorageAccess.class,
                        (n, a) -> {
                            String key = a[0] + ":" + a[1];
                            if (n.equals("getInt")) return storage.containsKey(key) ? storage.get(key) : a[2];
                            if (n.equals("setInt")) storage.put(key, (Integer) a[2]);
                            return null;
                        });
        IFrameworkAccess fw = proxy(IFrameworkAccess.class, (n, a) -> n.equals("getStorageMgr") ? store : null);
        IAudioManager audio =
                proxy(
                        IAudioManager.class,
                        (n, a) -> {
                            if (n.equals("hasAudioFocus")) return focus[0];
                            if (n.equals("releaseAudioFocus")) released++;
                            return null;
                        });
        IDeviceManager devices = proxy(IDeviceManager.class, (n, a) -> n.equals("getActiveDevice") ? active[0] : null);
        ITerminalLogger logger = proxy(ITerminalLogger.class, (n, a) -> LOG);
        DispatcherBase dispatcher =
                new DispatcherBase(null, null, null, null) {
                    public Job execute(Object job) {
                        ((Runnable) job).run();
                        return null;
                    }

                    public Job execute(Object job, long delay) {
                        delayed.add((Runnable) job);
                        delays.add(delay);
                        return null;
                    }
                };
        TMState media = new TMState();
        IStateHandler handler = proxy(IStateHandler.class, (n, a) -> n.equals("getCurrentState") ? media : null);
        IContext ctx =
                proxy(
                        IContext.class,
                        (n, a) -> {
                            switch (n) {
                                case "get":
                                    return a[0] == IStateHandler.class ? handler : null;
                                case "getLogger":
                                    return logger;
                                case "getAudioManager":
                                    return audio;
                                case "getDeviceManager":
                                    return devices;
                                case "getFramework":
                                    return fw;
                                case "getDispatcher":
                                    return dispatcher;
                                case "getTerminalId":
                                    return 0;
                                default:
                                    return null;
                            }
                        });
        ICommandList list =
                proxy(
                        ICommandList.class,
                        (n, a) -> {
                            if (n.equals("commandFinished")) finished++;
                            return null;
                        });
        TMDevice carplay = new TMDevice(new TMDeviceID("cp", SmartphoneManager.SmartphoneType.CARPLAY));
        TMDevice androidAuto = new TMDevice(new TMDeviceID("aa", SmartphoneManager.SmartphoneType.ANDROIDAUTO2));

        /* CarPlay held entertainment audio: the policy stored the marker. */
        active[0] = carplay;
        CarPlayAudioFocusPolicy.resetForTest();
        CarPlayAudioFocusPolicy.onAudioManagerInit(ctx, audio);
        CarPlayAudioFocusPolicy.onAudioFocusChanged(48, true, audio);
        check(Integer.valueOf(1).equals(storage.get(KEY)), "focus 48 stores the marker");

        /* CarPlay gone (device no longer active), focus still CarPlay's: clear armed, then the stock release. */
        active[0] = carplay;
        focus[0] = true;
        run(ctx, list);
        check(released == 1 && finished == 1, "released once, command finished");
        check(delayed.size() == 1 && delays.get(0) == CarPlayAudioFocusPolicy.DISCONNECT_CLEAR_DELAY_MS, "5 s clear");
        /* The radio taking focus right after the release does not clear the marker by itself. */
        CarPlayAudioFocusPolicy.onAudioFocusChanged(1, false, audio);
        check(Integer.valueOf(1).equals(storage.get(KEY)), "marker kept inside the 5 s");
        delayed.remove(0).run();
        check(Integer.valueOf(0).equals(storage.get(KEY)), "marker cleared after 5 s with the MMI still up");

        /* Ignition off: the MMI shuts down (AudioManager.deinit) before the 5 s are over. */
        CarPlayAudioFocusPolicy.onAudioManagerInit(ctx, audio);
        CarPlayAudioFocusPolicy.onAudioFocusChanged(48, true, audio);
        run(ctx, list);
        CarPlayAudioFocusPolicy.onAudioManagerDeinit();
        delayed.remove(0).run();
        check(Integer.valueOf(1).equals(storage.get(KEY)), "shutdown inside the 5 s keeps CarPlay as the last source");

        /* No device at all: same as CarPlay. */
        CarPlayAudioFocusPolicy.onAudioManagerInit(ctx, audio);
        active[0] = null;
        run(ctx, list);
        check(delayed.size() == 1, "no device arms the clear");
        delayed.clear();
        delays.clear();

        /* Android Auto: stock release only. */
        active[0] = androidAuto;
        int before = released;
        run(ctx, list);
        check(released == before + 1 && delayed.isEmpty(), "Android Auto releases without the policy");

        /* No focus: nothing to release, nothing armed. */
        active[0] = carplay;
        focus[0] = false;
        before = released;
        run(ctx, list);
        check(released == before && delayed.isEmpty(), "no focus, no release");
        check(finished == 5, "every run finishes its command");

        /* A prompt during an audiobook must neither release entertainment focus nor
         * clear the last-source marker when media resumes before the retry. */
        focus[0] = true;
        java.lang.reflect.Method connect =
                TMDevice.class.getDeclaredMethod("setConnectionState", TMDevice.ConnectionState.class);
        connect.setAccessible(true);
        connect.invoke(carplay, TMDevice.ConnectionState.ACTIVE);
        java.lang.reflect.Field owner = CarPlayApp.class.getDeclaredField("owner");
        owner.setAccessible(true);
        owner.setInt(null, CarPlayApp.OWNER_CARPLAY);
        java.lang.reflect.Field connected = CarPlayApp.class.getDeclaredField("active");
        connected.setAccessible(true);
        connected.setBoolean(null, true);
        java.lang.reflect.Field prompt = CarplayDSILifecycleController.class.getDeclaredField("navUntilMs");
        prompt.setAccessible(true);
        prompt.setLong(null, System.currentTimeMillis() + 10000L);
        media.setOwnerForResource(Resource.AUDIO_MEDIA, ResourceOwner.MAINUNIT);
        run(ctx, list);
        check(released == before && delayed.size() == 1 && finished == 6, "prompt defers the release");
        delayed.remove(0).run();
        check(released == before && delayed.size() == 1, "long prompt keeps focus");
        media.setOwnerForResource(Resource.AUDIO_MEDIA, ResourceOwner.DEVICE);
        prompt.setLong(null, 0L);
        delayed.remove(0).run();
        check(released == before && delayed.isEmpty(), "resumed book keeps focus without clearing marker");
        media.setOwnerForResource(Resource.AUDIO_MEDIA, ResourceOwner.MAINUNIT);
        prompt.setLong(null, System.currentTimeMillis() - 1L);
        run(ctx, list);
        check(released == before + 1, "expired prompt cannot retain focus");
        CarPlayAudioFocusPolicy.resetForTest();
        System.out.println(
                "ReleaseAudioFocusPolicyTest: CarPlay / no device / Android Auto release, 5 s marker clear,"
                        + " shutdown keeps CarPlay ("
                        + checks
                        + " checks) PASS");
    }

    private static void run(IContext ctx, ICommandList list) {
        ReleaseAudioFocus cmd = new ReleaseAudioFocus(ctx);
        cmd.setCommandList(list);
        cmd.execute();
    }
}
