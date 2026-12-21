#!/bin/sh
# Replay the P5152 packet geometry with synthetic PCM and the shipped SCENE weights.
set -eu
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
. scripts/apac_flags.sh
src=
for f in $UPMIX_DSP_SRCS; do src="$src hook/$f"; done
cc -std=gnu99 -Wall -Wextra -Werror -pthread -DAA_UPMIX_LAB=8 -Ihook $UPMIX_DSP_CFLAGS \
    -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer \
    tests/aa_upmix_test.c aa_hook/aa_audio_probe.c $src -lm -o "$OUT/aa_upmix"
"$OUT/aa_upmix"
