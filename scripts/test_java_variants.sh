#!/bin/bash
# java_patch_<variant>/ still applies to java_patch/, without fuzz, one class per patch.
# Needs no stock jar, so CI catches an edit in java_patch/ that breaks another firmware's jar.
set -euo pipefail
PROJECT_DIR=$(cd "$(dirname "$0")/.." && pwd)
. "$PROJECT_DIR/scripts/stock_env.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
for dir in "$PROJECT_DIR"/java_patch_*/; do
    v=$(basename "$dir"); v=${v#java_patch_}
    java_variant_src "$v" "$T/$v"
    want=$(cd "$dir" && ls ./*.patch | sed 's#^\./##; s#\.patch$##' | LC_ALL=C sort)
    changed=$(diff -rq "$PROJECT_DIR/java_patch" "$T/$v" || true)   # 1 = the trees differ, as they must
    got=$(echo "$changed" | sed -n 's#^Files .*/\([^/]*\)\.java and .* differ$#\1#p' | LC_ALL=C sort)
    [ "$got" = "$want" ] || { echo "FAIL $v: patches [$want] changed [$got]"; exit 1; }
    case $changed in *"Only in "*) echo "FAIL $v: files added or lost: $changed"; exit 1 ;; esac
    echo "java_patch_$v: $(echo "$want" | wc -l | tr -d ' ') patches apply PASS"
done
