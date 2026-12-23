#!/bin/bash
#
# Build the Android Auto cluster hook (libaa_cluster_hook.so) for QNX/ARMv7 in Docker.
#
#   ./scripts/build_aa_hook.sh
#   ./scripts/build_aa_hook.sh --upmix-lab 8   # shadow render only, separate output
#   ./scripts/build_aa_hook.sh --route-lab 8   # observe accepted GAL media writes
#
#   ./scripts/build_aa_hook.sh --output-lab 8  # opt-in J525 output, separate allowlist
# Source: aa_hook/ (adapted from wasimlhr/mib2q-android-auto-cluster, GPL-3.0-or-later).
# LD_PRELOADed into gal by aa_startup.sh. The interposer set is an exact allowlist
# (aa_hook/aa_hook.exports.map plus the selected lab exports, if any).
#
# Same image as the other native builds (qnx65-armv7-toolchain, GCC 8.5).
set -e

LAB=0
ROUTE=0
SUBDIR=build
if [ "$#" -ne 0 ]; then
    [[ "$#" == 2 && ( ( "$1" == --output-lab && "$2" == 8 ) ||
        ( ( "$1" == --upmix-lab || "$1" == --route-lab ) && ( "$2" == 6 || "$2" == 8 ) ) ) ]] ||
        { echo "usage: ./scripts/build_aa_hook.sh [--upmix-lab 6|8 | --route-lab 6|8 | --output-lab 8]"; exit 2; }
    LAB=$2
    SUBDIR=build/aa-upmix-lab-$LAB
    if [[ "$1" == --output-lab ]]; then ROUTE=2; SUBDIR=build/aa-output-lab-$LAB; fi
    if [[ "$1" == --route-lab ]]; then ROUTE=1; SUBDIR=build/aa-route-lab-$LAB; fi
fi

IMG=qnx65-armv7-toolchain:latest
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SONAME=libaa_cluster_hook.so
. "$SCRIPT_DIR/apac_flags.sh"
OUT="$PROJECT_DIR/$SUBDIR/$SONAME"
mkdir -p "$(dirname "$OUT")"

if ! docker image inspect "$IMG" >/dev/null 2>&1; then
    echo "ERROR: docker image '$IMG' not found."
    echo "Build it once from https://github.com/luka-dev/qnx65-armv7-toolchain :  ./host-scripts/qnx-run.sh build"
    exit 1
fi

echo "=== Android Auto Hook Build (Docker $IMG) ==="

# Docker Desktop on Windows (Git Bash): Windows path for -v, no MSYS rewriting of container
# arguments; elsewhere both are no-ops.
DOCKER_SRC="$PROJECT_DIR"
command -v cygpath >/dev/null 2>&1 && DOCKER_SRC="$(cygpath -m "$PROJECT_DIR")"
MSYS_NO_PATHCONV=1 docker run --rm --platform=linux/amd64 -v "$DOCKER_SRC":/src \
  -e ROUTE="$ROUTE" -e LAB="$LAB" -e SUBDIR="$SUBDIR" -e DSP_SRCS="$UPMIX_DSP_SRCS" -e DSP_FLAGS="$UPMIX_DSP_CFLAGS" "$IMG" bash -c '
  set -e
  export PATH=/opt/qnx650/host/linux/x86/usr/bin:$PATH
  export QNX_HOST=/opt/qnx650/host/linux/x86 QNX_TARGET=/opt/qnx650/target/qnx6
  CC=arm-unknown-nto-qnx6.5.0eabi-gcc
  NM=arm-unknown-nto-qnx6.5.0eabi-nm
  cd /src/aa_hook
  SRCS="aa_hook.c aa_audio_probe.c aa_tee.c aa_navxlate.c aa_trip.c aa_uiconfig.c aa_yield.c aa_focus.c aa_wireless.c"
  EXTRA=
  if [ "$LAB" != 0 ]; then
      SRCS="$SRCS aa_upmix.c"
      EXTRA="-DAA_UPMIX_LAB=$LAB -mfpu=neon -mfloat-abi=softfp -lm"
      for f in $DSP_SRCS; do
          obj=/tmp/$(basename "$f" .c).o
          $CC -std=gnu99 -fPIC -fvisibility=hidden -mfpu=neon -mfloat-abi=softfp -I/src/hook $DSP_FLAGS \
              -c "/src/hook/$f" -o "$obj"
          EXTRA="$obj $EXTRA"
      done
  fi
  MAP=/src/aa_hook/aa_hook.exports.map
  if [ "$ROUTE" != 0 ]; then
      sink=aa_route
      if [ "$ROUTE" = 2 ]; then sink=aa_output; SRCS="$SRCS aa_meter.c"; EXTRA="-DAA_OUTPUT_LAB $EXTRA"; fi
      SRCS="$SRCS $sink.c"
      EXTRA="-DAA_ROUTE_LAB $EXTRA"
      sed "/global:/r /src/aa_hook/$sink.exports" "$MAP" > /tmp/route.map
      MAP=/tmp/route.map
  fi
  # Link in the container, copy only the final ELF to the mount (see README, Windows notes).
  $CC -shared -fPIC -O2 -g -std=gnu99 -Wall -Wextra -Werror -fvisibility=hidden \
      $SRCS $EXTRA -Wl,-soname,'"$SONAME"' -Wl,--version-script="$MAP" \
      -lsocket -o /tmp/'"$SONAME"'
  awk "/global:/{g=1;next} /local:/{g=0} g{gsub(/[;[:space:]]/,\"\"); if(length) print}" \
      "$MAP" | sort > /tmp/exports_expected
  $NM -D --defined-only /tmp/'"$SONAME"' | awk "NF >= 3 { print \$3 }" | sort > /tmp/exports_actual
  diff -u /tmp/exports_expected /tmp/exports_actual || { echo "REJECTED: dynamic exports differ from the allowlist"; exit 1; }
  # emutls trap: no thread-local emutls in a preloaded library (QNX 6.5 crash).
  n=$($NM /tmp/'"$SONAME"' 2>/dev/null | grep -ci emutls || true)
  [ "$n" = "0" ] || { echo "REJECTED: $n emutls symbols present"; exit 1; }
  cp /tmp/'"$SONAME"' "/src/$SUBDIR/'"$SONAME"'"
'

test -s "$OUT"
echo "built: $OUT"
