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
AUDIO="${AUDIO:-1}"
[[ "$AUDIO" == 0 || "$AUDIO" == 1 ]] || { echo "Invalid AUDIO"; exit 1; }
STOCK_JAR_NAME="${STOCK_JAR#"$STOCK_DIR"/}"
echo "Stock jar: $STOCK_JAR_NAME"
[ -d "$PROJECT_DIR/java_patch" ] || { echo "ERROR: java_patch/ not found"; exit 1; }

# Reproducible build identity is computed on the host (git lives here), passed into the container.
BUILD_ID_RAW=${CARPLAY_BUILD_ID:-$(git -C "$PROJECT_DIR" describe --always --dirty 2>/dev/null || echo unknown)}
BUILD_ID=$(printf '%s' "$BUILD_ID_RAW" | tr -cd 'A-Za-z0-9._-')

echo "=== CarPlay Java Patch Build (Docker $IMG) ==="

# Docker Desktop on Windows (Git Bash) needs Windows paths for -v and no MSYS path rewriting
# of the container-side arguments; elsewhere both are no-ops.
DOCKER_SRC="$PROJECT_DIR"; DOCKER_STOCK="$STOCK_DIR"
if command -v cygpath >/dev/null 2>&1; then
    DOCKER_SRC="$(cygpath -m "$PROJECT_DIR")"; DOCKER_STOCK="$(cygpath -m "$STOCK_DIR")"
fi
MSYS_NO_PATHCONV=1 docker run --rm \
  -v "$DOCKER_SRC":/src \
  -v "$DOCKER_STOCK":/stock:ro \
  -e AUDIO="$AUDIO" -e BUILD_ID="$BUILD_ID" \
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

  if [ "$AUDIO" = 0 ]; then
    # Leave stock HMI classes in the base jar. Compile out audio entry points as well.
    settings=com/luka/carplay/connectivity/AudioSettings.java
    mkdir -p "$GEN/com/luka/carplay/connectivity"
    sed "s/boolean INCLUDED = true;/boolean INCLUDED = false;/" "$SRC/$settings" > "$GEN/$settings"
    grep -q "boolean INCLUDED = false;" "$GEN/$settings"
    grep -Ev "/($settings|de/audi/tghu/((tone|terminalmode)/hmi/Activator|storage/FlushValuesDict)\.java|de/audi/app/terminalmode/hmi/CurrentPlayingTrackHandler\.java)$" "$SRCLIST" > "$SRCLIST.tmp"
    mv "$SRCLIST.tmp" "$SRCLIST"
    echo "$GEN/$settings" >> "$SRCLIST"
  fi
  javac -implicit:none -source 1.4 -target 1.4 -cp "$CP" -sourcepath "$GEN:$SRC" -d "$OUT" -Xlint:-options @"$SRCLIST"
  javac -XDignore.symbol.file -d "$GEN" /src/scripts/SmartphoneDeletePatch.java /src/scripts/PresetPatch.java \
      /src/scripts/ThreeDModePatch.java /src/scripts/AudioLatencyPatch.java
  java -cp "$GEN" SmartphoneDeletePatch "/stock/$STOCK_JAR_NAME" "$OUT"
  java -cp "$GEN" PresetPatch "/stock/$STOCK_JAR_NAME" "$OUT"
  if [ "$AUDIO" = 1 ]; then
    # Sound processing profiles: stock ThreeDMode keeps the 3D effect the owner chose on CarPlay connect.
    java -cp "$GEN" ThreeDModePatch "/stock/$STOCK_JAR_NAME" "$OUT"
    # CarPlay speech/call audio without the serial route wait; CarPlay kept as the last audio source.
    java -cp "$GEN" AudioLatencyPatch "/stock/$STOCK_JAR_NAME" "$OUT"
  else
    # Catch implicit compilation of a replacement or an accidentally enabled bytecode patch.
    for cls in tghu/{tone/hmi/Activator,terminalmode/hmi/Activator,storage/FlushValuesDict} \
               app/terminalmode/{hmi/CurrentPlayingTrackHandler,audio/AudioManager} tone/app/sound/ThreeDMode; do
      [ ! -e "$OUT/de/audi/$cls.class" ] || { echo "AUDIO=0 unexpectedly overrides $cls"; exit 1; }
    done
  fi
  # Compact generated metrics/Unicode tables (VC route text) live inside the jar.
  cp -R /src/java_resources/. "$OUT/"
  (cd "$OUT" && jar cf "$OUTJAR" .)
  rm -rf /src/build/java
'

printf '%s\n' "$BUILD_ID" > "$PROJECT_DIR/build/VERSION"
echo "Output: $PROJECT_DIR/build/carplay_hook.jar"
echo "Build ID: $BUILD_ID"
