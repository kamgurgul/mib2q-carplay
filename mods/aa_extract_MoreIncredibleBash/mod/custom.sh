#!/bin/sh
# M.I.B. -> Advanced Settings -> Run Custom Script (or GEM -> CarPlay-RGI -> "Copy SI, Android
# Auto and CarPlay files to SD"): collect the smartphone integrator (SI), Android Auto and stock
# CarPlay/AirPlay files for off-unit analysis (SI app numbering, the receiver, and Apple's own
# pairing/crypto code to compare with this project's open-source implementation), and remove
# stuck wireless Android Auto entries from SI's device list.
#
# Writes <card>/aa_extract/:
#   si/      smartphone_integrator (stock and patched), libsi_adapter.so, SI configs
#   aa/      gal, libautoreceiver.so, gal/Android Auto/CarLife configs found on the unit
#   carplay/ dio_manager, its config, and the stock AirPlay/CarPlay/iAP/MFi/pairing libraries
#   ls.txt   listings of the folders these come from (file names and sizes only)
#   cksum.txt, info.txt, forget.txt (what the SI device-list cleanup did)
#
# Cleanup: wireless-daemon --si-forget-aa removes each wireless Android Auto phone from SI's
# device list (the entry the MMI shows as Baidu CarLife after a refused start). The phones
# are the ones given as arguments, listed one per line in <card>/aa_extract_phones.txt
# (an `aa:` key from carplay_wireless.log or the address the phone shows), or the
# Android phone Bluetooth connected in this power cycle (/tmp/aa_bt_probe).
# Wireless Android Auto stays on: a phone that connects again is announced to SI again.
#
# Reads only, except the SI device list and <card>/aa_extract/.
# QNX 6.5 /bin/sh is ksh (pdksh) - this script stays inside its portable subset.
# SPDX-License-Identifier: GPL-3.0-or-later
set -u
PATH=/proc/boot:/bin:/usr/bin:/usr/sbin:/sbin:/mnt/app/armle/bin:/mnt/app/armle/usr/bin:/mnt/app/armle/sbin:/mnt/app/armle/usr/sbin
export PATH
unset LD_PRELOAD

case $0 in */*) D=${0%/*} ;; *) D=. ;; esac
D=$(cd "$D" && pwd) || exit 1

# SI, gal and the daemon run on the MMX; forward a manual RCC launch.
U=${CP_UNIT_ROOT:-}                       # file-system prefix, only for a host test
TMPD=${CP_TMP:-/tmp}
if [ -z "$U" ] && [ ! -d /mnt/app/eso/hmi/lsd ] && [ -d /net/mmx/mnt/app/eso/hmi/lsd ]; then
    exec on -f mmx /bin/sh "$D/custom.sh" ${1+"$@"}
fi

CARD=${CP_CARD:-${D%/mod}}               # this script sits in <card>/mod/ (GEM menu: CP_CARD)
# The subshell keeps ksh's "cannot create" off the screen: a redirect after a failing one
# comes too late.
can_write() { ( : > "$1/.aa_extract_write_test" ) 2>/dev/null && rm -f "$1/.aa_extract_write_test"; }
if ! can_write "$CARD"; then
    for m in "$CARD" /fs/sda0 /fs/sdb0 /fs/usb0_0 /net/mmx/fs/sda0 /net/mmx/fs/sdb0 /net/mmx/fs/usb0_0; do
        [ -d "$m" ] || continue
        mount -uw "$m" 2>/dev/null
        can_write "$m" && { CARD=$m; break; }
    done
fi
can_write "$CARD" || { echo "FAILED: card at $CARD is not writable"; exit 1; }

OUT=$CARD/aa_extract
# A rerun starts clean: copy() keeps same-named files from two places, not from two runs.
rm -rf "$OUT/si" "$OUT/aa" "$OUT/carplay"
mkdir -p "$OUT/si" "$OUT/aa" "$OUT/carplay" || { echo "FAILED: mkdir $OUT"; exit 1; }
MAX=16777216                              # skip any single file over 16 MB
copied=0

# copy <file> <dir>: one file, size-checked, noted in info.txt.
copy() {
    [ -f "$1" ] || return 1
    sz=$(wc -c < "$1" 2>/dev/null); sz=${sz##* }    # some wc pad with spaces
    case $sz in ''|*[!0-9]*) echo "skipped $1: size unknown" >> "$OUT/info.txt"; return 1 ;; esac
    if [ "$sz" -gt "$MAX" ]; then
        echo "skipped $1: $sz bytes" >> "$OUT/info.txt"; return 1
    fi
    n=${1##*/}
    # Same name from two places (stock vs patched): keep both.
    [ -e "$2/$n" ] && n=$(echo "${1#/}" | tr / _)
    if cp "$1" "$2/$n" 2>/dev/null; then
        echo "copied $1 -> ${2#$OUT/}/$n ($sz bytes)" >> "$OUT/info.txt"
        copied=$((copied + 1))
        return 0
    fi
    echo "copy failed: $1" >> "$OUT/info.txt"
    return 1
}

{
    echo "aa_extract $(date 2>&1)"
    uname -a 2>&1
    echo "card $CARD"
} > "$OUT/info.txt"
echo "custom.sh: copying SI, Android Auto and CarPlay files to $OUT"

# ---- smartphone integrator: stock, patched (wireless), its adapter and configs ----
for f in "$U"/mnt/app/eso/bin/apps/smartphone_integrator.carplay-stock \
         "$U"/mnt/app/eso/bin/apps/smartphone_integrator \
         "$U"/mnt/app/root/si-wireless/smartphone_integrator \
         "$U"/mnt/app/root/si-wireless/libsi_adapter.so \
         "$U"/mnt/app/root/si-wireless-stage2/smartphone_integrator \
         "$U"/mnt/system/etc/eso/production/smartphone_integrator.json* \
         "$U"/etc/eso/production/smartphone_integrator.json*; do
    copy "$f" "$OUT/si"
done

# ---- Android Auto (gal) and CarLife: binaries, receiver library, configs ----
copy "$U"/mnt/app/eso/bin/apps/gal "$OUT/aa"
for d in "$U"/eso/lib "$U"/mnt/app/usr/lib "$U"/mnt/app/armle/lib "$U"/mnt/app/armle/lib/dll \
         "$U"/mnt/app/armle/usr/lib "$U"/mnt/app/root/lib-target "$U"/mnt/app/eso/lib; do
    copy "$d/libautoreceiver.so" "$OUT/aa" && break
done
for f in "$U"/mnt/app/eso/bin/apps/*arlife* "$U"/mnt/app/eso/bin/apps/*CarLife* \
         "$U"/mnt/system/etc/eso/production/*gal* "$U"/mnt/system/etc/eso/production/*arlife* \
         "$U"/mnt/system/etc/eso/production/*ndroid* "$U"/mnt/system/etc/eso/production/aa*.json \
         "$U"/mnt/app/root/aa_child.json "$U"/mnt/app/root/hooks/aa_startup.sh; do
    copy "$f" "$OUT/aa"
done

# ---- stock CarPlay host and Apple's AirPlay/pairing code (wired CarPlay uses them) ----
copy "$U"/mnt/app/eso/bin/apps/dio_manager "$OUT/carplay"
for f in "$U"/mnt/system/etc/eso/production/dio_manager.json*; do
    copy "$f" "$OUT/carplay"
done
for d in "$U"/mnt/app/eso/lib "$U"/eso/lib; do
    for f in "$d"/*irplay* "$d"/*arplay* "$d"/*arPlay* "$d"/*iap* "$d"/*iAP* "$d"/*IAP* \
             "$d"/*mfi* "$d"/*MFi* "$d"/libdio* "$d"/*dio_manager* "$d"/*oreUtils* "$d"/*oreutils* \
             "$d"/*airing*; do
        [ -e "$OUT/carplay/${f##*/}" ] || copy "$f" "$OUT/carplay"
    done
done

# ---- where these live (names and sizes only) ----
{
    for d in "$U"/mnt/app/eso/bin/apps "$U"/mnt/app/eso/lib "$U"/mnt/system/etc/eso/production \
             "$U"/mnt/app/root/si-wireless "$U"/mnt/app/root/si-wireless-stage2 \
             "$U"/mnt/app/root/hooks "$U"/mnt/persist "$U"/mnt/persist/carplay; do
        [ -d "$d" ] || continue
        echo "=== $d"
        ls -la "$d" 2>&1
    done
} > "$OUT/ls.txt"
cksum "$OUT"/si/* "$OUT"/aa/* "$OUT"/carplay/* > "$OUT/cksum.txt" 2>&1

# ---- SI device list: remove stuck wireless Android Auto entries ----
# QNX pdksh stops on "$*" without arguments under set -u.
PHONES=
[ $# -gt 0 ] && PHONES="$*"
if [ -f "$CARD/aa_extract_phones.txt" ]; then
    PHONES="$PHONES $(sed -e 's/#.*//' "$CARD/aa_extract_phones.txt" | tr -d '\r')"
fi
if [ -f "$TMPD/aa_bt_probe" ]; then
    # Java writes "<address as the phone shows it> <ms> <seq>".
    PHONES="$PHONES $(sed -n '1s/ .*//p' "$TMPD/aa_bt_probe")"
fi
PHONES=$(for p in $PHONES; do echo "$p"; done | sort -u)
DAEMON=${CP_WIRELESS_DAEMON:-/mnt/app/root/hooks/wireless-daemon}
# A wireless-daemon next to this script (a release newer than the installed one) knows
# --si-forget-aa even before that release is installed; run a copy from /tmp, not the card.
if [ -f "$D/wireless-daemon" ] && [ -n "$PHONES" ]; then
    if cp "$D/wireless-daemon" "$TMPD/aa_extract-wireless-daemon" 2>/dev/null \
        && chmod 755 "$TMPD/aa_extract-wireless-daemon"; then
        DAEMON=$TMPD/aa_extract-wireless-daemon
        echo "using the wireless-daemon from $D" >> "$OUT/info.txt"
    else
        echo "could not stage $D/wireless-daemon; using $DAEMON" >> "$OUT/info.txt"
    fi
fi
SOCK=${CP_SI_CONTROL:-$TMPD/carplay_si_control.sock}
if [ -z "$PHONES" ]; then
    echo "no phone given: nothing removed from SI (put the address in $CARD/aa_extract_phones.txt)" > "$OUT/forget.txt"
elif [ ! -x "$DAEMON" ]; then
    echo "wireless-daemon not installed ($DAEMON): nothing removed from SI" > "$OUT/forget.txt"
else
    # shellcheck disable=SC2086 # one argument per phone
    CP_SI_CONTROL=$SOCK "$DAEMON" --si-forget-aa $PHONES > "$OUT/forget.txt" 2>&1
    echo "rc=$?" >> "$OUT/forget.txt"
fi
rm -f "$TMPD/aa_extract-wireless-daemon"

sync
echo "custom.sh: $copied file(s) copied"
cat "$OUT/forget.txt"
echo "DONE. Files in $OUT. Send the aa_extract folder for analysis."
echo "The MMI's device list updates within seconds, at the latest after a restart."
