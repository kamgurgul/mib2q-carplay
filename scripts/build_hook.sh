#!/bin/bash
# Build the CarPlay LD_PRELOAD hook (libcarplay_hook.so + libcarplay_apac.so) for QNX/ARMv7 in Docker.
#
# Uses the self-contained image `qnx65-armv7-toolchain`
# (https://github.com/luka-dev/qnx65-armv7-toolchain, GCC 8.5).  The hook links only -lz -lsocket (both in the SDP),
# plus, for wireless CarPlay, Opus built here from the pinned xiph.org release.
#
#   ./scripts/build_hook.sh                        # the one production image (wired + wireless + audio)
#   HOOK_WIRELESS=0 ./scripts/build_hook.sh        # wired only: no wireless module, seams or bridge
#   HOOK_AUDIO=0 ./scripts/build_hook.sh           # no type-103 audio module (stock CarPlay audio)
#   LOG_RGD_PACKET_RAW=1 ./scripts/build_hook.sh   # + raw RGD packet hex dumps
#
# Wireless CarPlay (luka-dev MHI2Q-2026-12-06): hook/wireless, the receiver bridge
# (wireless/receiver_bridge) and the AirPlay/HTTP seams.  Every wireless part is inert unless
# carplay_startup.sh runs dio_manager in wireless owner mode (CARPLAY_DIO_OWNER_MODE=wireless).
# Pairing is hook/wireless/pairing_oss.c (Monocypher), not upstream's AccessorySDK build.
#
# Audio (luka-dev hook/audio: Spatial Audio, Dolby Atmos, UpMix): the type-103 module and its
# QSA/AirPlay audio interposers, plus the optional APAC decoder libcarplay_apac.so, dlopen'd
# only for an enabled buffered Spatial stream (no DT_NEEDED edge).  It is C++ with a C seam,
# linked with gcc so libstdc++ (absent on the unit) never lands in DT_NEEDED.  Every sample
# path is inert unless carplay_startup.sh exports AUDIO_EXTERNAL_AMP=1 (installer: external
# amplifier and patched deva-ctrl-qc.so).
#
# NOTE: this is GCC 8.5, not the stock QNX 4.4.2.  The hook uses no __thread
# (verified) so the emutls trap does not apply; the build asserts emutls==0 below.
set -e

[ "$#" -eq 0 ] || { echo "usage: [HOOK_WIRELESS=0] [HOOK_AUDIO=0] ./scripts/build_hook.sh"; exit 2; }

IMG=qnx65-armv7-toolchain:latest
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT="$PROJECT_DIR/build/libcarplay_hook.so"
mkdir -p "$(dirname "$OUT")"

# One production image: logging compiled in, WARN only, INFO behind carplay_verbose.
# The old LOG=0 variant is gone.
[ "${LOG:-}" = 0 ] && { echo "LOG=0 is gone: the hook always logs WARN; touch carplay_verbose for more"; exit 1; }
LOG_RGD_PACKET_RAW="${LOG_RGD_PACKET_RAW:-0}"
[[ "$LOG_RGD_PACKET_RAW" == "0" || "$LOG_RGD_PACKET_RAW" == "1" ]] || { echo "Invalid LOG_RGD_PACKET_RAW"; exit 1; }
HOOK_WIRELESS="${HOOK_WIRELESS:-1}"
[[ "$HOOK_WIRELESS" == "0" || "$HOOK_WIRELESS" == "1" ]] || { echo "Invalid HOOK_WIRELESS (0|1)"; exit 1; }

# HOOK_AUDIO=1 builds the type-103 audio module and libcarplay_apac.so.  Whether it touches any
# sample is decided on the unit, from the amplifier and audio driver the installer found.
HOOK_AUDIO="${HOOK_AUDIO:-1}"
[[ "$HOOK_AUDIO" == "0" || "$HOOK_AUDIO" == "1" ]] || { echo "Invalid HOOK_AUDIO (0|1)"; exit 1; }
# The one definition of the APAC decoder and upmix DSP compiler flags.
. "$SCRIPT_DIR/apac_flags.sh"
CFLAGS_EXTRA="-D__QNX__ -DHOOK_WIRELESS=$HOOK_WIRELESS -DHOOK_AUDIO=$HOOK_AUDIO"
# CARPLAY_WIRELESS_ALT: the wireless module admits stream 111 (cluster) and derives its key;
# libaltscreen111_mhi2q.so takes it through hook/wireless/altscreen_bridge.c.
[ "$HOOK_WIRELESS" = 1 ] && CFLAGS_EXTRA="$CFLAGS_EXTRA -DCARPLAY_WIRELESS_ALT=1"
[ "$LOG_RGD_PACKET_RAW" == "1" ] && CFLAGS_EXTRA="$CFLAGS_EXTRA -DRGD_TRACE_RAW_FULL=1" && echo "RGD raw packet logging ENABLED"

if ! docker image inspect "$IMG" >/dev/null 2>&1; then
    echo "ERROR: docker image '$IMG' not found."
    echo "Build it once from https://github.com/luka-dev/qnx65-armv7-toolchain :  ./host-scripts/qnx-run.sh build"
    exit 1
fi

# Docker Desktop on Windows (Git Bash) needs a Windows path for -v and no MSYS path rewriting
# of the container-side arguments; elsewhere both are no-ops.
DOCKER_SRC="$PROJECT_DIR"
if command -v cygpath >/dev/null 2>&1; then DOCKER_SRC="$(cygpath -m "$PROJECT_DIR")"; fi

# ---- Opus 1.5.2 (fixed point, PIC) for the wireless audio converter ----------------------
OPUS_VERSION=1.5.2
OPUS_SHA256=65c1d2f78b9f2fb20082c38cbe47c951ad5839345876e46941612ee87f9a7ce1
CODECS="$PROJECT_DIR/build/wireless-codecs"
if [ "$HOOK_WIRELESS" = 1 ]; then
    mkdir -p "$CODECS"
    TARBALL="$CODECS/opus-$OPUS_VERSION.tar.gz"
    if [ ! -f "$TARBALL" ]; then
        echo "Fetching Opus $OPUS_VERSION ..."
        curl -fsSL -o "$TARBALL.download" "https://downloads.xiph.org/releases/opus/opus-$OPUS_VERSION.tar.gz"
        mv "$TARBALL.download" "$TARBALL"
    fi
    if command -v sha256sum >/dev/null 2>&1; then
        ACTUAL_SHA256="$(sha256sum "$TARBALL" | awk '{print $1}')"
    else
        ACTUAL_SHA256="$(shasum -a 256 "$TARBALL" | awk '{print $1}')"
    fi
    [ "$ACTUAL_SHA256" = "$OPUS_SHA256" ] || { echo "ERROR: Opus source SHA-256 mismatch"; exit 1; }
    STAMP="opus=$OPUS_VERSION src=$OPUS_SHA256 img=$(docker image inspect --format '{{.Id}}' "$IMG") flags=pic-fixed-noasm-neon-softfp"
    if [ ! -f "$CODECS/opus-qnx/libopus.a" ] || [ "$(cat "$CODECS/opus-qnx/stamp" 2>/dev/null)" != "$STAMP" ]; then
        echo "Building Opus $OPUS_VERSION for QNX ..."
        rm -rf "$CODECS/opus-qnx"
        MSYS_NO_PATHCONV=1 docker run --rm --platform=linux/amd64 -v "$DOCKER_SRC":/src "$IMG" bash -ec "
            export PATH=/opt/qnx650/host/linux/x86/usr/bin:\$PATH
            export QNX_HOST=/opt/qnx650/host/linux/x86 QNX_TARGET=/opt/qnx650/target/qnx6
            export CC=arm-unknown-nto-qnx6.5.0eabi-gcc AR=arm-unknown-nto-qnx6.5.0eabi-ar RANLIB=arm-unknown-nto-qnx6.5.0eabi-ranlib
            export CFLAGS='-O2 -fPIC -mno-unaligned-access -mfpu=neon -mfloat-abi=softfp'
            cd /tmp && tar xzf /src/build/wireless-codecs/opus-$OPUS_VERSION.tar.gz && mkdir b && cd b
            ../opus-$OPUS_VERSION/configure --host=arm-unknown-nto-qnx6.5.0eabi --enable-static --disable-shared \
                --enable-fixed-point --disable-doc --disable-extra-programs --disable-rtcd --disable-intrinsics \
                --disable-asm > /tmp/opus-configure.log 2>&1 || { tail -30 /tmp/opus-configure.log; exit 1; }
            make -j4 > /tmp/opus-make.log 2>&1 || { tail -30 /tmp/opus-make.log; exit 1; }
            mkdir -p /src/build/wireless-codecs/opus-qnx/include
            cp .libs/libopus.a /src/build/wireless-codecs/opus-qnx/
            cp ../opus-$OPUS_VERSION/include/*.h /src/build/wireless-codecs/opus-qnx/include/
            cp ../opus-$OPUS_VERSION/COPYING /src/build/wireless-codecs/opus-qnx/COPYING"
        echo "$STAMP" > "$CODECS/opus-qnx/stamp"
    fi
fi

echo "=== CarPlay Hook Build (Docker $IMG, wireless=$HOOK_WIRELESS, audio=$HOOK_AUDIO) ==="

MSYS_NO_PATHCONV=1 docker run --rm --platform=linux/amd64 -v "$DOCKER_SRC":/src -e HOOK_AUDIO="$HOOK_AUDIO" -e HOOK_WIRELESS="$HOOK_WIRELESS" "$IMG" bash -c '
  set -e
  export PATH=/opt/qnx650/host/linux/x86/usr/bin:$PATH
  export QNX_HOST=/opt/qnx650/host/linux/x86 QNX_TARGET=/opt/qnx650/target/qnx6
  CC=arm-unknown-nto-qnx6.5.0eabi-gcc
  NM=arm-unknown-nto-qnx6.5.0eabi-nm
  READELF=arm-unknown-nto-qnx6.5.0eabi-readelf
  CXX=arm-unknown-nto-qnx6.5.0eabi-g++
  OBJ=/tmp/hookobj
  rm -rf $OBJ; mkdir -p $OBJ
  fail() { echo "REJECTED: $*"; exit 1; }
  DSP_OBJS=""
  rm -f /src/build/libcarplay_apac.so
  if [ "$HOOK_AUDIO" = 1 ]; then
    # The APAC decoder port and its C shim (flags: scripts/apac_flags.sh).
    CXXFLAGS="'"$APAC_CXXFLAGS_NOINC"' -I/src/apac_decoder/include -I/src/hook/audio"
    for f in /src/apac_decoder/src/*.cpp /src/hook/audio/apac_bridge.cpp; do
        $CXX $CXXFLAGS -c "$f" -o "$OBJ/cxx_$(basename "$f" .cpp).o"
    done
    echo "  compiled $(ls $OBJ/cxx_*.o | wc -l | tr -d " ") APAC decoder objects"
    # Optional decoder library. One versioned C function table is its only
    # contract with libcarplay_hook.so.
    APAC_SO=$OBJ/libcarplay_apac.so
    $CC -shared -fPIC -O2 $OBJ/cxx_*.o -o $APAC_SO \
        -Wl,--gc-sections -Wl,-soname,libcarplay_apac.so -lm
    n=$($NM $APAC_SO 2>/dev/null | grep -ci emutls || true)
    [ "$n" = "0" ] || fail "APAC: $n emutls symbols present"
    n=$($NM $APAC_SO 2>/dev/null | grep -cE "__cxa_throw|__cxa_allocate_exception|__gxx_personality|_ZTI|_ZTS|_ZTV" || true)
    [ "$n" = "0" ] || fail "APAC: $n exception/RTTI symbols"
    n=$($NM -D --undefined-only $APAC_SO 2>/dev/null | grep -cE "_Znw|_Zna|_ZdlPv|_ZdaPv|__cxa_guard|_ZSt|_ZNSt" || true)
    [ "$n" = "0" ] || fail "APAC: $n C++ runtime/STL symbols"
    n=$($READELF -d $APAC_SO | grep -c libstdc || true)
    [ "$n" = "0" ] || fail "APAC links libstdc++"
    init_size=$($READELF -W -S $APAC_SO | awk "\$2 == \".init_array\" { print \$6 }")
    [ "$init_size" = "000004" ] || fail "APAC: .init_array size=$init_size (expected compiler-only 000004)"
    n=$($NM -D $APAC_SO | grep -c " T spa_apac_codec_get_api" || true)
    [ "$n" = "1" ] || fail "APAC: versioned C API export missing/duplicated"
    cp "$APAC_SO" /src/build/libcarplay_apac.so
    echo "  built build/libcarplay_apac.so (emutls=0 exceptions=0 rtti=0 stl=0)"
  fi
  cd /src/hook
  SRCS="framework/logging.c framework/state_trace.c framework/signal_guard.c framework/bus.c \
        framework/iap2_protocol.c framework/hook_framework.c \
        routeguidance/rgd_tlv.c routeguidance/rgd_hook.c coverart/jpeg_safety.c coverart/coverart_stream.c coverart/coverart_hook.c applinks/applinks_hook.c \
        altzoom/altzoom_hook.c telephony/tel_hook.c vehicle/vehicle_hook.c mapsprofile/maps_profile.c media/media_nav_hook.c \
        main.c"
  if [ "$HOOK_AUDIO" = 1 ] || [ "$HOOK_WIRELESS" = 1 ]; then
      SRCS="$SRCS framework/airplay_seams.c audio/aac_bridge.c"
  fi
  WIRELESS_LIBS=""
  INCLUDES="-I."
  if [ "$HOOK_WIRELESS" = 1 ]; then
      # AirPlay/HTTP seams, the wireless module, pairing (Monocypher), the AAC converter and
      # the receiver bridge (one wrapper per wireless/receiver_bridge source).
      SRCS="$SRCS framework/http210_seams.c \
            wireless/stock210_abi.c wireless/wireless_hook.c wireless/media.c wireless/mainhigh_control.c \
            wireless/iap_channel.c wireless/advertisement.c wireless/audio_codec.c wireless/audio_queue.c \
            wireless/audio_stream.c wireless/pairing_oss.c wireless/pairing_crypto.c \
            wireless/monocypher/monocypher.c wireless/monocypher/monocypher-ed25519.c \
            wireless/dio_bridge_capture.c wireless/dio_bridge_control.c wireless/dio_bridge_property.c \
            wireless/dio_bridge_si_transport.c wireless/dio_bridge_now_playing.c wireless/dio_bridge_si_state.c \
            wireless/dio_bridge_si_location.c wireless/altscreen_bridge.c"
      INCLUDES="$INCLUDES -I/src/build/wireless-codecs/opus-qnx/include"
      WIRELESS_LIBS="/src/build/wireless-codecs/opus-qnx/libopus.a"
  fi
  if [ "$HOOK_AUDIO" = 1 ]; then
      SRCS="$SRCS audio/spatial_downmix.c audio/apap_crypto.c audio/apap_lifecycle.c \
            audio/apac_codec_loader.c audio/audio_hook.c audio/upmix_level.c"
      # The upmix DSP (per-period realtime work) gets its own optimisation flags.
      DSP_CFLAGS="-fPIC -O2 -std=gnu99 -fvisibility=hidden -fdata-sections -ffunction-sections \
                  -mfpu=neon -mfloat-abi=softfp '"$CFLAGS_EXTRA"' -I. '"$UPMIX_DSP_CFLAGS"'"
      for f in '"$UPMIX_DSP_SRCS"'; do
          o=$OBJ/dsp_$(basename "$f" .c).o
          $CC $DSP_CFLAGS -c "$f" -o "$o"
          DSP_OBJS="$DSP_OBJS $o"
      done
  fi
  $CC -shared -fPIC -O2 -std=gnu99 -fvisibility=hidden -fdata-sections -ffunction-sections \
      -mfpu=neon -mfloat-abi=softfp '"$CFLAGS_EXTRA"' \
      $INCLUDES $SRCS $DSP_OBJS $WIRELESS_LIBS -o /tmp/libcarplay_hook.so -Wl,--gc-sections \
      -Wl,--version-script=/src/hook/carplay_hook.exports.map -lz -lsocket -lm
  cp /tmp/libcarplay_hook.so /src/build/libcarplay_hook.so
  # The LD_PRELOAD ABI is an exact allowlist: hidden-by-default compilation plus
  # the version script, checked against what actually landed in .dynsym.
  awk "/global:/{g=1;next} /local:/{g=0} g{gsub(/[;[:space:]]/,\"\"); if(length) print}" \
      /src/hook/carplay_hook.exports.map | sort > /tmp/exports_expected
  if [ "$HOOK_AUDIO" = 0 ]; then
      grep -Ev "^(AudioSession|AudioStream|AirTunesServer_|AirPlayReceiverServerPlatformCopyProperty|snd_pcm_|_ZN3dio)" /tmp/exports_expected > /tmp/no_audio
      mv /tmp/no_audio /tmp/exports_expected
  fi
  if [ "$HOOK_WIRELESS" = 0 ]; then
      pat="CinemoCreateIAP|_ZN12NmeTransport|_ZN14NmeIAP2Message|_ZNK14NmeIAP2Message|AirPlayReceiverSessionRequestUI"
      if [ "$HOOK_AUDIO" = 1 ]; then
          pat="$pat|AirPlayCopyServerInfo|AirPlayReceiverSession(Control|Setup|TearDown)|AirPlayAudioFormatToASBD|AudioSession|AudioStream|AirTunesServer_|AirPlayReceiverServerPlatformCopyProperty|snd_pcm_|_ZN3dio"
      fi
      grep -E "^($pat)" /tmp/exports_expected > /tmp/exports_expected_wired
      mv /tmp/exports_expected_wired /tmp/exports_expected
  fi
  # nm reads a container-local copy: on some bind mounts (Docker Desktop on Windows)
  # it cannot read the file in place and both checks would fail or pass blindly.
  cp /tmp/libcarplay_hook.so /tmp/check_hook.so
  $NM -D --defined-only /tmp/check_hook.so | awk "NF >= 3 { print \$3 }" | sort > /tmp/exports_actual
  diff -u /tmp/exports_expected /tmp/exports_actual || { echo "REJECTED: dynamic exports differ from the allowlist"; exit 1; }
  # emutls trap: the hook must never carry thread-local emutls (QNX 6.5 crash).
  n=$($NM /tmp/check_hook.so | grep -ci emutls || true)
  [ "$n" = "0" ] || { echo "REJECTED: $n emutls symbols present"; exit 1; }
  init_size=$($READELF -W -S /tmp/check_hook.so | awk "\$2 == \".init_array\" { print \$6 }")
  [ "$init_size" = "000004" ] || { echo "REJECTED: .init_array size=$init_size (expected compiler-only 000004)"; exit 1; }
  n=$($NM -an /tmp/check_hook.so | grep -cE "rgd_module_(init|fini)" || true)
  [ "$n" = "0" ] || { echo "REJECTED: $n eager RGD constructor/destructor symbols"; exit 1; }
  # No C++ runtime: the head unit has no libstdc++ for this library.
  n=$($READELF -d /tmp/check_hook.so | grep -c libstdc || true)
  [ "$n" = "0" ] || { echo "REJECTED: the hook links libstdc++"; exit 1; }
  n=$($NM -D --undefined-only /tmp/check_hook.so | grep -cE "_Znw|_Zna|_ZdlPv|_ZdaPv|__cxa_guard|_ZSt|_ZNSt" || true)
  [ "$n" = "0" ] || fail "$n C++ runtime/STL symbols in the hook"
  # libcarplay_apac.so is opened with dlopen on demand: never a load-time dependency.
  n=$($READELF -d /tmp/check_hook.so | grep -c libcarplay_apac || true)
  [ "$n" = "0" ] || fail "the hook has a hard dependency on libcarplay_apac"
  n=$($NM -D /tmp/check_hook.so | grep -cE " T snd_pcm_(open_name|plugin_params|plugin_setup|plugin_write|close)$" || true)
  if [ "$HOOK_AUDIO" = 1 ]; then
      [ "$n" = "5" ] || fail "QSA bridge exports=$n (expected open/params/setup/write/close)"
  else
      [ "$n" = "0" ] || fail "audio-less build still exports $n QSA symbols"
  fi
  if [ "$HOOK_WIRELESS" = 1 ]; then
      # Upstream scripts/build_hook_wireless.sh: the merged receiver bridge keeps its helpers
      # private and carries no capture-only / QEMU lab code.
      all=$($NM /tmp/check_hook.so | awk "{ print \$NF }")
      for symbol in mhi2q_bridge_on_manager mhi2q_si_transport_install mhi2q_si_state_install \
                    mhi2q_si_location_install mhi2q_now_playing_submit mhi2q_property_handoff_quiesce; do
          echo "$all" | grep -qx "$symbol" || { echo "REJECTED: receiver-bridge function $symbol is missing"; exit 1; }
      done
      lab=$(echo "$all" | grep -iE "qemu|^mhi2q_lab_|^mhi2q_probe_alt_video$|^OMX_|^video_omx_|^si_qemu_" || true)
      [ -z "$lab" ] || { echo "REJECTED: lab-only symbols in the production hook: $lab"; exit 1; }
      n=$($NM -D --undefined-only /tmp/check_hook.so | grep -cE " (cp280_|xpc_)" || true)
      [ "$n" = "0" ] || { echo "REJECTED: $n AccessorySDK symbols referenced"; exit 1; }
      strings /tmp/check_hook.so | grep -q "SI-bound wireless transport installed" || { echo "REJECTED: SI transport adapter missing"; exit 1; }
      echo "  wireless: seams + receiver bridge exported, internals hidden, lab code absent"
  fi
  echo "  built build/libcarplay_hook.so (emutls=0 init_array=compiler-only, $(wc -l < /tmp/exports_actual | tr -d " ") exports)"
  # nav_boost: carplay_monitor.sh raises native navigation during a power-on session.
  $CC -O2 -std=gnu99 -Wall -Werror /src/navboost/nav_boost.c -o /tmp/nav_boost
  cp /tmp/nav_boost /src/build/nav_boost
  echo "  built build/nav_boost"
'
[ "$HOOK_WIRELESS" = 1 ] && cp "$CODECS/opus-qnx/COPYING" "$PROJECT_DIR/build/opus-LICENSE.txt"

echo ""
echo "Compiled: $OUT"
ls -lh "$OUT"
