/* CarPlay Hook Library - the module table.
 *
 * This is the whole wiring of the hook.  The framework never names a module;
 * it registers whatever stands here, in this order, at the first real Cinemo
 * boundary, and tears it down in reverse from its destructor.  What each
 * module wants from Identify, iAP2 messages and the raw transport is declared
 * in its own hook_module_def_t, next to the code that implements it.
 *
 * Copyright (c) 2026 LuKa (@LuKa_dev)
 */

#include "framework/hook_framework.h"

#include "routeguidance/rgd_hook.h"
#include "applinks/applinks_hook.h"
#include "media/media_nav_hook.h"
#include "coverart/coverart_hook.h"
#include "altzoom/altzoom_hook.h"
#include "telephony/tel_hook.h"
#include "vehicle/vehicle_hook.h"
#include "mapsprofile/maps_profile.h"
#if HOOK_WIRELESS
#include "wireless/wireless_hook.h"
#endif
/* HOOK_AUDIO=0 (scripts/build_hook.sh) leaves the type-103 audio module (Spatial Audio,
 * UpMix, luka-dev hook/audio) and its QSA/AirPlay audio interposers out of the build:
 * stock CarPlay audio, no libcarplay_apac.so. */
#if HOOK_AUDIO
#include "audio/audio_hook.h"
#endif

const hook_module_def_t* const hook_module_table[] = {
#if HOOK_WIRELESS
    /* Wireless CarPlay (luka-dev MHI2Q-2026-12-06): pairing, the encrypted control channel and
     * media.  First, as upstream: it owns the HTTP seams and gates SETUP.  Inert unless
     * dio_manager runs in wireless owner mode. */
    &wireless_module_def,
#endif
    &rgd_module_def,
    &coverart_module_def,
    &applinks_module_def,
    &altzoom_module_def,
    &tel_module_def,
    &vehicle_module_def,
    &maps_profile_module_def,
    &media_nav_module_def,
#if HOOK_AUDIO
    /* Last, as upstream.  Processes samples only when the installer found an external
     * amplifier (AUDIO_EXTERNAL_AMP=1 from carplay_startup.sh). */
    &audio_module_def,
    &upmix_level_module_def,
#endif
};

const size_t hook_module_table_count = sizeof(hook_module_table) / sizeof(hook_module_table[0]);
