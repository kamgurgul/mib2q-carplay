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

backup_once() { [ -e "$2" ] || cp -p "$1" "$2" || { echo "FAILED backup $2"; return 1; }; }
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
        case $l in
            *", $q"*) l=${l%%", $q"*}${l#*", $q"} ;;
            *"$q, "*) l=${l%%"$q, "*}${l#*"$q, "} ;;
            *"$q"*)   l=${l%%"$q"*}${l#*"$q"} ;;
        esac
    done
    printf '%s
' "$l"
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
add_nmea_speed() {   # $1 = line; prints the new line
    l=$1; pre=${l%%\"nmea\":\"*}; v=${l#*\"nmea\":\"}; rest=${v#*\"}; v=${v%%\"*}
    case $v in 0x[0-9A-Fa-f]*) printf '%s"nmea":"0x%04X"%s\n' "$pre" $((v | 8)) "$rest" ;; *) printf '%s\n' "$l" ;; esac
}
patch_dio() {
    [ -f "$DIO" ] || { echo "  WARN no $DIO - route guidance will not arrive"; return 0; }
    tmp=$DIO.carplay-new.$$; : > "$tmp" || { echo "FAILED create $tmp"; return 1; }
    sent=0; recv=0; changed=0
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            *'##'*) new=$line ;;
            *'"MessagesSentByAccessory":['*']'*)
                sent=$((sent+1)); new=$(add_ids "$(del_ids "$line" $DIO_RECV_IDS)" $DIO_SENT_IDS) ;;
            *'"MessagesReceivedFromDevice":['*']'*)
                recv=$((recv+1)); new=$(add_ids "$(del_ids "$line" $DIO_SENT_IDS)" $DIO_RECV_IDS) ;;
            *'"nmea":"0x'*)
                new=$(add_nmea_speed "$line") ;;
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
    while IFS='|' read -r f dest; do
        dir=${dest%/*}
        mkdir -p "$dir" || { echo "FAILED mkdir $dir"; abort_install; }
        tmp=$dest.carplay-new.$$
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
    sync
    if [ -n "$AA_WARN" ]; then
        echo "DONE (install), but no Android Auto cluster map (WARN above). Reboot the HU to load."
    else
        echo "DONE (install). Reboot the HU to load."
    fi
    ;;
uninstall)
    while IFS='|' read -r f dest; do
        rm -f "$dest"
    done < "$LIST"
    rm -f "$LIST"
    # restore in-place patched configs
    [ -e "$CFG.carplay-stock" ] && mv -f "$CFG.carplay-stock" "$CFG"
    [ -e "$DIO.carplay-stock" ] && mv -f "$DIO.carplay-stock" "$DIO"
    sync
    echo "DONE (uninstall). Reboot the HU."
    ;;
*)
    rm -f "$LIST"
    echo "usage: custom.sh [install|uninstall]"; exit 2
    ;;
esac
