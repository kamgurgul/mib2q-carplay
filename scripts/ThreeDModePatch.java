import jdk.internal.org.objectweb.asm.*;
import jdk.internal.org.objectweb.asm.tree.*;

import java.nio.file.*;
import java.util.jar.JarFile;

/**
 * Keep the stock ThreeDMode class body; neutralize its slot-13 (TerminalMode) connect reset of the 3D effect while
 * SoundControlUi holds a saved 3D mode, so the Sound processing profiles keep the height/3D effect the owner chose.
 * Adapted from luka-dev tools/java/ThreeDModePatch.java (Copyright (c) 2026 LuKa (@LuKa_dev)) to the JDK's internal
 * ASM, as this fork's other build-time patches.
 */
public final class ThreeDModePatch {
    private static final String THREE_D_MODE = "de/audi/tone/app/sound/ThreeDMode";
    private static final String SOUND_CONTROL = "com/luka/carplay/tone/SoundControlUi";

    private static void require(boolean ok, String reason) {
        if (!ok) throw new IllegalStateException(reason);
    }

    private static String sha(byte[] bytes) throws Exception {
        byte[] digest = java.security.MessageDigest.getInstance("SHA-256").digest(bytes);
        return String.format("%064x", new java.math.BigInteger(1, digest));
    }

    private static byte[] read(JarFile jar, String name) throws Exception {
        try (java.io.InputStream in = jar.getInputStream(jar.getJarEntry(name + ".class"))) {
            java.io.ByteArrayOutputStream out = new java.io.ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while ((n = in.read(buf)) != -1) out.write(buf, 0, n);
            return out.toByteArray();
        }
    }

    public static void main(String[] args) throws Exception {
        require(args.length == 2, "usage: ThreeDModePatch stock.jar output-classes");
        byte[] input;
        try (JarFile jar = new JarFile(args[0])) {
            input = read(jar, THREE_D_MODE);
        }
        String hash = sha(input);
        require(
                hash.equals("f6e5d9d742a2696cb5da9f8cc07247d94aabe77907e1f90d62ac34526b950be7") // US MU1316 / EU
                        // MU1329, P5152 /
                        // CN MU1003
                        || hash.equals("629dce1e37c7750ae0b1ac38500970c4fbf4a9e393b364b9b8c8ffa1710b4554"), // CN MU1404
                "Unrecognized ThreeDMode sha256=" + hash);
        ClassNode c = new ClassNode();
        new ClassReader(input).accept(c, 0);
        c.version = Opcodes.V1_4;
        int edits = 0;
        for (MethodNode method : c.methods) {
            if (!method.name.equals("updateConnectionStatus") || !method.desc.equals("(III)V")) continue;
            InsnList guard = new InsnList();
            LabelNode cont = new LabelNode();
            guard.add(new VarInsnNode(Opcodes.ILOAD, 1));
            guard.add(
                    new MethodInsnNode(
                            Opcodes.INVOKESTATIC, SOUND_CONTROL, "shouldSuppressThreeDResetOnConnect", "(I)Z", false));
            guard.add(new JumpInsnNode(Opcodes.IFEQ, cont));
            guard.add(new InsnNode(Opcodes.RETURN));
            guard.add(cont);
            method.instructions.insertBefore(method.instructions.getFirst(), guard);
            edits++;
        }
        require(edits == 1, "Expected updateConnectionStatus(III)V, got " + edits);
        ClassWriter out = new ClassWriter(ClassWriter.COMPUTE_MAXS);
        c.accept(out);
        byte[] patched = out.toByteArray();
        /* Reverse check: the guard is the method's only change. */
        ClassNode back = new ClassNode();
        new ClassReader(patched).accept(back, 0);
        for (MethodNode method : back.methods) {
            if (!method.name.equals("updateConnectionStatus")) continue;
            AbstractInsnNode first = method.instructions.getFirst();
            while (first != null && first.getOpcode() < 0) first = first.getNext();
            require(first != null && first.getOpcode() == Opcodes.ILOAD, "guard not first in updateConnectionStatus");
            AbstractInsnNode call = first.getNext();
            require(
                    call instanceof MethodInsnNode && ((MethodInsnNode) call).owner.equals(SOUND_CONTROL),
                    "guard call missing");
        }
        Path path = Paths.get(args[1], THREE_D_MODE + ".class");
        Files.createDirectories(path.getParent());
        Files.write(path, patched);
    }
}
