#!/bin/sh
# mods/logging_MoreIncredibleBash/mod/custom.sh on a fake card: numbered saves 001/002,
# /tmp logs and captures copied, shared-memory objects skipped, verbose marker made
# by run 1 and reported by run 2.  Every POSIX/ksh shell here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL ($1): $2"; exit 1; }
shells=
for s in /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null)" /bin/dash /bin/sh; do [ -x "$s" ] && shells="$shells $s"; done
for sh in $shells; do
    rm -rf "$T/card" "$T/src" "$T/core" "$T/errdump"; mkdir -p "$T/card" "$T/src" "$T/core" "$T/errdump"
    cp -R "$ROOT/mods/logging_MoreIncredibleBash/mod" "$T/card/"
    echo h > "$T/src/carplay_hook.log"; echo a > "$T/src/maneuver_render.log"; echo s > "$T/src/shmem_obj"
    echo 'audio.output enabled=1 opened=1 wet_frames=768' > "$T/src/aa_cluster_hook.log"
    echo 'audio.measure mode=stereo epoch=1 frames=480000 skipped_frames=0' >> "$T/src/aa_cluster_hook.log"
    for private in aa_trip carplay_manual_peer carplay_bdaddr dnsmasq.log dhcpd.leases; do echo fixture > "$T/src/$private"; done
    # HMI crash evidence (#62): j9 cores and the HMI's ErrorDumpDir, capped at 1 MB per file.
    echo j > "$T/core/j9.core.gz"; echo b > "$T/core/btstack.core.gz"; echo o > "$T/core/radio_tuner.core.gz"
    # Stock Bluetooth app crash (first wireless car test): its cores and, once, its binary.
    echo c > "$T/core/bluetooth.core.gz"; echo c1 > "$T/core/bluetooth.1.core.gz"; echo BTBIN > "$T/btapp"
    export CP_BT_APPS="$T/no-such-btapp $T/btapp"
    echo e > "$T/errdump/hmi_error_1.txt"
    dd if=/dev/zero of="$T/errdump/big.dump" bs=4096 count=300 2>/dev/null
    export CP_CORE_DIR=$T/core CP_ERRDUMP_DIR=$T/errdump CP_HOGS_WAIT=0 CP_PIDIN_WAIT=0
    # CPU capture (#hogs): stand-in hogs (runs until killed, like the unit's) and pidin.
    mkdir -p "$T/bin"
    printf '#!/bin/sh\n[ "$*" = "-i uap0 getlog" ] && echo "radio counters"\n' > "$T/bin/uaputl"
    chmod 755 "$T/bin/uaputl"
    sed "s|uaputl -i uap0|$T/bin/uaputl -i uap0|g" "$ROOT/mods/logging_MoreIncredibleBash/mod/custom.sh" > "$T/card/mod/custom.sh"
    printf '#!/bin/sh\necho "hogs-stub $*"\nwhile :; do sleep 1; done\n' > "$T/bin/hogs"
    cat > "$T/bin/pidin" <<'EOF'
#!/bin/sh
if [ "$*" = "-p dio_manager env" ]; then
    echo "1234 dio_manager AUDIO_AMP_MODE=external_512 CP_PASSPHRASE=private AUDIO_SPATIAL_ATMOS=1"
    echo "AUDIO_SPATIAL_ATMOS_MODE=passthrough AUDIO_SECRET=private"
else
    echo "pidin-stub $*"
fi
EOF
    mkdir -p "$T/rcc" "$T/mmx"
    touch "$T/rcc/amp_512"
    export CP_RCC_VERSIONS="$T/rcc/version.txt"
    printf '%s\n' 'AMP16bAPN|AMP16bAPPL|11|Bolo|420' 'AMP16bAPN|AMP16bAPPL|11|App|420' > "$T/amp.txt"
    cp "$T/amp.txt" "$CP_RCC_VERSIONS"
    echo 'Other|Device|11|App|420' >> "$CP_RCC_VERSIONS"
    export CARPLAY_AMP512_MARKERS="$T/rcc/amp_512 $T/mmx/amp_512 $T/unmounted/amp_512"
    printf '#!/bin/sh\necho "watchdog warning timeout of thread 8 [pid 151591 tid 20 - Tuner] expired"\n' > "$T/bin/on"
    chmod 755 "$T/bin/hogs" "$T/bin/pidin" "$T/bin/on"
    CP_ON=$T/bin/on CP_LOG_SRC=$T/src CP_HOGS=$T/bin/hogs CP_PIDIN=$T/bin/pidin "$sh" "$T/card/mod/custom.sh" > /dev/null || fail "$sh" "run 1"
    CP_LOG_SRC=$T/src CP_HOGS=$T/bin/no-hogs CP_PIDIN=$T/bin/no-pidin "$sh" "$T/card/mod/custom.sh" > /dev/null || fail "$sh" "run 2"
    L=$T/card/carplay_logs
    grep -qx 'radio counters' "$L/001/wireless/uap0_state.txt" || fail "$sh" "missing uap0 counters"
    A=$L/001/audio
    cmp "$T/amp.txt" "$A/amplifier.txt" || fail "$sh" "amplifier hardware inventory"
    printf '%s\n' AUDIO_AMP_MODE=external_512 AUDIO_SPATIAL_ATMOS=1 AUDIO_SPATIAL_ATMOS_MODE=passthrough |
        cmp - "$A/dio_audio_env.txt" || fail "$sh" "audio policy missing or private environment leaked"
    grep -Fxq "amp_512 present $T/rcc/amp_512" "$A/files.txt" &&
        grep -Fxq "amp_512 absent $T/mmx/amp_512" "$A/files.txt" &&
        grep -Fxq "amp_512 unavailable $T/unmounted/amp_512" "$A/files.txt" || fail "$sh" "5.1.2 marker state"
    grep -q '^RCC .*Tuner watchdog warning' "$L/001/info.txt" || fail "$sh" "missed RCC warning"
    if grep -q 'Tuner watchdog' "$L/002/info.txt"; then fail "$sh" "spurious RCC warning"; fi
    H=$L/001/hogs.txt
    grep -q '^=== hogs -n -s 1, stopped after 0 s' "$H" || fail "$sh" "hogs section missing"
    [ "$(grep -c '^pidin-stub times$' "$H")" = 2 ] && [ "$(grep -c '^=== pidin times sample' "$H")" = 2 ] \
        || fail "$sh" "pidin times not sampled twice"
    ! pgrep -f "$T/bin/hogs" >/dev/null 2>&1 || fail "$sh" "hogs left running"
    grep -q '^=== hogs not found' "$L/002/hogs.txt" && grep -q '^=== pidin not found' "$L/002/hogs.txt" \
        || fail "$sh" "missing samplers not reported"
    [ -f "$L/001/tmp/carplay_hook.log" ] && [ -f "$L/002/tmp/maneuver_render.log" ] || fail "$sh" "logs not copied"
    for capture in 001 002; do
        cmp "$T/src/aa_cluster_hook.log" "$L/$capture/tmp/aa_cluster_hook.log" || fail "$sh" "AA output log missing"
    done
    for private in tmp/aa_trip tmp/carplay_manual_peer tmp/carplay_bdaddr tmp/dnsmasq.log wireless/dhcpd.leases; do
        [ ! -e "$L/001/$private" ] && [ -f "$L/002/$private" ] || fail "$sh" "verbose selection: $private"
    done
    [ ! -e "$L/001/tmp/shmem_obj" ] || fail "$sh" "shared-memory object copied"
    [ -f "$L/001/core/j9.core.gz" ] && [ -f "$L/001/core/btstack.core.gz" ] && [ ! -e "$L/001/core/radio_tuner.core.gz" ] || fail "$sh" "j9/btstack core not copied (or a foreign core was)"
    [ -f "$L/001/core/bluetooth.core.gz" ] && [ -f "$L/001/core/bluetooth.1.core.gz" ] \
        && [ "$(cat "$L/001/core/bluetooth.bin" 2>/dev/null)" = BTBIN ] \
        || fail "$sh" "Bluetooth app cores or binary not copied"
    [ -f "$L/001/errdump/hmi_error_1.txt" ] && grep -q hmi_error_1 "$L/001/errdump_ls.txt" || fail "$sh" "HMI error dump not copied"
    [ "$(wc -c < "$L/001/errdump/big.dump" | tr -d ' ')" = 1048576 ] || fail "$sh" "error dump not capped at 1 MB"
    [ -e "$T/src/carplay_verbose" ] || fail "$sh" "no verbose marker"
    grep -q 'verbose     off' "$L/001/info.txt" && grep -q 'verbose     on' "$L/002/info.txt" || fail "$sh" "verbose state not recorded"
    # numbering continues after the highest save, even with gaps and past 008/009
    rm -rf "$L/001"; mkdir "$L/009"
    CP_LOG_SRC=$T/src "$sh" "$T/card/mod/custom.sh" > /dev/null || fail "$sh" "run 3"
    [ -d "$L/010" ] && [ ! -e "$L/001" ] || fail "$sh" "next save is not highest+1: $(ls "$L" | tr '\n' ' ')"
done
echo "logging M.I.B.: highest+1 numbering, /tmp logs, verbose marker:$shells PASS"
