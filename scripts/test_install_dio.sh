#!/bin/sh
# patch_dio() + commit_configs() from the M.I.B. installer on a trimmed stock-shaped
# dio_manager.json: adds every missing hook message ID (stock ones too, never twice), moves an
# ID found in the wrong list, ORs the PASCD nmea bit, keeps "##" comment lines, backs up the
# original, is a no-op on re-run, and leaves an unexpected layout untouched. The backup is taken
# again over a stale one when the live file is stock (no route guidance), and kept on an
# upgrade (an earlier release's file).
# Runs under every POSIX/ksh shell available here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=$ROOT/mods/install_MoreIncredibleBash/mod/custom.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

{ echo 'set -u'
  sed -n '/^backup_once()/p' "$SRC"
  sed -n '/^backup_fresh()/,/^}/p' "$SRC"
  sed -n '/^DIO_SENT_IDS=/p;/^DIO_RECV_IDS=/p' "$SRC"
  sed -n '/^add_ids()/,/^}/p;/^del_ids()/,/^}/p;/^add_nmea_speed()/,/^}/p;/^patch_dio()/,/^}/p' "$SRC"
  sed -n '/^commit_configs()/,/^}/p' "$SRC"
  echo 'DIO=$1; SI_NEW=; DIO_NEW=; patch_dio && commit_configs'
} > "$T/h.sh"

cat > "$T/stock" <<'EOF'
        "nmea":"0x0003",
        ## 0x5000/* StartNowPlayingUpdates */
        "MessagesSentByAccessory":["0x5000", "0x5002", "0x4C05"],
        ## 0x5001/* NowPlayingUpdate */
        "MessagesReceivedFromDevice":["0x4E09", "0x5001", "0x4C04"],
EOF
cat > "$T/want" <<'EOF'
        "nmea":"0x000B",
        ## 0x5000/* StartNowPlayingUpdates */
        "MessagesSentByAccessory":["0x5000", "0x5002", "0x4C05", "0xAE00", "0xAE02", "0xFFFB", "0x4154", "0x4157", "0x415A", "0x415B", "0x415C", "0x415D", "0x415F", "0x4160", "0x4170", "0x5200", "0x5203", "0xA101", "0xAD00", "0xAD02", "0xAD03"],
        ## 0x5001/* NowPlayingUpdate */
        "MessagesReceivedFromDevice":["0x4E09", "0x5001", "0x4C04", "0xAE01", "0xFFFA", "0xFFFC", "0x4155", "0x4158", "0x4171", "0x5201", "0x5202", "0x5204", "0xA100", "0xA102", "0xAD01", "0xAD04"],
EOF

fail() { echo "FAIL ($1): $2"; exit 1; }
shells=
for s in /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null)" /bin/dash /bin/sh; do [ -x "$s" ] && shells="$shells $s"; done
for sh in $shells; do
    cp "$T/stock" "$T/d"; rm -f "$T/d.carplay-stock"
    "$sh" "$T/h.sh" "$T/d" > /dev/null || fail "$sh" "patch returned non-zero"
    cmp -s "$T/d" "$T/want" || fail "$sh" "wrong result: $(diff "$T/want" "$T/d" | head -3)"
    cmp -s "$T/d.carplay-stock" "$T/stock" || fail "$sh" "backup is not the stock file"
    out=$("$sh" "$T/h.sh" "$T/d") || fail "$sh" "re-run returned non-zero"
    case $out in *'already registered'*) ;; *) fail "$sh" "re-run was not a no-op: $out" ;; esac
    cmp -s "$T/d" "$T/want" || fail "$sh" "re-run changed the file"

    # A sent ID in the received list (issue #23) and a received one in the sent list are moved.
    sed -e 's/"0x4C05"]/"0x4C05", "0x5201"]/' -e 's/\["0x4E09"/["0x5203", "0x4E09"/' "$T/stock" > "$T/d"
    "$sh" "$T/h.sh" "$T/d" > /dev/null || fail "$sh" "misplaced IDs: patch returned non-zero"
    cmp -s "$T/d" "$T/want" || fail "$sh" "misplaced IDs not moved: $(diff "$T/want" "$T/d" | head -3)"

    # Duplicate misplaced IDs and compact (no-space) comma lists leave valid JSON with no stragglers.
    sed -e 's/\["0x5000", "0x5002", "0x4C05"\]/["0x5000","0x5201","0x5201","0x5002","0x4C05"]/' \
        -e 's/\["0x4E09", "0x5001", "0x4C04"\]/["0x5203","0x5203","0x4E09","0x5001","0x4C04"]/' "$T/stock" > "$T/d"
    "$sh" "$T/h.sh" "$T/d" > /dev/null || fail "$sh" "compact/dup misplaced IDs: patch returned non-zero"
    grep -qE ',,|\[,|,]' "$T/d" && fail "$sh" "compact del_ids broke JSON commas: $(cat "$T/d")"
    grep 'MessagesSentByAccessory' "$T/d" | grep -q '"0x5201"' && fail "$sh" "dup recv ID left in sent list"
    grep 'MessagesReceivedFromDevice' "$T/d" | grep -q '"0x5203"' && fail "$sh" "dup sent ID left in recv list"
    grep 'MessagesSentByAccessory' "$T/d" | grep -q '"0x5203"' || fail "$sh" "sent ID missing after compact move"
    grep 'MessagesReceivedFromDevice' "$T/d" | grep -q '"0x5201"' || fail "$sh" "recv ID missing after compact move"
    rm -f "$T/d.carplay-stock"

    # Malformed "nmea" hex masks are rejected cleanly without modifying the file or making a backup.
    for badhex in 0x12ZZ 0x; do
        sed "s/0x0003/$badhex/" "$T/stock" > "$T/badnmea"; cp "$T/badnmea" "$T/badnmea0"; rm -f "$T/badnmea.carplay-stock"
        "$sh" "$T/h.sh" "$T/badnmea" > /dev/null && fail "$sh" "malformed nmea $badhex accepted"
        cmp -s "$T/badnmea" "$T/badnmea0" || fail "$sh" "malformed nmea $badhex modified file"
        [ ! -e "$T/badnmea.carplay-stock" ] || fail "$sh" "malformed nmea $badhex created backup"
    done

    # A backup left from an earlier install, with the stock file back live (firmware update,
    # manual restore): taken again, or uninstall would bring back the stale one.
    cp "$T/stock" "$T/d"; echo stale > "$T/d.carplay-stock"
    "$sh" "$T/h.sh" "$T/d" > /dev/null || fail "$sh" "stale backup: patch returned non-zero"
    cmp -s "$T/d.carplay-stock" "$T/stock" || fail "$sh" "stale backup kept over a stock file"
    # Upgrade: an earlier release's file (route guidance, newer IDs missing) keeps the first backup.
    sed -e 's/, "0xA101", "0xAD00", "0xAD02", "0xAD03"//' -e 's/, "0xA100", "0xA102", "0xAD01", "0xAD04"//' "$T/want" > "$T/d"; cp "$T/stock" "$T/d.carplay-stock"
    grep -q '0xA10' "$T/d" && fail "$sh" "upgrade fixture still has the vehicle status IDs"
    "$sh" "$T/h.sh" "$T/d" > /dev/null || fail "$sh" "upgrade: patch returned non-zero"
    cmp -s "$T/d" "$T/want" || fail "$sh" "upgrade: wrong result: $(diff "$T/want" "$T/d" | head -3)"
    cmp -s "$T/d.carplay-stock" "$T/stock" || fail "$sh" "upgrade replaced the stock backup with a patched file"
    rm -f "$T/d.carplay-stock"

    { cat "$T/stock"; grep MessagesSentByAccessory "$T/stock"; } > "$T/bad"; cp "$T/bad" "$T/bad0"
    "$sh" "$T/h.sh" "$T/bad" > /dev/null && fail "$sh" "duplicate list accepted"
    cmp -s "$T/bad" "$T/bad0" || fail "$sh" "unexpected layout was modified"
    [ ! -e "$T/bad.carplay-stock" ] || fail "$sh" "backup made for an untouched file"
done
ls "$T" | grep -q carplay-new && fail all "temporary file left behind"
echo "dio_manager.json every hook message ID (stock ones re-added when missing), nmea PASCD bit, stale backup refreshed, upgrade keeps it:$shells PASS"
