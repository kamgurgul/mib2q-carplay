#!/bin/bash
# Build every artifact and stage a complete release straight into the M.I.B.
# installer payload, mods/install_MoreIncredibleBash/mod/carplay/ (gitignored).
#
#   ./scripts/build_all.sh               # base + AltScreen + Android Auto
#   ALTSCREEN=0 ./scripts/build_all.sh   # no cluster video renderer / CarPlay video hook
#   ANDROID_AUTO=0 ./scripts/build_all.sh   # no Android Auto gal launcher / cluster hook
#   AUDIO=0 ./scripts/build_all.sh       # no Spatial Audio / UpMix (stock CarPlay audio)
#
# Android Auto route guidance (cluster arrow, HUD, lanes) lives in the jar and works
# with ANDROID_AUTO=0 too; ANDROID_AUTO adds the Android Auto cluster map video, which
# also needs the AltScreen renderer.
#
# The individual build_*.sh scripts still write to build/; this script runs them
# in order, then replaces the payload with exactly one release so a stale file
# from an earlier build can never ride along. Copy mods/install_MoreIncredibleBash/
# to the SD card afterwards.
set -e

[ "$#" -eq 0 ] || { echo "usage: [ALTSCREEN=0] [ANDROID_AUTO=0] [WIRELESS=0] [AUDIO=0] ./scripts/build_all.sh"; exit 2; }

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
ALTSCREEN="${ALTSCREEN:-1}"
[[ "$ALTSCREEN" == "0" || "$ALTSCREEN" == "1" ]] || { echo "Invalid ALTSCREEN"; exit 1; }
ANDROID_AUTO="${ANDROID_AUTO:-1}"
[[ "$ANDROID_AUTO" == "0" || "$ANDROID_AUTO" == "1" ]] || { echo "Invalid ANDROID_AUTO"; exit 1; }
# WIRELESS: wireless CarPlay without a dongle (scripts/build_wireless.sh).  0 still builds the
# wireless-capable hook (inert without the stage), but ships no wireless/ stage.
WIRELESS="${WIRELESS:-1}"
[[ "$WIRELESS" == "0" || "$WIRELESS" == "1" ]] || { echo "Invalid WIRELESS"; exit 1; }
# AUDIO: Spatial Audio, Dolby Atmos and UpMix (luka-dev hook/audio): the hook's audio module,
# libcarplay_apac.so, the UpMix mask net, the MMI format badges and binpatch.py for the
# installer's audio stage (deva-ctrl-qc.so, external amplifiers only).
AUDIO="${AUDIO:-1}"
[[ "$AUDIO" == "0" || "$AUDIO" == "1" ]] || { echo "Invalid AUDIO"; exit 1; }
B="$PROJECT_DIR/build"
DEST="$PROJECT_DIR/mods/install_MoreIncredibleBash/mod/carplay"

HOOK_AUDIO="$AUDIO" bash "$SCRIPT_DIR/build_hook.sh"
[ "$WIRELESS" = 1 ] && bash "$SCRIPT_DIR/build_wireless.sh"
bash "$SCRIPT_DIR/build_renderers.sh"
AUDIO="$AUDIO" bash "$SCRIPT_DIR/build_java.sh"
if [ "$ALTSCREEN" = 1 ]; then
    bash "$SCRIPT_DIR/build_altscreen_render.sh"
    bash "$SCRIPT_DIR/build_altscreen_hook.sh"
fi
[ "$ANDROID_AUTO" = 1 ] && bash "$SCRIPT_DIR/build_aa_hook.sh"
# GEM CarPlay-RGI menu (menu_install mod): bundles the current mod scripts.
bash "$SCRIPT_DIR/build_gem_menu.sh"

FILES=(
    "$B/libcarplay_hook.so"
    "$B/maneuver_render"
    "$B/carplay_hook.jar"
    "$B/VERSION"
    "$B/nav_boost"
    "$PROJECT_DIR/maneuver_render/resources/flag_atlas.rgba"
    "$PROJECT_DIR/deploy/hmi/HMIEarlyAppsEvoHigh/2199999.png"
    "$PROJECT_DIR/deploy/smartphone_integrator/carplay_startup.sh"
    "$PROJECT_DIR/deploy/smartphone_integrator/carplay_monitor.sh"
    "$PROJECT_DIR/deploy/smartphone_integrator/carplay_processes.sh"
    "$PROJECT_DIR/deploy/smartphone_integrator/carplay_cleanup.sh"
    "$PROJECT_DIR/deploy/smartphone_integrator/carplay_child.json"
)
# Chinese firmware: only when build_java.sh had a CN stock jar to compile against.
[ -e "$B/carplay_hook_cn.jar" ] && FILES+=("$B/carplay_hook_cn.jar")
[ "$ALTSCREEN" = 1 ] && FILES+=("$B/altscreen_render" "$B/libaltscreen111_mhi2q.so")
[ "$ANDROID_AUTO" = 1 ] && FILES+=("$B/libaa_cluster_hook.so"
    "$PROJECT_DIR/deploy/smartphone_integrator/aa_startup.sh"
    "$PROJECT_DIR/deploy/smartphone_integrator/aa_child.json")
[ "$AUDIO" = 1 ] && FILES+=("$B/libcarplay_apac.so"
    "$PROJECT_DIR/models/scene-masknet-c/scene_masknet_c.bin"
    "$PROJECT_DIR/deploy/hmi/carplay_badge_20.png"
    "$PROJECT_DIR/deploy/hmi/carplay_badge_51.png"
    "$PROJECT_DIR/deploy/hmi/carplay_dolby_atmos.png"
    "$PROJECT_DIR/deploy/binpatch/binpatch.py")

for f in "${FILES[@]}"; do
    [ -s "$f" ] || { echo "ERROR: missing build output $f"; exit 1; }
done

echo "=== Staging $DEST ==="
mkdir -p "$DEST"
find "$DEST" -mindepth 1 ! -name .gitkeep -exec rm -rf {} +
cp "${FILES[@]}" "$DEST/"
echo "$AUDIO" > "$DEST/audio.mode"

if [ "$WIRELESS" = 1 ]; then
    # Wireless stage, verified file by file on the unit (wireless_install.py verify-stage)
    # before anything is patched: carplay/wireless/ + its manifest, the four MicroPython
    # patchers, and the Wi-Fi driver payload.
    W="$DEST/wireless"; WB="$B/wireless"; WI="$PROJECT_DIR/wireless/integration"
    mkdir -p "$W/si" "$W/hooks" "$DEST/wifi/runtime"
    cp "$WB/btstack_graft.bin" "$WB/btstack_graft.json" "$WB/si_startup" "$W/"
    cp "$WB/libsi_adapter.so" "$W/si/"
    cp "$WB/wireless-daemon" "$WB/dio_owner_exec" "$WB/wireless_runtime" "$WB/mdns_probe" \
       "$WB/wireless_autoconf" "$WB/carplay_install_prep" \
       "$WI/wireless_si_runtime.sh" "$WI/pf_reload_wireless.sh" "$WI/rc_local_manage.sh" "$W/hooks/"
    chmod 755 "$W/hooks/wireless_si_runtime.sh" "$W/hooks/pf_reload_wireless.sh" "$W/hooks/rc_local_manage.sh"
    for f in wireless_install.py btstack_patcher.py si_wireless_patcher.py wifi_runtime.py; do
        cp "$PROJECT_DIR/deploy/binpatch/$f" "$DEST/"
    done
    cp "$PROJECT_DIR/deploy/wifi/runtime/wifi_code.bin" "$PROJECT_DIR/deploy/wifi/runtime/wifi_state.bin" \
       "$PROJECT_DIR/deploy/wifi/runtime/payload_manifest.json" "$DEST/wifi/runtime/"
    for f in "$W"/btstack_graft.bin "$W"/btstack_graft.json "$W"/si_startup "$W"/si/* "$W"/hooks/* \
             "$DEST"/wireless_install.py "$DEST"/btstack_patcher.py "$DEST"/si_wireless_patcher.py "$DEST"/wifi_runtime.py \
             "$DEST"/wifi/runtime/*; do
        [ -s "$f" ] || { echo "ERROR: empty wireless stage file $f"; exit 1; }
    done
    if command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"; else SHA="shasum -a 256"; fi
    {
        echo '{'
        echo '  "btstack_graft_abi": 2,'
        echo '  "files": {'
        (cd "$W" && find . -type f ! -name manifest.json | sed 's|^\./||' | LC_ALL=C sort) |
            while IFS= read -r rel; do
                sum=$(cd "$W" && $SHA "$rel" | cut -d' ' -f1)
                printf '    "%s": "%s",\n' "$rel" "$sum"
            done | sed '$ s/,$//'
        echo '  },'
        echo '  "profile": "si-stage2-wireless-universal",'
        echo '  "si_abi_version": 3'
        echo '}'
    } > "$W/manifest.json"
    echo "wireless stage: $(grep -cE '": "[0-9a-f]{64}"' "$W/manifest.json") files in carplay/wireless/manifest.json"
fi

(cd "$DEST" && ls -l | sed 1d)
echo "Release staged ($(( ${#FILES[@]} )) files, ALTSCREEN=$ALTSCREEN ANDROID_AUTO=$ANDROID_AUTO WIRELESS=$WIRELESS AUDIO=$AUDIO). Copy mods/install_MoreIncredibleBash/ to the SD card."
