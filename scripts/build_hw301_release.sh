#!/usr/bin/env bash
# Build the HW301 dongle images that ship with a release, from the current
# dongle/hw301/work/src/cluster_dual.c:
#
#   scripts/build_hw301_release.sh [out_dir]      # default: release/
#
# Writes to out_dir:
#   hw301_v<code>.tar      build_dual.sh release: the image users flash
#   hw301_v<code>.tar      build_dual.sh optA: the same version with logging, for bug reports
#   hw301_SHA256SUMS.txt   SHA-256 of both (`sha256sum -c hw301_SHA256SUMS.txt`)
#
# The images are not committed (dongle/.gitignore). CI runs this for every published release
# (.github/workflows/hw301-firmware.yml) and attaches the files to it, so each release carries
# the newest build. The OTA codes come from build_dual.sh (`--code`); bump them there.
#
# Needs what build.sh needs: Docker, squashfs-tools and python3. Builds only; never touches a
# dongle.
set -euo pipefail

[ "$#" -le 1 ] || { echo "usage: scripts/build_hw301_release.sh [out_dir]" >&2; exit 2; }

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DONGLE="$PROJECT_DIR/dongle/hw301"
BUILD_DUAL="$DONGLE/work/tools/build_dual.sh"
OUT="${1:-$PROJECT_DIR/release}"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"

if command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"; else SHA="shasum -a 256"; fi

files="" summary=""
for target in release optA; do
    code="$(bash "$BUILD_DUAL" --code "$target")"
    tar="hw301_v$code.tar"
    rm -f "$OUT/$tar"
    bash "$BUILD_DUAL" "$target"
    [ -s "$DONGLE/work/out/$tar" ] || { echo "ERROR: build_dual.sh $target made no work/out/$tar" >&2; exit 1; }
    marker="$(cat "$DONGLE/work/build-v$code/web/clbuild.txt")"
    case "$marker" in "v$code-"*) ;; *) echo "ERROR: $tar has marker '$marker'" >&2; exit 1 ;; esac
    cp "$DONGLE/work/out/$tar" "$OUT/$tar"
    files="$files $tar"
    case "$target" in release) what="flash this" ;; *) what="same version + logging" ;; esac
    summary="$summary| \`$tar\` | $what | \`--version $code\` | \`$marker\` |
"
done

# shellcheck disable=SC2086  # $files: the two tar names, no spaces
(cd "$OUT" && $SHA $files) > "$OUT/hw301_SHA256SUMS.txt"

report="| file | use | flash_local.py | clbuild.txt marker |
|---|---|---|---|
$summary"
echo
echo "HW301 images in $OUT:"
printf '%s' "$report"
cat "$OUT/hw301_SHA256SUMS.txt"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    { echo "### HW301 images"; echo; printf '%s\n' "$report"; echo '```'; cat "$OUT/hw301_SHA256SUMS.txt"; echo '```'; } \
        >> "$GITHUB_STEP_SUMMARY"
fi
