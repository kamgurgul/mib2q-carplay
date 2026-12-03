/*
 * altscreen_render — process-wide Qualcomm OMX core loader.
 *
 * On MHI2Q (QNX 6.5), libOmxCore.so's OMX_Init() calls Qualcomm's Diag_LSM_Init,
 * which spawns a "waitfor_diag" thread and a QNX channel polling for /dev/diag
 * (absent on the head unit). OMX_Deinit() does not stop that thread or close its
 * channel, so calling OMX_Init()/OMX_Deinit() on every hardware decoder session
 * (main-screen yield suspend/resume or session reconnect) leaked a polling thread
 * and channel every cycle (12 threads / 468 s CPU in systracker log.268).
 *
 * Keeping libOmxCore.so loaded and OMX_Init() initialized once per process — and
 * cycling only OMX_GetHandle()/OMX_FreeHandle() per session — matches stock
 * displaymanager, videoCore, vpeCore and videoencoderservice (1 waitfor_diag
 * thread for the lifetime of the process) while still releasing the Venus Vdec
 * slot on every suspend/close.
 *
 * Copyright (c) 2026
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef ALTR_OMX_CORE_H
#define ALTR_OMX_CORE_H

#include "omx_il.h"

typedef struct {
    omx_fn_get_handle get_handle;
    omx_fn_free_handle free_handle;
    omx_fn_name_enum name_enum;
} altr_omx_core_t;

/* Load libOmxCore.so and call OMX_Init() once per process. Returns the function
 * table on success, NULL on failure (a later call retries until OMX_Init succeeds). */
const altr_omx_core_t *altr_omx_core_acquire(void);

/* Same as altr_omx_core_acquire(), with explicit library path lists (for tests).
 * deps is a NULL-terminated array of NULL-terminated candidate path lists
 * (preloaded best-effort with RTLD_GLOBAL); core_paths is a NULL-terminated list
 * of candidate paths for libOmxCore.so. */
const altr_omx_core_t *altr_omx_core_acquire_from(const char *const *const *deps,
                                                  const char *const *core_paths);

#ifdef ALTR_OMX_CORE_TESTING
/* Reset singleton state between independent unit test cases. */
void altr_omx_core_reset_for_test(void);
#endif

#endif /* ALTR_OMX_CORE_H */
