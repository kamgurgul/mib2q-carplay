#!/bin/bash
# The Java suites (route info, MMI settings, transports, PDC) with carplay_hook_cn.jar on a CN HMI.
#
#   bash scripts/test_java_cn.sh                                    # the HMI it is built against
#   bash scripts/test_java_cn.sh stock/trains/cn/CN_MU1404_lsd.jar  # another CN HMI
#   SKIP_JAVA_BUILD=1                                               # use the jar in build/
#
# Each suite gets its own copy of the project in a temp dir: the CN jar as build/carplay_hook.jar,
# java_patch/ with the CN delta, and a build_java.sh that does nothing. They run at once; only the
# transport suite listens on a fixed port, so do not start two runs of this script together.
set -euo pipefail
PROJECT_DIR=$(cd "$(dirname "$0")/.." && pwd)
. "$PROJECT_DIR/scripts/stock_env.sh"
stock_require jar jdk
HMI=${1:-$STOCK_CN_JAR}
[ -f "$HMI" ] || { echo "ERROR: no CN stock jar $HMI (see stock/README.md)"; exit 1; }
HMI="$(cd "$(dirname "$HMI")" && pwd)/$(basename "$HMI")"
[ "${SKIP_JAVA_BUILD:-0}" = 1 ] || bash "$PROJECT_DIR/scripts/build_java.sh"
[ -f "$PROJECT_DIR/build/carplay_hook_cn.jar" ] || { echo "ERROR: build/carplay_hook_cn.jar missing"; exit 1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

project() {   # project <dir>: the copy described above
    local f
    mkdir -p "$1/build"
    for f in "$PROJECT_DIR"/*; do
        case "${f##*/}" in build|java_patch|scripts|tests|release|stock) ;; *) ln -s "$f" "$1/" ;; esac
    done
    cp -R "$PROJECT_DIR/scripts" "$PROJECT_DIR/tests" "$1/"
    java_variant_src cn "$1/java_patch"
    cp "$PROJECT_DIR/build/carplay_hook_cn.jar" "$1/build/carplay_hook.jar"
    printf '#!/bin/sh\nexit 0\n' > "$1/scripts/build_java.sh"
    # TMDeviceControl takes one argument less on CN.
    f=$1/tests/UsbAndroidAutoHandoverTest.java
    sed 's/super(null, null, null, null, null, null, null);/super(null, null, null, null, null, null);/' "$f" > "$f.cn"
    ! cmp -s "$f" "$f.cn" || { echo "ERROR: ${f##*/} changed, update test_java_cn.sh"; return 1; }
    mv "$f.cn" "$f"
}

export STOCK_DIR JDK STOCK_JAR="$HMI" STOCK_COMBINED_JAR="$HMI"
pids=()
suites=(route_info mmi_settings java_transports)   # java_transports runs test_pdc.sh too
for s in "${suites[@]}"; do project "$T/$s"; done
for s in "${suites[@]}"; do
    bash "$T/$s/scripts/test_$s.sh" > "$T/$s.log" 2>&1 & pids+=($!)
done
rc=0
for i in "${!suites[@]}"; do
    if wait "${pids[$i]}"; then echo "PASS ${suites[$i]}"
    else rc=1; echo "FAIL ${suites[$i]}"; tail -n 40 "$T/${suites[$i]}.log"; fi
done
[ "$rc" = 0 ] || exit 1
echo "Java suites with carplay_hook_cn.jar on $(basename "$HMI") PASS"
