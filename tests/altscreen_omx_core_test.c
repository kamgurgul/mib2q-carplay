/*
 * Host unit test for altscreen_render/omx_core.c (process-wide OMX_Init).
 *
 * Verifies that repeated decoder session opens (suspend/resume, reconnect,
 * omx_probe) call OMX_Init() only once per process and never OMX_Deinit(),
 * avoiding the Qualcomm libdiag waitfor_diag thread/channel leak (log.268).
 *
 * Expects argv[1] = path to fake libOmxCore shared library built by run_tests.sh.
 */
#include "omx_core.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct {
    int init_calls;
    int deinit_calls;
    int get_handle_calls;
    int free_handle_calls;
    OMX_ERRORTYPE next_init_rc;
} fake_omx_state_t;

static int fails = 0;

#define CHECK(cond, msg)                                                    \
    do {                                                                    \
        if (!(cond)) {                                                      \
            fprintf(stderr, "FAIL (%s:%d): %s\n", __FILE__, __LINE__, msg); \
            fails++;                                                        \
        }                                                                   \
    } while (0)

int main(int argc, char **argv) {
    void *fake;
    fake_omx_state_t *st;
    const char *core_paths[3];
    const char *bad_paths[2] = {"/nonexistent/libOmxCore_does_not_exist.so", NULL};
    const altr_omx_core_t *c1, *c2, *c3;
    OMX_HANDLETYPE h = NULL;
    OMX_CALLBACKTYPE cbs = {NULL, NULL, NULL};
    char name[32];

    if (argc < 2) {
        fprintf(stderr, "usage: %s <fake_omx_core.so>\n", argv[0]);
        return 2;
    }

    fake = dlopen(argv[1], RTLD_NOW | RTLD_GLOBAL);
    CHECK(fake != NULL, "dlopen fake OMX core");
    if (!fake) return 1;
    st = (fake_omx_state_t *)dlsym(fake, "g_fake_omx_state");
    CHECK(st != NULL, "dlsym g_fake_omx_state");
    if (!st) return 1;

    core_paths[0] = "/nonexistent/first_candidate.so";
    core_paths[1] = argv[1];
    core_paths[2] = NULL;

    /* 1. Missing library returns NULL and leaves singleton uninitialized. */
    altr_omx_core_reset_for_test();
    CHECK(altr_omx_core_acquire_from(NULL, bad_paths) == NULL, "missing lib returns NULL");
    CHECK(st->init_calls == 0, "missing lib did not call OMX_Init");

    /* 2. Transient OMX_Init failure returns NULL and can be retried. */
    altr_omx_core_reset_for_test();
    st->init_calls = st->deinit_calls = st->get_handle_calls = st->free_handle_calls = 0;
    st->next_init_rc = 0x80001001u;
    CHECK(altr_omx_core_acquire_from(NULL, core_paths) == NULL, "failed OMX_Init returns NULL");
    CHECK(st->init_calls == 1, "failed OMX_Init attempted once");
    CHECK(st->deinit_calls == 0, "failed OMX_Init never calls OMX_Deinit");

    /* 3. Subsequent success caches the core: 12 acquire cycles => still 1 successful OMX_Init. */
    st->next_init_rc = 0;
    c1 = altr_omx_core_acquire_from(NULL, core_paths);
    CHECK(c1 != NULL, "retry after failure succeeds");
    CHECK(st->init_calls == 2, "OMX_Init called once more on retry");
    for (int i = 0; i < 12; ++i) {
        c2 = altr_omx_core_acquire_from(NULL, core_paths);
        CHECK(c2 == c1, "subsequent acquire returns cached singleton");
        CHECK(c2->get_handle(&h, "OMX.qcom.video.decoder.avc", NULL, &cbs) == 0 && h != NULL,
              "OMX_GetHandle works across sessions");
        CHECK(c2->free_handle(h) == 0, "OMX_FreeHandle works across sessions");
        h = NULL;
    }
    CHECK(st->init_calls == 2, "OMX_Init not called again across 12 suspend/resume cycles");
    CHECK(st->deinit_calls == 0, "OMX_Deinit never called between sessions");
    CHECK(st->get_handle_calls == 12, "OMX_GetHandle called 12 times");
    CHECK(st->free_handle_calls == 12, "OMX_FreeHandle called 12 times");

    /* 4. Optional OMX_ComponentNameEnum is exposed. */
    c3 = altr_omx_core_acquire_from(NULL, core_paths);
    CHECK(c3 && c3->name_enum != NULL, "OMX_ComponentNameEnum resolved");
    if (c3 && c3->name_enum) CHECK(c3->name_enum(name, sizeof(name), 0) == 0, "OMX_ComponentNameEnum callable");

    if (fails) {
        fprintf(stderr, "altscreen_omx_core_test: %d failure(s)\n", fails);
        return 1;
    }
    printf("altscreen_omx_core_test: ok (12 sessions, 1 OMX_Init, 0 OMX_Deinit)\n");
    return 0;
}
