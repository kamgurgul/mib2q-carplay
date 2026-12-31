#!/bin/bash
# Build a complete, versioned release: release/mib2q-carplay-<version>/ and its .zip.
#
#   ./scripts/build_release.sh              # the newest docs/release/CHANGELOG-<version>.md, full build first
#   VERSION=1.6 ./scripts/build_release.sh  # explicit version (its RELEASE_NOTES-<version>.md must exist)
#   NO_BUILD=1 ./scripts/build_release.sh   # reuse the current staged build
#   AA_ROUTE_LAB=8 ./scripts/build_release.sh  # separate AA timing trial (6 or 8 channels)
#
#   AA_UPMIX_OUTPUT=8 ./scripts/build_release.sh  # experimental wired J525 output
#
# Layout:
#   SD-CARD/mod/custom.sh, command.sh   one-run setup (CarPlay + Green Engineering Menu)
#   SD-CARD/mod/install/                CarPlay installer (install mod), reads ../../carplay
#   SD-CARD/mod/menu/                   GEM menu installer (menu_install mod)
#   SD-CARD/carplay/                    the release incl. carplay_hook.jar and carplay_hook_cn.jar, + VERSION
#   extras/MIB-mods/<name>/mod/         single M.I.B. scripts for use without the menu
#   extras/rescue-card/                 files for a card that removes the HMI jar when the MMI does not boot
#   RELEASE_NOTES.md, THIRD_PARTY_NOTICES.md, LICENSE, licenses/, SHA256SUMS.txt, VERSION
set -euo pipefail

[ "$#" -eq 0 ] || { echo "usage: [VERSION=x.y] [NO_BUILD=1] ./scripts/build_release.sh"; exit 2; }

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
# Default: the version of the newest changelog, the release being worked on. A fixed default
# went stale (1.5 while the tree was 1.6) and labelled new code with the old version.
latest_changelog_version() {
    ls "$PROJECT_DIR/docs/release" | sed -n 's/^CHANGELOG-\([0-9][0-9.]*\)\.md$/\1/p' \
        | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1
}
VERSION="${VERSION:-$(latest_changelog_version)}"
[ -n "$VERSION" ] || { echo "ERROR: no docs/release/CHANGELOG-<version>.md; set VERSION="; exit 1; }
NAME="mib2q-carplay-$VERSION"
AA_ROUTE_LAB="${AA_ROUTE_LAB:-0}"
AA_UPMIX_OUTPUT="${AA_UPMIX_OUTPUT:-0}"
LAB=
case "$AA_ROUTE_LAB:$AA_UPMIX_OUTPUT" in
    0:0) ;;
    6:0|8:0) LAB=route; WIDTH=$AA_ROUTE_LAB ;;
    0:8) LAB=output; WIDTH=8 ;;
    *) echo "ERROR: choose AA_ROUTE_LAB=6 or 8, or AA_UPMIX_OUTPUT=8"; exit 2 ;;
esac
if [ -n "$LAB" ]; then
    [[ "${AUDIO:-1}" == 1 && "${ANDROID_AUTO:-1}" == 1 ]] || {
        echo "ERROR: AA lab builds need AUDIO=1 and ANDROID_AUTO=1"; exit 2;
    }
    NAME="$NAME-aa-$LAB$WIDTH"
fi
OUT="$PROJECT_DIR/release/$NAME"
MODS="$PROJECT_DIR/mods"
STAGED="$MODS/install_MoreIncredibleBash/mod/carplay"
NOTES="$PROJECT_DIR/docs/release/RELEASE_NOTES-$VERSION.md"
FFMPEG_LICENSE_URL="https://raw.githubusercontent.com/FFmpeg/FFmpeg/n6.1.5/COPYING.LGPLv2.1"

[ -f "$NOTES" ] || { echo "ERROR: missing $NOTES (release notes for $VERSION; VERSION=x.y builds another release)"; exit 1; }

if [ "${NO_BUILD:-0}" != 1 ]; then
    CARPLAY_BUILD_ID="$VERSION" bash "$PROJECT_DIR/scripts/build_all.sh"
fi

RELEASE_FILES="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh
carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh carplay_hook.jar carplay_hook_cn.jar
carplay_child.json altscreen_render libaltscreen111_mhi2q.so
libaa_cluster_hook.so aa_startup.sh aa_child.json nav_boost 2199999.png audio.mode"
for f in $RELEASE_FILES; do
    [ -s "$STAGED/$f" ] || { echo "ERROR: $STAGED/$f missing - run without NO_BUILD=1"; exit 1; }
done
# Spatial Audio / UpMix (build_all.sh AUDIO=1): all of these or none.
AUDIO_RELEASE_FILES="libcarplay_apac.so scene_masknet_c.bin carplay_badge_20.png carplay_badge_51.png
carplay_dolby_atmos.png binpatch.py"
AUDIO_STAGED=0
for f in $AUDIO_RELEASE_FILES; do
    [ -e "$STAGED/$f" ] || continue
    [ -f "$STAGED/$f" ] && [ -s "$STAGED/$f" ] || { echo "ERROR: invalid audio file $f"; exit 1; }
    AUDIO_STAGED=$((AUDIO_STAGED + 1))
done
case "$(cat "$STAGED/audio.mode"):$AUDIO_STAGED" in
    0:0) echo "Audio: not in this release (AUDIO=0)" ;;
    1:6) ;;
    *) echo "ERROR: audio.mode inconsistent with $AUDIO_STAGED staged audio files - run without NO_BUILD=1"; exit 1 ;;
esac
if [ -n "$LAB" ]; then
    [ "$AUDIO_STAGED" = 6 ] && [ "$(cat "$STAGED/VERSION")" = "$VERSION" ] || {
        echo "ERROR: AA lab build needs matching staged version and audio assets"; exit 1;
    }
    bash "$PROJECT_DIR/scripts/build_aa_hook.sh" "--$LAB-lab" "$WIDTH"
fi
[ -s "$MODS/menu_install_MoreIncredibleBash/mod/carplay_menu/mib2q-carplay.esd" ] \
    || bash "$PROJECT_DIR/scripts/build_gem_menu.sh"

echo "=== Assembling $OUT ==="
rm -rf "$OUT" "$OUT.zip"
mkdir -p "$OUT/SD-CARD/mod/install" "$OUT/SD-CARD/mod/menu" "$OUT/SD-CARD/carplay" \
         "$OUT/extras/MIB-mods" "$OUT/licenses"

# SD card: release payload
for f in $RELEASE_FILES; do cp "$STAGED/$f" "$OUT/SD-CARD/carplay/"; done
# Keep the normal stage intact. Copy only the selected hook, never the bench files.
if [ -n "$LAB" ]; then
    trial="$PROJECT_DIR/build/aa-$LAB-lab-$WIDTH/libaa_cluster_hook.so"
    cp "$trial" "$OUT/SD-CARD/carplay/"
    if [ "$LAB" = output ]; then
        cmp "$STAGED/binpatch.py" "$PROJECT_DIR/deploy/binpatch/binpatch.py"
        if command -v sha256sum >/dev/null 2>&1; then digest=$(sha256sum < "$trial"); else digest=$(shasum -a 256 < "$trial"); fi
        printf 'aa-output8-%s\n' "${digest%% *}" > "$OUT/SD-CARD/carplay/audio.mode"
    fi
fi
[ "$AUDIO_STAGED" = 0 ] || for f in $AUDIO_RELEASE_FILES; do cp "$STAGED/$f" "$OUT/SD-CARD/carplay/"; done
echo "$VERSION" > "$OUT/SD-CARD/carplay/VERSION"
# Wireless CarPlay stage (scripts/build_all.sh WIRELESS=1): checked file by file on the unit.
if [ -f "$STAGED/wireless/manifest.json" ]; then
    cp -R "$STAGED/wireless" "$OUT/SD-CARD/carplay/"
    for f in wireless_install.py btstack_patcher.py si_wireless_patcher.py wifi_runtime.py; do
        [ -s "$STAGED/$f" ] || { echo "ERROR: $STAGED/$f missing - run without NO_BUILD=1"; exit 1; }
        cp "$STAGED/$f" "$OUT/SD-CARD/carplay/"
    done
    mkdir -p "$OUT/SD-CARD/carplay/wifi"
    cp -R "$STAGED/wifi/runtime" "$OUT/SD-CARD/carplay/wifi/"
    chmod 755 "$OUT/SD-CARD/carplay/wireless/si_startup" "$OUT/SD-CARD/carplay/wireless/si/"* \
        "$OUT/SD-CARD/carplay/wireless/hooks/"*
fi

# SD card: one-run setup + the two installers it calls
cp "$PROJECT_DIR/deploy/release/setup_custom.sh" "$OUT/SD-CARD/mod/custom.sh"
cp "$MODS/install_MoreIncredibleBash/mod/command.sh" "$OUT/SD-CARD/mod/command.sh"
cp "$MODS/install_MoreIncredibleBash/mod/custom.sh" "$OUT/SD-CARD/mod/install/custom.sh"
cp "$MODS/menu_install_MoreIncredibleBash/mod/custom.sh" "$OUT/SD-CARD/mod/menu/custom.sh"
cp -R "$MODS/menu_install_MoreIncredibleBash/mod/carplay_menu" "$OUT/SD-CARD/mod/menu/"

# Extras: single M.I.B. mods (the setup covers install + menu)
for m in uninstall logging altscreen_on altscreen_off rgd_enable rgd_disable \
         altscreen_grid altscreen_safearea extract_lsd aa_extract aa_cluster_on aa_cluster_off touchpad_dpad_on touchpad_dpad_off; do
    src="$MODS/${m}_MoreIncredibleBash/mod"
    [ -s "$src/custom.sh" ] || { echo "ERROR: missing $src/custom.sh"; exit 1; }
    mkdir -p "$OUT/extras/MIB-mods/$m/mod"
    for f in "$src"/*; do
        case "${f##*/}" in last-carplay-*.log) continue ;; esac
        cp -R "$f" "$OUT/extras/MIB-mods/$m/mod/"
    done
    # Older M.I.B. release zips run command.sh: every mod gets the forwarder.
    [ -f "$OUT/extras/MIB-mods/$m/mod/command.sh" ] \
        || cp "$MODS/install_MoreIncredibleBash/mod/command.sh" "$OUT/extras/MIB-mods/$m/mod/command.sh"
done

# Rescue card files (mods/rescue_MoreIncredibleBash/README.md): needed when it is too late to look for them.
mkdir -p "$OUT/extras/rescue-card/Launcher"
cp "$MODS/rescue_MoreIncredibleBash/Swdlautorun.txt" "$MODS/rescue_MoreIncredibleBash/README.md" "$OUT/extras/rescue-card/"
cp "$MODS/rescue_MoreIncredibleBash/Launcher/stuff.sh" "$OUT/extras/rescue-card/Launcher/"

# Documents
cp "$NOTES" "$OUT/RELEASE_NOTES.md"
cp "$PROJECT_DIR/docs/release/THIRD_PARTY_NOTICES.md" "$OUT/THIRD_PARTY_NOTICES.md"
cp "$PROJECT_DIR/LICENSE" "$OUT/LICENSE"
echo "$VERSION" > "$OUT/VERSION"
# Prefer the license from the same FFmpeg sources used by build_altscreen_render.sh.
FFMPEG_TAR="$PROJECT_DIR/build/ffmpeg-6.1.5.tar.gz"
FFMPEG_LICENSE="$OUT/licenses/FFmpeg-COPYING.LGPLv2.1"
if [ -s "$FFMPEG_TAR" ]; then
    tar -xOzf "$FFMPEG_TAR" ffmpeg-6.1.5/COPYING.LGPLv2.1 > "$FFMPEG_LICENSE"
else
    curl -fsSL "$FFMPEG_LICENSE_URL" -o "$FFMPEG_LICENSE"
fi
[ -s "$FFMPEG_LICENSE" ] || { echo "ERROR: missing FFmpeg LGPL text"; exit 1; }
# Wireless CarPlay: Opus (built into libcarplay_hook.so), Monocypher (pairing), json-rust (daemon).
[ -s "$PROJECT_DIR/build/opus-LICENSE.txt" ] && cp "$PROJECT_DIR/build/opus-LICENSE.txt" "$OUT/licenses/Opus-COPYING.txt"
cp "$PROJECT_DIR/hook/wireless/monocypher/LICENCE.md" "$OUT/licenses/Monocypher-LICENCE.md"
cp "$PROJECT_DIR/wireless/daemon/vendor/json/LICENSE-MIT" "$OUT/licenses/json-rust-LICENSE-MIT"

find "$OUT" -name '*.sh' -exec chmod 755 {} +
chmod 755 "$OUT/SD-CARD/carplay/maneuver_render" "$OUT/SD-CARD/carplay/altscreen_render" "$OUT/SD-CARD/carplay/nav_boost"

if command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"; else SHA="shasum -a 256"; fi
(cd "$OUT" && find SD-CARD extras -type f | LC_ALL=C sort | xargs $SHA) > "$OUT/SHA256SUMS.txt"

(cd "$PROJECT_DIR/release" && rm -f "$NAME.zip" && zip -qr "$NAME.zip" "$NAME")
echo "Release: $OUT"
echo "Zip:     $PROJECT_DIR/release/$NAME.zip ($(du -h "$PROJECT_DIR/release/$NAME.zip" | cut -f1))"
echo "HW301:   not in the zip; publishing the release runs .github/workflows/hw301-firmware.yml,"
echo "         which builds the newest dongle images and attaches them to it"
