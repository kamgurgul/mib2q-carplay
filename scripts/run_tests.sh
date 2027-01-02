#!/bin/sh
# Host-side C tests for the RGI hook framework and maneuver renderer.
# Java/renderer suites: test_route_info.sh, test_java_transports.sh,
# test_maneuver_native.sh.  Safe to run anywhere (no HU access).
set -e
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
if [ "$(uname)" = Darwin ]; then DEAD_STRIP=-Wl,-dead_strip; else DEAD_STRIP=-Wl,--gc-sections; fi
# Sources that set _POSIX_C_SOURCE lose RTLD_DEFAULT and MSG_DONTWAIT on macOS unless the
# Darwin extensions are asked for too (_GNU_SOURCE does this on Linux).
if [ "$(uname)" = Darwin ]; then HOST_EXT=-D_DARWIN_C_SOURCE; else HOST_EXT=; fi

# SANITIZE=1: every C test below is built with ASan + UBSan (any finding fails the run),
# and so are the HW301 bridge tests (test_hw301.sh). Other shell-script suites are not.
if [ "${SANITIZE:-0}" = 1 ]; then
    SAN_FLAGS="-g -fsanitize=address,undefined -fno-omit-frame-pointer -fno-sanitize-recover=undefined"
    cc() { command cc "$@" $SAN_FLAGS; }
    export SANITIZE="$SAN_FLAGS"     # test_hw301.sh takes SANITIZE as compiler flags
    # handle_segv=0: tests that crash a child on purpose keep their own handlers;
    # out-of-bounds accesses are still caught by the instrumentation.
    export ASAN_OPTIONS="${ASAN_OPTIONS:-detect_leaks=0:abort_on_error=1:handle_segv=0:handle_sigbus=0:allow_user_segv_handler=1}"
    export UBSAN_OPTIONS="${UBSAN_OPTIONS:-print_stacktrace=1:halt_on_error=1}"
    echo "SANITIZE=1: C tests built with ASan + UBSan"
fi

printf '%-32s ' maneuver_surface_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -ffunction-sections -fdata-sections -Imaneuver_render/hostcheck -Icommon \
    tests/maneuver_surface_test.c "$DEAD_STRIP" -lpthread -lm -o "$OUT/maneuver_surface"
"$OUT/maneuver_surface"

printf '%-32s ' gl_program_cache_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -Imaneuver_render/hostcheck -Icommon tests/gl_program_cache_test.c -o "$OUT/gl_program_cache"
"$OUT/gl_program_cache"

printf '%-32s ' render_idle_wait_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror tests/render_idle_wait_test.c -o "$OUT/render_idle_wait"
"$OUT/render_idle_wait"

printf '%-32s ' coverart_safety_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -pedantic -Ihook \
    tests/coverart_safety_test.c hook/coverart/jpeg_safety.c \
    -o "$OUT/coverart_safety"
"$OUT/coverart_safety"

printf '%-32s ' stock210_profile_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Ihook \
    tests/stock210_profile_test.c -o "$OUT/stock210_profile"
"$OUT/stock210_profile" tests/fixtures/airplay210_cn_k1004.profile

printf '%-32s ' applinks_hook_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -Ihook \
    tests/applinks_hook_test.c hook/applinks/applinks_hook.c \
    hook/coverart/coverart_stream.c hook/framework/iap2_protocol.c -lpthread -o "$OUT/applinks"
"$OUT/applinks"

printf '%-32s ' media_nav_hook_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -DENABLE_LOGGING=0 -DMEDIA_NAV_HOOK_TESTING -Ihook tests/media_nav_hook_test.c hook/media/media_nav_hook.c \
    hook/framework/iap2_protocol.c -lpthread -o "$OUT/media_nav_hook"
"$OUT/media_nav_hook"

# ---- Audio: Spatial Audio, Dolby Atmos and UpMix (luka-dev hook/audio) ----
# scripts/test_hook_audio.sh runs the same set on its own; the APAC decoder port has its
# own suite (make -C apac_decoder check, on the fixtures in apac_decoder/tests/fixtures).
printf '%-32s ' spatial_downmix_test
cc -std=c99 -O2 -Wall -Wextra -Werror -Ihook \
    tests/spatial_downmix_test.c hook/audio/spatial_downmix.c -lm -o "$OUT/downmix"
"$OUT/downmix" && echo OK

printf '%-32s ' stereo_upmix_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -pedantic -Ihook -DSPA_STEREO_UPMIX_TESTING \
    tests/stereo_upmix_test.c hook/audio/stereo_upmix.c \
    hook/audio/scene_engine_math.c hook/audio/scene_clusters.c hook/audio/scene_engine.c hook/audio/scene_mask.c \
    hook/audio/scene_voc.c hook/audio/scene_mask_worker.c -lm -lpthread -o "$OUT/upmix"
"$OUT/upmix" | tail -1

printf '%-32s ' scene_centre_test
cc -std=gnu99 -O2 -ffp-contract=off -Wall -Wextra -Werror -pedantic -Ihook \
    tests/scene_centre_test.c hook/audio/scene_engine_math.c hook/audio/scene_clusters.c hook/audio/scene_engine.c \
    -lm -o "$OUT/centre"
"$OUT/centre"

printf '%-32s ' rt_upmix_guard_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook tests/rt_upmix_guard_test.c -o "$OUT/rtguard"
"$OUT/rtguard"

printf '%-32s ' buffered_pcm_switch_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook \
    tests/buffered_pcm_switch_test.c hook/audio/spatial_downmix.c hook/audio/stereo_upmix.c \
    hook/audio/scene_engine_math.c hook/audio/scene_clusters.c hook/audio/scene_engine.c hook/audio/scene_mask.c \
    hook/audio/scene_voc.c -lm -o "$OUT/switch"
"$OUT/switch"

printf '%-32s ' media_route_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook tests/media_route_test.c -lpthread -o "$OUT/media_route"
"$OUT/media_route"

printf '%-32s ' pcm_io_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook tests/pcm_io_test.c -o "$OUT/pcm_io"
"$OUT/pcm_io"

printf '%-32s ' media_transport_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook tests/media_transport_test.c -o "$OUT/media_transport"
"$OUT/media_transport"

printf '%-32s ' receiver_wait_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook tests/receiver_wait_test.c -lpthread -o "$OUT/receiver_wait"
"$OUT/receiver_wait"

printf '%-32s ' aac_fifo_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook tests/aac_fifo_test.c -o "$OUT/aac_fifo"
"$OUT/aac_fifo"

printf '%-32s ' feedback_clock_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -Ihook -Ihook/audio tests/feedback_clock_test.c -o "$OUT/feedback_clock"
"$OUT/feedback_clock"

printf '%-32s ' apap_lifecycle_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook \
    tests/apap_lifecycle_test.c hook/audio/apap_lifecycle.c -o "$OUT/apap_lifecycle"
"$OUT/apap_lifecycle"

printf '%-32s ' soundcheck_test
cc -std=c99 -O2 -Wall -Wextra -Werror -pedantic -Ihook \
    tests/soundcheck_test.c hook/audio/soundcheck.c -lm -o "$OUT/soundcheck"
"$OUT/soundcheck"

# The production audio_hook.c with injected QSA/AirPlay/CF/loader boundaries, including the
# installer policies AUDIO_EXTERNAL_AMP and AUDIO_DEVA_PATCHED.
printf '%-32s ' audio_interposer_test
# Not piped: a pipeline would report tail's status and hide a failed assertion.
sh scripts/test_audio_interposers.sh > "$OUT/audio_interposers.log"
tail -1 "$OUT/audio_interposers.log"

# The whole type-103 path (APAP framing, decrypt, TLV split, APAC decode, reorder) against the
# PCM Apple's decoder produced for the same six packets.  The decoder is C++, the test C.
printf '%-32s ' apac_type103_test
mkdir -p "$OUT/apac"
for f in apac_decoder/src/*.cpp hook/audio/apac_bridge.cpp; do
    c++ -std=c++11 -O2 -Wall -Wextra -Werror -fno-exceptions -fno-rtti -Iapac_decoder/include -Ihook/audio \
        -c "$f" -o "$OUT/apac/$(basename "$f" .cpp).o"
done
for f in tests/apac_type103_test.c hook/audio/apap_crypto.c hook/audio/spatial_downmix.c; do
    cc -std=gnu99 -O2 -Wall -Wextra -Werror -Ihook -Ihook/audio -c "$f" -o "$OUT/apac/$(basename "$f" .c).o"
done
c++ "$OUT"/apac/*.o -o "$OUT/apac_type103" -lm
"$OUT/apac_type103" apac_decoder/tests/fixtures/frames.bin

# Needs a live session capture under captures/ (never committed): skips without one.
printf '%-32s ' apac_integration_test
c++ -std=c++11 -O2 -w -fno-exceptions -fno-rtti -Iapac_decoder/include -Ihook -Ihook/audio -x c++ \
    tests/apac_integration_test.c hook/audio/apap_crypto.c hook/audio/spatial_downmix.c \
    hook/audio/apac_bridge.cpp apac_decoder/src/*.cpp -o "$OUT/apac_integration"
"$OUT/apac_integration"

python3 tests/test_airplay_profile.py
python3 wireless/si/test_si_guard_layout.py

printf '%-32s ' si_switchport_fallback
python3 wireless/si/test_si_switchport.py

printf '%-32s ' coverart_stream_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -Ihook \
    tests/coverart_stream_test.c hook/coverart/coverart_stream.c \
    hook/framework/iap2_protocol.c -o "$OUT/coverart_stream"
"$OUT/coverart_stream"

printf '%-32s ' coverart_pipeline_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror \
    -Wno-unused-parameter -Wno-unused-variable -Wno-unused-but-set-variable \
    -Ihook "-DCOVERART_DIR=\"$OUT/artwork\"" tests/coverart_pipeline_test.c \
    hook/coverart/jpeg_safety.c hook/coverart/coverart_stream.c \
    hook/framework/iap2_protocol.c -lpthread -lz -lm -o "$OUT/coverart_pipeline"
"$OUT/coverart_pipeline"

printf '%-32s ' wireless_pairing_test
# hook/wireless/pairing_oss.c in a host shared library, driven by an independent Python client.
# Under SANITIZE=1 the library is instrumented, so the interpreter needs the runtimes first.
if [ "${SANITIZE:-0}" != 0 ] && [ "$(uname)" = Linux ]; then
    LD_PRELOAD="$(command cc -print-file-name=libasan.so):$(command cc -print-file-name=libubsan.so)" \
        ASAN_OPTIONS="$ASAN_OPTIONS:detect_leaks=0" python3 -I tests/test_wireless_pairing.py
else
    SANITIZE= python3 -I tests/test_wireless_pairing.py
fi

printf '%-32s ' rgd_lane_cache_test
python3 -I tests/test_rgd_lane_cache.py

printf '%-32s ' rgd_tlv_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-variable -Wno-unused-function \
    -DENABLE_LOGGING=0 -Ihook tests/rgd_tlv_test.c hook/routeguidance/rgd_tlv.c \
    -o "$OUT/rgd_tlv"
"$OUT/rgd_tlv"

printf '%-32s ' rgd_timeout_race_test
# Real RGI handler and timer: route end serialized against an active update (luka-dev e9e1291).
cc -std=gnu99 -O1 -DENABLE_LOGGING=0 -Ihook -Dbus_send_text=bus_send_text_unused \
    -c hook/framework/bus.c -o "$OUT/rgd_race_bus.o"
cc -std=gnu99 -O1 -DENABLE_LOGGING=0 -Ihook tests/rgd_timeout_race_test.c "$OUT/rgd_race_bus.o" \
    hook/routeguidance/rgd_tlv.c hook/framework/iap2_protocol.c hook/framework/signal_guard.c \
    -lpthread -o "$OUT/rgd_timeout_race"
"$OUT/rgd_timeout_race"

printf '%-32s ' inject_generation_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -DENABLE_LOGGING=0 -Ihook -Ihook/framework tests/inject_generation_test.c -o "$OUT/inject_generation"
"$OUT/inject_generation"

printf '%-32s ' iap2_dispatch_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function -Wno-unused-variable \
    -Wno-unused-but-set-variable -ffunction-sections -fdata-sections -Ihook \
    tests/iap2_dispatch_test.c hook/framework/iap2_protocol.c "$DEAD_STRIP" \
    -lpthread -ldl -o "$OUT/iap2_dispatch"
"$OUT/iap2_dispatch"

printf '%-32s ' state_trace_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -Ihook \
    -DENABLE_LOGGING=0 -DENABLE_STATE_TRACE=1 \
    tests/state_trace_test.c hook/framework/state_trace.c \
    hook/framework/iap2_protocol.c -o "$OUT/state_trace"
"$OUT/state_trace" && echo OK

printf '%-32s ' signal_guard_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -pedantic -Ihook \
    tests/signal_guard_test.c hook/framework/signal_guard.c \
    -o "$OUT/signal_guard"
"$OUT/signal_guard"

printf '%-32s ' bus_transport_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror \
    -Wno-unused-variable -Wno-unused-but-set-variable -Ihook \
    tests/bus_transport_test.c hook/framework/signal_guard.c \
    -lpthread -o "$OUT/bus_transport"
"$OUT/bus_transport"

printf '%-32s ' state_trace_logger_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -Ihook \
    -DENABLE_LOGGING=0 -DENABLE_STATE_TRACE=1 \
    tests/state_trace_logger_test.c hook/framework/logging.c \
    -lpthread -ldl -o "$OUT/state_trace_logger"
"$OUT/state_trace_logger" && echo OK

printf '%-32s ' local_protocols
python3 scripts/check_local_protocols.py

printf '%-32s ' install_dio_test
sh scripts/test_install_dio.sh

printf '%-32s ' logging_mib_test
sh scripts/test_logging_mib.sh
printf '%-32s ' aa_extract_test
sh scripts/test_aa_extract.sh
printf '%-32s ' gem_menu_test
sh scripts/test_gem_menu.sh

printf '%-32s ' supervisor_lifecycle_test
sh scripts/test_supervisor_lifecycle.sh

printf '%-32s ' startup_wireless_test
sh scripts/test_startup_wireless.sh

printf '%-32s ' install_listing_test
sh scripts/test_install_listing.sh

printf '%-32s ' install_payload_test
sh scripts/test_install_payload.sh

printf '%-32s ' install_wireless_test
sh scripts/test_install_wireless.sh

printf '%-32s ' rescue_card_test
bash scripts/test_rescue_card.sh

printf '%-32s ' install_audio_test
sh scripts/test_install_audio.sh

printf '%-32s ' install_firmware_test
sh scripts/test_install_firmware.sh

printf '%-32s ' java_variants_test
bash scripts/test_java_variants.sh

printf '%-32s ' altscreen_view_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -pedantic -Ialtscreen_render \
    tests/altscreen_view_test.c altscreen_render/view.c -lm -o "$OUT/altscreen_view"
"$OUT/altscreen_view"

printf '%-32s ' altscreen_policy_test
# Renderer session decisions: bounded hardware starts, yield stamp, hang-only persistence,
# key-frame pacing, frozen picture on a new connection.
mkdir -p "$OUT/altscreen_policy.d"
cc -std=gnu99 -O1 -Wall -Wextra -Werror -pedantic -Ialtscreen_render \
    tests/altscreen_policy_test.c altscreen_render/policy.c -o "$OUT/altscreen_policy"
"$OUT/altscreen_policy" "$OUT/altscreen_policy.d"

printf '%-32s ' altscreen_omx_core_test
# Process-wide OMX_Init (avoids Qualcomm libdiag waitfor_diag thread/channel leak on suspend/resume).
cat > "$OUT/fake_omx_core.c" <<'EOF'
#include "omx_il.h"
#include <string.h>
struct {
    int init_calls, deinit_calls, get_handle_calls, free_handle_calls;
    OMX_ERRORTYPE next_init_rc;
} g_fake_omx_state;
static int dummy_comp;
OMX_ERRORTYPE OMX_Init(void) { g_fake_omx_state.init_calls++; return g_fake_omx_state.next_init_rc; }
OMX_ERRORTYPE OMX_Deinit(void) { g_fake_omx_state.deinit_calls++; return 0; }
OMX_ERRORTYPE OMX_GetHandle(OMX_HANDLETYPE *h, const char *n, void *a, OMX_CALLBACKTYPE *c) {
    (void)n; (void)a; (void)c; g_fake_omx_state.get_handle_calls++; *h = &dummy_comp; return 0;
}
OMX_ERRORTYPE OMX_FreeHandle(OMX_HANDLETYPE h) {
    (void)h; g_fake_omx_state.free_handle_calls++; return 0;
}
OMX_ERRORTYPE OMX_ComponentNameEnum(char *out, OMX_U32 sz, OMX_U32 idx) {
    if (idx != 0) return OMX_ErrorNoMore;
    strncpy(out, "OMX.qcom.video.decoder.avc", sz - 1); out[sz - 1] = '\0'; return 0;
}
EOF
cc -std=gnu99 -O1 -Wall -Wextra -Werror -shared -fPIC -Ialtscreen_render \
    "$OUT/fake_omx_core.c" -o "$OUT/libfake_omx_core.so"
cc -std=gnu99 -O1 -Wall -Wextra -Werror -DALTR_OMX_CORE_TESTING -Ialtscreen_render \
    tests/altscreen_omx_core_test.c altscreen_render/omx_core.c -lpthread -ldl \
    -o "$OUT/altscreen_omx_core"
"$OUT/altscreen_omx_core" "$OUT/libfake_omx_core.so"
if grep -nE 'OMX_Deinit|omx_deinit' altscreen_render/hw_decode.c altscreen_render/omx_probe.c | grep -vE ':[0-9]+:[[:space:]]*/\*|:[0-9]+:[[:space:]]*\*'; then
    echo "FAIL: hw_decode.c / omx_probe.c must not call OMX_Deinit between sessions"
    exit 1
fi

printf '%-32s ' alt111_video_test
# CarPlay stream-111 core: a slow renderer skips to the next IDR instead of a reconnect.
cc -std=gnu99 -O1 -Wall -Wextra -Werror -pedantic -Ialtscreen_hook/include \
    tests/alt111_video_test.c altscreen_hook/src/alt111_video.c -o "$OUT/alt111_video"
"$OUT/alt111_video"

printf '%-32s ' alt111_settings_test
# The shipping gen2 URL builder: MMI CarPlay settings, guidance edges (needs no jar).
mkdir -p "$OUT/alt111_settings.d"
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -Ialtscreen_hook/include tests/alt111_settings_test.c altscreen_hook/src/alt111_profile.c \
    altscreen_hook/src/alt111_control.c altscreen_hook/src/alt111_video.c \
    altscreen_hook/src/alt111_resync.c -lpthread -ldl -o "$OUT/alt111_settings"
"$OUT/alt111_settings" "$OUT/alt111_settings.d"

printf '%-32s ' alt111_info_viewarea_test
# Issue #68: /info states the starting view like a VIEW press (initialViewArea + adjacentViewAreas).
mkdir -p "$OUT/alt111_info_viewarea.d"
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -Ialtscreen_hook/include tests/alt111_info_viewarea_test.c altscreen_hook/src/alt111_profile.c \
    altscreen_hook/src/alt111_control.c altscreen_hook/src/alt111_video.c \
    altscreen_hook/src/alt111_resync.c -lpthread -ldl -o "$OUT/alt111_info_viewarea"
"$OUT/alt111_info_viewarea" "$OUT/alt111_info_viewarea.d"

printf '%-32s ' alt111_log_test
# altscreen111.log off the AirPlay control path (HW301 screen SETUP window), rotation on /dev/shmem.
mkdir -p "$OUT/alt111_log.d"
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -Ialtscreen_hook/include tests/alt111_log_test.c altscreen_hook/src/alt111_profile.c \
    altscreen_hook/src/alt111_control.c altscreen_hook/src/alt111_video.c \
    altscreen_hook/src/alt111_resync.c -lpthread -ldl -o "$OUT/alt111_log"
"$OUT/alt111_log" "$OUT/alt111_log.d"

printf '%-32s ' alt111_wireless_test
# Cockpit map over wireless CarPlay: paired stream-111 key claim and ChaCha20-Poly1305 frames.
# -rdynamic: the receiver finds the stand-in hook exports via dlsym(RTLD_DEFAULT).
mkdir -p "$OUT/alt111_wireless.d"
cc -rdynamic -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -Ialtscreen_hook/include tests/alt111_wireless_test.c altscreen_hook/src/alt111_profile.c \
    altscreen_hook/src/alt111_control.c altscreen_hook/src/alt111_video.c \
    altscreen_hook/src/alt111_resync.c hook/wireless/pairing_crypto.c hook/wireless/monocypher/monocypher.c \
    hook/wireless/monocypher/monocypher-ed25519.c -lpthread -ldl -o "$OUT/alt111_wireless"
"$OUT/alt111_wireless" "$OUT/alt111_wireless.d" 2>/dev/null

printf '%-32s ' wireless_media_contract_test
# Upstream's hook/wireless/{media,wireless_hook}.c contracts, with the stream-111 admission the
# cockpit map uses over Wi-Fi (-DCARPLAY_WIRELESS_ALT=1, as build_hook.sh builds it).
# Section GC drops the paths the fixtures do not provide.
cc $HOST_EXT -DCARPLAY_WIRELESS_ALT=1 -D_GNU_SOURCE -O1 -g -pthread -DENABLE_LOGGING=0 -ffunction-sections -fdata-sections \
    tests/wireless_media_contract_main.c tests/wireless_owner_setup_test.c tests/wireless_media_contract_test.c \
    hook/wireless/mainhigh_control.c hook/wireless/iap_channel.c "$DEAD_STRIP" -ldl \
    -o "$OUT/wireless_media_contract"
# Not piped: a pipeline would report tail's status and hide a failed assertion.
"$OUT/wireless_media_contract" owner > "$OUT/wireless_media_contract.log"
tail -1 "$OUT/wireless_media_contract.log"

printf '%-32s ' iap_channel_runtime_test
# The Wi-Fi iAP channel's fixed port, RECORD relay, reconnect gate and teardown fence. -rdynamic:
# the channel finds the fixture's CoreFoundation stand-ins with dlsym().
cc $HOST_EXT -D_GNU_SOURCE -O1 -g -Wall -Wextra -Werror -pthread -DENABLE_LOGGING=0 \
    -DCP_IAP_DAEMON_PORT=57394u -DCP_IAP_CHANNEL_TEST_SESS_CTRL=1 \
    hook/wireless/iap_channel.c tests/iap_channel_runtime_test.c -ldl -rdynamic -o "$OUT/iap_channel_runtime"
"$OUT/iap_channel_runtime"

printf '%-32s ' wireless_semantic_test
cc -std=gnu99 -O1 -g -Wall -Wextra -Werror -Wno-unused-variable -Wno-unused-function -DHOOK_WIRELESS=1 \
    -DENABLE_LOGGING=0 -fsanitize=address,undefined -ffunction-sections -fdata-sections \
    tests/wireless_iap2_semantic_test.c hook/coverart/coverart_stream.c hook/coverart/jpeg_safety.c \
    hook/framework/iap2_protocol.c "$DEAD_STRIP" -lpthread -ldl -lz -o "$OUT/wireless_semantic"
"$OUT/wireless_semantic"

printf '%-32s ' airplay_seams_teardown_test
cc -std=gnu99 -O1 -g -Wall -Wextra -Werror -Wno-unused-variable -Wno-unused-but-set-variable \
    -fsanitize=address,undefined -Ihook -Ihook/framework \
    tests/airplay_seams_teardown_test.c -lpthread -o "$OUT/airplay_seams_teardown"
"$OUT/airplay_seams_teardown"

printf '%-32s ' alt111_control_test
cc -std=gnu99 -O2 -Wall -Wextra -Werror -pedantic -Ialtscreen_hook/include \
    tests/alt111_control_test.c altscreen_hook/src/alt111_control.c \
    altscreen_hook/src/alt111_profile.c -o "$OUT/alt111_control"
"$OUT/alt111_control"

printf '%-32s ' hw301_bridge_tests
sh scripts/test_hw301.sh

printf '%-32s ' aa_navxlate_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    tests/aa_navxlate_test.c -o "$OUT/aa_navxlate"
"$OUT/aa_navxlate"

printf '%-32s ' aa_trip_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -pthread -fsanitize=address,undefined \
    tests/aa_trip_test.c -o "$OUT/aa_trip"
"$OUT/aa_trip"

printf '%-32s ' aa_audio_probe_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -pthread -fsanitize=address,undefined \
    tests/aa_audio_probe_test.c aa_hook/aa_audio_probe.c -o "$OUT/aa_audio_probe"
"$OUT/aa_audio_probe"

printf '%-32s ' aa_upmix_test
sh scripts/test_aa_upmix.sh

printf '%-32s ' aa_uiconfig_test
# -rdynamic: the hook finds the fake queueOutgoing via dlsym(RTLD_DEFAULT) (Linux needs the export).
cc -rdynamic -std=gnu99 -O1 -Wall -Wextra -Werror -D_GNU_SOURCE -Wno-unused-function \
    "-DAA_VIEW_PATH=\"$OUT/aa_view\"" "-DAA_FILE_INSETS=\"$OUT/aa_insets\"" "-DAA_FILE_DPI=\"$OUT/aa_dpi\"" \
    "-DAA_THEME_PATH=\"$OUT/aa_theme\"" "-DAA_MARKER_DAYNIGHT=\"$OUT/aa_daynight\"" "-DAA_FILE_FPS=\"$OUT/aa_fps\"" \
    "-DAA_STREAM_PATH=\"$OUT/aa_stream\"" \
    tests/aa_uiconfig_test.c -ldl -o "$OUT/aa_uiconfig"
"$OUT/aa_uiconfig"

printf '%-32s ' aa_hook_gate_test
# _GNU_SOURCE: glibc hides dladdr/RTLD_NEXT without it (QNX and macOS do not).
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function -pthread -D_GNU_SOURCE \
    "-DAA_UNPINNED_PATH=\"$OUT/aa_unpinned\"" tests/aa_hook_gate_test.c aa_hook/aa_audio_probe.c -ldl -o "$OUT/aa_hook_gate"
"$OUT/aa_hook_gate"

printf '%-32s ' aa_receiver_profile_test
python3 -I tests/test_aa_receiver_profile.py

printf '%-32s ' maps_profile_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -DENABLE_LOGGING=0 -Ihook \
    "-DMAPS_PROFILE_OFF_PATH=\"$OUT/maps30.off\"" tests/maps_profile_test.c \
    hook/mapsprofile/maps_profile.c -o "$OUT/maps_profile"
"$OUT/maps_profile"

printf '%-32s ' tel_hook_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -DENABLE_LOGGING=0 -Ihook tests/tel_hook_test.c hook/telephony/tel_hook.c \
    hook/framework/iap2_protocol.c -o "$OUT/tel_hook"
"$OUT/tel_hook"

printf '%-32s ' vehicle_hook_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function \
    -DENABLE_LOGGING=0 -DVEHICLE_HOOK_TESTING -Ihook tests/vehicle_hook_test.c hook/vehicle/vehicle_hook.c \
    hook/framework/iap2_protocol.c -o "$OUT/vehicle_hook"
"$OUT/vehicle_hook"

printf '%-32s ' nav_boost_test
# The test interposes libc with ld --wrap, which macOS ld64 lacks; it runs on Linux (CI).
if printf 'int main(void){return 0;}\n' | cc -x c - -Wl,--wrap=open -o "$OUT/wrap_probe" 2>/dev/null; then
    cc -std=gnu99 -O1 -Wall -Wextra -Werror -Itests/stubs/qnx -Dmain=nav_boost_main \
        -c navboost/nav_boost.c -o "$OUT/nav_boost.o"
    cc -std=gnu99 -O1 -Wall -Wextra -Werror -Itests/stubs/qnx tests/nav_boost_test.c "$OUT/nav_boost.o" \
        -Wl,--wrap=open,--wrap=close,--wrap=opendir,--wrap=readdir,--wrap=closedir,--wrap=write \
        -o "$OUT/nav_boost"
    "$OUT/nav_boost"
else
    echo "SKIP: linker has no --wrap"
fi

printf '%-32s ' aa_tee_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Iaa_hook \
    tests/aa_tee_test.c aa_hook/aa_tee.c -lpthread -o "$OUT/aa_tee"
"$OUT/aa_tee"

printf '%-32s ' aa_yield_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Iaa_hook \
    "-DAA_HW_YIELD_PATH=\"$OUT/hw_yield\"" "-DAA_HW_ACTIVE_PATH=\"$OUT/hw_active\"" \
    -DAA_HW_YIELD_WAIT_MS=400u tests/aa_yield_test.c aa_hook/aa_yield.c -lpthread -o "$OUT/aa_yield"
"$OUT/aa_yield"

printf '%-32s ' aa_focus_test
# Opt-in video focus of the Android Auto cluster sink: pause while hidden, key-frame refocus.
mkdir -p "$OUT/aa_focus.d"
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Iaa_hook tests/aa_focus_test.c -o "$OUT/aa_focus"
"$OUT/aa_focus" "$OUT/aa_focus.d"

printf '%-32s ' altscreen_nal_fuzz
# Annex-B scanners on every phone byte: the hardware decoder's SPS/PPS split and the
# Android Auto tee's key-frame gate (structured + random, exact-size buffers).
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Ialtscreen_render -Iaa_hook \
    tests/altscreen_nal_fuzz.c aa_hook/aa_tee.c -lpthread -o "$OUT/altscreen_nal_fuzz"
"$OUT/altscreen_nal_fuzz"

printf '%-32s ' hw_yield_files
# The main-screen yield: both hooks write the files altscreen_render reads.
for f in yield active; do
    F=$(echo "$f" | tr a-z A-Z)
    aa=$(sed -n "s/^#define AA_HW_${F}_PATH *\"\([^\"]*\)\".*/\1/p" aa_hook/aa_hook.h)
    cp=$(sed -n "s/^#define ALTR_HW_${F}_PATH *\"\([^\"]*\)\".*/\1/p" altscreen_hook/libaltscreen111_gen2.c)
    rd=$(sed -n "s/^#define ALTR_HW_${F}_FILE *\"\([^\"]*\)\".*/\1/p" altscreen_render/main.c)
    [ -n "$aa" ] && [ "$aa" = "$cp" ] && [ "$aa" = "$rd" ] \
        || { echo "FAIL: hw_$f file: AA hook '$aa', CarPlay hook '$cp', renderer '$rd'"; exit 1; }
done
echo "hw_yield / hw_active: both hooks and the renderer agree"

printf '%-32s ' pause_hidden_marker
# One opt-in marker for both hooks; Java writes the Android Auto record the gal hook reads.
cp_m=$(sed -n 's/.*g_pause_hidden_marker = "\([^"]*\)".*/\1/p' altscreen_hook/libaltscreen111_gen2.c)
aa_m=$(sed -n 's/.*AA_MARKER_DIR "\(cluster_video[^"]*\)".*/\1/p' aa_hook/aa_hook.h)
aa_h=$(sed -n 's/^#define AA_HIDDEN_PATH *"\([^"]*\)".*/\1/p' aa_hook/aa_hook.h)
jv_h=$(sed -n 's/.*HIDDEN_PATH = "\([^"]*\)".*/\1/p' java_patch/com/luka/carplay/aa/AaClusterView.java)
[ -n "$cp_m" ] && [ "$cp_m" = "/mnt/app/root/$aa_m" ] && [ -n "$aa_h" ] && [ "$aa_h" = "$jv_h" ] \
    || { echo "FAIL: pause marker CarPlay '$cp_m' AA '$aa_m', hidden record hook '$aa_h' Java '$jv_h'"; exit 1; }
echo "pause marker $cp_m and hidden record $aa_h agree"

printf '%-32s ' frame_rate_file
# One file for the MMI setting, the CarPlay hook and the Android Auto hook.
cp_f=$(sed -n 's/.*g_fps_override_path = "\([^"]*\)".*/\1/p' altscreen_hook/libaltscreen111_gen2.c)
aa_f=$(sed -n 's/^#define AA_FILE_FPS *AA_MARKER_DIR "\([^"]*\)".*/\1/p' aa_hook/aa_hook.h)
grep -q "\"root/$aa_f\"" java_patch/com/luka/carplay/connectivity/CarPlaySettings.java \
    && [ -n "$aa_f" ] && [ "$cp_f" = "/mnt/app/root/$aa_f" ] \
    || { echo "FAIL: frame rate file CarPlay '$cp_f', Android Auto '$aa_f', or not the MMI setting's"; exit 1; }
echo "frame rate file $cp_f: both hooks and the MMI setting agree"

printf '%-32s ' carplay_stream_record
# The size CarPlay's hook asks the iPhone for is the one altscreen_render opens its decoder with.
cp_r=$(sed -n 's/.*g_stream_record_path = "\([^"]*\)".*/\1/p' altscreen_hook/libaltscreen111_gen2.c)
rd_r=$(sed -n 's/.*env_s("ALTR_CP_STREAM_FILE", "\([^"]*\)").*/\1/p' altscreen_render/main.c)
[ -n "$cp_r" ] && [ "$cp_r" = "$rd_r" ] || { echo "FAIL: stream record hook '$cp_r', renderer '$rd_r'"; exit 1; }
echo "stream record $cp_r: hook and renderer agree"

printf '%-32s ' disconnect_freeze_contract
# altscreen_render keeps window 99's last picture after a session ends until Java has
# switched the cockpit back to the stock context: longer than Java's worst case.
J=java_patch/com/luka/carplay/core/AltScreenModule.java
freeze=$(sed -n 's/^#define ALTR_DISCONNECT_FREEZE_MS *\([0-9]*\)u.*/\1/p' altscreen_render/main.c)
poll=$(sed -n 's/.*long POLL_MS = \([0-9]*\)L;.*/\1/p' "$J")
miss=$(sed -n 's/.*int MISS_DEBOUNCE = \([0-9]*\);.*/\1/p' "$J")
[ -n "$freeze" ] && [ -n "$poll" ] && [ -n "$miss" ] \
    && [ "$freeze" -gt $(( poll * (miss + 1) + 250 )) ] \
    || { echo "FAIL: freeze ${freeze:-?} ms vs Java ${poll:-?} ms x (${miss:-?}+1) + 250 ms switch"; exit 1; }
echo "last picture held ${freeze} ms > Java's $(( poll * (miss + 1) )) ms to restore the stock map"

printf '%-32s ' aa_tee_port
# The gal hook's tee and altscreen_render's Android Auto source must agree.
hook_port=$(sed -n 's/^#define AA_TEE_PORT_DEFAULT *\([0-9]*\).*/\1/p' aa_hook/aa_hook.h)
render_port=$(sed -n 's/.*env_i("ALTR_AA_TEE_PORT", \([0-9]*\)).*/\1/p' altscreen_render/main.c | sort -u)
[ -n "$hook_port" ] && [ "$hook_port" = "$render_port" ] \
    || { echo "FAIL: hook tee port '$hook_port' vs renderer '$render_port'"; exit 1; }
echo "Android Auto tee port $hook_port: hook and renderer agree"

printf '%-32s ' local_video_ports
# CarPlay tee (19820), AA tee (19821), Wireless AA USBDI bridge (19822) and capture (19823)
# must agree across components and stay pairwise distinct.
cp_tee=$(sed -n 's/^static int g_tee_port = \([0-9]*\);.*/\1/p' altscreen_hook/libaltscreen111_gen2.c)
cp_cap=$(sed -n 's/^static int g_capture_port = \([0-9]*\);.*/\1/p' altscreen_hook/libaltscreen111_gen2.c)
aa_wl_c=$(sed -n 's/^#define AA_WIRELESS_PORT_DEFAULT *\([0-9]*\).*/\1/p' aa_hook/aa_wireless.c)
aa_wl_rs=$(sed -n 's/^pub const AA_GAL_BRIDGE_PORT: u16 = \([0-9]*\);.*/\1/p' wireless/daemon/src/aa_wireless.rs)
aa_wl_si=$(sed -n 's/.*"AA_WIRELESS_PORT=\([0-9]*\)".*/\1/p' wireless/si/si_adapter.c)
[ -n "$cp_tee" ] && [ -n "$cp_cap" ] && [ -n "$aa_wl_c" ] \
    && [ "$aa_wl_c" = "$aa_wl_rs" ] && [ "$aa_wl_c" = "$aa_wl_si" ] \
    || { echo "FAIL: wireless AA bridge port mismatch c='$aa_wl_c' rs='$aa_wl_rs' si='$aa_wl_si'"; exit 1; }
distinct=$(printf '%s\n' "$cp_tee" "$hook_port" "$aa_wl_c" "$cp_cap" | sort -u | wc -l | tr -d ' ')
[ "$distinct" = 4 ] || { echo "FAIL: port collision cp_tee=$cp_tee aa_tee=$hook_port aa_wl=$aa_wl_c cap=$cp_cap"; exit 1; }
echo "ports distinct: cp_tee=$cp_tee aa_tee=$hook_port aa_wl=$aa_wl_c cap=$cp_cap"

printf '%-32s ' aa_startup_test
sh scripts/test_aa_startup.sh

printf '%-32s ' aa_wireless_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -pthread -D_GNU_SOURCE -Iaa_hook \
    tests/aa_wireless_test.c aa_hook/aa_wireless.c -lpthread -ldl -o "$OUT/aa_wireless"
"$OUT/aa_wireless"

printf '%-32s ' si_controller_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Wno-unused-function -Iwireless/si \
    wireless/si/test_si_controller.c wireless/si/si_wire.c wireless/si/si_policy.c \
    wireless/si/si_controller.c wireless/si/si_envv.c -lpthread -o "$OUT/si_controller"
"$OUT/si_controller"

printf '%-32s ' si_envv_test
cc -std=gnu99 -O1 -Wall -Wextra -Werror -Iwireless/si \
    wireless/si/test_envv_native.c wireless/si/si_envv.c -o "$OUT/si_envv"
"$OUT/si_envv"

printf '%-32s ' binpatch_py_check
python3 -m py_compile deploy/binpatch/btstack_patcher.py deploy/binpatch/si_wireless_patcher.py \
    deploy/binpatch/wifi_runtime.py deploy/binpatch/wireless_install.py
echo "binpatch py_compile: PASS"

printf '%-32s ' lane_guidance_test
cc -std=gnu99 -O1 -Wall -Wextra -Icommon tests/lane_guidance_test.c -o "$OUT/lane_guidance_test"
"$OUT/lane_guidance_test"

printf '%-32s ' renderer_peer_loss_test
cc -std=gnu99 -O1 -Wall -Wextra -Icommon tests/renderer_peer_loss_test.c -o "$OUT/renderer_peer_loss_test"
"$OUT/renderer_peer_loss_test"

printf '%-32s ' rgi_persistence_contract
# RouteManager stores DSIResponseContainer.isRgActive() at standby: phone RGI must use
# ClusterService.setCarPlayRgiActive(), never forge the navigation-wide flag (stale route resume).
B=java_patch/com/luka/carplay/rgd/BAPBridge.java
C=java_patch/de/audi/tghu/navi/app/cluster/ClusterService.java
if grep -nE '^[^*/]*\.setRgActive\(' "$B"; then echo "FAIL: BAPBridge forges DSIResponseContainer.setRgActive"; exit 1; fi
grep -q 'csRef.setCarPlayRgiActive(active)' "$B" && grep -q 'this.carplayRgiActive || this.env.getContainer().isRgActive()' "$C" \
    || { echo "FAIL: CarPlay RGI flag not wired through ClusterService"; exit 1; }
echo "phone RGI flag stays in ClusterService (no persisted rgActive forge)"
