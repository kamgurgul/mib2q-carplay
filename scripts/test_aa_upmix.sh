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
cc -std=gnu99 -Wall -Wextra -Werror -pthread -DAA_UPMIX_LAB=8 -DAA_ROUTE_LAB -Itests/mocks -Ihook $UPMIX_DSP_CFLAGS \
    -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer \
    tests/aa_route_test.c aa_hook/aa_audio_probe.c $src -lm -ldl -o "$OUT/aa_route"
"$OUT/aa_route"
python3 -I tests/test_aa_driver_lab.py
cc -std=gnu99 -Wall -Wextra -Werror -Itests/mocks \
    -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer \
    tests/aa_bench_test.c -o "$OUT/aa_bench"
"$OUT/aa_bench" > "$OUT/bench.log" || { cat "$OUT/bench.log"; exit 1; }
echo "aa_bench_test: stereo recovery, markers, metadata and failure paths PASS"
cc -std=gnu99 -Wall -Wextra -Werror -pthread -DAA_UPMIX_LAB=8 -DAA_ROUTE_LAB -DAA_OUTPUT_LAB \
    "-DAA_OUTPUT_POLICY=\"$OUT/policy\"" "-DAA_OPTIONS_DIR=\"$OUT/\"" -Itests/mocks -Ihook $UPMIX_DSP_CFLAGS \
    -fsanitize=address,undefined -fno-sanitize-recover=undefined -fno-omit-frame-pointer \
    tests/aa_output_test.c aa_hook/aa_audio_probe.c aa_hook/aa_meter.c $src -lm -ldl -o "$OUT/aa_output"
"$OUT/aa_output"
cc -std=gnu99 -Wall -Wextra -Werror -pthread -fsanitize=address,undefined -fno-sanitize-recover=undefined \
    tests/aa_meter_test.c -lm -o "$OUT/aa_meter"
"$OUT/aa_meter"
