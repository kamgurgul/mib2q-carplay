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
/mnt/app/root/hooks/carplay.version
/mnt/app/root/hooks/vehicle_name
/mnt/app/root/hooks/carplay_monitor.sh
/mnt/app/root/hooks/carplay_processes.sh
/mnt/app/root/hooks/carplay_cleanup.sh
/mnt/app/root/hooks/libaltscreen111_mhi2q.so
/mnt/app/root/hooks/altscreen_render
/mnt/app/root/hooks/libaa_cluster_hook.so
/mnt/app/root/hooks/aa_startup.sh
/mnt/app/root/hooks/nav_boost
/mnt/app/root/hooks/libcarplay_apac.so
/mnt/app/root/hooks/scene_masknet_c.bin
/mnt/app/root/hooks/carplay_audio.env
/mnt/app/eso/hmi/lsd/images/carplay_badge_20.png
/mnt/app/eso/hmi/lsd/images/carplay_badge_51.png
/mnt/app/eso/hmi/lsd/images/carplay_dolby_atmos.png
/mnt/app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh/2199999.png
/mnt/app/eso/hmi/lsd/jars/carplay_hook.jar
/mnt/app/eso/hmi/lsd/jars/carplay_hook_cn.jar
/mnt/app/root/hooks/wireless-daemon
/mnt/app/root/hooks/dio_owner_exec
/mnt/app/root/hooks/wireless_runtime
/mnt/app/root/hooks/airplay210.profile
/mnt/app/root/hooks/mdns_probe
/mnt/app/root/hooks/wireless_autoconf
/mnt/app/root/hooks/carplay_install_prep
/mnt/app/root/hooks/wireless_si_runtime.sh
/mnt/app/root/hooks/pf_reload_wireless.sh"

# BEGIN shared run lock (both mods must work from custom.sh alone)
# One install or uninstall at a time: clean_leftovers would delete the other one's files. The lock
# is a directory in RAM, so a power cut never leaves it behind. Not /tmp: that is /dev/shmem on the
# unit, which has no directories. The unit has no rmdir either. Without a RAM disk there is no lock
# and no cleanup, and the run goes on as before.
RUN_DIR=${CARPLAY_RUN_DIR:-/ramdisk}
RUN_LOCK=$RUN_DIR/carplay_installer.lock
RUN_LOCKED=0
RUN_RECLAIM=0
run_unlock() {
    [ "$RUN_RECLAIM" = 1 ] && rm -rf "$RUN_LOCK.reclaim"
    [ "$RUN_LOCKED" = 1 ] && rm -rf "$RUN_LOCK"
    RUN_RECLAIM=0; RUN_LOCKED=0
}
run_busy() {
    echo "FAILED: another CarPlay install or uninstall is still running. Nothing was changed."
    echo "If none is, restart the unit and run this again."
    return 1
}
single_run() {
    [ -d "$RUN_DIR" ] && [ -w "$RUN_DIR" ] || return 0
    trap 'run_unlock' 0
    trap 'run_unlock; exit 129' 1
    trap 'run_unlock; exit 130' 2
    trap 'run_unlock; exit 143' 15
    run_try=0
    while ! mkdir "$RUN_LOCK" 2>/dev/null; do
        [ -d "$RUN_LOCK" ] || return 0
        run_pid=$(cat "$RUN_LOCK/pid" 2>/dev/null)
        if [ -n "$run_pid" ]; then
            kill -0 "$run_pid" 2>/dev/null && { run_busy; return 1; }
            # Left by a killed run. Only one waiting run may take it over.
            if mkdir "$RUN_LOCK.reclaim" 2>/dev/null; then
                RUN_RECLAIM=1
                [ "$(cat "$RUN_LOCK/pid" 2>/dev/null)" = "$run_pid" ] && rm -rf "$RUN_LOCK"
                rm -rf "$RUN_LOCK.reclaim"
                RUN_RECLAIM=0
            fi
        fi
        run_try=$((run_try+1))
        [ "$run_try" -lt 5 ] || { run_busy; return 1; }
        sleep 1
    done
    RUN_LOCKED=1
    echo $$ > "$RUN_LOCK/pid" || { run_unlock; return 0; }
}
# Temporary files of a run that lost power: they carry our own suffixes, and no installed file or
# stock backup does. The previous copy of an audio file goes only while a file is live in its place.
# A left Wi-Fi driver lock would fail every later install.
clean_leftovers() {
    [ "$RUN_LOCKED" = 1 ] || return 0
    for d in /mnt/app/root /mnt/app/root/hooks /mnt/app/root/si-wireless /mnt/app/eso/bin/apps \
             /mnt/app/eso/hmi/lsd/jars /mnt/app/eso/hmi/lsd/images /mnt/app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh \
             /mnt/app/armle/lib/dll /mnt/system/etc /mnt/system/etc/boot /mnt/system/etc/eso/production \
             /mnt/system/etc/acdb/mmx2_8064; do
        for left in "$d"/*.carplay-new "$d"/*.carplay-new.* "$d"/*.carplay-gal.* "$d"/*.carplay-tmp.* "$d"/*.carplay-rescue.* \
                    "$d"/*.carplay-clean.* "$d"/*.carplay-block.* "$d"/*.carplay-check.* "$d"/*.carplay-scaf.* \
                    "$d"/*.audio-new.*; do
            [ -f "$left" ] || continue
            rm -f "$left" && echo "  removed $left (left by an interrupted run)"
        done
        for left in "$d"/*.audio-prev.*; do
            [ -f "$left" ] && [ -s "${left%.audio-prev.*}" ] || continue
            rm -f "$left" && echo "  removed $left (left by an interrupted run)"
        done
        for left in "$d"/*.carplay-install-lock; do
            [ -d "$left" ] || continue
            rm -rf "$left" && echo "  removed $left (left by an interrupted run)"
        done
    done
    return 0
}
# END shared run lock

echo "custom.sh: CarPlay uninstall"
single_run || exit 1
echo "Remounting app and system read-write..."
mount -uw /mnt/app    2>/dev/null || true
mount -uw /mnt/system 2>/dev/null || true
clean_leftovers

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

# BEGIN shared audio rollback (both mods must work from custom.sh alone)
DEVA_LIB=/mnt/app/armle/lib/dll/deva-ctrl-qc.so
ACDB_FILE=/mnt/system/etc/acdb/mmx2_8064/Speaker_cal.acdb
AUDIO_ENV=/mnt/app/root/hooks/carplay_audio.env

# POSIX cksum includes the byte count. Read through stdin so renames do not
# affect it. These receipts detect firmware replacements, not malicious input.
audio_id() {
    [ -s "$1" ] && [ ! -L "$1" ] || return 1
    sum=$(cksum < "$1") || return 1
    set -- $sum
    [ "$#" -ge 2 ] || return 1
    printf '%s-%s\n' "$1" "$2"
}

# 0 = installed by us with the corresponding backup, 2 = unowned/replaced,
# 1 = our patch is still live but we cannot safely recover it.
# The receipt is renamed before the file it describes. A power cut in between leaves the file of
# the previous receipt live, so that one stays as .carplay-audio-prev until both are in place.
audio_owned() {
    [ -f "$1.carplay-audio" ] || return 2
    current=
    for receipt in "$1.carplay-audio" "$1.carplay-audio-prev"; do
        [ -f "$receipt" ] || continue
        read -r variant installed original < "$receipt" || return 1
        case $1:$variant in
            "$DEVA_LIB":deva|"$DEVA_LIB":deva_512|"$DEVA_LIB":deva_512_gal|"$ACDB_FILE":acdb_512) ;;
            *) echo "FAILED invalid audio receipt for $1"; return 1 ;;
        esac
        current=$(audio_id "$1") || return 1
        [ "$current" != "$installed" ] || break
    done
    [ "$current" = "$installed" ] || return 2
    saved=$(audio_id "$1.carplay-stock") && [ "$saved" = "$original" ] || {
        echo "FAILED missing or changed audio backup for $1"; return 1
    }
}

# Stage next to each destination. Keep the previous pair and policy until
# every rename succeeds, including across /mnt/app and /mnt/system.
audio_begin() { audio_targets=; audio_drop=; }
audio_stage() {
    [ -s "$1" ] && [ ! -L "$2" ] || return 1
    audio_targets="$audio_targets $2"
    cp -p "$1" "$2.audio-new.$$" && chmod "$3" "$2.audio-new.$$" || return 1
    if [ -e "$2" ]; then
        [ -f "$2" ] && cp -p "$2" "$2.audio-prev.$$" || return 1
    fi
}
audio_cancel() {
    for f in $audio_targets; do rm -f "$f.audio-new.$$" "$f.audio-prev.$$"; done
}
audio_commit() {
    applied=
    [ -z "$audio_targets" ] || sync   # the copies are on disk before any rename
    for dest in $audio_targets; do
        if ! mv -f "$dest.audio-new.$$" "$dest"; then
            echo "FAILED activate $dest; rolling back audio"
            for f in $applied; do
                if [ -f "$f.audio-prev.$$" ]; then
                    mv -f "$f.audio-prev.$$" "$f" || {
                        echo "FAILED rollback $f; saved previous copy in $f.audio-prev.$$"; return 1
                    }
                else
                    rm -f "$f" || return 1
                fi
            done
            audio_cancel
            return 1
        fi
        applied="$dest $applied"
    done
    audio_cancel
    for f in $audio_drop; do rm -f "$f" || return 1; done
    return 0
}

# A run cut short after it put the file back, or before it patched it: the backup is the live file.
audio_drop_stock() {
    if [ -e "$1.carplay-stock" ]; then
        saved=$(audio_id "$1.carplay-stock") && [ "$saved" = "$(audio_id "$1")" ] || return 1
    fi
    audio_drop="$audio_drop $1.carplay-stock $1.carplay-audio $1.carplay-audio-prev"
}
audio_stage_restore() {
    audio_owned "$1"; owned=$?
    case $owned in
        0) audio_stage "$1.carplay-stock" "$1" "$2" || return 1
           audio_drop="$audio_drop $1.carplay-stock $1.carplay-audio $1.carplay-audio-prev" ;;
        2) audio_drop_stock "$1" ||
               echo "  WARN $1 unverified or replaced by firmware; leaving it and its backup untouched" ;;
        *) return 1 ;;
    esac
    return 0
}
restore_audio() {
    audio_begin
    audio_stage_restore "$DEVA_LIB" 755 && audio_stage_restore "$ACDB_FILE" 644 ||
        { audio_cancel; return 1; }
    audio_commit
}
# END shared audio rollback

restore_audio || { echo "FAILED restore audio; installation left intact"; exit 1; }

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
        "$DEVA_LIB.carplay-stock"|"$ACDB_FILE.carplay-stock") continue ;;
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
