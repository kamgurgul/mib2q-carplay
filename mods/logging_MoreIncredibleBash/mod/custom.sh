#!/bin/sh
# M.I.B. -> Advanced Settings -> Run Custom Script: save every CarPlay log to the SD card.
# QNX 6.5 /bin/sh is ksh (pdksh) - this script stays inside its portable subset.
#
# Each run writes <card>/carplay_logs/NNN/ (001, 002, ... - numbered, because the unit's
# clock is often wrong; info.txt records what the clock said) and then creates
# /tmp/carplay_verbose, which turns on the full hook and renderer diagnostics.
#
#   1. run it once        -> saves what is there now, switches verbose on
#   2. reconnect the phone and use CarPlay (the hook reads the marker per session)
#   3. run it again       -> saves the verbose session into the next folder
#
# The marker lives in RAM and is gone after a reboot.  Nothing is deleted on the unit.
# Copyright (c) 2026 LuKa (@LuKa_dev)
set -u
PATH=/proc/boot:/bin:/usr/bin:/usr/sbin:/sbin:/mnt/app/armle/bin:/mnt/app/armle/usr/bin:/mnt/app/armle/sbin:/mnt/app/armle/usr/sbin
export PATH
unset LD_PRELOAD

case $0 in */*) D=${0%/*} ;; *) D=. ;; esac
D=$(cd "$D" && pwd) || exit 1

# The logs live in the MMX's /tmp.  Forward a manual RCC launch.
if [ ! -d /mnt/app/eso/hmi/lsd ] && [ -d /net/mmx/mnt/app/eso/hmi/lsd ]; then
    exec on -f mmx /bin/sh "$D/custom.sh" "$@"
fi

SRC=${CP_LOG_SRC:-/tmp}                  # override only for a host test
CORE=${CP_CORE_DIR:-/mnt/ota/system/core}        # dumper's cores (persistent flash)
ERRDUMP=${CP_ERRDUMP_DIR:-/mnt/ota/system/logs}  # the HMI's -DErrorDumpDir (persistent flash)
BT_APPS=${CP_BT_APPS:-/mnt/app/eso/bin/apps/bluetooth /eso/bin/apps/bluetooth}  # stock BT app
CARD=${CP_CARD:-${D%/mod}}               # this script sits in <card>/mod/ (GEM menu: CP_CARD)

# The card may be mounted read-only: remount the mount point that holds it.
can_write() { : > "$1/.carplay_write_test" 2>/dev/null && rm -f "$1/.carplay_write_test"; }
if ! can_write "$CARD"; then
    for m in "$CARD" /fs/sda0 /fs/sdb0 /fs/usb0_0 /net/mmx/fs/sda0 /net/mmx/fs/sdb0 /net/mmx/fs/usb0_0; do
        [ -d "$m/mod" ] || continue
        mount -uw "$m" 2>/dev/null
        can_write "$m" && { CARD=$m; break; }
    done
fi
can_write "$CARD" || { echo "FAILED: card at $CARD is not writable"; exit 1; }

verbose=off
[ -e /mnt/app/carplay_verbose ] || [ -e "$SRC/carplay_verbose" ] && verbose=on
BASE=$CARD/carplay_logs
mkdir -p "$BASE" || { echo "FAILED mkdir $BASE"; exit 1; }
# Next number = highest existing save + 1 (a deleted older folder is never reused).
last=0
for d in "$BASE"/*; do
    v=${d##*/}
    case $v in ''|*[!0-9]*) continue ;; esac
    while :; do case $v in 0?*) v=${v#0} ;; *) break ;; esac; done   # 008 is octal to ksh
    [ "$v" -gt "$last" ] && last=$v
done
n=$((last+1))
case $n in ?) NN=00$n ;; ??) NN=0$n ;; *) NN=$n ;; esac
OUT=$BASE/$NN
mkdir "$OUT" || { echo "FAILED mkdir $OUT"; exit 1; }
echo "custom.sh: saving CarPlay logs to $OUT"

run() {   # run <file> <command...>: best effort, output and errors into <file>
    f=$OUT/$1; shift
    "$@" > "$f" 2>&1 || echo "(exit $?)" >> "$f"
}

# ---- what the unit looks like right now ----
{
    echo "save        $NN"
    echo "date        $(date 2>&1)"
    echo "verbose     $verbose (before this run)"
    echo "card        $CARD"
    echo "script      $D/custom.sh"
} > "$OUT/info.txt"
# slog first: a wedged unit can stall the later commands (mount output cut at 10240 bytes, #22).
run sloginfo_mmx.txt sloginfo
run sloginfo_rcc.txt "${CP_ON:-on}" -f rcc sloginfo
# Flag the RCC warning seen in #103 when saving logs. It can predate the freeze
# and is not proof of a crash. Leave normal saves and the running unit quiet.
if grep -q 'watchdog warning timeout of thread .* - Tuner] expired' "$OUT/sloginfo_rcc.txt" 2>/dev/null; then
    echo "RCC         Tuner watchdog warning recorded in sloginfo_rcc.txt" >> "$OUT/info.txt"
fi
run uname.txt uname -a
run pidin_ar.txt pidin ar
run pidin_info.txt pidin info
# CPU: smartphone_integrator restarts the session when the main-screen video
# decoder makes no progress for decoderRestartTimeout (10 s on this unit), so a
# CPU-starved decoder and a broken one look identical in the hook log. Sampling
# CPU separates them: altscreen_render in software can starve dio_manager.
# The unit's hogs rejects -i (iteration count) and runs until killed, so it runs
# for a fixed time; whatever it printed is kept, but stdout to a file is block
# buffered and its last sample may be cut or missing. Two `pidin times` samples
# therefore always follow: their per-process time deltas answer the same
# question. CP_HOGS / CP_PIDIN name stand-ins for the host tests.
capture_cpu() {
    f=$OUT/hogs.txt
    hogs_bin=${CP_HOGS:-hogs}
    pidin_bin=${CP_PIDIN:-pidin}
    wait_s=${CP_HOGS_WAIT:-3}
    : > "$f"
    if command -v "$hogs_bin" >/dev/null 2>&1; then
        "$hogs_bin" -n -s 1 > "$f.raw" 2>&1 &
        hpid=$!
        sleep "$wait_s"
        kill "$hpid" 2>/dev/null || true
        wait "$hpid" 2>/dev/null || true
        echo "=== hogs -n -s 1, stopped after ${wait_s} s (last sample may be cut or missing) ===" >> "$f"
        if [ -s "$f.raw" ]; then cat "$f.raw" >> "$f"; else echo "(no output)" >> "$f"; fi
        rm -f "$f.raw"
    else
        echo "=== hogs not found ===" >> "$f"
    fi
    if command -v "$pidin_bin" >/dev/null 2>&1; then
        echo "=== pidin times sample 1 ($(date 2>&1)) ===" >> "$f"
        "$pidin_bin" times >> "$f" 2>&1 || true
        sleep "${CP_PIDIN_WAIT:-2}"
        echo "=== pidin times sample 2 ($(date 2>&1)) ===" >> "$f"
        "$pidin_bin" times >> "$f" 2>&1 || true
    else
        echo "=== pidin not found ===" >> "$f"
    fi
    if [ -s "$OUT/sloginfo_mmx.txt" ] && grep -q 'HB: ' "$OUT/sloginfo_mmx.txt" 2>/dev/null; then
        echo "=== sloginfo HB (tail) ===" >> "$f"
        grep 'HB: ' "$OUT/sloginfo_mmx.txt" | tail -n 30 >> "$f" 2>&1 || true
    fi
}
capture_cpu
run pidin_times.txt pidin times
run pidin_mem.txt pidin mem
run mount.txt mount
run df.txt df -k
run ifconfig.txt ifconfig -a
run netstat_rn.txt netstat -rn
# PF packet filter: which inbound ports are permitted on the CarPlay link. A
# stream-111 dataPort PF does not allow is accepted by the phone but never
# connected to, so these three files are the first thing to read for that.
run pfctl_rules.txt pfctl -sr
run pfctl_nat.txt pfctl -sn
run pfctl_info.txt pfctl -si
run netstat_an.txt netstat -an
run hooks_ls.txt ls -la /mnt/app/root/hooks /mnt/app/eso/hmi/lsd/jars /mnt/app/eso/bin/apps/smartphone_integrator
# Setting markers (HW decoder off, cluster map, route guidance, MMI CarPlay settings).
run markers_ls.txt ls -la /mnt/app /mnt/app/root
run carplay_stock_ls.txt find /mnt/app /mnt/system -name '*.carplay-stock'
run tmp_ls.txt ls -la "$SRC/"     # /tmp is a symlink to /dev/shmem: list what it points at
run cores_ls.txt ls -la "$CORE"
run errdump_ls.txt ls -la "$ERRDUMP"

# ---- wireless CarPlay without a dongle (from luka-dev MHI2Q-2026-12-06) ----
# Patched binaries, the autostart, the daemon and the access point.  Read-only queries
# (never a channel scan); Wi-Fi passphrases and keys are redacted, pairing keys never copied.
mkdir "$OUT/wireless"
run wireless/ls.txt ls -la /mnt/app/root/si-wireless /mnt/app/eso/bin/apps/btstack \
    /mnt/app/eso/bin/apps/btstack.carplay-stock /mnt/app/eso/bin/apps/smartphone_integrator.carplay-stock \
    /mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so /mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so.carplay-stock \
    /mnt/app/root/rc.local /mnt/app/root/rc.local.carplay-stock /mnt/app/root/rc.local.carplay-created \
    /mnt/system/etc/boot/boot.sh /mnt/system/etc/boot/boot.sh.carplay-stock /mnt/persist/carplay \
    /mnt/persist/carplay/pairing /ramdisk/var/run
# A wireless dio_manager is started from wireless_carplay.env, so its environment carries the
# access point passphrase (CP_PASSPHRASE): redacted like the env file below.
run_env() {   # run_env <file> <process>: its environment, secrets redacted
    { pidin -p "$2" env 2>&1 || echo "(exit $?)"; } |
        sed -e 's/\(PASS[^=]*=\).*/\1<redacted>/' -e 's/\(PSK[^=]*=\).*/\1<redacted>/' -e 's/\(KEY[^=]*=\).*/\1<redacted>/' \
        > "$OUT/$1" 2>&1
}
run_env wireless/dio_env.txt dio_manager
run_env wireless/si_env.txt smartphone_integrator
run wireless/daemon.txt pidin -p wireless-daemon arguments
run wireless/btstack_mem.txt pidin -p btstack mem
{
    echo "=== bss_status ==="; uaputl -i uap0 bss_status 2>&1 || true
    echo "=== sta_list ==="; uaputl -i uap0 sta_list 2>&1 || true
    echo "=== getlog ==="; uaputl -i uap0 getlog 2>&1 || true
    echo "=== sys_cfg_custom_ie ==="; uaputl -i uap0 sys_cfg_custom_ie 2>&1 || true
    echo "=== sys_config (PSK redacted) ==="
    uaputl -i uap0 sys_config 2>&1 | sed -e 's/\([Pp]ass[^=]*=\).*/\1<redacted>/' -e 's/\(PSK[^=]*=\).*/\1<redacted>/' -e 's/\(KEY[^=]*=\).*/\1<redacted>/' || true
} > "$OUT/wireless/uap0_state.txt" 2>&1
if [ -f /mnt/persist/carplay/wireless_carplay.env ]; then
    sed -e 's/\(PASS[^=]*=\).*/\1<redacted>/' -e 's/\(PSK[^=]*=\).*/\1<redacted>/' -e 's/\(KEY[^=]*=\).*/\1<redacted>/' \
        /mnt/persist/carplay/wireless_carplay.env > "$OUT/wireless/wireless_env_redacted.txt" 2>&1
fi
[ -f /tmp/uaputl.cfg ] && sed -e 's/\([Pp]ass[^=]*=\).*/\1<redacted>/' -e 's/\(PSK[^=]*=\).*/\1<redacted>/' -e 's/\(KEY[^=]*=\).*/\1<redacted>/' \
    /tmp/uaputl.cfg > "$OUT/wireless/uaputl_cfg_redacted.txt" 2>&1
if [ "$verbose" = on ]; then
    for f in /mnt/persist/carplay/wireless_policy.conf "$SRC/dhcpd.leases"; do
        [ -f "$f" ] && cp "$f" "$OUT/wireless/" 2>/dev/null
    done
fi
for f in /mnt/persist/carplay/wifi_internet \
         /mnt/app/root/rc.local /mnt/system/etc/boot/boot.sh /mnt/app/root/hooks/carplay_startup.sh \
         /mnt/system/etc/pf.conf /mnt/system/etc/pf.mlan0.conf; do
    [ -f "$f" ] && cp "$f" "$OUT/wireless/" 2>/dev/null
done
{
    for b in /mnt/app/eso/bin/apps/btstack /mnt/app/eso/bin/apps/btstack.carplay-stock \
             /mnt/app/eso/bin/apps/smartphone_integrator /mnt/app/eso/bin/apps/smartphone_integrator.carplay-stock \
             /mnt/app/root/si-wireless/smartphone_integrator /mnt/app/root/si-wireless/libsi_adapter.so \
             /mnt/app/root/hooks/libcarplay_hook.so /mnt/app/root/hooks/wireless-daemon \
             /mnt/app/root/hooks/wireless_runtime /mnt/app/root/hooks/dio_owner_exec \
             /mnt/app/eso/lib/libairplay.so /mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so \
             /mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so.carplay-stock /sbin/io-pkt-v6-hc; do
        [ -f "$b" ] || continue
        if command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$b" 2>&1; else cksum "$b" 2>&1; fi
    done
} > "$OUT/wireless/binary_hashes.txt" 2>&1

# ---- Spatial Audio / UpMix (luka-dev hook/audio) ----
# What the installer recorded, what dio_manager got, and which audio driver is live.
mkdir "$OUT/audio"
[ -f /tmp/carplay_audio.status ] && cp /tmp/carplay_audio.status "$OUT/audio/" 2>/dev/null
[ -f /mnt/app/root/hooks/carplay_audio.env ] && cp /mnt/app/root/hooks/carplay_audio.env "$OUT/audio/" 2>/dev/null
# RCC inventory uses the same pipe-separated records saved by M.I.B. backup.
# Both stock and upgraded J525s can report 0420. Keep marker evidence separate.
versions=${CP_RCC_VERSIONS:-/net/rcc/dev/shmem/version.txt}
if [ -r "$versions" ]; then
    grep -E '^AMP[^|]*\|[^|]*\|[0-9]+\|(App|Bolo)\|' "$versions" > "$OUT/audio/amplifier.txt"
fi
# pidin can put the whole environment on one line, including the Wi-Fi passphrase.
# Record just the audio policy fields, one per line.
"${CP_PIDIN:-pidin}" -p dio_manager env 2>/dev/null | (
    set -f
    while IFS= read -r line; do
        for field in $line; do
            case "$field" in
                AUDIO_AMP_MODE=*|AUDIO_DEVA_PATCHED=*|AUDIO_EXTERNAL_AMP=*|AUDIO_SPATIAL=*|\
                AUDIO_SPATIAL_ATMOS=*|AUDIO_SPATIAL_ATMOS_MODE=*|AUDIO_UPMIX_PROFILE=*|\
                AUDIO_SPATIAL_CODEC_LIB=*|AUDIO_SCENE_MASK_BLOB=*) printf '%s\n' "$field" ;;
            esac
        done
    done
) > "$OUT/audio/dio_audio_env.txt"
{
    for b in /mnt/app/armle/lib/dll/deva-ctrl-qc.so /mnt/app/armle/lib/dll/deva-ctrl-qc.so.carplay-stock \
             /mnt/system/etc/acdb/mmx2_8064/Speaker_cal.acdb /mnt/system/etc/acdb/mmx2_8064/Speaker_cal.acdb.carplay-stock \
             /mnt/app/root/hooks/libcarplay_apac.so /mnt/app/root/hooks/scene_masknet_c.bin; do
        [ -f "$b" ] || continue
        if command -v openssl >/dev/null 2>&1; then openssl dgst -sha256 "$b" 2>&1; else cksum "$b" 2>&1; fi
    done
    # Match the installer's RCC and local views of the J525 upgrade marker.
    for marker in ${CARPLAY_AMP512_MARKERS:-/net/rcc/mnt/efs-persist/SWDL/amp_512 /HBpersistence/SWDL/amp_512}; do
        if [ -f "$marker" ]; then state=present
        elif [ -d "${marker%/*}" ]; then state=absent
        else state=unavailable
        fi
        echo "amp_512 $state $marker"
    done
} > "$OUT/audio/files.txt" 2>&1

# ---- hardware H.264 decoder discovery (AltScreen OMX feasibility) ----
# Which Qualcomm OMX / video-decoder libraries the unit has, and the stock
# CarPlay receiver that already drives one (COMXVideoDecoder in dio_manager).
# libairplay.so is copied once per card (carplay_logs/hwdec/), not per save.
mkdir "$OUT/hwdec"
run hwdec/omx_libs.txt find /mnt/app /mnt/system /proc/boot /lib /usr/lib \
    \( -iname '*omx*' -o -iname '*vdec*' -o -iname '*venus*' -o -iname '*mm-*' -o -iname '*qcvideo*' \) -print
run hwdec/dio_libs.txt pidin -P dio_manager mem
if [ ! -f "$BASE/hwdec/libairplay.so" ]; then
    mkdir -p "$BASE/hwdec"
    for f in /mnt/app/eso/lib/libairplay.so /eso/lib/libairplay.so; do
        [ -f "$f" ] && { cp "$f" "$BASE/hwdec/" 2>/dev/null; break; }
    done
fi

# ---- Android Auto receiver (cluster-display profile for this firmware) ----
# gal + libautoreceiver.so are copied once per card (carplay_logs/aa/), not per save:
# a new receiver profile is made from them (docs/android-auto/firmware-porting.md).
if [ ! -f "$BASE/aa/gal" ]; then
    mkdir -p "$BASE/aa"
    [ -f /mnt/app/eso/bin/apps/gal ] && cp /mnt/app/eso/bin/apps/gal "$BASE/aa/" 2>/dev/null
    for d in /eso/lib /mnt/app/usr/lib /mnt/app/armle/lib /mnt/app/armle/lib/dll \
             /mnt/app/armle/usr/lib /mnt/app/root/lib-target /mnt/app/eso/lib; do
        [ -f "$d/libautoreceiver.so" ] && { cp "$d/libautoreceiver.so" "$BASE/aa/" 2>/dev/null; break; }
    done
    ls -l "$BASE/aa" > "$BASE/aa/ls.txt" 2>&1
    cksum "$BASE"/aa/gal "$BASE"/aa/libautoreceiver.so > "$BASE/aa/cksum.txt" 2>&1
fi

# ---- logs and captures from /tmp (never the shared-memory objects also living there) ----
mkdir "$OUT/tmp"
for f in "$SRC"/*.log "$SRC"/*.log.* "$SRC"/carplay_* "$SRC"/*.pid \
         "$SRC"/altscreen_render.* "$SRC"/altscreen111.log \
         "$SRC"/mibr-alt111* "$SRC"/mibr-carplay111.* "$SRC"/mibr-carplay111-* \
         "$SRC"/aa_cluster_view "$SRC"/aa_cluster_theme "$SRC"/aa_cluster_hidden "$SRC"/aa_cluster_stream \
         "$SRC"/aa_cluster.unpinned "$SRC"/aa_lanes "$SRC"/aa_trip \
         "$SRC"/aa_supervisor.owner; do
    [ -f "$f" ] || continue
    case ${f##*/} in
        aa_trip|carplay_manual_peer|carplay_bdaddr|dnsmasq.log|dnsmasq.log.*)
            [ "$verbose" = on ] || continue ;;
    esac
    cp "$f" "$OUT/tmp/" 2>/dev/null || echo "copy failed: $f" >> "$OUT/info.txt"
done

# ---- configs we patch ----
mkdir "$OUT/config"
for f in /mnt/system/etc/eso/production/dio_manager.json \
         /mnt/system/etc/eso/production/smartphone_integrator.json; do
    [ -f "$f" ] && cp "$f" "$OUT/config/" 2>/dev/null
done

# ---- crash dumps of our processes (dumper writes them to /mnt/ota/system/core) ----
mkdir "$OUT/core"
for f in "$CORE"/dio_manager* "$CORE"/maneuver_render* \
         "$CORE"/smartphone_integrator* "$CORE"/gal* \
         "$CORE"/altscreen_render* \
         "$CORE"/btstack* "$CORE"/wireless-daemon* "$CORE"/wireless_runtime* \
         "$CORE"/dio_owner_exec* "$CORE"/si_startup* "$CORE"/mdnsd*; do
    [ -f "$f" ] && cp "$f" "$OUT/core/" 2>/dev/null
done
# Native navigation that never comes up after power-on (dongle connected at start): the
# navigation process dumps and Elektrobit's freeze logs (30 rotating files, most of them
# empty), plus the display manager / video decoder dumps of the videoCore hangs (#10, #14).
# j9 is the HMI (our jar runs inside it): "black screen, MMI restarts" (#62) leaves a j9 core.
# The stock Bluetooth application (eso/bin/apps/bluetooth, not btstack) crashed right after a
# wireless CarPlay start and took a BT/Wi-Fi chip reset with it (first wireless car test).
for f in "$CORE"/AppStartATF* "$CORE"/navStartup* \
         "$CORE"/PNavApp* "$CORE"/DRController* \
         "$CORE"/IconProviderApp* "$CORE"/EBNavFreezeLog.[0-9]* \
         "$CORE"/displaymanager* "$CORE"/vidc* "$CORE"/j9* \
         "$CORE"/bluetooth.core* "$CORE"/bluetooth.[0-9]*.core*; do
    [ -f "$f" ] && [ -s "$f" ] && cp "$f" "$OUT/core/" 2>/dev/null
done
# With a Bluetooth app core, also the binary it belongs to (~1.3 MB, once per save, at most
# 8 MB), so the fault address can be resolved off the unit.
for f in "$OUT/core"/bluetooth.core* "$OUT/core"/bluetooth.[0-9]*.core*; do
    [ -f "$f" ] || continue
    for b in $BT_APPS; do
        [ -f "$b" ] || continue
        sz=$(wc -c < "$b" 2>/dev/null); sz=${sz##* }    # some wc pad with spaces
        case $sz in ''|*[!0-9]*) continue ;; esac
        if [ "$sz" -gt 8388608 ]; then
            echo "bluetooth binary not copied: $b is $sz bytes" >> "$OUT/info.txt"
        else
            cp "$b" "$OUT/core/bluetooth.bin" 2>/dev/null ||
                echo "copy failed: $b" >> "$OUT/info.txt"
        fi
        break
    done
    break
done

# ---- the HMI's own error dumps (j9 -DErrorDumpDir, persistent flash) ----
# Written by the stock HMI when it fails, and they survive the restart and a reboot, unlike
# /tmp.  Unknown size: at most 1 MB per file (the head) and 16 MB in all.
mkdir "$OUT/errdump"
total=0
for f in "$ERRDUMP"/*; do
    [ -f "$f" ] || continue
    sz=$(wc -c < "$f" 2>/dev/null); sz=${sz##* }    # some wc pad with spaces
    case $sz in ''|*[!0-9]*) continue ;; esac
    [ "$sz" -gt 1048576 ] && sz=1048576
    if [ $((total + sz)) -gt 16777216 ]; then
        echo "errdump: 16 MB reached, not copied: ${f##*/} and later files" >> "$OUT/info.txt"
        break
    fi
    dd if="$f" of="$OUT/errdump/${f##*/}" bs=4096 count=256 2>/dev/null ||
        echo "dd failed: $f" >> "$OUT/info.txt"
    total=$((total + sz))
done

# ---- video-core fatal dumps (read-only: the firmware owns these files) ----
# On a HW timeout the driver writes /var/log/vidc*.dat; TPM's video_fatal event then archives
# them to /var/log/ana_dumps/ramdumps/ and deletes the originals.  Grab whichever still exists,
# capped per file: the firmware dumps can be megabytes.
mkdir "$OUT/vidc"
for f in /var/log/ana_dumps/ramdumps/vidc* /var/log/vidc*.dat; do
    [ -f "$f" ] || continue
    sz=$(wc -c < "$f" 2>/dev/null); sz=${sz##* }    # some wc pad with spaces
    case $sz in ''|*[!0-9]*) continue ;; esac
    if [ "$sz" -gt 4194304 ]; then
        dd if="$f" of="$OUT/vidc/${f##*/}" bs=4096 count=1024 2>/dev/null ||
            echo "dd failed: $f" >> "$OUT/info.txt"
    else
        cp "$f" "$OUT/vidc/" 2>/dev/null || echo "copy failed: $f" >> "$OUT/info.txt"
    fi
done

# ---- native navigation's own console (on the map SD; AppStartATF, DRController, PNavApp) ----
# navStartup's start-up trace: "Report <run mode> back to ESO", StartupNaviSDK / StartupPresCon
# and "Did not receive Start Response." - how long NavSDK start took and why it failed.
# It only grows, so the newest lines.
for c in sda0 sdb0; do
    f=/fs/$c/console-navi.log
    [ -f "$f" ] && tail -n 5000 "$f" > "$OUT/console-navi_$c.log" 2>/dev/null
done

sync

# ---- switch the full diagnostics on for the next CarPlay session ----
if : > "$SRC/carplay_verbose" 2>/dev/null; then
    echo "verbose on: $SRC/carplay_verbose (hook: next phone connect; cluster renderer: now)"
else
    echo "WARN could not create $SRC/carplay_verbose"
fi
echo "DONE: $OUT"
echo "Reconnect the phone, use CarPlay, then run this again to save the verbose session."
echo "A problem only at power-on with the phone connected: GEM CarPlay-RGI -> Verbose logging ON"
echo "(survives a reboot), restart the car with the phone connected, then run this again."
