import jdk.internal.org.objectweb.asm.*;
import jdk.internal.org.objectweb.asm.tree.*;

import java.nio.file.*;
import java.util.jar.JarFile;

/**
 * CarPlay speech and call audio without the serial route wait, and CarPlay remembered as the last audio source across
 * ignition cycles. Four stock classes, patched at build time:
 *
 * <ul>
 *   <li>AudioManager.createAudioConnectionRequest: CarPlay SPEECH (152) and PHONE (151) go through
 *       RequestAudioConnectionWithoutSync, as stock ANNOUNCEMENT already does. SPEECH_INPUT / PHONE_INPUT (the mic)
 *       stay synced; Android Auto stays stock.
 *   <li>StateHandlerImpl$4.execute: PHONE before PHONE_INPUT, so the call output and the mic route 26->23 start
 *       together instead of one after the other (~350-450 ms).
 *   <li>AudioManager.init/deinit, AudioManager$3.addingService, AudioManager$AudioFocusClient$1.run: calls into
 *       com.luka.carplay.core.CarPlayAudioFocusPolicy (cold-boot focus claim, last-source marker).
 * </ul>
 *
 * Adapted from luka-dev tools/java/AudioLatencyPatch.java (Copyright (c) 2026 LuKa (@LuKa_dev)) to the JDK's internal
 * ASM, as this fork's other build-time patches. Each class is pinned by SHA-256 and the result reverse-checked: undoing
 * the edits must give back the stock bytecode.
 */
public final class AudioLatencyPatch {
    private static final String AUDIO_MANAGER = "de/audi/app/terminalmode/audio/AudioManager";
    private static final String AUDIO_MANAGER_3 = "de/audi/app/terminalmode/audio/AudioManager$3";
    private static final String AUDIO_FOCUS_CLIENT = "de/audi/app/terminalmode/audio/AudioManager$AudioFocusClient";
    private static final String AUDIO_FOCUS_CLIENT_1 = AUDIO_FOCUS_CLIENT + "$1";
    private static final String STATE_HANDLER_4 = "de/audi/app/terminalmode/statemachine/StateHandlerImpl$4";
    private static final String FOCUS_POLICY = "com/luka/carplay/core/CarPlayAudioFocusPolicy";
    private static final String ICONTEXT_DESC = "Lde/audi/app/terminalmode/IContext;";
    private static final String IAUDIOMGR_DESC = "Lde/audi/app/terminalmode/audio/IAudioManager;";
    private static final String IAUDIOFOCUSMGR_DESC = "Lde/audi/atip/audio/IAudioFocusManager;";
    private static final String TM_CONN = "de/audi/app/terminalmode/audio/TMAudioConnection";
    private static final String TM_CONN_DESC = "L" + TM_CONN + ";";
    private static final String REQ_NO_SYNC =
            "de/audi/app/terminalmode/statemachine/commands/RequestAudioConnectionWithoutSync";
    private static final String CREATE_DESC = "(" + TM_CONN_DESC + "Z)Lde/audi/tghu/command/Command;";
    private static final String ADDING_SERVICE_DESC = "(Lorg/osgi/framework/ServiceReference;)Ljava/lang/Object;";
    private static final String SH4_EXECUTE_DESC =
            "(Lde/audi/tghu/command/CommandList;"
                    + "Lde/audi/app/terminalmode/statemachine/TMState;"
                    + "Lde/audi/app/terminalmode/statemachine/IRequestor;J)V";

    /* Stock class hashes: luka-dev's (US MU1316 / EU MU1329 / CN MU1003, CN MU1404) and this fork's stock/base.jar. */
    private static final String[] AUDIO_MANAGER_SHA = {
        "724438c2b727452f3d422c48ffc76866f2e7b639ca26538283fe5c4780a9549c", // US / EU / CN MU1003
        "ccef46ed72d8493e5f088e3ea5232799c6b79ae2b32cec4c6a0facee3fcc56cd", // CN MU1404
        "682a99c00b93610dc08d1b142e405eb7dc19361d8c30002c12ca4a2d7a05be50", // local P5152 / P1201
    };
    private static final String[] AUDIO_MANAGER_3_SHA = {
        "f9c6c6f5e23ffc84240624a3b6b4c8f55f3517af686473835d99325c9208e537", // US / EU / CN MU1003
        "15c0b668b0efccefeddb88d69092a8bf648f5c515fd9d5f6f4ac78ad5b7f92ed", // CN MU1404
        "47eb17f3e24e5ed441523636386145ed32a1437a93649e247a86d68b4eaab672", // local P5152 / P1201
    };
    private static final String[] AUDIO_FOCUS_CLIENT_1_SHA = {
        "629f6c9a2458295606e484a5745445be25ac8a0494c2f829c338d294389390d0", // US / EU / CN MU1003
        "8df54528bae5f56eda5daac030bc0561134afa27c16e055d2bed86f3649f6bec", // CN MU1404
        "8c2aee1a0ce06bb0b53d2ba4cfe97cc743399ba4485bd6732dd2dce6437c98ce", // local P5152 / P1201
    };
    private static final String[] STATE_HANDLER_4_SHA = {
        "30bc4c80cda7581a416b343ae2ccb7cd39a93cf4e5735ca8df56e54a7fabb45f", // US / EU / CN MU1003
        "b80d1b9270f5bfeafa3236f4a4ccc86d827977a2e08024be692307b455dd0c6d", // CN MU1404
        "0a4427724565358612ca46ddbc5e6060f0a7ea5ff81b3a5f3d939d8ccf08db6d", // local P5152 / P1201
    };

    private static void require(boolean ok, String reason) {
        if (!ok) throw new IllegalStateException(reason);
    }

    private static String sha(byte[] bytes) throws Exception {
        byte[] digest = java.security.MessageDigest.getInstance("SHA-256").digest(bytes);
        return String.format("%064x", new java.math.BigInteger(1, digest));
    }

    private static void requireKnown(String[] known, byte[] input, String what) throws Exception {
        String hash = sha(input);
        for (String k : known) if (k.equals(hash)) return;
        throw new IllegalStateException("Unrecognized " + what + " sha256=" + hash);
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

    private static ClassNode parse(byte[] bytes) {
        ClassNode c = new ClassNode();
        new ClassReader(bytes).accept(c, 0);
        return c;
    }

    private static byte[] write(ClassNode c, int flags) {
        ClassWriter out = new ClassWriter(flags);
        c.accept(out);
        return out.toByteArray();
    }

    private static AbstractInsnNode nextOpcode(AbstractInsnNode n) {
        AbstractInsnNode cur = n != null ? n.getNext() : null;
        while (cur != null && cur.getOpcode() < 0) cur = cur.getNext();
        return cur;
    }

    private static AbstractInsnNode prevOpcode(AbstractInsnNode n) {
        AbstractInsnNode cur = n != null ? n.getPrevious() : null;
        while (cur != null && cur.getOpcode() < 0) cur = cur.getPrevious();
        return cur;
    }

    private static AbstractInsnNode firstOpcode(MethodNode m) {
        AbstractInsnNode cur = m.instructions.getFirst();
        while (cur != null && cur.getOpcode() < 0) cur = cur.getNext();
        return cur;
    }

    private static boolean isCall(AbstractInsnNode n, String owner, String name) {
        return n instanceof MethodInsnNode
                && ((MethodInsnNode) n).owner.equals(owner)
                && ((MethodInsnNode) n).name.equals(name);
    }

    private static boolean isField(AbstractInsnNode n, String name) {
        return n instanceof FieldInsnNode && ((FieldInsnNode) n).name.equals(name);
    }

    private static boolean isVar(AbstractInsnNode n, int opcode) {
        return n instanceof VarInsnNode && n.getOpcode() == opcode;
    }

    /**
     * Undoing the edits must give back the stock class as the patch writes it (version 1.4). The stock side goes
     * through the same write-read-write as the patched one: at 1.4 the JDK's ASM turns ACC_SYNTHETIC into a Synthetic
     * attribute, which reads back as a different access value.
     */
    private static void requireSameAsStock(ClassNode original, ClassNode reverted, int flags, String what) {
        original.version = Opcodes.V1_4;
        require(
                java.util.Arrays.equals(write(parse(write(original, flags)), flags), write(reverted, flags)),
                "Unexpected bytecode drift in " + what);
    }

    /* ---- AudioManager ---- */

    private static void addConnCheck(InsnList list, String connField, int jumpOpcode, LabelNode target) {
        list.add(new FieldInsnNode(Opcodes.GETSTATIC, TM_CONN, connField, TM_CONN_DESC));
        list.add(new VarInsnNode(Opcodes.ALOAD, 1));
        list.add(new MethodInsnNode(Opcodes.INVOKEVIRTUAL, TM_CONN, "is", "(Ljava/lang/Object;)Z", false));
        list.add(new JumpInsnNode(jumpOpcode, target));
    }

    static byte[] patchAudioManager(byte[] input) throws Exception {
        requireKnown(AUDIO_MANAGER_SHA, input, "AudioManager");
        ClassNode c = parse(input);
        require(c.name.equals(AUDIO_MANAGER), "Wrong class name " + c.name);
        c.version = Opcodes.V1_4;
        int edits = 0, initEdits = 0, deinitEdits = 0;
        for (MethodNode m : c.methods) {
            if (m.name.equals("init") && m.desc.equals("()V")) {
                AbstractInsnNode first = firstOpcode(m);
                require(first != null, "Empty AudioManager.init()");
                InsnList hook = new InsnList();
                hook.add(new VarInsnNode(Opcodes.ALOAD, 0));
                hook.add(new FieldInsnNode(Opcodes.GETFIELD, AUDIO_MANAGER, "context", ICONTEXT_DESC));
                hook.add(new VarInsnNode(Opcodes.ALOAD, 0));
                hook.add(
                        new MethodInsnNode(
                                Opcodes.INVOKESTATIC,
                                FOCUS_POLICY,
                                "onAudioManagerInit",
                                "(" + ICONTEXT_DESC + IAUDIOMGR_DESC + ")V",
                                false));
                m.instructions.insertBefore(first, hook);
                initEdits++;
            } else if (m.name.equals("deinit") && m.desc.equals("()V")) {
                AbstractInsnNode first = firstOpcode(m);
                require(first != null, "Empty AudioManager.deinit()");
                m.instructions.insertBefore(
                        first,
                        new MethodInsnNode(Opcodes.INVOKESTATIC, FOCUS_POLICY, "onAudioManagerDeinit", "()V", false));
                deinitEdits++;
            } else if (m.name.equals("createAudioConnectionRequest") && m.desc.equals(CREATE_DESC)) {
                for (AbstractInsnNode n : m.instructions.toArray()) {
                    if (!(n instanceof FieldInsnNode)) continue;
                    FieldInsnNode f = (FieldInsnNode) n;
                    if (f.getOpcode() != Opcodes.GETSTATIC
                            || !f.owner.equals(TM_CONN)
                            || !f.name.equals("ANNOUNCEMENT")
                            || !f.desc.equals(TM_CONN_DESC)) continue;
                    AbstractInsnNode load = nextOpcode(f);
                    AbstractInsnNode invoke = nextOpcode(load);
                    AbstractInsnNode jump = nextOpcode(invoke);
                    AbstractInsnNode next = nextOpcode(jump);
                    require(
                            isVar(load, Opcodes.ALOAD) && ((VarInsnNode) load).var == 1,
                            "Unexpected conn load before TMAudioConnection.is");
                    require(
                            invoke.getOpcode() == Opcodes.INVOKEVIRTUAL && isCall(invoke, TM_CONN, "is"),
                            "Unexpected method check after ANNOUNCEMENT");
                    require(
                            jump instanceof JumpInsnNode && jump.getOpcode() == Opcodes.IFEQ,
                            "Unexpected branch after ANNOUNCEMENT.is");
                    require(
                            next instanceof TypeInsnNode
                                    && next.getOpcode() == Opcodes.NEW
                                    && ((TypeInsnNode) next).desc.equals(REQ_NO_SYNC),
                            "Expected RequestAudioConnectionWithoutSync target");
                    /* ANNOUNCEMENT || SPEECH || PHONE -> WithoutSync; anything else -> the stock fall-through. */
                    LabelNode failLabel = ((JumpInsnNode) jump).label;
                    LabelNode withoutSync = new LabelNode();
                    InsnList insert = new InsnList();
                    addConnCheck(insert, "SPEECH", Opcodes.IFNE, withoutSync);
                    addConnCheck(insert, "PHONE", Opcodes.IFEQ, failLabel);
                    insert.add(withoutSync);
                    m.instructions.set(jump, new JumpInsnNode(Opcodes.IFNE, withoutSync));
                    m.instructions.insertBefore(next, insert);
                    edits++;
                }
            }
        }
        require(edits == 1, "Expected 1 ANNOUNCEMENT check in createAudioConnectionRequest, got " + edits);
        require(initEdits == 1, "Expected 1 AudioManager.init()V, got " + initEdits);
        require(deinitEdits == 1, "Expected 1 AudioManager.deinit()V, got " + deinitEdits);
        byte[] result = write(c, ClassWriter.COMPUTE_MAXS);
        verifyAudioManager(input, result);
        return result;
    }

    private static void verifyAudioManager(byte[] input, byte[] output) {
        ClassNode changed = parse(output);
        int reverted = 0, initReverted = 0, deinitReverted = 0;
        for (MethodNode m : changed.methods) {
            if (m.name.equals("init") && m.desc.equals("()V")) {
                AbstractInsnNode n1 = firstOpcode(m), n2 = nextOpcode(n1), n3 = nextOpcode(n2), n4 = nextOpcode(n3);
                if (isVar(n1, Opcodes.ALOAD)
                        && ((VarInsnNode) n1).var == 0
                        && isField(n2, "context")
                        && isVar(n3, Opcodes.ALOAD)
                        && ((VarInsnNode) n3).var == 0
                        && isCall(n4, FOCUS_POLICY, "onAudioManagerInit")) {
                    for (AbstractInsnNode r : new AbstractInsnNode[] {n1, n2, n3, n4}) m.instructions.remove(r);
                    initReverted++;
                }
            } else if (m.name.equals("deinit") && m.desc.equals("()V")) {
                AbstractInsnNode n1 = firstOpcode(m);
                if (isCall(n1, FOCUS_POLICY, "onAudioManagerDeinit")) {
                    m.instructions.remove(n1);
                    deinitReverted++;
                }
            } else if (m.name.equals("createAudioConnectionRequest") && m.desc.equals(CREATE_DESC)) {
                for (AbstractInsnNode n : m.instructions.toArray()) {
                    if (!(n instanceof FieldInsnNode)) continue;
                    FieldInsnNode f = (FieldInsnNode) n;
                    if (f.getOpcode() != Opcodes.GETSTATIC
                            || !f.owner.equals(TM_CONN)
                            || !f.name.equals("ANNOUNCEMENT")) continue;
                    AbstractInsnNode branch = nextOpcode(nextOpcode(nextOpcode(f)));
                    AbstractInsnNode speechField = nextOpcode(branch);
                    AbstractInsnNode speechLoad = nextOpcode(speechField);
                    AbstractInsnNode speechInvoke = nextOpcode(speechLoad);
                    AbstractInsnNode speechBranch = nextOpcode(speechInvoke);
                    AbstractInsnNode phoneField = nextOpcode(speechBranch);
                    AbstractInsnNode phoneLoad = nextOpcode(phoneField);
                    AbstractInsnNode phoneInvoke = nextOpcode(phoneLoad);
                    AbstractInsnNode phoneBranch = nextOpcode(phoneInvoke);
                    if (branch instanceof JumpInsnNode
                            && branch.getOpcode() == Opcodes.IFNE
                            && isField(speechField, "SPEECH")
                            && speechBranch instanceof JumpInsnNode
                            && speechBranch.getOpcode() == Opcodes.IFNE
                            && isField(phoneField, "PHONE")
                            && phoneBranch instanceof JumpInsnNode
                            && phoneBranch.getOpcode() == Opcodes.IFEQ) {
                        LabelNode failLabel = ((JumpInsnNode) phoneBranch).label;
                        m.instructions.set(branch, new JumpInsnNode(Opcodes.IFEQ, failLabel));
                        for (AbstractInsnNode r :
                                new AbstractInsnNode[] {
                                    speechField,
                                    speechLoad,
                                    speechInvoke,
                                    speechBranch,
                                    phoneField,
                                    phoneLoad,
                                    phoneInvoke,
                                    phoneBranch
                                }) m.instructions.remove(r);
                        reverted++;
                    }
                }
            }
        }
        require(
                reverted == 1 && initReverted == 1 && deinitReverted == 1,
                "Reverse check failed on AudioManager: create="
                        + reverted
                        + " init="
                        + initReverted
                        + " deinit="
                        + deinitReverted);
        requireSameAsStock(parse(input), changed, ClassWriter.COMPUTE_MAXS, "AudioManager");
    }

    /* ---- AudioManager$3: the IAudioFocusManager service tracker ---- */

    static byte[] patchAudioManager3(byte[] input) throws Exception {
        requireKnown(AUDIO_MANAGER_3_SHA, input, "AudioManager$3");
        ClassNode c = parse(input);
        require(c.name.equals(AUDIO_MANAGER_3), "Wrong class name " + c.name);
        c.version = Opcodes.V1_4;
        int edits = 0;
        for (MethodNode m : c.methods) {
            if (!m.name.equals("addingService") || !m.desc.equals(ADDING_SERVICE_DESC)) continue;
            for (AbstractInsnNode n : m.instructions.toArray()) {
                if (n.getOpcode() != Opcodes.ARETURN) continue;
                /* return focusManager;  ->  policy.onAudioFocusManagerBound(focusManager, this$0); return it. */
                InsnList hook = new InsnList();
                hook.add(new InsnNode(Opcodes.DUP));
                hook.add(new VarInsnNode(Opcodes.ALOAD, 0));
                hook.add(new FieldInsnNode(Opcodes.GETFIELD, AUDIO_MANAGER_3, "this$0", "L" + AUDIO_MANAGER + ";"));
                hook.add(
                        new MethodInsnNode(
                                Opcodes.INVOKESTATIC,
                                FOCUS_POLICY,
                                "onAudioFocusManagerBound",
                                "(" + IAUDIOFOCUSMGR_DESC + IAUDIOMGR_DESC + ")V",
                                false));
                m.instructions.insertBefore(n, hook);
                edits++;
            }
        }
        require(edits == 1, "Expected 1 ARETURN in AudioManager$3.addingService, got " + edits);
        byte[] result = write(c, ClassWriter.COMPUTE_MAXS);
        verifyAudioManager3(input, result);
        return result;
    }

    private static void verifyAudioManager3(byte[] input, byte[] output) {
        ClassNode changed = parse(output);
        int reverted = 0;
        for (MethodNode m : changed.methods) {
            if (!m.name.equals("addingService") || !m.desc.equals(ADDING_SERVICE_DESC)) continue;
            for (AbstractInsnNode n : m.instructions.toArray()) {
                if (n.getOpcode() != Opcodes.ARETURN) continue;
                AbstractInsnNode inv = prevOpcode(n), getf = prevOpcode(inv), aload = prevOpcode(getf);
                AbstractInsnNode dup = prevOpcode(aload);
                if (dup != null
                        && dup.getOpcode() == Opcodes.DUP
                        && isVar(aload, Opcodes.ALOAD)
                        && isField(getf, "this$0")
                        && isCall(inv, FOCUS_POLICY, "onAudioFocusManagerBound")) {
                    for (AbstractInsnNode r : new AbstractInsnNode[] {dup, aload, getf, inv}) m.instructions.remove(r);
                    reverted++;
                }
            }
        }
        require(reverted == 1, "Reverse check failed on AudioManager$3: reverted=" + reverted);
        requireSameAsStock(parse(input), changed, ClassWriter.COMPUTE_MAXS, "AudioManager$3");
    }

    /* ---- AudioManager$AudioFocusClient$1: the MMI's entertainment focus update ---- */

    static byte[] patchAudioFocusClient1(byte[] input) throws Exception {
        requireKnown(AUDIO_FOCUS_CLIENT_1_SHA, input, "AudioManager$AudioFocusClient$1");
        ClassNode c = parse(input);
        require(c.name.equals(AUDIO_FOCUS_CLIENT_1), "Wrong class name " + c.name);
        c.version = Opcodes.V1_4;
        int edits = 0;
        for (MethodNode m : c.methods) {
            if (!m.name.equals("run") || !m.desc.equals("()V")) continue;
            for (AbstractInsnNode n : m.instructions.toArray()) {
                if (n.getOpcode() != Opcodes.RETURN) continue;
                /* Only the terminal-0 path ends in access$2600 (the stock focus fan-out); the early return does not. */
                if (!isCall(prevOpcode(n), AUDIO_FOCUS_CLIENT, "access$2600")) continue;
                InsnList hook = new InsnList();
                hook.add(new VarInsnNode(Opcodes.ALOAD, 0));
                hook.add(new FieldInsnNode(Opcodes.GETFIELD, AUDIO_FOCUS_CLIENT_1, "val$pAppId", "I"));
                hook.add(new VarInsnNode(Opcodes.ILOAD, 1)); // isTerminalMode: appId 43 or 48
                hook.add(new VarInsnNode(Opcodes.ALOAD, 0));
                hook.add(
                        new FieldInsnNode(
                                Opcodes.GETFIELD, AUDIO_FOCUS_CLIENT_1, "this$1", "L" + AUDIO_FOCUS_CLIENT + ";"));
                hook.add(
                        new MethodInsnNode(
                                Opcodes.INVOKESTATIC,
                                AUDIO_FOCUS_CLIENT,
                                "access$2200",
                                "(L" + AUDIO_FOCUS_CLIENT + ";)L" + AUDIO_MANAGER + ";",
                                false));
                hook.add(
                        new MethodInsnNode(
                                Opcodes.INVOKESTATIC,
                                FOCUS_POLICY,
                                "onAudioFocusChanged",
                                "(IZ" + IAUDIOMGR_DESC + ")V",
                                false));
                m.instructions.insertBefore(n, hook);
                edits++;
            }
        }
        require(edits == 1, "Expected 1 RETURN after access$2600 in AudioFocusClient$1.run, got " + edits);
        byte[] result = write(c, ClassWriter.COMPUTE_MAXS);
        verifyAudioFocusClient1(input, result);
        return result;
    }

    private static void verifyAudioFocusClient1(byte[] input, byte[] output) {
        ClassNode changed = parse(output);
        int reverted = 0;
        for (MethodNode m : changed.methods) {
            if (!m.name.equals("run") || !m.desc.equals("()V")) continue;
            for (AbstractInsnNode n : m.instructions.toArray()) {
                if (n.getOpcode() != Opcodes.RETURN) continue;
                AbstractInsnNode invPolicy = prevOpcode(n), invMgr = prevOpcode(invPolicy);
                AbstractInsnNode getThis1 = prevOpcode(invMgr), aload2 = prevOpcode(getThis1);
                AbstractInsnNode iload1 = prevOpcode(aload2), getApp = prevOpcode(iload1), aload1 = prevOpcode(getApp);
                if (isCall(invPolicy, FOCUS_POLICY, "onAudioFocusChanged")
                        && isCall(invMgr, AUDIO_FOCUS_CLIENT, "access$2200")
                        && isField(getThis1, "this$1")
                        && isVar(aload2, Opcodes.ALOAD)
                        && isVar(iload1, Opcodes.ILOAD)
                        && isField(getApp, "val$pAppId")
                        && isVar(aload1, Opcodes.ALOAD)) {
                    for (AbstractInsnNode r :
                            new AbstractInsnNode[] {aload1, getApp, iload1, aload2, getThis1, invMgr, invPolicy})
                        m.instructions.remove(r);
                    reverted++;
                }
            }
        }
        require(reverted == 1, "Reverse check failed on AudioFocusClient$1: reverted=" + reverted);
        requireSameAsStock(parse(input), changed, ClassWriter.COMPUTE_MAXS, "AudioManager$AudioFocusClient$1");
    }

    /* ---- StateHandlerImpl$4: the call's two audio connections ---- */

    static byte[] patchStateHandler4(byte[] input) throws Exception {
        requireKnown(STATE_HANDLER_4_SHA, input, "StateHandlerImpl$4");
        ClassNode c = parse(input);
        require(c.name.equals(STATE_HANDLER_4), "Wrong class name " + c.name);
        c.version = Opcodes.V1_4;
        int swapped = swapPhoneOrder(c, "PHONE_INPUT", "PHONE");
        require(swapped == 1, "Expected 1 PHONE_INPUT -> PHONE pair in StateHandlerImpl$4.execute, got " + swapped);
        byte[] result = write(c, ClassWriter.COMPUTE_MAXS);
        ClassNode back = parse(result);
        require(swapPhoneOrder(back, "PHONE", "PHONE_INPUT") == 1, "Reverse check failed on StateHandlerImpl$4");
        requireSameAsStock(parse(input), back, 0, "StateHandlerImpl$4");
        return result;
    }

    private static int swapPhoneOrder(ClassNode c, String expectedFirst, String expectedSecond) {
        int pairs = 0;
        for (MethodNode m : c.methods) {
            if (!m.name.equals("execute") || !m.desc.equals(SH4_EXECUTE_DESC)) continue;
            FieldInsnNode first = null, second = null;
            for (AbstractInsnNode n : m.instructions.toArray()) {
                if (!(n instanceof FieldInsnNode)) continue;
                FieldInsnNode f = (FieldInsnNode) n;
                if (f.getOpcode() != Opcodes.GETSTATIC || !f.owner.equals(TM_CONN) || !f.desc.equals(TM_CONN_DESC))
                    continue;
                if (first == null) first = f;
                else if (second == null) second = f;
                else require(false, "Unexpected 3rd TMAudioConnection field in StateHandlerImpl$4.execute");
            }
            require(
                    first != null
                            && second != null
                            && first.name.equals(expectedFirst)
                            && second.name.equals(expectedSecond),
                    "Unexpected TMAudioConnection order in StateHandlerImpl$4.execute: "
                            + (first != null ? first.name : "null")
                            + " -> "
                            + (second != null ? second.name : "null"));
            first.name = expectedSecond;
            second.name = expectedFirst;
            pairs++;
        }
        return pairs;
    }

    private static void emit(String outDir, String name, byte[] bytes) throws Exception {
        Path path = Paths.get(outDir, name + ".class");
        Files.createDirectories(path.getParent());
        Files.write(path, bytes);
    }

    public static void main(String[] args) throws Exception {
        require(args.length == 2, "usage: AudioLatencyPatch stock.jar output-classes");
        byte[] am, am3, afc1, sh4;
        try (JarFile jar = new JarFile(args[0])) {
            am = read(jar, AUDIO_MANAGER);
            am3 = read(jar, AUDIO_MANAGER_3);
            afc1 = read(jar, AUDIO_FOCUS_CLIENT_1);
            sh4 = read(jar, STATE_HANDLER_4);
        }
        emit(args[1], AUDIO_MANAGER, patchAudioManager(am));
        emit(args[1], AUDIO_MANAGER_3, patchAudioManager3(am3));
        emit(args[1], AUDIO_FOCUS_CLIENT_1, patchAudioFocusClient1(afc1));
        emit(args[1], STATE_HANDLER_4, patchStateHandler4(sh4));
    }
}
