#!/bin/sh
# M.I.B. -> Advanced Settings -> Run Custom Script.  QNX 6.5 /bin/sh is ksh.
# Self-contained CarPlay uninstaller: needs no payload tree.
#   - restore every *.carplay-stock the installer left (smartphone_integrator.json,
#     dio_manager.json) by renaming the backup back;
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

# 1. restore stock: every *.carplay-stock -> original (SI json, dio_manager.json; with wireless
#    CarPlay also smartphone_integrator, btstack, the Wi-Fi driver and the pf profiles).
LIST=/tmp/carplay_stock.$$
# A find error (one unreadable directory) must not empty the list: what it did print is still
# restored, or the patched btstack/SI/driver would stay while the files below are removed.
find /mnt/app /mnt/system -name '*.carplay-stock' > "$LIST" 2>/dev/null || [ -f "$LIST" ] || : > "$LIST"
while IFS= read -r bak; do
    [ -n "$bak" ] || continue
    orig=${bak%.carplay-stock}
    mv -f "$bak" "$orig" && echo "  restored $orig" || echo "  WARN restore $orig"
done < "$LIST"
rm -f "$LIST"

# 2. remove the files we own (no stock backup for these).
for f in $OWNED; do
    [ -e "$f" ] && rm -f "$f" && echo "  removed $f"
done

# 3. wireless CarPlay state: the SI copy (stock SI is back by now), pairing keys and settings.
if [ -e /mnt/app/eso/bin/apps/smartphone_integrator.carplay-stock ]; then
    echo "  WARN stock smartphone_integrator not restored; keeping /mnt/app/root/si-wireless"
else
    rm -rf /mnt/app/root/si-wireless /mnt/app/root/si-wireless-stage2
fi
rm -rf /mnt/persist/carplay
rm -f /mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so.carplay-install-lock \
      /mnt/persist/.carplay_dio_generation /mnt/persist/.carplay_dio_owner.lock \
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
echo "DONE (uninstall). Reboot the HU."
