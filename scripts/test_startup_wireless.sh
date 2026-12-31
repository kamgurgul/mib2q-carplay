#!/bin/sh
# carplay_startup.sh with and without the wireless stack (luka-dev MHI2Q-2026-12-06 port):
#   A  no dio_owner_exec: the wired wrapper as before (hook + AltScreen hook, own owner file);
#   B  wireless installed, USB phone: through the owner helper in wired mode, same preloads,
#      libairplay resolved from /mnt/app/eso/lib, generation published by the helper;
#   C  wireless session under SI: per-unit env sourced, hook + AltScreen hook (cockpit map over
#      Wi-Fi; C2/C3: CP_WIRELESS_ALT=0 or the carplay_wireless_alt.off marker leave it out,
#      USB sessions keep it), mDNS managed, monitor started;
#   D  wireless receiver outside SI (no CP_SI_EPOCH): no monitor;
#   E  wireless without its env file: dio_manager is not started;
#   F  the car's name for the iPhone: the owner's file, else the installer's, else none.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT HUP INT TERM
fail() { echo "FAIL ($1): $2"; cat "$T/startup.log" 2>/dev/null; exit 1; }

APP=$T/app; H=$T/hooks
mkdir -p "$APP" "$H"
cat > "$APP/dio_manager" <<'SH'
#!/bin/sh
echo "$$|${LD_PRELOAD:-}|${CARPLAY_DIO_OWNER_MODE:-}|${CP_MDNS_MANAGED:-}|${CP_TEST_FROM_ENV:-}|${LD_LIBRARY_PATH:-}|${CP_WIRELESS_ALT:-}|$*" > "$TEST_DIO"
echo "name=${CP_VEHICLE_DISPLAY_NAME:-none}" > "$TEST_DIO.name"
SH
cat > "$H/carplay_monitor.sh" <<'SH'
#!/bin/sh
echo "${LD_PRELOAD:-}|$1|$MON_VIDEO" > "$TEST_MONITOR"
SH
# Stand-in for wireless/integration/dio_owner_exec.c: takes the locks (not here), marks the
# claim and mode, publishes the generation when asked, and execs the script again.
cat > "$T/dio_owner_exec" <<'SH'
#!/bin/sh
mode=$1; shift
CARPLAY_DIO_OWNER_CLAIMED=1; CARPLAY_DIO_OWNER_MODE=$mode
export CARPLAY_DIO_OWNER_CLAIMED CARPLAY_DIO_OWNER_MODE
if [ "${CARPLAY_DIO_PUBLISH_OWNER:-}" = 1 ]; then
    echo $$ > "$OWNER_FILE"; CARPLAY_DIO_GENERATION_PUBLISHED=1; export CARPLAY_DIO_GENERATION_PUBLISHED
fi
echo "$mode" > "$TEST_OWNER_EXEC"
exec /bin/sh "$@"
SH
chmod +x "$APP/dio_manager" "$H/carplay_monitor.sh" "$T/dio_owner_exec"
: > "$H/libcarplay_hook.so"; : > "$H/libaltscreen111_mhi2q.so"; : > "$H/carplay_processes.sh"
sed "s|/mnt/app/root/carplay_vehicle_name|$T/carplay_vehicle_name|" \
    "$ROOT/deploy/smartphone_integrator/carplay_startup.sh" > "$H/carplay_startup.sh"
printf 'CP_TEST_FROM_ENV=1\nexport CP_TEST_FROM_ENV\n' > "$T/wireless_carplay.env"
TEST_DIO=$T/dio; TEST_MONITOR=$T/monitor; TEST_OWNER_EXEC=$T/owner_exec
export TEST_DIO TEST_MONITOR TEST_OWNER_EXEC

start() {   # env assignments..., then runs the wrapper as SI does
    rm -f "$TEST_DIO" "$TEST_MONITOR" "$TEST_OWNER_EXEC" "$T/owner"
    env DIODIR=$APP H=$H WLOG=$T/startup.log OWNER_FILE=$T/owner CP_ENV_FILE=$T/wireless_carplay.env \
        CP_ALT_OFF=$T/noadvertise CP_WIRELESS_ALT_OFF=$T/carplay_wireless_alt.off \
        LD_LIBRARY_PATH=/stock/lib "$@" /bin/sh "$H/carplay_startup.sh" alpha beta || return $?
    sleep 1
}
dio() { IFS='|' read D_PID D_PRELOAD D_MODE D_MDNS D_ENV D_LIB D_ALT D_ARGS < "$TEST_DIO"; }

# A: wired only.
start || fail A "startup failed"
dio
[ "$D_PRELOAD" = "$H/libcarplay_hook.so:$H/libaltscreen111_mhi2q.so" ] || fail A "preload $D_PRELOAD"
[ "$D_LIB" = /stock/lib ] && [ "$D_ARGS" = "alpha beta" ] && [ ! -e "$TEST_OWNER_EXEC" ] || fail A "environment"
[ "$(cat "$T/owner")" = "$D_PID" ] || fail A "owner file"

[ "$(cut -d'|' -f3 "$TEST_MONITOR")" = 1 ] || fail A "missing video renderer"
: > "$T/noadvertise"
start || fail A "startup with video disabled"
[ "$(cut -d'|' -f3 "$TEST_MONITOR")" = 0 ] || fail A "renderer enabled with video disabled"
rm "$T/noadvertise"

cp "$T/dio_owner_exec" "$H/dio_owner_exec"

# B: wireless installed, USB phone.
start || fail B "startup failed"
dio
[ "$(cat "$TEST_OWNER_EXEC")" = wired ] || fail B "owner helper not used in wired mode"
[ "$D_MODE" = wired ] && [ "$D_PRELOAD" = "$H/libcarplay_hook.so:$H/libaltscreen111_mhi2q.so" ] || fail B "preload $D_PRELOAD"
[ "$D_LIB" = /mnt/app/eso/lib:/stock/lib ] || fail B "library path $D_LIB"
[ "$(cat "$T/owner")" = "$D_PID" ] && [ "$(cut -d'|' -f2 "$TEST_MONITOR")" = "$D_PID" ] || fail B "generation"

# C: wireless session started by SI.
start CARPLAY_DIO_OWNER_MODE=wireless CP_SI_EPOCH=7 || fail C "startup failed"
dio
[ "$(cat "$TEST_OWNER_EXEC")" = wireless ] && [ "$D_MODE" = wireless ] || fail C "mode"
[ "$D_PRELOAD" = "$H/libcarplay_hook.so:$H/libaltscreen111_mhi2q.so" ] && [ -z "$D_ALT" ] ||
    fail C "cockpit map hook over Wi-Fi: $D_PRELOAD alt=$D_ALT"
[ "$D_ENV" = 1 ] && [ "$D_MDNS" = 1 ] || fail C "env file or mDNS"
[ -s "$TEST_MONITOR" ] && [ -z "$(cut -d'|' -f1 "$TEST_MONITOR")" ] || fail C "monitor"

[ "$(cut -d'|' -f3 "$TEST_MONITOR")" = 1 ] || fail C "missing wireless renderer"

# C2: CP_WIRELESS_ALT=0 (diagnostics) keeps the AltScreen hook out of a wireless session.
start CARPLAY_DIO_OWNER_MODE=wireless CP_SI_EPOCH=7 CP_WIRELESS_ALT=0 || fail C2 "startup failed"
dio
[ "$D_MODE" = wireless ] && [ "$D_PRELOAD" = "$H/libcarplay_hook.so" ] && [ "$D_ALT" = 0 ] || fail C2 "preload $D_PRELOAD"
[ "$(cut -d'|' -f3 "$TEST_MONITOR")" = 0 ] || fail C2 "wireless video off"

# C3: the persistent marker does the same (wireless_autoconf rewrites the env file).
: > "$T/carplay_wireless_alt.off"
start CARPLAY_DIO_OWNER_MODE=wireless CP_SI_EPOCH=7 || fail C3 "startup failed"
dio
[ "$D_PRELOAD" = "$H/libcarplay_hook.so" ] && [ "$D_ALT" = 0 ] || fail C3 "preload $D_PRELOAD alt=$D_ALT"
start || fail C3 "wired startup failed"
dio
[ "$D_PRELOAD" = "$H/libcarplay_hook.so:$H/libaltscreen111_mhi2q.so" ] && [ -z "$D_ALT" ] ||
    fail C3 "the Wi-Fi marker changed a USB session: $D_PRELOAD"
rm -f "$T/carplay_wireless_alt.off"

# D: wireless receiver outside SI.
start CARPLAY_DIO_OWNER_MODE=wireless || fail D "startup failed"
dio
[ "$D_MODE" = wireless ] && [ -z "$D_MDNS" ] && [ ! -e "$TEST_MONITOR" ] || fail D "monitor or mDNS without SI"

# E: wireless without its per-unit settings.
rm -f "$T/wireless_carplay.env"
if start CARPLAY_DIO_OWNER_MODE=wireless CP_SI_EPOCH=7; then fail E "started without the env file"; fi
[ ! -e "$TEST_DIO" ] || fail E "dio_manager ran"

# F: the car's name for the iPhone, from the installer or the owner; the name may hold blanks.
name() { start "$@" || fail F "startup failed"; sed -n 's/^name=//p' "$TEST_DIO.name"; }
[ "$(name)" = none ] || fail F "name without a file"
printf 'Audi RS Q3\n' > "$H/vehicle_name"
[ "$(name)" = "Audi RS Q3" ] || fail F "installer's name: $(name)"
printf "Anna's  Q3\r" > "$T/carplay_vehicle_name"
[ "$(name)" = "Anna's  Q3" ] || fail F "owner's name: $(name)"
: > "$T/carplay_vehicle_name"
[ "$(name)" = "Audi RS Q3" ] || fail F "empty owner file"

echo "carplay_startup.sh: wired as before, owner helper for USB and Wi-Fi, AltScreen over Wi-Fi (env/marker off), env, mDNS, monitor, missing env refused, car name PASS"
