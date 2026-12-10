import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.Opcodes;
import org.objectweb.asm.tree.AbstractInsnNode;
import org.objectweb.asm.tree.ClassNode;
import org.objectweb.asm.tree.MethodInsnNode;
import org.objectweb.asm.tree.MethodNode;
import org.objectweb.asm.tree.VarInsnNode;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.security.MessageDigest;
import java.util.jar.JarEntry;
import java.util.jar.JarFile;

/**
 * Build-time tool (host JDK 8 + ASM, never on the unit). Copies the stock touchpad widget {@code VirtualButton} and
 * reroutes its three TerminalMode model callbacks through {@code CursorPad}, passing the widget's original {@code
 * TouchEvent} along, because the model signatures drop the finger count and finger distance that the touch cursor
 * needs.
 *
 * <p>From luka-dev/mib2q-carplay-rgi (tools/java/TouchpadWidgetPatch.java), made standalone. The patch is pinned to
 * known stock class hashes. On any other stock jar it writes nothing and exits 0: the stock widget stays, and the touch
 * cursor never receives touchpad events, so the touchpad keeps its D-pad behaviour.
 *
 * <p>Usage: {@code TouchpadWidgetPatch <stock jar> <class output dir>}
 */
public final class TouchpadWidgetPatch {
    private static final String WIDGET = "de/esolutions/hmi/widgets/audi/base/widgets/VirtualButton";
    private static final String MODEL = "de/audi/atip/hmi/modelaccess/VirtualButtonModelGUI";
    private static final String EVENT = "Lde/audi/atip/hmi/event/TouchEvent;";
    private static final String TARGET = "com/luka/carplay/input/CursorPad";
    private static final String[] KNOWN = {
        "0886ac7a2c708e96f983f4ec673c11a2f9dc47bd441cbaf16d218157b46e1f3d", // US MU1316 / EU MU1329
        "5fb5df2c0d3685911059e471db5c6fb7f703154a51add3ee5943dfbbcfefd28a", // CN MU1003
        "78e35f0f2eeacc19c4505ddbc6fed484f225d0284a4706e8d9addf293dbe40b9", // CN MU1404
    };

    public static void main(String[] args) throws Exception {
        if (args.length != 2) {
            System.err.println("usage: TouchpadWidgetPatch <stock jar> <class output dir>");
            System.exit(2);
        }
        byte[] input = read(args[0]);
        if (input == null) {
            System.out.println(
                    "Touchpad widget patch: skipped, "
                            + WIDGET
                            + " not in the stock jar"
                            + " (touch cursor off, D-pad stays)");
            return;
        }
        String hash = sha256(input);
        if (!known(hash)) {
            System.out.println(
                    "Touchpad widget patch: skipped, unknown "
                            + WIDGET
                            + " sha256="
                            + hash
                            + " (touch cursor off, D-pad stays)");
            return;
        }
        ClassNode c = new ClassNode();
        new ClassReader(input).accept(c, 0);
        c.version = Opcodes.V1_4;
        int edits = 0;
        for (MethodNode method : c.methods) {
            if (!method.desc.equals("(" + EVENT + ")V")
                    || !(method.name.equals("touchPadPositionMoved")
                            || method.name.equals("touchPadPressed")
                            || method.name.equals("touchPadReleased"))) continue;
            for (AbstractInsnNode n : method.instructions.toArray()) {
                if (!(n instanceof MethodInsnNode)) continue;
                MethodInsnNode call = (MethodInsnNode) n;
                if (!call.owner.equals(MODEL) || !call.name.equals(method.name)) continue;
                method.instructions.insertBefore(n, new VarInsnNode(Opcodes.ALOAD, 1));
                String desc = "(L" + MODEL + ";" + call.desc.substring(1, call.desc.indexOf(')')) + EVENT + ")V";
                method.instructions.set(n, new MethodInsnNode(Opcodes.INVOKESTATIC, TARGET, method.name, desc, false));
                edits++;
            }
        }
        if (edits != 3) throw new IllegalStateException("expected three touchpad model calls, got " + edits);
        ClassWriter out = new ClassWriter(ClassWriter.COMPUTE_MAXS);
        c.accept(out);
        Path path = Paths.get(args[1], WIDGET + ".class");
        Files.createDirectories(path.getParent());
        Files.write(path, out.toByteArray());
        /* Runtime proof for TouchCursorSettings that the widget really is patched. */
        Path marker = Paths.get(args[1], "com/luka/carplay/input/touchpad_widget.patched");
        Files.createDirectories(marker.getParent());
        Files.write(marker, (hash + "\n").getBytes("US-ASCII"));
        System.out.println("Touchpad widget patch: " + WIDGET + " -> " + TARGET + " (3 calls)");
    }

    private static boolean known(String hash) {
        for (int i = 0; i < KNOWN.length; i++) if (KNOWN[i].equals(hash)) return true;
        return false;
    }

    private static byte[] read(String jarPath) throws Exception {
        try (JarFile jar = new JarFile(jarPath)) {
            JarEntry e = jar.getJarEntry(WIDGET + ".class");
            if (e == null) return null;
            try (InputStream in = jar.getInputStream(e);
                    ByteArrayOutputStream out = new ByteArrayOutputStream()) {
                byte[] chunk = new byte[8192];
                int n;
                while ((n = in.read(chunk)) != -1) out.write(chunk, 0, n);
                return out.toByteArray();
            }
        }
    }

    private static String sha256(byte[] bytes) throws Exception {
        StringBuilder s = new StringBuilder();
        for (byte b : MessageDigest.getInstance("SHA-256").digest(bytes)) s.append(String.format("%02x", b & 255));
        return s.toString();
    }
}
