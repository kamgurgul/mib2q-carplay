#!/bin/sh
# M.I.B. -> Advanced Settings -> Run Custom Script.  QNX 6.5 /bin/sh is ksh.
# Self-contained CarPlay uninstaller: needs no payload tree.
#   - restore every *.carplay-stock the installer left (smartphone_integrator.json,
#     dio_manager.json, usblauncher_otg.lua) by renaming the backup back;
#   - remove the files we added and own (hooks/.so/jar), which have no backup.
# Upgrade-safe and idempotent: re-running is a no-op once everything is restored.
# Copyright (c) 2026 LuKa (@LuKa_dev)
set -u
PATH=/proc/boot:/bin:/usr/bin:/usr/sbin:/sbin:/mnt/app/armle/bin:/mnt/app/armle/usr/bin
export PATH
unset LD_PRELOAD

case $0 in */*) D=${0%/*} ;; *) D=. ;; esac
D=$(cd "$D" && pwd) || exit 1

# GEM runs on MMX. Forward a manual RCC launch (false once on MMX -> no loop).
if [ ! -d /mnt/app/eso/hmi/lsd ] && [ -d /net/mmx/mnt/app/eso/hmi/lsd ]; then
    exec on -f mmx /bin/sh "$D/custom.sh" "$@"
fi

# Files we OWN (added at install; no stock backup exists for these).
OWNED="/mnt/app/root/hooks/libcarplay_hook.so
/mnt/app/root/hooks/maneuver_render
/mnt/app/root/hooks/flag_atlas.rgba
/mnt/app/root/hooks/carplay_startup.sh
/mnt/app/root/hooks/carplay_monitor.sh
/mnt/app/root/hooks/carplay_processes.sh
/mnt/app/root/hooks/carplay_cleanup.sh
/mnt/app/root/hooks/libaltscreen111_mhi2q.so
/mnt/app/root/hooks/altscreen_render
/mnt/app/root/hooks/libaa_cluster_hook.so
/mnt/app/root/hooks/aa_startup.sh
/mnt/app/root/hooks/nav_boost
/mnt/app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh/2199999.png
/mnt/app/eso/hmi/lsd/jars/carplay_hook.jar
/mnt/app/root/hooks/wireless-daemon
/mnt/app/root/hooks/dio_owner_exec
/mnt/app/root/hooks/wireless_runtime
/mnt/app/root/hooks/airplay210.profile
/mnt/app/root/hooks/mdns_probe
/mnt/app/root/hooks/wireless_autoconf
/mnt/app/root/hooks/carplay_install_prep
/mnt/app/root/hooks/wireless_si_runtime.sh
/mnt/app/root/hooks/pf_reload_wireless.sh"

echo "custom.sh: CarPlay uninstall"
echo "Remounting app and system read-write..."
mount -uw /mnt/app    2>/dev/null || true
mount -uw /mnt/system 2>/dev/null || true

# 0. Wireless CarPlay: take the autostart out of rc.local and boot.sh (restores boot.sh, and
#    removes an rc.local the install created) and stop the daemon.
RCM=/mnt/app/root/hooks/rc_local_manage.sh
if [ -f "$RCM" ]; then
    rcm_ok=1
    if [ -f /mnt/system/etc/boot/boot.sh ]; then
        /bin/sh "$RCM" rollback /mnt/app/root/rc.local /mnt/system/etc/boot/boot.sh || {
            echo "  WARN rc.local/boot.sh rollback failed"
            rcm_ok=0
        }
    else
        /bin/sh "$RCM" rollback /mnt/app/root/rc.local || {
            echo "  WARN rc.local rollback failed"
            rcm_ok=0
        }
    fi
    [ "$rcm_ok" = 1 ] && rm -f "$RCM"
fi
slay -f wireless-daemon 2>/dev/null || true

CFG=/mnt/system/etc/eso/production/smartphone_integrator.json
DIO=/mnt/system/etc/eso/production/dio_manager.json
USB=/mnt/system/etc/usblauncher_otg.lua
SI_BIN=/mnt/app/eso/bin/apps/smartphone_integrator
BT_BIN=/mnt/app/eso/bin/apps/btstack
WIFI_SO=/mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so
PF_CONF=/mnt/system/etc/pf.conf
PF_ECM0=/mnt/system/etc/pf.ecm0.conf
PF_MLAN0=/mnt/system/etc/pf.mlan0.conf
PF_PPP0=/mnt/system/etc/pf.ppp0.conf

is_live_si_launcher() {
    [ -f "$1" ] || return 1
    grep -aq '/si-wireless/smartphone_integrator' "$1" 2>/dev/null ||
        grep -q '/si-wireless/smartphone_integrator' "$1" 2>/dev/null
}

restore_fail=0
restore_stock() {
    bak=$1
    [ -e "$bak" ] || return 0
    orig=${bak%.carplay-stock}
    if mv -f "$bak" "$orig"; then
        echo "  restored $orig"
    else
        echo "  FAILED restore $orig"
        restore_fail=1
    fi
}

# 1. restore known stock backups explicitly (never relies on find succeeding),
# then any remaining *.carplay-stock under /mnt/app and /mnt/system.
for orig in "$CFG" "$DIO" "$USB" "$SI_BIN" "$BT_BIN" "$WIFI_SO" "$PF_CONF" "$PF_ECM0" "$PF_MLAN0" "$PF_PPP0"; do
    restore_stock "$orig.carplay-stock"
done

LIST=/tmp/carplay_stock.$$
: > "$LIST"
find /mnt/app /mnt/system -name '*.carplay-stock' > "$LIST" 2>/dev/null || true
while IFS= read -r bak || [ -n "$bak" ]; do
    [ -n "$bak" ] || continue
    case $bak in
        "$CFG.carplay-stock"|"$DIO.carplay-stock"|"$USB.carplay-stock"|\
        "$SI_BIN.carplay-stock"|"$BT_BIN.carplay-stock"|"$WIFI_SO.carplay-stock"|\
        "$PF_CONF.carplay-stock"|"$PF_ECM0.carplay-stock"|"$PF_MLAN0.carplay-stock"|"$PF_PPP0.carplay-stock") continue ;;
    esac
    restore_stock "$bak"
done < "$LIST"
rm -f "$LIST"

if [ "$restore_fail" != 0 ]; then
    sync
    echo "FAILED (uninstall): could not restore stock config(s); wrapper scripts left intact."
    exit 1
fi
if [ -f "$CFG" ] && { grep -q 'carplay_startup\.sh' "$CFG" || grep -q 'aa_startup\.sh' "$CFG"; }; then
    sync
    echo "FAILED (uninstall): $CFG still references carplay_startup.sh or aa_startup.sh; wrapper scripts left intact."
    exit 1
fi

# 2. remove the files we own (no stock backup for these).
for f in $OWNED; do
    [ -e "$f" ] && rm -f "$f" && echo "  removed $f"
done

# 3. wireless CarPlay state: the SI copy (stock SI is back by now), pairing keys and settings.
si_left_launcher=0
if [ -e "$SI_BIN.carplay-stock" ] || is_live_si_launcher "$SI_BIN"; then
    echo "  ERROR stock smartphone_integrator not restored; keeping /mnt/app/root/si-wireless"
    si_left_launcher=1
else
    rm -rf /mnt/app/root/si-wireless /mnt/app/root/si-wireless-stage2
fi
rm -rf /mnt/persist/carplay
rm -rf "$WIFI_SO.carplay-install-lock"
rm -f /mnt/persist/.carplay_dio_generation /mnt/persist/.carplay_dio_owner.lock \
      /mnt/persist/.carplay_dio_wired_priority.lock /mnt/persist/.carplay_mdns_runtime.lock \
      /mnt/persist/.carplay_si_adapter.lock \
      /ramdisk/var/run/.carplay_dio_generation /ramdisk/var/run/.carplay_dio_owner.lock \
      /ramdisk/var/run/.carplay_dio_wired_priority.lock /ramdisk/var/run/.carplay_mdns_runtime.lock \
      /ramdisk/var/run/.carplay_si_adapter.lock \
      /tmp/carplay_wifi_control.pending /tmp/carplay_si_control.sock \
      /tmp/carplay_bdaddr /tmp/carplay_mdns_managed \
      /tmp/carplay_si.pid /tmp/carplay_si_startup.log 2>/dev/null

# renderer GL program-binary cache (common/gl_program_cache.h)
rm -rf /mnt/persist/var/app/luka_carplay_maneuver

sync
if [ "$si_left_launcher" != 0 ]; then
    echo "FAILED (uninstall): $SI_BIN is still the wireless launcher; /mnt/app/root/si-wireless kept intact."
    exit 1
fi
echo "DONE (uninstall). Reboot the HU."
