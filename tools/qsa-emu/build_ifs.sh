#!/bin/bash
# Build the audio-stack IFS locally in the qnx65 Docker toolchain (no SDP VM).
set -e
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
A=${AUDI_WORKSPACE:-$HOME/Desktop/AUDI_2}
BSP=$A/Tools/bsp-qemu-arm/extract
FW=$A/Firmwares/HU/MHI2Q_US_AUG22_P5087_MU1316/extracted
OUT=$ROOT/build/qsa-emu
GAL=${QSA_GAL_LAB:-}
if [ -n "$GAL" ]; then
  case "$GAL" in 6|8) ;; *) echo "QSA_GAL_LAB must be 6 or 8" >&2; exit 2 ;; esac
  OUT=$ROOT/build/aa-route-lab-$GAL
  if [ "${QSA_STOCK_DEVA:-0}" != 0 ]; then
    echo "The GAL bench requires the matching GAL candidate" >&2
    exit 2
  fi
  for f in "$BSP"/{libc.so.3,devc-serdebug,waitfor,slogger,procnto-smp} \
           "$A/Tools/qnx-carplay-emu/build/re/startup-virt" "$FW/app/armle/sbin/io-audio" \
           "$FW/ifs2/ifs_coreservices3/lib/libasound.so.2"; do
    [ -s "$f" ] || { echo "Missing QSA guest file: $f (check AUDI_WORKSPACE)" >&2; exit 1; }
  done
  bash "$ROOT/scripts/build_aa_bench.sh" "$GAL"
fi
mkdir -p "$OUT"

# The submission-order harness drives the preferred CSD-backed output and needs
# callback recycling.  The device-topology audit instead drives one named
# virtual PCM at a time and compares the CSD traffic it causes after startup.
# Keep the established behaviour as the default.
PROBE_DEVICE=${QSA_PROBE_DEVICE:-3}
if [ -n "$GAL" ] || [ "${QSA_DEVICE_TOPOLOGY:-0}" = "1" ]; then
  MEASURE_ENV=""
  SLOG_COMMAND="sloginfo"
else
  MEASURE_ENV="QSA_SUBMIT_MEASURE=1"
  SLOG_COMMAND='display_msg "=== topology slog dump disabled ==="'
fi

# Rebuild the three task-owned binaries so this script is the complete build, not
# merely an IFS packer around whatever happened to be left in build/qsa-emu.
docker run --rm --platform=linux/amd64 -v "$ROOT":/src -w /src -e GAL="$GAL" \
  qnx65-armv7-toolchain:latest bash -c '
    export PATH=/opt/qnx650/host/linux/x86/usr/bin:$PATH
    export QNX_HOST=/opt/qnx650/host/linux/x86
    export QNX_TARGET=/opt/qnx650/target/qnx6
    set -e
    OUT=build/qsa-emu
    if [ -n "$GAL" ]; then
      OUT=build/aa-route-lab-$GAL
      cp "$OUT/gal_probe" "$OUT/qsa_probe"
    else
      qcc -O2 -Wall -Wextra -o "$OUT/qsa_probe" tools/qsa-emu/qsa_probe.c -lasound
    fi
    qcc -O2 -o "$OUT/devstub" tools/qsa-emu/devstub.c
    qcc -shared -fPIC -O2 -Wall -Wextra \
      -Wl,-soname,libcsdIpcClient.so \
      -o "$OUT/libcsdIpcClient.so" tools/qsa-emu/csd_stub.c
    qcc -shared -fPIC -O2 -Wall -Wextra -Wl,-soname,libtap.so \
      -o "$OUT/libtap.so" tools/qsa-emu/tap_preload.c
  '

# mkifs wants plain paths; stage everything into one directory so the recipe has
# no host-specific layout baked into it.
STAGE=$OUT/stage; rm -rf "$STAGE"; mkdir -p "$STAGE"
cp "$BSP/libc.so.3" "$BSP/devc-serdebug" "$BSP/waitfor" "$BSP/slogger" \
   "$BSP/procnto-smp" "$STAGE/"
# The BSP's extracted startup-virt lost its ELF header to dumpifs, so mkifs cannot
# identify it.  The emu harness keeps a properly linked one; that is the bootable
# image its own QNX guests already run.
cp "$A/Tools/qnx-carplay-emu/build/re/startup-virt" "$STAGE/"
cp "$FW/app/armle/sbin/io-audio" "$STAGE/"
# Use the PATCHED driver by default -- that is what the car runs, and the stock
# one silently reports max_voices=2 while QSA hides a channel conversion behind a
# setup readback that claims six.  QSA_STOCK_DEVA=1 selects the firmware original
# for an A/B.
if [ -n "$GAL" ]; then
  cp "$OUT/deva-ctrl-qc.so.bench" "$STAGE/deva-ctrl-qc.so"
elif [ "${QSA_STOCK_DEVA:-0}" = "1" ]; then
  cp "$FW/app/armle/lib/dll/deva-ctrl-qc.so" "$STAGE/"
  echo ">> using STOCK deva"
else
  cp "$ROOT/deploy/deva-ctrl-qc/deva-ctrl-qc.so.patched" "$STAGE/"
  echo ">> using PATCHED deva"
fi
cp "$FW/ifs2/ifs_coreservices3/lib/libasound.so.2" "$STAGE/"
if [ -n "$GAL" ]; then
  PROBE_ARGS="$GAL"
  PROBE_MESSAGE="GAL stereo / ${GAL}ch / stereo on mpl6_gal_ent"
  MUSIC=""
else
  PROBE_ARGS="$PROBE_DEVICE -1 ${QSA_PROBE_VOICES:-6}"
  PROBE_MESSAGE="drive playback device $PROBE_DEVICE: S16 in, ${QSA_PROBE_VOICES:-6} voices"
  MUSIC="/proc/boot/music6.s16=/stage/music6.s16"
  # Exactly one second of the known-good six-channel reference. qsa_probe consumes
  # 62 x 768 frames (0.992 s); the small tail guarantees the final fread is full.
  ffmpeg -nostdin -v error -y \
    -i "$ROOT/captures/broken_5_1_20260901_drive/session6_5_1_declared_order.wav" \
    -t 1 -map 0:a:0 -acodec pcm_s16le -f s16le "$STAGE/music6.s16"
fi
cp "$OUT/libcsdIpcClient.so" "$OUT/devstub" "$OUT/qsa_probe" "$OUT/libtap.so" "$STAGE/"
# The firmware was unpacked without the execute bit and mkifs copies the host
# file mode straight into the image, so procnto refuses to exec them.
chmod 755 "$STAGE"/*

sed -e "s#BSP/#/stage/#g" -e "s#OUT/#/stage/#g" \
    -e "s#FW/app/armle/sbin/#/stage/#g" \
    -e "s#FW/app/armle/lib/dll/#/stage/#g" \
    -e "s#FW/ifs2/ifs_coreservices3/lib/#/stage/#g" \
    -e "s#SDP/#/opt/qnx650/target/qnx6/armle-v7/#g" \
    -e "s#PROBE_MESSAGE#$PROBE_MESSAGE#g" \
    -e "s#PROBE_ARGS#$PROBE_ARGS#g" \
    -e "s#MUSIC_REFERENCE#$MUSIC#g" \
    -e "s#MEASURE_ENV#$MEASURE_ENV#g" \
    -e "s#TOPOLOGY_SLOG_COMMAND#$SLOG_COMMAND#g" \
    -e "s#^    startup-virt #    /stage/startup-virt #" \
    -e "s#^    procnto-smp#    /stage/procnto-smp#" \
    "$HERE/qsa.build" > "$STAGE/qsa.build"

docker run --rm --platform=linux/amd64 -v "$OUT":/out -v "$STAGE":/stage \
  qnx65-armv7-toolchain:latest bash -c '
    export PATH=/opt/qnx650/host/linux/x86/usr/bin:$PATH
    export QNX_HOST=/opt/qnx650/host/linux/x86 QNX_TARGET=/opt/qnx650/target/qnx6
    set -eo pipefail
    mkifs -v /stage/qsa.build /out/qsa.bin 2>&1 | tail -20
    ls -l /out/qsa.bin'
echo ">> $OUT/qsa.bin"
