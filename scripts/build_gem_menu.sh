#!/bin/bash
# Stage the GEM (Green Engineering Menu) CarPlay-RGI screen into the menu_install
# mod: mods/menu_install_MoreIncredibleBash/mod/carplay_menu/ (generated, gitignored).
#
#   ./scripts/build_gem_menu.sh
#
# One table below is the single source for the buttons. It generates
#   mib2q-carplay.esd                 the GEM screen (one "script" entry per button)
#   scripts/carplay/<button>.sh       one-line wrapper per button -> run.sh <action>
#   scripts/carplay/run.sh            dispatcher (deploy/gem_menu/run.sh)
#   scripts/carplay/actions/<mod>/    verbatim copies of mods/<mod>_MoreIncredibleBash/mod/custom.sh
# so a button always runs exactly what the matching M.I.B. mod runs.
set -e

[ "$#" -eq 0 ] || { echo "usage: ./scripts/build_gem_menu.sh"; exit 2; }

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODS="$PROJECT_DIR/mods"
OUT="$MODS/menu_install_MoreIncredibleBash/mod/carplay_menu"
ON_UNIT=/mnt/app/eso/hmi/engdefs/scripts/carplay

# button script | run.sh action | GEM label. A screen row starts a child of CarPlay-RGI.
BUTTONS="
status|status|Installed version, audio and cluster video status
logs|logs|Save logs to SD (+ verbose on)
screen|Cluster_map
altscreen_on|altscreen_on|Cluster video (AltScreen) ON
altscreen_off|altscreen_off|Cluster video (AltScreen) OFF
audi_arrow|audi_arrow|Turn arrow on the Audi map ON / OFF (toggle, CarPlay + Android Auto, next connect, default ON)
cluster_maneuver|cluster_maneuver|Cluster map turn card ON / OFF (toggle, CarPlay, default ON)
cluster_eta|cluster_eta|Cluster map ETA ON / OFF (toggle, CarPlay, default OFF)
cluster_speed|cluster_speed|Cluster map speed limit ON / OFF (toggle, CarPlay, default OFF)
cluster_compass|cluster_compass|Cluster map compass ON / OFF (toggle, CarPlay, default OFF)
cluster_wide_all|cluster_wide_all|Cluster map all features on wide view ON / OFF (toggle, CarPlay, default OFF)
cluster_scale|cluster_scale|CarPlay cluster map scale (stock / 1792x672 / 1920x720, next connect)
screen|Route_guidance
rgd_enable|rgd_enable|Route guidance ON
rgd_disable|rgd_disable|Route guidance OFF
rgd_per_route|rgd_per_route|CarPlay guidance only during phone routes ON / OFF (next connect, default OFF)
screen|CarPlay_controls
touchpad_dpad_on|touchpad_dpad_on|Touchpad as D-pad ON (CarPlay, default)
touchpad_dpad_off|touchpad_dpad_off|Touchpad as D-pad OFF (stock touchpad)
siri_short|siri_short|Siri on short voice-key press ON / OFF (toggle, CarPlay, default OFF)
screen|Android_Auto_controls
aa_voice_short|aa_voice_short|Assistant on short voice-key press ON / OFF (toggle, Android Auto, default OFF)
aa_park_mlan0|aa_park_mlan0|Pause idle Wi-Fi client ON / OFF (wireless CarPlay + Android Auto, default ON)
screen|Android_Auto_map
aa_main_dpi|aa_main_dpi|Android Auto MMI DPI (stock / 100 / 120 / 140 / 160 / 180 / 200, next connect)
aa_cluster_dpi|aa_cluster_dpi|Android Auto cockpit DPI (stock 125 / 140 / 160 / 180 / 200, next connect)
aa_cluster_on|aa_cluster_on|Android Auto cluster map ON
aa_cluster_off|aa_cluster_off|Android Auto cluster map OFF
aa_daynight|aa_daynight|Android Auto cluster day/night ON / OFF (toggle, opt-in, test)
aa_refocus|aa_refocus|Android Auto cluster key frame on demand ON / OFF (toggle, default ON)
screen|Android_Auto_audio
aa_upmix|aa_upmix|Wired Android Auto UpMix ON / OFF (next connect, default ON)
aa_measure|aa_measure|Audio measurements ON / OFF (next connect, default OFF)
aa_audio_probe|aa_audio_probe|Android Auto audio probe ON / OFF (next connect, default OFF)
screen|Cluster_video
pause_hidden|pause_hidden|Pause cluster map while hidden ON / OFF (toggle, CarPlay + Android Auto, opt-in, test)
hwdec|hwdec|HW decoder ON / OFF (toggle, default ON)
hwdelay|hwdelay|HW decoder 2-min delayed start ON / OFF (toggle, CarPlay + Android Auto, default OFF)
noasm|noasm|Software decoder plain C (no NEON) ON / OFF (toggle, default OFF, next reboot)
screen|Map_calibration
grid|grid|Calibration grid ON / OFF (toggle)
safearea|safearea|Apply SafeArea from SD (carplay_safearea*.conf)
safearea_reset|safearea_reset|Reset SafeArea to built-in
singleview|singleview|Small-map SafeAreas ON / OFF (3 ViewAreas)
screen|CarPlay_diagnostics
verbose|verbose|Verbose logging ON / OFF (toggle, survives reboot, default OFF)
reacquire|reacquire|Re-request cluster map (test app switching)
omxprobe|omxprobe|HW decoder probe (OMX, logs only)
lsd|lsd|Copy stock lsd.jxe to SD
aa_extract|aa_extract|Copy SI, Android Auto and CarPlay files to SD + remove stuck Android Auto phone
dab_check|dab_check|DAB cache fix (1/2) - check free space and review cleanup
dab_clear|dab_clear|DAB cache fix (2/2) - DELETE cache, persistence, EPG and core files
screen|CarPlay_installation
install|install|Install / update CarPlay (release on SD)
uninstall|uninstall|Uninstall CarPlay (restore stock)
remove_menu|remove_menu|Remove this menu
"
# mod folders bundled as actions/<name>/custom.sh
ACTIONS="install uninstall logging extract_lsd aa_extract dab_cache altscreen_on altscreen_off rgd_enable rgd_disable altscreen_grid altscreen_safearea aa_cluster_on aa_cluster_off touchpad_dpad_on touchpad_dpad_off"

echo "=== GEM menu: staging $OUT ==="
rm -rf "$OUT"
mkdir -p "$OUT/scripts/carplay/actions"

for a in $ACTIONS; do
    src="$MODS/${a}_MoreIncredibleBash/mod/custom.sh"
    [ -s "$src" ] || { echo "ERROR: missing $src"; exit 1; }
    mkdir -p "$OUT/scripts/carplay/actions/$a"
    cp "$src" "$OUT/scripts/carplay/actions/$a/custom.sh"
done
cp "$PROJECT_DIR/deploy/gem_menu/run.sh" "$OUT/scripts/carplay/run.sh"

ESD="$OUT/mib2q-carplay.esd"
{
    echo "###########################################################################################"
    echo "# CarPlay-RGI (mib2q-carplay) - generated by scripts/build_gem_menu.sh, do not edit"
    echo "###########################################################################################"
    echo "screen \"CarPlay-RGI\" main"
} > "$ESD"

echo "$BUTTONS" | while IFS='|' read -r name action label; do
    [ -n "$name" ] || continue
    if [ "$name" = screen ]; then
        printf '\nscreen "%s" "CarPlay-RGI"\n' "$action" >> "$ESD"
        continue
    fi
    printf '#!/bin/sh\n# GEM CarPlay-RGI -> "%s"\nexec /bin/sh %s/run.sh %s\n' \
        "$label" "$ON_UNIT" "$action" > "$OUT/scripts/carplay/$name.sh"
    {
        echo
        echo "script"
        echo "   value   sys 1 0x0100 \"$ON_UNIT/$name.sh\""
        echo "   label   \"$label\""
    } >> "$ESD"
done

chmod 755 "$OUT"/scripts/carplay/*.sh "$OUT"/scripts/carplay/actions/*/custom.sh
echo "Staged $(grep -c '^script' "$ESD") GEM buttons, $(echo $ACTIONS | wc -w | tr -d ' ') actions."
