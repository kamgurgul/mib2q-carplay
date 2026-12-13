#!/bin/sh
# mods/aa_extract_MoreIncredibleBash/mod/custom.sh on a fake card and a fake unit tree:
# copies the SI and Android Auto files, lists their folders, and passes every phone (argument,
# card list, Bluetooth probe) once to wireless-daemon --si-forget-aa. Never switches Android
# Auto off. Runs under every POSIX shell found (QNX uses ksh).
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL ($1): $2"; exit 1; }

# QNX's pdksh stops on "$*" / "$@" without arguments under set -u, and prints a failed
# redirect that comes before 2>/dev/null: the host shells do neither, so check the text.
S=$ROOT/mods/aa_extract_MoreIncredibleBash/mod/custom.sh
! grep -n '=\$\*\|[^+]"\$@"' "$S" || fail lint "bare \$* or \"\$@\" (use \${1+\"\$@\"} or test \$#)"
! grep -n '^[^#(]*: > [^)]*2>/dev/null' "$S" || fail lint "write probe needs ( : > file ) 2>/dev/null"

shells=
for s in /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null)" /bin/dash /bin/sh; do [ -x "$s" ] && shells="$shells $s"; done
for sh in $shells; do
    rm -rf "$T/card" "$T/unit" "$T/tmp"; mkdir -p "$T/card" "$T/tmp"
    cp -R "$ROOT/mods/aa_extract_MoreIncredibleBash/mod" "$T/card/"
    U=$T/unit
    mkdir -p "$U/mnt/app/eso/bin/apps" "$U/mnt/app/root/si-wireless" "$U/mnt/app/root/hooks" \
             "$U/mnt/system/etc/eso/production" "$U/eso/lib" "$U/mnt/persist/carplay"
    echo stock > "$U/mnt/app/eso/bin/apps/smartphone_integrator.carplay-stock"
    echo patched > "$U/mnt/app/root/si-wireless/smartphone_integrator"
    echo adapter > "$U/mnt/app/root/si-wireless/libsi_adapter.so"
    echo '{}' > "$U/mnt/system/etc/eso/production/smartphone_integrator.json"
    echo gal > "$U/mnt/app/eso/bin/apps/gal"
    echo recv > "$U/eso/lib/libautoreceiver.so"
    echo '{"gal":1}' > "$U/mnt/system/etc/eso/production/gal.json"
    mkdir -p "$U/mnt/app/eso/lib"
    echo dio > "$U/mnt/app/eso/bin/apps/dio_manager"
    echo '{}' > "$U/mnt/system/etc/eso/production/dio_manager.json"
    echo air > "$U/mnt/app/eso/lib/libairplay.so"; echo iap > "$U/mnt/app/eso/lib/libiap2.so"
    echo air2 > "$U/eso/lib/libairplay.so"; echo nav > "$U/mnt/app/eso/lib/libnavcore.so"
    echo aud > "$U/mnt/app/eso/lib/libaudiomgr.so"; echo dl > "$U/mnt/app/eso/lib/libdio_bridge.so"
    dd if=/dev/zero of="$U/mnt/app/eso/bin/apps/carlife_huge" bs=1048576 count=17 2>/dev/null
    printf '#!/bin/sh\necho "args: $*"\necho "sock: $CP_SI_CONTROL"\n' > "$U/mnt/app/root/hooks/wireless-daemon"
    chmod 755 "$U/mnt/app/root/hooks/wireless-daemon"
    printf '# my Pixel\n55:44:33:22:11:02\r\n' > "$T/card/aa_extract_phones.txt"
    echo "55:44:33:22:11:02 241626 1" > "$T/tmp/aa_bt_probe"
    CP_UNIT_ROOT=$U CP_TMP=$T/tmp CP_WIRELESS_DAEMON=$U/mnt/app/root/hooks/wireless-daemon \
        "$sh" "$T/card/mod/custom.sh" aa:11:22:33:44:55:66 > "$T/out" 2>&1 || { cat "$T/out"; fail "$sh" "run"; }
    O=$T/card/aa_extract
    [ "$(cat "$O/si/smartphone_integrator.carplay-stock")" = stock ] || fail "$sh" "stock SI not copied"
    [ "$(cat "$O/si/smartphone_integrator")" = patched ] || fail "$sh" "patched SI not copied"
    [ -f "$O/si/libsi_adapter.so" ] && [ -f "$O/si/smartphone_integrator.json" ] || fail "$sh" "SI adapter/config not copied"
    [ -f "$O/aa/gal" ] && [ -f "$O/aa/libautoreceiver.so" ] && [ -f "$O/aa/gal.json" ] || fail "$sh" "AA files not copied"
    [ -f "$O/carplay/dio_manager" ] && [ -f "$O/carplay/dio_manager.json" ] \
        && [ "$(cat "$O/carplay/libairplay.so")" = air ] && [ -f "$O/carplay/libiap2.so" ] \
        || fail "$sh" "CarPlay files not copied"
    [ ! -e "$O/carplay/libnavcore.so" ] && [ ! -e "$O/carplay/libaudiomgr.so" ] \
        || fail "$sh" "unrelated library copied"
    [ -f "$O/carplay/libdio_bridge.so" ] || fail "$sh" "libdio* not copied"
    [ ! -e "$O/aa/carlife_huge" ] && grep -q "skipped .*carlife_huge" "$O/info.txt" || fail "$sh" "17 MB file not skipped"
    grep -q "^=== .*/mnt/app/eso/bin/apps" "$O/ls.txt" || fail "$sh" "no folder listing"
    grep -q "smartphone_integrator.carplay-stock" "$O/cksum.txt" || fail "$sh" "no checksums"
    # Each phone once: argument, card list (comment and CR ignored), probe = same Pixel.
    args=$(sed -n 's/^args: //p' "$O/forget.txt")
    [ "$args" = "--si-forget-aa 55:44:33:22:11:02 aa:11:22:33:44:55:66" ] || fail "$sh" "daemon args: '$args'"
    grep -q "^sock: $T/tmp/carplay_si_control.sock$" "$O/forget.txt" && grep -q "^rc=0$" "$O/forget.txt" \
        || fail "$sh" "daemon socket/rc: $(cat "$O/forget.txt")"
    grep -q "^DONE" "$T/out" || fail "$sh" "no DONE line"
    [ ! -e "$U/mnt/app/root/aa_wireless.off" ] || fail "$sh" "Android Auto was switched off"
    # A second run replaces the first run's files instead of adding path-prefixed copies.
    CP_UNIT_ROOT=$U CP_TMP=$T/tmp CP_WIRELESS_DAEMON=$U/mnt/app/root/hooks/wireless-daemon \
        "$sh" "$T/card/mod/custom.sh" > "$T/out" 2>&1 || fail "$sh" "second run"
    ! ls "$O/si" | grep -q "^mnt_app_eso_bin_apps_" || fail "$sh" "rerun duplicated files: $(ls "$O/si")"
    # A wireless-daemon next to the script (newer than the installed one) is run from /tmp.
    printf '#!/bin/sh\necho "bundled: $*"\n' > "$T/card/mod/wireless-daemon"
    CP_UNIT_ROOT=$U CP_TMP=$T/tmp CP_WIRELESS_DAEMON=$U/mnt/app/root/hooks/wireless-daemon \
        "$sh" "$T/card/mod/custom.sh" aa:11:22:33:44:55:66 > "$T/out" 2>&1 || fail "$sh" "bundled run"
    grep -q "^bundled: --si-forget-aa 55:44:33:22:11:02 aa:11:22:33:44:55:66$" "$O/forget.txt" \
        || fail "$sh" "bundled daemon not used: $(cat "$O/forget.txt")"
    [ ! -e "$T/tmp/aa_extract-wireless-daemon" ] || fail "$sh" "/tmp copy of the daemon left behind"
    rm -f "$T/card/mod/wireless-daemon"
    # No phone anywhere: nothing passed to SI, stated plainly.
    rm -f "$T/card/aa_extract_phones.txt" "$T/tmp/aa_bt_probe"
    CP_UNIT_ROOT=$U CP_TMP=$T/tmp CP_WIRELESS_DAEMON=$U/mnt/app/root/hooks/wireless-daemon \
        "$sh" "$T/card/mod/custom.sh" > "$T/out" 2>&1 || fail "$sh" "run without phones"
    grep -q "^no phone given" "$O/forget.txt" || fail "$sh" "no-phone case: $(cat "$O/forget.txt")"
done
echo "aa_extract M.I.B.: SI/AA files, 16 MB cap, listings, CarPlay/AirPlay libs, phones once to --si-forget-aa, bundled daemon, AA left on:$shells PASS"
