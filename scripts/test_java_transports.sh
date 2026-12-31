#!/bin/bash
# Compile shipping Java 1.4 sources, then exercise input and local transports.
set -euo pipefail
PROJECT_DIR=$(cd "$(dirname "$0")/.." && pwd)
. "$PROJECT_DIR/scripts/stock_env.sh"
stock_require jar jdk
TEST_JDK="$JDK"
bash "$PROJECT_DIR/scripts/build_java.sh"
TEST_DIR=$(mktemp -d)
trap 'rm -rf "$TEST_DIR"' EXIT
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar" -d "$TEST_DIR" \
    "$PROJECT_DIR/tests/CarplayBusTransportTest.java" \
    "$PROJECT_DIR/tests/RendererServerTransportTest.java" \
    "$PROJECT_DIR/tests/TouchpadControllerTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar" TouchpadControllerTest
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar" com.luka.carplay.bus.CarplayBusTransportTest
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar" com.luka.carplay.rgd.RendererServerTransportTest

# Timers, sockets and phone takeover (luka-dev 2026-12): settings replay and bind retry, BT profiles
# restored to the right phone, and the car's own route stopped only by the phone that took over.
"$TEST_JDK/bin/javac" -nowarn -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/CarPlaySettingsSocketTest.java" \
    "$PROJECT_DIR/tests/CarPlayBtProfileGuardTest.java" "$PROJECT_DIR/tests/NativeRouteStopTest.java" \
    "$PROJECT_DIR/tests/AppLinksPersistenceTest.java"
for t in com.luka.carplay.bus.CarPlaySettingsSocketTest CarPlayBtProfileGuardTest com.luka.carplay.rgd.NativeRouteStopTest; do
    "$TEST_JDK/bin/java" -Xverify:none \
        -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" "$t"
done
# App shortcuts reach the disk in order: slow writes, a failed write, an HMI restart, a hook swap.
for sample in normal slow retry handover; do
    mkdir -p "$TEST_DIR/applinks/$sample"
    for run in "$sample" restart; do
        [ "$run" = restart ] && [ "$sample" = handover ] && continue
        "$TEST_JDK/bin/java" -Xverify:none \
            -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
            AppLinksPersistenceTest "$TEST_DIR/applinks/$sample" "$run"
    done
done

# Spatial Audio / UpMix settings and the Sound processing profiles (luka-dev hook/audio, tone):
# installer policy, 4 profiles with zero-dropout switches, the OEM submenu, drawer format badges.
# SoundProcessingProfilesTest reads the badge PNGs from deploy/hmi, relative to the repo root.
"$TEST_JDK/bin/javac" -nowarn -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/SoundControlAvailabilityTest.java" \
    "$PROJECT_DIR/tests/SoundProcessingPersistTest.java" "$PROJECT_DIR/tests/SoundProcessingProfilesTest.java" \
    "$PROJECT_DIR/tests/UpmixSettingTest.java"
for t in SoundControlAvailabilityTest SoundProcessingPersistTest SoundProcessingProfilesTest com.luka.carplay.core.UpmixSettingTest; do
    (cd "$PROJECT_DIR" && "$TEST_JDK/bin/java" -Xverify:none \
        -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" "$t")
done

# CarPlay speech/call audio without the serial route wait, CarPlay kept as the last audio source
# (scripts/AudioLatencyPatch.java + CarPlayAudioFocusPolicy), on the real patched stock classes.
"$TEST_JDK/bin/javac" -nowarn -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/AudioLatencyPatchTest.java" "$PROJECT_DIR/tests/ReleaseAudioFocusPolicyTest.java"
for t in AudioLatencyPatchTest ReleaseAudioFocusPolicyTest; do
    "$TEST_JDK/bin/java" -Xverify:none -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" "$t"
done

# Cluster now playing: metadata / artwork clears, YouTube Music track-skip guard, call/speech
# audio focus (luka-dev 2026-11). Recents and ETA in the HU's local time.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/NowPlayingClearTest.java" "$PROJECT_DIR/tests/HuTimePresentationTest.java"
"$TEST_JDK/bin/java" -Xverify:none -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    NowPlayingClearTest
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    HuTimePresentationTest

# Wireless CarPlay cold start: the HMI-ready marker for the daemon's gate, and the BT beacon
# switch held while stock Bluetooth reconnects a phone.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/HmiReadyMarkerTest.java" \
    "$PROJECT_DIR/tests/BtBeaconReconnectDeferTest.java" \
    "$PROJECT_DIR/tests/AaBtProbePolicyTest.java" \
    "$PROJECT_DIR/tests/SmartphoneDeviceListLoggerTest.java" \
    "$PROJECT_DIR/tests/HotspotDataPromptTest.java" \
    "$PROJECT_DIR/tests/DeviceListRestoreFilterTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.connectivity.HmiReadyMarkerTest "$TEST_DIR/hmi-ready"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    de.audi.app.data.core.online.HotspotDataPromptTest
# Stale wireless Android Auto / CarLife entries dropped from the MMI's saved phone list.
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    de.audi.app.terminalmode.device.DeviceListRestoreFilterTest "$TEST_DIR/phone-list"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.connectivity.BtBeaconReconnectDeferTest "$TEST_DIR/bt-beacon"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.connectivity.AaBtProbePolicyTest "$TEST_DIR/aa-probe"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.connectivity.SmartphoneDeviceListLoggerTest

# Save 034: wired USB Android Auto hands over cleanly over active/activating Wireless CarPlay.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/UsbAndroidAutoHandoverTest.java" "$PROJECT_DIR/tests/SmartphoneDeleteTest.java" \
    "$PROJECT_DIR/tests/PhoneReminderTest.java" \
    "$PROJECT_DIR/tests/stubs/reminder/de/mib/swdiagnosis/wirelesscharging/IWirelessChargingDiagComponent.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    com.luka.carplay.core.PhoneReminderTest "$TEST_DIR/reminder.conf"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.core.SmartphoneDeleteTest "$TEST_DIR/delete-policy"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.core.UsbAndroidAutoHandoverTest "$TEST_DIR/usb-aa-handover"

# Vehicle data -> CMD_VEHICLE wire layout (hook/vehicle reads the same 14 bytes).
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/VehicleDataEncodingTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.core.VehicleDataEncodingTest

# Cluster phone tab: Android Auto's FctID 14 type 6 reaches the VC as HFP 3.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/GatedPhoneAndroidAutoTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.telephony.GatedPhoneAndroidAutoTest

# Cluster phone tab: a favorite's contact-formatted number dials as a clean tel: URL.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/GatedPhoneDialTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.telephony.GatedPhoneDialTest

# Cluster phone tab: an iPhone registration status not reported since a reconnect is no "!".
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/GatedPhoneCommTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.telephony.GatedPhoneCommTest

# Android Auto: the wheel roller press toggles the route-info line, never Select on the phone.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/AndroidAutoRollerTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" AndroidAutoRollerTest

# Cluster phone tab: dio_manager's orphaned call entries hidden, hang-up never stuck.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/GatedPhoneCallsTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.telephony.GatedPhoneCallsTest

# HU phone app: the CarPlay popup is skipped on every entry of its state, also when the phone
# app's deep history brings it back with no guard (issue #69). Real stock PhoneSMM tables.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/CarPlayDisclaimerSkipTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    com.luka.carplay.telephony.CarPlayDisclaimerSkipTest

# Power-on: a startDomain the target app dropped is re-sent, against the real stock DomainHandler.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/DomainStartRescueTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.core.DomainStartRescueTest

# Cluster video liveness: the renderer's seq heartbeat, counted in Java's own polls.
mkdir -p "$TEST_DIR/live"
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/AltScreenLivenessTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.core.AltScreenLivenessTest "$TEST_DIR/live"

# Map choice survives reboot/reconnect; long press also resumes a paused phone stream.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/ScreenLongPressTest.java" "$PROJECT_DIR/tests/ClusterMapPreferenceTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    com.luka.carplay.core.ClusterMapPreferenceTest "$TEST_DIR/map-preference"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    com.luka.carplay.core.ScreenLongPressTest "$TEST_DIR/map-screen"

# Issue #75: the cluster encoder stays stock's unless a session needs ctx 80/81/82, and is handed
# back with stock's context and rate (not ctx 74 at 30 fps until the next reboot).
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/ScreenClusterHandbackTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    com.luka.carplay.core.ScreenClusterHandbackTest "$TEST_DIR/handback"

# Issue #68: the cockpit layout reaches a new session's hook at bus HELLO, before /info.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/AltZoneHelloTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    com.luka.carplay.cluster.AltZoneHelloTest

# Siri on a short voice-key press is opt-in (marker); default = stock car voice control.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/SiriShortPressTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" SiriShortPressTest

# Issue #113: exercise the patched stock short-release command, including its non-AA branches.
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    -d "$TEST_DIR" "$PROJECT_DIR/tests/AaVoiceShortcutTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR:$OSGI_LIBS" \
    com.luka.carplay.aa.AaVoiceShortcutTest

# Android Auto adapter: event sequence -> RouteGuidance text frames, lanes, views, VC gate.
mkdir -p "$TEST_DIR/aa"
"$TEST_JDK/bin/javac" -encoding UTF-8 \
    -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" -d "$TEST_DIR/aa" \
    "$PROJECT_DIR/tests/AaRouteStateTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR/aa:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.aa.AaRouteStateTest

# Real native rich-navigation parser -> record -> Java -> existing BAP trip outputs.
cc -std=gnu99 -O1 -Wall -Wextra -Werror -pthread \
    "$PROJECT_DIR/tests/aa_trip_test.c" -o "$TEST_DIR/aa_trip"
"$TEST_DIR/aa_trip" "$TEST_DIR/aa_trip.bin"
"$TEST_JDK/bin/javac" -encoding UTF-8 \
    -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" -d "$TEST_DIR/aa" \
    "$PROJECT_DIR/tests/AaTripDetailsTest.java"
"$TEST_JDK/bin/java" -cp "$TEST_DIR/aa:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" \
    com.luka.carplay.aa.AaTripDetailsTest "$TEST_DIR/aa_trip.bin"

# Exercise the actual lifecycle worker against controllable external modules.
mkdir -p "$TEST_DIR/lifecycle"
"$TEST_JDK/bin/javac" -encoding UTF-8 -cp "$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" -d "$TEST_DIR/lifecycle" \
    "$PROJECT_DIR/java_patch/com/luka/carplay/core/CarPlayApp.java" \
    "$PROJECT_DIR/java_patch/com/luka/carplay/core/Module.java" \
    "$PROJECT_DIR/tests/CarPlayAppLifecycleTest.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/com/luka/carplay/core/LifecycleFixtures.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/com/luka/carplay/bus/CarplayBus.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/com/luka/carplay/framework/Log.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/com/luka/carplay/pdc/PdcSmallStageGuard.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/de/audi/app/terminalmode/IContext.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/de/audi/atip/base/IFrameworkAccess.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/com/luka/carplay/connectivity/WirelessSettings.java" \
    "$PROJECT_DIR/tests/stubs/app-lifecycle/com/luka/carplay/connectivity/CarPlayBtProfileGuard.java"
for scenario in publication during-start replug failure bounce owners wireless; do
    "$TEST_JDK/bin/java" -cp "$TEST_DIR/lifecycle:$PROJECT_DIR/build/carplay_hook.jar:$STOCK_JAR" com.luka.carplay.core.CarPlayAppLifecycleTest "$scenario"
done
# Parking resource policy also uses the freshly built shipping JAR.
bash "$PROJECT_DIR/scripts/test_pdc.sh"

