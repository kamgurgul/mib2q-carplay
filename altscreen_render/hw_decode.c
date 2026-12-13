/*
 * altscreen_render — hardware H.264 decode into the cluster window (see hw_decode.h).
 *
 * Mirrors stock dio_manager (libairplay.so dio::COMXVideoDecoder + CScreenRender):
 *   - OMX.qcom.video.decoder.avc from /mnt/app/armle/lib/libOmxCore.so;
 *   - output buffers = the QNX screen window buffers (OMX_UseBuffer), window format
 *     from convertColorFormatOMX2Screen (0x7F000004 -> 0x1000C, tiled NV12) and
 *     usage 0x86 (stock's 0x486 minus OVERLAY: the cluster is composited+captured);
 *   - SPS/PPS as OMX_BUFFERFLAG_CODECCONFIG (0x80), pictures as ENDOFFRAME (0x10)
 *     (COMXVideoDecoder::job_decodeFrame);
 *   - decode-order output via OMX.QCOM.index.config.video.DisplayPictureBuffer
 *     (COMXVideoDecoder::enableDecoderOrderMode), lowest latency for CarPlay's
 *     B-frame-free stream.
 * Probe values on the car for 1440x540 (log sets 009/010): output 12 buffers of
 * 1278000 bytes, stride 1536, slice height 544, colour 0x7F000004.
 *
 * Safety: before any buffer is handed to the decoder the screen buffers are
 * checked against the decoder's layout (pointer present, stride and chroma
 * offset as the decoder will write them). A mismatch means "fall back", never
 * "let the decoder write past a screen buffer".
 *
 * Copyright (c) 2026
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "../common/render_log.h"
#include "hw_decode.h"
#include "nal.h"

#ifdef PLATFORM_QNX

#include "cluster_surface.h"
#include "omx_core.h"
#include "omx_il.h"

#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <libavcodec/avcodec.h>

#define HW_MAX_OUT  32
#define HW_MAX_IN   8
#define HW_FRAME_US 33333

struct altr_hwdec {
    int width, height;          /* coded stream size: decoder ports + hidden decode window */
    altr_view_t view;           /* shown rectangle, blitted 1:1 into window 99 */
    int disp_id;                /* displayable of window 99 */
    cluster_surface_t *cs;      /* visible RGBA window 99 (composited + captured) */
    screen_window_t win;
    screen_context_t sctx;
    screen_window_t dwin;       /* hidden decode window: the decoder's output buffers */
    screen_buffer_t sbuf[HW_MAX_OUT];
    uint8_t *sptr[HW_MAX_OUT];

    omx_fn_free_handle omx_free_handle;
    OMX_HANDLETYPE h;
    OMX_COMPONENTTYPE *c;
    OMX_PARAM_PORTDEFINITIONTYPE indef, outdef;

    OMX_BUFFERHEADERTYPE *in[HW_MAX_IN];
    int nin;
    int in_free[HW_MAX_IN];
    int nin_free;
    OMX_BUFFERHEADERTYPE *out[HW_MAX_OUT];
    int nout;

    pthread_mutex_t lock;
    pthread_cond_t cond;
    OMX_U32 state;          /* last state reached (EventCmdComplete) */
    volatile int failed;
    volatile int wedged;    /* the video hardware stopped answering: never call into it again */
    int executing;
    int idle_requested;     /* SendCommand(OMX_StateIdle) issued; partial open must transition to Loaded */
    int in_fbd;             /* active on_fill_done() callbacks */
    int shown;              /* output index on screen, -1 */
    volatile uint64_t frames;
    uint64_t session_base_frames; /* frames at start of current decoder session (2 s watchdog after resume) */
    int64_t ts;
    uint64_t first_input_ms;
    int busy_drops;
    clockid_t wait_clock;       /* clock of cond: CLOCK_MONOTONIC, or CLOCK_REALTIME if refused */
    volatile int grid;          /* calibration ruler over each picture (main loop sets it) */
    int grid_failed_logged;
    volatile unsigned damaged;  /* damaged access units the decoder reported (keyframe requests) */

    AVCodecContext *pctx;
    AVCodecParserContext *parser;
};

/* ---- OMX callbacks (component threads) ---- */

static void mark_failed(altr_hwdec_t *d) {
    pthread_mutex_lock(&d->lock);
    d->failed = 1;
    pthread_cond_broadcast(&d->cond);
    pthread_mutex_unlock(&d->lock);
}

static OMX_ERRORTYPE on_event(OMX_HANDLETYPE h, void *app, OMX_U32 ev, OMX_U32 d1, OMX_U32 d2, void *p) {
    altr_hwdec_t *d = (altr_hwdec_t *)app;
    (void)h;
    (void)p;
    pthread_mutex_lock(&d->lock);
    if (ev == OMX_EventCmdComplete && d1 == OMX_CommandStateSet) {
        d->state = d2;
    } else if (ev == OMX_EventError) {
        /* A damaged access unit is recoverable; the next IDR repairs the picture.
         * Keep the component alive, as in Luka's October 29 release. Hardware and
         * timeout errors still take the existing guarded fallback path. */
        if (d->executing && (d1 == OMX_ErrorStreamCorrupt || d1 == OMX_ErrorMbErrorsInFrame)) {
            /* The main loop asks the phone for a key frame (tee back-channel) instead of
             * waiting for the next periodic one. */
            d->damaged++;
            fprintf(stderr, "hw_decode: damaged frame (OMX 0x%x), continuing\n", d1);
            pthread_mutex_unlock(&d->lock);
            return 0;
        }
        fprintf(stderr, "hw_decode: OMX error 0x%x data2=0x%x -> software fallback\n", d1, d2);
        d->failed = 1;
        /* Timeout / Hardware: the shared Venus core hung (issue #14: slog
         * VCD_HWTimeoutHandler, then 0x80001011). Freeing that component blocks
         * forever inside videoCore, which also serves stock's decoders. */
        if (d1 == OMX_ErrorTimeout || d1 == OMX_ErrorHardware) d->wedged = 1;
    } else if (ev == OMX_EventPortSettingsChanged) {
        OMX_PARAM_PORTDEFINITIONTYPE def;
        OMX_COMPONENTTYPE *comp = d->c;
        OMX_HANDLETYPE handle = d->h;
        OMX_PARAM_PORTDEFINITIONTYPE outdef = d->outdef;
        int nout = d->nout;
        OMX_ERRORTYPE ge;
        pthread_mutex_unlock(&d->lock);
        omx_init_struct(&def, sizeof(def));
        def.nPortIndex = 1;
        ge = (comp && comp->GetParameter && handle) ? comp->GetParameter(handle, OMX_IndexParamPortDefinition, &def)
                                                    : (OMX_ERRORTYPE)0x80001001u;
        if (ge == 0 && def.nBufferSize <= outdef.nBufferSize && def.nBufferCountActual <= (OMX_U32)nout &&
            def.format.video.nStride == outdef.format.video.nStride &&
            def.format.video.nSliceHeight == outdef.format.video.nSliceHeight &&
            def.format.video.eColorFormat == outdef.format.video.eColorFormat) {
            render_debug("hw_decode: port settings changed, layout unchanged (%ux%u) - continuing\n",
                         def.format.video.nFrameWidth, def.format.video.nFrameHeight);
            return 0;
        }
        fprintf(stderr,
                "hw_decode: port settings changed to %ux%u stride=%d slice=%u size=%u "
                "count=%u (err=0x%x) -> software fallback\n",
                def.format.video.nFrameWidth, def.format.video.nFrameHeight, (int)def.format.video.nStride,
                def.format.video.nSliceHeight, def.nBufferSize, def.nBufferCountActual, ge);
        pthread_mutex_lock(&d->lock);
        d->failed = 1;
    }
    pthread_cond_broadcast(&d->cond);
    pthread_mutex_unlock(&d->lock);
    return 0;
}

static OMX_ERRORTYPE on_empty_done(OMX_HANDLETYPE h, void *app, OMX_BUFFERHEADERTYPE *b) {
    altr_hwdec_t *d = (altr_hwdec_t *)app;
    (void)h;
    pthread_mutex_lock(&d->lock);
    if (d->nin_free < HW_MAX_IN) d->in_free[d->nin_free++] = (int)(intptr_t)b->pAppPrivate;
    pthread_cond_broadcast(&d->cond);
    pthread_mutex_unlock(&d->lock);
    return 0;
}

/* Calibration ruler (altr_grid_rects, the same list the GL path draws) filled by the 2D
 * blitter into the RGBA buffer that was just blitted, before it is posted: the post with
 * SCREEN_WAIT_IDLE flushes the fills too. A failed fill only costs the ruler. */
static void draw_grid(altr_hwdec_t *d, screen_buffer_t dst) {
    /* Looked up, not linked: a libscreen without it must cost only the ruler, not the
     * renderer (an unresolved call would end the process at the first picture with the grid). */
    typedef int (*fill_fn)(screen_context_t, screen_buffer_t, const int *);
    static fill_fn fill;
    static int looked_up;
    altr_rect_t r[ALTR_GRID_MAX_RECTS];
    int i, n = altr_grid_rects(altr_view_out_w(&d->view), altr_view_out_h(&d->view), r, ALTR_GRID_MAX_RECTS);
    if (!looked_up) {
        looked_up = 1;
        fill = (fill_fn)dlsym(RTLD_DEFAULT, "screen_"
                                            "fill");
        if (!fill)
            fprintf(stderr, "hw_decode: this libscreen has no fill call; the calibration grid "
                            "needs HW decoder OFF\n");
    }
    if (!fill) return;
    for (i = 0; i < n; i++) {
        int attr[] = {SCREEN_BLIT_DESTINATION_X,
                      r[i].x,
                      SCREEN_BLIT_DESTINATION_Y,
                      r[i].y,
                      SCREEN_BLIT_DESTINATION_WIDTH,
                      r[i].w,
                      SCREEN_BLIT_DESTINATION_HEIGHT,
                      r[i].h,
                      SCREEN_BLIT_COLOR,
                      (int)r[i].argb,
                      SCREEN_BLIT_END};
        if (fill(d->sctx, dst, attr) != 0) {
            if (!d->grid_failed_logged) {
                d->grid_failed_logged = 1;
                fprintf(stderr, "hw_decode: calibration grid fill failed errno=%d (picture unaffected)\n", errno);
            }
            return;
        }
    }
}

static OMX_ERRORTYPE on_fill_done(OMX_HANDLETYPE h, void *app, OMX_BUFFERHEADERTYPE *b) {
    altr_hwdec_t *d = (altr_hwdec_t *)app;
    int idx = (int)(intptr_t)b->pAppPrivate;
    OMX_BUFFERHEADERTYPE *give_back = NULL;
    int fail = 0;
    (void)h;

    pthread_mutex_lock(&d->lock);
    if (!d->executing || d->failed || idx < 0 || idx >= d->nout) {
        pthread_mutex_unlock(&d->lock);
        return 0;   /* draining: the component returns it on the Idle transition */
    }
    d->in_fbd++;
    pthread_mutex_unlock(&d->lock);

    /* Never hand b itself back from inside its own FillBufferDone: the Qualcomm
     * component rejects that (log set 017, FillThisBuffer failed on the first
     * picture). Hold it and return the previous one instead - the pattern that
     * ran 1289 pictures in log set 011. b's pixels are already copied when the
     * blit+post below returns (WAIT_IDLE), so holding it costs one buffer. */
    if (b->nFilledLen > 0) {
        /* Hardware blit (tiled NV12 -> RGBA) into the visible window's next render
         * buffer, then post. Post flushes the blit; WAIT_IDLE means the decoder
         * buffer is no longer read when it is handed back below. Only this callback
         * thread touches the screen while the decoder runs. */
        /* The source rectangle is the view's crop of the coded picture (the whole
         * picture for CarPlay). The destination is the whole window: 1:1 for CarPlay
         * and the 1080p Android Auto stream, enlarged by the blitter for the 720p one
         * (a blitter that refuses to scale fails here -> software path, which scales
         * in GL). */
        screen_buffer_t dst[4] = {NULL, NULL, NULL, NULL};
        int out_w = altr_view_out_w(&d->view), out_h = altr_view_out_h(&d->view);
        int rect[4] = {0, 0, out_w, out_h};
        int attr[] = {SCREEN_BLIT_SOURCE_X,
                      d->view.crop_x,
                      SCREEN_BLIT_SOURCE_Y,
                      d->view.crop_y,
                      SCREEN_BLIT_SOURCE_WIDTH,
                      d->view.view_w,
                      SCREEN_BLIT_SOURCE_HEIGHT,
                      d->view.view_h,
                      SCREEN_BLIT_DESTINATION_X,
                      0,
                      SCREEN_BLIT_DESTINATION_Y,
                      0,
                      SCREEN_BLIT_DESTINATION_WIDTH,
                      out_w,
                      SCREEN_BLIT_DESTINATION_HEIGHT,
                      out_h,
                      SCREEN_BLIT_END};
        if (screen_get_window_property_pv(d->win, SCREEN_PROPERTY_RENDER_BUFFERS, (void **)dst) != 0 || !dst[0]) {
            fprintf(stderr, "hw_decode: no render buffer on window 99 errno=%d -> software fallback\n", errno);
            fail = 1;
        } else if (screen_blit(d->sctx, dst[0], d->sbuf[idx], attr) != 0) {
            fprintf(stderr, "hw_decode: screen_blit tiled NV12 -> RGBA failed errno=%d -> software fallback\n", errno);
            fail = 1;
        } else {
            if (d->grid) draw_grid(d, dst[0]);
            if (screen_post_window(d->win, dst[0], 1, rect, SCREEN_WAIT_IDLE) != 0) {
                int pe = errno;
                int fatal = (pe == ENOENT || pe == EBADF || pe == EINVAL);
                fprintf(stderr, "hw_decode: screen_post_window failed errno=%d%s\n", pe,
                        fatal ? " -> software fallback" : "");
                if (fatal) fail = 1;
            } else {
                pthread_mutex_lock(&d->lock);
                d->frames++;
                pthread_mutex_unlock(&d->lock);
            }
        }
        if (fail) {
            pthread_mutex_lock(&d->lock);
            d->failed = 1;
            d->in_fbd--;
            pthread_cond_broadcast(&d->cond);
            pthread_mutex_unlock(&d->lock);
            return 0;
        }
    }
    pthread_mutex_lock(&d->lock);
    if (d->executing && !d->failed) {
        if (d->shown >= 0) give_back = d->out[d->shown];
        d->shown = idx;
    }
    pthread_mutex_unlock(&d->lock);

    if (give_back) {
        OMX_ERRORTYPE e = d->c->FillThisBuffer(d->h, give_back);
        /* A picture still in flight while teardown moves the component to Idle is
         * refused with 0x80001018 (IncorrectStateOperation): expected, not a
         * decoder failure (log set 018, right before "closed after 18 pictures"). */
        if (e != 0) {
            pthread_mutex_lock(&d->lock);
            if (d->executing) {
                fprintf(stderr, "hw_decode: FillThisBuffer failed 0x%x -> software fallback\n", e);
                d->failed = 1;
            }
            pthread_mutex_unlock(&d->lock);
        }
    }
    pthread_mutex_lock(&d->lock);
    d->in_fbd--;
    pthread_cond_broadcast(&d->cond);
    pthread_mutex_unlock(&d->lock);
    return 0;
}

/* ---- helpers ---- */

/* abort_on_failure: setup gives up at the first error; teardown must still wait
 * for the component, or a merely failed decoder looks "stuck" (log set 017). */
/* Deadlines on CLOCK_MONOTONIC (the condition variable is created with that clock): a wall
 * clock set forward during decoder setup made every wait time out at once, which marked
 * the decoder as hung and switched hardware decode off. */
static int wait_state(altr_hwdec_t *d, OMX_U32 want, int ms, int abort_on_failure) {
    struct timespec t;
    OMX_U32 cur_state;
    int ok, cur_wedged, timed_out = 0;
    clock_gettime(d->wait_clock, &t);
    t.tv_sec += ms / 1000;
    t.tv_nsec += (long)(ms % 1000) * 1000000L;
    if (t.tv_nsec >= 1000000000L) {
        t.tv_sec++;
        t.tv_nsec -= 1000000000L;
    }
    pthread_mutex_lock(&d->lock);
    while (d->state != want && !(abort_on_failure && d->failed))
        if (pthread_cond_timedwait(&d->cond, &d->lock, &t) == ETIMEDOUT) {
            timed_out = 1;
            break;
        }
    ok = d->state == want;
    /* A component that never answers a state change is a hung core, not a
     * merely failed decoder: nothing else may be sent to it (issue #14). */
    if (!ok && timed_out) d->wedged = 1;
    cur_state = d->state;
    cur_wedged = d->wedged;
    pthread_mutex_unlock(&d->lock);
    if (!ok)
        fprintf(stderr, "hw_decode: state %u not reached (at %u)%s\n", want, cur_state,
                cur_wedged ? ", video hardware not answering" : "");
    return ok ? 0 : -1;
}

static int wait_fbd_drain(altr_hwdec_t *d, int ms) {
    struct timespec t;
    int drained;
    clock_gettime(d->wait_clock, &t);
    t.tv_sec += ms / 1000;
    t.tv_nsec += (long)(ms % 1000) * 1000000L;
    if (t.tv_nsec >= 1000000000L) {
        t.tv_sec++;
        t.tv_nsec -= 1000000000L;
    }
    pthread_mutex_lock(&d->lock);
    while (d->in_fbd > 0)
        if (pthread_cond_timedwait(&d->cond, &d->lock, &t) == ETIMEDOUT) break;
    drained = d->in_fbd == 0;
    if (!drained) d->wedged = 1;
    pthread_mutex_unlock(&d->lock);
    if (!drained) fprintf(stderr, "hw_decode: output callback did not drain; video hardware not answering\n");
    return drained ? 0 : -1;
}

/* Stock enableDecoderOrderMode(true): 20-byte struct, enable=1, count=1. */
static void enable_decode_order(altr_hwdec_t *d) {
    OMX_INDEXTYPE idx = 0;
    OMX_U32 s[5];
    OMX_ERRORTYPE e;
    if (!d->c->GetExtensionIndex ||
        d->c->GetExtensionIndex(d->h, "OMX.QCOM.index.config.video.DisplayPictureBuffer", &idx) != 0) {
        fprintf(stderr, "hw_decode: no DisplayPictureBuffer extension (display order kept)\n");
        return;
    }
    omx_init_struct(s, sizeof(s));
    e = d->c->GetParameter(d->h, idx, s);
    if (e == 0) {
        s[3] = 1;
        s[4] = 1;
        e = d->c->SetParameter(d->h, idx, s);
    }
    render_debug("hw_decode: decode-order output %s (0x%x)\n", e == 0 ? "on" : "unchanged", e);
}

/* The screen buffers must hold exactly what the decoder writes. */
static int map_screen_buffers(altr_hwdec_t *d) {
    int i, stride = 0, planar[3] = {0, 0, 0};
    long y_bytes = (long)d->outdef.format.video.nStride * (long)d->outdef.format.video.nSliceHeight;
    long uv_expected = (y_bytes + 8191L) & ~8191L;

    if (screen_get_window_property_pv(d->dwin, SCREEN_PROPERTY_RENDER_BUFFERS, (void **)d->sbuf) != 0) {
        fprintf(stderr, "hw_decode: RENDER_BUFFERS failed errno=%d\n", errno);
        return -1;
    }
    for (i = 0; i < d->nout; ++i) {
        void *p = NULL;
        if (!d->sbuf[i] || screen_get_buffer_property_pv(d->sbuf[i], SCREEN_PROPERTY_POINTER, &p) != 0 || !p) {
            fprintf(stderr, "hw_decode: screen buffer %d has no CPU pointer\n", i);
            return -1;
        }
        d->sptr[i] = (uint8_t *)p;
        stride = 0;
        screen_get_buffer_property_iv(d->sbuf[i], SCREEN_PROPERTY_STRIDE, &stride);
        planar[0] = planar[1] = planar[2] = 0;
        screen_get_buffer_property_iv(d->sbuf[i], SCREEN_PROPERTY_PLANAR_OFFSETS, planar);
        if (i == 0)
            render_debug("hw_decode: screen buffer stride=%d planar=%d/%d/%d (decoder stride=%d "
                         "slice=%u uv@%ld size=%u)\n",
                         stride, planar[0], planar[1], planar[2], (int)d->outdef.format.video.nStride,
                         d->outdef.format.video.nSliceHeight, uv_expected, d->outdef.nBufferSize);
        if (stride < (int)d->outdef.format.video.nStride || (planar[1] != 0 && planar[1] != uv_expected)) {
            fprintf(stderr, "hw_decode: screen buffer layout does not match the decoder "
                            "-> software fallback\n");
            return -1;
        }
    }
    return 0;
}

static int send_input(altr_hwdec_t *d, const uint8_t *p, size_t n, OMX_U32 flags) {
    struct timespec t;
    OMX_BUFFERHEADERTYPE *b;
    int idx = -1, failed;

    clock_gettime(d->wait_clock, &t);
    t.tv_nsec += 200000000L;
    if (t.tv_nsec >= 1000000000L) {
        t.tv_sec++;
        t.tv_nsec -= 1000000000L;
    }
    pthread_mutex_lock(&d->lock);
    while (!d->nin_free && !d->failed)
        if (pthread_cond_timedwait(&d->cond, &d->lock, &t) == ETIMEDOUT) break;
    failed = d->failed;
    if (d->nin_free && !failed) idx = d->in_free[--d->nin_free];
    pthread_mutex_unlock(&d->lock);
    if (failed) return -1;
    if (idx < 0) {
        /* Log set 016: a decoder that cannot write its output buffers stops
         * returning input; give up quickly instead of dropping forever. */
        if (++d->busy_drops >= 5) {
            fprintf(stderr, "hw_decode: decoder stalled (input never returned) -> software fallback\n");
            mark_failed(d);
            return -1;
        }
        fprintf(stderr, "hw_decode: input buffers busy, AU dropped\n");
        return 0;
    }
    d->busy_drops = 0;

    b = d->in[idx];
    if (n > b->nAllocLen) {
        fprintf(stderr, "hw_decode: AU %zu bytes > input buffer %u, dropped\n", n, b->nAllocLen);
        pthread_mutex_lock(&d->lock);
        d->in_free[d->nin_free++] = idx;
        pthread_mutex_unlock(&d->lock);
        return 0;
    }
    memcpy(b->pBuffer, p, n);
    b->nFilledLen = (OMX_U32)n;
    b->nOffset = 0;
    b->nFlags = flags;
    b->nTimeStamp = d->ts;
    if (flags & OMX_BUFFERFLAG_ENDOFFRAME) d->ts += HW_FRAME_US;
    if (d->c->EmptyThisBuffer(d->h, b) != 0) {
        fprintf(stderr, "hw_decode: EmptyThisBuffer failed -> software fallback\n");
        mark_failed(d);
        return -1;
    }
    return 0;
}

static int submit_au(altr_hwdec_t *d, const uint8_t *p, size_t n) {
    size_t cfg = altr_config_prefix(p, n);
    if (cfg && send_input(d, p, cfg, OMX_BUFFERFLAG_CODECCONFIG) < 0) return -1;
    if (n > cfg && send_input(d, p + cfg, n - cfg, OMX_BUFFERFLAG_ENDOFFRAME) < 0) return -1;
    return 0;
}

/* ---- decoder session (window 99 stays while it is closed and reopened) ---- */

static void hw_session_reset(altr_hwdec_t *d) {
    pthread_mutex_lock(&d->lock);
    memset(d->in, 0, sizeof(d->in));
    memset(d->out, 0, sizeof(d->out));
    memset(d->sbuf, 0, sizeof(d->sbuf));
    memset(d->sptr, 0, sizeof(d->sptr));
    d->nin = d->nout = d->nin_free = 0;
    d->state = OMX_StateLoaded;
    d->failed = d->wedged = d->executing = d->idle_requested = d->in_fbd = 0;
    d->shown = -1;
    d->session_base_frames = d->frames;
    d->ts = 0;
    d->first_input_ms = 0;
    d->busy_drops = 0;
    pthread_mutex_unlock(&d->lock);
}

/* Release the OMX component, its hidden decode window and the parser; window 99
 * and its last picture stay. 0 = released, -1 = stuck (see altr_hwdec_destroy). */
static int hw_session_close(altr_hwdec_t *d) {
    int i, wedged, need_loaded;
    OMX_U32 st;
    if (d->h) {
        pthread_mutex_lock(&d->lock);
        d->executing = 0;
        st = d->state;
        wedged = d->wedged;
        pthread_mutex_unlock(&d->lock);
        if (wedged) {
            /* Issue #14 (log 001): after VCD_HWTimeoutHandler the Idle->Loaded,
             * FreeBuffer and FreeHandle calls never returned and videoCore stayed
             * deadlocked under stock's decoders until the unit rebooted. Only
             * process exit releases this session. */
            fprintf(stderr,
                    "hw_decode: video hardware not answering (state %u); "
                    "leaving the decoder to process exit\n",
                    st);
            return -1;
        }
        if (st == OMX_StateExecuting) {
            d->c->SendCommand(d->h, OMX_CommandStateSet, OMX_StateIdle, NULL);
            if (wait_state(d, OMX_StateIdle, 2000, 0) != 0) {
                /* The component still owns our buffers: freeing them (or the windows
                 * they live in) could let the decoder write into freed memory, and
                 * FreeBuffer/FreeHandle can block forever (log set 016). Leak it all;
                 * the caller restarts the process, which releases everything. */
                pthread_mutex_lock(&d->lock);
                st = d->state;
                pthread_mutex_unlock(&d->lock);
                fprintf(stderr, "hw_decode: decoder stuck in state %u; leaving it to process exit\n", st);
                return -1;
            }
        }
        if (wait_fbd_drain(d, 2000) != 0) return -1;
        pthread_mutex_lock(&d->lock);
        st = d->state;
        wedged = d->wedged;
        need_loaded = (st == OMX_StateIdle || d->idle_requested);
        pthread_mutex_unlock(&d->lock);
        if (wedged) {
            fprintf(stderr,
                    "hw_decode: video hardware stopped answering before unload (state %u); "
                    "leaving the decoder to process exit\n",
                    st);
            return -1;
        }
        if (need_loaded) {
            OMX_ERRORTYPE le = d->c->SendCommand(d->h, OMX_CommandStateSet, OMX_StateLoaded, NULL);
            if (le != 0 && st == OMX_StateIdle) {
                pthread_mutex_lock(&d->lock);
                d->wedged = 1;
                pthread_mutex_unlock(&d->lock);
                fprintf(stderr,
                        "hw_decode: SendCommand(Loaded) failed 0x%x (state %u); "
                        "leaving the decoder to process exit\n",
                        le, st);
                return -1;
            }
        }
        for (i = 0; i < HW_MAX_IN; ++i)
            if (d->in[i]) d->c->FreeBuffer(d->h, 0, d->in[i]);
        for (i = 0; i < HW_MAX_OUT; ++i)
            if (d->out[i]) d->c->FreeBuffer(d->h, 1, d->out[i]);
        if (need_loaded && wait_state(d, OMX_StateLoaded, 2000, 0) != 0) {
            pthread_mutex_lock(&d->lock);
            st = d->state;
            pthread_mutex_unlock(&d->lock);
            fprintf(stderr, "hw_decode: decoder stuck unloading (state %u); leaving it to process exit\n", st);
            return -1;
        }
        pthread_mutex_lock(&d->lock);
        wedged = d->wedged;
        pthread_mutex_unlock(&d->lock);
        if (wedged) {
            fprintf(stderr, "hw_decode: video hardware wedged during unload; leaving it to process exit\n");
            return -1;
        }
        d->omx_free_handle(d->h);
        d->h = NULL;
        d->c = NULL;
    }
    /* Never call OMX_Deinit() between sessions: see omx_core.h (waitfor_diag leak). */
    if (d->parser) {
        av_parser_close(d->parser);
        d->parser = NULL;
    }
    if (d->pctx) avcodec_free_context(&d->pctx);
    if (d->dwin) {
        screen_destroy_window(d->dwin);
        d->dwin = NULL;
    }   /* after the decoder released its buffers */
    hw_session_reset(d);
    return 0;
}

/* Open the OMX component and its hidden decode window for d->width x d->height;
 * window 99 (d->cs) must exist. 0 = running, -1 = failed (*stuck as in create). */
static int hw_session_open(altr_hwdec_t *d, int *stuck) {
    OMX_CALLBACKTYPE cbs = {on_event, on_empty_done, on_fill_done};
    const altr_omx_core_t *omx;
    int i, width = d->width, height = d->height;

    hw_session_reset(d);
    omx = altr_omx_core_acquire();
    if (!omx) goto fail;
    d->omx_free_handle = omx->free_handle;
    if (omx->get_handle(&d->h, "OMX.qcom.video.decoder.avc", d, &cbs) != 0 || !d->h) {
        fprintf(stderr, "hw_decode: OMX_GetHandle failed\n");
        d->h = NULL;
        goto fail;
    }
    d->c = (OMX_COMPONENTTYPE *)d->h;
    d->state = OMX_StateLoaded;

    omx_init_struct(&d->indef, sizeof(d->indef));
    d->indef.nPortIndex = 0;
    if (d->c->GetParameter(d->h, OMX_IndexParamPortDefinition, &d->indef) != 0) goto fail;
    d->indef.format.video.nFrameWidth = (OMX_U32)width;
    d->indef.format.video.nFrameHeight = (OMX_U32)height;
    d->indef.format.video.eCompressionFormat = OMX_VIDEO_CodingAVC;
    if (d->c->SetParameter(d->h, OMX_IndexParamPortDefinition, &d->indef) != 0 ||
        d->c->GetParameter(d->h, OMX_IndexParamPortDefinition, &d->indef) != 0)
        goto fail;

    omx_init_struct(&d->outdef, sizeof(d->outdef));
    d->outdef.nPortIndex = 1;
    if (d->c->GetParameter(d->h, OMX_IndexParamPortDefinition, &d->outdef) != 0) goto fail;
    d->nin = (int)d->indef.nBufferCountActual;
    d->nout = (int)d->outdef.nBufferCountActual;
    if (d->nin < 1 || d->nin > HW_MAX_IN || d->nout < 1 || d->nout > HW_MAX_OUT) {
        fprintf(stderr, "hw_decode: unexpected buffer counts in=%d out=%d\n", d->nin, d->nout);
        d->nin = d->nout = 0;
        goto fail;
    }
    render_debug("hw_decode: decoder %dx%d out color=0x%x stride=%d slice=%u %dx%u bytes, in %dx%u bytes\n", width,
                 height, d->outdef.format.video.eColorFormat, (int)d->outdef.format.video.nStride,
                 d->outdef.format.video.nSliceHeight, d->nout, d->outdef.nBufferSize, d->nin, d->indef.nBufferSize);
    enable_decode_order(d);

    {
        const char *u = getenv("ALTR_HW_USAGE");
        int fmt = omx_screen_format_for(d->outdef.format.video.eColorFormat);
        int usage = (u && *u) ? (int)strtol(u, NULL, 0) : 0x486;   /* stock decoder allocation */
        int size[2] = {width, height}, hidden = 0;
        if (screen_create_window(&d->dwin, d->sctx) != 0 ||
            screen_set_window_property_iv(d->dwin, SCREEN_PROPERTY_FORMAT, &fmt) != 0 ||
            screen_set_window_property_iv(d->dwin, SCREEN_PROPERTY_USAGE, &usage) != 0 ||
            screen_set_window_property_iv(d->dwin, SCREEN_PROPERTY_SIZE, size) != 0 ||
            screen_set_window_property_iv(d->dwin, SCREEN_PROPERTY_BUFFER_SIZE, size) != 0 ||
            screen_set_window_property_iv(d->dwin, SCREEN_PROPERTY_VISIBLE, &hidden) != 0 ||
            screen_create_window_buffers(d->dwin, d->nout) != 0) {
            fprintf(stderr, "hw_decode: hidden decode window (fmt 0x%x usage 0x%x x%d) failed errno=%d\n", fmt, usage,
                    d->nout, errno);
            goto fail;
        }
        render_debug("hw_decode: decode window fmt=0x%x usage=0x%x nbuf=%d (hidden), "
                     "display window 99 RGBA via screen_blit\n",
                     fmt, usage, d->nout);
    }
    if (map_screen_buffers(d) != 0) goto fail;

    if (d->c->SendCommand(d->h, OMX_CommandStateSet, OMX_StateIdle, NULL) != 0) goto fail;
    pthread_mutex_lock(&d->lock);
    d->idle_requested = 1;
    pthread_mutex_unlock(&d->lock);
    for (i = 0; i < d->nin; ++i) {
        if (d->c->AllocateBuffer(d->h, &d->in[i], 0, (void *)(intptr_t)i, d->indef.nBufferSize) != 0) {
            fprintf(stderr, "hw_decode: AllocateBuffer(in %d) failed\n", i);
            goto fail;
        }
        d->in_free[d->nin_free++] = i;
    }
    for (i = 0; i < d->nout; ++i) {
        if (d->c->UseBuffer(d->h, &d->out[i], 1, (void *)(intptr_t)i, d->outdef.nBufferSize, d->sptr[i]) != 0) {
            fprintf(stderr, "hw_decode: UseBuffer(out %d) failed\n", i);
            goto fail;
        }
    }
    if (wait_state(d, OMX_StateIdle, 2000, 1) != 0) goto fail;
    if (d->c->SendCommand(d->h, OMX_CommandStateSet, OMX_StateExecuting, NULL) != 0 ||
        wait_state(d, OMX_StateExecuting, 2000, 1) != 0)
        goto fail;

    pthread_mutex_lock(&d->lock);
    d->executing = 1;
    pthread_mutex_unlock(&d->lock);
    for (i = 0; i < d->nout; ++i)
        if (d->c->FillThisBuffer(d->h, d->out[i]) != 0) {
            fprintf(stderr, "hw_decode: initial FillThisBuffer(%d) failed\n", i);
            goto fail;
        }

    d->pctx = avcodec_alloc_context3(avcodec_find_decoder(AV_CODEC_ID_H264));
    d->parser = av_parser_init(AV_CODEC_ID_H264);
    if (!d->pctx || !d->parser) goto fail;

    fprintf(stderr,
            "hw_decode: running (decode %dx%d into hidden 0x%x buffers, blit %dx%d at %d,%d "
            "to displayable %d as %dx%d)\n",
            width, height, omx_screen_format_for(d->outdef.format.video.eColorFormat), d->view.view_w, d->view.view_h,
            d->view.crop_x, d->view.crop_y, d->disp_id, altr_view_out_w(&d->view), altr_view_out_h(&d->view));
    return 0;

fail:
    /* A stuck decoder is left to process exit; the caller switches hardware
     * decode off first, so the restarted renderer does not open it again. */
    if (hw_session_close(d) != 0 && stuck) *stuck = 1;
    return -1;
}

/* ---- public ---- */

altr_hwdec_t *altr_hwdec_create(const altr_view_t *view, int displayable_id, int *stuck) {
    cluster_surface_cfg cfg;
    altr_hwdec_t *d;

    if (stuck) *stuck = 0;
    if (!view || view->view_w <= 0 || view->view_h <= 0 || view->stream_w < view->view_w ||
        view->stream_h < view->view_h || view->crop_x < 0 || view->crop_y < 0 ||
        view->crop_x + view->view_w > view->stream_w || view->crop_y + view->view_h > view->stream_h) {
        fprintf(stderr, "hw_decode: view outside the stream -> software path\n");
        return NULL;
    }
    d = (altr_hwdec_t *)calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->width = view->stream_w;
    d->height = view->stream_h;
    d->view = *view;
    d->disp_id = displayable_id;
    pthread_mutex_init(&d->lock, NULL);
    {
        /* See wait_state. If the unit refuses the monotonic clock, stay on the wall clock
         * for the condition variable AND the deadlines: mixing them would time every wait
         * out at once, i.e. report a hung decoder. */
        pthread_condattr_t ca;
        pthread_condattr_init(&ca);
        d->wait_clock = CLOCK_REALTIME;
        if (pthread_condattr_setclock(&ca, CLOCK_MONOTONIC) == 0 && pthread_cond_init(&d->cond, &ca) == 0) {
            d->wait_clock = CLOCK_MONOTONIC;
        } else {
            pthread_cond_init(&d->cond, NULL);
            fprintf(stderr, "hw_decode: monotonic condition variable refused; waits on the wall clock\n");
        }
        pthread_condattr_destroy(&ca);
    }
    hw_session_reset(d);

    /*
     * Two windows (log sets 011/015/016):
     *  - the decoder's output must be stock's allocation, usage 0x486 with
     *    OVERLAY: with 0x86 the decoder never wrote a picture and stopped
     *    returning input (016);
     *  - but an OVERLAY window on the cluster goes to a hardware pipe the MOST
     *    capture never sees (011: 1289 pictures posted, VC black).
     * So the decoder writes into a HIDDEN window (never shown, so no pipe) and
     * every picture is hardware-blitted (tiled NV12 -> RGBA) into a normal
     * managed RGBA window 99, the same kind of plane the GL path uses. Window 99
     * belongs to this object, the hidden window to the decoder session, so a
     * suspended decoder leaves its last picture on the cockpit.
     */
    memset(&cfg, 0, sizeof(cfg));
    cfg.id = displayable_id;
    cfg.width = altr_view_out_w(view);    /* window 99 = the cockpit terminal */
    cfg.height = altr_view_out_h(view);
    cfg.format = 8;                 /* SCREEN_FORMAT_RGBA8888, like the GL path */
    cfg.usage = 0x0E;               /* NATIVE | WRITE | READ: blit destination */
    cfg.nbuffers = 2;
    cfg.transparent = 0;
    d->cs = cluster_surface_create(&cfg);
    if (!d->cs) {
        fprintf(stderr, "hw_decode: setup failed -> software path\n");
        altr_hwdec_destroy(d);
        return NULL;
    }
    d->win = cluster_surface_window(d->cs);
    d->sctx = cluster_surface_context(d->cs);

    if (hw_session_open(d, stuck) != 0) {
        fprintf(stderr, "hw_decode: setup failed -> software path\n");
        if (stuck && *stuck) return NULL;     /* left to process exit */
        altr_hwdec_destroy(d);
        return NULL;
    }
    return d;
}

int altr_hwdec_suspend(altr_hwdec_t *d) {
    if (!d) return 0;
    if (hw_session_close(d) != 0) return -1;
    render_debug("hw_decode: suspended after %llu pictures (last picture kept)\n",
                 (unsigned long long)altr_hwdec_frames(d));
    return 0;
}

int altr_hwdec_resume(altr_hwdec_t *d, int *stuck) {
    if (stuck) *stuck = 0;
    if (!d) return -1;
    if (d->h) return 0;
    return hw_session_open(d, stuck);
}

int altr_hwdec_suspended(altr_hwdec_t *d) {
    return d && !d->h;
}

static uint64_t mono_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000u + (uint64_t)(t.tv_nsec / 1000000L);
}

int altr_hwdec_feed(altr_hwdec_t *d, const uint8_t *data, size_t len) {
    if (!d || altr_hwdec_failed(d) || !d->h) return -1;   /* !h: suspended */
    if (!d->first_input_ms)
        d->first_input_ms = mono_ms();
    else if (altr_hwdec_frames(d) == d->session_base_frames && mono_ms() - d->first_input_ms > 2000u) {
        fprintf(stderr, "hw_decode: no picture 2 s after the first input -> software fallback\n");
        mark_failed(d);
        return -1;
    }
    while (len > 0) {
        uint8_t *au = NULL;
        int au_size = 0;
        int used =
            av_parser_parse2(d->parser, d->pctx, &au, &au_size, data, (int)len, AV_NOPTS_VALUE, AV_NOPTS_VALUE, 0);
        if (used < 0) return -1;
        data += used;
        len -= (size_t)used;
        if (au_size > 0 && submit_au(d, au, (size_t)au_size) < 0) return -1;
    }
    return altr_hwdec_failed(d) ? -1 : 0;
}

uint64_t altr_hwdec_frames(altr_hwdec_t *d) {
    uint64_t f;
    if (!d) return 0;
    pthread_mutex_lock(&d->lock);
    f = d->frames;
    pthread_mutex_unlock(&d->lock);
    return f;
}
int altr_hwdec_failed(altr_hwdec_t *d) {
    int failed;
    if (!d) return 1;
    pthread_mutex_lock(&d->lock);
    failed = d->failed;
    pthread_mutex_unlock(&d->lock);
    return failed;
}
unsigned altr_hwdec_damaged(altr_hwdec_t *d) {
    unsigned dm;
    if (!d) return 0;
    pthread_mutex_lock(&d->lock);
    dm = d->damaged;
    pthread_mutex_unlock(&d->lock);
    return dm;
}
void altr_hwdec_set_grid(altr_hwdec_t *d, int on) {
    if (d) d->grid = on ? 1 : 0;
}

int altr_hwdec_destroy(altr_hwdec_t *d) {
    uint64_t frames;
    if (!d) return 0;
    if (hw_session_close(d) != 0) return -1;
    frames = altr_hwdec_frames(d);
    if (d->cs) cluster_surface_destroy(d->cs);
    pthread_cond_destroy(&d->cond);
    pthread_mutex_destroy(&d->lock);
    fprintf(stderr, "hw_decode: closed after %llu pictures\n", (unsigned long long)frames);
    free(d);
    return 0;
}

#else /* !PLATFORM_QNX: host build has no OMX/screen */

altr_hwdec_t *altr_hwdec_create(const altr_view_t *v, int id, int *stuck) {
    (void)v;
    (void)id;
    if (stuck) *stuck = 0;
    return NULL;
}
int altr_hwdec_feed(altr_hwdec_t *d, const uint8_t *p, size_t n) {
    (void)d;
    (void)p;
    (void)n;
    return -1;
}
uint64_t altr_hwdec_frames(altr_hwdec_t *d) {
    (void)d;
    return 0;
}
int altr_hwdec_failed(altr_hwdec_t *d) {
    (void)d;
    return 1;
}
unsigned altr_hwdec_damaged(altr_hwdec_t *d) {
    (void)d;
    return 0;
}
void altr_hwdec_set_grid(altr_hwdec_t *d, int on) {
    (void)d;
    (void)on;
}
int altr_hwdec_destroy(altr_hwdec_t *d) {
    (void)d;
    return 0;
}
int altr_hwdec_suspend(altr_hwdec_t *d) {
    (void)d;
    return 0;
}
int altr_hwdec_resume(altr_hwdec_t *d, int *stuck) {
    (void)d;
    if (stuck) *stuck = 0;
    return -1;
}
int altr_hwdec_suspended(altr_hwdec_t *d) {
    (void)d;
    return 0;
}

#endif
