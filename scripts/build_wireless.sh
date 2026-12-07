#!/bin/bash
# Build the native wireless CarPlay stack (no dongle) for QNX 6.5 ARMv7, from source.
# Ported from luka-dev/mib2q-carplay-rgi MHI2Q-2026-12-06 (scripts/build_wireless.sh).
#
#   ./scripts/build_wireless.sh
#
# Output: build/wireless/
#   btstack_graft.bin/.json   PIC Bluetooth graft, patched into the unit's own btstack on the unit
#   libsi_adapter.so          smartphone_integrator preload (SI owns the wireless CarPlay child)
#   si_startup                exec-only SI launcher (/mnt/app/root/si-wireless/smartphone_integrator)
#   dio_owner_exec            dio ownership helper (wired/wireless), used by carplay_startup.sh
#   wireless_runtime, mdns_probe, wireless_autoconf, carplay_install_prep
#   wireless-daemon           Rust iAP2 / MFi / Wi-Fi bootstrap daemon
# The Wi-Fi driver payload (deploy/wifi/runtime/) is checked in; WIFI_BLOB=1 rebuilds it from
# wireless/driver_re/ (host clang + ld.lld + python3).
#
# Toolchains: qnx65-armv7-toolchain:latest (C) and qnx65-armv7-toolchain:8.5-rust (Rust daemon),
# from https://github.com/luka-dev/qnx65-armv7-toolchain:
#     docker build --platform=linux/amd64 --target with-rust --build-arg BASE=base-8.5 \
#         -t qnx65-armv7-toolchain:8.5-rust .
# The btstack graft and the Wi-Fi payload (bare-metal ARM, clang + ld.lld + python3) build in a
# small Debian image this script creates once (mib2q-host-tools:1). Nothing touches a head unit.
set -euo pipefail

[ "$#" -eq 0 ] || { echo "usage: ./scripts/build_wireless.sh"; exit 2; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
IMG="${QNX_IMAGE:-qnx65-armv7-toolchain:latest}"
RUST_IMG="${QNX_RUST_IMAGE:-qnx65-armv7-toolchain:8.5-rust}"
OUT="$PROJECT_DIR/build/wireless"
WIFI_BLOB="${WIFI_BLOB:-0}"

# Docker Desktop on Windows (Git Bash) needs a Windows path for -v and no MSYS path
# rewriting of the container-side arguments; elsewhere both are no-ops.
DOCKER_SRC="$PROJECT_DIR"
if command -v cygpath >/dev/null 2>&1; then DOCKER_SRC="$(cygpath -m "$PROJECT_DIR")"; fi
qnx_run() {   # qnx_run <image> <bash script>
    MSYS_NO_PATHCONV=1 docker run --rm --platform=linux/amd64 \
        -v "$DOCKER_SRC":/src -w /src "$1" bash -c "$2"
}
TOOLS_IMG=mib2q-host-tools:1

for image in "$IMG" "$RUST_IMG"; do
    docker image inspect "$image" >/dev/null 2>&1 || {
        echo "ERROR: docker image '$image' not found (see the header of this script)"; exit 1; }
done
if ! docker image inspect "$TOOLS_IMG" >/dev/null 2>&1; then
    echo "--- creating $TOOLS_IMG (clang, lld, python3) ---"
    docker build --platform=linux/amd64 -q -t "$TOOLS_IMG" - > /dev/null <<'EOF'
FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends clang lld python3 && rm -rf /var/lib/apt/lists/*
EOF
fi

rm -rf "$OUT"
mkdir -p "$OUT"
echo "=== Wireless CarPlay stack (C=$IMG, Rust=$RUST_IMG) -> build/wireless ==="

echo "--- 1/6 btstack graft (PIC blob, patched on the unit) ---"
qnx_run "$TOOLS_IMG" 'python3 wireless/graft/build_universal_blob.py > /dev/null'
cp "$PROJECT_DIR/wireless/graft/out/btstack_graft.bin" "$PROJECT_DIR/wireless/graft/out/btstack_graft.json" "$OUT/"

echo "--- 2/6 SI adapter, SI launcher ---"
# Every QNX compile runs in /tmp inside the container and copies the result out: the
# SDP's 32-bit binutils fail with EOVERFLOW on some bind mounts (Docker Desktop on Windows).
qnx_run "$IMG" '
set -e
export PATH=/opt/qnx650/host/linux/x86/usr/bin:$PATH
CC=arm-unknown-nto-qnx6.5.0eabi-gcc
NM=arm-unknown-nto-qnx6.5.0eabi-nm
READELF=arm-unknown-nto-qnx6.5.0eabi-readelf
O=/tmp/w; rm -rf $O; mkdir -p $O
S=/src/wireless/si
FLAGS="-O2 -fPIC -fvisibility=hidden -std=gnu99 -Wall -Wextra -Werror -mfpu=neon -mfloat-abi=softfp -DSI_STAGE2"
OBJS=
for m in si_wire si_policy si_controller si_native si_media_watch si_envv si_runtime_guard si_adapter; do
    $CC $FLAGS -I$S -c $S/$m.c -o $O/$m.o
    OBJS="$OBJS $O/$m.o"
done
$CC $FLAGS -shared -Wl,--version-script=$S/si_adapter.map -Wl,-soname,libsi_adapter.so -o $O/libsi_adapter.so $OBJS
$NM $O/libsi_adapter.so | grep -q emutls && { echo "REJECTED: emutls in libsi_adapter.so"; exit 1; }
init=$($READELF -SW $O/libsi_adapter.so | awk "\$2==\".init_array\" {print \$6}")
[ "$init" = 000004 ] || { echo "REJECTED: libsi_adapter.so .init_array=$init"; exit 1; }
$NM -D --defined-only $O/libsi_adapter.so | awk "{print \$3}" | sort > $O/actual
printf "%s\n" spawn system open open64 \
    _ZN8servmngt11Application16reportAppRunModeEj \
    _ZN8servmngt11Application19reportSystemRunModeENS_13SystemRunModeEb \
    _ZN8servmngt11Application17setWatchdogPeriodEj | sort > $O/expected
diff -u $O/expected $O/actual || { echo "REJECTED: libsi_adapter.so exports"; exit 1; }
$CC -std=c99 -Os -Wall -Wextra -Werror \
    -DSI_STARTUP_DIR="\"/mnt/app/root/si-wireless\"" \
    -DSI_STARTUP_LOG="\"/tmp/carplay_si_startup.log\"" \
    -DSI_STARTUP_PID="\"/tmp/carplay_si.pid\"" \
    -DSI_STARTUP_STAGE2=1 $S/si_startup.c -o $O/si_startup
grep -aq /mnt/app/root/si-wireless/smartphone_integrator $O/si_startup || { echo "REJECTED: si_startup target"; exit 1; }
cp $O/libsi_adapter.so $O/si_startup /src/build/wireless/
echo "  libsi_adapter.so: exports exact, emutls=0, init_array=compiler-only; si_startup"
'

echo "--- 3/6 dio owner, runtime, mDNS probe, autoconf, install prep ---"
qnx_run "$IMG" '
set -e
export PATH=/opt/qnx650/host/linux/x86/usr/bin:$PATH
CC=arm-unknown-nto-qnx6.5.0eabi-gcc
O=/tmp/w; rm -rf $O; mkdir -p $O
I=/src/wireless/integration
$CC -std=c11 -Os -Wall -Wextra -Werror -DCARPLAY_REQUIRE_QUIESCE_ALWAYS -o $O/dio_owner_exec $I/dio_owner_exec.c -lsocket
$CC -std=c11 -Os -Wall -Wextra -Werror -o $O/wireless_runtime $I/wireless_runtime.c -lsocket
$CC -std=c11 -Os -Wall -Wextra -Werror -o $O/mdns_probe $I/mdns_probe.c -lsocket
$CC -std=c99 -Os -Wall -Wextra -Werror -o $O/wireless_autoconf $I/wireless_autoconf.c -lsqlite3 -lz -lsocket
$CC -std=c99 -Os -Wall -Wextra -Werror -o $O/carplay_install_prep $I/carplay_install_prep.c -lsocket
cp $O/dio_owner_exec $O/wireless_runtime $O/mdns_probe $O/wireless_autoconf $O/carplay_install_prep /src/build/wireless/
echo "  dio_owner_exec wireless_runtime mdns_probe wireless_autoconf carplay_install_prep"
'

echo "--- 4/6 wireless-daemon (Rust, QNX ARMv7) ---"
qnx_run "$RUST_IMG" '
set -e
export CARGO_TARGET_DIR=/tmp/target
# The SDP linker warns once per Rust object about EABI attribute 34; keep the log for failures.
/opt/rust/qnx-cargo build --manifest-path /src/wireless/daemon/Cargo.toml --bin wireless-daemon > /tmp/cargo.log 2>&1 ||
    { grep -v "Unknown EABI object attribute" /tmp/cargo.log; echo "ERROR: wireless-daemon did not build"; exit 1; }
B=/tmp/target/armv7-unknown-nto-qnx650/release/wireless-daemon
[ -f $B ] || { echo "ERROR: wireless-daemon did not build"; exit 1; }
cp $B /src/build/wireless/wireless-daemon
echo "  wireless-daemon ($(rustc --version | cut -d" " -f2-))"
'

echo "--- 5/6 Wi-Fi driver payload ---"
if [ "$WIFI_BLOB" = 1 ]; then
    qnx_run "$TOOLS_IMG" 'python3 wireless/driver_re/build_universal_wifi_blob.py > /dev/null'
    echo "  rebuilt deploy/wifi/runtime/ from wireless/driver_re/"
fi
qnx_run "$TOOLS_IMG" 'python3 - deploy/wifi/runtime <<"PY"
import hashlib, json, sys
from pathlib import Path
p = Path(sys.argv[1]); m = json.loads((p / "payload_manifest.json").read_text())
for name, key in (("wifi_code.bin", "code_sha256"), ("wifi_state.bin", "state_init_sha256")):
    if hashlib.sha256((p / name).read_bytes()).hexdigest() != m[key]:
        raise SystemExit("Wi-Fi payload SHA mismatch: " + name)
print("  wifi_code.bin / wifi_state.bin match payload_manifest.json")
PY'

echo "--- 6/6 checks ---"
chmod 755 "$OUT"/si_startup "$OUT"/libsi_adapter.so "$OUT"/dio_owner_exec "$OUT"/wireless_runtime \
    "$OUT"/mdns_probe "$OUT"/wireless_autoconf "$OUT"/carplay_install_prep "$OUT"/wireless-daemon
for f in si_startup libsi_adapter.so dio_owner_exec wireless_runtime mdns_probe wireless_autoconf \
         carplay_install_prep wireless-daemon; do
    head -c 20 "$OUT/$f" | od -An -tx1 | tr -d ' \n' | grep -q '^7f454c46010101' ||
        { echo "ERROR: $f is not an ELF32 little-endian file"; exit 1; }
done
(cd "$OUT" && ls -l | sed 1d)
echo "=== Wireless stack built ==="
