#!/bin/sh
# The installer's display manager step (libdm_modMain.so alpha blend fix for the touch cursor
# ring, deploy/binpatch/binpatch.py) in a sandbox, with python3 as M.I.B.'s micropython:
# a stock library is patched (4 bytes) with a stock copy beside it and on the card, a re-run
# patches from that copy and keeps it, uninstall puts the stock library back, a library
# that does not match stays untouched without a backup, a patched library without a stock
# copy is left alone, a firmware update refreshes the stale stock copies instead of putting
# them back over the new library, and no temporary file is left.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL ($1): $2"; exit 1; }
command -v python3 > /dev/null || { echo "python3 missing"; exit 1; }

stock_si='{
    "children": {
        "carplay": {
            "exec": "dio_manager",
            "path": "/mnt/app/eso/bin/apps"
        }
    }
}'
stock_dio='        ## 0x5000
        "MessagesSentByAccessory":["0x5000", "0x4C05"],
        ## 0x5001
        "MessagesReceivedFromDevice":["0x5001", "0x4C04"],'
ASSETS="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh carplay_hook.jar"

# A fake library around the real stock site (context + MOV R2,#0 ; MOV R3,#772).
python3 - "$T/lib.stock" "$T/lib.other" "$T/lib.stock2" <<'EOF'
import sys
site = bytes.fromhex('b4309de5010053e3a3ffff1a0300a0e1031300e3' '0020a0e3c13fa0e3')
open(sys.argv[1], 'wb').write(b'\x7fELF' + bytes(range(256)) * 8 + site + bytes(range(255, -1, -1)) * 8)
open(sys.argv[3], 'wb').write(b'\x7fELF' + bytes(range(256)) * 9 + site + bytes(range(255, -1, -1)) * 7)
open(sys.argv[2], 'wb').write(b'\x7fELF' + bytes(range(256)) * 16)
EOF

setup() {   # $1 shell: fresh sandbox with the installer, /mnt redirected into it
    rm -rf "$T/s"; S=$T/s; P=$S/mnt/system/etc/eso/production; LIB=$S/mnt/app/eso/lib/libdm_modMain.so
    mkdir -p "$S/mod/carplay" "$P" "$S/mnt/app/eso/lib"
    printf '%s\n' "$stock_si" > "$P/smartphone_integrator.json"
    printf '%s\n' "$stock_dio" > "$P/dio_manager.json"
    cp "$ROOT/deploy/smartphone_integrator/carplay_child.json" "$ROOT/deploy/binpatch/binpatch.py" "$S/mod/carplay/"
    for a in $ASSETS; do echo "$a" > "$S/mod/carplay/$a"; done
    sed -e "s#/mnt/#$S/mnt/#g" -e 's#^\( *\)mount -uw#\1: mount -uw#' \
        "$ROOT/mods/install_MoreIncredibleBash/mod/custom.sh" > "$S/mod/custom.sh"
}
run() {   # $1 shell, $2 action
    CARPLAY_MICROPYTHON=python3 CARPLAY_SAVE_WAIT=0 "$1" "$S/mod/custom.sh" "$2" > "$S/out.log" 2>&1 ||
        { cat "$S/out.log"; fail "$1" "$2 returned non-zero"; }
}
differing() { cmp -l "$1" "$2" | wc -l | tr -d ' '; }
no_temp() { ! ls "$S/mnt/app/eso/lib" | grep -q 'carplay-new\|carplay-check' || fail "$1" "temporary file left: $(ls "$S/mnt/app/eso/lib")"; }

for sh in /bin/ksh /bin/mksh /bin/dash /bin/sh; do
    [ -x "$sh" ] || continue

    # 1. stock library: patched, stock copy on the unit and on the card
    setup "$sh"; cp "$T/lib.stock" "$LIB"
    run "$sh" install
    [ "$(differing "$T/lib.stock" "$LIB")" = 4 ] || fail "$sh" "library not patched in 4 bytes"
    cmp -s "$T/lib.stock" "$LIB.carplay-stock" || fail "$sh" "stock copy on the unit differs"
    cmp -s "$T/lib.stock" "$S/mod/carplay_backup/libdm_modMain.so.stock" || fail "$sh" "stock copy on the card missing"
    grep -q 'alpha blend fix' "$S/out.log" || fail "$sh" "no install line"
    grep -q 'DONE (install)' "$S/out.log" || fail "$sh" "no DONE line"
    no_temp "$sh"
    cp "$LIB" "$T/lib.patched"
    python3 "$ROOT/deploy/binpatch/binpatch.py" displaymanager "$LIB" "$T/again" > /dev/null && fail "$sh" "patched library not reported" || [ $? = 3 ] || fail "$sh" "patched library: wrong rc"

    # 2. re-run: the patched library and its stock copy stay as they are
    run "$sh" install
    cmp -s "$T/lib.patched" "$LIB" || fail "$sh" "re-run changed the patched library"
    cmp -s "$T/lib.stock" "$LIB.carplay-stock" || fail "$sh" "re-run changed the stock copy"
    no_temp "$sh"

    # 3. uninstall: stock library back, no copy left on the unit
    run "$sh" uninstall
    cmp -s "$T/lib.stock" "$LIB" || fail "$sh" "uninstall did not restore the stock library"
    [ ! -e "$LIB.carplay-stock" ] || fail "$sh" "stock copy left after uninstall"

    # 3b. the uninstall mod's *.carplay-stock sweep restores it too
    run "$sh" install
    U=$T/u; rm -rf "$U"; mkdir -p "$U"
    sed -e "s#/mnt/#$S/mnt/#g" -e "s#/tmp/carplay#$U/tmp_carplay#g" -e "s#/ramdisk/#$U/ramdisk/#g" \
        "$ROOT/mods/uninstall_MoreIncredibleBash/mod/custom.sh" > "$U/custom.sh"
    "$sh" "$U/custom.sh" > "$U/out.log" 2>&1 || true
    cmp -s "$T/lib.stock" "$LIB" || { cat "$U/out.log"; fail "$sh" "uninstall mod did not restore the stock library"; }
    [ ! -e "$LIB.carplay-stock" ] || fail "$sh" "uninstall mod left the stock copy"

    # 4. unknown library: untouched, no backup
    setup "$sh"; cp "$T/lib.other" "$LIB"
    run "$sh" install
    cmp -s "$T/lib.other" "$LIB" || fail "$sh" "unknown library changed"
    [ ! -e "$LIB.carplay-stock" ] || fail "$sh" "backup made for an unknown library"
    grep -q 'display manager left as is' "$S/out.log" || fail "$sh" "no left-as-is line"
    no_temp "$sh"

    # 5. patched library without a stock copy: left alone
    setup "$sh"; cp "$T/lib.patched" "$LIB"
    run "$sh" install
    cmp -s "$T/lib.patched" "$LIB" && [ ! -e "$LIB.carplay-stock" ] || fail "$sh" "patched library without stock copy touched"

    # 6. firmware update: a new stock library with an old stock copy beside it (and on the
    #    card). The copies are refreshed from the new library, which is patched; the old
    #    copy is never put over it.
    setup "$sh"; cp "$T/lib.stock2" "$LIB"; cp "$T/lib.stock" "$LIB.carplay-stock"
    mkdir -p "$S/mod/carplay_backup"; cp "$T/lib.stock" "$S/mod/carplay_backup/libdm_modMain.so.stock"
    run "$sh" install
    cmp -s "$T/lib.stock2" "$LIB.carplay-stock" || fail "$sh" "stale stock copy kept"
    cmp -s "$T/lib.stock2" "$S/mod/carplay_backup/libdm_modMain.so.stock" || fail "$sh" "stale card copy kept"
    [ "$(differing "$T/lib.stock2" "$LIB")" = 4 ] || fail "$sh" "new library not patched in 4 bytes"
    grep -q 'refreshing' "$S/out.log" || fail "$sh" "no refresh line"
    no_temp "$sh"

    # 6b. a library this patch does not know, with an old stock copy: nothing touched
    setup "$sh"; cp "$T/lib.other" "$LIB"; cp "$T/lib.stock" "$LIB.carplay-stock"
    run "$sh" install
    cmp -s "$T/lib.other" "$LIB" && cmp -s "$T/lib.stock" "$LIB.carplay-stock" || fail "$sh" "unknown library or its old copy touched"
    no_temp "$sh"

    # 7. no binpatch.py in the release: stock, install still DONE
    setup "$sh"; cp "$T/lib.stock" "$LIB"; rm "$S/mod/carplay/binpatch.py"
    run "$sh" install
    cmp -s "$T/lib.stock" "$LIB" && [ ! -e "$LIB.carplay-stock" ] || fail "$sh" "patched without binpatch.py"
    grep -q 'DONE (install)' "$S/out.log" || fail "$sh" "no DONE without binpatch.py"
    printf '%s ' "$sh"
done
echo "install display manager: patch from stock, stock copies on unit and card, re-run, uninstall (installer and mod), firmware update refreshes the copies, unknown/patched left alone: PASS"
