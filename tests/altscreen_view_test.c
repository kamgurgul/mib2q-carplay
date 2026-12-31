/*
 * altscreen_render view geometry: the Android Auto 1920x1080 picture shows its
 * centred 1440x540 viewport; CarPlay shows the whole picture. Both scale on MOST.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "decode.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures;
#define CHECK(c, msg)                  \
    do {                               \
        if (!(c)) {                    \
            printf("FAIL: %s\n", msg); \
            failures++;                \
        }                              \
    } while (0)

static uint8_t Y[1920 * 1080], U[960 * 540], V[960 * 540];

static altr_frame_t frame(int w, int h) {
    altr_frame_t f;
    f.width = w;
    f.height = h;
    f.y = Y;
    f.u = U;
    f.v = V;
    f.ystride = w + 32;
    f.ustride = w / 2 + 16;
    f.vstride = w / 2 + 16;  /* padded linesizes */
    f.chroma_shift_w = f.chroma_shift_h = 1;
    return f;
}

int main(void) {
    altr_view_t aa = {1920, 1080, 240, 270, 1440, 540, 0, 0};
    altr_view_t cp = {1440, 540, 0, 0, 1440, 540, 0, 0};
    altr_frame_t in, out;

    /* Android Auto: centred viewport, 1:1, planes offset by the crop. */
    in = frame(1920, 1080);
    CHECK(altr_frame_crop(&in, &aa, &out) == 1, "AA picture not cropped");
    CHECK(out.width == 1440 && out.height == 540, "AA view size");
    CHECK(out.y == Y + 270L * in.ystride + 240, "AA luma origin");
    CHECK(out.u == U + 135L * in.ustride + 120, "AA chroma U origin");
    CHECK(out.v == V + 135L * in.vstride + 120, "AA chroma V origin");
    CHECK(out.ystride == in.ystride && out.ustride == in.ustride, "strides kept");

    /* CarPlay: picture == window, passed through unchanged. */
    in = frame(1440, 540);
    CHECK(altr_frame_crop(&in, &cp, &out) == 0, "CarPlay picture cropped");
    CHECK(out.y == Y && out.width == 1440 && out.height == 540, "CarPlay passthrough");

    /* Odd crop origin snaps down to the chroma grid. */
    {
        altr_view_t odd = {1920, 1080, 241, 271, 1440, 540, 0, 0};
        in = frame(1920, 1080);
        altr_frame_crop(&in, &odd, &out);
        CHECK(out.y == Y + 270L * in.ystride + 240, "odd origin not snapped to even");
    }

    /* Crop past the picture edge is clamped inside it. */
    {
        altr_view_t far = {1920, 1080, 900, 900, 1440, 540, 0, 0};
        in = frame(1920, 1080);
        altr_frame_crop(&in, &far, &out);
        CHECK(out.y == Y + 540L * in.ystride + 480, "crop not clamped into the picture");
    }

    /* The hook's stream record: wireless Android Auto sends 1280x720 whose centred
     * 1280x480 viewport fills the 1440x540 window; USB keeps the 1:1 1080p view. */
    {
        altr_view_t v = {1, 2, 3, 4, 5, 6, 7, 8}, keep;
        CHECK(altr_view_from_record("1280  720 1280 480\n", 1440, 540, &v) == 1, "720p record refused");
        CHECK(v.stream_w == 1280 && v.stream_h == 720 && v.view_w == 1280 && v.view_h == 480 && v.crop_x == 0 &&
                  v.crop_y == 120 && altr_view_out_w(&v) == 1440 && altr_view_out_h(&v) == 540,
              "720p view");
        in = frame(1280, 720);
        CHECK(altr_frame_crop(&in, &v, &out) == 1 && out.width == 1280 && out.height == 480 &&
                  out.y == Y + 120L * in.ystride && out.u == U + 60L * in.ustride,
              "720p crop");
        CHECK(altr_view_from_record("1920 1080 1440 540\n", 1440, 540, &v) == 1 && v.crop_x == 240 && v.crop_y == 270 &&
                  v.view_w == 1440 && altr_view_out_w(&v) == 1440,
              "1080p record");
        keep = v;
        CHECK(altr_view_from_record("", 1440, 540, &v) == 0, "empty record accepted");
        CHECK(altr_view_from_record("1280 720 1280\n", 1440, 540, &v) == 0, "short record accepted");
        CHECK(altr_view_from_record("1280 720 1280 480 9\n", 1440, 540, &v) == 0, "long record accepted");
        CHECK(altr_view_from_record("1280 720 1280 540\n", 1440, 540, &v) == 0, "other shape accepted");
        CHECK(altr_view_from_record("1280 720 1440 540\n", 1440, 540, &v) == 0, "view wider than stream accepted");
        CHECK(altr_view_from_record("3840 2160 1440 540\n", 1440, 540, &v) == 0, "oversized stream accepted");
        CHECK(altr_view_from_record("1920 1080 1920 720\n", 1440, 540, &v) == 0, "view larger than window accepted");
        CHECK(altr_view_from_record("1281 720 1280 480\n", 1440, 540, &v) == 0, "odd size accepted");
        CHECK(altr_view_from_record("-1280 720 -1280 480\n", 1440, 540, &v) == 0, "negative size accepted");
        CHECK(v.stream_w == keep.stream_w && v.view_w == keep.view_w && v.crop_y == keep.crop_y,
              "refused record changed the view");
        /* A view without an output size (CarPlay) is presented 1:1. */
        CHECK(altr_view_out_w(&cp) == 1440 && altr_view_out_h(&cp) == 540, "default output size");
    }

    /* #122: MOST scales the entire phone viewport, including for a late Java marker.
     * The next session must still validate against the original cockpit geometry. */
    {
        altr_view_t defaults = {1920, 1080, 240, 270, 1440, 540, 1440, 540}, v;
        CHECK(altr_cluster_view("1920 1080 1440 540", &defaults, 1, &v) && v.crop_x == 240 && v.crop_y == 270 &&
                  v.view_w == 1440 && v.view_h == 540 && altr_view_out_w(&v) == 800 && altr_view_out_h(&v) == 298,
              "MOST wired crop and window");
        CHECK(altr_cluster_view("1280 720 1280 480", &defaults, 1, &v) && v.crop_x == 0 && v.crop_y == 120 &&
                  v.view_w == 1280 && v.view_h == 480 && v.out_w == 800 && v.out_h == 298,
              "MOST wireless");
        CHECK(!altr_cluster_view("1280 720 1280 540", &defaults, 1, &v) && v.crop_x == 240 && v.view_w == 1440 &&
                  v.out_w == 800 && v.out_h == 298,
              "MOST invalid record fallback");
        CHECK(altr_cluster_view("1280 720 1280 480", &defaults, 0, &v) && v.out_w == 1440 && v.out_h == 540,
              "FPK window changed");
        /* Switching from AA must not carry the centred crop over to CarPlay. */
        altr_cluster_view(NULL, &cp, 1, &v);
        CHECK(v.stream_w == 1440 && v.stream_h == 540 && v.crop_x == 0 && v.crop_y == 0 && v.view_w == 1440 &&
                  v.view_h == 540 && v.out_w == 800 && v.out_h == 298,
              "MOST CarPlay must scale the entire AltScreen frame");
        in = frame(1440, 540);
        CHECK(!altr_frame_crop(&in, &v, &out) && out.y == Y && out.width == 1440 && out.height == 540,
              "MOST CarPlay software path cropped the frame");
        altr_cluster_view(NULL, &cp, 0, &v);
        CHECK(altr_view_out_w(&v) == 1440 && altr_view_out_h(&v) == 540, "CarPlay FPK window changed");
    }

    /* CarPlay map scale: a larger picture of the cockpit's shape, shown whole in the same window. */
    {
        altr_view_t defaults = {1440, 540, 0, 0, 1440, 540, 1440, 540}, big = defaults, v;
        static const char *const bad[] = {"",         "1920",     "1920 720 0", "1920 1080", "1921 720",
                                          "1280 480", "2560 960", "-1920 -720", "x"};
        size_t i;
        CHECK(altr_canvas_from_record("1920 720\n", &big) == 1 && big.stream_w == 1920 && big.stream_h == 720 &&
                  big.view_w == 1920 && big.view_h == 720 && big.crop_x == 0 && big.crop_y == 0 &&
                  altr_view_out_w(&big) == 1440 && altr_view_out_h(&big) == 540,
              "1920x720 not shown whole in the 1440x540 window");
        altr_cluster_view(NULL, &big, 1, &v);
        CHECK(v.stream_w == 1920 && v.view_w == 1920 && v.view_h == 720 && v.out_w == 800 && v.out_h == 298,
              "scaled CarPlay on MOST");
        in = frame(1920, 720);
        CHECK(!altr_frame_crop(&in, &big, &out) && out.y == Y && out.width == 1920 && out.height == 720,
              "scaled CarPlay software path cropped the frame");
        CHECK(altr_canvas_from_record("1792 672\n", &big) == 1 && big.view_w == 1792 && big.view_h == 672, "1792x672");
        CHECK(altr_canvas_from_record("1440 540\n", &big) == 1 && !memcmp(&big, &defaults, sizeof(big)),
              "the built-in size is not the default view");
        CHECK(altr_canvas_from_record(NULL, &big) == 0, "missing record accepted");
        for (i = 0; i < sizeof(bad) / sizeof(bad[0]); i++)
            CHECK(altr_canvas_from_record(bad[i], &big) == 0 && !memcmp(&big, &defaults, sizeof(big)), bad[i]);
    }

    /* A smaller picture than the view (phone fell back to 720p) is shown whole. */
    in = frame(1280, 720);
    CHECK(altr_frame_crop(&in, &aa, &out) == 0 && out.width == 1280 && out.y == Y, "small picture not passed through");

    /* YUV matrix: unsignalled = the BT.601 video-range numbers the shader always used. */
    {
        altr_yuv_matrix_t m;
        altr_yuv_matrix(ALTR_CS_UNSPECIFIED, 0, &m);
        CHECK(fabsf(m.ys - 1.1643f) < 1e-3f && fabsf(m.rv - 1.5958f) < 1e-3f && fabsf(m.gu - 0.39173f) < 1e-3f &&
                  fabsf(m.gv - 0.81290f) < 1e-3f && fabsf(m.bu - 2.017f) < 1e-3f,
              "BT.601 video range");
        altr_yuv_matrix(ALTR_CS_BT709, 0, &m);
        CHECK(fabsf(m.rv - 1.7927f) < 1e-3f && fabsf(m.gu - 0.2132f) < 1e-3f && fabsf(m.gv - 0.5329f) < 1e-3f &&
                  fabsf(m.bu - 2.1124f) < 1e-3f,
              "BT.709 video range");
        altr_yuv_matrix(ALTR_CS_BT601, 1, &m);
        CHECK(m.ys == 1.0f && m.yo == 0.0f && fabsf(m.rv - 1.402f) < 1e-3f && fabsf(m.bu - 1.772f) < 1e-3f,
              "BT.601 full range");
        /* Grey stays grey: chroma 0 gives r = g = b. */
        altr_yuv_matrix(ALTR_CS_BT709, 1, &m);
        CHECK(fabsf(m.rv - 1.5748f) < 1e-3f && fabsf(m.gu - 0.18732f) < 1e-3f && fabsf(m.gv - 0.46812f) < 1e-3f &&
                  fabsf(m.bu - 1.8556f) < 1e-3f,
              "BT.709 full range");
    }

    /* Calibration ruler: 7 verticals, 8 coloured rows, 4 border strips on 1440x540, all
     * inside the window (the hardware blitter rejects a fill outside the buffer). */
    {
        altr_rect_t r[ALTR_GRID_MAX_RECTS];
        int k, n = altr_grid_rects(1440, 540, r, ALTR_GRID_MAX_RECTS), reds = 0, whites = 0;
        CHECK(n == 7 + 8 + 4, "grid rectangle count");
        for (k = 0; k < n; k++) {
            CHECK(r[k].x >= 0 && r[k].y >= 0 && r[k].w > 0 && r[k].h > 0 && r[k].x + r[k].w <= 1440 &&
                      r[k].y + r[k].h <= 540,
                  "grid rect inside the window");
            if (r[k].argb == 0xFFFF0000u) {
                reds++;
                CHECK(r[k].y == 57 && r[k].h == 6, "red row at 60");
            }
            if (r[k].argb == 0xFFFFFFFFu) {
                whites++;
                CHECK(r[k].y == 477, "white row at 480");
            }
        }
        CHECK(reds == 1 && whites == 1, "one red and one white row");
        CHECK(altr_grid_rects(1440, 540, r, 5) == 5, "grid respects max");
        CHECK(altr_grid_rects(4, 4, r, ALTR_GRID_MAX_RECTS) == 0, "no grid on a tiny window");
    }

    if (failures) return 1;
    printf("altscreen_view_test: AA centred 1:1 viewport, CarPlay passthrough, chroma snap, clamp, "
           "YUV matrices, calibration ruler PASS\n");
    return 0;
}
