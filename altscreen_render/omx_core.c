/*
 * altscreen_render — process-wide Qualcomm OMX core loader (see omx_core.h).
 *
 * Copyright (c) 2026
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "omx_core.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdio.h>

static pthread_mutex_t g_omx_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_omx_ready = 0;
static int g_omx_deps_loaded = 0;
static void *g_omx_dl = NULL;
static altr_omx_core_t g_omx_core;

static void *open_first(const char *const *paths, int log_loaded)
{
    void *h = NULL;
    if (!paths) return NULL;
    for (; *paths && !h; ++paths) {
        h = dlopen(*paths, RTLD_NOW | RTLD_GLOBAL);
        if (h && log_loaded)
            fprintf(stderr, "omx_core: loaded %s\n", *paths);
    }
    return h;
}

const altr_omx_core_t *altr_omx_core_acquire_from(const char *const *const *deps,
                                                  const char *const *core_paths)
{
    omx_fn_init omx_init;
    omx_fn_get_handle get_handle;
    omx_fn_free_handle free_handle;
    omx_fn_name_enum name_enum;
    OMX_ERRORTYPE err;

    pthread_mutex_lock(&g_omx_lock);
    if (g_omx_ready) {
        pthread_mutex_unlock(&g_omx_lock);
        return &g_omx_core;
    }

    if (!g_omx_deps_loaded && deps) {
        for (; *deps; ++deps)
            (void)open_first(*deps, 0);
        g_omx_deps_loaded = 1;
    }

    if (!g_omx_dl) {
        g_omx_dl = open_first(core_paths, 1);
        if (!g_omx_dl) {
            const char *dlerr = dlerror();
            fprintf(stderr, "omx_core: libOmxCore.so not loadable: %s\n",
                    dlerr ? dlerr : "unknown error");
            pthread_mutex_unlock(&g_omx_lock);
            return NULL;
        }
    }

    omx_init = (omx_fn_init)dlsym(g_omx_dl, "OMX_Init");
    get_handle = (omx_fn_get_handle)dlsym(g_omx_dl, "OMX_GetHandle");
    free_handle = (omx_fn_free_handle)dlsym(g_omx_dl, "OMX_FreeHandle");
    name_enum = (omx_fn_name_enum)dlsym(g_omx_dl, "OMX_ComponentNameEnum");
    if (!omx_init || !get_handle || !free_handle) {
        fprintf(stderr, "omx_core: core lacks OMX_Init/GetHandle/FreeHandle\n");
        pthread_mutex_unlock(&g_omx_lock);
        return NULL;
    }

    err = omx_init();
    if (err != 0) {
        fprintf(stderr, "omx_core: OMX_Init failed (0x%x)\n", err);
        pthread_mutex_unlock(&g_omx_lock);
        return NULL;
    }

    g_omx_core.get_handle = get_handle;
    g_omx_core.free_handle = free_handle;
    g_omx_core.name_enum = name_enum;
    g_omx_ready = 1;
    pthread_mutex_unlock(&g_omx_lock);
    return &g_omx_core;
}

const altr_omx_core_t *altr_omx_core_acquire(void)
{
    static const char *const dep_ctx[] = {
        "/mnt/app/armle/lib/libomxctx.so.1", "libomxctx.so.1", NULL
    };
    static const char *const dep_base[] = {
        "/mnt/app/armle/lib/libOmxBase.so", "libOmxBase.so", NULL
    };
    static const char *const *const deps[] = { dep_ctx, dep_base, NULL };
    static const char *const core_paths[] = {
        "/mnt/app/armle/lib/libOmxCore.so", "libOmxCore.so", NULL
    };
    return altr_omx_core_acquire_from(deps, core_paths);
}

#ifdef ALTR_OMX_CORE_TESTING
void altr_omx_core_reset_for_test(void)
{
    pthread_mutex_lock(&g_omx_lock);
    g_omx_ready = 0;
    g_omx_deps_loaded = 0;
    g_omx_dl = NULL;
    g_omx_core.get_handle = NULL;
    g_omx_core.free_handle = NULL;
    g_omx_core.name_enum = NULL;
    pthread_mutex_unlock(&g_omx_lock);
}
#endif
