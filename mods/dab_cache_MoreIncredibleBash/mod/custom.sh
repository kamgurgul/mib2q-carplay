#!/bin/sh
# CarPlay-RGI -> CarPlay_diagnostics -> DAB cache fix (MIB Wiki).
# GEM runs on MMX. RCC's /HBpersistence is visible over Qnet at PERSIST,
# and the wiki's /net/mmx/mnt/ols/rcc/epg is local to this process.
# SPDX-License-Identifier: GPL-3.0-or-later
set -u
PATH=/proc/boot:/bin:/usr/bin:/usr/sbin:/sbin:/mnt/app/armle/bin:/mnt/app/armle/usr/bin:/mnt/app/armle/sbin:/mnt/app/armle/usr/sbin
export PATH
unset LD_PRELOAD

PERSIST=/net/rcc/mnt/efs-persist
OLS=/mnt/ols
CHECKED=/tmp/carplay_dab_checked

fail() { echo "FAILED: $1"; exit 1; }

# An empty file in RAM gives a single confirmation per successful check.
# Not a directory: /tmp is /dev/shmem on the unit and holds none, and there
# is no rmdir. Consume it before any work, including a failed mount or retry.
case ${1:-} in
    dab_check) rm -f "$CHECKED" ;;
    dab_clear)
        [ -f "$CHECKED" ] || fail "Run DAB cache fix (1/2) first."
        rm -f "$CHECKED" && [ ! -e "$CHECKED" ] || fail "Cannot consume the confirmation. No files deleted."
        ;;
    *) echo "usage: custom.sh dab_check|dab_clear"; exit 2 ;;
esac

[ -d "$PERSIST" ] || fail "RCC persistence unavailable."
for dir in "$PERSIST" "$PERSIST/irc" "$PERSIST/persistence" "$PERSIST/core" "$OLS" "$OLS/rcc" "$OLS/rcc/epg"; do
    [ ! -L "$dir" ] || fail "Refusing symbolic link $dir"
    [ ! -e "$dir" ] || { [ -d "$dir" ] && [ -r "$dir" ] && [ -x "$dir" ]; } || fail "Cannot read directory $dir"
done

echo "RCC persistence space (KiB)"
df -kP "$PERSIST" || fail "Cannot check RCC free space."
if [ "$1" = dab_check ]; then
    echo "No files deleted. For DAB units near 100% used only."
    echo "Back up first. Step 2 permanently deletes these files."
    echo "RCC irc/* and persistence/* including subfolders"
    echo "RCC core/* files and MMX /mnt/ols/rcc/epg/*"
    : > "$CHECKED" || fail "Cannot enable confirmation."
    echo "To proceed, select DAB cache fix (2/2) before reboot."
    exit 0
fi

# Keep the four roots, top-level dotfiles and any directories under core.
# Missing caches are normal. Avoid one huge argument list on a full unit.
removed=0
for dir in "$PERSIST/irc" "$PERSIST/persistence" "$OLS/rcc/epg" "$PERSIST/core"; do
    [ -d "$dir" ] || continue
    [ ! -L "$dir" ] || fail "Refusing symbolic link $dir"
    for entry in "$dir"/*; do
        if [ -L "$entry" ] || [ -f "$entry" ]; then
            flags=-f
        elif [ "$dir" != "$PERSIST/core" ] && [ -d "$entry" ]; then
            flags=-Rf
        else
            continue
        fi
        if [ "$removed" -eq 0 ]; then
            mount -uw "$PERSIST" || fail "Cannot remount RCC persistence. No files deleted."
        fi
        rm "$flags" "$entry" || fail "Cleanup incomplete at $dir"
        removed=$((removed + 1))
    done
done
if [ "$removed" -eq 0 ]; then
    echo "No DAB cache entries or core files found. Nothing changed."
    exit 0
fi
sync || fail "Cleanup finished but sync failed."
echo "RCC persistence after cleanup (KiB)"
df -kP "$PERSIST" || echo "WARNING: Cannot check remaining space."
echo "DONE. Reboot the head unit from M.I.B."
