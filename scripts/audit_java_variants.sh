#!/bin/bash
# Every HMI jar against every stock HMI it is installed on (stock/trains/, see stock/README.md):
#   build/carplay_hook.jar     stock/base.jar (P5152) and stock/trains/base/*.jar
#   build/carplay_hook_cn.jar  STOCK_CN_JAR and stock/trains/cn/*.jar
# - tests/JavaStockLinkageAudit.java: both directions, patch -> stock and stock -> patch. One
#   missing member leaves the MMI on the boot logo.
# - tests/JavaStockCompatibilityAudit.java: the stock classes we replace are the same as in the
#   HMI the jar was built from, so no firmware loses behaviour of its own.
# Keep the trains in step with java_jar() and train_checked() in the installer.
#
#   SKIP_JAVA_BUILD=1   use the jars in build/
set -euo pipefail
PROJECT_DIR=$(cd "$(dirname "$0")/.." && pwd)
. "$PROJECT_DIR/scripts/stock_env.sh"
stock_require jar jdk
[ -f "$STOCK_CN_JAR" ] || { echo "ERROR: no CN stock jar $STOCK_CN_JAR (see stock/README.md)"; exit 1; }
[ -n "$STOCK_JCL_JAR" ] || { echo "ERROR: no jcl.jar (see stock/README.md)"; exit 1; }
[ "${SKIP_JAVA_BUILD:-0}" = 1 ] || bash "$PROJECT_DIR/scripts/build_java.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
"$JDK/bin/javac" -cp "$ASM_LIBS" -d "$T" "$PROJECT_DIR/tests/JavaStockLinkageAudit.java" \
    "$PROJECT_DIR/tests/JavaStockCompatibilityAudit.java"

audit() {   # audit <jar> <stock it was built from> <stock of the unit>
    local jar="$PROJECT_DIR/build/$1"
    "$JDK/bin/java" -Xmx1g -cp "$T:$ASM_LIBS" JavaStockLinkageAudit "$jar" "$3" "$STOCK_JCL_JAR" \
        "$STOCK_DIR/libs/org.osgi.framework-1.10.0.jar" "$STOCK_DIR/libs/org.osgi.util.tracker-1.5.4.jar" || return 1
    [ "$2" -ef "$3" ] || "$JDK/bin/java" -Xmx1g -cp "$T:$ASM_LIBS" JavaStockCompatibilityAudit "$2" "$3" "$jar"
}

# Two at a time: each one reads a whole HMI.
rc=0; n=0; pids=()
finish() {
    local i
    for i in "${!pids[@]}"; do
        if wait "${pids[$i]}"; then echo "PASS $(cat "$T/$i.name")"; tail -n 1 "$T/$i.log"
        else rc=1; echo "FAIL $(cat "$T/$i.name")"; head -20 "$T/$i.log"; fi
    done
    pids=()
}
start() {   # start <jar> <built from> <unit>
    echo "$1 on $(basename "$3")" > "$T/$n.name"
    audit "$@" > "$T/$n.log" 2>&1 & pids[$n]=$!
    n=$((n+1))
    [ "${#pids[@]}" -lt 2 ] || finish
}
family() {   # Always check the build input, even when an override points outside trains/.
    local stock
    start "$1" "$2" "$2"
    for stock in "$STOCK_DIR/trains/$3"/*.jar; do
        [ -f "$stock" ] && [ ! "$stock" -ef "$2" ] || continue
        start "$1" "$2" "$stock"
    done
}
family carplay_hook.jar "$STOCK_JAR" base
family carplay_hook_cn.jar "$STOCK_CN_JAR" cn
finish
[ "$rc" = 0 ] || exit 1
echo "Java variants: $n jar/HMI pairs link and keep stock behaviour PASS"
