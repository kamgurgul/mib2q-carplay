#!/usr/bin/env bash
# Format the tracked C and Java files with pinned formatters, run in Docker:
#
#   C          clang-format 23.1.5        .clang-format, .clang-format-ignore
#   Java       google-java-format 2.0.0   --aosp (4-space indent) --max-line-length=120
#
#   scripts/format.sh                      format all tracked files in place
#   scripts/format.sh --check              change nothing: list the files that need formatting,
#                                          exit 1 if there are any (for CI)
#   scripts/format.sh [--check] c|java     only this language
#   scripts/format.sh [--check] FILE...    only these files (tracked or not)
#
# Not formatted:
#   java_patch/de/   full replacements of stock classes. tests/audit_java_sources.py diffs them
#                    line by line against the decompiled stock code, so they keep its layout.
#   java_patch/com/luka/carplay/tone/, tools/java/, tools/qsa-emu/ and their upstream tests:
#                    luka-dev's audio code and tools, kept verbatim so they re-sync from upstream.
#   .clang-format-ignore lists the vendored C headers and the upstream C code.
#
# The tools are fetched once into build/format-tools/ (git-ignored) and run in Docker like the
# builds, so every machine and CI formats alike. Works from Git Bash on Windows as well.
set -euo pipefail

CLANG_FORMAT_VERSION=23.1.5
GJF_VERSION=2.0.0
GJF_SHA256=c351f587e6dd1f11836be7296894ea2ab3bd91847dbd14101f4f04d390380fe9   # google-java-format_linux-x86-64
GJF_ARGS="--aosp --max-line-length=120"
JAVA_EXCLUDES="java_patch/de/ java_patch/com/luka/carplay/tone/ java_patch/com/luka/carplay/core/CarPlayAudioFocusPolicy.java
tests/SoundControlAvailabilityTest.java tests/SoundProcessingPersistTest.java tests/SoundProcessingProfilesTest.java
tests/AudioLatencyPatchTest.java tools/java/ tools/qsa-emu/"
PY_IMAGE=python:3.12-slim      # glibc: runs the clang-format wheel and the gjf native binary

usage() { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TOOLS_REL=build/format-tools
TOOLS="$PROJECT_DIR/$TOOLS_REL"

# FILE args are relative to the caller's directory; keep them relative to the repo root.
check=0 langs="" files=()
for a in "$@"; do
    case "$a" in
        --check) check=1 ;;
        -h|--help) usage ;;
        c|java) langs="$langs $a" ;;
        -*) echo "unknown option: $a" >&2; usage ;;
        *)
            [ -f "$a" ] || { echo "no such file: $a" >&2; exit 2; }
            abs="$(cd "$(dirname "$a")" && pwd)/$(basename "$a")"
            case "$abs" in
                "$PROJECT_DIR"/*) files+=("${abs#"$PROJECT_DIR"/}") ;;
                *) echo "not in this repository: $a" >&2; exit 2 ;;
            esac ;;
    esac
done
[ -z "$langs" ] || [ "${#files[@]}" -eq 0 ] || { echo "give languages or files, not both" >&2; exit 2; }
cd "$PROJECT_DIR"
mkdir -p "$TOOLS"

# Docker: Git Bash on Windows needs a Windows path for the mount and, for docker only, no path
# conversion (curl below needs it). On Linux run as the caller so files keep their owner.
SRC_MOUNT="$PROJECT_DIR"
if pwd -W >/dev/null 2>&1; then SRC_MOUNT="$(pwd -W)"; fi
USER_OPT=""
[ "$(uname -s)" != Linux ] || USER_OPT="--user=$(id -u):$(id -g)"
# google-java-format ships only a linux-x86-64 binary: format_java sets this, so arm64 hosts
# (Apple Silicon) run it in an emulated amd64 container. clang-format is pip-installed natively.
PLATFORM_OPT=""
docker info >/dev/null 2>&1 || { echo "Docker is not running" >&2; exit 1; }
run() { local image="$1"; shift; MSYS_NO_PATHCONV=1 docker run --rm ${PLATFORM_OPT:+"$PLATFORM_OPT"} ${USER_OPT:+"$USER_OPT"} -e HOME=/tmp -v "$SRC_MOUNT":/src -w /src "$image" "$@"; }

# NUL-separated list of existing files for one language: the tracked ones, or the FILE args.
list_files() {
    local lang="$1" out="$TOOLS/$1.list" f
    : > "$out"
    if [ "${#files[@]}" -gt 0 ]; then
        for f in "${files[@]}"; do
            case "$lang:$f" in
                c:*.c|c:*.h|java:*.java) ;;
                *) continue ;;
            esac
            skip=
            for x in $JAVA_EXCLUDES; do case "$lang:$f" in java:"$x"*) skip=1 ;; esac; done
            [ -n "$skip" ] && { echo "skipped (stock replacement or upstream code): $f" >&2; continue; }
            printf '%s\0' "$f" >> "$out"
        done
    else
        case "$lang" in
            c)    git ls-files -z -- '*.c' '*.h' ;;
            java) excl=(); for x in $JAVA_EXCLUDES; do excl+=(":(exclude)$x"); done
                  git ls-files -z -- '*.java' "${excl[@]}" ;;
        esac | while IFS= read -r -d '' f; do [ -f "$f" ] && printf '%s\0' "$f"; done > "$out"
    fi
    [ -s "$out" ]
}

install_clang_format() {
    local dir="$TOOLS_REL/clang-format-$CLANG_FORMAT_VERSION"
    CLANG_FORMAT="/src/$dir/clang_format/data/bin/clang-format"
    [ -f "$PROJECT_DIR/$dir/clang_format/data/bin/clang-format" ] && return
    echo "Fetching clang-format $CLANG_FORMAT_VERSION" >&2
    run "$PY_IMAGE" pip install -q --disable-pip-version-check --root-user-action=ignore --target "/src/$dir" "clang-format==$CLANG_FORMAT_VERSION" >&2
}

install_gjf() {
    local dir="$TOOLS/google-java-format-$GJF_VERSION" sum
    GJF="/src/$TOOLS_REL/google-java-format-$GJF_VERSION/google-java-format"
    [ -f "$dir/google-java-format" ] && return
    echo "Fetching google-java-format $GJF_VERSION" >&2
    mkdir -p "$dir"
    curl -fsSL -o "$dir/google-java-format.part" \
        "https://github.com/google/google-java-format/releases/download/v$GJF_VERSION/google-java-format_linux-x86-64"
    if command -v sha256sum >/dev/null 2>&1; then sum=$(sha256sum "$dir/google-java-format.part")
    else sum=$(shasum -a 256 "$dir/google-java-format.part"); fi
    [ "${sum%% *}" = "$GJF_SHA256" ] || { rm -f "$dir/google-java-format.part"; echo "google-java-format: SHA-256 mismatch" >&2; exit 1; }
    chmod +x "$dir/google-java-format.part"
    mv "$dir/google-java-format.part" "$dir/google-java-format"
}

# Each formatter prints the unformatted files in check mode, one per line.
# clang-format and google-java-format run twice when writing: a few constructs (a comment in
# an empty block, a wrapped string concatenation) settle only on the second pass, and --check
# must pass right after a format run. A formatter that fails to run makes the script fail.
format_c() {
    install_clang_format
    if [ "$check" = 1 ]; then
        # Read the config first: a bad one would fail every file and look like a clean run.
        run "$PY_IMAGE" sh -c '
            "$1" --style=file:.clang-format --dump-config >/dev/null || exit 2
            rc=0
            xargs -0 -r "$1" --dry-run --Werror < "$2" >/tmp/cf.out 2>&1 || rc=$?
            bad=$(sed -n "s/^\(.*\):[0-9]*:[0-9]*: error: code should be clang-formatted.*/\1/p" /tmp/cf.out | sort -u)
            if [ "$rc" -ne 0 ] && { [ -z "$bad" ] || [ "$rc" -gt 123 ]; }; then
                cat /tmp/cf.out >&2
                exit "$rc"
            fi
            [ -z "$bad" ] || printf "%s\n" "$bad"
        ' _ "$CLANG_FORMAT" "$TOOLS_REL/c.list"
    else
        run "$PY_IMAGE" sh -c "for pass in 1 2; do xargs -0 -r '$CLANG_FORMAT' -i < '$TOOLS_REL/c.list' || exit; done"
    fi
}

format_java() {
    local PLATFORM_OPT=--platform=linux/amd64
    install_gjf
    if [ "$check" = 1 ]; then
        run "$PY_IMAGE" sh -c "xargs -0 -r '$GJF' $GJF_ARGS --dry-run < '$TOOLS_REL/java.list'"
    else
        run "$PY_IMAGE" sh -c "for pass in 1 2; do xargs -0 -r '$GJF' $GJF_ARGS --replace < '$TOOLS_REL/java.list' || exit; done"
    fi
}

[ -n "$langs" ] || langs="c java"
unformatted=0 any=0
for lang in $langs; do
    list_files "$lang" || continue
    any=1
    n=$(tr -cd '\0' < "$TOOLS/$lang.list" | wc -c | tr -d ' ')
    if [ "$check" = 1 ]; then
        out=$("format_$lang")
        if [ -n "$out" ]; then
            echo "$lang: $(printf '%s\n' "$out" | wc -l | tr -d ' ') of $n files need formatting:"
            printf '%s\n' "$out" | sed 's/^/  /'
            unformatted=1
        else
            echo "$lang: $n files formatted"
        fi
    else
        echo "$lang: formatting $n files"
        "format_$lang"
    fi
done
[ "$any" = 1 ] || echo "no C or Java files to format"
if [ "$unformatted" = 1 ]; then echo "Run scripts/format.sh to fix."; exit 1; fi
