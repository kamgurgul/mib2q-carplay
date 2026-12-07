#!/bin/ksh

# change this file to run any command, script or binary from SD
# no need to touch metainfo2.txt as this is outside of its reach
# final script run time is set to 300s in metainfo2.txt
# if you need more time extend FinalScriptMaxTime = XX
# add echo to output debugging information to RCC log on UART

# CarPlay issue #24 rescue: run immediately before sourcing M.I.B.'s BASICS (an
# unreadable /net/mmx/fs/sda0/config/BASICS aborts ksh before the jar is removed).
CPJ=/mnt/app/eso/hmi/lsd/jars
CPF="carplay_hook.jar carplay_hook_cn.jar ._carplay_hook.jar ._carplay_hook_cn.jar"
CPL=/mnt/system/etc/usblauncher_otg.lua

rescue_jars() {
    mount -uw /net/mmx/mnt/app 2>/dev/null
    for f in $CPF; do rm -rf "/net/mmx$CPJ/$f" 2>/dev/null; done
    mount -uw /mnt/app 2>/dev/null
    for f in $CPF; do rm -rf "$CPJ/$f" 2>/dev/null; done
    on -f mmx /bin/sh -c "mount -uw /mnt/app; cd $CPJ && rm -rf $CPF; sync" 2>/dev/null
    sync 2>/dev/null
}

# Copy via temp + rename so the backup stays for the uninstaller and a mid-copy
# reboot never truncates the live file; skip when already identical.
restore_lua() {
    p=$1
    [ -s "$p.carplay-stock" ] || return 0
    cmp -s "$p.carplay-stock" "$p" 2>/dev/null && return 0
    if { cp -p "$p.carplay-stock" "$p.carplay-rescue.$$" 2>/dev/null \
         || cp "$p.carplay-stock" "$p.carplay-rescue.$$" 2>/dev/null; } \
       && [ -s "$p.carplay-rescue.$$" ]; then
        mv -f "$p.carplay-rescue.$$" "$p" 2>/dev/null || rm -f "$p.carplay-rescue.$$" 2>/dev/null
    else
        rm -f "$p.carplay-rescue.$$" 2>/dev/null
    fi
}

rescue_lua() {
    mount -uw /net/mmx/mnt/system 2>/dev/null
    restore_lua "/net/mmx$CPL"
    mount -uw /mnt/system 2>/dev/null
    restore_lua "$CPL"
    on -f mmx /bin/sh -c "mount -uw /mnt/system 2>/dev/null; [ -s $CPL.carplay-stock ] || exit 0; cmp -s $CPL.carplay-stock $CPL 2>/dev/null && exit 0; if cp -p $CPL.carplay-stock $CPL.carplay-rescue.\$\$ 2>/dev/null && [ -s $CPL.carplay-rescue.\$\$ ]; then mv -f $CPL.carplay-rescue.\$\$ $CPL 2>/dev/null || rm -f $CPL.carplay-rescue.\$\$ 2>/dev/null; else rm -f $CPL.carplay-rescue.\$\$ 2>/dev/null; fi; sync" 2>/dev/null
    sync 2>/dev/null
}

rescue_jars
rescue_lua

if [ -r /net/mmx/fs/sda0/config/BASICS ]; then
    . /net/mmx/fs/sda0/config/BASICS
elif [ -n "${2:-}" ] && [ -r "${2}/config/BASICS" ]; then
    . "${2}/config/BASICS"
else
    echo "[stuffScript] WARN: config/BASICS not readable; CarPlay rescue completed"
    exit 0
fi

echo -ne "[stuffScript] Cool stuff found and executing...\n" | $TEE -i -a $LOG

export GEM=1
export SWDLAUTORUN=1 # allows Swdlautorun.txt in root of SD during SWDL process

# Re-run idempotently after BASICS in case /net/mmx came up later, then log state.
echo -ne "\n--- CarPlay rescue: removing carplay_hook jars --\n" | $TEE -i -a $LOG
rescue_jars
ls -l /net/mmx$CPJ 2>&1 | $TEE -i -a $LOG

echo -ne "\n--- CarPlay rescue: restoring stock usblauncher_otg.lua --\n" | $TEE -i -a $LOG
rescue_lua
ls -l /net/mmx$CPL* 2>&1 | $TEE -i -a $LOG

# The installer's display manager patch (touch cursor alpha blend fix) back to stock, when it
# left a .carplay-stock: if the screen stays dark after an install. A copy, so the backup stays.
echo -ne "\n--- CarPlay rescue: restoring stock libdm_modMain.so --\n" | $TEE -i -a $LOG
CPD=/mnt/app/eso/lib/libdm_modMain.so
mount -uw /net/mmx/mnt/app 2>/dev/null
[ -f /net/mmx$CPD.carplay-stock ] && cp /net/mmx$CPD.carplay-stock /net/mmx$CPD 2>/dev/null
on -f mmx /bin/sh -c "mount -uw /mnt/app; [ -f $CPD.carplay-stock ] && cp $CPD.carplay-stock $CPD; sync" 2>/dev/null
sync 2>/dev/null
ls -l /net/mmx$CPD* 2>&1 | $TEE -i -a $LOG

echo -ne "\n--- Load PNG to display during finalscript --\n" | $TEE -i -a $LOG
${2}/apps/showimage -load 0 ${2}/mod/images/showimage/ finalscript.png SWDL
echo -ne "\n--- Running basic backup --------------------\n" | $TEE -i -a $LOG
${2}/apps/backup -b
echo -ne "\n--- Running Launcher script -----------------\n" | $TEE -i -a $LOG
${2}/apps/launcher -all
echo -ne "\n--- Unload PNG ------------------------------\n" | $TEE -i -a $LOG
${2}/apps/showimage -unload

echo -ne "[stuffScript] Cool stuff DONE\n" | $TEE -i -a $LOG
