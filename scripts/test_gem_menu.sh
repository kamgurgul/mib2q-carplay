#!/bin/sh
# GEM CarPlay-RGI menu on a fake unit: menu_install copies the screen + scripts,
# every .esd button points at an installed executable wrapper, actions are
# byte-identical to the mods, the dispatcher finds a card for logs, fails cleanly
# without a release, rejects unknown actions, and remove_menu cleans up.
# Every POSIX/ksh shell here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL ($1): $2"; exit 1; }
bash "$ROOT/scripts/build_gem_menu.sh" > /dev/null
MOD=$ROOT/mods/menu_install_MoreIncredibleBash/mod
awk '
    /^screen / {
        if (++pages == 1) {
            if ($2 != "\"CarPlay-RGI\"" || $3 != "main") exit 1
        } else if ($3 != "\"CarPlay-RGI\"" || !rows) exit 1
        if (seen[$2]++) exit 1
        screen = $2
        rows = 0
    }
    /sys 1 0x0100/ {
        if ((pages == 1) != ($NF ~ /\/(status|logs)[.]sh"$/) || buttons[$NF]++) exit 1
        if (pages == 1 && ((rows == 0 && $NF !~ /\/status[.]sh"$/) || (rows == 1 && $NF !~ /\/logs[.]sh"$/))) exit 1
        if (pages == 1) main_buttons++
        if ($NF ~ /\/dab_(check|clear)[.]sh"$/) {
            if (screen != "\"CarPlay_diagnostics\"") exit 1
            dab++
        }
        if ($NF ~ /\/aa_park_mlan0[.]sh"$/) {
            if (screen != "\"Android_Auto_controls\"" || (getline label) != 1 || label !~ /CarPlay [+] Android Auto, default ON/) exit 1
            park++
        }
        if ($NF ~ /\/audi_arrow[.]sh"$/) {
            if (screen != "\"Cluster_map\"" || (getline label) != 1 || label !~ /default ON/) exit 1
            arrow++
        }
        rows++
        total++
    }
    END { if (pages != 11 || main_buttons != 2 || total != 46 || dab != 2 || park != 1 || arrow != 1 || !rows) exit 1 }
' "$MOD/carplay_menu/mib2q-carplay.esd" || fail generator "GEM categories or actions"
# QNX fs-dos cannot stat "."/".." inside FAT card folders: no recursive copy/find from the card.
grep -nE '^[^#]*(cp -R|cp -r|find )' "$MOD/custom.sh" && { echo "FAIL: recursive copy from the card in menu_install"; exit 1; }
shells=
for s in /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null)" /bin/dash /bin/sh; do [ -x "$s" ] && shells="$shells $s"; done
for sh in $shells; do
    rm -rf "$T/gem" "$T/card" "$T/src" "$T/sd"
    mkdir -p "$T/gem" "$T/card/mod" "$T/src"
    cp -R "$MOD/." "$T/card/mod/"
    G=$T/gem
    CP_GEM_DIR=$G "$sh" "$T/card/mod/custom.sh" > "$T/out" 2>&1 || { cat "$T/out"; fail "$sh" "menu_install"; }
    [ -f "$G/mib2q-carplay.esd" ] || fail "$sh" "no esd installed"
    # every button path in the .esd exists (relocated to the test GEM dir) and is executable
    for p in $(sed -n 's/.*sys 1 0x0100 "\(.*\)".*/\1/p' "$G/mib2q-carplay.esd"); do
        f=$G/${p#/mnt/app/eso/hmi/engdefs/}
        [ -x "$f" ] || fail "$sh" "button target missing/not executable: $p"
    done
    for a in install uninstall logging extract_lsd aa_extract dab_cache altscreen_on altscreen_off rgd_enable rgd_disable altscreen_grid altscreen_safearea aa_cluster_on aa_cluster_off touchpad_dpad_on touchpad_dpad_off; do
        cmp -s "$ROOT/mods/${a}_MoreIncredibleBash/mod/custom.sh" "$G/scripts/carplay/actions/$a/custom.sh" \
            || fail "$sh" "action $a differs from its mod"
    done
    R=$G/scripts/carplay/run.sh
    # Exercise the installed DAB buttons with only temporary paths and stub mounts.
    D=$G/dab
    P=$D/persist
    A=$G/scripts/carplay/actions/dab_cache/custom.sh
    mkdir -p "$P/irc/sub" "$P/persistence" "$P/core/keep" "$P/SWDL" "$D/ols/rcc/epg/sub"
    touch "$P/irc/sub/file" "$P/irc/.keep" "$P/persistence/a b" "$P/core/dump" \
        "$P/core/keep/file" "$P/SWDL/amp_512" "$D/ols/rcc/epg/sub/file" "$D/ols/rcc/keep"
    ln -s "$P/SWDL" "$P/irc/sub/link"
    sed -e "s|^PERSIST=.*|PERSIST=$P|" -e "s|^OLS=.*|OLS=$D/ols|" \
        -e "s|^CHECKED=.*|CHECKED=$D/checked|" \
        -e "s|^PATH=.*|PATH=$D:/bin:/usr/bin|" "$A" > "$D/action"
    cp "$D/action" "$A"
    printf '#!/bin/sh\necho "$@" >> "%s/mounts"\n[ ! -f "%s/readonly" ]\n' "$D" "$D" > "$D/mount"
    printf '#!/bin/sh\nexit 0\n' > "$D/sync"
    # The unit has no rmdir, and its /tmp (/dev/shmem) holds no directories.
    printf '#!/bin/sh\nexit 1\n' > "$D/rmdir"
    printf '#!/bin/sh\nfor d; do case $d in "%s/checked") exit 1 ;; esac; done\nexec /bin/mkdir "$@"\n' "$D" > "$D/mkdir"
    chmod +x "$D/mount" "$D/sync" "$D/rmdir" "$D/mkdir"
    sed "s|exec /bin/sh |exec $sh |" "$R" > "$R.test"
    dab() { "$sh" "$R.test" "$1" > "$T/out" 2>&1; }
    for action in dab_check dab_clear; do
        grep -q "run.sh $action$" "$G/scripts/carplay/$action.sh" || fail "$sh" "$action button"
    done
    if dab dab_clear; then fail "$sh" "DAB cleanup without check"; fi
    dab dab_check && grep -q 'No files deleted' "$T/out" && [ ! -e "$D/mounts" ] || fail "$sh" "DAB preview"
    touch "$D/readonly"
    if dab dab_clear || dab dab_clear; then fail "$sh" "DAB remount failure or repeated confirmation"; fi
    [ -f "$P/irc/sub/file" ] && [ -f "$D/ols/rcc/epg/sub/file" ] || fail "$sh" "DAB deleted before mount"
    rm "$D/readonly"
    dab dab_check || fail "$sh" "DAB check"
    mv "$P/persistence" "$P/saved"
    ln -s "$P/SWDL" "$P/persistence"
    if dab dab_clear || [ ! -f "$P/irc/sub/file" ]; then fail "$sh" "DAB followed symlink root"; fi
    rm "$P/persistence"
    mv "$P/saved" "$P/persistence"
    dab dab_check && dab dab_clear && grep -q 'Reboot' "$T/out" || { cat "$T/out"; fail "$sh" "DAB cleanup"; }
    [ "$(grep -Fxc -- "-uw $P" "$D/mounts")" = 2 ] || fail "$sh" "DAB remount target"
    for f in "$P/irc/sub" "$P/persistence/a b" "$P/core/dump" "$D/ols/rcc/epg/sub"; do
        [ ! -e "$f" ] || fail "$sh" "DAB left $f"
    done
    for f in "$P/irc/.keep" "$P/persistence" "$P/core/keep/file" "$P/SWDL/amp_512" "$D/ols/rcc/epg" "$D/ols/rcc/keep"; do
        [ -e "$f" ] || fail "$sh" "DAB removed $f"
    done
    if dab dab_clear; then fail "$sh" "DAB confirmation reused"; fi
    rmdir "$P/persistence"
    dab dab_check && dab dab_clear && grep -q 'Nothing changed' "$T/out" || fail "$sh" "DAB empty caches"
    set +e
    CP_GEM_DIR=$G "$sh" "$R" bogus > /dev/null 2>&1; rc=$?
    [ $rc -eq 2 ] || fail "$sh" "unknown action rc=$rc"
    CP_GEM_DIR=$G CP_CARDS="$T/nocard" "$sh" "$R" install > "$T/out" 2>&1; rc=$?
    [ $rc -eq 1 ] && grep -q "no release on the SD card" "$T/out" || fail "$sh" "install without release rc=$rc"
    mkdir -p "$T/sd"; echo h > "$T/src/carplay_hook.log"
    echo "t=10.000 audio.probe enabled profile=P5152" > "$T/src/aa_cluster_hook.log"
    CP_GEM_DIR=$G CP_CARDS="$T/nocard $T/sd" CP_LOG_SRC=$T/src "$sh" "$R" logs > "$T/out" 2>&1; rc=$?
    [ $rc -eq 0 ] && [ -f "$T/sd/carplay_logs/001/tmp/carplay_hook.log" ] || { cat "$T/out"; fail "$sh" "logs not saved to card rc=$rc"; }
    cmp -s "$T/src/aa_cluster_hook.log" "$T/sd/carplay_logs/001/tmp/aa_cluster_hook.log" \
        || fail "$sh" "Android Auto audio probe log missing from SD"
    [ -f "$T/sd/carplay_logs/001-private/README.txt" ] || fail "$sh" "private log folder missing"
    # status page: read-only, from fake /tmp and /mnt/app/root files
    rm -rf "$T/st"
    mkdir -p "$T/st/tmp" "$T/st/root/hooks"
    echo 'export AUDIO_AMP_MODE=external_512' > "$T/st/root/hooks/carplay_audio.env"
    echo 'media=buffered input=5.1.2 output=8ch rate=48000Hz' > "$T/st/tmp/carplay_audio.status"
    echo 2.3.4 > "$T/st/root/hooks/carplay.version"
    # Exercise the installed switch on a temporary filesystem without mounting the HU.
    sed -e "s|/mnt/app/|$T/st/|g" -e 's/^ *mount -uw .*$/    :/' -e 's/; sync/; :/' -e 's/^ *sync$/        :/' "$R" > "$T/toggle.sh"
    grep -q 'run.sh aa_park_mlan0$' "$G/scripts/carplay/aa_park_mlan0.sh" || fail "$sh" "AA Wi-Fi button"
    off=$T/st/root/aa_wireless.park_mlan0_off
    CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out"
    grep -q 'pause idle Wi-Fi client ON' "$T/out" || fail "$sh" "AA Wi-Fi default"
    "$sh" "$T/toggle.sh" aa_park_mlan0 > "$T/out" && grep -q 'client OFF' "$T/out" \
        && [ -f "$off" ] && [ ! -e "$T/st/root/aa_wireless.off" ] || fail "$sh" "AA Wi-Fi opt-out"
    CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out"
    grep -q 'pause idle Wi-Fi client OFF' "$T/out" || fail "$sh" "AA Wi-Fi opt-out status"
    "$sh" "$T/toggle.sh" aa_park_mlan0 > "$T/out" && grep -q 'client ON' "$T/out" \
        && [ ! -e "$off" ] || fail "$sh" "AA Wi-Fi restore default"
    grep -q '/aa_voice_short.sh"' "$G/mib2q-carplay.esd" \
        && grep -q 'run.sh aa_voice_short$' "$G/scripts/carplay/aa_voice_short.sh" || fail "$sh" "AA voice button"
    "$sh" "$T/toggle.sh" aa_voice_short > "$T/out" && grep -q 'Assistant while Android Auto' "$T/out" \
        && [ -f "$T/st/root/aa_voice_short.on" ] && [ ! -e "$T/st/carplay_siri_short.on" ] || fail "$sh" "AA voice ON"
    CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out"
    grep -q 'set: .*aa_voice_short.on' "$T/out" || fail "$sh" "AA voice status"
    "$sh" "$T/toggle.sh" siri_short > "$T/out" && grep -q 'Siri while CarPlay' "$T/out" \
        && [ -f "$T/st/carplay_siri_short.on" ] && [ -f "$T/st/root/aa_voice_short.on" ] || fail "$sh" "Siri ON"
    "$sh" "$T/toggle.sh" aa_voice_short > "$T/out" && grep -q 'car voice control' "$T/out" \
        && [ ! -e "$T/st/root/aa_voice_short.on" ] && [ -f "$T/st/carplay_siri_short.on" ] || fail "$sh" "AA voice OFF"
    grep -q '/aa_main_dpi.sh"' "$G/mib2q-carplay.esd" \
        && grep -q 'run.sh aa_main_dpi$' "$G/scripts/carplay/aa_main_dpi.sh" || fail "$sh" "MMI DPI button"
    echo 133 > "$T/st/root/aa_cluster.dpi"
    for dpi in 100 120 140 160 180 200 stock; do
        "$sh" "$T/toggle.sh" aa_main_dpi > "$T/out" || fail "$sh" "MMI DPI switch"
        actual=$(cat "$T/st/root/aa_main.dpi" 2>/dev/null) || actual=stock
        [ "$actual" = "$dpi" ] && [ "$(cat "$T/st/root/aa_cluster.dpi")" = 133 ] \
            || fail "$sh" "MMI DPI expected $dpi, cockpit expected 133"
        CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out"
        grep -q "MMI DPI for next connection: $dpi$" "$T/out" || fail "$sh" "MMI DPI status"
    done
    grep -q '/aa_cluster_dpi.sh"' "$G/mib2q-carplay.esd" \
        && grep -q 'run.sh aa_cluster_dpi$' "$G/scripts/carplay/aa_cluster_dpi.sh" || fail "$sh" "cockpit DPI button"
    echo 160 > "$T/st/root/aa_main.dpi"
    # From the hand-written 133 (not a step) back to stock, then upward from stock only.
    for dpi in stock 140 160 180 200 stock; do
        "$sh" "$T/toggle.sh" aa_cluster_dpi > "$T/out" || fail "$sh" "cockpit DPI switch"
        actual=$(cat "$T/st/root/aa_cluster.dpi" 2>/dev/null) || actual=stock
        [ "$actual" = "$dpi" ] && [ "$(cat "$T/st/root/aa_main.dpi")" = 160 ] \
            || fail "$sh" "cockpit DPI expected $dpi, MMI expected 160"
        CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out"
        grep -q "cockpit DPI for next connection: $dpi$" "$T/out" || fail "$sh" "cockpit DPI status"
    done
    rm -f "$T/st/root/aa_main.dpi"
    grep -q '/cluster_scale.sh"' "$G/mib2q-carplay.esd" \
        && grep -q 'run.sh cluster_scale$' "$G/scripts/carplay/cluster_scale.sh" || fail "$sh" "cluster scale button"
    for picture in "1792 672" "1920 720" stock; do
        "$sh" "$T/toggle.sh" cluster_scale > "$T/out" || fail "$sh" "cluster scale switch"
        actual=$(cat "$T/st/root/mibr-carplay111-scale" 2>/dev/null) || actual=stock
        [ "$actual" = "$picture" ] || fail "$sh" "cluster scale expected $picture"
        CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out"
        grep -q "cluster map picture for next connection: $picture$" "$T/out" || fail "$sh" "cluster scale status"
    done
    grep -q '/aa_audio_probe.sh"' "$G/mib2q-carplay.esd" \
        && grep -q 'run.sh aa_audio_probe$' "$G/scripts/carplay/aa_audio_probe.sh" \
        || fail "$sh" "missing audio probe button or dispatcher action"
    : > "$T/st/root/aa_cluster.off"
    "$sh" "$T/toggle.sh" aa_audio_probe > "$T/out" && [ -f "$T/st/root/aa_audio.probe" ] \
        && [ -f "$T/st/root/aa_cluster.off" ] && grep -q 'audio probe ON' "$T/out" \
        && grep -q 'Enable Android Auto cluster map' "$T/out" || fail "$sh" "probe ON with map off"
    rm -f "$T/st/root/aa_cluster.off"
    "$sh" "$T/toggle.sh" aa_audio_probe > "$T/out" && [ ! -e "$T/st/root/aa_audio.probe" ] \
        && grep -q 'audio probe OFF' "$T/out" || fail "$sh" "probe OFF"
    CP_GEM_DIR=$G CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out" \
        && grep -q 'audio probe OFF for next connection' "$T/out" || fail "$sh" "probe OFF status"
    "$sh" "$T/toggle.sh" aa_audio_probe > "$T/out" && [ -f "$T/st/root/aa_audio.probe" ] \
        && grep -q 'Save logs to SD' "$T/out" && ! grep -q 'Enable Android Auto cluster map' "$T/out" \
        || fail "$sh" "probe ON with map enabled"
    [ -x "$G/scripts/carplay/rgd_per_route.sh" ] || fail "$sh" "missing guidance switch"
    for action in aa_upmix aa_measure; do
        grep -q "run.sh $action$" "$G/scripts/carplay/$action.sh" || fail "$sh" "missing $action"
        if "$sh" "$T/toggle.sh" "$action" > "$T/out"; then fail "$sh" "standard build accepted $action"; fi
    done
    echo '# AA_OUTPUT=8' >> "$T/st/root/hooks/carplay_audio.env"
    for row in 'status ON OFF' 'aa_measure ON ON' 'aa_upmix OFF ON' 'aa_measure OFF OFF' 'aa_upmix ON OFF'; do
        set -- $row
        if [ "$1" != status ]; then
            "$sh" "$T/toggle.sh" "$1" > "$T/out" && grep -q 'Reconnect over USB' "$T/out" || fail "$sh" "$1 switch"
        fi
        CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out"
        grep -q "UpMix $2, measurements $3" "$T/out" && [ -f "$T/st/root/aa_audio.probe" ] \
            || fail "$sh" "independent audio controls $row"
    done
    for state in on off on; do
        "$sh" "$T/toggle.sh" rgd_per_route > "$T/out" || fail "$sh" "guidance switch"
        actual=off
        [ ! -f "$T/st/root/carplay_rgd_per_route" ] || actual=on
        [ "$state" = "$actual" ] || fail "$sh" "guidance switch expected $state"
    done
    grep -q 'run.sh audi_arrow$' "$G/scripts/carplay/audi_arrow.sh" || fail "$sh" "Audi map arrow button"
    for state in OFF ON OFF; do
        "$sh" "$T/toggle.sh" audi_arrow > "$T/out" && grep -q "Audi map $state" "$T/out" \
            || fail "$sh" "Audi map arrow switch expected $state"
        actual=ON
        [ ! -f "$T/st/root/cluster_audi_arrow.off" ] || actual=OFF
        [ "$state" = "$actual" ] || fail "$sh" "Audi map arrow marker expected $state"
    done
    printf 'state=decoding\nsource=carplay\ndecoder=hardware\nhw_off=none\nframes=42\n' > "$T/st/tmp/altscreen_render.status"
    : > "$T/st/root/cluster_video.pause_hidden"
    : > "$T/st/root/aa_cluster.turncard_off"
    : > "$T/st/root/aa_cluster.keyframe_refocus_off"
    echo audi > "$T/st/root/cluster_map_source"
    CP_GEM_DIR=$G CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out" 2>&1; rc=$?
    [ $rc -eq 0 ] && grep -Fxq 'mib2q-carplay version: 2.3.4' "$T/out" \
        && grep -q 'AUDIO_AMP_MODE=external_512' "$T/out" && grep -q 'input=5.1.2 output=8ch' "$T/out" \
        && grep -q '^decoder=hardware' "$T/out" && grep -q 'no CarPlay cluster session' "$T/out" \
        && grep -q 'audio probe ON for next connection' "$T/out" \
        && grep -q 'set: .*carplay_rgd_per_route' "$T/out" \
        && grep -q 'set: .*cluster_audi_arrow.off' "$T/out" \
        && grep -q 'set: .*cluster_video.pause_hidden' "$T/out" \
        && grep -q 'set: .*aa_cluster.turncard_off' "$T/out" \
        && grep -q 'set: .*aa_cluster.keyframe_refocus_off' "$T/out" \
        && grep -q '^cluster map choice (long roller press): Audi$' "$T/out" || { cat "$T/out"; fail "$sh" "status page rc=$rc"; }
    # No saved choice: the phone map, as the Java default.
    rm -f "$T/st/root/cluster_map_source" "$T/st/root/hooks/carplay.version"
    CP_GEM_DIR=$G CP_TMP=$T/st/tmp CP_ROOT=$T/st/root "$sh" "$R" status > "$T/out" 2>&1; rc=$?
    [ $rc -eq 0 ] && grep -Fxq 'mib2q-carplay version: unknown' "$T/out" \
        && grep -q '^cluster map choice (long roller press): phone$' "$T/out" \
        || { cat "$T/out"; fail "$sh" "status page default map rc=$rc"; }
    # 1.6: the 1.5 turn-card switch is gone (always on with route guidance, issue #56)
    [ ! -e "$G/scripts/carplay/aa_turncard.sh" ] || fail "$sh" "aa_turncard button still in the menu"
    CP_GEM_DIR=$G "$sh" "$R" remove_menu > /dev/null 2>&1; rc=$?
    set -e
    [ $rc -eq 0 ] && [ ! -e "$G/mib2q-carplay.esd" ] && [ ! -d "$G/scripts/carplay" ] || fail "$sh" "remove_menu rc=$rc"
done
echo "GEM menu: install, button targets, actions = mods, card discovery, remove:$shells PASS"
