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
#       * deva-ctrl-qc.so (+ Speaker_cal.acdb for 5.1.2) - multichannel audio driver patch,
#                                       only with an external amplifier (Spatial Audio stage)
# No CRC gymnastics. All or nothing: every file is copied next to its
# destination and both configs are edited into temporary files first; only when all of
# that worked does anything go live, by renames. A failure before that replaces nothing.
# The HMI jar replaces whole stock classes, so each firmware family has its own. The unit's
# firmware train (RCC E2P) selects it; a train that cannot be read or has no jar installs nothing.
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
        carplay_hook.jar|carplay_hook_cn.jar) echo "$JARS/$1" ;;         # one per firmware family
        libaltscreen111_mhi2q.so|altscreen_render) echo "$HOOKS/$1" ;;  # optional AltScreen
        libaa_cluster_hook.so|aa_startup.sh) echo "$HOOKS/$1" ;;          # optional Android Auto
        nav_boost) echo "$HOOKS/$1" ;;                                   # optional power-on navigation boost
        libcarplay_apac.so|scene_masknet_c.bin) echo "$HOOKS/$1" ;;      # optional Spatial Audio decoder, UpMix net
        carplay_badge_20.png|carplay_badge_51.png|carplay_dolby_atmos.png)
            echo "/mnt/app/eso/hmi/lsd/images/$1" ;;                     # optional audio format badges
        2199999.png) echo "/mnt/app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh/$1" ;;  # optional PDC OPS background over CarPlay
        *) return 1 ;;
    esac
}
# Optional assets. Present => installed; absent => skipped, base RGI install
# unaffected. AltScreen (cluster VIDEO renderer + CarPlay hook, see
# docs/deploy/altscreen-mhi2q.md) and Android Auto (gal launcher + cluster hook,
# see docs/android-auto/overview.md).
AUDIO_ASSETS="libcarplay_apac.so scene_masknet_c.bin carplay_badge_20.png carplay_badge_51.png carplay_dolby_atmos.png"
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
# backup_fresh <file> <backup>: replace an older backup (temporary file + rename). On disk before the
# rename: a power cut must not leave half a backup, which uninstall would then restore.
backup_fresh() {
    cp -p "$1" "$2.carplay-new.$$" && sync && mv -f "$2.carplay-new.$$" "$2" \
        || { rm -f "$2.carplay-new.$$"; echo "FAILED backup $2"; return 1; }
}

# The release assets, dropped flat into carplay/.  All or nothing: a partly copied
# release would pair a new carplay_startup.sh with an old monitor, so it stops here.
# JAVA_JAR is added only on install. Uninstall removes both variants without reading E2P.
FLAT_ASSETS="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh
carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh"

# Payload as "source|destination" lines into $1.  Flat assets are checked by name,
# never by walking the card.  The optional root/ tree needs find: QNX fs-dos cannot
# stat ".." inside the folders of some FAT cards, so find reports
# "./dir/..: Filename too long" and exits 1 although the list is complete.  Tolerate
# exactly that error; anything else (or an empty list) still fails.
list_payload() {
    : > "$1" || { echo "FAILED create $1"; return 1; }
    missing=
    for a in $FLAT_ASSETS $JAVA_JAR; do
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
            case $f in
                */._*|*/.DS_Store) continue ;;   # macOS junk from a Mac-written card
                */carplay_hook.jar|*/carplay_hook_cn.jar)
                    [ "/${f#./}" = "$JARS/$JAVA_JAR" ] || continue ;;
            esac
            printf '%s|%s\n' "$ROOT/${f#./}" "/${f#./}"
        done < "$1.tree" >> "$1"
        rm -f "$1.tree" "$1.err"
    fi
    [ -s "$1" ] || { echo "no payload in $RES (release files or root/ tree)"; rm -f "$1"; return 1; }
    # A tree can override the flat copy. Check the actual source J9 will get before
    # removing a previous installation's jar, even if the tree has no jars at all.
    if [ "$ACTION" = install ]; then
        jar_src=
        while IFS='|' read -r src dest; do
            [ "$dest" != "$JARS/$JAVA_JAR" ] || jar_src=$src
        done < "$1"
        [ -n "$jar_src" ] || {
            echo "FAILED release incomplete, missing in $ROOT: $JAVA_JAR"; rm -f "$1"; return 1; }
        [ -s "$jar_src" ] || { echo "FAILED empty HMI jar $jar_src"; rm -f "$1"; return 1; }
    fi
    # Stage metadata with the payload. A VERSION file alone is never a release.
    if [ -s "$RES/VERSION" ]; then
        printf '%s|%s\n' "$RES/VERSION" "$HOOKS/carplay.version" >> "$1" || return 1
    fi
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
#   app list and icons      sent 0xAD00 0xAD02 0xAD03     received 0xAD01 0xAD04
#   vehicle status           sent 0xA101*                  received 0xA100* 0xA102*
DIO_SENT_IDS="0x5000 0x5002 0xAE00 0xAE02 0xFFFB 0x4154 0x4157 0x415A 0x415B 0x415C 0x415D 0x415F 0x4160 0x4170 0x5200 0x5203 0xA101 0xAD00 0xAD02 0xAD03"
DIO_RECV_IDS="0x5001 0xAE01 0xFFFA 0xFFFC 0x4155 0x4158 0x4171 0x5201 0x5202 0x5204 0xA100 0xA102 0xAD01 0xAD04"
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
    for f in $WIRELESS_HOOKS airplay210.profile; do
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
    AIRPLAY_PROFILE=/tmp/carplay_airplay210.$$.profile
    "$mp" -X heapsize=16M "$RES/wireless_install.py" check-airplay "$AIRPLAY_LIB" "$AIRPLAY_PROFILE"; rc=$?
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
    install_one "$AIRPLAY_PROFILE" /mnt/app/root/hooks/airplay210.profile 644 || { rm -f "$BT_BIN.carplay-new"; return 1; }
    rm -f "$AIRPLAY_PROFILE"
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

# ==== Spatial Audio, Dolby Atmos and UpMix (luka-dev hook/audio) ==========================
# Optional stage, run before activating the wired payload, for a release that carries binpatch.py.
# The hook processes samples only on an external amplifier (Bang & Olufsen / Bose) with the
# 6-channel deva-ctrl-qc.so patch (8-channel + Speaker_cal.acdb on a B&O J525 flashed with
# upstream's 5.1.2 firmware, which leaves /HBpersistence/SWDL/amp_512).  This stage records the
# result on the AUDIO_AMP_MODE line of $AUDIO_ENV; carplay_startup.sh and the MMI derive
# everything from it (no file = stock).  Unlike upstream, the driver of an internal amplifier
# stays stock: it has no 5.1 path, and its 24 kHz voice / 48 kHz navigation formats come only
# with the patch.  binpatch.py (upstream's, run under M.I.B.'s MicroPython) finds every patch
# site by its stock bytes; a driver it does not know stays stock.  Uninstall restores
# deva-ctrl-qc.so and Speaker_cal.acdb from *.carplay-stock.
# BEGIN shared run lock (both mods must work from custom.sh alone)
# One install or uninstall at a time: clean_leftovers would delete the other one's files. The lock
# is a directory in RAM, so a power cut never leaves it behind. Not /tmp: that is /dev/shmem on the
# unit, which has no directories. The unit has no rmdir either. Without a RAM disk there is no lock
# and no cleanup, and the run goes on as before.
RUN_DIR=${CARPLAY_RUN_DIR:-/ramdisk}
RUN_LOCK=$RUN_DIR/carplay_installer.lock
RUN_LOCKED=0
RUN_RECLAIM=0
run_unlock() {
    [ "$RUN_RECLAIM" = 1 ] && rm -rf "$RUN_LOCK.reclaim"
    [ "$RUN_LOCKED" = 1 ] && rm -rf "$RUN_LOCK"
    RUN_RECLAIM=0; RUN_LOCKED=0
}
run_busy() {
    echo "FAILED: another CarPlay install or uninstall is still running. Nothing was changed."
    echo "If none is, restart the unit and run this again."
    return 1
}
single_run() {
    [ -d "$RUN_DIR" ] && [ -w "$RUN_DIR" ] || return 0
    trap 'run_unlock' 0
    trap 'run_unlock; exit 129' 1
    trap 'run_unlock; exit 130' 2
    trap 'run_unlock; exit 143' 15
    run_try=0
    while ! mkdir "$RUN_LOCK" 2>/dev/null; do
        [ -d "$RUN_LOCK" ] || return 0
        run_pid=$(cat "$RUN_LOCK/pid" 2>/dev/null)
        if [ -n "$run_pid" ]; then
            kill -0 "$run_pid" 2>/dev/null && { run_busy; return 1; }
            # Left by a killed run. Only one waiting run may take it over.
            if mkdir "$RUN_LOCK.reclaim" 2>/dev/null; then
                RUN_RECLAIM=1
                [ "$(cat "$RUN_LOCK/pid" 2>/dev/null)" = "$run_pid" ] && rm -rf "$RUN_LOCK"
                rm -rf "$RUN_LOCK.reclaim"
                RUN_RECLAIM=0
            fi
        fi
        run_try=$((run_try+1))
        [ "$run_try" -lt 5 ] || { run_busy; return 1; }
        sleep 1
    done
    RUN_LOCKED=1
    echo $$ > "$RUN_LOCK/pid" || { run_unlock; return 0; }
}
# Temporary files of a run that lost power: they carry our own suffixes, and no installed file or
# stock backup does. The previous copy of an audio file goes only while a file is live in its place.
# A left Wi-Fi driver lock would fail every later install.
clean_leftovers() {
    [ "$RUN_LOCKED" = 1 ] || return 0
    for d in /mnt/app/root /mnt/app/root/hooks /mnt/app/root/si-wireless /mnt/app/eso/bin/apps \
             /mnt/app/eso/hmi/lsd/jars /mnt/app/eso/hmi/lsd/images /mnt/app/eso/hmi/lsd/images/HMIEarlyAppsEvoHigh \
             /mnt/app/armle/lib/dll /mnt/system/etc /mnt/system/etc/boot /mnt/system/etc/eso/production \
             /mnt/system/etc/acdb/mmx2_8064; do
        for left in "$d"/*.carplay-new "$d"/*.carplay-new.* "$d"/*.carplay-gal.* "$d"/*.carplay-tmp.* "$d"/*.carplay-rescue.* \
                    "$d"/*.carplay-clean.* "$d"/*.carplay-block.* "$d"/*.carplay-check.* "$d"/*.carplay-scaf.* \
                    "$d"/*.audio-new.*; do
            [ -f "$left" ] || continue
            rm -f "$left" && echo "  removed $left (left by an interrupted run)"
        done
        for left in "$d"/*.audio-prev.*; do
            [ -f "$left" ] && [ -s "${left%.audio-prev.*}" ] || continue
            rm -f "$left" && echo "  removed $left (left by an interrupted run)"
        done
        for left in "$d"/*.carplay-install-lock; do
            [ -d "$left" ] || continue
            rm -rf "$left" && echo "  removed $left (left by an interrupted run)"
        done
    done
    return 0
}
# END shared run lock

# BEGIN shared audio rollback (both mods must work from custom.sh alone)
DEVA_LIB=/mnt/app/armle/lib/dll/deva-ctrl-qc.so
ACDB_FILE=/mnt/system/etc/acdb/mmx2_8064/Speaker_cal.acdb
AUDIO_ENV=/mnt/app/root/hooks/carplay_audio.env

# POSIX cksum includes the byte count. Read through stdin so renames do not
# affect it. These receipts detect firmware replacements, not malicious input.
audio_id() {
    [ -s "$1" ] && [ ! -L "$1" ] || return 1
    sum=$(cksum < "$1") || return 1
    set -- $sum
    [ "$#" -ge 2 ] || return 1
    printf '%s-%s\n' "$1" "$2"
}

# 0 = installed by us with the corresponding backup, 2 = unowned/replaced,
# 1 = our patch is still live but we cannot safely recover it.
# The receipt is renamed before the file it describes. A power cut in between leaves the file of
# the previous receipt live, so that one stays as .carplay-audio-prev until both are in place.
audio_owned() {
    [ -f "$1.carplay-audio" ] || return 2
    current=
    for receipt in "$1.carplay-audio" "$1.carplay-audio-prev"; do
        [ -f "$receipt" ] || continue
        read -r variant installed original < "$receipt" || return 1
        case $1:$variant in
            "$DEVA_LIB":deva|"$DEVA_LIB":deva_512|"$DEVA_LIB":deva_512_gal|"$ACDB_FILE":acdb_512) ;;
            *) echo "FAILED invalid audio receipt for $1"; return 1 ;;
        esac
        current=$(audio_id "$1") || return 1
        [ "$current" != "$installed" ] || break
    done
    [ "$current" = "$installed" ] || return 2
    saved=$(audio_id "$1.carplay-stock") && [ "$saved" = "$original" ] || {
        echo "FAILED missing or changed audio backup for $1"; return 1
    }
}

# Stage next to each destination. Keep the previous pair and policy until
# every rename succeeds, including across /mnt/app and /mnt/system.
audio_begin() { audio_targets=; audio_drop=; }
audio_stage() {
    [ -s "$1" ] && [ ! -L "$2" ] || return 1
    audio_targets="$audio_targets $2"
    cp -p "$1" "$2.audio-new.$$" && chmod "$3" "$2.audio-new.$$" || return 1
    if [ -e "$2" ]; then
        [ -f "$2" ] && cp -p "$2" "$2.audio-prev.$$" || return 1
    fi
}
audio_cancel() {
    for f in $audio_targets; do rm -f "$f.audio-new.$$" "$f.audio-prev.$$"; done
}
audio_commit() {
    applied=
    [ -z "$audio_targets" ] || sync   # the copies are on disk before any rename
    for dest in $audio_targets; do
        if ! mv -f "$dest.audio-new.$$" "$dest"; then
            echo "FAILED activate $dest; rolling back audio"
            for f in $applied; do
                if [ -f "$f.audio-prev.$$" ]; then
                    mv -f "$f.audio-prev.$$" "$f" || {
                        echo "FAILED rollback $f; saved previous copy in $f.audio-prev.$$"; return 1
                    }
                else
                    rm -f "$f" || return 1
                fi
            done
            audio_cancel
            return 1
        fi
        applied="$dest $applied"
    done
    audio_cancel
    for f in $audio_drop; do rm -f "$f" || return 1; done
    return 0
}

# A run cut short after it put the file back, or before it patched it: the backup is the live file.
audio_drop_stock() {
    if [ -e "$1.carplay-stock" ]; then
        saved=$(audio_id "$1.carplay-stock") && [ "$saved" = "$(audio_id "$1")" ] || return 1
    fi
    audio_drop="$audio_drop $1.carplay-stock $1.carplay-audio $1.carplay-audio-prev"
}
audio_stage_restore() {
    audio_owned "$1"; owned=$?
    case $owned in
        0) audio_stage "$1.carplay-stock" "$1" "$2" || return 1
           audio_drop="$audio_drop $1.carplay-stock $1.carplay-audio $1.carplay-audio-prev" ;;
        2) audio_drop_stock "$1" ||
               echo "  WARN $1 unverified or replaced by firmware; leaving it and its backup untouched" ;;
        *) return 1 ;;
    esac
    return 0
}
restore_audio() {
    audio_begin
    audio_stage_restore "$DEVA_LIB" 755 && audio_stage_restore "$ACDB_FILE" 644 ||
        { audio_cancel; return 1; }
    audio_commit
}
# END shared audio rollback

AUDIO_FILES="$HOOKS/libcarplay_apac.so $HOOKS/scene_masknet_c.bin /mnt/app/eso/hmi/lsd/images/carplay_badge_20.png
/mnt/app/eso/hmi/lsd/images/carplay_badge_51.png /mnt/app/eso/hmi/lsd/images/carplay_dolby_atmos.png"

# Bytes of an RCC E2P read ("0xADDR b0 b1 ..." lines), one per line; empty on any failure.
e2p_bytes() {
    out=/tmp/carplay_e2p.$$
    $1 > "$out" 2>/dev/null &
    p=$!; i=0
    while kill -0 $p 2>/dev/null && [ $i -lt 10 ]; do sleep 1; i=$((i+1)); done
    if kill -0 "$p" 2>/dev/null; then
        kill "$p" 2>/dev/null
        rm -f "$out"; return 1
    fi
    wait "$p" 2>/dev/null || { rm -f "$out"; return 1; }
    first=1
    while read -r addr rest || [ -n "$addr" ]; do
        case $addr in 0x*|0X*) ;; *) continue ;; esac
        if [ "$first" = 1 ] && [ -n "${2:-}" ]; then
            address=${addr%:}; address=${address#??}
            while [ "${address#0}" != "$address" ]; do address=${address#0}; done
            case $address in $2) first=0 ;; *) break ;; esac
        fi
        for tok in $rest; do
            while [ -n "$tok" ]; do
                b=${tok%"${tok#??}"}; tok=${tok#??}
                case $b in [0-9a-fA-F][0-9a-fA-F]) echo "$b" ;; *) break ;; esac
            done
        done
    done < "$out"
    rm -f "$out"
}

# Coding byte 0xFC: 02 = Sound_System 2 (external amplifier), 01 = internal.
E2P_AMP_READ=${E2P_AMP_READ:-"on -f rcc /usr/apps/modifyE2P r FC 1"}
read_amp() {
    set -- $(e2p_bytes "$E2P_AMP_READ")
    case ${1:-} in 02) AMP=external ;; 01) AMP=internal ;; *) AMP=unknown ;; esac
}

# ---- car name for the iPhone (upstream #237) --------------------------------------
# 5F coding bytes 0..2 at E2P 0xF1: brand (1 = Audi) | generation, class | supplement (5 = S, 6 = RS),
# derivate. Fails when it cannot be read. CAR_NAME stays empty for a car not listed: the iPhone then
# shows "Audi".
E2P_CAR_READ=${E2P_CAR_READ:-"on -f rcc /usr/apps/modifyE2P r F1 3"}
CAR_FILE=$HOOKS/vehicle_name
read_car_name() {
    CAR_NAME=
    set -- $(e2p_bytes "$E2P_CAR_READ" '[fF]1')
    [ $# = 3 ] || return 1
    [ "${1#?}" = 1 ] || return 0
    case "${2#?}:${2%?}:${3#?}:${3%?}" in   # class:generation:derivate:supplement
        2:7:6:5)                         CAR_NAME="Audi SQ2" ;;
        2:7:6:*)                         CAR_NAME="Audi Q2" ;;
        3:3:4:5|3:3:5:5)                 CAR_NAME="Audi TTS" ;;
        3:3:4:6|3:3:5:6)                 CAR_NAME="Audi TT RS" ;;
        3:3:4:*|3:3:5:*)                 CAR_NAME="Audi TT" ;;
        3:7:0:5|3:7:1:5|3:7:3:5|3:7:5:5) CAR_NAME="Audi S3" ;;
        3:7:0:6|3:7:1:6|3:7:3:6|3:7:5:6) CAR_NAME="Audi RS3" ;;
        3:7:0:*|3:7:1:*|3:7:3:*|3:7:5:*) CAR_NAME="Audi A3" ;;
        3:*:6:5)                         CAR_NAME="Audi SQ3" ;;
        3:*:6:6)                         CAR_NAME="Audi RS Q3" ;;
        3:*:6:*)                         CAR_NAME="Audi Q3" ;;
        4:2:6:5)                         CAR_NAME="Audi SQ5" ;;
        4:2:6:*)                         CAR_NAME="Audi Q5" ;;
        4:9:1:5|4:9:2:5)                 CAR_NAME="Audi S4" ;;
        4:9:1:6|4:9:2:6)                 CAR_NAME="Audi RS4" ;;
        4:9:1:*|4:9:2:*)                 CAR_NAME="Audi A4" ;;
        4:9:3:5|4:9:4:5|4:9:5:5)         CAR_NAME="Audi S5" ;;
        4:9:3:6|4:9:4:6|4:9:5:6)         CAR_NAME="Audi RS5" ;;
        4:9:3:*|4:9:4:*|4:9:5:*)         CAR_NAME="Audi A5" ;;
        5:*:1:5|5:*:2:5)                 CAR_NAME="Audi S6" ;;
        5:*:1:6|5:*:2:6)                 CAR_NAME="Audi RS6" ;;
        5:*:1:*|5:*:2:*)                 CAR_NAME="Audi A6" ;;
        5:*:3:5)                         CAR_NAME="Audi S7" ;;
        5:*:3:6)                         CAR_NAME="Audi RS7" ;;
        5:*:3:*)                         CAR_NAME="Audi A7" ;;
        6:*:*:5)                         CAR_NAME="Audi S8" ;;
        6:*:*:*)                         CAR_NAME="Audi A8" ;;
        7:2:4:*|7:2:5:*)                 CAR_NAME="Audi R8" ;;
        7:3:6:5)                         CAR_NAME="Audi SQ7" ;;
        7:3:6:*)                         CAR_NAME="Audi Q7" ;;
        7:3:3:5)                         CAR_NAME="Audi SQ8" ;;
        7:3:3:6)                         CAR_NAME="Audi RS Q8" ;;
        7:3:3:*)                         CAR_NAME="Audi Q8" ;;
    esac
    return 0
}
save_car_name() {   # never fails the install: without the file the name is "Audi"
    if ! read_car_name; then   # an update keeps the name it read before
        echo "  car name for the iPhone: coding not readable, left as it was"
    elif [ -z "$CAR_NAME" ]; then
        rm -f "$CAR_FILE"
        echo "  car name for the iPhone: Audi (model not recognized)"
    elif echo "$CAR_NAME" > "$CAR_FILE.carplay-new.$$" && chmod 644 "$CAR_FILE.carplay-new.$$" &&
            mv -f "$CAR_FILE.carplay-new.$$" "$CAR_FILE"; then
        echo "  car name for the iPhone: $CAR_NAME"
    else
        rm -f "$CAR_FILE.carplay-new.$$"
        echo "  WARN could not save the car name"
    fi
    return 0
}

# ---- firmware train: which HMI jar fits this unit ------------------------------
# E2P 0x3A0 holds the train as ASCII, e.g. MHI2Q_CN_AUG22_K1004 (platform_region_brand_version).
E2P_TRAIN_READ=${E2P_TRAIN_READ:-"on -f rcc /usr/apps/modifyE2P r 3A0 19"}
FW_MARK=/tmp/carplay_unlisted_fw
hex_digit() {   # $1 = one hex digit -> HEX (pdksh and dash share no hex arithmetic syntax)
    case $1 in
        [0-9]) HEX=$1 ;; [aA]) HEX=10 ;; [bB]) HEX=11 ;; [cC]) HEX=12 ;;
        [dD]) HEX=13 ;; [eE]) HEX=14 ;; *) HEX=15 ;;
    esac
}
read_train() {   # TRAIN, empty when it cannot be read
    TRAIN=
    for byte in $(e2p_bytes "$E2P_TRAIN_READ" '3[aA]0'); do
        hex_digit "${byte%?}"; code=$((HEX*16)); hex_digit "${byte#?}"; code=$((code+HEX))
        if { [ $code -ge 48 ] && [ $code -le 57 ]; } || { [ $code -ge 65 ] && [ $code -le 90 ]; } \
            || { [ $code -ge 97 ] && [ $code -le 122 ]; } || [ $code = 95 ]; then
            TRAIN=$TRAIN$(printf "\\$((code/64))$((code/8%8))$((code%8))")
        elif [ -n "$TRAIN" ]; then break
        fi
    done
}
# Region -> jar. The stock classes we replace are the same on ER, US, JP and KR; CN differs.
# Keep in step with scripts/audit_java_variants.sh.
java_jar() {
    case $1 in
        ER|US|JP|KR) echo carplay_hook.jar ;;
        CN)          echo carplay_hook_cn.jar ;;
    esac
}
# Trains whose HMI classes were compared with the jar's, or that already run it in cars.
train_checked() {
    case $TRAIN in
        MHI2Q_ER_AUG22_P5152|MHI2Q_ER_AUG22_P5092|MHI2Q_US_AUG22_P5087|MHI2Q_JP_AUG22_P1017) return 0 ;;
        MHI2Q_KR_AUG22_P1201|MHI2Q_CN_AUG22_K1004|MHI2Q_CN_AUG22_P1301|MHI2Q_CN_AUG22_P1404) return 0 ;;
    esac
    return 1
}
# Sets JAVA_JAR. A jar built for another HMI leaves the MMI on the boot logo, so: no train or
# no jar for it = no install; a train nobody checked = a second run to confirm.
check_firmware() {
    read_train
    [ -n "$TRAIN" ] || {
        echo "FAILED: could not read the firmware version. Nothing was changed; reboot and try again."; return 1; }
    echo "Firmware: $TRAIN"
    # A partial read must never become an unlisted train that a retry can confirm.
    case $TRAIN in
        MHI2Q_[A-Z][A-Z]_AU[A-Z][0-9][0-9]_[A-Z][0-9][0-9][0-9][0-9]) ;;
        *) echo "FAILED: this release is for Audi MHI2Q firmware only. Nothing was changed."; return 1 ;;
    esac
    region=${TRAIN#MHI2Q_}; region=${region%%_*}
    JAVA_JAR=$(java_jar "$region")
    [ -n "$JAVA_JAR" ] || {
        echo "FAILED: no HMI classes for region $region in this release. Nothing was changed."; return 1; }
    if train_checked; then
        [ "$region" != CN ] || echo "  NOTE: support for Chinese firmware is experimental, not yet tested in a car"
        return 0
    fi
    [ "$(cat "$FW_MARK" 2>/dev/null)" = "$TRAIN" ] && { echo "  WARN unlisted firmware, confirmed by the second run"; return 0; }
    echo "$TRAIN" > "$FW_MARK"
    echo "STOPPED: this release was not checked against $TRAIN. Nothing was changed."
    echo "  If its HMI differs, the MMI stays on the boot logo and needs the rescue card."
    echo "  Update the MMI to the latest firmware for your region first (see Supported units)."
    echo "  To install anyway, run the install again before the next reboot."
    return 1
}

# Left on RCC by upstream's amp_upgrade_SWUP (B&O J525 5.1.2 firmware).
AMP512_MARKERS=${CARPLAY_AMP512_MARKERS:-"/net/rcc/mnt/efs-persist/SWDL/amp_512 /HBpersistence/SWDL/amp_512"}
has_amp_512_marker() {
    for m in $AMP512_MARKERS; do [ -f "$m" ] && return 0; done
    return 1
}
swdl_reachable() {
    for m in $AMP512_MARKERS; do [ -d "${m%/*}" ] && return 0; done
    return 1
}

# A legacy installation has no receipt. Only adopt its backup if applying
# this patch to the backup reproduces the entire live file byte for byte.
audio_receipt() {
    live_id=$(audio_id "$2") && stock_id=$(audio_id "$3") || return 1
    if audio_owned "$4" && [ "$installed" != "$live_id" ]; then
        audio_stage "$receipt" "$4.carplay-audio-prev" 644 || return 1
    fi
    audio_drop="$audio_drop $4.carplay-audio-prev"
    printf '%s %s %s\n' "$1" "$live_id" "$stock_id" > "$audio_work.id" &&
        audio_stage "$audio_work.id" "$4.carplay-audio" 644
}
binpatch() { "$mp" -X heapsize=8M "$RES/binpatch.py" "$@"; }
audio_probe() {
    rm -f "$audio_work.check"
    binpatch "$1" "$2" "$audio_work.check" >/dev/null 2>&1
}

# Resolve the exact stock source before changing variants. Never use an
# arbitrary .carplay-stock just because a previous installation left it there.
audio_source() {
    source_file=$1
    active_variant=stock
    audio_owned "$1"; owned=$?
    case $owned in
        0) source_file=$1.carplay-stock; active_variant=$variant; return 0 ;;
        1) return 1 ;;
    esac
    for v in $2; do
        audio_probe "$v" "$1"; probe=$?
        if [ "$probe" = 3 ]; then
            if ! audio_probe "$v" "$1.carplay-stock" || ! cmp -s "$audio_work.check" "$1"; then
                echo "FAILED $1 is patched without a matching stock backup"; return 1
            fi
            source_file=$1.carplay-stock
            active_variant=$v
            return 0
        fi
    done
    return 0
}

# $1 = target path, $2 = stock source, $3 = patch name, $4 = mode.
# Only a stock file which the patcher accepts can refresh a stale backup.
stage_patch() {
    rm -f "$audio_work.patch"
    binpatch "$3" "$2" "$audio_work.patch" >/dev/null || return 2
    [ -s "$audio_work.patch" ] || return 1
    if [ "$2" = "$1" ]; then
        audio_stage "$1" "$1.carplay-stock" "$4" || return 1
    fi
    audio_receipt "$3" "$audio_work.patch" "$2" "$1" || return 1
    if ! cmp -s "$audio_work.patch" "$1"; then
        audio_stage "$audio_work.patch" "$1" "$4" || return 1
    fi
    return 0
}

stage_audio_mode() {
    echo "  AUDIO_AMP_MODE=$1"
    printf 'export AUDIO_AMP_MODE=%s\n' "$1" > "$audio_work.env" &&
        audio_stage "$audio_work.env" "$AUDIO_ENV" 644
}

# Only the explicit output package requests this transition. Require the exact
# P5152 reference, existing 5.1.2 upgrade, both receipts and original backups.
audio_matches_sha() {
    [ -s "$1" ] && [ -n "$2" ] || return 1
    digest=$(openssl dgst -sha256 "$1" 2>/dev/null) || return 1
    [ "${digest##* }" = "$2" ]
}
prepare_gal_output() {
    [ "$AMP" = external ] && has_amp_512_marker && find_mp || return 1
    [ -z "$AA_WARN" ] && [ -s "$SI_NEW" ] && grep -q 'aa_startup.sh' "$SI_NEW" || return 1
    [ ! -e /mnt/app/root/aa_cluster.off ] || return 1
    audio_matches_sha "$RES/libaa_cluster_hook.so" "$gal_hook_sha" || return 1
    audio_matches_sha "$RES/scene_masknet_c.bin" 58cdc72f573d4718f6325de8a481ecd904096d8f589372e6de5cb05222d98957 || return 1
    audio_matches_sha /mnt/app/eso/bin/apps/gal a659a9551b139910937539e64d28ac1af95617461e886f3882b7bd2897acc0cf || return 1
    receiver=
    for d in /eso/lib /mnt/app/usr/lib /mnt/app/armle/lib /mnt/app/armle/lib/dll /mnt/app/armle/usr/lib /mnt/app/root/lib-target /mnt/app/eso/lib; do
        if [ -f "$d/libautoreceiver.so" ]; then receiver=$d/libautoreceiver.so; break; fi
    done
    audio_matches_sha "$receiver" 6ef4abea8264ab7787b0ecb3fe278a65488301f703148d0175010f7b228bdaf6 || return 1
    audio_owned "$ACDB_FILE" && [ "$variant" = acdb_512 ] || return 1
    audio_matches_sha "$ACDB_FILE" 59408929d2449d09b8c7783f9a2792829a965c5d7e56a68e8f5989365dc81877 || return 1
    audio_matches_sha "$ACDB_FILE.carplay-stock" a203ec5c28e689c5db5f2a10aac09596a55a92664c819acffe43a574e3cf9f9b || return 1
    audio_owned "$DEVA_LIB" || return 1
    audio_matches_sha "$DEVA_LIB.carplay-stock" 58dddcabaa94c2fecf989855a6f810ec219926f49669a0ed9482ed629fdc64b9 || return 1
    gal_sha=12d60aba27b68b00cf392bac891e377edefa7d08850616b31cc2632a274bb039
    case $variant in
        deva_512)
            audio_matches_sha "$DEVA_LIB" 653c49eca6fd92a20bf4f7b66d7634c4c6a13b835b188c9b9bfd5b69a3349d73 || return 1
            binpatch gal_512 "$DEVA_LIB" "$audio_work.patch" || return 1
            audio_matches_sha "$audio_work.patch" "$gal_sha" || return 1
            audio_receipt deva_512_gal "$audio_work.patch" "$DEVA_LIB.carplay-stock" "$DEVA_LIB" || return 1
            audio_stage "$audio_work.patch" "$DEVA_LIB" 755 || return 1 ;;
        deva_512_gal) audio_matches_sha "$DEVA_LIB" "$gal_sha" || return 1 ;;
        *) return 1 ;;
    esac
    echo "  Wired Android Auto 5.1.2 output trial, external_512"
    printf 'export AUDIO_AMP_MODE=external_512\n# AA_OUTPUT=8\n' > "$audio_work.env" &&
        audio_stage "$audio_work.env" "$AUDIO_ENV" 644
}

prepare_audio() {
    read_amp
    if [ -n "$gal_hook_sha" ]; then
        prepare_gal_output || { echo "FAILED Android Auto output requires the matched P5152 and installed J525 5.1.2 profile"; return 1; }
        return 0
    fi
    if ! find_mp || [ ! -s "$DEVA_LIB" ]; then
        if [ -f "$DEVA_LIB.carplay-audio" ] && grep -q '^deva_512_gal ' "$DEVA_LIB.carplay-audio"; then
            echo "FAILED need MicroPython and the audio driver to remove the Android Auto output trial"
            return 1
        fi
        echo "  WARN no MicroPython or audio driver; keeping stock audio policy"
        stage_audio_mode stock; return $?
    fi
    audio_source "$DEVA_LIB" "deva_512 deva" || return 1
    driver_src=$source_file; driver_live=$active_variant
    # Return from the trial by rebuilding the CarPlay-only profile from stock.
    [ "$driver_live" != deva_512_gal ] || driver_live=deva_512
    if [ "$AMP" != external ]; then
        case $driver_live in
            stock) echo "  $DEVA_LIB left stock ($AMP amplifier: no 5.1 path)"
                   stage_audio_mode stock; return $? ;;
            deva)  # Keep a verified existing rate upgrade without enabling surround.
                   audio_receipt deva "$DEVA_LIB" "$driver_src" "$DEVA_LIB" &&
                       stage_audio_mode internal; return $? ;;
            deva_512) # Keep an existing matched pair only while hardware is uncertain.
                   if [ "$AMP" != unknown ] || { swdl_reachable && ! has_amp_512_marker; }; then
                       echo "FAILED 8ch driver present but amplifier upgrade not confirmed"; return 1
                   fi ;;
            *) return 1 ;;
        esac
    fi
    if has_amp_512_marker || { [ "$driver_live" = deva_512 ] && ! swdl_reachable; }; then
        if [ -s "$ACDB_FILE" ]; then
            audio_source "$ACDB_FILE" acdb_512 || return 1
            stage_patch "$ACDB_FILE" "$source_file" acdb_512 644; rc=$?
            if [ "$rc" = 0 ]; then
                stage_patch "$DEVA_LIB" "$driver_src" deva_512 755; rc=$?
                if [ "$rc" = 0 ]; then
                    stage_audio_mode external_512; return $?
                fi
            fi
            [ "$rc" = 2 ] || return 1
            audio_cancel
            audio_begin
        fi
        [ "$driver_live" != deva_512 ] || {
            echo "FAILED cannot verify the existing 8ch driver and calibration"; return 1
        }
        echo "  WARN 5.1.2 unavailable; checking 5.1"
    fi
    stage_patch "$DEVA_LIB" "$driver_src" deva 755; rc=$?
    case $rc in
        0) ;;
        2) [ "$driver_live" = stock ] || {
               echo "FAILED cannot convert the current driver to 6ch"; return 1
           }
           echo "  WARN unrecognized audio driver; leaving it untouched"
           stage_audio_mode stock; return $? ;;
        *) return 1 ;;
    esac
    # A downgrade needs both stock calibration and the six-channel driver.
    if [ "$driver_live" = deva_512 ] || [ -f "$ACDB_FILE.carplay-audio" ]; then
        audio_source "$ACDB_FILE" acdb_512 || return 1
        if [ "$active_variant" = acdb_512 ]; then
            audio_stage "$source_file" "$ACDB_FILE" 644 || return 1
            audio_drop="$audio_drop $ACDB_FILE.carplay-stock $ACDB_FILE.carplay-audio $ACDB_FILE.carplay-audio-prev"
        elif [ "$driver_live" = deva_512 ]; then
            audio_probe acdb_512 "$ACDB_FILE" || return 1
        fi
    fi
    audio_drop_stock "$ACDB_FILE" || :   # nothing to drop, or restored above
    stage_audio_mode external
}

install_audio() {
    audio_work=/tmp/carplay_audio.$$
    audio_begin
    if prepare_audio; then
        audio_commit; result=$?
    else
        audio_cancel; result=1
    fi
    rm -f "$audio_work.check" "$audio_work.patch" "$audio_work.env" "$audio_work.id"
    return "$result"
}

# An explicit build mode handles copying a new release over an older SD card.
# Legacy cards without a mode can have either all six files or none.
audio_count=0
audio_mode=auto
gal_hook_sha=
if [ "$ACTION" = install ] && [ -e "$RES/audio.mode" ]; then
    audio_mode=$(cat "$RES/audio.mode") || exit 1
    case $audio_mode in
        0|1) ;;
        aa-output8-*) gal_hook_sha=${audio_mode#aa-output8-}
            [ "${#gal_hook_sha}" = 64 ] || { echo "FAILED invalid output hook digest"; exit 1; }
            audio_mode=1 ;;
        *) echo "FAILED invalid audio.mode"; exit 1 ;;
    esac
fi
if [ "$audio_mode" != 0 ]; then
    OPTIONAL_ASSETS="$OPTIONAL_ASSETS $AUDIO_ASSETS"
    if [ "$ACTION" = install ]; then
        for a in binpatch.py $AUDIO_ASSETS; do
            [ -e "$RES/$a" ] || continue
            [ -s "$RES/$a" ] && [ -f "$RES/$a" ] || { echo "FAILED empty audio asset $a"; exit 1; }
            audio_count=$((audio_count+1))
        done
        case $audio_mode:$audio_count in
            auto:0|auto:6|1:6) ;;
            *) echo "FAILED incomplete audio stage ($audio_count of 6 files)"; exit 1 ;;
        esac
    fi
fi

echo "custom.sh: CarPlay $ACTION"
JAVA_JAR=
[ "$ACTION" != install ] || check_firmware || exit 1
single_run || exit 1

# Payload as "source|destination" lines (/tmp is /dev/shmem: no directories there).
LIST=/tmp/carplay_files.$$
# Staged files as "temporary|destination" lines.
STAGE=/tmp/carplay_staged.$$
list_payload "$LIST" || exit 1
echo "Remounting app and system read-write..."
mount -uw /mnt/app    2>/dev/null || true
mount -uw /mnt/system 2>/dev/null || true
clean_leftovers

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
    # Complete audio preparation before replacing the running installation.
    if [ "$audio_count" = 6 ]; then
        echo "Audio (Spatial Audio, UpMix):"
        install_audio || { echo "FAILED audio setup"; abort_install; }
    else
        restore_audio || { echo "FAILED restore stock audio"; abort_install; }
    fi
    sync   # the copies are on disk before any rename: a power cut leaves old or new files, never halves
    # 3. Go live: renames only. First the jar of another firmware family: j9 would load both.
    for j in carplay_hook.jar carplay_hook_cn.jar; do
        [ "$j" != "$JAVA_JAR" ] && [ -e "$JARS/$j" ] || continue
        rm -f "$JARS/$j" || { echo "FAILED remove $JARS/$j"; abort_install; }
        echo "  removed $JARS/$j (for other firmware)"
    done
    has_version=0
    while IFS='|' read -r tmp dest; do
        mv -f "$tmp" "$dest" || { echo "FAILED activate $dest"; partial_install; }
        [ "$dest" = "$HOOKS/carplay.version" ] && has_version=1
        echo "  $dest"
    done < "$STAGE"
    rm -f "$STAGE"
    commit_configs || partial_install
    save_car_name
    # An unversioned build must not inherit the previous release number.
    [ "$has_version" = 1 ] || rm -f "$HOOKS/carplay.version" || partial_install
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
    sync
    if [ "$audio_count" = 0 ]; then
        rm -f $AUDIO_FILES "$AUDIO_ENV" || partial_install
    fi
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
    # Restore in-place patched configs and the audio driver first; keep wrapper scripts intact
    # if a restore fails.
    restore_fail=0
    restore_audio || { rm -f "$LIST"; echo "FAILED restore audio"; exit 1; }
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
    # Audio: also what an earlier release installed when this one does not carry it.
    rm -f "$HOOKS/carplay.version" "$CAR_FILE" $AUDIO_FILES "$AUDIO_ENV" "$DEVA_LIB.carplay-new" "$ACDB_FILE.carplay-new"
    rm -f "$JARS/carplay_hook.jar" "$JARS/carplay_hook_cn.jar" || {
        echo "FAILED (uninstall): could not remove HMI jars"; exit 1; }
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
