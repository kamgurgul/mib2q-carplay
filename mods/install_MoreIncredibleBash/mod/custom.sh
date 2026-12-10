#!/bin/sh
# M.I.B. -> Advanced Settings -> Run Custom Script.
# QNX 6.5 /bin/sh is ksh (pdksh) - this script stays inside its portable subset.
# Copy into /mod/ on the M.I.B. SD; resources live in /mod/carplay/.
#
# Install:
#   - our files: the hook .so, maneuver_render, its flag atlas, the carplay_*.sh
#     scripts and the jar. No stock file is replaced. Two layouts, both accepted:
#       * flat: the release assets dropped straight into carplay/ - each known
#         name goes to its fixed on-unit path (see flat_dest);
#       * tree: carplay/root/<on-unit path> copied onto "/".
#   - in-place runtime patches (per-unit / stock-dependent), done here:
#       * smartphone_integrator.json  - replace the "carplay" child by path, and the
#                                       "gal" (Android Auto) child when the release has it
#       * dio_manager.json            - register every iAP2 message ID the hook relies on
# No CRC gymnastics, no lock dir. All or nothing: every file is copied next to its
# destination and both configs are edited into temporary files first; only when all of
# that worked does anything go live, by renames. A failure before that replaces nothing.
# Upgrade-safe: each edited config keeps a stock backup so uninstall restores the
# original; it is taken again whenever the live config is stock (a firmware update or a
# manual restore put it back), never from a config an earlier install patched.
# Copyright (c) 2026 LuKa (@LuKa_dev)
set -u
PATH=/proc/boot:/bin:/usr/bin:/usr/sbin:/sbin:/mnt/app/armle/bin:/mnt/app/armle/usr/bin
export PATH
unset LD_PRELOAD

case $0 in */*) D=${0%/*} ;; *) D=. ;; esac
D=$(cd "$D" && pwd) || exit 1

# GEM runs on MMX. Forward a manual RCC launch (the MMX-local check below is false
# once we are on MMX, so this never loops).
if [ ! -d /mnt/app/eso/hmi/lsd ] && [ -d /net/mmx/mnt/app/eso/hmi/lsd ]; then
    exec on -f mmx /bin/sh "$D/custom.sh" "$@"
fi

RES=${CP_INSTALL_RES:-$D/carplay}  # resources (carplay_child.json, flat release assets);
                               # the GEM CarPlay menu points this at the release on the card
ROOT=$RES/root                 # optional "/" tree
ACTION=${1:-install}

HOOKS=/mnt/app/root/hooks
JARS=/mnt/app/eso/hmi/lsd/jars
# Flat release asset -> on-unit path. Anything else in carplay/ is ignored.
flat_dest() {
    case $1 in
        libcarplay_hook.so|maneuver_render|flag_atlas.rgba) echo "$HOOKS/$1" ;;
        carplay_startup.sh|carplay_monitor.sh|carplay_processes.sh|carplay_cleanup.sh) echo "$HOOKS/$1" ;;
        carplay_hook.jar) echo "$JARS/$1" ;;
        libaltscreen111_mhi2q.so|altscreen_render) echo "$HOOKS/$1" ;;  # optional AltScreen
        libaa_cluster_hook.so|aa_startup.sh) echo "$HOOKS/$1" ;;          # optional Android Auto
        nav_boost) echo "$HOOKS/$1" ;;                                   # optional power-on navigation boost
        2199999.png) echo "/mnt/app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh/$1" ;;  # optional PDC OPS background over CarPlay
        *) return 1 ;;
    esac
}
# Optional assets. Present => installed; absent => skipped, base RGI install
# unaffected. AltScreen (cluster VIDEO renderer + CarPlay hook, see
# docs/deploy/altscreen-mhi2q.md) and Android Auto (gal launcher + cluster hook,
# see docs/android-auto/overview.md).
OPTIONAL_ASSETS="libaltscreen111_mhi2q.so altscreen_render libaa_cluster_hook.so aa_startup.sh nav_boost 2199999.png"

CFG=/mnt/system/etc/eso/production/smartphone_integrator.json
DIO=/mnt/system/etc/eso/production/dio_manager.json

mode_for() {
    case $1 in
        *.so|*.so.*)        echo 755 ;;
        */maneuver_render)  echo 755 ;;
        */altscreen_render) echo 755 ;;
        */nav_boost)        echo 755 ;;
        *.sh)               echo 755 ;;
        *)                  echo 644 ;;  # atlas, .jar
    esac
}
# count occurrences of $2 in $1 (ksh-safe, no external tools)
count_char() { n=0; rest=$1; while :; do case $rest in *"$2"*) rest=${rest#*"$2"}; n=$((n+1)) ;; *) break ;; esac; done; echo "$n"; }

backup_once() { [ -e "$2" ] || backup_fresh "$1" "$2"; }
# backup_fresh <file> <backup>: replace an older backup (temporary file + rename).
backup_fresh() {
    cp -p "$1" "$2.carplay-new.$$" && mv -f "$2.carplay-new.$$" "$2" \
        || { rm -f "$2.carplay-new.$$"; echo "FAILED backup $2"; return 1; }
}

# The release assets, dropped flat into carplay/.  All or nothing: a partly copied
# release would pair a new carplay_startup.sh with an old monitor, so it stops here.
FLAT_ASSETS="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh
carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh carplay_hook.jar"

# Payload as "source|destination" lines into $1.  Flat assets are checked by name,
# never by walking the card.  The optional root/ tree needs find: QNX fs-dos cannot
# stat ".." inside the folders of some FAT cards, so find reports
# "./dir/..: Filename too long" and exits 1 although the list is complete.  Tolerate
# exactly that error; anything else (or an empty list) still fails.
list_payload() {
    : > "$1" || { echo "FAILED create $1"; return 1; }
    missing=
    for a in $FLAT_ASSETS; do
        if [ -f "$RES/$a" ]; then printf '%s|%s\n' "$RES/$a" "$(flat_dest "$a")" >> "$1"
        else missing="$missing $a"; fi
    done
    if [ -s "$1" ] && [ -n "$missing" ]; then
        echo "FAILED release incomplete, missing in $RES:$missing"; rm -f "$1"; return 1
    fi
    # Optional AltScreen assets: add each only if present; never fail on absence.
    for a in $OPTIONAL_ASSETS; do
        if [ -f "$RES/$a" ]; then
            printf '%s|%s\n' "$RES/$a" "$(flat_dest "$a")" >> "$1"
            echo "  (+ optional asset: $a)"
        fi
    done
    if [ -d "$ROOT" ]; then
        ( cd "$ROOT" && find . -type f > "$1.tree" ) 2> "$1.err"
        if grep -v '/\.\.: Filename too long' "$1.err" | grep -q .; then
            echo "FAILED listing payload"; cat "$1.err"; rm -f "$1" "$1.tree" "$1.err"; return 1
        fi
        while IFS= read -r f; do
            case $f in */._*|*/.DS_Store) continue ;; esac   # macOS junk from a Mac-written card
            printf '%s|%s\n' "$ROOT/${f#./}" "/${f#./}"
        done < "$1.tree" >> "$1"
        rm -f "$1.tree" "$1.err"
    fi
    [ -s "$1" ] || { echo "no payload in $RES (release files or root/ tree)"; rm -f "$1"; return 1; }
}

# ---- smartphone_integrator.json: replace a child by path ----------------------
# Edits are written to temporary files; commit_configs renames them over the live ones.
SI_NEW=; SI_DONE=; SI_BACKED=; DIO_NEW=; AA_WARN=
# patch_child <child> <fragment> <launcher> <in> <out>: write <in> to <out> with
# children.<child> replaced by the fragment (no <out> when there is no fragment).
# <launcher> names our wrapper: a live config that already runs it needs no backup.
patch_child() {
    CHILD=$1; FRAG=$2; LAUNCHER=$3; IN=$4; tmp=$5
    [ -f "$FRAG" ] || { echo "  WARN no ${FRAG##*/} resource - skipping json"; return 0; }
    : > "$tmp" || { echo "FAILED create $tmp"; return 1; }
    state=copy; hits=0; depth=0
    while IFS= read -r line || [ -n "$line" ]; do
        if [ "$state" = copy ]; then
            case $line in
                *"\"$CHILD\""*:*)
                    set -f; set -- $line; set +f
                    compact=; for part in "$@"; do compact=$compact$part; done
                    [ "$compact" = "\"$CHILD\":{" ] || { echo "  WARN unsupported $CHILD layout"; rm -f "$tmp"; return 1; }
                    hits=$((hits+1)); state=skip; depth=0 ;;
                *) printf '%s\n' "$line" >> "$tmp"; continue ;;
            esac
        fi
        opens=$(count_char "$line" '{'); closes=$(count_char "$line" '}')
        depth=$((depth + opens - closes))
        if [ "$depth" -le 0 ]; then
            printf '        "%s": ' "$CHILD" >> "$tmp"
            cat "$FRAG" >> "$tmp"
            rest=${line##*\}}                                 # keep the trailing comma;
            [ -z "$rest" ] || printf '%s\n' "$rest" >> "$tmp"  # nothing else: no blank line
            state=copy
        fi
    done < "$IN"
    [ "$hits" = 1 ] && [ "$state" = copy ] || { echo "  WARN expected one $CHILD child (hits=$hits)"; rm -f "$tmp"; return 1; }
    o=$(grep -c '"exec"' "$IN"); n=$(grep -c '"exec"' "$tmp")
    [ "$o" = "$n" ] || { echo "  WARN SI child count changed ($o->$n)"; rm -f "$tmp"; return 1; }
    # The live config runs none of our launchers: it is stock (first install, or put back by
    # a firmware update or by hand). Back it up again; a backup left from an earlier install
    # would bring back an outdated config at uninstall.
    if [ -z "$SI_BACKED" ] && ! grep -q 'carplay_startup.sh' "$CFG" && ! grep -q 'aa_startup.sh' "$CFG"; then
        backup_fresh "$CFG" "$CFG.carplay-stock" || { rm -f "$tmp"; return 1; }
        SI_BACKED=1
    fi
    grep -q "$LAUNCHER" "$CFG" || [ -e "$CFG.carplay-stock" ] || {
        echo "  WARN $CHILD child left as is: no $CFG.carplay-stock to restore it from"; rm -f "$tmp"; return 1; }
    chmod 644 "$tmp"
}

# Prepares SI_NEW. 1 = the CarPlay child cannot be patched: the install stops. The Android
# Auto child is optional: if it cannot be patched, gal stays stock and the install goes on.
patch_json() {
    [ -f "$CFG" ] || { echo "  WARN no SI config at $CFG - skipping json"; return 0; }
    patch_child carplay "$RES/carplay_child.json" carplay_startup.sh "$CFG" "$CFG.carplay-new.$$" || return 1
    [ -f "$CFG.carplay-new.$$" ] && { SI_NEW=$CFG.carplay-new.$$; SI_DONE=carplay; }
    # Android Auto: only when the release carries the gal launcher and its fragment.
    if [ -f "$RES/aa_startup.sh" ] && [ -f "$RES/aa_child.json" ]; then
        if patch_child gal "$RES/aa_child.json" aa_startup.sh "${SI_NEW:-$CFG}" "$CFG.carplay-gal.$$"; then
            if [ -f "$CFG.carplay-gal.$$" ]; then
                mv -f "$CFG.carplay-gal.$$" "$CFG.carplay-new.$$" || { rm -f "$CFG.carplay-gal.$$"; return 1; }
                SI_NEW=$CFG.carplay-new.$$; SI_DONE="$SI_DONE${SI_DONE:+ + }gal"
            fi
        else
            AA_WARN=1
            echo "  WARN Android Auto: gal child left stock, so no cluster map with Android Auto; CarPlay goes on"
        fi
    fi
    return 0
}

# ---- dio_manager.json: register every iAP2 message ID the hook relies on ------
# The Cinemo iAP2 SDK passes only listed messages. The hook's Identify patch makes
# iOS offer route guidance but does not touch these lists. The file carries "##"
# comment lines, so it is edited as text: IDs are appended before the list's "]".
add_ids() {   # $1 = line holding one list, rest = IDs; prints the new line
    l=$1; shift
    for id in "$@"; do
        case $l in *"\"$id\""*) continue ;; esac
        head=${l%%]*}; tail=${l#*]}
        case $head in *'[') l=$head'"'$id'"]'$tail ;; *) l=$head', "'$id'"]'$tail ;; esac
    done
    printf '%s\n' "$l"
}
del_ids() {   # $1 = line holding one list, rest = IDs that belong to the other list; prints the new line
    l=$1; shift
    for id in "$@"; do
        q="\"$id\""
        while :; do
            case $l in
                *", $q"*) l=${l%%", $q"*}${l#*", $q"} ;;
                *"$q, "*) l=${l%%"$q, "*}${l#*"$q, "} ;;
                *",$q"*)  l=${l%%",$q"*}${l#*",$q"} ;;
                *"$q,"*)  l=${l%%"$q,"*}${l#*"$q,"} ;;
                *"$q"*)   l=${l%%"$q"*}${l#*"$q"} ;;
                *)        break ;;
            esac
        done
    done
    printf '%s\n' "$l"
}
# Every iAP2 message the hook relies on, stock ones included: each is added only when missing,
# so a dio_manager.json that something else trimmed is repaired too; an ID found in the wrong
# list is moved (0x5203 among the received IDs kept CarPlay from starting, issue #23).  iOS identifies a feature
# only when every REQUIRED message of its group is declared, and rejects the group otherwise
# (accessoryd 27.0 __checkIdentificationInfo.kMsg*List, same rule in 26.1); required = *:
#   now playing (cover art)  sent 0x5000* 0x5002*          received 0x5001*
#   power (phone battery)    sent 0xAE00* 0xAE02*          received 0xAE01*
#   location (PASCD)         sent 0xFFFB*                  received 0xFFFA* 0xFFFC*
#   call state / comms       sent 0x4154* 0x4157*          received 0x4155* 0x4158*
#   call control             sent 0x415A 0x415B 0x415C 0x415D 0x415F 0x4160
#                            (InitiateCall for favorites without a number, Accept/End/Swap/Hold/Mute)
#   list updates             sent 0x4170*                  received 0x4171*
#   route guidance           sent 0x5200* 0x5203*          received 0x5201* 0x5202* 0x5204
#   vehicle status           sent 0xA101*                  received 0xA100* 0xA102*
DIO_SENT_IDS="0x5000 0x5002 0xAE00 0xAE02 0xFFFB 0x4154 0x4157 0x415A 0x415B 0x415C 0x415D 0x415F 0x4160 0x4170 0x5200 0x5203 0xA101"
DIO_RECV_IDS="0x5001 0xAE01 0xFFFA 0xFFFC 0x4155 0x4158 0x4171 0x5201 0x5202 0x5204 0xA100 0xA102"
# "nmea":"0xNNNN" is the NMEA bitmask dio advertises in Identify (LocationInformationComponent).
# Bit 0x08 = PASCD (VehicleSpeedData): the hook supplies the wheel-speed sentences.
add_nmea_speed() {   # $1 = line; prints the new line (fails on malformed hex mask)
    l=$1; pre=${l%%\"nmea\":\"*}; tail=${l#*\"nmea\":\"}
    case $tail in *\"*) ;; *) return 1 ;; esac
    rest=${tail#*\"}; v=${tail%%\"*}
    case $v in
        0x|0x*[!0-9A-Fa-f]*) return 1 ;;
        0x[0-9A-Fa-f]*)
            dec=$(printf '%d' "$v" 2>/dev/null) || return 1
            case $dec in ''|*[!0-9]*) return 1 ;; esac
            printf '%s"nmea":"0x%04X"%s\n' "$pre" $((dec | 8)) "$rest" ;;
        *) printf '%s\n' "$l" ;;
    esac
}
patch_dio() {
    [ -f "$DIO" ] || { echo "  WARN no $DIO - route guidance will not arrive"; return 0; }
    tmp=$DIO.carplay-new.$$; : > "$tmp" || { echo "FAILED create $tmp"; return 1; }
    sent=0; recv=0; changed=0
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            *'##'*) new=$line ;;
            *'"MessagesSentByAccessory":['*']'*)
                sent=$((sent+1))
                new=$(del_ids "$line" $DIO_RECV_IDS) && [ -n "$new" ] \
                    && new=$(add_ids "$new" $DIO_SENT_IDS) && [ -n "$new" ] \
                    || { echo "  WARN dio_manager.json: failed editing sent list; left as-is"; rm -f "$tmp"; return 1; }
                for id in $DIO_RECV_IDS; do
                    case $new in *"\"$id\""*)
                        echo "  WARN dio_manager.json: recv ID $id remained in sent list; left as-is"
                        rm -f "$tmp"; return 1 ;;
                    esac
                done ;;
            *'"MessagesReceivedFromDevice":['*']'*)
                recv=$((recv+1))
                new=$(del_ids "$line" $DIO_SENT_IDS) && [ -n "$new" ] \
                    && new=$(add_ids "$new" $DIO_RECV_IDS) && [ -n "$new" ] \
                    || { echo "  WARN dio_manager.json: failed editing recv list; left as-is"; rm -f "$tmp"; return 1; }
                for id in $DIO_SENT_IDS; do
                    case $new in *"\"$id\""*)
                        echo "  WARN dio_manager.json: sent ID $id remained in recv list; left as-is"
                        rm -f "$tmp"; return 1 ;;
                    esac
                done ;;
            *'"nmea":"0x'*)
                new=$(add_nmea_speed "$line") && [ -n "$new" ] \
                    || { echo "  WARN dio_manager.json: unsupported nmea value; left as-is"; rm -f "$tmp"; return 1; } ;;
            *) new=$line ;;
        esac
        [ "$new" = "$line" ] || { line=$new; changed=1; }
        printf '%s\n' "$line" >> "$tmp"
    done < "$DIO"
    if [ "$sent" != 1 ] || [ "$recv" != 1 ]; then
        echo "  WARN dio_manager.json: lists sent=$sent recv=$recv (expected 1/1); left as-is"; rm -f "$tmp"; return 1
    fi
    n=0; want=0
    for id in $DIO_SENT_IDS $DIO_RECV_IDS; do want=$((want+1)); grep -q "\"$id\"" "$tmp" && n=$((n+1)); done
    [ "$n" = "$want" ] || { echo "  WARN dio_manager.json: only $n/$want IDs after edit; left as-is"; rm -f "$tmp"; return 1; }
    if [ "$changed" = 0 ]; then echo "  dio_manager.json IDs already registered"; rm -f "$tmp"; return 0; fi
    # Stock lists have no route guidance and every release adds 0x5200, so a live file without
    # it is stock (first install, firmware update, manual restore): back it up again. With it,
    # an earlier install patched the file (an upgrade adds newer IDs): keep the first backup.
    if grep -q '"0x5200"' "$DIO"; then backup_once "$DIO" "$DIO.carplay-stock" || { rm -f "$tmp"; return 1; }
    else backup_fresh "$DIO" "$DIO.carplay-stock" || { rm -f "$tmp"; return 1; }
    fi
    chmod 644 "$tmp"; DIO_NEW=$tmp
}

# Renames the prepared configs over the live ones.
commit_configs() {
    if [ -n "$SI_NEW" ]; then
        mv -f "$SI_NEW" "$CFG" || { echo "FAILED activate $CFG"; return 1; }
        echo "  SI json: $SI_DONE child patched"
    fi
    if [ -n "$DIO_NEW" ]; then
        mv -f "$DIO_NEW" "$DIO" || { echo "FAILED activate $DIO"; return 1; }
        echo "  dio_manager.json: all hook message IDs registered (nmea +PASCD)"
    fi
}

# ==== Wireless CarPlay without a dongle (luka-dev MHI2Q-2026-12-06) =======================
# Optional stage, run only after the wired install above has gone live: a release that
# carries carplay/wireless/ (manifest.json) patches THIS unit's own btstack (Bluetooth
# graft), smartphone_integrator (an SI-owned wireless child, started by a small launcher),
# Wi-Fi driver (receive latency) and pf profiles (the access point's CarPlay ports), and
# adds the wireless daemon with an rc.local autostart.  Every patcher checks the unit's own
# binary first and skips cleanly (exit 4) on a layout it does not know: wired CarPlay stays.
# The patchers run under M.I.B.'s MicroPython.  Uninstall restores every *.carplay-stock.
BT_BIN=/mnt/app/eso/bin/apps/btstack
SI_BIN=/mnt/app/eso/bin/apps/smartphone_integrator
AIRPLAY_LIB=/mnt/app/eso/lib/libairplay.so
WIFI_SO=/mnt/app/armle/lib/dll/devnp-mrvl_wlan-sdiorm.so
WIFI_STACK=/sbin/io-pkt-v6-hc
SI_WIRELESS_DIR=/mnt/app/root/si-wireless
RC_LOCAL=/mnt/app/root/rc.local
BOOT_SH=/mnt/system/etc/boot/boot.sh
WIRELESS_DIR=/mnt/persist/carplay
WIRELESS_PAIRING_DIR=$WIRELESS_DIR/pairing
WIRELESS_ENV=$WIRELESS_DIR/wireless_carplay.env
WIRELESS_HOOKS="wireless-daemon dio_owner_exec wireless_runtime mdns_probe wireless_autoconf
carplay_install_prep wireless_si_runtime.sh pf_reload_wireless.sh rc_local_manage.sh"
PROFILES="pf.conf pf.ecm0.conf pf.mlan0.conf pf.ppp0.conf"
WIRELESS_ACTIVE=0

find_mp() {   # M.I.B.'s micropython (apps/sbin/beta on the SD, or one M.I.B. tools installed)
    mp=${CARPLAY_MICROPYTHON:-}
    [ -n "$mp" ] && return 0
    # $D/.. is the card for the plain mod (<card>/mod/custom.sh); the release setup runs
    # <card>/mod/install/custom.sh with the release in <card>/carplay, so $RES/.. is the card there.
    for c in "$D/../apps/sbin/beta/micropython" "$RES/../apps/sbin/beta/micropython" \
             "$RES/../../apps/sbin/beta/micropython" /fs/sda0/apps/sbin/beta/micropython \
             /fs/sdb0/apps/sbin/beta/micropython /fs/usb0_0/apps/sbin/beta/micropython \
             "$(command -v micropython 2>/dev/null)"; do
        [ -n "$c" ] && [ -f "$c" ] && { mp=$c; return 0; }
    done
    return 1
}

# ---- libdm_modMain.so: alpha blend fix for the touch cursor ring (luka-dev) ----------------
# The ring is a third layer (displayable 97) on the CarPlay screen; stock DisplayManager blends
# HMI alpha as dstA^2 there, which washes out translucent popups (volume, climate) while the
# ring is on screen.  binpatch.py (carplay/ on the card) changes two instructions, found by
# their surrounding code: a library that does not match exactly stays stock.  Always patched
# from the stock copy: <lib>.carplay-stock on the unit (uninstall and the rescue card restore
# it) plus a copy on the card in carplay_backup/.  Takes effect after the reboot.
DM_LIB=/mnt/app/eso/lib/libdm_modMain.so
patch_displaymanager() {
    [ -f "$RES/binpatch.py" ] || { echo "  display manager left stock (no binpatch.py in this release)"; return 0; }
    find_mp || { echo "  WARN no M.I.B. micropython - display manager left stock (popups wash out under the cursor ring)"; return 0; }
    [ -f "$DM_LIB" ] || { echo "  WARN no $DM_LIB"; return 0; }
    rm -f "$DM_LIB.carplay-new" "$DM_LIB.carplay-check"
    # The live library decides: only a stock one is patched, and it is always the one
    # backed up. After a firmware update the old .carplay-stock is stale and is replaced,
    # never patched and put over the new firmware's library.
    "$mp" -X heapsize=8M "$RES/binpatch.py" displaymanager "$DM_LIB" "$DM_LIB.carplay-new" > /dev/null; rc=$?
    case $rc in
        0) ;;
        3) [ -e "$DM_LIB.carplay-stock" ] &&
               echo "  $DM_LIB already patched (stock copy kept)" ||
               echo "  WARN $DM_LIB is already patched but has no stock copy; left as is"
           return 0 ;;
        *) rm -f "$DM_LIB.carplay-new"
           echo "  display manager left as is (not a library this patch knows)"; return 0 ;;
    esac
    [ -e "$DM_LIB.carplay-stock" ] && echo "  refreshing $DM_LIB.carplay-stock from the stock library on the unit"
    backup_fresh "$DM_LIB" "$DM_LIB.carplay-stock" || { rm -f "$DM_LIB.carplay-new"; return 0; }
    # read the backup back: it must patch exactly like the live library did
    "$mp" -X heapsize=8M "$RES/binpatch.py" displaymanager "$DM_LIB.carplay-stock" "$DM_LIB.carplay-check" > /dev/null; rc=$?
    rm -f "$DM_LIB.carplay-check"
    [ $rc = 0 ] || { rm -f "$DM_LIB.carplay-new" "$DM_LIB.carplay-stock"
        echo "  WARN stock copy of $DM_LIB unreadable; display manager left stock"; return 0; }
    # M.I.B. runs this with the card read-only: remount it, as the logging mod does
    if ! { : > "$RES/../.carplay_write_test" && rm -f "$RES/../.carplay_write_test"; } 2>/dev/null; then
        for m in "${RES%/*}" "${RES%/*/*}" /fs/sda0 /fs/sdb0 /fs/usb0_0; do
            [ -n "$m" ] && [ -d "$m" ] && mount -uw "$m" 2>/dev/null
        done
    fi
    mkdir -p "$RES/../carplay_backup" 2>/dev/null &&
        backup_fresh "$DM_LIB.carplay-stock" "$RES/../carplay_backup/libdm_modMain.so.stock" 2>/dev/null &&
        echo "  stock $DM_LIB copied to the card: carplay_backup/libdm_modMain.so.stock" ||
        echo "  WARN could not copy the stock display manager to the card (the unit keeps $DM_LIB.carplay-stock)"
    chmod 755 "$DM_LIB.carplay-new" && mv -f "$DM_LIB.carplay-new" "$DM_LIB" ||
        { rm -f "$DM_LIB.carplay-new"; echo "  WARN could not activate the patched $DM_LIB; it stays as it was"; return 0; }
    echo "  $DM_LIB (alpha blend fix for the touch cursor ring; after the reboot)"
    return 0
}

install_one() {
    src=$1; dst=$2; mode=$3; dir=${dst%/*}
    mkdir -p "$dir" || { echo "FAILED mkdir $dir"; return 1; }
    tmp=$dst.carplay-new.$$
    cp -p "$src" "$tmp" && chmod "$mode" "$tmp" && mv -f "$tmp" "$dst" ||
        { rm -f "$tmp"; echo "FAILED install $dst"; return 1; }
}

wifi_runtime_action() {   # check|install: the Wi-Fi driver receive-latency payload
    [ -f "$WIFI_SO" ] || { echo "  WARN no $WIFI_SO; Wi-Fi payload skipped"; return 0; }
    [ -f "$RES/wifi_runtime.py" ] || { echo "  FAILED missing Wi-Fi helper"; return 1; }
    "$mp" -X heapsize=16M "$RES/wifi_runtime.py" "$1" "$RES/wifi/runtime" "$WIFI_SO" "$WIFI_STACK"; rc=$?
    case $rc in 0|3|4) return 0 ;; *) echo "  FAILED Wi-Fi driver $1; file preserved"; return 1 ;; esac
}

# Insert the access point's CarPlay rules before "# WLAN to WLAN traffic" in every pf
# profile (wireless/firewall/build_offline.py); refresh an older copy of the block.
patch_pf_wireless() {
    seen=0
    for profile in $PROFILES; do
        src=/mnt/system/etc/$profile
        [ -f "$src" ] || continue
        seen=$((seen+1))
        need_wlan=0; need_wlan_q=0
        if ! grep -q 'Wireless CarPlay on the local access point' "$src" &&
           grep -q '^# WLAN to WLAN traffic$' "$src" &&
           grep -q '^block in quick on \$wlan_if from any to (\$wlan_if)$' "$src"; then
            need_wlan=1
        elif grep -q 'Wireless CarPlay on the local access point' "$src" &&
             grep -q '^# WLAN to WLAN traffic$' "$src" &&
             { ! grep -q 'port { 5277, 6030:6031, 6100, 7000:7001, 7100 } keep state allow-opts queue(video_out, video_ack)' "$src" ||
               ! grep -q '^pass out quick on \$wlan_if inet proto udp from any to 224\.0\.0\.251 port 5353 allow-opts queue(control_out, control_ack)$' "$src"; }; then
            need_wlan_q=1
        fi
        if [ "$need_wlan" = 0 ] && [ "$need_wlan_q" = 0 ]; then
            echo "  pf $profile: wireless rules up to date (or no WLAN anchor)"
            continue
        fi
        tmp=$src.carplay-new.$$; : > "$tmp"; wlan_hits=0; skip_wlan=0
        while IFS= read -r line || [ -n "$line" ]; do
            if [ "$need_wlan_q" = 1 ]; then
                if [ "$skip_wlan" = 0 ]; then
                    case $line in '# Wireless CarPlay on the local access point'*) skip_wlan=1; continue ;; esac
                elif [ "$line" = '# WLAN to WLAN traffic' ]; then
                    skip_wlan=0
                else
                    continue
                fi
            fi
            if [ "$line" = '# WLAN to WLAN traffic' ]; then
                wlan_hits=$((wlan_hits+1))
                cat <<'PFWLAN' >> "$tmp"
# Wireless CarPlay on the local access point (adapted from MH2p PF)
pass in quick on $wlan_if inet proto udp from any to 224.0.0.251 port 5353 allow-opts queue(control_out, control_ack)
pass in quick on $wlan_if inet6 proto udp from any to FF02::FB port 5353 allow-opts queue(control_out, control_ack)
pass in quick on $wlan_if proto tcp from any to ($wlan_if) port { 5000:5001, 5010, 6000:6001, 6032, 6200 } keep state allow-opts queue(control_out, control_ack)
pass in quick on $wlan_if proto tcp from any to ($wlan_if) port { 5277, 6030:6031, 6100, 7000:7001, 7100 } keep state allow-opts queue(video_out, video_ack)
pass in quick on $wlan_if proto udp from any to ($wlan_if) port { 5001, 5020, 5353, 6000:6003, 6010:6011, 6020:6021, 7010:7011, 7070:7071 } keep state allow-opts queue(audio_out, audio_ack)
pass out quick on $wlan_if inet proto udp from any to 224.0.0.251 port 5353 allow-opts queue(control_out, control_ack)
pass out quick on $wlan_if inet6 proto udp from any to FF02::FB port 5353 allow-opts queue(control_out, control_ack)
pass out quick on $wlan_if proto tcp from ($wlan_if) to any port { 5000:5001, 5010, 6000:6001, 6032, 6200, 7000:7001 } keep state allow-opts queue(control_out, control_ack)

PFWLAN
            fi
            printf '%s\n' "$line" >> "$tmp"
        done < "$src"
        if [ "$wlan_hits" != 1 ]; then
            echo "  WARN pf $profile: WLAN anchor hits=$wlan_hits (expected 1); left as-is"; rm -f "$tmp"; continue
        fi
        if [ "$need_wlan" = 1 ]; then
            backup_fresh "$src" "$src.carplay-stock" || { rm -f "$tmp"; continue; }
        else
            backup_once "$src" "$src.carplay-stock" || { rm -f "$tmp"; continue; }
        fi
        chmod 644 "$tmp"; mv -f "$tmp" "$src" && echo "  pf $profile: wireless CarPlay rules added"
    done
    [ "$seen" -gt 0 ] || echo "  WARN no pf profiles found"
}

uninstall_wireless() {
    keep_persist=${1:-0}
    slay -f wireless-daemon 2>/dev/null || true
    rcm=
    for c in /mnt/app/root/hooks/rc_local_manage.sh "$RES/wireless/hooks/rc_local_manage.sh"; do
        [ -f "$c" ] && { rcm=$c; break; }
    done
    if [ -n "$rcm" ]; then
        if [ -f "$BOOT_SH" ]; then
            /bin/sh "$rcm" rollback "$RC_LOCAL" "$BOOT_SH" || echo "  WARN rc.local/boot.sh rollback failed"
        else
            /bin/sh "$rcm" rollback "$RC_LOCAL" || echo "  WARN rc.local rollback failed"
        fi
    fi
    if [ -e "$BT_BIN.carplay-stock" ]; then
        if mv -f "$BT_BIN.carplay-stock" "$BT_BIN"; then
            echo "  restored $BT_BIN"
        else
            echo "  ERROR could not restore $BT_BIN"
            uninstall_wireless_status=1
        fi
    fi
    for f in $WIRELESS_HOOKS; do
        [ -e "/mnt/app/root/hooks/$f" ] && rm -f "/mnt/app/root/hooks/$f"
    done
    if [ -e "$SI_BIN.carplay-stock" ] || is_live_si_launcher "$SI_BIN"; then
        echo "  ERROR $SI_BIN is still the wireless launcher or stock backup remains; keeping $SI_WIRELESS_DIR intact"
        uninstall_wireless_status=1
    else
        rm -rf "$SI_WIRELESS_DIR" /mnt/app/root/si-wireless-stage2
    fi
    [ "$keep_persist" = 1 ] || rm -rf "$WIRELESS_DIR"
    rm -rf "$WIFI_SO.carplay-install-lock"
    rm -f /mnt/persist/.carplay_dio_generation /mnt/persist/.carplay_dio_owner.lock \
          /mnt/persist/.carplay_dio_wired_priority.lock /mnt/persist/.carplay_mdns_runtime.lock \
          /mnt/persist/.carplay_si_adapter.lock \
          /ramdisk/var/run/.carplay_dio_generation /ramdisk/var/run/.carplay_dio_owner.lock \
          /ramdisk/var/run/.carplay_dio_wired_priority.lock /ramdisk/var/run/.carplay_mdns_runtime.lock \
          /ramdisk/var/run/.carplay_si_adapter.lock \
          /tmp/carplay_wifi_control.pending /tmp/carplay_si_control.sock \
          /tmp/carplay_bdaddr /tmp/carplay_mdns_managed \
          /tmp/carplay_si.pid /tmp/carplay_si_startup.log
}

is_live_si_launcher() {
    [ -f "$1" ] || return 1
    grep -aq '/si-wireless/smartphone_integrator' "$1" 2>/dev/null ||
        grep -q '/si-wireless/smartphone_integrator' "$1" 2>/dev/null
}

uninstall_wireless_status=0

# A failed wireless stage: put the stock SI back FIRST (its launcher would point into the
# directory removed below), then remove the rest. Wired CarPlay keeps working.
# Argument: 1 = preserve /mnt/persist/carplay (failed upgrade over existing wireless install).
rollback_wireless() {
    keep_persist=${1:-0}
    if [ -e "$SI_BIN.carplay-stock" ]; then
        if mv -f "$SI_BIN.carplay-stock" "$SI_BIN"; then
            echo "  restored $SI_BIN"
        else
            echo "  ERROR could not restore $SI_BIN; wireless files left in place"
            return 1
        fi
    fi
    uninstall_wireless_status=0
    uninstall_wireless "$keep_persist"
    if [ -e "$WIFI_SO.carplay-stock" ]; then
        if mv -f "$WIFI_SO.carplay-stock" "$WIFI_SO"; then
            echo "  restored $WIFI_SO"
        else
            echo "  ERROR could not restore $WIFI_SO"
            uninstall_wireless_status=1
        fi
    fi
    for profile in $PROFILES; do
        s=/mnt/system/etc/$profile
        if [ -e "$s.carplay-stock" ]; then
            mv -f "$s.carplay-stock" "$s" || { echo "  ERROR could not restore $s"; uninstall_wireless_status=1; }
        fi
    done
    return "$uninstall_wireless_status"
}

# 0 = installed or cleanly skipped (WIRELESS_ACTIVE says which), 1 = failed (caller rolls back
# only when WIRELESS_MUTATED=1, so read-only preflight failures leave an existing install intact).
patch_wireless() {
    WIRELESS_ACTIVE=0
    WIRELESS_MUTATED=0
    WDIR=$RES/wireless
    [ -d "$WDIR" ] && [ -f "$WDIR/manifest.json" ] || return 0
    find_mp || { echo "  WARN no M.I.B. micropython - wireless CarPlay skipped (wired stays active)"; return 0; }
    for helper in wireless_install.py btstack_patcher.py si_wireless_patcher.py wifi_runtime.py; do
        [ -f "$RES/$helper" ] || { echo "FAILED missing $helper"; return 1; }
    done
    "$mp" -X heapsize=16M "$RES/wireless_install.py" verify-stage "$WDIR" ||
        { echo "FAILED wireless payload verification (card copied incompletely?)"; return 1; }
    "$mp" -X heapsize=8M "$RES/wireless_install.py" check-airplay "$AIRPLAY_LIB"; rc=$?
    case $rc in
        0) ;;
        4) echo "  WARN wireless CarPlay skipped (AirPlay receiver not supported, see above) - wired CarPlay active"; return 0 ;;
        *) echo "FAILED wireless libairplay compatibility check"; return 1 ;;
    esac
    "$mp" -X heapsize=32M "$RES/btstack_patcher.py" check "$WDIR" "$BT_BIN"; rc=$?
    case $rc in
        0|3) ;;
        4) echo "  WARN wireless CarPlay skipped (btstack layout unsupported) - wired CarPlay active"; return 0 ;;
        *) echo "FAILED wireless btstack compatibility check"; return 1 ;;
    esac
    "$mp" -X heapsize=32M "$RES/si_wireless_patcher.py" check "$SI_BIN"; rc=$?
    case $rc in
        0|3) ;;
        4) echo "  WARN wireless CarPlay skipped (smartphone_integrator layout unsupported) - wired CarPlay active"; return 0 ;;
        *) echo "FAILED wireless SI compatibility check"; return 1 ;;
    esac
    if [ -f "$BOOT_SH" ]; then
        /bin/sh "$WDIR/hooks/rc_local_manage.sh" preflight "$RC_LOCAL" "$BOOT_SH" ||
            { echo "  WARN wireless CarPlay skipped ($BOOT_SH lacks the startup.sh anchor) - wired CarPlay active"; return 0; }
    fi
    wifi_runtime_action check || return 1
    WIRELESS_MUTATED=1
    wifi_runtime_action install || return 1
    "$mp" -X heapsize=16M "$RES/btstack_patcher.py" is-patched "$BT_BIN" >/dev/null 2>&1; rc=$?
    case $rc in
        0) backup_once "$BT_BIN" "$BT_BIN.carplay-stock" || return 1 ;;
        3) backup_fresh "$BT_BIN" "$BT_BIN.carplay-stock" || return 1 ;;
        *) echo "FAILED btstack patch-state probe"; return 1 ;;
    esac
    "$mp" -X heapsize=8M "$RES/wireless_install.py" is-si-launcher "$WDIR" "$SI_BIN" >/dev/null 2>&1; rc=$?
    case $rc in
        0) backup_once "$SI_BIN" "$SI_BIN.carplay-stock" || return 1 ;;
        3) backup_fresh "$SI_BIN" "$SI_BIN.carplay-stock" || return 1 ;;
        *) echo "FAILED smartphone_integrator launcher probe"; return 1 ;;
    esac
    mkdir -p "$SI_WIRELESS_DIR" || { echo "FAILED mkdir $SI_WIRELESS_DIR"; return 1; }
    rm -f "$BT_BIN.carplay-new" "$SI_WIRELESS_DIR/smartphone_integrator.carplay-new"
    # Stage ALL wireless binaries, helpers, pairing dir, and autostart BEFORE replacing live
    # btstack or SI_BIN so a mid-step failure can never expose a launcher with missing targets.
    "$mp" -X heapsize=32M "$RES/btstack_patcher.py" patch "$WDIR" "$BT_BIN.carplay-stock" "$BT_BIN.carplay-new" ||
        { rm -f "$BT_BIN.carplay-new"; echo "FAILED on-device btstack graft"; return 1; }
    chmod 755 "$BT_BIN.carplay-new" || { rm -f "$BT_BIN.carplay-new"; echo "FAILED chmod $BT_BIN.carplay-new"; return 1; }
    "$mp" -X heapsize=32M "$RES/si_wireless_patcher.py" patch "$SI_BIN.carplay-stock" "$SI_WIRELESS_DIR/smartphone_integrator.carplay-new" ||
        { rm -f "$BT_BIN.carplay-new" "$SI_WIRELESS_DIR/smartphone_integrator.carplay-new"; echo "FAILED on-device wireless SI patch"; return 1; }
    chmod 755 "$SI_WIRELESS_DIR/smartphone_integrator.carplay-new" &&
        mv -f "$SI_WIRELESS_DIR/smartphone_integrator.carplay-new" "$SI_WIRELESS_DIR/smartphone_integrator" ||
        { rm -f "$BT_BIN.carplay-new" "$SI_WIRELESS_DIR/smartphone_integrator.carplay-new"; echo "FAILED stage wireless SI"; return 1; }
    install_one "$WDIR/si/libsi_adapter.so" "$SI_WIRELESS_DIR/libsi_adapter.so" 755 || { rm -f "$BT_BIN.carplay-new"; return 1; }
    for name in $WIRELESS_HOOKS; do
        install_one "$WDIR/hooks/$name" "/mnt/app/root/hooks/$name" 755 || { rm -f "$BT_BIN.carplay-new"; return 1; }
    done
    mkdir -p "$WIRELESS_PAIRING_DIR" && chmod 700 "$WIRELESS_DIR" "$WIRELESS_PAIRING_DIR" ||
        { rm -f "$BT_BIN.carplay-new"; echo "FAILED prepare $WIRELESS_PAIRING_DIR"; return 1; }
    if [ -f "$BOOT_SH" ]; then
        /bin/sh "$WDIR/hooks/rc_local_manage.sh" install "$RC_LOCAL" "$BOOT_SH" ||
            { rm -f "$BT_BIN.carplay-new"; echo "FAILED wireless autostart install ($RC_LOCAL / $BOOT_SH)"; return 1; }
    else
        /bin/sh "$WDIR/hooks/rc_local_manage.sh" install "$RC_LOCAL" ||
            { rm -f "$BT_BIN.carplay-new"; echo "FAILED wireless autostart install ($RC_LOCAL)"; return 1; }
    fi
    # Final activation: live btstack + SI launcher only once every staged dependency is in place.
    mv -f "$BT_BIN.carplay-new" "$BT_BIN" || { rm -f "$BT_BIN.carplay-new"; echo "FAILED activate $BT_BIN"; return 1; }
    install_one "$WDIR/si_startup" "$SI_BIN" 755 || { echo "FAILED activate wireless SI launcher"; return 1; }
    rm -rf /mnt/app/root/si-wireless-stage2
    WIRELESS_ACTIVE=1
    echo "  Wireless CarPlay installed (btstack + SI + Wi-Fi + daemon + rc.local autostart)"
}

wipe_wireless_pairings() {
    slay -f wireless-daemon 2>/dev/null || true
    rm -f "$WIRELESS_DIR/wireless_policy.conf" "$WIRELESS_DIR/wireless_policy.conf.tmp" \
          "$WIRELESS_DIR/wireless_peer_names.conf" "$WIRELESS_DIR/wireless_peer_names.tmp" \
          "$WIRELESS_DIR/peer_names" "$WIRELESS_DIR/peer_names.tmp" \
          "$WIRELESS_DIR/last_connected" \
          "$WIRELESS_DIR/reset_bt_once" "$WIRELESS_DIR/reset_tm_once"
    # Wipe pairing keys and AirPlay keychains while preserving wireless_carplay.env / wifi_internet.
    rm -rf "$WIRELESS_DIR/pairing" "$WIRELESS_DIR/keychains"
    mkdir -p "$WIRELESS_DIR/pairing" && chmod 700 "$WIRELESS_DIR/pairing" || { echo "  ERROR recreate pairing dir"; return 1; }
    rm -f /tmp/carplay_manual_peer /tmp/carplay_bt_fallback /tmp/carplay_rfcomm_active \
          /tmp/carplay_bt_wake /tmp/carplay_bt_probe
}

run_install_prep() {   # carplay_install_prep: DSI calls (Wi-Fi AP, Bluetooth list, persistence flush)
    PREP_BIN=
    [ "$(uname -s 2>/dev/null)" = QNX ] || return 1
    for c in /mnt/app/root/hooks/carplay_install_prep "$RES/wireless/hooks/carplay_install_prep"; do
        [ -x "$c" ] && { PREP_BIN=$c; break; }
    done
    [ -n "$PREP_BIN" ] || return 1
    LD_LIBRARY_PATH=/mnt/app/eso/lib:/eso/lib:/mnt/app/usr/lib:/mnt/app/armle/lib:/mnt/app/armle/usr/lib \
        IPL_CONFIG_DIR=/mnt/system/etc/eso/production \
        "$PREP_BIN" "$@"
}

clear_stock_carplay_persistence() {
    # Empty stock TerminalMode StreamableStorageContainer (namespace=1008, key=1) and the stock
    # smartphone_integrator uniqueIDs blob (1303:10), as upstream: the phones offer CarPlay again.
    dpw=/mnt/app/eso/bin/dumb_persistence_writer
    [ -x "$dpw" ] || dpw=/eso/bin/dumb_persistence_writer
    [ -x "$dpw" ] || { echo "  WARN dumb_persistence_writer not found; stock CarPlay device list kept"; return 1; }
    ok=0
    LD_LIBRARY_PATH=/mnt/app/eso/lib:/eso/lib:/mnt/app/usr/lib:/mnt/app/armle/lib:/mnt/app/armle/usr/lib \
        IPL_CONFIG_DIR=/mnt/system/etc/eso/production \
        "$dpw" --flush -t blob 1008 1 000000005842f6d90000000100000000 || ok=1
    LD_LIBRARY_PATH=/mnt/app/eso/lib:/eso/lib:/mnt/app/usr/lib:/mnt/app/armle/lib:/mnt/app/armle/usr/lib \
        IPL_CONFIG_DIR=/mnt/system/etc/eso/production \
        "$dpw" --version-tag smartphone_integration_v0.1 --flush -t blob 1303 10 00 || ok=1
    return $ok
}

# The first wireless install clears the phone pairings, as upstream does: an iPhone paired
# before the Bluetooth graft has no CarPlay record of this unit and is not offered wireless
# CarPlay until it pairs again.  A file named keep_pairings next to custom.sh or in the
# carplay/ folder skips this; reset_pairings forces it on a later install.
prepare_wireless_and_flush() {
    if [ "$1" = 1 ]; then
        mkdir -p "$WIRELESS_PAIRING_DIR" && chmod 700 "$WIRELESS_DIR" "$WIRELESS_PAIRING_DIR"
        wipe_wireless_pairings
        if clear_stock_carplay_persistence; then echo "  cleared the stock CarPlay device list"
        else echo "  WARN stock CarPlay device list not fully cleared"; fi
        if run_install_prep --timeout 5000 --reset-bt 1; then
            echo "  cleared the Bluetooth paired device list (pair the iPhone again)"
        else
            echo "  WARN could not clear Bluetooth devices automatically (delete the MMI from the iPhone and pair again)"
        fi
    fi
    if run_install_prep --timeout 5000 --enable-wifi 1; then
        echo "  enabled the MMI Wi-Fi hotspot (access point)"
        w_i=0
        while [ ! -r /tmp/uaputl.cfg ] && [ "$w_i" -lt 8 ]; do sleep 1; w_i=$((w_i + 1)); done
    else
        echo "  WARN could not enable the Wi-Fi hotspot; switch it on in the MMI"
    fi
    run_install_prep --timeout 8000 --flush-db 1 && echo "  flushed the persistence database"
    if [ -x /mnt/app/root/hooks/wireless_autoconf ] && [ -r /tmp/uaputl.cfg ] && \
       [ -r /mnt/persist/var/fw/persistence.sqlite ] && [ "$(uname -s 2>/dev/null)" = QNX ]; then
        LD_LIBRARY_PATH=/mnt/app/eso/lib:/eso/lib:/mnt/app/usr/lib:/mnt/app/armle/lib:/mnt/app/armle/usr/lib \
            /mnt/app/root/hooks/wireless_autoconf \
            --db /mnt/persist/var/fw/persistence.sqlite --uaputl-cfg /tmp/uaputl.cfg \
            --install-cache --output "$WIRELESS_ENV" && echo "  cached the access point settings"
    fi
    return 0
}

echo "custom.sh: CarPlay $ACTION"
echo "Remounting app and system read-write..."
mount -uw /mnt/app    2>/dev/null || true
mount -uw /mnt/system 2>/dev/null || true

# Payload as "source|destination" lines (/tmp is /dev/shmem: no directories there).
LIST=/tmp/carplay_files.$$
# Staged files as "temporary|destination" lines.
STAGE=/tmp/carplay_staged.$$
list_payload "$LIST" || exit 1

# Before anything went live: remove what was staged and prepared. The unit is as it was.
abort_install() {
    if [ -f "$STAGE" ]; then
        while IFS='|' read -r tmp dest; do rm -f "$tmp"; done < "$STAGE"
    fi
    rm -f "$STAGE" "$LIST" "$CFG.carplay-new.$$" "$CFG.carplay-gal.$$" "$DIO.carplay-new.$$"
    echo "FAILED (install): nothing was replaced on the unit."
    exit 1
}
# A rename failed after others had gone live (on one file system it should not happen).
partial_install() {
    if [ -f "$STAGE" ]; then
        while IFS='|' read -r tmp dest; do rm -f "$tmp"; done < "$STAGE"
    fi
    rm -f "$STAGE" "$CFG.carplay-new.$$" "$DIO.carplay-new.$$"
    sync
    echo "FAILED (install): partly installed. Run the install again, or uninstall, before rebooting."
    exit 1
}

case $ACTION in
install)
    # 1. Copy every file next to its destination. Nothing is live yet.
    : > "$STAGE" || { echo "FAILED create $STAGE"; rm -f "$LIST"; exit 1; }
    idx=0
    while IFS='|' read -r f dest; do
        dir=${dest%/*}
        mkdir -p "$dir" || { echo "FAILED mkdir $dir"; abort_install; }
        idx=$((idx+1))
        tmp=$dest.carplay-new.$$.$idx
        printf '%s|%s\n' "$tmp" "$dest" >> "$STAGE"   # listed first, so an abort removes a partial copy
        cp -p "$f" "$tmp" || { echo "FAILED copy $f"; abort_install; }
        chmod $(mode_for "$dest") "$tmp" || { echo "FAILED chmod $tmp"; abort_install; }
    done < "$LIST"
    rm -f "$LIST"
    # 2. Both config edits, into temporary files next to the live ones.
    patch_json || abort_install
    patch_dio || abort_install
    # 3. Go live: renames only.
    while IFS='|' read -r tmp dest; do
        mv -f "$tmp" "$dest" || { echo "FAILED activate $dest"; partial_install; }
        echo "  $dest"
    done < "$STAGE"
    rm -f "$STAGE"
    commit_configs || partial_install
    # M.I.B.'s "NavActiveIgnore" (navignore_audi/_vw.jar, installed as NavActiveIgnore.jar)
    # replaces org.dsi.ifc.carplay.AppState so getAppStateID()/getOwner() always return 0:
    # the HMI no longer sees which resources CarPlay owns, which our lifecycle relies on.
    # Not ours and not stock: removed, no backup.
    for j in NavActiveIgnore.jar navignore_audi.jar navignore_vw.jar; do
        j=$JARS/$j
        [ -e "$j" ] || continue
        if rm -f "$j"; then echo "  removed $j (M.I.B. NavActiveIgnore conflicts with CarPlay app state)"
        else echo "  WARN could not remove $j"; fi
    done
    # 1.5 opt-in files that 1.6 no longer reads (key frame on demand and the Android Auto turn
    # card are on by default now, each with an *_off file).
    for m in aa_cluster.keyframe_refocus aa_cluster.turncard; do
        m=/mnt/app/root/$m
        [ -e "$m" ] && rm -f "$m" && echo "  removed $m (1.5 setting, no longer read)"
    done
    patch_displaymanager
    sync
    # 4. Wireless CarPlay (optional; wired CarPlay above is already complete).
    WIRELESS_WARN=
    if [ -f "$RES/wireless/manifest.json" ]; then
        echo "Wireless CarPlay:"
        FRESH_WIRELESS=0
        [ -e "$BT_BIN.carplay-stock" ] || FRESH_WIRELESS=1
        if ! patch_wireless; then
            WIRELESS_WARN=1
            if [ "$WIRELESS_MUTATED" = 1 ]; then
                echo "  wireless CarPlay NOT installed; undoing its partial changes"
                KEEP_PERSIST=0
                [ "$FRESH_WIRELESS" = 0 ] && KEEP_PERSIST=1
                rollback_wireless "$KEEP_PERSIST" || true
            else
                echo "  wireless CarPlay preflight FAILED; existing unit files left untouched"
            fi
            WIRELESS_ACTIVE=0
        fi
        if [ "$WIRELESS_ACTIVE" = 1 ]; then
            patch_pf_wireless
            WANT_RESET=$FRESH_WIRELESS
            for m in "$D/keep_pairings" "$D/keep_pairings.txt" "$RES/keep_pairings" "$RES/keep_pairings.txt"; do
                [ -e "$m" ] && WANT_RESET=0
            done
            for m in "$D/reset_pairings" "$D/reset_pairings.txt" "$RES/reset_pairings" "$RES/reset_pairings.txt"; do
                [ -e "$m" ] && WANT_RESET=1
            done
            prepare_wireless_and_flush "$WANT_RESET"
            sync
            echo "  waiting ${CARPLAY_SAVE_WAIT:-20}s for the file system and persistence to commit..."
            sleep "${CARPLAY_SAVE_WAIT:-20}"   # host tests set 0
            [ "$WANT_RESET" = 1 ] && { wipe_wireless_pairings || true; }
            sync; sync
        fi
    fi
    if [ -n "$WIRELESS_WARN" ]; then
        echo "DONE (install), wired CarPlay only: wireless CarPlay FAILED (see above). Reboot the HU to load."
    elif [ -n "$AA_WARN" ]; then
        echo "DONE (install), but no Android Auto cluster map (WARN above). Reboot the HU to load."
    else
        echo "DONE (install). Reboot the HU to load."
    fi
    ;;
uninstall)
    # Restore in-place patched configs first; keep wrapper scripts intact if restore fails.
    restore_fail=0
    for orig in "$CFG" "$DIO"; do
        bak=$orig.carplay-stock
        [ -e "$bak" ] || continue
        if mv -f "$bak" "$orig"; then
            echo "  restored $orig"
        else
            echo "  FAILED restore $orig"
            restore_fail=1
        fi
    done
    if [ "$restore_fail" != 0 ]; then
        rm -f "$LIST"
        sync
        echo "FAILED (uninstall): could not restore stock config(s); wrapper scripts left intact."
        exit 1
    fi
    if [ -f "$CFG" ] && { grep -q 'carplay_startup\.sh' "$CFG" || grep -q 'aa_startup\.sh' "$CFG"; }; then
        rm -f "$LIST"
        sync
        echo "FAILED (uninstall): $CFG still references carplay_startup.sh or aa_startup.sh; wrapper scripts left intact."
        exit 1
    fi
    while IFS='|' read -r f dest; do
        rm -f "$dest"
    done < "$LIST"
    rm -f "$LIST"
    # Wireless: the stock SI first (its launcher points into si-wireless), then the rest.
    uninstall_wireless_status=0
    if [ -e "$SI_BIN.carplay-stock" ]; then
        if mv -f "$SI_BIN.carplay-stock" "$SI_BIN"; then
            echo "  restored $SI_BIN"
        else
            echo "  ERROR could not restore $SI_BIN; keeping $SI_WIRELESS_DIR intact"
            uninstall_wireless_status=1
        fi
    fi
    if [ -e "$SI_BIN.carplay-stock" ] || is_live_si_launcher "$SI_BIN"; then
        echo "  ERROR $SI_BIN is still the wireless launcher or stock backup remains; keeping $SI_WIRELESS_DIR intact"
        uninstall_wireless_status=1
    else
        uninstall_wireless
    fi
    if [ -e "$WIFI_SO.carplay-stock" ]; then
        if mv -f "$WIFI_SO.carplay-stock" "$WIFI_SO"; then
            echo "  restored $WIFI_SO"
        else
            echo "  ERROR could not restore $WIFI_SO"
            uninstall_wireless_status=1
        fi
    fi
    if [ -e "$DM_LIB.carplay-stock" ]; then
        if mv -f "$DM_LIB.carplay-stock" "$DM_LIB"; then
            echo "  restored $DM_LIB"
        else
            echo "  ERROR could not restore $DM_LIB"
            uninstall_wireless_status=1
        fi
    fi
    for profile in $PROFILES; do
        s=/mnt/system/etc/$profile
        if [ -e "$s.carplay-stock" ]; then
            mv -f "$s.carplay-stock" "$s" || { echo "  ERROR could not restore $s"; uninstall_wireless_status=1; }
        fi
    done
    # renderer GL program-binary cache (common/gl_program_cache.h)
    rm -rf /mnt/persist/var/app/luka_carplay_maneuver
    sync
    if [ "$uninstall_wireless_status" != 0 ]; then
        echo "FAILED (uninstall): could not restore all wireless stock binaries/configs."
        exit 1
    fi
    echo "DONE (uninstall). Reboot the HU."
    ;;
*)
    rm -f "$LIST"
    echo "usage: custom.sh [install|uninstall]"; exit 2
    ;;
esac
