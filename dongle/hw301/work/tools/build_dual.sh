#!/usr/bin/env bash
# Build the HW301 dual-screen (Virtual Cockpit) image from cluster_dual.c.
# No dongle shell needed: every option is baked in at compile time.
#
#   build_dual.sh [target]          target = release | release-input | optA | optA-input
#   build_dual.sh --code [target]   print the target's OTA version code, build nothing
#
#   release        -> hw301_v1180.tar  native proxy + route guidance and battery bridge + car view at phone reconnect (#68), diagnostics off
#   release-input  -> hw301_v1174.tar  Input ChaCha key diagnostic
#   optA           -> hw301_v1181.tar  same as release + logging
#   optA-input     -> hw301_v1175.tar  logging + Input key diagnostic
#
# The codes below are the only place an image version is set: scripts/build_hw301_release.sh
# (run by CI for every published release) asks for them with --code.
#
# Every target replaces the single-screen proxy boundary. Stream 111 uses
# native /info, SETUP and /command, with its own socket and encryption state.
# Builds produce images only; no flashing or device access.
set -euo pipefail
cd "$(dirname "$0")/../.."

usage() { echo "usage: $0 [--code] [release|release-input|optA|optA-input]" >&2; exit 1; }

build_step() {
  local code="$1" extra="${2:-}"
  echo "######## building dual-screen ${extra:-} -> v$code ########"
  WRAP_LIB=libCoreUtils.so \
  CHECK_SYM=AirPlayReceiverSessionSetup \
  CLUSTER_SRC=cluster_dual.c \
  CLUSTER_CFLAGS="-DCLUSTER_STEP=3 -DCLUSTER_ADVERT=3 -DSTEP_DECRYPT=1 ${extra}" \
    ./work/tools/build.sh 129 "$code"
}

print_code=0
if [ "${1:-}" = --code ]; then print_code=1; shift; fi

case "${1:-release}" in
  release)       code=1180 extra="-DCLUSTER_DIAG=0" ;;
  release-input) code=1174 extra="-DCLUSTER_DIAG=0 -DCLUSTER_KEY_INPUT=1" ;;
  optA)          code=1181 extra="" ;;
  optA-input)    code=1175 extra="-DCLUSTER_KEY_INPUT=1" ;;
  *) usage ;;
esac

if [ "$print_code" = 1 ]; then echo "$code"; exit 0; fi
build_step "$code" "$extra"
