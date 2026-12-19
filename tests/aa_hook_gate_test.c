/*
 * Host test for the aa_hook.c load-time gate: receiver profile match with and without the
 * validated gal build, and the unpinned safety marker (armed at start-up, cleared by the first
 * cluster frame or a clean exit, a leftover keeps Android Auto stock), and the main-screen yield
 * interposers (only the main sink, only with the hook enabled, always forwarded with the callee's
 * return value). Build with -DAA_UNPINNED_PATH pointing at a temp file.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "../aa_hook/aa_hook.c"

#undef NDEBUG
#include <assert.h>

/* The other hook units, not under test. */
int aa_tee_start(int port) {
    (void)port;
    return 0;
}
void aa_tee_codec(const void *data, size_t size) {
    (void)data;
    (void)size;
}
void aa_tee_frame(const void *data, size_t size) {
    (void)data;
    (void)size;
}
static int tee_resets, tee_next_playbacks;
void aa_tee_reset(const char *reason) {
    (void)reason;
    tee_resets++;
}
void aa_tee_next_playback(const char *reason) {
    (void)reason;
    tee_next_playbacks++;
}
unsigned aa_nal_types(const void *data, size_t size) {
    (void)data;
    (void)size;
    return 0;
}
void aa_nav_translate(unsigned char channel, const void *shared) {
    (void)channel;
    (void)shared;
}
void aa_nav_set_channel(unsigned channel) {
    (void)channel;
}
static const struct aa_geometry test_geometry = {AA_CODEC_RES_1080P, 1920, 1080, AA_VIEW_W, AA_VIEW_H};
static int geometry_inits;
void aa_geometry_init(void) {
    geometry_inits++;
}
const struct aa_geometry *aa_geometry(void) {
    return &test_geometry;
}
int aa_dpi(void) {
    return AA_DPI_DEFAULT;
}
int aa_fps(void) {
    return 30;
}
void aa_uiconfig_sink(void *sink) {
    (void)sink;
}
void aa_uiconfig_media(void *media) {
    (void)media;
}
void aa_relayout_tick(void *sink) {
    (void)sink;
}
void aa_focus_tick(void *sink, aa_set_focus_fn set_focus) {
    (void)sink;
    (void)set_focus;
}
static int focus_paused;
void aa_focus_setup_done(void *sink) {
    (void)sink;
}
int aa_focus_is_paused(void *sink) {
    (void)sink;
    return focus_paused;
}
int aa_tee_keyframe_wanted(void) {
    return 0;
}

static int yields;
static const char *last_yield = "";
int aa_hw_yield(const char *why) {
    yields++;
    last_yield = why;
    return AA_YIELD_NONE;
}

static int forwarded;
static int fake_sink_int(void *s, int v) {
    (void)s;
    forwarded++;
    return v + 100;
}
static int fake_codec(void *s, void *d, unsigned n) {
    (void)s;
    (void)d;
    forwarded++;
    return (int)n + 200;
}
static int fake_shutdown(void *r) {
    (void)r;
    forwarded++;
    return 7;
}

static int acked;
static int fake_ack(void *sink, int session, unsigned n) {
    (void)sink;
    (void)session;
    (void)n;
    return ++acked;
}

static int focus_calls, focus_mode, focus_unsol;
static void fake_set_focus(void *sink, int mode, int unsolicited) {
    (void)sink;
    focus_calls++;
    focus_mode = mode;
    focus_unsol = unsolicited;
}

/* Point the resolved receiver symbols at the offsets of profile p from a fake load base. */
static void load_receiver(const struct aa_profile *p, uintptr_t base) {
    real_register = (register_fn)(base + p->reg);
    sink_vtable = (void *)(base + p->sink_vt);
    base_vtable = (void *)(base + p->base_vt);
    real_config = (config_fn)(base + p->config);
    send_config = (sendconfig_fn)(base + p->send_config);
    set_focus = (focus_fn)(base + p->set_focus);
    ack_frames = (ack_fn)(base + p->ack);
}

static int exists(const char *path) {
    return access(path, F_OK) == 0;
}

static unsigned char media_sink[0x50], discovery_response[8], channel_request[0x30];
static int audio_calls, open_result, ack_result;

static int fake_audio_config(void *sink, unsigned rate, unsigned bits, unsigned channels) {
    assert(sink == media_sink && rate == 48000 && bits == 16 && channels == 2);
    audio_calls++;
    return 7;
}

static void fake_audio_discovery(void *sink, void *response) {
    assert(sink == media_sink && response == discovery_response);
    audio_calls++;
}

static int fake_audio_open(void *router, unsigned char channel, const void *request) {
    assert(!router && channel == 23 && request == channel_request);
    audio_calls++;
    return open_result;
}

static int fake_audio_ack(void *sink, int session, unsigned count) {
    assert(sink == media_sink && session == 9 && count == 2);
    audio_calls++;
    return ack_result;
}

static void check_audio_probe(const struct aa_profile *profile) {
    const uintptr_t base = 0x40000000u;
    const unsigned char start[] = {0x80, 1, 8, 9, 16, 7};
    unsigned char original[sizeof(media_sink)];
    char log[2048] = {0};
    load_receiver(profile, base);
    real_audio_config = (audio_config_fn)(base + 0xdbfd0);
    real_audio_discovery = (discovery_fn)(base + 0xdbaf4);
    assert(audio_matches(profile, 1));
    assert(!audio_matches(profile, 0) && !audio_matches(NULL, 1) && !audio_matches(&profiles[0], 1));
    real_audio_config = NULL;
    assert(!audio_matches(profile, 1));
    real_audio_config = fake_audio_config;
    real_audio_discovery = fake_audio_discovery;
    real_open = fake_audio_open;
    ack_frames = fake_audio_ack;
    enabled = 1;
    logfile = tmpfile();
    assert(logfile && !audio_probe);
    media_sink[12] = channel_request[0x2c] = 4;
    put32(media_sink, 0x14, 1);
    put32(media_sink, 0x48, 3);
    assert(_ZN9AudioSink25addSupportedConfigurationEjjj(media_sink, 48000, 16, 2) == 7);
    _ZN9AudioSink16addDiscoveryInfoEP24ServiceDiscoveryResponse(media_sink, discovery_response);
    audio_probe = 1;
    put32(media_sink, 0x48, 1); /* speech */
    assert(_ZN9AudioSink25addSupportedConfigurationEjjj(media_sink, 48000, 16, 2) == 7);
    _ZN9AudioSink16addDiscoveryInfoEP24ServiceDiscoveryResponse(media_sink, discovery_response);
    assert(audio_calls == 4 && ftell(logfile) == 0);

    put32(media_sink, 0x48, 3);
    memcpy(original, media_sink, sizeof(original));
    assert(_ZN9AudioSink25addSupportedConfigurationEjjj(media_sink, 48000, 16, 2) == 7);
    _ZN9AudioSink16addDiscoveryInfoEP24ServiceDiscoveryResponse(media_sink, discovery_response);
    open_result = -4;
    assert(_ZN13MessageRouter20handleChannelOpenReqEhRK18ChannelOpenRequest(NULL, 23, channel_request) == -4);
    long before = ftell(logfile);
    aa_audio_packet(23, start, sizeof(start));
    assert(ftell(logfile) == before);
    open_result = 0;
    assert(_ZN13MessageRouter20handleChannelOpenReqEhRK18ChannelOpenRequest(NULL, 23, channel_request) == 0);
    aa_audio_packet(23, start, sizeof(start));
    ack_result = 0;
    assert(!_ZN13MediaSinkBase9ackFramesEij(media_sink, 9, 2));
    ack_result = 1;
    assert(_ZN13MediaSinkBase9ackFramesEij(media_sink, 9, 2) == 1);
    aa_hook_fini();
    assert(audio_calls == 10 && !memcmp(original, media_sink, sizeof(original)));
    rewind(logfile);
    assert(fread(log, 1, sizeof(log) - 1, logfile) > 0);
    assert(strstr(log, "audio.config slot=0 index=7") && strstr(log, "audio.discovery slot=0 service=4 codec=1"));
    assert(strstr(log, "audio.start channel=23 session=9 index=7") && strstr(log, "ack_frames=2 "));
    fclose(logfile);
    logfile = NULL;
    audio_probe = enabled = 0;
}

static int configured_dpi;
static void fake_video_config(void *sink, int res, int fps, int x, int y, int dpi, int f, int g) {
    assert(sink && res == 2 && fps == 30 && x == 10 && y == 20 && f == 3 && g == 10000);
    configured_dpi = dpi;
}

static void check_main_dpi(void) {
    static const char *path = AA_UNPINNED_PATH ".dpi";
    static const struct {
        const char *text;
        int expected;
    } cases[] = {{"", 0},       {"79", 0},      {"80", 80},  {"400\n", 400},       {"401", 0},
                 {"160dpi", 0}, {"120 160", 0}, {"-120", 0}, {"1200000000000", 0}, {"  140\n", 140}};
    unsigned char main_sink[0x50] = {0}, cluster[0x50] = {0};
    unsigned i;
    unlink(path);
    assert(read_main_dpi(path) == 0);
    for (i = 0; i < sizeof(cases) / sizeof(cases[0]); ++i) {
        FILE *file = fopen(path, "w");
        assert(file && fputs(cases[i].text, file) >= 0 && !fclose(file));
        assert(read_main_dpi(path) == cases[i].expected);
    }

    real_config = fake_video_config;
    _ZN9VideoSink25addSupportedConfigurationEiiiiiii(main_sink, 2, 30, 10, 20, 165, 3, 10000);
    assert(configured_dpi == 165);
    main_dpi = read_main_dpi(path);
    unlink(path);
    /* With the cluster disabled only the main display's density changes. */
    _ZN9VideoSink25addSupportedConfigurationEiiiiiii(main_sink, 2, 30, 10, 20, 165, 3, 10000);
    assert(configured_dpi == 140 && !pending);
    enabled = 1;
    _ZN9VideoSink25addSupportedConfigurationEiiiiiii(main_sink, 2, 30, 10, 20, 155, 3, 10000);
    assert(configured_dpi == 140 && pending == main_sink);
    secondary = cluster;
    _ZN9VideoSink25addSupportedConfigurationEiiiiiii(cluster, 2, 30, 10, 20, 125, 3, 10000);
    assert(configured_dpi == 125 && pending == main_sink);
    pending = secondary = NULL;
    main_dpi = enabled = 0;
}

int main(void) {
    const struct aa_profile *p5152 = &profiles[1], *got;
    int pinned;
    unsigned char sink[0x50] = {0};

    logfile = tmpfile();
    assert(logfile);
    aa_verbose = 0;
    aa_debug("trace");
    assert(ftell(logfile) == 0);
    aa_log("error");
    assert(ftell(logfile) > 0);
    aa_verbose = 1;
    long before = ftell(logfile);
    aa_debug("trace");
    assert(ftell(logfile) > before);
    fclose(logfile);
    logfile = NULL;
    aa_verbose = 0;

    check_main_dpi();
    /* Validated combination: pinned, the exact profile. */
    load_receiver(p5152, 0x40000000u);
    got = match_profile(p5152->gal_controller, p5152->gal_vsink_vt, &pinned);
    assert(got == p5152 && pinned);
    got = match_profile(profiles[2].gal_controller, profiles[2].gal_vsink_vt, &pinned);
    assert(got == &profiles[2] && pinned);
    /* Known receiver, unknown gal build (or gal symbols missing): unpinned, first receiver match. */
    got = match_profile(0x261000u, 0x25a000u, &pinned);
    assert(got == &profiles[0] && !pinned);
    got = match_profile(0, 0, &pinned);
    assert(got && !pinned);
    /* One receiver offset differs: no profile at all, whatever gal is. */
    set_focus = (focus_fn)((uintptr_t)set_focus + 4);
    got = match_profile(p5152->gal_controller, p5152->gal_vsink_vt, &pinned);
    assert(!got && !pinned);
    load_receiver(p5152, 0x40000000u);

    /* Safety marker: armed once; a leftover refuses; done clears it. */
    unlink(AA_UNPINNED_PATH);
    assert(unpinned_begin(AA_UNPINNED_PATH) && exists(AA_UNPINNED_PATH));
    assert(!unpinned_begin(AA_UNPINNED_PATH));            /* previous run died: stay stock */
    unpinned = 1;
    unpinned_done("test");
    assert(!unpinned && !exists(AA_UNPINNED_PATH));
    assert(unpinned_begin(AA_UNPINNED_PATH));              /* next start may try again */
    unpinned = 0;
    unpinned_done("not armed");                            /* a pinned run never removes it */
    assert(exists(AA_UNPINNED_PATH));
    unlink(AA_UNPINNED_PATH);
    assert(!unpinned_begin(AA_UNPINNED_PATH "-missing-dir/x"));  /* cannot arm: stay stock */

    /* The first cluster frame clears the marker; a later frame leaves the state alone. */
    ack_frames = fake_ack;
    assert(unpinned_begin(AA_UNPINNED_PATH));
    unpinned = 1;
    secondary_data(sink, 0, NULL, 0);
    assert(acked == 1 && !unpinned && !exists(AA_UNPINNED_PATH));
    secondary_data(sink, 0, NULL, 0);
    assert(acked == 2 && !exists(AA_UNPINNED_PATH));

    /* Clean exit clears an armed marker (gal ended the session without a cluster frame). */
    assert(unpinned_begin(AA_UNPINNED_PATH));
    unpinned = 1;
    aa_hook_fini();
    assert(!unpinned && !exists(AA_UNPINNED_PATH));

    /* Main-screen yield (issue #48): before every main-sink lifecycle callback and the session
     * shutdown, never for another sink or with the hook disabled; always forwarded. */
    {
        unsigned char main_sink[0x50] = {0}, other_sink[0x50] = {0}, receiver[16] = {0};
        unsigned char codec[4] = {0};
        real_setup = real_start = real_stop = fake_sink_int;
        real_codec = fake_codec;
        real_prepare_shutdown = fake_shutdown;
        primary = main_sink;

        enabled = 0;
        assert(_ZN9VideoSink11handleSetupEi(main_sink, 3) == 103);
        assert(_ZN11GalReceiver15prepareShutdownEv(receiver) == 7);
        assert(yields == 0 && forwarded == 2);

        enabled = 1;
        assert(_ZN9VideoSink11handleSetupEi(main_sink, 3) == 103 && yields == 1 && !strcmp(last_yield, "setup"));
        assert(_ZN9VideoSink17handleCodecConfigEPvj(main_sink, codec, 4) == 204 && yields == 2 &&
               !strcmp(last_yield, "codec"));
        assert(_ZN9VideoSink13playbackStartEi(main_sink, 5) == 105 && yields == 3 && !strcmp(last_yield, "start"));
        assert(_ZN9VideoSink12playbackStopEi(main_sink, 5) == 105 && yields == 4 && !strcmp(last_yield, "stop"));
        assert(_ZN11GalReceiver15prepareShutdownEv(receiver) == 7 && yields == 5 &&
               !strcmp(last_yield, "session-teardown"));
        /* Another stock sink (or none known yet): forwarded, no yield. */
        assert(_ZN9VideoSink11handleSetupEi(other_sink, 3) == 103 && yields == 5);
        assert(_ZN9VideoSink12playbackStopEi(other_sink, 1) == 101 && yields == 5);
        primary = NULL;
        assert(_ZN9VideoSink13playbackStartEi(main_sink, 1) == 101 && yields == 5);
        assert(forwarded == 2 + 8);
        /* Unresolved callee (a receiver without the symbol never calls ours): no crash. */
        real_stop = NULL;
        assert(_ZN9VideoSink12playbackStopEi(main_sink, 1) == 0);
        enabled = 0;
    }

    /* Playback lifecycle (#12): stop and sink destruction clear captured_session so a fresh
     * start does not trigger next_playback; back-to-back starts use aa_tee_next_playback. */
    {
        unsigned char req[0x40] = {0};
        tee_resets = tee_next_playbacks = 0;
        captured_session = 0;
        secondary_start(sink, 1);
        assert(captured_session == 1 && tee_next_playbacks == 0);
        secondary_stop(sink, 1);
        assert(captured_session == 0 && tee_resets == 1);
        secondary_start(sink, 2);
        assert(captured_session == 1 && tee_next_playbacks == 0);
        secondary_start(sink, 3);
        assert(captured_session == 1 && tee_next_playbacks == 1);
        attempted = 1;
        registered = 1;
        secondary = sink;
        secondary_gone();
        assert(!captured_session && !registered && !attempted && !secondary && !input_endpoint);
        assert(secondary_setup(sink, 3) == -8);
        assert(input_route(sink, 1, 0x8002, NULL) == -4);

        /* secondary_focus honors aa_focus paused state (replies NATIVE when paused). */
        set_focus = fake_set_focus;
        put32(req, 0x2c, 1);
        focus_paused = 0;
        assert(secondary_focus(sink, req) == 1 && focus_calls == 1 && focus_mode == 1 && focus_unsol == 0);
        focus_paused = 1;
        assert(secondary_focus(sink, req) == 1 && focus_calls == 2 && focus_mode == 2 && focus_unsol == 0);
        put32(req, 0x2c, 2);
        focus_paused = 0;
        assert(secondary_focus(sink, req) == 1 && focus_calls == 3 && focus_mode == 2 && focus_unsol == 0);
        put32(req, 0x2c, 3);
        assert(secondary_focus(sink, req) == 0 && focus_calls == 3);
    }

    check_audio_probe(p5152);
    puts("aa_hook_gate_test: main DPI and cluster isolation, audio probe gate and forwarding, pinned/unpinned receiver "
         "match, receiver mismatch, "
         "unpinned marker "
         "(arm, leftover refuses, unwritable, first frame, clean exit), main-screen yield "
         "interposers PASS");
    return 0;
}
