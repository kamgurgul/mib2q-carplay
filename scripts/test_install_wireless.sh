#!/bin/sh
# The installer's wireless CarPlay stage in a sandbox (/mnt redirected into a temp dir, mount
# a no-op, a fake M.I.B. micropython standing in for the four on-unit patchers):
#   - compatible unit: btstack grafted, SI launcher + SI copy, Wi-Fi driver, daemon and helpers,
#     rc.local autostart + boot.sh hook, pf access-point rules, pairing dir; uninstall (install
#     mod and the standalone uninstaller) puts every file back to stock;
#   - unsupported AirPlay receiver: wireless skipped cleanly, wired install complete;
#   - a patcher failing half way: wired install complete, wireless rolled back (stock SI and
#     btstack, no launcher, no autostart, Wi-Fi driver restored).
# Runs under every POSIX/ksh shell available here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# The unit's firmware train (MHI2Q_ER_AUG22_P5152) as RCC's E2P read prints it.
export E2P_TRAIN_READ="echo 0x03A0 4D 48 49 32 51 5F 45 52 5F 41 55 47 32 32 5F 50 35 31 35 32"
fail() { echo "FAIL ($1): $2"; [ -f "$S/out.log" ] && cat "$S/out.log"; exit 1; }
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

ASSETS="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh carplay_hook.jar"
WHOOKS="wireless-daemon dio_owner_exec wireless_runtime mdns_probe wireless_autoconf carplay_install_prep wireless_si_runtime.sh pf_reload_wireless.sh rc_local_manage.sh"

cat > "$T/fake_mp" <<'EOF'
#!/bin/sh
# Fake M.I.B. micropython: `mp -X heapsize=N helper.py action args...`
while [ $# -gt 0 ]; do case $1 in -X) shift 2 ;; *) break ;; esac; done
script=${1##*/}; shift; action=$1; shift
echo "$script $action" >> "$FAKE_MP_LOG"
case "$script:$action" in
    wireless_install.py:verify-stage) exit 0 ;;
    wireless_install.py:check-airplay) [ "$FAKE_MP_MODE" = unsupported ] && exit 4; echo detected > "$2"; exit 0 ;;
    wireless_install.py:is-si-launcher) grep -q 'launcher' "$2" 2>/dev/null && exit 0; exit 3 ;;
    btstack_patcher.py:check) exit 0 ;;
    btstack_patcher.py:is-patched) grep -q '+graft' "$1" 2>/dev/null && exit 0; exit 3 ;;
    btstack_patcher.py:patch) { cat "$2"; echo "+graft"; } > "$3"; exit 0 ;;
    si_wireless_patcher.py:check) exit 0 ;;
    si_wireless_patcher.py:patch) [ "$FAKE_MP_MODE" = sifail ] && exit 1; { cat "$1"; echo "+wireless"; } > "$2"; exit 0 ;;
    wifi_runtime.py:check) exit 0 ;;
    wifi_runtime.py:install)
        grep -q '+latency' "$2" 2>/dev/null || cp "$2" "$2.carplay-stock"
        { cat "$2.carplay-stock"; echo "+latency"; } > "$2"
        exit 0 ;;
esac
exit 9
EOF
chmod 755 "$T/fake_mp"

unit() {   # $1 sandbox: a stock unit + the release on the card
    S=$1; rm -rf "$S"; mkdir -p "$S/mod/carplay/wireless/si" "$S/mod/carplay/wireless/hooks" "$S/mod/carplay/wifi/runtime" \
        "$S/mnt/system/etc/eso/production" "$S/mnt/system/etc/boot" "$S/mnt/app/eso/bin/apps" "$S/mnt/app/eso/lib" \
        "$S/mnt/app/armle/lib/dll" "$S/mnt/app/root" "$S/mnt/persist"
    for a in $ASSETS; do echo "$a" > "$S/mod/carplay/$a"; done
    printf '{\n  "exec": "carplay_startup.sh"\n}\n' > "$S/mod/carplay/carplay_child.json"
    printf '{\n    "children": {\n        "carplay": {\n            "exec": "dio_manager"\n        }\n    }\n}\n' \
        > "$S/mnt/system/etc/eso/production/smartphone_integrator.json"
    printf '        "MessagesSentByAccessory":["0x5000"],\n        "MessagesReceivedFromDevice":["0x5001"],\n' \
        > "$S/mnt/system/etc/eso/production/dio_manager.json"
    echo stock-bt > "$S/mnt/app/eso/bin/apps/btstack"
    echo stock-si > "$S/mnt/app/eso/bin/apps/smartphone_integrator"
    echo airplay > "$S/mnt/app/eso/lib/libairplay.so"
    echo stock-wifi > "$S/mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so"
    printf '#!/bin/sh\necho boot\n/etc/startup.sh &\necho done\n' > "$S/mnt/system/etc/boot/boot.sh"
    printf 'pass in quick on lo0\n# WLAN to WLAN traffic\nblock in quick on $wlan_if from any to ($wlan_if)\n' \
        > "$S/mnt/system/etc/pf.conf"
    W=$S/mod/carplay/wireless
    echo graft > "$W/btstack_graft.bin"; echo '{}' > "$W/btstack_graft.json"
    echo launcher > "$W/si_startup"; echo adapter > "$W/si/libsi_adapter.so"
    for h in $WHOOKS; do echo "$h" > "$W/hooks/$h"; done
    cp "$ROOT/wireless/integration/rc_local_manage.sh" "$W/hooks/rc_local_manage.sh"
    echo '{"files": {}}' > "$W/manifest.json"
    for p in wireless_install.py btstack_patcher.py si_wireless_patcher.py wifi_runtime.py; do echo "# $p" > "$S/mod/carplay/$p"; done
    sed -e "s#/mnt/#$S/mnt/#g" -e 's#^\( *\)mount -uw#\1: mount -uw#' -e 's/do sleep 1; i=/do sleep 0.1; i=/' \
        "$ROOT/mods/install_MoreIncredibleBash/mod/custom.sh" > "$S/mod/custom.sh"
    mkdir -p "$S/uninstall"
    sed -e "s#/mnt/#$S/mnt/#g" -e 's#^\( *\)mount -uw#\1: mount -uw#' \
        "$ROOT/mods/uninstall_MoreIncredibleBash/mod/custom.sh" > "$S/uninstall/custom.sh"
}
run() {   # $1 shell, $2 fake micropython mode, $3 action
    FAKE_MP_MODE=$2 FAKE_MP_LOG=$S/mp.log CARPLAY_MICROPYTHON=$T/fake_mp CARPLAY_SAVE_WAIT=0 \
        "$1" "$S/mod/custom.sh" "$3" > "$S/out.log" 2>&1 || fail "$1 $2" "$3 returned non-zero"
}
is() { [ "$(cat "$1" 2>/dev/null)" = "$2" ]; }
stock_unit() {   # every patched file back to stock, nothing of the wireless stage left
    M=$S/mnt
    is "$M/app/eso/bin/apps/btstack" stock-bt || fail "$1" "btstack not stock"
    is "$M/app/eso/bin/apps/smartphone_integrator" stock-si || fail "$1" "SI not stock"
    is "$M/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so" stock-wifi || fail "$1" "Wi-Fi driver not stock"
    [ ! -e "$M/app/eso/bin/apps/btstack.carplay-stock" ] && [ ! -e "$M/app/eso/bin/apps/smartphone_integrator.carplay-stock" ] \
        || fail "$1" "backup left behind"
    [ ! -e "$M/app/root/si-wireless" ] && [ ! -e "$M/app/root/rc.local" ] || fail "$1" "si-wireless or rc.local left"
    for h in $WHOOKS airplay210.profile; do [ ! -e "$M/app/root/hooks/$h" ] || fail "$1" "left $h"; done
    ! grep -q rc.local "$M/system/etc/boot/boot.sh" || fail "$1" "boot.sh hook left"
    ! grep -q 'Wireless CarPlay' "$M/system/etc/pf.conf" || fail "$1" "pf rules left"
}

# BWK awk (macOS, the BSDs) rejects a newline inside a -v value and the other awks accept it,
# so Linux CI alone would not see `awk -v x="$(...)"` break; text goes to awk through a file.
if grep -nE 'awk[^|]*-v [A-Za-z_]+="?\$\(' "$ROOT"/wireless/integration/*.sh \
        "$ROOT"/deploy/smartphone_integrator/*.sh "$ROOT"/mods/*/mod/*.sh; then
    echo "FAIL: awk -v with a command substitution (a multi-line value breaks BWK awk)"; exit 1
fi

RCM=$ROOT/wireless/integration/rc_local_manage.sh
rfail() { echo "FAIL ($sh rc.local): $1"; cat "$R/err" 2>/dev/null; exit 1; }

shells=
for s in /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null)" /bin/dash /bin/sh; do [ -x "$s" ] && shells="$shells $s"; done
for sh in $shells; do
    # 0. rc_local_manage.sh alone, on a user's own rc.local with a done line: the block goes in
    # right before it (no fallback note on stderr), user lines stay, a second install changes
    # nothing, rollback gives the original back and leaves no temp files.
    R=$T/rc; rm -rf "$R"; mkdir -p "$R"
    printf '#!/bin/sh\nLOG=/tmp/rc.local.log\necho "user daemon" >> "$LOG"\necho "rc.local: done" >> "$LOG"\n' > "$R/rc.local"
    cp "$R/rc.local" "$R/orig"
    "$sh" "$RCM" install "$R/rc.local" 2> "$R/err" || rfail "install"
    cp "$R/rc.local" "$R/first"
    sed '/<<< wireless-carplay-autostart/d' "$R/first" > "$R/broken"
    cp "$R/broken" "$R/rc.local"
    for action in preflight install rollback; do
        if "$sh" "$RCM" "$action" "$R/rc.local" 2> "$R/expected-error"; then
            rfail "$action accepted an unterminated block"
        fi
        cmp -s "$R/rc.local" "$R/broken" || rfail "$action damaged user commands"
    done
    sed 's/wireless-carplay-autostart/mhi2q-wireless-carplay-autostart/g' "$R/first" > "$R/rc.local"
    "$sh" "$RCM" install "$R/rc.local" 2>> "$R/err" || rfail "migrate legacy block"
    cmp -s "$R/rc.local" "$R/first" || rfail "legacy block survived migration"
    "$sh" "$RCM" install "$R/rc.local" 2>> "$R/err" || rfail "re-install"
    [ ! -s "$R/err" ] || rfail "stderr (fallback append?)"
    cmp -s "$R/rc.local" "$R/first" || rfail "re-install changed rc.local"
    [ "$(grep -c 'wireless-carplay-autostart >>>' "$R/rc.local")" = 1 ] || rfail "block count"
    grep -q 'echo "user daemon"' "$R/rc.local" || rfail "user line lost"
    awk '/wireless-carplay-autostart <<</ { e = NR } /rc\.local: done/ { d = NR } END { exit((e && d && e < d) ? 0 : 1) }' \
        "$R/rc.local" || rfail "block not before the done line"
    "$sh" "$RCM" rollback "$R/rc.local" 2>> "$R/err" || rfail "rollback"
    cmp -s "$R/rc.local" "$R/orig" || rfail "rollback did not restore the original"
    [ -z "$(ls "$R" | grep carplay-)" ] || rfail "left $(ls "$R" | grep carplay- | tr '\n' ' ')"

    # 1. Compatible unit.
    unit "$T/ok"; M=$S/mnt
    run "$sh" ok install
    grep -q 'Wireless CarPlay installed' "$S/out.log" || fail "$sh ok" "no wireless install"
    grep -q 'DONE (install). Reboot' "$S/out.log" || fail "$sh ok" "install not done"
    is "$M/app/root/hooks/airplay210.profile" detected || fail "$sh ok" "missing AirPlay profile"
    is "$M/app/root/hooks/libcarplay_hook.so" libcarplay_hook.so || fail "$sh ok" "wired install missing"
    [ "$(cat "$M/app/eso/bin/apps/btstack")" = "$(printf 'stock-bt\n+graft')" ] || fail "$sh ok" "btstack not grafted"
    is "$M/app/eso/bin/apps/btstack.carplay-stock" stock-bt || fail "$sh ok" "btstack backup"
    is "$M/app/eso/bin/apps/smartphone_integrator" launcher || fail "$sh ok" "SI launcher"
    is "$M/app/eso/bin/apps/smartphone_integrator.carplay-stock" stock-si || fail "$sh ok" "SI backup"
    [ "$(cat "$M/app/root/si-wireless/smartphone_integrator")" = "$(printf 'stock-si\n+wireless')" ] || fail "$sh ok" "SI copy"
    is "$M/app/root/si-wireless/libsi_adapter.so" adapter || fail "$sh ok" "SI adapter"
    for h in $WHOOKS; do
        [ -f "$M/app/root/hooks/$h" ] && [ "$(mode "$M/app/root/hooks/$h")" = 755 ] || fail "$sh ok" "hook $h"
    done
    grep -q 'wireless-carplay-autostart' "$M/app/root/rc.local" || fail "$sh ok" "rc.local autostart"
    grep -q 'on -p 10 /mnt/app/root/rc.local' "$M/system/etc/boot/boot.sh" || fail "$sh ok" "boot.sh hook"
    grep -q 'Wireless CarPlay on the local access point' "$M/system/etc/pf.conf" || fail "$sh ok" "pf rules"
    grep -q 'port { 5277, 6030:6031, 6100, 7000:7001, 7100 }' "$M/system/etc/pf.conf" || fail "$sh ok" "pf port 5277 rule"
    grep -q '+latency' "$M/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so" || fail "$sh ok" "Wi-Fi payload"
    [ "$(mode "$M/persist/carplay/pairing")" = 700 ] || fail "$sh ok" "pairing dir mode"
    # Simulate an older wireless PF block without 5277 and verify upgrade refreshes it.
    sed -i.bak 's/5277, //' "$M/system/etc/pf.conf" && rm -f "$M/system/etc/pf.conf.bak"
    run "$sh" ok install   # upgrade over itself: patchers start from the stock backups again
    [ "$(cat "$M/app/eso/bin/apps/btstack")" = "$(printf 'stock-bt\n+graft')" ] || fail "$sh ok" "re-install grafted twice"
    [ "$(grep -c 'wireless-carplay-autostart >>>' "$M/app/root/rc.local")" = 1 ] || fail "$sh ok" "rc.local block count after upgrade"
    awk '/wireless-carplay-autostart <<</ { e = NR } /rc\.local: done/ { d = NR } END { exit((e && d && e < d) ? 0 : 1) }' \
        "$M/app/root/rc.local" || fail "$sh ok" "rc.local block not before the done line after upgrade"
    grep -q 'port { 5277, 6030:6031, 6100, 7000:7001, 7100 }' "$M/system/etc/pf.conf" || fail "$sh ok" "pf 5277 refresh on upgrade"
    run "$sh" ok uninstall
    stock_unit "$sh ok uninstall"
    # The standalone uninstaller restores the same unit.
    run "$sh" ok install
    FAKE_MP_LOG=$S/mp.log "$sh" "$S/uninstall/custom.sh" > "$S/out.log" 2>&1 || fail "$sh ok" "uninstaller failed"
    stock_unit "$sh standalone uninstall"
    [ ! -e "$M/persist/carplay" ] || fail "$sh ok" "pairing keys left"

    # 2. Unsupported AirPlay receiver: wired only, nothing of wireless touched.
    unit "$T/skip"; M=$S/mnt
    run "$sh" unsupported install
    grep -q 'wireless CarPlay skipped' "$S/out.log" || fail "$sh skip" "no skip message"
    is "$M/app/root/hooks/libcarplay_hook.so" libcarplay_hook.so || fail "$sh skip" "wired install missing"
    stock_unit "$sh skip"

    # 3. SI patch fails half way: wireless rolled back, wired kept.
    unit "$T/fail"; M=$S/mnt
    run "$sh" sifail install
    grep -q 'wireless CarPlay NOT installed' "$S/out.log" && grep -q 'wired CarPlay only' "$S/out.log" \
        || fail "$sh sifail" "no failure report"
    is "$M/app/root/hooks/libcarplay_hook.so" libcarplay_hook.so || fail "$sh sifail" "wired install missing"
    stock_unit "$sh sifail"

    # 4. Upgrade over a working wireless install whose SI patch now fails: the live SI is the
    #    launcher, so the rollback must put the stock SI back before removing its target, while
    #    preserving existing /mnt/persist/carplay pairing keys.
    unit "$T/upfail"; M=$S/mnt
    run "$sh" ok install
    echo keep-pair > "$M/persist/carplay/pairing/phone1"
    is "$M/app/eso/bin/apps/smartphone_integrator" launcher || fail "$sh upfail" "first install"
    run "$sh" sifail install
    grep -q 'wireless CarPlay NOT installed' "$S/out.log" || fail "$sh upfail" "no failure report"
    stock_unit "$sh upfail"
    is "$M/persist/carplay/pairing/phone1" keep-pair || fail "$sh upfail" "failed upgrade wiped persist/carplay"

    # 5. Read-only preflight failure (unsupported) on an ALREADY-installed wireless unit must NOT
    #    roll back or wipe the working wireless install.
    unit "$T/uppre"; M=$S/mnt
    run "$sh" ok install
    echo keep-pair2 > "$M/persist/carplay/pairing/phone2"
    run "$sh" unsupported install
    is "$M/app/eso/bin/apps/smartphone_integrator" launcher || fail "$sh uppre" "preflight failure rolled back existing install"
    is "$M/persist/carplay/pairing/phone2" keep-pair2 || fail "$sh uppre" "preflight failure wiped persist/carplay"

    # 6. Post-firmware-update stale .carplay-stock backups: live unpatched binaries replace stale backups.
    unit "$T/fwupd"; M=$S/mnt
    run "$sh" ok install
    echo new-fw-bt > "$M/app/eso/bin/apps/btstack"
    echo new-fw-si > "$M/app/eso/bin/apps/smartphone_integrator"
    echo new-fw-wifi > "$M/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so"
    run "$sh" ok install
    is "$M/app/eso/bin/apps/btstack.carplay-stock" new-fw-bt || fail "$sh fwupd" "stale btstack backup not refreshed"
    [ "$(cat "$M/app/eso/bin/apps/btstack")" = "$(printf 'new-fw-bt\n+graft')" ] || fail "$sh fwupd" "btstack patched from stale backup"
    is "$M/app/eso/bin/apps/smartphone_integrator.carplay-stock" new-fw-si || fail "$sh fwupd" "stale SI backup not refreshed"
    [ "$(cat "$M/app/root/si-wireless/smartphone_integrator")" = "$(printf 'new-fw-si\n+wireless')" ] || fail "$sh fwupd" "SI patched from stale backup"
    is "$M/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so.carplay-stock" new-fw-wifi || fail "$sh fwupd" "stale wifi backup not refreshed"

    # 7. Stale lock directory created by os.mkdir() is cleaned on uninstall.
    mkdir -p "$M/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so.carplay-install-lock"
    FAKE_MP_LOG=$S/mp.log "$sh" "$S/uninstall/custom.sh" > "$S/out.log" 2>&1 || fail "$sh lock" "uninstaller failed"
    [ ! -e "$M/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so.carplay-install-lock" ] || fail "$sh lock" "lock dir remained"

    # 8. Dangling si_startup launcher without .carplay-stock must NOT delete si-wireless (both uninstallers).
    unit "$T/dangle1"; M=$S/mnt
    run "$sh" ok install
    printf 'si-startup:/mnt/app/root/si-wireless/smartphone_integrator\n' > "$M/app/eso/bin/apps/smartphone_integrator"
    rm -f "$M/app/eso/bin/apps/smartphone_integrator.carplay-stock"
    if FAKE_MP_LOG=$S/mp.log "$sh" "$S/uninstall/custom.sh" > "$S/out.log" 2>&1; then
        fail "$sh dangle1" "standalone uninstall exited 0 with dangling launcher"
    fi
    [ -f "$M/app/root/si-wireless/smartphone_integrator" ] || fail "$sh dangle1" "standalone uninstall deleted si-wireless"

    unit "$T/dangle2"; M=$S/mnt
    run "$sh" ok install
    printf 'si-startup:/mnt/app/root/si-wireless/smartphone_integrator\n' > "$M/app/eso/bin/apps/smartphone_integrator"
    rm -f "$M/app/eso/bin/apps/smartphone_integrator.carplay-stock"
    if FAKE_MP_MODE=ok FAKE_MP_LOG=$S/mp.log CARPLAY_MICROPYTHON=$T/fake_mp CARPLAY_SAVE_WAIT=0 \
        "$sh" "$S/mod/custom.sh" uninstall > "$S/out.log" 2>&1; then
        fail "$sh dangle2" "install uninstall exited 0 with dangling launcher"
    fi
    [ -f "$M/app/root/si-wireless/smartphone_integrator" ] || fail "$sh dangle2" "install uninstall deleted si-wireless"
done
echo "installer wireless stage: compatible install/upgrade/uninstall (both uninstallers), unsupported skip, mid-way failure and failed-upgrade rollback:$shells PASS"
