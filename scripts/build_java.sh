#!/bin/bash
#
# Build the canonical CarPlay Java patch — in Docker (no host JDK required).
#
#   ./scripts/build_java.sh
#
# Input:  java_patch/   +   stock/   (the unit's stock HMI jar + OSGi libs, see stock/README.md)
# Output: build/carplay_hook.jar
#
# Compiles against the stock jar + OSGi, target 1.4 (jclfoun11 = Foundation 1.1),
# inside a pinned JDK 8 container so the build does not depend on a host JVM.
# The stock jar defaults to stock/base.jar; override with STOCK_JAR=<path inside stock/>.
set -e

[ "$#" -eq 0 ] || { echo "usage: ./scripts/build_java.sh"; exit 2; }

IMG=eclipse-temurin:8-jdk-jammy
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
. "$SCRIPT_DIR/stock_env.sh"
stock_require jar
STOCK_DIR="$(cd "$STOCK_DIR" && pwd)"
STOCK_JAR="$(cd "$(dirname "$STOCK_JAR")" && pwd)/$(basename "$STOCK_JAR")"
case "$STOCK_JAR" in
    "$STOCK_DIR"/*) ;;
    *) echo "ERROR: STOCK_JAR must live inside $STOCK_DIR (that is what gets mounted into the container)"; exit 1 ;;
esac
STOCK_JAR_NAME="${STOCK_JAR#"$STOCK_DIR"/}"
echo "Stock jar: $STOCK_JAR_NAME"
[ -d "$PROJECT_DIR/java_patch" ] || { echo "ERROR: java_patch/ not found"; exit 1; }

# Reproducible build identity is computed on the host (git lives here), passed into the container.
BUILD_ID_RAW=${CARPLAY_BUILD_ID:-$(git -C "$PROJECT_DIR" describe --always --dirty 2>/dev/null || echo unknown)}
BUILD_ID=$(printf '%s' "$BUILD_ID_RAW" | tr -cd 'A-Za-z0-9._-')

echo "=== CarPlay Java Patch Build (Docker $IMG) ==="

# Build-time only: OW2 ASM (BSD-3-Clause) for tools/java/TouchpadWidgetPatch.java, fetched once
# from Maven Central into build/java-tools/ (git-ignored) and checked against pinned hashes.
ASM_VERSION=9.7
ASM_DIR="$PROJECT_DIR/build/java-tools"
mkdir -p "$ASM_DIR"
fetch_asm() {   # fetch_asm <artifact> <sha256>
    local f="$ASM_DIR/$1-$ASM_VERSION.jar"
    if [ ! -f "$f" ]; then
        curl -fsSL -o "$f.tmp" "https://repo1.maven.org/maven2/org/ow2/asm/$1/$ASM_VERSION/$1-$ASM_VERSION.jar" \
            || { rm -f "$f.tmp"; echo "ERROR: cannot download $1-$ASM_VERSION.jar"; exit 1; }
        mv "$f.tmp" "$f"
    fi
    local got
    got=$( (command -v sha256sum >/dev/null && sha256sum "$f" || shasum -a 256 "$f") | cut -d" " -f1)
    [ "$got" = "$2" ] || { rm -f "$f"; echo "ERROR: $1-$ASM_VERSION.jar sha256 mismatch ($got)"; exit 1; }
}
fetch_asm asm adf46d5e34940bdf148ecdd26a9ee8eea94496a72034ff7141066b3eea5c4e9d
fetch_asm asm-tree 62f4b3bc436045c1acb5c3ba2d8ec556ec3369093d7f5d06c747eb04b56d52b1

# Docker Desktop on Windows (Git Bash) needs Windows paths for -v and no MSYS path rewriting
# of the container-side arguments; elsewhere both are no-ops.
DOCKER_SRC="$PROJECT_DIR"; DOCKER_STOCK="$STOCK_DIR"
if command -v cygpath >/dev/null 2>&1; then
    DOCKER_SRC="$(cygpath -m "$PROJECT_DIR")"; DOCKER_STOCK="$(cygpath -m "$STOCK_DIR")"
fi
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$DOCKER_SRC":/src \
  -v "$DOCKER_STOCK":/stock:ro \
  -e BUILD_ID="$BUILD_ID" \
  -e STOCK_JAR_NAME="$STOCK_JAR_NAME" \
  "$IMG" bash -c '
  set -e
  SRC=/src/java_patch
  OUT=/src/build/java/classes
  OUTJAR=/src/build/carplay_hook.jar
  CP="/stock/$STOCK_JAR_NAME:/stock/libs/org.osgi.framework-1.10.0.jar:/stock/libs/org.osgi.util.tracker-1.5.4.jar"

  rm -rf /src/build/java; mkdir -p "$OUT" /src/build
  SRCLIST=$(mktemp)
  find "$SRC" -name "*.java" -type f > "$SRCLIST"
  echo "Compiling $(wc -l < "$SRCLIST" | tr -d " ") files (target 1.4)..."

  # Generate a CarPlayApp copy with the real BUILD_ID; never edit the source tree.
  GEN=$(mktemp -d)
  mkdir -p "$GEN/com/luka/carplay/core"
  sed "s/@BUILD_ID@/$BUILD_ID/g" "$SRC/com/luka/carplay/core/CarPlayApp.java" > "$GEN/com/luka/carplay/core/CarPlayApp.java"
  grep -v "/com/luka/carplay/core/CarPlayApp.java$" "$SRCLIST" > "$SRCLIST.tmp"; mv "$SRCLIST.tmp" "$SRCLIST"
  printf "%s\n" "$GEN/com/luka/carplay/core/CarPlayApp.java" >> "$SRCLIST"

  javac -source 1.4 -target 1.4 -cp "$CP" -sourcepath "$GEN:$SRC" -d "$OUT" -Xlint:-options @"$SRCLIST"
  # Touchpad widget: route the stock VirtualButton pad callbacks through CursorPad (skipped,
  # with a note, on an unknown stock widget).
  ASM_CP=/src/build/java-tools/asm-9.7.jar:/src/build/java-tools/asm-tree-9.7.jar
  TOOLS=$(mktemp -d)
  javac -nowarn -cp "$ASM_CP" -d "$TOOLS" /src/tools/java/TouchpadWidgetPatch.java
  java -cp "$TOOLS:$ASM_CP" TouchpadWidgetPatch "/stock/$STOCK_JAR_NAME" "$OUT"
  # Compact generated metrics/Unicode tables (VC route text) live inside the jar.
  cp -R /src/java_resources/. "$OUT/"
  (cd "$OUT" && jar cf "$OUTJAR" .)
  rm -rf /src/build/java
'

echo "Output: $PROJECT_DIR/build/carplay_hook.jar"
echo "Build ID: $BUILD_ID"
