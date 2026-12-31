package com.luka.carplay.bus;

import com.luka.carplay.framework.Log;

import java.io.ByteArrayInputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.lang.reflect.Field;
import java.lang.reflect.Method;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;

/** Actual bus on ephemeral localhost ports plus deterministic delayed old reads. */
public final class CarplayBusTransportTest {
    private static void check(boolean value, String why) {
        if (!value) throw new AssertionError(why);
    }

    private static Field field(String name) throws Exception {
        Field f = CarplayBus.class.getDeclaredField(name);
        f.setAccessible(true);
        return f;
    }

    private static Object get(CarplayBus bus, String name) throws Exception {
        return field(name).get(bus);
    }

    private static void set(CarplayBus bus, String name, Object value) throws Exception {
        field(name).set(bus, value);
    }

    private static Object call(CarplayBus bus, String name, Class[] types, Object[] args) throws Exception {
        Method m = CarplayBus.class.getDeclaredMethod(name, types);
        m.setAccessible(true);
        return m.invoke(bus, args);
    }

    private static void await(CountDownLatch latch, String why) throws Exception {
        check(latch.await(3, TimeUnit.SECONDS), why);
    }

    private static int port(CarplayBus bus) throws Exception {
        long end = System.nanoTime() + TimeUnit.SECONDS.toNanos(3);
        while (System.nanoTime() < end) {
            synchronized (get(bus, "lock")) {
                ServerSocket s = (ServerSocket) get(bus, "serverSocket");
                if (s != null) return s.getLocalPort();
            }
            Thread.sleep(1);
        }
        throw new AssertionError("server did not start");
    }

    private static byte[] packet(byte value) throws Exception {
        ByteArrayOutputStream bytes = new ByteArrayOutputStream();
        DataOutputStream out = new DataOutputStream(bytes);
        out.writeInt(CarplayBus.MAGIC);
        out.writeInt(1);
        out.writeShort(CarplayBus.EVT_RGD_UPDATE);
        out.writeByte(0);
        out.writeByte(0);
        out.writeInt(1);
        out.writeByte(value);
        return bytes.toByteArray();
    }

    private static void malformedLists() throws Exception {
        byte[] text = "lane_directions:s:bad,2,,2147483648,-3,\n".getBytes("UTF-8");
        int[] values = CarplayBus.parseText(text, text.length).intList("lane_directions");
        int[] expected = {0, 2, 0, 0, -3, 0};
        check(java.util.Arrays.equals(values, expected), "malformed list must retain item positions");
        check(CarplayBus.parseText(text, text.length + 1).size() == 0, "invalid text length");
    }

    private static void realWireAndRestart() throws Exception {
        final CarplayBus bus = new CarplayBus(0);
        for (int cycle = 0; cycle < 30; ++cycle) {
            final CountDownLatch got = new CountDownLatch(1);
            bus.on(
                    CarplayBus.EVT_RGD_UPDATE,
                    new CarplayBus.Listener() {
                        public void onFrame(int type, int flags, byte[] bytes, int len) {
                            if (len == 1 && bytes[0] == 7) got.countDown();
                        }
                    });
            bus.start();
            Socket peer = new Socket("127.0.0.1", port(bus));
            peer.setSoTimeout(3000);
            byte[] p = packet((byte) 7);
            for (int i = 0; i < p.length; ++i) peer.getOutputStream().write(p, i, 1);
            await(got, "fragmented frame after restart");
            check(!bus.send(0xffff, 0, null, 0), "out-of-range type");
            check(!bus.send(CarplayBus.CMD_ALT_ZONE, 0, new byte[1], 2), "out-of-range payload");
            check(bus.sendBinary(CarplayBus.CMD_ALT_ZOOM, new byte[] {3}), "send after restart");
            DataInputStream in = new DataInputStream(peer.getInputStream());
            check(in.readInt() == CarplayBus.MAGIC, "outbound magic");
            in.readInt();
            check(in.readUnsignedShort() == CarplayBus.CMD_ALT_ZOOM, "outbound type");
            check(in.readUnsignedByte() == CarplayBus.FLAG_BINARY, "outbound flags");
            in.readByte();
            check(in.readInt() == 1 && in.readByte() == 3, "outbound body");
            Thread io = (Thread) get(bus, "ioThread"),
                    reader = (Thread) get(bus, "readerThread"),
                    writer = (Thread) get(bus, "writerThread");
            bus.stop();
            peer.close();
            check(!io.isAlive() && !reader.isAlive() && !writer.isAlive(), "old workers still alive");
            check(get(bus, "serverSocket") == null && !bus.isConnected(), "stop leaked socket");
        }
        /* A delayed bind completion for a stopped run cannot publish a listener. */
        int stopped = ((Integer) get(bus, "lifecycleGeneration")).intValue();
        check(
                Boolean.FALSE.equals(
                        call(
                                bus,
                                "openServerSocket",
                                new Class[] {Integer.TYPE},
                                new Object[] {Integer.valueOf(stopped - 1)})),
                "stale bind accepted");
        check(get(bus, "serverSocket") == null, "stale bind leaked server");
    }

    private static final class DelayedRead extends ByteArrayInputStream {
        final CountDownLatch ready = new CountDownLatch(1), release = new CountDownLatch(1);

        DelayedRead(byte[] bytes) {
            super(bytes);
        }

        public synchronized int read(byte[] bytes, int off, int len) {
            int n = super.read(bytes, off, len);
            if (available() == 0 && n > 0) {
                ready.countDown();
                try {
                    if (!release.await(3, TimeUnit.SECONDS)) throw new AssertionError("release old read");
                } catch (InterruptedException e) {
                    throw new AssertionError(e);
                }
            }
            return n;
        }
    }

    private static void delayedOldRead() throws Exception {
        final CarplayBus bus = new CarplayBus(0);
        final DelayedRead old = new DelayedRead(packet((byte) 1));
        final CountDownLatch fresh = new CountDownLatch(1);
        final int[] oldCalls = {0};
        final Socket oldSocket = new Socket(), newSocket = new Socket();
        bus.on(
                CarplayBus.EVT_RGD_UPDATE,
                new CarplayBus.Listener() {
                    public void onFrame(int type, int flags, byte[] bytes, int len) {
                        if (bytes[0] == 1) oldCalls[0]++;
                        if (bytes[0] == 2) fresh.countDown();
                    }
                });
        set(bus, "running", Boolean.TRUE);
        set(bus, "lifecycleGeneration", Integer.valueOf(1));
        set(bus, "sock", oldSocket);
        set(bus, "in", old);
        final Throwable[] failure = {null};
        Thread reader =
                new Thread(
                        new Runnable() {
                            public void run() {
                                try {
                                    call(
                                            bus,
                                            "readerLoop",
                                            new Class[] {Integer.TYPE},
                                            new Object[] {Integer.valueOf(1)});
                                } catch (Throwable t) {
                                    failure[0] = t;
                                }
                            }
                        });
        set(bus, "readerThread", reader);
        reader.start();
        await(old.ready, "old read never paused");
        synchronized (get(bus, "lock")) {
            set(bus, "sock", newSocket);
            set(bus, "in", new ByteArrayInputStream(packet((byte) 2)));
        }
        old.release.countDown();
        await(fresh, "new connection not read");
        bus.stop();
        oldSocket.close();
        check(!reader.isAlive() && failure[0] == null, "reader failure");
        check(oldCalls[0] == 0, "preempted old frame dispatched");
    }

    /* Cold boot: the hook's sticky state arrives before a late module listens. */
    private static void lateListenerGetsSticky() throws Exception {
        final CarplayBus bus = new CarplayBus(0);
        Socket s = new Socket();
        set(bus, "running", Boolean.TRUE);
        set(bus, "lifecycleGeneration", Integer.valueOf(1));
        set(bus, "sock", s);
        Class[] t = {Integer.TYPE, Socket.class, Integer.TYPE, Integer.TYPE, byte[].class, Integer.TYPE};
        call(
                bus,
                "dispatch",
                t,
                new Object[] {
                    Integer.valueOf(1),
                    s,
                    Integer.valueOf(CarplayBus.EVT_RGD_UPDATE),
                    Integer.valueOf(CarplayBus.FLAG_STICKY),
                    new byte[] {5},
                    Integer.valueOf(1)
                });
        call(
                bus,
                "dispatch",
                t,
                new Object[] {
                    Integer.valueOf(1),
                    s,
                    Integer.valueOf(CarplayBus.EVT_SYNC_BEGIN),
                    Integer.valueOf(0),
                    new byte[] {6},
                    Integer.valueOf(1)
                });
        final int[] got = {-1, -1};
        bus.on(
                CarplayBus.EVT_RGD_UPDATE,
                new CarplayBus.Listener() {
                    public void onFrame(int type, int flags, byte[] bytes, int len) {
                        got[0] = bytes[0];
                    }
                });
        bus.on(
                CarplayBus.EVT_SYNC_BEGIN,
                new CarplayBus.Listener() {
                    public void onFrame(int type, int flags, byte[] bytes, int len) {
                        got[1] = bytes[0];
                    }
                });
        long end = System.currentTimeMillis() + 3000;
        while (got[0] != 5 && System.currentTimeMillis() < end) Thread.sleep(1);
        check(got[0] == 5, "late listener missed the held sticky frame");
        check(got[1] == -1, "non-sticky frame must not be held");
        /* A held frame never outlives its connection. */
        bus.off(CarplayBus.EVT_RGD_UPDATE);
        call(
                bus,
                "dispatch",
                t,
                new Object[] {
                    Integer.valueOf(1),
                    s,
                    Integer.valueOf(CarplayBus.EVT_RGD_UPDATE),
                    Integer.valueOf(CarplayBus.FLAG_STICKY),
                    new byte[] {7},
                    Integer.valueOf(1)
                });
        synchronized (get(bus, "lock")) {
            call(bus, "detachConnectionLocked", new Class[] {String.class}, new Object[] {"test"});
        }
        got[0] = -1;
        bus.on(
                CarplayBus.EVT_RGD_UPDATE,
                new CarplayBus.Listener() {
                    public void onFrame(int type, int flags, byte[] bytes, int len) {
                        got[0] = bytes[0];
                    }
                });
        Thread.sleep(100);
        check(got[0] == -1, "held frame survived its connection");
        /* Locally injected sticky frames (Android Auto) survive a hook socket disconnect. */
        bus.off(CarplayBus.EVT_RGD_UPDATE);
        check(
                !bus.injectLocal(CarplayBus.EVT_RGD_UPDATE, CarplayBus.FLAG_STICKY, new byte[] {8}),
                "local sticky with no listener returned consumed");
        synchronized (get(bus, "lock")) {
            call(bus, "detachConnectionLocked", new Class[] {String.class}, new Object[] {"test-local"});
        }
        got[0] = -1;
        bus.on(
                CarplayBus.EVT_RGD_UPDATE,
                new CarplayBus.Listener() {
                    public void onFrame(int type, int flags, byte[] bytes, int len) {
                        got[0] = bytes[0];
                    }
                });
        end = System.currentTimeMillis() + 3000;
        while (got[0] != 8 && System.currentTimeMillis() < end) Thread.sleep(1);
        check(got[0] == 8, "local sticky frame cleared by socket close");
        /* on() must not wait for a dispatch in progress (caller may hold a monitor the listener needs). */
        set(bus, "sock", s);
        call(
                bus,
                "dispatch",
                t,
                new Object[] {
                    Integer.valueOf(1),
                    s,
                    Integer.valueOf(CarplayBus.EVT_COVERART),
                    Integer.valueOf(CarplayBus.FLAG_STICKY),
                    new byte[] {9},
                    Integer.valueOf(1)
                });
        Object dl = get(bus, "dispatchLock");
        final boolean[] returned = {false};
        final int[] art = {-1};
        synchronized (dl) {
            Thread r =
                    new Thread(
                            new Runnable() {
                                public void run() {
                                    bus.on(
                                            CarplayBus.EVT_COVERART,
                                            new CarplayBus.Listener() {
                                                public void onFrame(int type, int flags, byte[] bytes, int len) {
                                                    art[0] = bytes[0];
                                                }
                                            });
                                    returned[0] = true;
                                }
                            });
            r.start();
            r.join(3000);
            check(returned[0], "on() blocked on dispatchLock");
            check(art[0] == -1, "held frame delivered outside dispatchLock");
        }
        end = System.currentTimeMillis() + 3000;
        while (art[0] != 9 && System.currentTimeMillis() < end) Thread.sleep(1);
        check(art[0] == 9, "held frame not delivered once dispatchLock was free");
    }

    private static void readCommand(DataInputStream in, int type, int flags, int value, String why) throws Exception {
        check(in.readInt() == CarplayBus.MAGIC, why + ": magic");
        in.readInt();
        check(in.readUnsignedShort() == type, why + ": type");
        check(in.readUnsignedByte() == flags, why + ": flags");
        in.readByte();
        check(in.readInt() == 1 && in.readByte() == value, why + ": body");
    }

    /* Spatial Audio / UpMix: sticky state commands are kept and replayed to every hook that connects. */
    private static void stickyOutboundReplay() throws Exception {
        final CarplayBus bus = new CarplayBus(0);
        check(!bus.sendStickyBinary(CarplayBus.CMD_UPMIX, new byte[] {1}), "no hook yet: kept, not sent");
        check(!bus.sendStickyBinary(0xffff, new byte[] {1}), "out-of-range sticky type");
        bus.start();
        Socket peer = new Socket("127.0.0.1", port(bus));
        peer.setSoTimeout(3000);
        DataInputStream in = new DataInputStream(peer.getInputStream());
        int replay = CarplayBus.FLAG_BINARY | CarplayBus.FLAG_STICKY | CarplayBus.FLAG_REPLAY;
        readCommand(in, CarplayBus.CMD_UPMIX, replay, 1, "value set before the hook connected");
        check(bus.sendStickyBinary(CarplayBus.CMD_UPMIX, new byte[] {2}), "live sticky send");
        readCommand(in, CarplayBus.CMD_UPMIX, CarplayBus.FLAG_BINARY | CarplayBus.FLAG_STICKY, 2, "live change");
        check(bus.sendStickyBinary(CarplayBus.CMD_SPATIAL, new byte[] {0}), "second sticky type");
        readCommand(in, CarplayBus.CMD_SPATIAL, CarplayBus.FLAG_BINARY | CarplayBus.FLAG_STICKY, 0, "spatial");
        /* A dio_manager restart: the new hook preempts the old one and gets the latest values. */
        Socket again = new Socket("127.0.0.1", port(bus));
        again.setSoTimeout(3000);
        DataInputStream in2 = new DataInputStream(again.getInputStream());
        readCommand(in2, CarplayBus.CMD_SPATIAL, replay, 0, "replay after reconnect (type order)");
        readCommand(in2, CarplayBus.CMD_UPMIX, replay, 2, "latest UpMix after reconnect");
        bus.stop();
        peer.close();
        again.close();
    }

    private static void overlappingStopStartWithSlowClientClose() throws Exception {
        ServerSocket probe = new ServerSocket(0, 1, java.net.InetAddress.getByName("127.0.0.1"));
        int fixedPort = probe.getLocalPort();
        probe.close();
        final CarplayBus bus = new CarplayBus(fixedPort);
        Socket peer = null;
        final java.util.concurrent.CountDownLatch enteredClose = new java.util.concurrent.CountDownLatch(1);
        final java.util.concurrent.CountDownLatch releaseClose = new java.util.concurrent.CountDownLatch(1);
        try {
            bus.start();
            long end = System.currentTimeMillis() + 3000;
            while (get(bus, "serverSocket") == null && System.currentTimeMillis() < end) Thread.sleep(5);
            check(get(bus, "serverSocket") != null, "initial bus bind failed");
            peer = new Socket("127.0.0.1", fixedPort);
            end = System.currentTimeMillis() + 3000;
            while (!bus.isConnected() && System.currentTimeMillis() < end) Thread.sleep(5);
            check(bus.isConnected(), "peer did not connect");
            final java.io.InputStream origIn = (java.io.InputStream) get(bus, "in");
            set(
                    bus,
                    "in",
                    new java.io.FilterInputStream(origIn) {
                        public void close() throws java.io.IOException {
                            enteredClose.countDown();
                            try {
                                releaseClose.await(5, java.util.concurrent.TimeUnit.SECONDS);
                            } catch (InterruptedException ignored) {
                            }
                            super.close();
                        }
                    });
            Thread stopper =
                    new Thread(
                            new Runnable() {
                                public void run() {
                                    bus.stop();
                                }
                            });
            stopper.start();
            check(enteredClose.await(3, java.util.concurrent.TimeUnit.SECONDS), "stop() must enter client close");
            /* isConnected() must not block while slow client close is in progress */
            final java.util.concurrent.CountDownLatch checkedConn = new java.util.concurrent.CountDownLatch(1);
            Thread probeConn =
                    new Thread(
                            new Runnable() {
                                public void run() {
                                    bus.isConnected();
                                    checkedConn.countDown();
                                }
                            });
            probeConn.start();
            check(
                    checkedConn.await(1, java.util.concurrent.TimeUnit.SECONDS),
                    "isConnected() blocked during slow close");
            /* Overlapping start() on the SAME fixed port must succeed even while old client close is still blocked */
            bus.start();
            end = System.currentTimeMillis() + 3000;
            while (get(bus, "serverSocket") == null && System.currentTimeMillis() < end) Thread.sleep(5);
            check(
                    get(bus, "serverSocket") != null && ((Boolean) get(bus, "running")).booleanValue(),
                    "overlapping stop/start must keep replacement bus bound and running");
            releaseClose.countDown();
            stopper.join(3000);
            probeConn.join(3000);
        } finally {
            releaseClose.countDown();
            if (peer != null)
                try {
                    peer.close();
                } catch (Exception ignored) {
                }
            bus.stop();
        }
    }

    public static void main(String[] args) throws Exception {
        Log.setLevel(-1);
        malformedLists();
        realWireAndRestart();
        delayedOldRead();
        lateListenerGetsSticky();
        stickyOutboundReplay();
        overlappingStopStartWithSlowClientClose();
        System.out.println(
                "CarplayBusTransportTest: malformed lists, 30 restarts, fragmented wire, stale bind/read, outbound"
                        + " bounds, late sticky listener, sticky command replay and overlapping stop/start PASS");
    }
}
