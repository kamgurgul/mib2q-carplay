#!/bin/sh
# Thin smartphone_integrator child wrapper.
# Publish this generation, start the renderer monitor, then immediately become
# dio_manager so SI retains exact PID/watchdog ownership.

DIODIR=${DIODIR:-/mnt/app/eso/bin/apps}
H=${H:-/mnt/app/root/hooks}
WLOG=${WLOG:-/tmp/carplay_wrapper.log}

# Wireless CarPlay without a dongle (luka-dev MHI2Q-2026-12-06). The installer puts
# dio_owner_exec here only when the unit's own btstack, smartphone_integrator and AirPlay
# receiver passed the wireless checks; without it this script stays the wired wrapper.
# The patched SI starts this child for USB and for Wi-Fi alike; CARPLAY_DIO_OWNER_MODE
# says which.  dio_owner_exec serialises the two owners (its locks stay held across both
# execs) and publishes the generation itself.
WIRELESS_INSTALLED=
if [ -x "$H/dio_owner_exec" ]; then
    WIRELESS_INSTALLED=1
    # Native owner publication needs a filesystem with rename (qnx4 /ramdisk/var/run).
    if [ -d /ramdisk/var/run ] && [ -w /ramdisk/var/run ]; then
        export OWNER_FILE=${OWNER_FILE:-/ramdisk/var/run/.carplay_dio_generation}
    else
        export OWNER_FILE=${OWNER_FILE:-/mnt/persist/.carplay_dio_generation}
    fi
    export CP_AIRPLAY_PORT=5000
    export CARPLAY_REQUIRE_BRIDGE_QUIESCE=1
    # Claim dio ownership before publishing the generation or forking its monitor.
    if [ "${CARPLAY_DIO_OWNER_CLAIMED:-0}" != 1 ]; then
        export CARPLAY_DIO_PUBLISH_OWNER=1
        OWNER_MODE=${CARPLAY_DIO_OWNER_MODE:-wired}
        case "$OWNER_MODE" in wired|wireless) ;; *) exit 78 ;; esac
        exec "$H/dio_owner_exec" "$OWNER_MODE" "$H/carplay_startup.sh" "$@"
    fi
fi
OWNER_FILE=${OWNER_FILE:-/tmp/carplay_supervisor.owner}
DIO_PID=$$
MONITOR_PID=

startup_fail()
{
    echo "[startup] abort pid=$DIO_PID" >> "$WLOG"
    [ -n "$MONITOR_PID" ] && kill -15 "$MONITOR_PID" 2>/dev/null
    exit 127
}
trap 'startup_fail' 1 2 15

[ -x "$DIODIR/dio_manager" ] || {
    echo "[startup] missing $DIODIR/dio_manager" >> "$WLOG"
    exit 127
}
[ -r "$H/libcarplay_hook.so" ] || {
    echo "[startup] missing $H/libcarplay_hook.so" >> "$WLOG"
    exit 127
}
[ -x "$H/carplay_monitor.sh" ] || {
    echo "[startup] missing $H/carplay_monitor.sh" >> "$WLOG"
    exit 127
}
[ -r "$H/carplay_processes.sh" ] || {
    echo "[startup] missing $H/carplay_processes.sh" >> "$WLOG"
    exit 127
}
cd "$DIODIR" 2>/dev/null || startup_fail

# Never expose a partially-written owner file to an older monitor.
if [ "${CARPLAY_DIO_GENERATION_PUBLISHED:-0}" != 1 ]; then
    OWNER_STAGE=${OWNER_FILE}.${DIO_PID}
    echo "$DIO_PID" > "$OWNER_STAGE" || startup_fail
    mv "$OWNER_STAGE" "$OWNER_FILE" || startup_fail
fi
echo "===== CarPlay generation pid=$DIO_PID ppid=${PPID:-unknown} mode=${CARPLAY_DIO_OWNER_MODE:-wired} =====" >> "$WLOG"

# Only dio_manager receives the hook. The monitor and the renderer explicitly
# clear LD_PRELOAD.
# Vehicle data to the phone and phone data to the cluster over iAP2 (hook/vehicle, hook/telephony).
# IAP2_VEHICLE_STATUS: VehicleStatusUpdate 0xA101 (range, outside temperature, low-range warning) plus the Identify
#   components VehicleInformation (20) and VehicleStatus (21); needs the 0xA100-0xA102 IDs in dio_manager.json (installer).
# IAP2_VEHICLE_ENGINE: engine type advertised in VehicleInformationComponent: gasoline | diesel | electric | cng.
#   Override with one word in /mnt/app/root/carplay_vehicle_engine.
# IAP2_VEHICLE_SPEED: $PASCD wheel-speed sentences (0xFFFB) once the phone asks for them; needs "nmea":"0x000B"
#   in dio_manager.json (installer) so dio advertises VehicleSpeedData.
# IAP2_PHONE_BATTERY: iPhone battery and charging state (PowerUpdate 0xAE01) to the cluster phone tab.
# CP_VEHICLE_DISPLAY_NAME: the car's name on the iPhone. The installer reads the model from the car's coding
#   (hooks/vehicle_name). Override with one line in /mnt/app/root/carplay_vehicle_name. Without both: "Audi".
# Values are read by value (on/off), never by presence.
for f in /mnt/app/root/carplay_vehicle_name "$H/vehicle_name"; do
    [ -r "$f" ] || continue
    CAR=
    IFS= read -r CAR < "$f"   # non-zero without a final newline
    CAR=${CAR%"$(printf '\r')"}
    [ -n "$CAR" ] || continue
    CP_VEHICLE_DISPLAY_NAME=$CAR
    export CP_VEHICLE_DISPLAY_NAME
    break
done
ENGINE=gasoline
if [ -r /mnt/app/root/carplay_vehicle_engine ]; then
    read -r e < /mnt/app/root/carplay_vehicle_engine
    case "$e" in gasoline|diesel|electric|cng) ENGINE=$e ;; esac
fi
export IAP2_VEHICLE_STATUS=on
export IAP2_VEHICLE_ENGINE=$ENGINE
export IAP2_VEHICLE_SPEED=on
export IAP2_PHONE_BATTERY=on

# ---- audio policy (Spatial Audio, Dolby Atmos, UpMix: luka-dev hook/audio) ----
# The installer records this unit's audio hardware as one line in carplay_audio.env; the hook's
# policy is derived from it here, so no file, a garbled one or an unknown mode is stock audio:
#   stock         deva-ctrl-qc.so not patched: stock formats, no sample processing
#   internal      patched driver, internal amplifier: 48 kHz navigation, 24 kHz voice only
#   external      B&O / Bose 5.1: 5.1 Spatial Audio, UpMix, SoundCheck, voice boost
#   external_512  B&O J525 with the 5.1.2 firmware: discrete 5.1.2 Dolby Atmos passthrough
# The line is parsed, never sourced.  UpMix level and Spatial Audio on/off come from the MMI.
AUDIO_AMP_MODE=stock
if [ -r "$H/carplay_audio.env" ]; then
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in "export AUDIO_AMP_MODE="*|"AUDIO_AMP_MODE="*) AUDIO_AMP_MODE=${line#*=} ;; esac
    done < "$H/carplay_audio.env"
fi
AUDIO_DEVA_PATCHED=0; AUDIO_EXTERNAL_AMP=0; AUDIO_SPATIAL=0; AUDIO_SPATIAL_ATMOS=0
AUDIO_SPATIAL_ATMOS_MODE=downmix; AUDIO_UPMIX_PROFILE=stock_51
case "$AUDIO_AMP_MODE" in
    internal) AUDIO_DEVA_PATCHED=1 ;;
    external) AUDIO_DEVA_PATCHED=1; AUDIO_EXTERNAL_AMP=1; AUDIO_SPATIAL=1 ;;
    external_512) AUDIO_DEVA_PATCHED=1; AUDIO_EXTERNAL_AMP=1; AUDIO_SPATIAL=1; AUDIO_SPATIAL_ATMOS=1
        AUDIO_SPATIAL_ATMOS_MODE=passthrough; AUDIO_UPMIX_PROFILE=clear_512 ;;
    *) AUDIO_AMP_MODE=stock ;;
esac
export AUDIO_AMP_MODE AUDIO_DEVA_PATCHED AUDIO_EXTERNAL_AMP AUDIO_SPATIAL AUDIO_SPATIAL_ATMOS
export AUDIO_SPATIAL_ATMOS_MODE AUDIO_UPMIX_PROFILE
export AUDIO_SCENE_MASK_BLOB="$H/scene_masknet_c.bin" AUDIO_SPATIAL_CODEC_LIB="$H/libcarplay_apac.so"
# ---- end audio policy ----

#
# AltScreen (optional): if the CarPlay cluster-VIDEO hook is installed, preload
# it AFTER libcarplay_hook.so. Both hooks interpose AirPlayCopyServerInfo and
# AirPlayReceiverSession{Setup,Control,TearDown}, so libcarplay_hook.so must
# precede libaltscreen111_mhi2q.so in LD_PRELOAD (especially over Wi-Fi where
# the wireless module prepares stream-111 keys first). Absent file => plain RGI.
# Validate wireless env and hook BEFORE spawning carplay_monitor.sh so a failed
# preflight never starts background monitors/renderers unnecessarily.
CP_VIDEO=0
if [ "${CARPLAY_DIO_OWNER_MODE:-}" = wireless ]; then
    # Per-unit access point, Bluetooth and receiver identity (wireless_autoconf).
    CP_ENV=${CP_ENV_FILE:-${CP_CONFIG:-/mnt/persist/carplay/wireless_carplay.env}}
    [ -r "$CP_ENV" ] || CP_ENV=$H/wireless_carplay.env
    [ -r "$CP_ENV" ] || startup_fail
    . "$CP_ENV" || startup_fail
    export CARPLAY_DIO_OWNER_MODE=wireless
    if [ -n "${CP_SI_EPOCH:-}" ]; then
        export CP_MDNS_MANAGED=1
        export CP_MDNS_BINARY=${CP_MDNS_BINARY:-/mnt/app/armle/usr/sbin/mdnsd}
    fi
    WIRELESS_HOOK=${CP_WIRELESS_HOOK:-$H/libcarplay_hook.so}
    [ -r "$WIRELESS_HOOK" ] || startup_fail
    # Cockpit map over Wi-Fi: the AltScreen hook takes stream 111's paired key from the
    # wireless module (carplay_wireless_alt_*), so it goes after the hook here too.
    # The marker (wireless_autoconf rewrites the env file) or CP_WIRELESS_ALT=0 leaves it
    # out; the wireless module then refuses stream 111 as well.
    [ -e "${CP_WIRELESS_ALT_OFF:-/mnt/app/root/carplay_wireless_alt.off}" ] && export CP_WIRELESS_ALT=0
    CP_PRELOAD="$WIRELESS_HOOK"
    if [ "${CP_WIRELESS_ALT:-1}" != 0 ] && [ -r "$H/libaltscreen111_mhi2q.so" ]; then
        CP_PRELOAD="$CP_PRELOAD:$H/libaltscreen111_mhi2q.so"
        CP_VIDEO=1
        echo "[startup] wireless session: altscreen hook present; dual LD_PRELOAD" >> "$WLOG"
    else
        echo "[startup] wireless session: hook only (no AltScreen over Wi-Fi)" >> "$WLOG"
    fi
else
    CP_PRELOAD="$H/libcarplay_hook.so"
    if [ -r "$H/libaltscreen111_mhi2q.so" ]; then
        CP_PRELOAD="$CP_PRELOAD:$H/libaltscreen111_mhi2q.so"
        CP_VIDEO=1
        echo "[startup] altscreen hook present; dual LD_PRELOAD" >> "$WLOG"
    fi
fi

# A wireless dio_manager outside SI (no CP_SI_EPOCH) is a bare receiver: no renderers.
if [ "${CARPLAY_DIO_OWNER_MODE:-}" != wireless ] || [ -n "${CP_SI_EPOCH:-}" ]; then
    [ -e "${CP_ALT_OFF:-/mnt/app/mibr-carplay111.noadvertise}" ] && CP_VIDEO=0
    MON_VIDEO=$CP_VIDEO LD_PRELOAD= "$H/carplay_monitor.sh" "$DIO_PID" </dev/null >>"$WLOG" 2>&1 &
    MONITOR_PID=$!
fi
export LD_PRELOAD="$CP_PRELOAD"

# Wireless installs: resolve dio_manager's libairplay.so from the installed app image.
[ -n "$WIRELESS_INSTALLED" ] && export LD_LIBRARY_PATH=/mnt/app/eso/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}

echo "[startup] exec dio_manager pid=$DIO_PID monitor=$MONITOR_PID" >> "$WLOG"
exec "$DIODIR/dio_manager" "$@"

# Preflight makes this reachable only for an exec/runtime loader failure.
STARTUP_EXEC_RC=$?
echo "[startup] exec dio_manager failed rc=$STARTUP_EXEC_RC" >> "$WLOG"
startup_fail
