#!/bin/sh
# mods/logging_MoreIncredibleBash/mod/custom.sh on a fake card: numbered saves 001/002,
# /tmp logs and captures copied, shared-memory objects skipped, verbose marker made
# by run 1 and reported by run 2.  NNN/ holds nothing personal (dumps and raw captures go to
# NNN-private/), and an interrupted save publishes nothing.  Every POSIX/ksh shell here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL ($1): $2"; exit 1; }
REAL_SLEEP=$(command -v sleep)
shells=
for s in "$(command -v pdksh 2>/dev/null)" /bin/ksh /bin/mksh "$(command -v mksh 2>/dev/null)" /bin/dash /bin/sh; do
    [ -x "$s" ] && case " $shells " in *" $s "*) ;; *) shells="$shells $s" ;; esac
done
for sh in $shells; do
    rm -rf "$T/card" "$T/src" "$T/core" "$T/errdump"; mkdir -p "$T/card" "$T/src" "$T/core" "$T/errdump"
    cp -R "$ROOT/mods/logging_MoreIncredibleBash/mod" "$T/card/"
    echo h > "$T/src/carplay_hook.log"; echo a > "$T/src/maneuver_render.log"; echo s > "$T/src/shmem_obj"
    echo 'audio.output enabled=1 opened=1 wet_frames=768' > "$T/src/aa_cluster_hook.log"
    echo 'audio.measure mode=stereo epoch=1 frames=480000 skipped_frames=0' >> "$T/src/aa_cluster_hook.log"
    echo raw > "$T/src/carplay_apap_1.bin"
    for private in aa_trip carplay_manual_peer carplay_bdaddr dnsmasq.log dhcpd.leases; do echo fixture > "$T/src/$private"; done
    # HMI crash evidence (#62): j9 cores and the HMI's ErrorDumpDir, capped at 1 MB per file.
    echo j > "$T/core/j9.core.gz"; echo b > "$T/core/btstack.core.gz"; echo o > "$T/core/radio_tuner.core.gz"
    # Stock Bluetooth app crash (first wireless car test): its cores and, once, its binary.
    echo c > "$T/core/bluetooth.core.gz"; echo c1 > "$T/core/bluetooth.1.core.gz"; echo BTBIN > "$T/btapp"
    export CP_BT_APPS="$T/no-such-btapp $T/btapp"
    echo e > "$T/errdump/hmi_error_1.txt"
    dd if=/dev/zero of="$T/errdump/big.dump" bs=4096 count=300 2>/dev/null
    export CP_CORE_DIR=$T/core CP_ERRDUMP_DIR=$T/errdump CP_HOGS_WAIT=0 CP_PIDIN_WAIT=0
    # CPU capture (#hogs): stand-in hogs (runs until killed, like the unit's) and pidin.
    mkdir -p "$T/bin"
    printf '#!/bin/sh\n[ "$*" = "-i uap0 getlog" ] && echo "radio counters"\n' > "$T/bin/uaputl"
    chmod 755 "$T/bin/uaputl"
    # The script's waits, shortened (run_timed has its own check with real seconds below).
    mkdir -p "$T/fast"; printf '#!/bin/sh\nexec %s 0.02\n' "$REAL_SLEEP" > "$T/fast/sleep"; chmod 755 "$T/fast/sleep"
    sed -e "s|uaputl -i uap0|$T/bin/uaputl -i uap0|g" -e "s|^PATH=/proc/boot:|PATH=$T/fast:/proc/boot:|" \
        "$ROOT/mods/logging_MoreIncredibleBash/mod/custom.sh" > "$T/card/mod/custom.sh"
    printf '#!/bin/sh\necho "hogs-stub $*"\nwhile :; do sleep 1; done\n' > "$T/bin/hogs"
    cat > "$T/bin/pidin" <<'EOF'
#!/bin/sh
if [ "$*" = "-p dio_manager env" ]; then
    echo "1234 dio_manager AUDIO_AMP_MODE=external_512 CP_PASSPHRASE=private AUDIO_SPATIAL_ATMOS=1"
    echo "AUDIO_SPATIAL_ATMOS_MODE=passthrough AUDIO_SECRET=private"
else
    echo "pidin-stub $*"
fi
EOF
    mkdir -p "$T/rcc" "$T/mmx"
    touch "$T/rcc/amp_512"
    export CP_RCC_VERSIONS="$T/rcc/version.txt"
    printf '%s\n' 'AMP16bAPN|AMP16bAPPL|11|Bolo|420' 'AMP16bAPN|AMP16bAPPL|11|App|420' > "$T/amp.txt"
    cp "$T/amp.txt" "$CP_RCC_VERSIONS"
    echo 'Other|Device|11|App|420' >> "$CP_RCC_VERSIONS"
    export CARPLAY_AMP512_MARKERS="$T/rcc/amp_512 $T/mmx/amp_512 $T/unmounted/amp_512"
    printf '#!/bin/sh\necho "watchdog warning timeout of thread 8 [pid 151591 tid 20 - Tuner] expired"\n' > "$T/bin/on"
    chmod 755 "$T/bin/hogs" "$T/bin/pidin" "$T/bin/on"
    CP_ON=$T/bin/on CP_LOG_SRC=$T/src CP_HOGS=$T/bin/hogs CP_PIDIN=$T/bin/pidin "$sh" "$T/card/mod/custom.sh" > /dev/null || fail "$sh" "run 1"
    CP_LOG_SRC=$T/src CP_HOGS=$T/bin/no-hogs CP_PIDIN=$T/bin/no-pidin "$sh" "$T/card/mod/custom.sh" > /dev/null || fail "$sh" "run 2"
    L=$T/card/carplay_logs
    grep -qx 'radio counters' "$L/001/wireless/uap0_state.txt" || fail "$sh" "missing uap0 counters"
    A=$L/001/audio
    cmp "$T/amp.txt" "$A/amplifier.txt" || fail "$sh" "amplifier hardware inventory"
    printf '%s\n' AUDIO_AMP_MODE=external_512 AUDIO_SPATIAL_ATMOS=1 AUDIO_SPATIAL_ATMOS_MODE=passthrough |
        cmp - "$A/dio_audio_env.txt" || fail "$sh" "audio policy missing or private environment leaked"
    grep -Fxq "amp_512 present $T/rcc/amp_512" "$A/files.txt" &&
        grep -Fxq "amp_512 absent $T/mmx/amp_512" "$A/files.txt" &&
        grep -Fxq "amp_512 unavailable $T/unmounted/amp_512" "$A/files.txt" || fail "$sh" "5.1.2 marker state"
    grep -q '^RCC .*Tuner watchdog warning' "$L/001/info.txt" || fail "$sh" "missed RCC warning"
    if grep -q 'Tuner watchdog' "$L/002/info.txt"; then fail "$sh" "spurious RCC warning"; fi
    H=$L/001/hogs.txt
    grep -q '^=== hogs -n -s 1, stopped after 0 s' "$H" || fail "$sh" "hogs section missing"
    [ "$(grep -c '^pidin-stub times$' "$H")" = 2 ] && [ "$(grep -c '^=== pidin times sample' "$H")" = 2 ] \
        || fail "$sh" "pidin times not sampled twice"
    ! pgrep -f "$T/bin/hogs" >/dev/null 2>&1 || fail "$sh" "hogs left running"
    grep -q '^=== hogs not found' "$L/002/hogs.txt" && grep -q '^=== pidin not found' "$L/002/hogs.txt" \
        || fail "$sh" "missing samplers not reported"
    [ -f "$L/001/tmp/carplay_hook.log" ] && [ -f "$L/002/tmp/maneuver_render.log" ] || fail "$sh" "logs not copied"
    for capture in 001 002; do
        cmp "$T/src/aa_cluster_hook.log" "$L/$capture/tmp/aa_cluster_hook.log" || fail "$sh" "AA output log missing"
    done
    for private in tmp/aa_trip tmp/carplay_manual_peer tmp/carplay_bdaddr tmp/dnsmasq.log wireless/dhcpd.leases; do
        [ ! -e "$L/001/$private" ] && [ -f "$L/002/$private" ] || fail "$sh" "verbose selection: $private"
    done
    [ ! -e "$L/001/tmp/shmem_obj" ] || fail "$sh" "shared-memory object copied"
    [ -f "$L/001-private/core/j9.core.gz" ] && [ -f "$L/001-private/core/btstack.core.gz" ] && [ ! -e "$L/001-private/core/radio_tuner.core.gz" ] || fail "$sh" "j9/btstack core not copied (or a foreign core was)"
    [ -f "$L/001-private/core/bluetooth.core.gz" ] && [ -f "$L/001-private/core/bluetooth.1.core.gz" ] \
        && [ "$(cat "$L/001-private/core/bluetooth.bin" 2>/dev/null)" = BTBIN ] \
        || fail "$sh" "Bluetooth app cores or binary not copied"
    [ -f "$L/001-private/errdump/hmi_error_1.txt" ] && grep -q hmi_error_1 "$L/001/errdump_ls.txt" || fail "$sh" "HMI error dump not copied"
    [ "$(wc -c < "$L/001-private/errdump/big.dump" | tr -d ' ')" = 1048576 ] || fail "$sh" "error dump not capped at 1 MB"
    [ -f "$L/001-private/tmp/carplay_apap_1.bin" ] && [ ! -e "$L/001/tmp/carplay_apap_1.bin" ] || fail "$sh" "raw capture in the public folder"
    for dir in core errdump vidc; do [ ! -e "$L/001/$dir" ] || fail "$sh" "$dir in the public folder"; done
    [ -s "$L/001-private/README.txt" ] && [ ! -e "$L/001-pending" ] || fail "$sh" "private folder or staging"
    [ -f "$L/001/wireless/uap0_tx_power.txt" ] || grep -q '^skipped: ' "$L/001/wireless/uap0_radio.txt" || fail "$sh" "radio state"
    [ -e "$T/src/carplay_verbose" ] || fail "$sh" "no verbose marker"
    grep -q 'verbose     off' "$L/001/info.txt" && grep -q 'verbose     on' "$L/002/info.txt" || fail "$sh" "verbose state not recorded"
    # numbering continues after the highest save, even with gaps and past 008/009
    rm -rf "$L/001"; mkdir "$L/009"
    CP_LOG_SRC=$T/src "$sh" "$T/card/mod/custom.sh" > /dev/null || fail "$sh" "run 3"
    [ -d "$L/010" ] && [ ! -e "$L/001" ] || fail "$sh" "next save is not highest+1: $(ls "$L" | tr '\n' ' ')"
done

# run_timed must terminate hung commands (including TERM-ignoring children), record exit/timeout, not
# stall on fast ones, and never orphan its sleeps (noted by a wrapper). Real seconds, so every shell at once.
{ echo 'set -u'; sed -n '/^run_timed()/,/^}/p' "$ROOT/mods/logging_MoreIncredibleBash/mod/custom.sh"; } > "$T/rt.sh"
timed() {   # timed <shell> <dir>
    mkdir -p "$2/bin" "$2/out"; : > "$2/pids"
    printf '#!/bin/sh\necho $$ >> "%s/pids"\nexec %s "$@"\n' "$2" "$REAL_SLEEP" > "$2/bin/sleep"; chmod 755 "$2/bin/sleep"
    PATH="$2/bin:$PATH" "$1" -c ". $T/rt.sh; OUT=$2/out; run_timed 1 hang.txt sleep 30; run_timed 1 noterm.txt sh -c 'trap \"\" TERM; exec $REAL_SLEEP 30'; run_timed 5 ok.txt echo hi; run_timed 5 err.txt false" || fail "$1" "run_timed failed"
    for f in hang noterm; do grep -q 'timed out after 1s' "$2/out/$f.txt" || fail "$1" "run_timed did not stop $f"; done
    grep -qx hi "$2/out/ok.txt" && ! grep -Eq 'exit|timed out' "$2/out/ok.txt" || fail "$1" "run_timed ok output wrong"
    grep -q '(exit ' "$2/out/err.txt" || fail "$1" "run_timed did not record non-zero exit"
    t0=$(date +%s)
    PATH="$2/bin:$PATH" "$1" -c ". $T/rt.sh; OUT=$2/out; for i in 1 2 3 4 5; do run_timed 87 fast.txt true || :; done" || fail "$1" "run_timed fast loop failed"
    [ $(($(date +%s) - t0)) -lt 15 ] || fail "$1" "run_timed fast loop stalled"
    while read -r spid; do ! kill -0 "$spid" 2>/dev/null || fail "$1" "run_timed orphaned sleep pid $spid"; done < "$2/pids"
}
pids=; n=0
for sh in $shells; do n=$((n+1)); timed "$sh" "$T/rt.$n" & pids="$pids $!"; done
for p in $pids; do wait "$p" || exit 1; done

# Privacy: nothing personal is left in NNN/, for every awk here (the unit ships GNU Awk 3.1.5),
# and what a developer needs is still there.
awks=
for a in mawk gawk original-awk busybox; do command -v "$a" >/dev/null 2>&1 && awks="$awks $a"; done
[ -n "$awks" ] || awks=" awk"
collect() {   # collect <n>: run the script on a fresh card $T/card.n, with $T/awk.n/awk in front of the unit's PATH
    mkdir -p "$T/card.$1/mod"
    printf '#!/bin/sh\nexec %s 0.02\n' "$REAL_SLEEP" > "$T/awk.$1/sleep"; chmod 755 "$T/awk.$1/sleep"
    sed "s|^PATH=/proc/boot:|PATH=$T/awk.$1:/proc/boot:|" "$ROOT/mods/logging_MoreIncredibleBash/mod/custom.sh" > "$T/card.$1/mod/custom.sh"
    CP_LOG_SRC=$T/priv CP_CORE_DIR=$T/core /bin/sh "$T/card.$1/mod/custom.sh" > "$T/awk.$1/out" 2>&1
}
mkdir "$T/priv"
cat > "$T/priv/carplay_wireless.log" <<'EOF'
[wireless] forgetting peer deleted from MMI: a4c3f0112233
[wifi-ie] deauth A4:C3:F0:11:22:33 after car WAN uplink became active
[wifi-ie] beacon to ff:ff:ff:ff:ff:ff and 01:00:5e:00:00:fb at 12:34:56
[tcp] connected fe80::a6c3:f0ff:fe11:2233%uap0 and fe80::1:2:3 and 2a01:e0a:123:4560:8d3e:11aa:22bb:33cc stage=streaming lat=37 passive=1 bypass=2
[carplay-control] browse hit name=BobPhone type=_carplay-ctrl._tcp. domain=local. if=2
[carplay-control] resolved peer=a4:c3:f0:11:22:33 addr=10.0.0.5 host=BobPhone.local
crc=0123456789ab commit=68eda436305550f7b5ff2458333d114c846fa656
EOF
cat > "$T/priv/carplay_java.log" <<'EOF'
USB CarPlay skipped: plugged device (Jean's phone) != active wireless device (iPhone); keeping USB charge-only
USB CarPlay skipped: plugged device (Sam) != active wireless device (Alex (Work)); keeping USB charge-only
connected to Jean's phone, addr=A4-C3-F0-11-22-33, 2nd phone aa:bb:cc:dd:ee:01
Update: state=1 road="Main St" dest="12 Secret Road" lane_event=0
Update: state=1 road="Oak Ave" dest="Joe "The Boss" Diner" lane_event=0
Destination details: name='Joe's Home' lat=48.858370 lon=2.294481 uid='x'
call from +33612345678, account jean.d@example.com, WAUZZZF50JA012345
port 12345 pid 51234 state=2
EOF
cat > "$T/priv/carplay_ap.log" <<'EOF'
SSID=Audi_MMI_9137 wpa_passphrase=my secret pass
BSSID=A4:C3:F0:11:22:33 SSID="ABC"
	ssid MyHotspot
ssid=My Home Wifi
0	SavedCafe	aa:bb:cc:dd:ee:01	[CURRENT]
export CP_SSID='O'\''Connor'
export CP_SERIAL='CUSTOM-SER-99'
deviceName="Sam" "ssid":"JsonNet" deviceSerial=DEVSER99
ssid=state chan=6
ssid=1234 chan=11
serial number: F2LXK1ABCDEF udid 00008110-001A2B3C4D5E6F78
eMMC: type=MICRON, fw=1.0, serial#=0123abcd99 serial: 115200
MMX BENCH_Startup: ConMan WLAN with SSID 'Audi_MMI_9137' started
MMX BENCH_Startup: ConMan WLAN with SSID 'Box d'Olivier' started
SSID="L'Atelier Dupont" deviceName="Phone d'Isabelle" peer_name='Tel d'Arnaud', state=2
session started: From=Alice's iPhone D=0x1234 A=10.1.1.2:5000 T=WiFi
session started: From=Bob's iPhone D=0xDEADBEEF1234 A=10.1.1.3:5000 T=WiFi
java -DmyAudi.VIN=1234SHORTVIN -DmyAudi.IMSI=262010123456789 -Dfoo=bar
DHCPACK(uap0) 10.1.1.2 a4:c3:f0:11:22:33 Marie-Pixel
nmea $GPGGA,120000,4851.50,N,00217.66,E,1
client-hostname "Marie-Pixel";
client-hostname "Sam";
uid "\001\244\303\360\021\"3";
EOF
echo "joined by Marie-Pixel on Audi_MMI_9137" > "$T/priv/carplay_wrapper.log"
echo "phone Jean" > "$T/priv/carplay_info_1.bplist"
echo "raw" > "$T/priv/carplay_apap_1.bin"
printf '\211PNG\000icon' > "$T/priv/carplay_icon_1.png"
for a in $awks; do
    mkdir "$T/awk.$a"
    case $a in
        busybox) printf '#!/bin/sh\nexec busybox awk "$@"\n' > "$T/awk.$a/awk"; chmod 755 "$T/awk.$a/awk" ;;
        *) ln -s "$(command -v "$a")" "$T/awk.$a/awk" ;;
    esac
    collect "$a" || fail "$a" "privacy run: $(cat "$T/awk.$a/out")"
    P=$T/card.$a/carplay_logs/001; W=$P/tmp/carplay_wireless.log; J=$P/tmp/carplay_java.log; A=$P/tmp/carplay_ap.log
    [ -d "$P" ] && [ ! -e "$P-pending" ] || fail "$a" "staging dir not atomically published"
    if grep -rnE "[aA]4.?[cC]3.?[fF]0|aa:bb:cc|a6c3:f0ff|fe80::1:2:3|2a01:e0a|Jean's|jean\.d|Marie|Alice's|Bob's|DEADBEEF1234|1234SHORTVIN|262010123456789|BobPhone|Alex \(Work\)|\(Sam\)|\"Sam\"|9137|MyHotspot|My Home Wifi|SavedCafe|Connor|Olivier|Atelier|Isabelle|Arnaud|\"ABC\"|JsonNet|DEVSER99|my secret|Secret Road|The Boss|Joe's Home|48\.85|2\.294|3361234|JA012345|F2LXK|0123abcd99|CUSTOM-SER-99|001A2B|4851\.50|\\\\001\\\\244|\"3\";" "$P" > "$T/leak"; then
        fail "$a" "personal data left: $(cat "$T/leak")"
    fi
    grep -q 'serial: 115200' "$A" && grep -q 'uid "<removed>";' "$A" && grep -q '"ssid":"<wifi-' "$A" &&
        grep -q 'D=0x<mac-' "$A" && grep -q -- '-DmyAudi.VIN=<removed> -DmyAudi.IMSI=<removed> -Dfoo=bar' "$A" || fail "$a" "baud rate, uid, json ssid, D=0x mac or myAudi props corrupted: $(cat "$A")"
    # one phone in three spellings gets one placeholder, the other phone gets another one
    M1=$(sed -n 's/^\(<mac-[0-9]*>\) a4c3f0112233$/\1/p' "$P-private/placeholders.txt")
    M2=$(sed -n 's/^\(<mac-[0-9]*>\) aabbccddee01$/\1/p' "$P-private/placeholders.txt")
    [ -n "$M1" ] && [ -n "$M2" ] && [ "$M1" != "$M2" ] &&
        [ "$(cat "$W" "$J" | grep -o '<mac-[0-9]*>' | tr '\n' ' ')" = "$M1 $M1 $M1 $M1 $M2 " ] || fail "$a" "placeholders are not stable: $(cat "$W" "$J")"
    N=$(sed -n 's/^\(<name-[0-9]*>\).Jean.s phone$/\1/p' "$P-private/placeholders.txt")
    N2=$(sed -n 's/^\(<name-[0-9]*>\) Marie-Pixel$/\1/p' "$P-private/placeholders.txt")
    W1=$(sed -n 's/^\(<wifi-[0-9]*>\) Audi_MMI_9137$/\1/p' "$P-private/placeholders.txt")
    [ -n "$N" ] && [ -n "$N2" ] && [ -n "$W1" ] && [ "$N" != "$N2" ] &&
        grep -q "^connected to $N, addr" "$J" && grep -q "^joined by $N2 on $W1$" "$P/tmp/carplay_wrapper.log" || fail "$a" "names are not followed from file to file"
    # BSSID must be masked as MAC, never learned as a wifi name
    ! grep -qE '^<wifi-[0-9]*> [aA]4:[cC]3' "$P-private/placeholders.txt" || fail "$a" "BSSID learned as wifi"
    grep -q 'ff:ff:ff:ff:ff:ff and 01:00:5e:00:00:fb at 12:34:56' "$W" &&
        grep -q 'stage=streaming lat=37 passive=1 bypass=2$' "$W" &&
        grep -q '^crc=0123456789ab commit=68eda436305550f7b5ff2458333d114c846fa656$' "$W" &&
        grep -q 'road="Main St" dest="<removed>" lane_event=0$' "$J" &&
        grep -q 'road="Oak Ave" dest="<removed>" lane_event=0$' "$J" &&
        grep -q "^port 12345 pid 51234 state=2$" "$J" &&
        grep -q 'wireless device (iPhone); keeping' "$J" || fail "$a" "useful data lost: $(cat "$W" "$J")"
    [ -f "$P-private/tmp/carplay_info_1.bplist" ] && [ ! -e "$P/tmp/carplay_info_1.bplist" ] &&
        [ -f "$P-private/tmp/carplay_apap_1.bin" ] && [ ! -e "$P/tmp/carplay_apap_1.bin" ] &&
        [ -f "$P-private/tmp/carplay_icon_1.png" ] && [ ! -e "$P/tmp/carplay_icon_1.png" ] || fail "$a" "binary captures/icons not in private folder"
    ! find "$P" -name '*.clean' | grep -q . || fail "$a" "temporary file left"
done
# Without a working awk, no text file stays in the public folder and relative paths are preserved.
mkdir "$T/awk.none"; printf '#!/bin/sh\nexit 1\n' > "$T/awk.none/awk"; chmod 755 "$T/awk.none/awk"
collect none || fail awk "run without awk"
P=$T/card.none/carplay_logs/001
grep -q 'could not be cleaned' "$T/awk.none/out" && [ -f "$P-private/uncleaned/tmp/carplay_java.log" ] && ! find "$P" -name '*.log' | grep -q . || fail awk "uncleaned file left in the public folder"

# Interrupted run (SIGTERM during awk) never publishes a numbered folder.
mkdir "$T/awk.term"
printf '#!/bin/sh\nkill -TERM $PPID\nsleep 5\n' > "$T/awk.term/awk"; chmod 755 "$T/awk.term/awk"
collect term && fail term "TERM run unexpectedly exited 0" || true
[ ! -e "$T/card.term/carplay_logs/001" ] && [ ! -e "$T/card.term/carplay_logs/001-pending" ] || fail term "raw files left under numbered/pending folder after SIGTERM"

# High-water mark counts -private sibling when public folder was deleted.
rm -rf "$T/card.none/carplay_logs/001"
sed "s|^PATH=/proc/boot:|PATH=$T/awk.none:/proc/boot:|" "$ROOT/mods/logging_MoreIncredibleBash/mod/custom.sh" > "$T/card.none/mod/custom.sh"
CP_LOG_SRC=$T/priv CP_CORE_DIR=$T/core /bin/sh "$T/card.none/mod/custom.sh" > "$T/awk.none/out2" 2>&1 || fail highwater "run after public delete"
[ -d "$T/card.none/carplay_logs/002" ] && [ -d "$T/card.none/carplay_logs/002-private" ] || fail highwater "did not advance past 001-private"

echo "logging M.I.B.: highest+1 numbering, /tmp logs, dumps and captures kept private, verbose marker:$shells; private data:$awks PASS"
