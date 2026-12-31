#!/bin/sh
# The M.I.B. installer end to end in a sandbox: /mnt is redirected to a temp dir
# and mount is a no-op. Checks the flat release layout (assets dropped straight into
# mod/carplay/), the root/ tree layout, file modes, the SI child and dio_manager.json
# edits with their .carplay-stock backups (a stale one from an earlier install is taken
# again), the 1.5 settings files removed, and uninstall back to stock. The flat
# release also carries the optional Android Auto files (gal child replaced); the
# tree release does not (gal child untouched).
# All or nothing: an SI json or dio_manager.json the installer cannot patch, or a file
# it cannot copy, fails the install and leaves every installed file and config as it was;
# a gal child it cannot patch only costs the Android Auto cluster map (warned).
# A run that lost power leaves files of our own suffixes: the next run removes them. Two runs at a
# time are refused; the lock of a dead run is taken over. The car's model becomes its iPhone name.
# Runs under every POSIX/ksh shell available here (QNX 6.5 /bin/sh is pdksh).
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# The unit's firmware train (MHI2Q_ER_AUG22_P5152) as RCC's E2P read prints it.
export E2P_TRAIN_READ="echo 0x03A0 4D 48 49 32 51 5F 45 52 5F 41 55 47 32 32 5F 50 35 31 35 32"
# Its coding (an S5) and its RAM disk, which holds the run lock.
export E2P_CAR_READ="echo 0x000000F1 11 94 53" CARPLAY_RUN_DIR="$T/ramdisk"
RUN_LOCK=$CARPLAY_RUN_DIR/carplay_installer.lock
mkdir "$CARPLAY_RUN_DIR"
fail() { echo "FAIL ($1): $2"; exit 1; }

# Both mods ship on their own, also as single GEM actions.
for m in install uninstall; do
    sed -n '/^# BEGIN shared run lock/,/^# END shared run lock/p' \
        "$ROOT/mods/${m}_MoreIncredibleBash/mod/custom.sh" > "$T/$m.lock"
done
[ -s "$T/install.lock" ] && cmp "$T/install.lock" "$T/uninstall.lock" || fail both "run lock differs"

# GNU first: GNU `stat -f` succeeds too, printing file-system info instead of the mode.
mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

stock_si='{
    "usb": {
        "galUnsupportedProductIDs":[],
        "carplayUnsupportedProductIDs":[]
    },
    "children": {
        "gal":{
            "exec":"gal",
            "path":"/mnt/app/eso/bin/apps"
        },
        "carplay": {
            "exec": "dio_manager",
            "path": "/mnt/app/eso/bin/apps"
        },
        "other": {
            "exec": "o"
        }
    }
}'
stock_dio='        ## 0x5000
        "MessagesSentByAccessory":["0x5000", "0x4C05"],
        ## 0x5001
        "MessagesReceivedFromDevice":["0x5001", "0x4C04"],'

ASSETS="libcarplay_hook.so maneuver_render flag_atlas.rgba carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh carplay_hook.jar"

gen() {   # $1 layout dir: the installer with /mnt redirected into it
    S=$T/$1; mkdir -p "$S/mod/carplay" "$S/mnt/system/etc/eso/production"
    sed -e "s#/mnt/#$S/mnt/#g" -e "s#\"/\\\${f\#./}\"#\"$S/\\\${f\#./}\"#" \
        -e 's#^\( *\)mount -uw#\1: mount -uw#' -e 's/do sleep 1; i=/do sleep 0.1; i=/' \
        "$ROOT/mods/install_MoreIncredibleBash/mod/custom.sh" > "$S/mod/custom.sh"
}
run() {   # $1 shell, $2 layout (flat|tree), $3 action
    gen "$2"
    "$1" "$S/mod/custom.sh" "$3" > "$S/out.log" 2>&1 || { cat "$S/out.log"; fail "$1 $2" "$3 returned non-zero"; }
}
run_fails() {   # $1 shell, $2 layout dir, $3 action: must return non-zero
    gen "$2"
    if "$1" "$S/mod/custom.sh" "$3" > "$S/out.log" 2>&1; then cat "$S/out.log"; fail "$1 $2" "$3 succeeded"; fi
}
# The stock SI json with one child's "{" on its own line: valid JSON the installer refuses.
split_child() { printf '%s\n' "$stock_si" | awk -v c="\"$1\":" 'index($0, c) { sub(/ *\{$/, ""); print; print "        {"; next } { print }'; }

for sh in /bin/ksh /bin/mksh /bin/dash /bin/sh; do
    [ -x "$sh" ] || continue
    for layout in flat tree; do
        rm -rf "$T/$layout"; S=$T/$layout
        mkdir -p "$S/mod/carplay" "$S/mnt/system/etc/eso/production"
        printf '%s\n' "$stock_si" > "$S/mnt/system/etc/eso/production/smartphone_integrator.json"
        printf '%s\n' "$stock_dio" > "$S/mnt/system/etc/eso/production/dio_manager.json"
        cp "$ROOT/deploy/smartphone_integrator/carplay_child.json" "$S/mod/carplay/"
        if [ "$layout" = flat ]; then   # optional Android Auto files
            echo 2.3.4 > "$S/mod/carplay/VERSION"
            cp "$ROOT/deploy/smartphone_integrator/aa_child.json" "$S/mod/carplay/"
            for a in aa_startup.sh libaa_cluster_hook.so; do echo "$a" > "$S/mod/carplay/$a"; done
        fi
        for a in $ASSETS; do
            case $a in carplay_hook.jar) d=mnt/app/eso/hmi/lsd/jars ;; *) d=mnt/app/root/hooks ;; esac
            if [ "$layout" = flat ]; then echo "$a" > "$S/mod/carplay/$a"
            else mkdir -p "$S/mod/carplay/root/$d"; echo "$a" > "$S/mod/carplay/root/$d/$a"; fi
        done
        echo junk > "$S/mod/carplay/README.txt"   # unknown flat files are ignored
        J=$S/mnt/app/eso/hmi/lsd/jars; mkdir -p "$J"; echo nav > "$J/NavActiveIgnore.jar"   # M.I.B. conflict jar
        P=$S/mnt/system/etc/eso/production
        # Backups from an install before a firmware update put the stock configs back.
        echo stale > "$P/smartphone_integrator.json.carplay-stock"
        echo stale > "$P/dio_manager.json.carplay-stock"
        mkdir -p "$S/mnt/app/root/hooks"
        echo stale > "$S/mnt/app/root/hooks/carplay.version"
        : > "$S/mnt/app/root/aa_cluster.keyframe_refocus"; : > "$S/mnt/app/root/aa_cluster.turncard"
        : > "$S/mnt/app/root/aa_cluster.keyframe_refocus_off"
        : > "$S/mnt/app/root/aa_wireless.park_mlan0_off"
        # A run that lost power, and a file of the user's own.
        H=$S/mnt/app/root/hooks
        D=$S/mnt/app/armle/lib/dll; mkdir -p "$D/wifi.so.carplay-install-lock"
        LEFT="$H/libcarplay_hook.so.carplay-new.77.3 $J/carplay_hook.jar.carplay-new.77 $P/smartphone_integrator.json.carplay-gal.77
              $S/mnt/system/etc/usblauncher_otg.lua.carplay-tmp.0 $D/deva-ctrl-qc.so.audio-new.77"
        for f in $LEFT "$D/deva-ctrl-qc.so.audio-prev.77" "$H/mine.new"; do echo left > "$f"; done

        run "$sh" "$layout" install
        for f in $LEFT "$D/wifi.so.carplay-install-lock"; do [ ! -e "$f" ] || fail "$sh $layout" "left $f"; done
        [ -f "$D/deva-ctrl-qc.so.audio-prev.77" ] && [ -f "$H/mine.new" ] || fail "$sh $layout" "cleanup took too much"
        rm "$D/deva-ctrl-qc.so.audio-prev.77" "$H/mine.new"
        [ -z "$(ls "$CARPLAY_RUN_DIR")" ] || fail "$sh $layout" "run lock left"
        [ "$(cat "$H/vehicle_name")" = "Audi S5" ] && [ "$(mode "$H/vehicle_name")" = 644 ] || fail "$sh $layout" "car name"
        if [ "$layout" = flat ]; then
            [ "$(cat "$H/carplay.version")" = 2.3.4 ] || fail "$sh $layout" "version not updated"
        else
            [ ! -e "$H/carplay.version" ] || fail "$sh $layout" "stale version kept"
        fi
        for a in libcarplay_hook.so maneuver_render carplay_startup.sh carplay_monitor.sh carplay_processes.sh carplay_cleanup.sh; do
            [ "$(cat "$H/$a")" = "$a" ] || fail "$sh $layout" "$a not installed"
            [ "$(mode "$H/$a")" = 755 ] || fail "$sh $layout" "$a mode $(mode "$H/$a")"
        done
        [ "$(mode "$H/flag_atlas.rgba")" = 644 ] || fail "$sh $layout" "atlas mode"
        [ "$(mode "$S/mnt/app/eso/hmi/lsd/jars/carplay_hook.jar")" = 644 ] || fail "$sh $layout" "jar not installed/mode"
        [ ! -e "$H/README.txt" ] || fail "$sh $layout" "unknown flat file installed"
        [ ! -e "$J/NavActiveIgnore.jar" ] || fail "$sh $layout" "NavActiveIgnore.jar not removed"
        [ ! -e "$S/mnt/app/root/aa_cluster.keyframe_refocus" ] && [ ! -e "$S/mnt/app/root/aa_cluster.turncard" ] \
            || fail "$sh $layout" "1.5 settings file not removed"
        [ -e "$S/mnt/app/root/aa_cluster.keyframe_refocus_off" ] || fail "$sh $layout" "1.6 opt-out removed"
        [ -e "$S/mnt/app/root/aa_wireless.park_mlan0_off" ] || fail "$sh $layout" "Wi-Fi client opt-out removed"
        [ "$(cat "$P/smartphone_integrator.json.carplay-stock")" = "$stock_si" ] || fail "$sh $layout" "stale SI backup kept"
        [ "$(cat "$P/dio_manager.json.carplay-stock")" = "$stock_dio" ] || fail "$sh $layout" "stale dio backup kept"
        grep -q 'DONE (install)\. Reboot' "$S/out.log" || fail "$sh $layout" "no DONE line"
        grep -q carplay_startup.sh "$P/smartphone_integrator.json" || fail "$sh $layout" "SI child not replaced"
        grep -q '"exec": "o"' "$P/smartphone_integrator.json" || fail "$sh $layout" "other SI child lost"
        grep -q '"galUnsupportedProductIDs":\[\]' "$P/smartphone_integrator.json" || fail "$sh $layout" "gal USB list lost"
        if [ "$layout" = flat ]; then
            grep -q '"exec": "aa_startup.sh"' "$P/smartphone_integrator.json" || fail "$sh $layout" "gal child not replaced"
            grep -q '"exec":"gal"' "$P/smartphone_integrator.json" && fail "$sh $layout" "stock gal child left"
            for a in aa_startup.sh libaa_cluster_hook.so; do
                [ "$(cat "$H/$a")" = "$a" ] && [ "$(mode "$H/$a")" = 755 ] || fail "$sh $layout" "$a not installed"
            done
        else
            grep -q '"exec":"gal"' "$P/smartphone_integrator.json" || fail "$sh $layout" "gal child changed without AA files"
        fi
        [ "$(grep -o '"0x520[0-4]"' "$P/dio_manager.json" | wc -l | tr -d ' ')" = 5 ] || fail "$sh $layout" "dio IDs"
        [ -e "$P/smartphone_integrator.json.carplay-stock" ] && [ -e "$P/dio_manager.json.carplay-stock" ] \
            || fail "$sh $layout" "stock backups missing"
        find "$S/mnt" -name '*.carplay-new.*' -o -name '*.carplay-gal.*' | grep -q . && fail "$sh $layout" "temporary file left"

        # Another run at work: refused, nothing touched. Afterwards its dead lock is taken over.
        mkdir "$RUN_LOCK"; echo $$ > "$RUN_LOCK/pid"; echo old > "$H/maneuver_render"
        for action in install uninstall; do
            run_fails "$sh" "$layout" "$action"
            grep -q 'still running. Nothing was changed' "$S/out.log" || fail "$sh $layout" "no reason for the refusal"
            [ "$(cat "$H/maneuver_render")" = old ] && [ "$(cat "$RUN_LOCK/pid")" = $$ ] || fail "$sh $layout" "$action beside another run"
        done
        true & dead=$!; wait $dead; echo $dead > "$RUN_LOCK/pid"
        E2P_CAR_READ=false; run "$sh" "$layout" install   # re-run: backups must stay stock
        [ "$(cat "$H/maneuver_render")" = maneuver_render ] && [ -z "$(ls "$CARPLAY_RUN_DIR")" ] || fail "$sh $layout" "dead run's lock"
        [ "$(cat "$H/vehicle_name")" = "Audi S5" ] || fail "$sh $layout" "car name lost when the coding cannot be read"
        # Without a RAM disk there is no lock and no cleanup, but the install goes on. An unknown car has no name.
        echo left > "$H/x.carplay-new.1"
        E2P_CAR_READ="echo 0x000000F1 11 EE EE"; CARPLAY_RUN_DIR=$T/none; run "$sh" "$layout" install
        [ -f "$H/x.carplay-new.1" ] && [ ! -e "$H/vehicle_name" ] || fail "$sh $layout" "no RAM disk or unknown car"
        rm "$H/x.carplay-new.1"
        E2P_CAR_READ="echo 0x000000F1 11 94 53"; CARPLAY_RUN_DIR=$T/ramdisk; run "$sh" "$layout" install
        grep -q '"exec": "dio_manager"' "$P/smartphone_integrator.json.carplay-stock" || fail "$sh $layout" "backup overwritten"

        mkdir -p "$S/mnt/persist/var/app/luka_carplay_maneuver"
        : > "$S/mnt/persist/var/app/luka_carplay_maneuver/cache.bin"
        run "$sh" "$layout" uninstall
        [ ! -e "$H/carplay.version" ] && [ ! -e "$H/vehicle_name" ] || fail "$sh $layout" "version or car name not removed"
        for a in $ASSETS aa_startup.sh libaa_cluster_hook.so; do
            [ ! -e "$H/$a" ] && [ ! -e "$S/mnt/app/eso/hmi/lsd/jars/$a" ] || fail "$sh $layout" "$a not removed"
        done
        [ ! -e "$S/mnt/persist/var/app/luka_carplay_maneuver" ] || fail "$sh $layout" "GL cache not removed"
        [ "$(cat "$P/smartphone_integrator.json")" = "$stock_si" ] || fail "$sh $layout" "SI json not restored"
        [ "$(cat "$P/dio_manager.json")" = "$stock_dio" ] || fail "$sh $layout" "dio_manager.json not restored"
    done

    # Mixed flat + root/ tree payload: no staging collision, flat installed first so tree overrides.
    rm -rf "$T/mixed"; S=$T/mixed
    P=$S/mnt/system/etc/eso/production; H=$S/mnt/app/root/hooks
    mkdir -p "$S/mod/carplay/root/mnt/app/root/hooks" "$P"
    printf '%s\n' "$stock_si" > "$P/smartphone_integrator.json"
    printf '%s\n' "$stock_dio" > "$P/dio_manager.json"
    cp "$ROOT/deploy/smartphone_integrator/carplay_child.json" "$S/mod/carplay/"
    for a in $ASSETS; do echo "flat:$a" > "$S/mod/carplay/$a"; done
    echo "tree:libcarplay_hook.so" > "$S/mod/carplay/root/mnt/app/root/hooks/libcarplay_hook.so"
    run "$sh" mixed install
    [ "$(cat "$H/libcarplay_hook.so")" = "tree:libcarplay_hook.so" ] || fail "$sh mixed" "tree did not override flat"
    [ "$(cat "$H/maneuver_render")" = "flat:maneuver_render" ] || fail "$sh mixed" "flat asset missing"
    find "$S/mnt" -name '*.carplay-new.*' | grep -q . && fail "$sh mixed" "temporary file left"
    # Installer uninstall refuses to delete wrappers when SI backup is missing.
    mv "$P/smartphone_integrator.json.carplay-stock" "$T/si.bak"
    run_fails "$sh" mixed uninstall
    grep -q 'FAILED (uninstall)' "$S/out.log" || fail "$sh mixed" "uninstall missing FAILED line"
    [ -f "$H/carplay_startup.sh" ] || fail "$sh mixed" "wrapper removed despite unrestored SI json"
    mv "$T/si.bak" "$P/smartphone_integrator.json.carplay-stock"

    # Standalone uninstall_MoreIncredibleBash: restores known backups + extra *.carplay-stock even
    # when find exits non-zero, and refuses to delete wrappers if SI still references them.
    rm -rf "$T/uninst"; S=$T/uninst
    P=$S/mnt/system/etc/eso/production; H=$S/mnt/app/root/hooks
    mkdir -p "$S/mod" "$S/bin" "$P" "$H" "$S/mnt/persist/var/app/luka_carplay_maneuver"
    sed -e "s#/mnt/#$S/mnt/#g" -e 's#^\( *\)mount -uw#\1: mount -uw#' \
        -e "s#^PATH=#PATH=$S/bin:#" \
        "$ROOT/mods/uninstall_MoreIncredibleBash/mod/custom.sh" > "$S/mod/custom.sh"
    cat > "$S/bin/find" <<EOF
#!/bin/sh
echo "$S/mnt/app/extra.cfg.carplay-stock"
exit 1
EOF
    chmod +x "$S/bin/find"
    echo patched-carplay_startup.sh > "$P/smartphone_integrator.json"
    echo stock-usb > "$S/mnt/system/etc/usblauncher_otg.lua.carplay-stock"
    echo patched-usb > "$S/mnt/system/etc/usblauncher_otg.lua"
    echo stock-extra > "$S/mnt/app/extra.cfg.carplay-stock"
    echo patched-extra > "$S/mnt/app/extra.cfg"
    echo wrap > "$H/carplay_startup.sh"; echo aawrap > "$H/aa_startup.sh"
    echo 2.3.4 > "$H/carplay.version"; echo "Audi A5" > "$H/vehicle_name"; echo left > "$H/x.carplay-new.5"
    # Missing SI backup: abort and leave wrappers intact (known USB + extra backup still restored).
    if "$sh" "$S/mod/custom.sh" > "$S/out.log" 2>&1; then cat "$S/out.log"; fail "$sh uninst" "succeeded without SI backup"; fi
    grep -q 'FAILED (uninstall)' "$S/out.log" || fail "$sh uninst" "no FAILED (uninstall)"
    [ -f "$H/carplay_startup.sh" ] && [ -f "$H/aa_startup.sh" ] || fail "$sh uninst" "wrappers removed on failed uninstall"
    [ "$(cat "$S/mnt/system/etc/usblauncher_otg.lua")" = stock-usb ] || fail "$sh uninst" "usblauncher_otg.lua not restored"
    [ "$(cat "$S/mnt/app/extra.cfg")" = stock-extra ] || fail "$sh uninst" "extra backup lost on find error"
    # With SI + dio backups present: restores both, removes wrappers and GL cache.
    printf '%s\n' "$stock_si" > "$P/smartphone_integrator.json.carplay-stock"
    printf '%s\n' "$stock_dio" > "$P/dio_manager.json.carplay-stock"
    echo patched-dio > "$P/dio_manager.json"
    "$sh" "$S/mod/custom.sh" > "$S/out.log" 2>&1 || { cat "$S/out.log"; fail "$sh uninst" "clean uninstall failed"; }
    [ "$(cat "$P/smartphone_integrator.json")" = "$stock_si" ] || fail "$sh uninst" "SI not restored"
    [ "$(cat "$P/dio_manager.json")" = "$stock_dio" ] || fail "$sh uninst" "dio not restored"
    [ ! -e "$H/carplay_startup.sh" ] && [ ! -e "$H/aa_startup.sh" ] || fail "$sh uninst" "wrappers not removed"
    [ ! -e "$H/carplay.version" ] && [ ! -e "$H/vehicle_name" ] || fail "$sh uninst" "version or car name not removed"
    [ ! -e "$H/x.carplay-new.5" ] && [ -z "$(ls "$CARPLAY_RUN_DIR")" ] || fail "$sh uninst" "interrupted run or lock left"
    [ ! -e "$S/mnt/persist/var/app/luka_carplay_maneuver" ] || fail "$sh uninst" "GL cache not removed"
    # Idempotent re-run.
    "$sh" "$S/mod/custom.sh" > "$S/out.log" 2>&1 || { cat "$S/out.log"; fail "$sh uninst" "re-run failed"; }

    # An update over an installed release that cannot complete replaces nothing.
    for bad in si dio copy gal; do
        rm -rf "$T/bad"; S=$T/bad
        P=$S/mnt/system/etc/eso/production; H=$S/mnt/app/root/hooks; J=$S/mnt/app/eso/hmi/lsd/jars
        mkdir -p "$S/mod/carplay" "$P" "$H"
        cp "$ROOT/deploy/smartphone_integrator/carplay_child.json" "$ROOT/deploy/smartphone_integrator/aa_child.json" "$S/mod/carplay/"
        for a in $ASSETS aa_startup.sh libaa_cluster_hook.so; do echo "$a" > "$S/mod/carplay/$a"; done
        for a in $ASSETS; do [ "$a" = carplay_hook.jar ] || echo old > "$H/$a"; done
        echo 2.3.4 > "$S/mod/carplay/VERSION"
        echo 2.3.3 > "$H/carplay.version"
        si=$stock_si; dio=$stock_dio
        case $bad in
            si)   si=$(split_child carplay) ;;
            gal)  si=$(split_child gal) ;;
            dio)  dio=$(printf '%s\n%s' "$stock_dio" "$(printf '%s\n' "$stock_dio" | grep MessagesSentByAccessory)") ;;
        esac
        if [ "$bad" = copy ]; then   # the jar's folder is a file: its copy fails after the hooks'
            mkdir -p "${J%/*}"; echo notadir > "$J"
        else
            mkdir -p "$J"; echo old > "$J/carplay_hook.jar"; echo nav > "$J/NavActiveIgnore.jar"
        fi
        printf '%s\n' "$si" > "$P/smartphone_integrator.json"; cp "$P/smartphone_integrator.json" "$T/si.before"
        printf '%s\n' "$dio" > "$P/dio_manager.json"; cp "$P/dio_manager.json" "$T/dio.before"
        mkdir -p "$S/mnt/app/root"; : > "$S/mnt/app/root/aa_cluster.keyframe_refocus"
        find "$S/mnt" -type f | LC_ALL=C sort > "$T/files.before"

        if [ "$bad" = gal ]; then
            run "$sh" bad install
            grep -q "WARN Android Auto" "$S/out.log" && grep -q 'DONE (install), but no Android Auto cluster map' "$S/out.log" \
                || { cat "$S/out.log"; fail "$sh gal" "gal failure not reported"; }
            grep -q carplay_startup.sh "$P/smartphone_integrator.json" || fail "$sh gal" "carplay child not patched"
            grep -q aa_startup.sh "$P/smartphone_integrator.json" && fail "$sh gal" "gal child patched"
            [ "$(cat "$H/libcarplay_hook.so")" = libcarplay_hook.so ] || fail "$sh gal" "CarPlay not installed"
        else
            run_fails "$sh" bad install
            [ "$(cat "$H/carplay.version")" = 2.3.3 ] || fail "$sh $bad" "failed update changed version"
            grep -q 'FAILED (install): nothing was replaced' "$S/out.log" || { cat "$S/out.log"; fail "$sh $bad" "no FAILED line"; }
            grep -q 'DONE' "$S/out.log" && fail "$sh $bad" "DONE printed"
            for a in $ASSETS; do
                [ "$a" = carplay_hook.jar ] && [ "$bad" = copy ] && continue
                case $a in carplay_hook.jar) f=$J/$a ;; *) f=$H/$a ;; esac
                [ "$(cat "$f")" = old ] || fail "$sh $bad" "$a replaced"
            done
            cmp -s "$P/smartphone_integrator.json" "$T/si.before" || fail "$sh $bad" "SI json changed"
            cmp -s "$P/dio_manager.json" "$T/dio.before" || fail "$sh $bad" "dio_manager.json changed"
            # Every file as before, apart from a stock backup of the (stock) SI json.
            find "$S/mnt" -type f | grep -v '\.carplay-stock$' | LC_ALL=C sort | cmp -s - "$T/files.before" \
                || fail "$sh $bad" "files added or removed: $(find "$S/mnt" -type f | LC_ALL=C sort | diff "$T/files.before" - | head -4)"
            [ ! -e "$P/dio_manager.json.carplay-stock" ] || fail "$sh $bad" "dio backup made"
        fi
    done
    shells="${shells:-} $sh"
done
echo "M.I.B. installer flat + tree install/uninstall, Android Auto gal child, NavActiveIgnore and 1.5 settings removal, stale backups refreshed, failed update replaces nothing (SI json, dio_manager.json, copy; gal only warns), interrupted run cleaned up, one run at a time, car name:$shells PASS"
