#!/bin/sh
# The installer's firmware check in a sandbox (/mnt redirected into a temp dir, mount a no-op,
# RCC's E2P read replaced by "echo <address> <bytes>"): the unit's firmware train picks the jar.
#   - every listed train gets its family's jar, from the flat release and from a root/ tree;
#   - the train is decoded from padded, NUL-terminated, lower-case and multi-line reads;
#   - an unlisted train stops the first run and installs on the second, for that train only;
#   - no train, another platform or brand, a region without a jar, a release without the needed
#     jar: nothing on the unit changes;
#   - the other family's jar never stays; both uninstallers remove either jar without the train.
# Runs under every POSIX/ksh shell available here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL ($1): $2"; [ -f "$S/out.log" ] && cat "$S/out.log"; exit 1; }
hex() { printf '%s' "$1" | od -An -v -tx1 | tr -s ' \n' '  '; }   # "4d 48 ..." of a string

ASSETS="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh"
unit() {   # $1 layout (flat|tree), rest: the jars in the release
    layout=$1; shift
    rm -rf "$S"; mkdir -p "$S/install/carplay" "$S/uninstall" "$S/tmp" "$P" "$J" "$H"
    cp "$ROOT/deploy/smartphone_integrator/carplay_child.json" "$S/install/carplay/"
    printf '{\n    "children": {\n        "carplay": {\n            "exec": "dio_manager"\n        }\n    }\n}\n' \
        > "$P/smartphone_integrator.json"
    printf '        "MessagesSentByAccessory":["0x5000"],\n        "MessagesReceivedFromDevice":["0x5001"],\n' \
        > "$P/dio_manager.json"
    if [ "$layout" = flat ]; then dh=$S/install/carplay; dj=$dh
    else dh=$S/install/carplay/root/mnt/app/root/hooks; dj=$S/install/carplay/root/mnt/app/eso/hmi/lsd/jars; fi
    mkdir -p "$dh" "$dj"
    for a in $ASSETS; do echo "$a" > "$dh/$a"; done
    for a in "$@"; do echo "$a" > "$dj/$a"; done
    for m in install uninstall; do
        sed -e "s#/mnt/#$S/mnt/#g" -e "s#\"/\\\${f\#./}\"#\"$S/\\\${f\#./}\"#" -e 's#^\( *\)mount -uw#\1: mount -uw#' \
            -e "s#^FW_MARK=/tmp/#FW_MARK=$S/tmp/#" -e 's/do sleep 1; i=/do sleep 0.1; i=/' \
            "$ROOT/mods/${m}_MoreIncredibleBash/mod/custom.sh" > "$S/$m/custom.sh"
    done
}
run() {   # $1 action, $2 the E2P read command
    E2P_TRAIN_READ=$2 "$sh" "$S/install/custom.sh" "$1" > "$S/out.log" 2>&1
}
e2p() { echo "echo 0x03A0 $(hex "$1")"; }
jars() { (cd "$J" && ls | tr '\n' ' '); }
snapshot() { (cd "$S/mnt" && find . -type f -exec cksum {} + | LC_ALL=C sort); }
installs() {   # $1 what, $2 read command, $3 jar
    run install "$2" || fail "$sh $1" "install returned non-zero"
    [ "$(jars)" = "$3 " ] || fail "$sh $1" "jars on the unit: $(jars), expected $3"
    [ "$(cat "$J/$3")" = "$3" ] || fail "$sh $1" "wrong jar contents"
    grep -q 'DONE (install)\. Reboot' "$S/out.log" || fail "$sh $1" "no DONE line"
}
refuses() {   # $1 what, $2 read command, $3 expected message
    snapshot > "$T/before"
    if run install "$2"; then fail "$sh $1" "installed"; fi
    snapshot | cmp -s - "$T/before" || fail "$sh $1" "files on the unit changed"
    grep -q "$3" "$S/out.log" || fail "$sh $1" "no '$3' message"
    ! grep -q DONE "$S/out.log" || fail "$sh $1" "DONE printed"
}

checks() {   # one shell, in its own sandbox
    S=$T/$1; sh=$2
    P=$S/mnt/system/etc/eso/production; J=$S/mnt/app/eso/hmi/lsd/jars; H=$S/mnt/app/root/hooks
    T=$S.t; mkdir -p "$T"
    BASE=carplay_hook.jar; CN=carplay_hook_cn.jar

    for layout in flat tree; do
        unit "$layout" $BASE $CN
        for t in ER_AUG22_P5152 ER_AUG22_P5092 US_AUG22_P5087 JP_AUG22_P1017 KR_AUG22_P1201; do
            installs "$layout $t" "$(e2p "MHI2Q_$t")" $BASE
            ! grep -q experimental "$S/out.log" || fail "$sh $t" "marked experimental"
        done
        for t in K1004 P1301 P1404; do   # over the base jar of the round above: it must go
            installs "$layout $t" "$(e2p "MHI2Q_CN_AUG22_$t")" $CN
            grep -q experimental "$S/out.log" || fail "$sh $t" "not marked experimental"
        done
        installs "$layout back to ER" "$(e2p MHI2Q_ER_AUG22_P5152)" $BASE
    done

    # How the read can look: NUL padding, erased cells behind and before it, lower and upper
    # case, two lines, bytes without spaces, noise around the dump.
    unit flat $BASE $CN
    k="$(hex MHI2Q_CN_AUG22_K1004)"
    printf '#!/bin/sh\necho "reading E2P"\necho "0x03a0 %s"\necho "0x03b0 %s 00 FF ff"\n' \
        "$(hex MHI2Q_CN_AUG22_K)" "$(hex 1004)" > "$S/two"
    chmod 755 "$S/two"
    installs "NUL padded" "echo 0x03A0 $k 00 00 00" $CN
    installs "erased cells" "echo 0x03A0 ff ff $k ff 41" $CN
    installs "upper case" "echo 0X03A0 $(echo "$k" | tr a-f A-F)" $CN
    installs "no spaces" "echo 0x03A0 $(echo "$k" | tr -d ' ')" $CN
    installs "two lines" "$S/two" $CN
    grep -q '^Firmware: MHI2Q_CN_AUG22_K1004$' "$S/out.log" || fail "$sh two lines" "train printed wrong"

    # Unlisted firmware: the second run confirms, for the same train only.
    unit flat $BASE $CN
    refuses "unlisted 1" "$(e2p MHI2Q_CN_AUG22_P1002)" "not checked against MHI2Q_CN_AUG22_P1002"
    refuses "unlisted other" "$(e2p MHI2Q_ER_AUG22_P4171)" "not checked against MHI2Q_ER_AUG22_P4171"
    installs "unlisted 2" "$(e2p MHI2Q_ER_AUG22_P4171)" $BASE
    refuses "unlisted back" "$(e2p MHI2Q_CN_AUG22_P1002)" "not checked against MHI2Q_CN_AUG22_P1002"
    installs "unlisted back 2" "$(e2p MHI2Q_CN_AUG22_P1002)" $CN

    # Nothing to go by, or nothing to install: over an installed release, every time.
    unit flat $BASE $CN
    installs "before refusals" "$(e2p MHI2Q_ER_AUG22_P5152)" $BASE
    printf '#!/bin/sh\necho "0x03A0 %s"\nexit 1\n' "$k" > "$S/failed"
    chmod 755 "$S/failed"
    for n in 1 2; do
        refuses "no read $n" "$S/missing" "could not read the firmware"
        refuses "failed read with data $n" "$S/failed" "could not read the firmware"
        refuses "wrong address $n" "echo 0x03B0 $k" "could not read the firmware"
        refuses "error text $n" "echo failed to open device" "could not read the firmware"
        refuses "erased $n" "echo 0x03A0 ff ff ff ff 00" "could not read the firmware"
        refuses "other platform $n" "$(e2p MHI2_ER_AUG22_P5152)" "Audi MHI2Q firmware only"
        refuses "other brand $n" "$(e2p MHI2Q_ER_VWG11_P5152)" "Audi MHI2Q firmware only"
        refuses "cut short $n" "$(e2p MHI2Q_CN)" "Audi MHI2Q firmware only"
        refuses "partial version $n" "$(e2p MHI2Q_CN_AUG22_K100)" "Audi MHI2Q firmware only"
        refuses "extra field $n" "$(e2p MHI2Q_CN_VW_AUG22_K1004)" "Audi MHI2Q firmware only"
        refuses "no jar for region $n" "$(e2p MHI2Q_XX_AUG22_P0001)" "no HMI classes for region XX"
    done
    for layout in flat tree; do   # a card without the CN jar never puts the other one on a CN unit
        unit "$layout" $BASE
        refuses "$layout without CN jar" "$(e2p MHI2Q_CN_AUG22_K1004)" "missing in .*: *$CN"
        installs "$layout without CN jar on ER" "$(e2p MHI2Q_ER_AUG22_P5152)" $BASE
        rm "$dj/$BASE"
        refuses "$layout no jars" "$(e2p MHI2Q_CN_AUG22_K1004)" "missing in .*: *$CN"
        : > "$dj/$CN"
        refuses "$layout empty CN jar" "$(e2p MHI2Q_CN_AUG22_K1004)" "empty.*$CN"
        if [ "$layout" = tree ]; then
            echo misplaced > "$dh/$CN"; rm "$dj/$CN"
            refuses "misplaced jar" "$(e2p MHI2Q_CN_AUG22_K1004)" "missing in .*: *$CN"
        fi
    done

    # Uninstall, by either mod, also when the train cannot be read.
    for mod in install uninstall; do
        for t in ER_AUG22_P5152 CN_AUG22_K1004; do
            case $t in CN*) selected=$CN ;; *) selected=$BASE ;; esac
            unit flat "$selected"
            installs "$mod $t" "$(e2p "MHI2Q_$t")" "$selected"
            E2P_TRAIN_READ=$S/missing "$sh" "$S/$mod/custom.sh" uninstall > "$S/out.log" 2>&1 \
                || fail "$sh $mod $t" "uninstall returned non-zero"
            [ -z "$(jars)" ] || fail "$sh $mod $t" "jar left: $(jars)"
        done
    done
}

# One sandbox and one background job per shell.
shells=; jobs=; n=0
for s in /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null || :)" /bin/dash /bin/sh; do
    [ -n "$s" ] && [ -x "$s" ] || continue
    case " $shells " in *" $s "*) continue ;; esac
    n=$((n+1)); shells="$shells $s"
    (trap - EXIT; checks "$n" "$s") > "$T/$n.log" 2>&1 & jobs="$jobs $n:$!"
done
rc=0
for j in $jobs; do wait "${j#*:}" || { rc=1; cat "$T/${j%%:*}.log"; }; done
[ "$rc" = 0 ] || exit 1
echo "installer firmware check: jar by train, E2P decoding, unlisted firmware confirmed twice, refusals change nothing, no second jar, both uninstallers:$shells PASS"
