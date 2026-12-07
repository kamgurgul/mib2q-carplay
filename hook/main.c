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
#include "coverart/coverart_hook.h"
#include "altzoom/altzoom_hook.h"
#include "telephony/tel_hook.h"
#include "vehicle/vehicle_hook.h"
#include "mapsprofile/maps_profile.h"
#if HOOK_WIRELESS
#include "wireless/wireless_hook.h"
#endif
#ifdef HOOK_CURSOR_OVERLAY
#include "touch_cursor/cursor_overlay.h"
#endif
#ifdef HOOK_TOUCH_CURSOR
#include "touch_cursor/pinch.h"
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
    &altzoom_module_def,
    &tel_module_def,
    &vehicle_module_def,
    &maps_profile_module_def,
#ifdef HOOK_CURSOR_OVERLAY
    /* MMI touchpad cursor ring (luka-dev): displayable 97, inert unless switched on in the GEM. */
    &cursor_overlay_module,
#endif
#ifdef HOOK_TOUCH_CURSOR
    /* Two-finger pan and pinch for the cursor (luka-dev): multitouch Eso_TouchScreen, wireless
     * build only (AirPlay seams).  Inert unless switched on in the GEM. */
    &cursor_pinch_module,
#endif
};

const size_t hook_module_table_count = sizeof(hook_module_table) / sizeof(hook_module_table[0]);
