/*
 * Issue #68: the /info display entry states the starting view the way a VIEW press does.
 * Yandex Maps drew its first cluster frame off-centre until two VIEW presses sent
 * updateViewArea (index + adjacentViewAreas); /info gave only initialViewArea. Now /info
 * carries the same adjacentViewAreas list, and a layout Java sends before the session
 * (bus HELLO) becomes initialViewArea. Issue #109 exercises the same display's initial
 * and live nightMode. Runs the shipping builders on a stub CF graph.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#define ALT111_TARGET_MHI2Q 1
#include "../altscreen_hook/libaltscreen111_gen2.c"
#include "hw301_cf_stub.h"
#include <assert.h>

static CFStringRef s_string(void *a, const char *s, uint32_t enc) {
    return t_string(a, s, enc);
}
static void s_set(CFMutableDictionaryRef d, CFTypeRef k, CFTypeRef v) {
    t_set(d, (void *)k, (void *)v);
}
static void s_set_int(CFMutableDictionaryRef d, CFStringRef k, int64_t n) {
    t_set_int(d, (void *)k, n);
}
static void s_release(CFTypeRef p) {
    t_release((void *)p);
}
static CFTypeRef s_retain(CFTypeRef p) {
    return t_retain((void *)p);
}
static CFTypeID s_type(CFTypeRef p) {
    return t_type((void *)p);
}
static int64_t s_get_int(CFDictionaryRef d, CFStringRef k, OSStatus *err) {
    return t_get_int((void *)d, (void *)k, err);
}
static void s_append(CFMutableArrayRef a, CFTypeRef v) {
    t_append(a, v);
}
static CFTypeRef s_number(void *a, int type, const void *value) {
    test_cf *n = t_new(4);
    (void)a;
    assert(type == 4); /* kCFNumberSInt64Type */
    memcpy(&n->number, value, sizeof(n->number));
    return n;
}

static test_cf *get(void *d, const char *key) {
    void *k = t_string(NULL, key, 0);
    test_cf *v = t_get(d, k);
    t_release(k);
    return v;
}

/* adjacentViewAreas of a dict (an /info display entry or updateViewArea params) as a
 * bitmask of view indices; -1 when the key is absent. */
static int adjacent_mask(void *d) {
    test_cf *a = get(d, "adjacentViewAreas");
    long i;
    int mask = 0;
    if (!a) return -1;
    assert(a->type == 2);
    for (i = 0; i < a->count; ++i) {
        assert(a->values[i]->type == 4 && a->values[i]->number >= 0 && a->values[i]->number < 3);
        mask |= 1 << a->values[i]->number;
    }
    return mask;
}

static int64_t number(void *d, const char *key) {
    test_cf *v = get(d, key);
    assert(v && v->type == 4);
    return v->number;
}

/* The /info display entry for the current g_desired_view. */
static test_cf *info_display(void) {
    test_cf *alt = t_new(1);
    add_reference_viewarea(alt);
    return alt;
}

/* The updateViewArea params for `view`. */
static test_cf *view_command(unsigned view) {
    test_cf *req = command_update_view(view), *params;
    assert(req);
    params = t_retain(get(req, "params"));
    t_release(req);
    return params;
}

static int stock_calls, cluster_calls, cluster_night, cluster_error;
static void stock_completion(OSStatus status, CFDictionaryRef response, void *ctx) {
    assert(status == 0 && !response && ctx == &stock_calls);
    ++stock_calls;
}

static OSStatus stock_night(void *s, int night, fn_command_completion_t cb, void *ctx) {
    assert(s && (night == 0 || night == 1));
    if (cb) cb(0, NULL, ctx);
    return 0;
}

static OSStatus cluster_send(void *s, CFDictionaryRef req, fn_command_completion_t cb, void *ctx) {
    test_cf *params = get((void *)req, "params");
    assert(s == g_active_session && ((test_cf *)s)->refs == 3);
    assert(!strcmp(get((void *)req, "type")->string, "setNightMode"));
    assert(!strcmp(get(params, "uuid")->string, g_alt_uuid));
    cluster_night = (int)number(params, "nightMode");
    ++cluster_calls;
    if (cluster_error) return cluster_error;
    cb(0, NULL, ctx);
    return 0;
}

static void complete_show(void) {
    struct alt111_command cmd;
    struct gen2_command_context *ctx = calloc(1, sizeof(*ctx));
    assert(ctx && alt111_control_next(&g2_control, monotonic_ms(), &cmd) == ALT111_OK);
    assert(cmd.type == ALT111_CMD_SHOW);
    ctx->type = cmd.type;
    ctx->session = cmd.session;
    ctx->request = cmd.request;
    gen2_command_completion(0, NULL, ctx);
}

static void test_night_mode(void) {
    test_cf *first = t_new(1), *second = t_new(1), *base = t_new(1), *alt = t_new(1);
    g_real_set_night = stock_night;
    g_sendcmd = cluster_send;
    g2_status_path = "/dev/null";
    g_desired_view = 0;
    assert(alt111_control_init(&g2_control, g_view_count) == ALT111_OK);
    set_active_session(first);
    add_cluster_night_mode(first, base, alt);
    assert(!get(alt, "nightMode")); /* no invented default */
    set_i64(base, "nightMode", 0);
    add_cluster_night_mode(first, base, alt);
    assert(number(alt, "nightMode") == 0);

    /* A headlight change between /info and showUI wins over a repeated /info. */
    assert(AirPlayReceiverSessionSetNightMode(first, 1, stock_completion, &stock_calls) == 0);
    assert(stock_calls == 1);
    add_cluster_night_mode(first, base, alt);
    assert(number(alt, "nightMode") == 1 && number(base, "nightMode") == 0);
    g2_command_ready = 1;
    gen2_control_projection_on();
    gen2_process_night_mode();
    assert(cluster_calls == 0);
    complete_show();
    gen2_process_night_mode();
    gen2_process_night_mode();
    assert(cluster_calls == 1 && cluster_night == 1);

    assert(AirPlayReceiverSessionSetNightMode(first, 0, NULL, NULL) == 0);
    gen2_process_night_mode();
    assert(cluster_calls == 2 && cluster_night == 0);
    assert(alt111_control_reshow(&g2_control, g2_control_session, 0) == ALT111_OK);
    complete_show();
    gen2_process_night_mode();
    assert(cluster_calls == 3 && cluster_night == 0);

    /* A pending night change and a late callback cannot leak into the next connection. */
    assert(AirPlayReceiverSessionSetNightMode(first, 1, NULL, NULL) == 0);
    assert(alt111_control_end(&g2_control, g2_control_session) == ALT111_OK);
    g2_control_session = 0;
    set_active_session(NULL);
    set_active_session(second);
    gen2_control_projection_on();
    complete_show();
    assert(AirPlayReceiverSessionSetNightMode(first, 1, NULL, NULL) == 0);
    gen2_process_night_mode();
    assert(cluster_calls == 3);
    add_cluster_night_mode(second, base, alt);
    gen2_process_night_mode();
    assert(cluster_calls == 4 && cluster_night == 0);
    /* A rejected cluster command leaves stock and the ownership controller alone.
     * The next request for the same mode still reaches the cluster. */
    cluster_error = -1;
    assert(AirPlayReceiverSessionSetNightMode(second, 1, NULL, NULL) == 0);
    gen2_process_night_mode();
    gen2_process_night_mode();
    assert(cluster_calls == 5 && g2_control.shown_ack && !g2_control.failures);
    cluster_error = 0;
    assert(AirPlayReceiverSessionSetNightMode(second, 1, NULL, NULL) == 0);
    gen2_process_night_mode();
    assert(cluster_calls == 6 && cluster_night == 1);
    set_active_session(NULL);
    assert(first->refs == 1 && second->refs == 1);
    t_release(first);
    t_release(second);
    t_release(base);
    t_release(alt);
}

static void write_file(const char *path, const char *text) {
    FILE *f = fopen(path, "w");
    assert(f && fputs(text, f) >= 0 && fclose(f) == 0);
}

static void expect_safe(int view, int x, int y, int w, int h) {
    int sx, sy, sw, sh;
    load_safearea_config(view, &sx, &sy, &sw, &sh);
    if (sx != x || sy != y || sw != w || sh != h)
        fprintf(stderr, "view %d: safe %d,%d %dx%d, want %d,%d %dx%d\n", view, sx, sy, sw, sh, x, y, w, h);
    assert(sx == x && sy == y && sw == w && sh == h);
}

static void expect_record(const char *path, const char *want) {
    char b[32] = {0};
    FILE *f;
    assert(publish_canvas() == 0);
    f = fopen(path, "r");
    assert(f && fgets(b, sizeof(b), f));
    fclose(f);
    assert(!strcmp(b, want));
}

/* Cluster map scale: a larger picture keeps the built-in layout, SafeAreas included. */
static void test_scale(const char *dir) {
    static char scale[512], record[512], conf[512];
    static const char *const bad[] = {"", "1920", "1920 1080\n", "2560 960\n", "1440 540\n", "x\n"};
    size_t i;

    snprintf(scale, sizeof(scale), "%s/scale", dir);
    snprintf(record, sizeof(record), "%s/record", dir);
    snprintf(conf, sizeof(conf), "%s/safearea.conf", dir);
    unlink(scale);
    unlink(conf);
    g_scale_path = scale;
    g_stream_record_path = record;
    g_safearea_config_path = conf;

    /* No file: exactly the built-in canvas and SafeAreas. */
    g_width = 1440;
    g_height = 540;
    load_canvas_scale();
    assert(!g_scaled && g_width == 1440 && g_height == 540);
    expect_safe(0, 360, 87, 720, 270);
    expect_safe(1, 520, 64, 400, 300);
    expect_safe(2, 566, 64, 360, 300);
    expect_record(record, "1440  540\n");

    for (i = 0; i < sizeof(bad) / sizeof(bad[0]); ++i) {
        write_file(scale, bad[i]);
        load_canvas_scale();
        assert(!g_scaled && g_width == 1440 && g_height == 540);
    }

    /* The same areas of the cockpit at 4/3, on even pixels. */
    write_file(scale, "1920 720\n");
    load_canvas_scale();
    assert(g_scaled && g_width == 1920 && g_height == 720);
    expect_safe(0, 480, 116, 960, 360);
    expect_safe(1, 694, 86, 532, 398);
    expect_safe(2, 754, 86, 480, 398);
    expect_record(record, "1920  720\n");

    /* A calibration file keeps its cockpit coordinates. */
    write_file(conf, "x=300\ny=60\nw=840\nh=300\n");
    expect_safe(0, 400, 80, 1120, 400);
    write_file(conf, "x=300\ny=60\nw=1200\nh=300\n"); /* wider than the cockpit: built-in */
    expect_safe(0, 480, 116, 960, 360);
    unlink(conf);

    g_width = 1440;
    g_height = 540;
    write_file(scale, "1792 672\n");
    load_canvas_scale();
    assert(g_scaled && g_width == 1792 && g_height == 672);
    expect_safe(0, 448, 108, 896, 336);

    /* The renderer cannot be told: back to the size it expects. */
    unlink(record);
    snprintf(conf, sizeof(conf), "%s/missing/record", dir);
    g_stream_record_path = conf;
    assert(publish_canvas() == 0 && !g_scaled && g_width == 1440 && g_height == 540);
    assert(g2_profile.width == 1440 && g2_profile.height == 540 && g2_profile.views[2].area.width == 1440);
    g_stream_record_path = record;

    /* A canvas set through the environment is left alone. */
    g_width = 1010;
    g_height = 376;
    load_canvas_scale();
    assert(!g_scaled && g_width == 1010 && g_height == 376);
    unlink(scale);
    unlink(record);
}

int main(int argc, char **argv) {
    char logpath[512];
    test_cf *alt, *params;
    unsigned v;

    assert(argc == 2);
    snprintf(logpath, sizeof(logpath), "%s/altscreen111.log", argv[1]);
    g_log_path = logpath;
    p_CFStringCreateWithCString = s_string;
    p_CFDictionaryCreateMutable = t_dict_new;
    p_CFDictionarySetValue = s_set;
    p_CFDictionarySetInt64 = s_set_int;
    p_CFDictionaryGetInt64 = s_get_int;
    p_CFGetTypeID = s_type;
    p_CFDictionaryGetTypeID = t_dict_type;
    p_CFRetain = s_retain;
    p_CFRelease = s_release;
    p_CFArrayCreateMutable = t_array_new;
    p_CFArrayAppendValue = s_append;
    p_CFNumberCreate = s_number;
    g_width = 1440;
    g_height = 540;
    g_view_count = 3;

    /* Wide cockpit: initialViewArea 0 and the adjacent views a VIEW press back to wide sends. */
    g_desired_view = 0;
    alt = info_display();
    assert(get(alt, "viewAreas") && get(alt, "viewAreas")->count == 3);
    assert(number(alt, "initialViewArea") == 0);
    assert(adjacent_mask(alt) == ((1 << 1) | (1 << 2)));
    t_release(alt);

    /* Every view: /info states exactly what updateViewArea to that view states. */
    for (v = 0; v < 3; ++v) {
        g_desired_view = (int)v;
        alt = info_display();
        params = view_command(v);
        assert(number(alt, "initialViewArea") == (int64_t)v);
        assert(number(params, "viewAreaIndex") == (int64_t)v);
        assert(adjacent_mask(alt) == (7 & ~(1 << v)));
        assert(adjacent_mask(alt) == adjacent_mask(params));
        t_release(params);
        t_release(alt);
    }

    /* Layout sent at bus HELLO, before any stream-111 session: kept for the next /info. */
    g_desired_view = 0;
    g2_control_session = 0;
    assert(altscreen111_view_area(1) == 0 && g_desired_view == 1);
    alt = info_display();
    assert(number(alt, "initialViewArea") == 1 && adjacent_mask(alt) == ((1 << 0) | (1 << 2)));
    t_release(alt);
    assert(altscreen111_view_area(1) == 0);   /* the repeat at video start changes nothing */
    assert(altscreen111_view_area(3) == -1 && g_desired_view == 1);

    /* One ViewArea (marker): /info as before, no adjacent list. */
    g_view_count = 1;
    g_desired_view = 0;
    alt = info_display();
    assert(number(alt, "initialViewArea") == 0 && adjacent_mask(alt) == -1);
    t_release(alt);
    /* ...and a stale multi-view choice falls back to view 0. */
    g_desired_view = 2;
    alt = info_display();
    assert(number(alt, "initialViewArea") == 0 && adjacent_mask(alt) == -1);
    t_release(alt);

    /* No CFNumberCreate: initialViewArea alone, as before (never a malformed list). */
    g_view_count = 3;
    g_desired_view = 1;
    p_CFNumberCreate = NULL;
    alt = info_display();
    if (!p_CFNumberCreate) assert(number(alt, "initialViewArea") == 1 && adjacent_mask(alt) == -1);
    t_release(alt);

    puts("AltScreen /info ViewAreas: adjacentViewAreas with initialViewArea, same list as "
         "updateViewArea, layout before the session kept, single view unchanged PASS");
    test_night_mode();
    puts("AltScreen nightMode: /info, live UUID updates, showUI replay and reconnect PASS");
    test_scale(argv[1]);
    puts("AltScreen map scale: stock without a file, 1792x672 / 1920x720 with scaled SafeAreas PASS");
    return 0;
}
