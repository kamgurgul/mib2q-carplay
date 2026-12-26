// Build-only. Use the pinned JDK 8 ASM to preserve the stock dispatcher, menu actions
// and private accessors. No ASM or reflection is needed on the head unit.
import jdk.internal.org.objectweb.asm.*;
import jdk.internal.org.objectweb.asm.tree.*;

import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.jar.JarFile;

public final class SmartphonePatch implements Opcodes {
    private static final String CONTROL = "de/audi/app/terminalmode/device/TMDeviceControl";
    private static final String MANAGER = CONTROL + "$IDeviceControlToDeviceManager";
    private static final String DEVICE = "de/audi/atip/interapp/terminalmode/TerminalModeDevice";
    private static final String POLICY = "com/luka/carplay/core/TransportDevicePolicy";

    private static ClassNode read(JarFile jar, String name) throws Exception {
        ClassNode node = new ClassNode();
        try (InputStream in = jar.getInputStream(jar.getJarEntry(name + ".class"))) {
            new ClassReader(in).accept(node, ClassReader.SKIP_FRAMES);
        }
        return node;
    }

    private static MethodNode method(ClassNode node, String name, String desc) {
        for (MethodNode m : node.methods) if (m.name.equals(name) && m.desc.equals(desc)) return m;
        throw new IllegalStateException("Unsupported stock method " + node.name + "." + name);
    }

    private static void write(Path out, ClassNode node) throws Exception {
        node.version = V1_4;
        ClassWriter writer = new ClassWriter(ClassWriter.COMPUTE_MAXS);
        node.accept(writer);
        Path file = out.resolve(node.name + ".class");
        Files.createDirectories(file.getParent());
        Files.write(file, writer.toByteArray());
    }

    private static void patchDelete(JarFile jar, Path out) throws Exception {
        String accessor = "(L" + CONTROL + ";)L" + MANAGER + ";";
        method(read(jar, CONTROL), "access$700", accessor);
        ClassNode task = read(jar, CONTROL + "$6");
        method(task, "<init>", "(L" + CONTROL + ";Ljava/lang/String;)V");
        InsnList run = method(task, "run", "()V").instructions;
        // Only intercept the stock DELETE message, on the original dispatcher thread.
        for (AbstractInsnNode insn : run.toArray()) {
            if (!(insn instanceof MethodInsnNode)) continue;
            MethodInsnNode call = (MethodInsnNode) insn;
            if (!call.name.equals("sendMessage")
                    || !call.desc.equals("(I)V")
                    || !(call.getPrevious() instanceof IntInsnNode)
                    || ((IntInsnNode) call.getPrevious()).operand != 14) continue;
            InsnList guard = new InsnList();
            LabelNode stock = new LabelNode();
            guard.add(new VarInsnNode(ALOAD, 0));
            guard.add(new FieldInsnNode(GETFIELD, task.name, "this$0", "L" + CONTROL + ";"));
            guard.add(new InsnNode(DUP));
            guard.add(new MethodInsnNode(INVOKESTATIC, CONTROL, "access$700", accessor, false));
            guard.add(new InsnNode(SWAP));
            guard.add(
                    new MethodInsnNode(
                            INVOKESTATIC,
                            POLICY,
                            "interceptAttachedDelete",
                            "(L" + MANAGER + ";L" + CONTROL + ";)Z",
                            false));
            guard.add(new JumpInsnNode(IFEQ, stock));
            guard.add(new InsnNode(RETURN));
            guard.add(stock);
            run.insert(guard);
            write(out, task);
            return;
        }
        throw new IllegalStateException("Missing stock DELETE dispatch");
    }

    private static void patchMenu(JarFile jar, Path out) throws Exception {
        ClassNode row = read(jar, "de/audi/app/connectivity/manager/contents/CoMaDeviceSmartphone");
        InsnList init = method(row, "<init>", "(L" + DEVICE + ";Ljava/lang/String;)V").instructions;
        // Change only the property cell, preserving the attached bit used for Connect.
        for (AbstractInsnNode insn : init.toArray()) {
            if (insn.getOpcode() != PUTFIELD) continue;
            FieldInsnNode field = (FieldInsnNode) insn;
            if (!field.owner.equals(row.name) || !field.name.equals("isAttached") || !field.desc.equals("Z")) continue;
            InsnList check = new InsnList();
            check.add(new VarInsnNode(ALOAD, 2));
            check.add(new VarInsnNode(ALOAD, 1));
            check.add(new MethodInsnNode(INVOKEVIRTUAL, DEVICE, "isActive", "()Z", false));
            check.add(
                    new MethodInsnNode(
                            INVOKESTATIC, POLICY, "isSmartphonePropertyConnected", "(ZLjava/lang/String;Z)Z", false));
            init.insertBefore(field, check);
            write(out, row);
            return;
        }
        throw new IllegalStateException("Missing stock smartphone property");
    }

    // Keep Audi's active flag intact for the popup. Filter only its contribution to the sound.
    private static void patchReminder(JarFile jar, Path out) throws Exception {
        String handler = "de/audi/app/wirelesscharging/core/ReminderPopupHandler";
        String policy = "com/luka/carplay/core/PhoneReminder";
        String type = "L" + policy + ";";
        ClassNode owner = read(jar, handler);
        ClassNode listener = read(jar, handler + "$ReminderTMUpdateListener");
        InsnList update = method(listener, "updateActiveDeviceState", "(L" + DEVICE + ";)V").instructions;
        InsnList sound = method(owner, "isSoundReminderRequired", "()Z").instructions;
        FieldInsnNode active = null;
        for (AbstractInsnNode insn : sound.toArray()) {
            if (insn.getOpcode() != GETFIELD) continue;
            FieldInsnNode field = (FieldInsnNode) insn;
            if (handler.equals(field.owner) && "isTerminalModeActive".equals(field.name) && "Z".equals(field.desc)) {
                if (active != null) throw new IllegalStateException("Ambiguous reminder sound check");
                active = field;
            }
        }
        if (active == null) throw new IllegalStateException("Missing reminder sound check");
        if (listener.fields.stream().noneMatch(f -> f.name.equals("this$0") && f.desc.equals("L" + handler + ";")))
            throw new IllegalStateException("Missing reminder listener owner");

        owner.fields.add(new FieldNode(ACC_VOLATILE, "phoneReminder", type, null, null));
        InsnList track = new InsnList();
        track.add(new VarInsnNode(ALOAD, 0));
        track.add(new FieldInsnNode(GETFIELD, listener.name, "this$0", "L" + handler + ";"));
        track.add(new InsnNode(DUP));
        track.add(new FieldInsnNode(GETFIELD, handler, "phoneReminder", type));
        track.add(new VarInsnNode(ALOAD, 1));
        track.add(new MethodInsnNode(INVOKESTATIC, policy, "update", "(" + type + "L" + DEVICE + ";)" + type, false));
        track.add(new FieldInsnNode(PUTFIELD, handler, "phoneReminder", type));
        update.insert(track);

        InsnList filter = new InsnList();
        filter.add(new VarInsnNode(ALOAD, 0));
        filter.add(new FieldInsnNode(GETFIELD, handler, "phoneReminder", type));
        filter.add(new MethodInsnNode(INVOKESTATIC, policy, "requiresSound", "(Z" + type + ")Z", false));
        sound.insert(active, filter);
        write(out, owner);
        write(out, listener);
    }

    // Keep Audi's active-session abort, busy case and command completion intact.
    private static void patchVoiceShortcut(JarFile jar, Path out) throws Exception {
        String tm = "de/audi/app/terminalmode/";
        String handler = tm + "SDSAppHandler";
        String speech = tm + "smartphone/ISpeechRequestHandler";
        String context = "L" + tm + "IContext;";
        ClassNode task = read(jar, handler + "$PTTReleasedAfterShortPress");
        if (task.fields.stream().noneMatch(f -> f.name.equals("this$0") && f.desc.equals("L" + handler + ";"))
                || read(jar, task.superName).fields.stream()
                        .noneMatch(f -> f.name.equals("context") && f.desc.equals(context)))
            throw new IllegalStateException("Missing short-press command owner or context");

        InsnList run = method(task, "execute", "()V").instructions;
        MethodInsnNode cancel = null;
        for (AbstractInsnNode insn : run.toArray()) {
            if (insn.getOpcode() != INVOKEINTERFACE) continue;
            MethodInsnNode call = (MethodInsnNode) insn;
            if (!speech.equals(call.owner) || !"cancelPrewarm".equals(call.name) || !"()V".equals(call.desc)) continue;
            if (cancel != null) throw new IllegalStateException("Ambiguous short-press dispatch");
            cancel = call;
        }
        if (cancel == null) throw new IllegalStateException("Missing short-press dispatch");
        InsnList args = new InsnList();
        args.add(new VarInsnNode(ALOAD, 0));
        args.add(new FieldInsnNode(GETFIELD, task.name, "this$0", "L" + handler + ";"));
        args.add(new VarInsnNode(ALOAD, 0));
        args.add(new FieldInsnNode(GETFIELD, task.superName, "context", context));
        run.insertBefore(cancel, args);
        run.set(
                cancel,
                new MethodInsnNode(
                        INVOKESTATIC,
                        "com/luka/carplay/aa/AaVoiceShortcut",
                        "onIdleRelease",
                        "(L" + speech + ";Lde/audi/atip/interapp/ISDSKeyInterceptor;" + context + ")V",
                        false));
        write(out, task);
    }

    public static void main(String[] args) throws Exception {
        try (JarFile jar = new JarFile(args[0])) {
            patchDelete(jar, Paths.get(args[1]));
            patchMenu(jar, Paths.get(args[1]));
            patchReminder(jar, Paths.get(args[1]));
            patchVoiceShortcut(jar, Paths.get(args[1]));
        }
    }
}
