#!/bin/sh
# The installer's audio stage (Spatial Audio, UpMix) in a sandbox: /mnt redirected into a temp
# dir, mount a no-op, a fake M.I.B. micropython standing in for binpatch.py (state by content:
# stock / 6ch / 512), a stub RCC E2P read for the amplifier coding.
#   - external amplifier: 6ch driver patched in (stock backup), AUDIO_AMP_MODE=external; again: kept;
#   - internal amplifier: driver left stock, no backup, AUDIO_AMP_MODE=stock;
#   - upgraded 5.1.2 amplifier (SWDL marker): 8ch driver + Speaker_cal.acdb, external_512; marker
#     gone: back to 6ch from the stock backup and the stock acdb;
#   - coding unreadable after an external install: the patched driver stays, internal;
#   - no micropython / a release without binpatch.py: driver untouched;
#   - uninstall (install mod and the standalone uninstaller): driver, acdb back to stock, audio
#     files and carplay_audio.env gone;
#   - carplay_startup.sh's audio block: the AUDIO_* exports for each mode, stock for anything else.
# Runs under every POSIX/ksh shell available here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# The unit's firmware train (MHI2Q_ER_AUG22_P5152) as RCC's E2P read prints it.
export E2P_TRAIN_READ="echo 0x03A0 4D 48 49 32 51 5F 45 52 5F 41 55 47 32 32 5F 50 35 31 35 32"
S=$T/none
fail() { echo "FAIL ($1): $2"; [ -f "$S/out.log" ] && cat "$S/out.log"; exit 1; }

ASSETS="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh carplay_hook.jar"
AUDIO_ASSETS="libcarplay_apac.so scene_masknet_c.bin carplay_badge_20.png carplay_badge_51.png carplay_dolby_atmos.png"

cat > "$T/fake_mp" <<'EOF'
#!/bin/sh
# Fake M.I.B. micropython running binpatch.py <target> <in> <out>: 0 written, 3 already, 1 unknown.
while [ $# -gt 0 ]; do case $1 in -X) shift 2 ;; *) break ;; esac; done
shift; target=$1; in=$(cat "$2" 2>/dev/null); out=$3
echo "$target $in" >> "$FAKE_MP_LOG"
case "$target:$in" in
    deva:stock-deva) echo 6ch > "$out"; exit 0 ;;
    deva:6ch) exit 3 ;;
    deva_512:stock-deva|deva_512:6ch) echo 512 > "$out"; exit 0 ;;
    deva_512:512) exit 3 ;;
    gal_512:512) echo gal512 > "$out"; exit 0 ;;
    acdb_512:stock-acdb) echo acdb512 > "$out"; exit 0 ;;
    acdb_512:acdb512) exit 3 ;;
esac
exit 1
EOF
printf '#!/bin/sh\n[ -n "$FAKE_AMP" ] && echo "0x00FC $FAKE_AMP"\nexit 0\n' > "$T/e2p"
chmod 755 "$T/fake_mp" "$T/e2p"

unit() {   # $1 sandbox: a stock unit + a release with the audio stage on the card
    S=$1; rm -rf "$S"; mkdir -p "$S/mod/carplay" "$S/mnt/system/etc/eso/production" "$S/mnt/system/etc/acdb/mmx2_8064" \
        "$S/mnt/app/armle/lib/dll" "$S/mnt/app/root" "$S/mnt/app/eso/hmi/lsd/images" "$S/swdl"
    for a in $ASSETS $AUDIO_ASSETS; do echo "$a" > "$S/mod/carplay/$a"; done
    printf '{\n  "exec": "carplay_startup.sh"\n}\n' > "$S/mod/carplay/carplay_child.json"
    printf '{\n    "children": {\n        "carplay": {\n            "exec": "dio_manager"\n        }\n    }\n}\n' \
        > "$S/mnt/system/etc/eso/production/smartphone_integrator.json"
    printf '        "MessagesSentByAccessory":["0x5000"],\n        "MessagesReceivedFromDevice":["0x5001"],\n' \
        > "$S/mnt/system/etc/eso/production/dio_manager.json"
    echo stock-deva > "$S/mnt/app/armle/lib/dll/deva-ctrl-qc.so"
    echo stock-acdb > "$S/mnt/system/etc/acdb/mmx2_8064/Speaker_cal.acdb"
    echo "# binpatch.py" > "$S/mod/carplay/binpatch.py"
    for m in install uninstall; do
        mkdir -p "$S/$m"
        sed -e "s#/mnt/#$S/mnt/#g" -e 's#^\( *\)mount -uw#\1: mount -uw#' -e 's/do sleep 1; i=/do sleep 0.1; i=/' \
            "$ROOT/mods/${m}_MoreIncredibleBash/mod/custom.sh" > "$S/$m/custom.sh"
    done
    cp -R "$S/mod/carplay" "$S/install/carplay"
}
run() {   # $1 shell, $2 amplifier coding byte (02 external, 01 internal, empty unreadable), $3 action, [$4 micropython]
    FAKE_AMP=$2 FAKE_MP_LOG=$S/mp.log CARPLAY_MICROPYTHON=${4-$T/fake_mp} E2P_AMP_READ=$T/e2p \
        CARPLAY_AMP512_MARKERS="$S/swdl/amp_512" CARPLAY_SAVE_WAIT=0 \
        "$1" "$S/install/custom.sh" "$3" > "$S/out.log" 2>&1 || fail "$1 $2" "$3 returned non-zero"
}
is() { [ "$(cat "$1" 2>/dev/null)" = "$2" ]; }
DEVA=mnt/app/armle/lib/dll/deva-ctrl-qc.so
ACDB=mnt/system/etc/acdb/mmx2_8064/Speaker_cal.acdb
ENVF=mnt/app/root/hooks/carplay_audio.env
mode_is() { grep -qx "export AUDIO_AMP_MODE=$1" "$S/$ENVF"; }
stock_audio() {   # $1 shell, $2 what: driver and acdb stock, no backup, no audio file left
    is "$S/$DEVA" stock-deva && is "$S/$ACDB" stock-acdb || fail "$1" "$2: driver/acdb not stock"
    [ ! -e "$S/$DEVA.carplay-stock" ] && [ ! -e "$S/$ACDB.carplay-stock" ] || fail "$1" "$2: backup left"
    [ ! -e "$S/$ENVF" ] && [ ! -e "$S/mnt/app/root/hooks/libcarplay_apac.so" ] &&
        [ ! -e "$S/mnt/app/root/hooks/scene_masknet_c.bin" ] &&
        [ ! -e "$S/mnt/app/eso/hmi/lsd/images/carplay_badge_20.png" ] &&
        [ ! -e "$S/mnt/app/eso/hmi/lsd/images/carplay_badge_51.png" ] &&
        [ ! -e "$S/mnt/app/eso/hmi/lsd/images/carplay_dolby_atmos.png" ] || fail "$1" "$2: audio files left"
}

# These mods ship independently, including as individual GEM actions.
for m in install uninstall; do
    sed -n '/^# BEGIN shared audio rollback/,/^# END shared audio rollback/p' \
        "$ROOT/mods/${m}_MoreIncredibleBash/mod/custom.sh" > "$T/$m.restore"
done
cmp "$T/install.restore" "$T/uninstall.restore"

reject_install() {
    if FAKE_AMP=02 FAKE_MP_LOG=$S/mp.log CARPLAY_MICROPYTHON=${3-$T/fake_mp} E2P_AMP_READ=$T/e2p \
        CARPLAY_AMP512_MARKERS="$S/swdl/amp_512" CARPLAY_SAVE_WAIT=0 \
        "$1" "$S/install/custom.sh" install > "$S/out.log" 2>&1; then
        fail "$1" "unexpected success: $2"
    fi
}

shells=
for s in /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null)" /bin/dash /bin/sh; do
    [ -n "$s" ] && [ -x "$s" ] && case " $shells " in *" $s "*) ;; *) shells="$shells $s" ;; esac
done
[ -n "$shells" ] || { echo "no shell"; exit 1; }
for sh in $shells; do
    # External amplifier: 6ch driver, stock backup, audio files installed, external.
    unit "$T/ext"
    run "$sh" 02 install
    is "$S/$DEVA" 6ch && is "$S/$DEVA.carplay-stock" stock-deva || fail "$sh" "external: driver not patched"
    is "$S/$ACDB" stock-acdb && [ ! -e "$S/$ACDB.carplay-stock" ] || fail "$sh" "external 5.1 touched the acdb"
    mode_is external || fail "$sh" "external not recorded"
    for a in libcarplay_apac.so scene_masknet_c.bin; do is "$S/mnt/app/root/hooks/$a" "$a" || fail "$sh" "$a not installed"; done
    for a in carplay_badge_20.png carplay_badge_51.png carplay_dolby_atmos.png; do
        is "$S/mnt/app/eso/hmi/lsd/images/$a" "$a" || fail "$sh" "$a not installed"
    done
    run "$sh" 02 install
    is "$S/$DEVA" 6ch && is "$S/$DEVA.carplay-stock" stock-deva && mode_is external || fail "$sh" "external reinstall"
    # Coding unreadable on a later install: the patched driver stays, no sample processing.
    run "$sh" "" install
    is "$S/$DEVA" 6ch && mode_is internal || fail "$sh" "unreadable coding after external"
    run "$sh" 02 install
    # Upgraded J525: 8ch driver and acdb from stock; marker gone: back to 6ch and the stock acdb.
    : > "$S/swdl/amp_512"
    run "$sh" 02 install
    is "$S/$DEVA" 512 && is "$S/$ACDB" acdb512 && is "$S/$ACDB.carplay-stock" stock-acdb || fail "$sh" "5.1.2 not patched in"
    is "$S/$DEVA.carplay-stock" stock-deva && mode_is external_512 || fail "$sh" "5.1.2 not recorded"
    run "$sh" 02 install
    is "$S/$DEVA" 512 && mode_is external_512 || fail "$sh" "5.1.2 reinstall"
    run "$sh" "" install
    is "$S/$DEVA" 512 && mode_is external_512 || fail "$sh" "unreadable coding dropped 5.1.2"
    rm "$S/swdl/amp_512"
    run "$sh" 02 install
    is "$S/$DEVA" 6ch && is "$S/$ACDB" stock-acdb && mode_is external || fail "$sh" "back from 5.1.2 to 5.1"
    is "$S/$DEVA.carplay-stock" stock-deva || fail "$sh" "stock backup lost on the way back"
    # A firmware update put a stock driver back: patched again, backup taken again.
    echo stock-deva > "$S/$DEVA"; echo old-stock > "$S/$DEVA.carplay-stock"
    run "$sh" 02 install
    is "$S/$DEVA" 6ch && is "$S/$DEVA.carplay-stock" stock-deva || fail "$sh" "stale backup after firmware update"
    run "$sh" 02 uninstall
    stock_audio "$sh" "install mod uninstall"
    # The standalone uninstaller restores the same files.
    run "$sh" 02 install
    FAKE_MP_LOG=$S/mp.log "$sh" "$S/uninstall/custom.sh" > "$S/out.log" 2>&1 || fail "$sh" "standalone uninstall"
    stock_audio "$sh" "standalone uninstall"

    # Only the dedicated package may upgrade an already owned J525 pair.
    # Stand in for known firmware hashes in the sandbox. The geometry test
    # applies the actual data edit to the matching driver and checks its SHA.
    unit "$T/gal"
    : > "$S/swdl/amp_512"
    printf '{\n    "children": {\n        "gal": {\n            "exec": "gal"\n        },\n        "carplay": {\n            "exec": "dio_manager"\n        }\n    }\n}\n' > "$S/mnt/system/etc/eso/production/smartphone_integrator.json"
    cp "$ROOT/deploy/smartphone_integrator/aa_child.json" "$S/install/carplay/aa_child.json"
    echo launcher > "$S/install/carplay/aa_startup.sh"
    echo output > "$S/install/carplay/libaa_cluster_hook.so"
    mkdir -p "$S/mnt/app/eso/bin/apps"
    echo gal > "$S/mnt/app/eso/bin/apps/gal"
    echo receiver > "$S/mnt/app/armle/lib/libautoreceiver.so"
    sed 's/^    digest=$(openssl dgst .*$/    case "$(cat "$1")" in\
        output) digest=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ;;\
        gal|receiver|scene_masknet_c.bin|stock-acdb|acdb512|stock-deva|512|gal512) digest=$2 ;;\
        *) return 1 ;;\
    esac/' "$S/install/custom.sh" > "$S/gal.sh"
    mv "$S/gal.sh" "$S/install/custom.sh"
    gal_mode=aa-output8-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    echo "$gal_mode" > "$S/install/carplay/audio.mode"
    reject_install "$sh" "output on unowned driver"
    is "$S/$DEVA" stock-deva || fail "$sh" "output touched stock"
    echo 1 > "$S/install/carplay/audio.mode"
    run "$sh" 02 install
    echo "$gal_mode" > "$S/install/carplay/audio.mode"
    echo other > "$S/install/carplay/libaa_cluster_hook.so"
    reject_install "$sh" "output mismatched hook"
    is "$S/$DEVA" 512 || fail "$sh" "hook mismatch changed driver"
    echo output > "$S/install/carplay/libaa_cluster_hook.so"
    touch "$S/mnt/app/root/aa_cluster.off"
    reject_install "$sh" "cluster map off"
    rm "$S/mnt/app/root/aa_cluster.off"
    cp "$S/install/custom.sh" "$S/gal-install.sh"
    sed '/^# BEGIN shared audio rollback/a\
mv() { case "$2" in *.env.audio-new.*) return 1 ;; esac; command mv "$@"; }
' "$S/gal-install.sh" > "$S/install/custom.sh"
    reject_install "$sh" "GAL policy rename failure"
    is "$S/$DEVA" 512 && grep -q '^deva_512 ' "$S/$DEVA.carplay-audio" &&
        is "$S/$ENVF" 'export AUDIO_AMP_MODE=external_512' || fail "$sh" "GAL rollback"
    cp "$S/gal-install.sh" "$S/install/custom.sh"
    run "$sh" 02 install
    is "$S/$DEVA" gal512 && is "$S/$DEVA.carplay-stock" stock-deva && is "$S/$ACDB" acdb512 &&
        grep -qx '# AA_OUTPUT=8' "$S/$ENVF" || fail "$sh" "GAL output installation"
    run "$sh" 02 install
    echo 1 > "$S/install/carplay/audio.mode"
    reject_install "$sh" "remove GAL without MicroPython" ""
    is "$S/$DEVA" gal512 && grep -qx '# AA_OUTPUT=8' "$S/$ENVF" || fail "$sh" "partial GAL removal"
    run "$sh" 02 install
    is "$S/$DEVA" 512 && is "$S/$ENVF" 'export AUDIO_AMP_MODE=external_512' || fail "$sh" "return to J525"
    echo "$gal_mode" > "$S/install/carplay/audio.mode"
    run "$sh" 02 install
    run "$sh" 02 uninstall
    stock_audio "$sh" "GAL uninstall"

    # Internal amplifier: driver stock, no backup, stock audio; MMI rows stay greyed out.
    unit "$T/int"
    run "$sh" 01 install
    is "$S/$DEVA" stock-deva && [ ! -e "$S/$DEVA.carplay-stock" ] && mode_is stock || fail "$sh" "internal touched the driver"
    grep -q 'left stock (internal amplifier' "$S/out.log" || fail "$sh" "internal not reported"
    # A driver an earlier (upstream) install patched stays patched: internal rate upgrades.
    echo 6ch > "$S/$DEVA"; echo stock-deva > "$S/$DEVA.carplay-stock"
    run "$sh" 01 install
    is "$S/$DEVA" 6ch && mode_is internal || fail "$sh" "internal with an earlier patched driver"
    run "$sh" 01 uninstall
    stock_audio "$sh" "internal uninstall"

    # No micropython: driver untouched, stock.  A release without binpatch.py: no audio stage.
    unit "$T/nomp"
    run "$sh" 02 install ""
    is "$S/$DEVA" stock-deva && mode_is stock || fail "$sh" "no micropython"
    unit "$T/norel"
    for a in binpatch.py $AUDIO_ASSETS; do rm "$S/install/carplay/$a"; done
    run "$sh" 02 install
    is "$S/$DEVA" stock-deva && [ ! -e "$S/$ENVF" ] && [ ! -e "$S/mp.log" ] || fail "$sh" "audio stage without binpatch.py"

    # Losing any part of the audio payload must abort before activating the hook.
    unit "$T/partial"
    for a in binpatch.py $AUDIO_ASSETS; do
        mv "$S/install/carplay/$a" "$S/missing"
        reject_install "$sh" "missing $a"
        mv "$S/missing" "$S/install/carplay/$a"
        [ ! -e "$S/mnt/app/root/hooks/libcarplay_hook.so" ] || fail "$sh" "partial hook installed"
        stock_audio "$sh" "partial payload"
    done
    : > "$S/install/carplay/libcarplay_apac.so"
    reject_install "$sh" "empty codec"

    for uninstaller in install standalone; do
        unit "$T/replaced"
        touch "$S/swdl/amp_512"
        run "$sh" 02 install
        echo firmware2 > "$S/$DEVA"
        echo firmware2-acdb > "$S/$ACDB"
        run "$sh" 02 install ""
        mode_is stock || fail "$sh" "stale backup enabled processing without MicroPython"
        run "$sh" 02 install
        mode_is stock || fail "$sh" "unknown firmware enabled processing"
        if [ "$uninstaller" = install ]; then run "$sh" 02 uninstall
        else "$sh" "$S/uninstall/custom.sh" > "$S/out.log" 2>&1 || fail "$sh" "standalone failed"; fi
        is "$S/$DEVA" firmware2 && is "$S/$ACDB" firmware2-acdb || fail "$sh" "stale firmware restored by $uninstaller"
    done

    unit "$T/explicit"
    echo 1 > "$S/install/carplay/audio.mode"
    run "$sh" 02 install
    run "$sh" 02 install ""
    mode_is stock || fail "$sh" "processing enabled without MicroPython"
    echo 0 > "$S/install/carplay/audio.mode"
    run "$sh" 02 install ""
    stock_audio "$sh" "AUDIO=0 with stale files on card"
    for a in binpatch.py $AUDIO_ASSETS; do rm "$S/install/carplay/$a"; done
    echo 1 > "$S/install/carplay/audio.mode"
    reject_install "$sh" "entire audio stage missing"
    echo invalid > "$S/install/carplay/audio.mode"
    reject_install "$sh" "invalid audio mode"

    # On a 5.1 -> 5.1.2 upgrade the policy goes live last. Losing that
    # rename must restore both files, the old receipt and the old policy.
    unit "$T/upgrade"
    run "$sh" 02 install
    touch "$S/swdl/amp_512"
    cp "$S/install/custom.sh" "$S/good.sh"
    sed '/^# BEGIN shared audio rollback/a\
mv() { case "$2" in *.env.audio-new.*) return 1 ;; esac; command mv "$@"; }
' "$S/good.sh" > "$S/install/custom.sh"
    reject_install "$sh" "policy rename failure"
    grep -q 'rolling back audio' "$S/out.log" || fail "$sh" "policy failure not exercised"
    is "$S/$DEVA" 6ch && is "$S/$ACDB" stock-acdb && mode_is external || fail "$sh" "upgrade not rolled back"
    [ ! -e "$S/$ACDB.carplay-stock" ] && [ ! -e "$S/$ACDB.carplay-audio" ] || fail "$sh" "new calibration records left"
    cp "$S/good.sh" "$S/install/custom.sh"
    run "$sh" 02 install
    echo invalid > "$S/$ACDB.carplay-stock"
    if "$sh" "$S/uninstall/custom.sh" > "$S/out.log" 2>&1; then fail "$sh" "uninstall accepted damaged calibration"; fi
    is "$S/$DEVA" 512 && is "$S/$ACDB" acdb512 && mode_is external_512 || fail "$sh" "failed uninstall changed audio"

    unit "$T/downgrade"
    touch "$S/swdl/amp_512"
    run "$sh" 02 install
    rm "$S/swdl/amp_512"
    mv "$S/$DEVA.carplay-stock" "$S/saved"
    reject_install "$sh" "missing driver backup"
    echo corrupt > "$S/$DEVA.carplay-stock"
    reject_install "$sh" "changed driver backup"
    mv "$S/saved" "$S/$DEVA.carplay-stock"
    # Fail the calibration rename after the new driver went live.
    sed '/^# BEGIN shared audio rollback/a\
mv() { case "$2" in *.acdb.audio-new.*) return 1 ;; esac; command mv "$@"; }
' "$S/install/custom.sh" > "$S/fail.sh"
    cp "$S/install/custom.sh" "$S/good.sh"
    cp "$S/fail.sh" "$S/install/custom.sh"
    reject_install "$sh" "calibration rename failure"
    grep -q 'rolling back audio' "$S/out.log" || fail "$sh" "rename failure not exercised"
    cp "$S/good.sh" "$S/install/custom.sh"
    is "$S/$DEVA" 512 && is "$S/$ACDB" acdb512 && mode_is external_512 || fail "$sh" "inconsistent pair on failure"
    run "$sh" 02 install
    is "$S/$DEVA" 6ch && is "$S/$ACDB" stock-acdb && mode_is external || fail "$sh" "retry after rollback"

    touch "$S/swdl/amp_512"
    run "$sh" 02 install
    for a in binpatch.py $AUDIO_ASSETS; do rm "$S/install/carplay/$a"; done
    run "$sh" 02 install ""
    stock_audio "$sh" "AUDIO=0 over 5.1.2"
    for a in "$DEVA" "$ACDB"; do [ ! -e "$S/$a.carplay-audio" ] || fail "$sh" "receipt left"; done
done

# carplay_startup.sh: the audio block alone, for each recorded mode.
sed -n '/^# ---- audio policy/,/^# ---- end audio policy/p' "$ROOT/deploy/smartphone_integrator/carplay_startup.sh" > "$T/policy.sh"
[ "$(wc -l < "$T/policy.sh")" -gt 10 ] || { echo "FAIL: audio block not found in carplay_startup.sh"; exit 1; }
policy() {   # $1 shell, $2 env file line ('' = no file); prints the exports
    mkdir -p "$T/h"; rm -f "$T/h/carplay_audio.env"
    [ -n "$2" ] && printf '%s\n' "# installer" "$2" > "$T/h/carplay_audio.env"
    H=$T/h "$1" -c ". '$T/policy.sh'; echo \$AUDIO_AMP_MODE \$AUDIO_DEVA_PATCHED \$AUDIO_EXTERNAL_AMP \$AUDIO_SPATIAL \$AUDIO_SPATIAL_ATMOS \$AUDIO_SPATIAL_ATMOS_MODE \$AUDIO_UPMIX_PROFILE; env | grep -c '^AUDIO_'"
}
for sh in $shells; do
    [ "$(policy "$sh" '')" = "$(printf 'stock 0 0 0 0 downmix stock_51\n9')" ] || fail "$sh" "no file: $(policy "$sh" '')"
    [ "$(policy "$sh" 'export AUDIO_AMP_MODE=internal' | head -1)" = "internal 1 0 0 0 downmix stock_51" ] || fail "$sh" "internal policy"
    [ "$(policy "$sh" 'export AUDIO_AMP_MODE=external' | head -1)" = "external 1 1 1 0 downmix stock_51" ] || fail "$sh" "external policy"
    [ "$(policy "$sh" 'export AUDIO_AMP_MODE=external_512' | head -1)" = "external_512 1 1 1 1 passthrough clear_512" ] || fail "$sh" "5.1.2 policy"
    [ "$(policy "$sh" 'export AUDIO_AMP_MODE=$(reboot)' | head -1)" = "stock 0 0 0 0 downmix stock_51" ] || fail "$sh" "garbage not stock"
    [ "$(policy "$sh" 'AUDIO_AMP_MODE=external' | head -1)" = "external 1 1 1 0 downmix stock_51" ] || fail "$sh" "plain assignment"
done
echo "install audio stage: external 5.1 / 5.1.2 / back, internal stays stock, unreadable coding, firmware update, rollback, incomplete payload, AUDIO=0, no micropython, uninstall (both), startup policy:$shells PASS"
