/* SPDX-License-Identifier: GPL-3.0-or-later */
#include <assert.h>
#include <dlfcn.h>
#include <stdarg.h>
#include <unistd.h>
#include <sys/asoundlib.h>
#include "../aa_hook/aa_audio_probe.h"
#include "../aa_hook/aa_upmix.c"

typedef struct {
    char name[80];
} snd_pcm_info_t;
static void *fake(void *, const char *);
#define dlsym fake
#include "../aa_hook/aa_output.c"
#undef dlsym

static snd_pcm_t music, navigation;
static snd_pcm_channel_params_t client;
static struct gal_sad sad;
static int caps_result, bad_setup, fail_prepare, fail_params, fail_get, fail_restore, bad_sad;
static int stereo_fragment, wide_fragment;
static snd_pcm_channel_info_t hardware = {.min_rate = 48000,
                                          .max_rate = 48000,
                                          .min_voices = 8,
                                          .max_voices = 8,
                                          .formats = 1u << SND_PCM_SFMT_S32_LE,
                                          .min_fragment_size = AA_FRAMES * FRAME_BYTES,
                                          .max_fragment_size = AA_FRAMES * FRAME_BYTES};
static char caps_log[1024];
static unsigned reports;
static ssize_t limit = -1;
static unsigned calls;
static const void *last;
static int32_t written[MAX_FRAMES * WIDTH];
static int16_t source[MAX_FRAMES * 2];
static char meter_log[8192];
int aa_marker(const char *path) {
    return access(path, F_OK) == 0;
}
void aa_log(const char *fmt, ...) {
    if (!strncmp(fmt, "audio.measure ", 14)) {
        assert(!internal());
        va_list args;
        va_start(args, fmt);
        size_t used = strlen(meter_log);
        vsnprintf(meter_log + used, sizeof(meter_log) - used, fmt, args);
        va_end(args);
        return;
    }
    if (strncmp(fmt, "audio.caps ", 11)) return;
    assert(!internal());
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(caps_log, sizeof(caps_log), fmt, ap);
    va_end(ap);
    reports++;
}
static int info(snd_pcm_t *h, snd_pcm_info_t *s) {
    strcpy(s->name, h == &music ? "mpl6_gal_ent" : "ann1_int_nav");
    return 0;
}
static int caps(snd_pcm_t *h, snd_pcm_channel_info_t *c) {
    assert(h == &music && c->channel == PLAY);
    if (caps_result) return caps_result;
    *c = hardware;
    return 0;
}
static int params(snd_pcm_t *h, snd_pcm_channel_params_t *p) {
    (void)h;
    if ((fail_params && p->format.voices == WIDTH) || (p->format.voices == 2 && fail_restore)) return -EINVAL;
    client = *p;
    return 0;
}
static int setup(snd_pcm_t *h, snd_pcm_channel_setup_t *s) {
    (void)h;
    s->format = client.format;
    s->mode = client.mode;
    s->buf.block = client.buf.block;
    if (s->format.voices == 2 && stereo_fragment) s->buf.block.frag_size = stereo_fragment;
    if (s->format.voices == WIDTH && wide_fragment) s->buf.block.frag_size = wide_fragment;
    if (bad_setup && s->format.voices == WIDTH) s->format.voices = 6;
    return 0;
}
static int prepare(snd_pcm_t *h, int ch) {
    assert(h == &music && ch == PLAY);
    if (client.format.voices == WIDTH) {
        assert(sad.asad == 0xff && sad.width == 24 && sad.bits == 24 && sad.bitrate == 9216000 && sad.cgms == 3);
        if (fail_prepare) return -EINVAL;
    } else
        assert(sad.asad == 0xc0);
    return 0;
}
static int fd(snd_pcm_t *h, int ch) {
    assert(h == &music && ch == PLAY);
    return 15;
}
static int control(int file, int cmd, void *buf, size_t n, int *out) {
    assert(file == 15 && !out && n == 24);
    if (cmd == 0x4018fa00) {
        if (fail_get) return -EIO;
        *(struct gal_sad *)buf = sad;
    } else {
        assert((unsigned)cmd == 0x8018fa01u);
        sad = *(struct gal_sad *)buf;
        if (bad_sad && sad.asad == 0xff) sad.width = 16;
    }
    return 0;
}
static ssize_t sink(snd_pcm_t *h, const void *buf, size_t n) {
    ++calls;
    last = buf;
    if (h == &music && client.format.voices == WIDTH) {
        snd_pcm_channel_setup_t s = {0};
        assert(!snd_pcm_plugin_setup(h, &s) && s.format.voices == WIDTH);
        assert(n <= sizeof(written) && !(n % FRAME_BYTES));
        memcpy(written, buf, n);
    }
    errno = ERANGE;
    return limit == -1 ? (ssize_t)n : limit;
}
static int flush(snd_pcm_t *h, int ch) {
    (void)h;
    return ch;
}
static int closed(snd_pcm_t *h) {
    (void)h;
    return 0;
}
static void *fake(void *scope, const char *name) {
    (void)scope;
    if (!strcmp(name, "snd_pcm_info")) return info;
    if (!strcmp(name, "snd_pcm_channel_info")) return caps;
    if (!strcmp(name, "snd_pcm_file_descriptor")) return fd;
    if (!strcmp(name, "devctl")) return control;
    if (!strcmp(name, "snd_pcm_plugin_params")) return params;
    if (!strcmp(name, "snd_pcm_plugin_setup")) return setup;
    if (!strcmp(name, "snd_pcm_plugin_prepare")) return prepare;
    if (!strcmp(name, "snd_pcm_plugin_write")) return sink;
    if (!strcmp(name, "snd_pcm_plugin_flush")) return flush;
    if (!strcmp(name, "snd_pcm_close")) return closed;
    assert(0);
    return NULL;
}
static void drain_worker(void) {
    while (queued) {
        struct packet copy = queue[head];
        head = (head + 1) % QUEUE_SIZE;
        queued--;
        assert(consume(&copy, copy.drops));
    }
}
static void configure(snd_pcm_channel_params_t *p) {
    int fragment = p->buf.block.frag_size;
    gal_set_pcm(&sad, 2);
    sad.cgms = 3;
    unsigned previous = reports;
    assert(!snd_pcm_plugin_params(&music, p));
    assert(p->format.voices == 2 && p->format.format == SND_PCM_SFMT_S16_LE && p->buf.block.frag_size == fragment);
    assert(reports == previous);
    if (enabled) {
        assert(summary_pending);
        summary_pending = 0;
        aa_route_report();
        assert(reports == previous + 1);
    }
}
static void check_refusal(snd_pcm_channel_params_t *p, const char *reason) {
    configure(p);
    assert(!device && client.format.voices == 2);
    assert(!strcmp(last_issue, reason) && strstr(caps_log, reason));
    assert(snd_pcm_plugin_write(&music, source, 12) == 12 && last == source);
}
static void check_playout(void) {
    unsigned before_wet = wet_frames;
    assert(snd_pcm_plugin_write(&music, source, 7) == -EINVAL);
    for (unsigned i = 0; i < MAX_FRAMES * 2; i++) source[i] = (int16_t)(i * 137);
    for (unsigned i = 0; i < 9; i++) {
        assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == sizeof(source) && errno == ERANGE);
        drain_worker();
    }
    assert(wet_frames - before_wet == 9 * 2048 - AA_LEAD * AA_FRAMES && !dry_frames);
    unsigned active = 0;
    for (unsigned i = 0; i < MAX_FRAMES * WIDTH; i++)
        if (written[i]) active |= 1u << (i % WIDTH);
    assert(active == 0xff);
}

/* Capture 006. GAL retained S16 stereo while requesting the native eight-slot
 * fragment. Its write length is independent of the requested fragment. */
static void check_native_request(snd_pcm_channel_params_t p) {
    p.buf.block.frag_size = 24576;
    configure(&p);
    assert(device == &music && strstr(caps_log, "req_frag=24576 caps_rc=0 voices=8..8"));
    assert(strstr(caps_log, "result=configured"));
    assert(client.format.voices == WIDTH && client.format.format == SND_PCM_SFMT_S32_LE);
    assert(client.buf.block.frag_size == 24576);
    assert(!snd_pcm_plugin_prepare(&music, PLAY));
    snd_pcm_channel_setup_t s = {0};
    assert(!snd_pcm_plugin_setup(&music, &s) && s.format.voices == 2 && s.buf.block.frag_size == 3072);
    check_playout();
    assert(!snd_pcm_close(&music));

    /* A stereo-sized physical readback must trigger rollback. QSA may echo
     * the original request or report one converted stereo period. */
    wide_fragment = 3072;
    configure(&p);
    assert(!device && client.format.voices == 2 && client.buf.block.frag_size == 24576);
    assert(strstr(caps_log, "result=readback"));
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == sizeof(source) && last == source);
    wide_fragment = 0;
    stereo_fragment = 3072;
    fail_prepare = 1;
    configure(&p);
    assert(device == &music && !snd_pcm_plugin_prepare(&music, PLAY));
    assert(!device && client.format.voices == 2 && client.buf.block.frag_size == 24576 && sad.asad == 0xc0);
    fail_prepare = 0;

    stereo_fragment = 8192;
    fail_params = 1;
    assert(snd_pcm_plugin_params(&music, &p) == -EIO);
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == -EIO);
    assert(!snd_pcm_close(&music));
    aa_route_report();
    fail_params = stereo_fragment = 0;
}
static void check_policy(void) {
    unsetenv("AA_WIRELESS_MODE");
    assert(!aa_output_requested());
    FILE *f = fopen(AA_OUTPUT_POLICY, "w");
    assert(f);
    fputs("export AUDIO_AMP_MODE=external_512\n", f);
    fclose(f);
    assert(!aa_output_requested());
    f = fopen(AA_OUTPUT_POLICY, "a");
    assert(f);
    fputs("# AA_OUTPUT=8\n", f);
    fclose(f);
    assert(aa_output_requested());
    setenv("AA_WIRELESS_MODE", "1", 1);
    assert(!aa_output_requested());
    unsetenv("AA_WIRELESS_MODE");
}
static void check_controls(snd_pcm_channel_params_t p) {
    assert(aa_output_configure() && !metering && !observe_stereo);
    FILE *off = fopen(AA_OPTIONS_DIR "aa_upmix.off", "w");
    assert(off);
    fclose(off);
    assert(!aa_output_configure() && !metering && !observe_stereo);
    assert(!snd_pcm_plugin_params(&music, &p) && !device && !stereo_device);
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == sizeof(source) && last == source);
    FILE *meter = fopen(AA_OPTIONS_DIR "aa_audio.measure", "w");
    assert(meter);
    fclose(meter);
    assert(!aa_output_configure() && metering && observe_stereo);
    assert(!snd_pcm_plugin_params(&navigation, &p) && !stereo_device);
    assert(!snd_pcm_plugin_params(&music, &p) && stereo_device == &music && !device);
    aa_route_stream(1);
    limit = 128;
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == 128 && last == source && errno == ERANGE);
    limit = -1;
    assert(!snd_pcm_close(&music) && !stereo_device);
    aa_output_finish();
    assert(strstr(meter_log, "mode=stereo") && strstr(meter_log, "frames=32 ") && !strstr(meter_log, "output_lufs"));
    meter_log[0] = 0;
    assert(!unlink(AA_OPTIONS_DIR "aa_upmix.off"));
    assert(aa_output_configure() && metering && !observe_stereo);
    aa_route_enable(1);
    configure(&p);
    assert(!snd_pcm_plugin_prepare(&music, PLAY));
    for (unsigned i = 0; i < 3; i++) {
        for (unsigned j = 0; j < MAX_FRAMES * 2; j++) source[j] = i ? 0 : 16384;
        assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == sizeof(source));
        drain_worker();
    }
    assert(!snd_pcm_close(&music));
    aa_route_stream(0);
    aa_route_enable(0);
    aa_output_finish();
    assert(strstr(meter_log, "mode=upmix") && strstr(meter_log, "frames=2048 "));
    assert(strstr(meter_log, "channel=inL rms_dbfs=-6.02") && strstr(meter_log, "channel=TFR"));
    assert(!unlink(AA_OPTIONS_DIR "aa_audio.measure"));
}
int main(void) {
    check_policy();
    assert(init_scene("models/scene-masknet-c/scene_masknet_c.bin", WIDTH));
    snd_pcm_channel_params_t p = {0};
    p.channel = PLAY;
    p.mode = SND_PCM_MODE_BLOCK;
    p.format.voices = 2;
    p.format.rate = 48000;
    p.format.format = SND_PCM_SFMT_S16_LE;
    p.format.interleave = 1;
    p.buf.block.frag_size = 3072;
    configure(&p);
    assert(!device);
    aa_route_enable(1);
    configure(&p);
    assert(!device);
    static const unsigned char setup_msg[] = {0x80, 0, 8, 1}, start[] = {0x80, 1, 8, 0, 16, 0}, stop[] = {0x80, 2};
    aa_audio_config(&music, 0, 48000, 16, 2);
    aa_audio_discovery(&music, 5, 1);
    aa_audio_open(5, 5);
    aa_audio_packet(5, setup_msg, sizeof(setup_msg));
    aa_audio_packet(5, start, sizeof(start));
    assert(stream);
    assert(!snd_pcm_plugin_params(&navigation, &p) && !device);
    assert(snd_pcm_plugin_write(&navigation, source, 12) == 12 && last == source);
    assert(strstr(caps_log, "result=no_stream"));
    check_native_request(p);
    hardware.min_voices = hardware.max_voices = 2;
    check_refusal(&p, "device_voices");
    assert(strstr(caps_log, "voices=2..2"));
    hardware.max_voices = 6;
    check_refusal(&p, "device_voices");
    hardware.max_voices = WIDTH;
    hardware.min_fragment_size = 6144;
    hardware.max_fragment_size = 18432;
    check_refusal(&p, "device_fragment");
    hardware.max_fragment_size = 24576;
    hardware.min_rate = 44100;
    hardware.max_rate = 44100;
    check_refusal(&p, "device_rate");
    hardware.max_rate = 96000;
    hardware.formats = 1u << SND_PCM_SFMT_S16_LE;
    check_refusal(&p, "device_format");
    hardware.formats |= 1u << SND_PCM_SFMT_S32_LE;
    caps_result = -EIO;
    check_refusal(&p, "channel_info");
    assert(strstr(caps_log, "caps_rc=-"));
    caps_result = 0;
    p.format.rate = 44100;
    check_refusal(&p, "client_rate");
    assert(strstr(caps_log, "req_rate=44100"));
    p.format.rate = 48000;
    p.buf.block.frag_size = 8192;
    assert(!snd_pcm_plugin_params(&music, &p) && !device);
    aa_route_report();
    assert(strstr(caps_log, "req_frag=8192") && strstr(caps_log, "result=client_fragment"));
    p.buf.block.frag_size = 3072;
    fail_params = 1;
    configure(&p);
    assert(!device);
    fail_params = 0;
    bad_setup = 1;
    configure(&p);
    assert(!device);
    bad_setup = 0;
    int *faults[] = {&fail_get, &bad_sad, &fail_prepare};
    for (unsigned i = 0; i < 3; i++) {
        *faults[i] = 1;
        configure(&p);
        assert(device == &music);
        assert(!snd_pcm_plugin_prepare(&music, PLAY));
        assert(!device && client.format.voices == 2 && sad.asad == 0xc0);
        *faults[i] = 0;
    }
    fail_prepare = fail_restore = 1;
    configure(&p);
    assert(snd_pcm_plugin_prepare(&music, PLAY) < 0);
    unsigned before = calls;
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) < 0 && calls == before);
    assert(!snd_pcm_close(&music));
    fail_prepare = fail_restore = 0;
    configure(&p);
    sad.codec = 9;
    assert(snd_pcm_plugin_prepare(&music, PLAY) < 0 && sad.codec == 9);
    assert(!snd_pcm_close(&music));
    configure(&p);
    assert(!snd_pcm_plugin_prepare(&music, PLAY));
    fail_get = 1;
    assert(snd_pcm_plugin_prepare(&music, PLAY) < 0 && client.format.voices == WIDTH);
    assert(!snd_pcm_close(&music));
    fail_get = 0;
    snd_pcm_channel_setup_t s = {0};
    configure(&p);
    assert(!snd_pcm_plugin_prepare(&music, PLAY));
    bad_setup = 1;
    assert(snd_pcm_plugin_setup(&music, &s) < 0 && !strcmp(last_issue, "setup"));
    before = calls;
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) < 0 && calls == before);
    assert(!snd_pcm_close(&music));
    bad_setup = 0;
    configure(&p);
    assert(!snd_pcm_plugin_prepare(&music, PLAY) && device == &music);
    assert(strstr(caps_log, "voices=2..8 rate=44100..96000 frag=6144..24576"));
    assert(strstr(caps_log, "target_voices=8 target_frag=24576 params_rc=0 result=configured"));
    assert(!skipped);
    assert(!snd_pcm_plugin_setup(&music, &s) && s.format.voices == 2 && s.buf.block.frag_size == 3072);
    assert(client.format.voices == WIDTH && client.buf.block.frag_size == 24576);
    check_playout();
    /* Reset and deliberately miss every DSP deadline. Commit only accepted
     * frames, crossing the 4096-frame dry ring and 768-frame slot boundaries. */
    assert(!snd_pcm_plugin_flush(&music, PLAY));
    unsigned pos = 0;
    for (unsigned i = 0; i < 16; i++) {
        unsigned take = (i % 2) ? 2048 : 613;
        for (unsigned j = 0; j < MAX_FRAMES; j++) {
            source[j * 2] = (int16_t)(pos + j + 1);
            source[j * 2 + 1] = -source[j * 2];
        }
        limit = take * FRAME_BYTES;
        assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == (ssize_t)take * 4);
        for (unsigned j = 0; j < take; j++) {
            int v = (int)(pos + j + 1) - AA_DELAY;
            if (v < 0) v = 0;
            assert(written[j * WIDTH] == v * 65536 && written[j * WIDTH + 1] == -v * 65536);
            for (unsigned k = 2; k < WIDTH; k++) assert(!written[j * WIDTH + k]);
        }
        pos += take;
        if (i < 8) queued = 0;
    }
    assert(shorts && dry_frames && gaps);
    unsigned cursor = output.cursor;
    limit = -EAGAIN;
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == -EAGAIN && output.cursor == cursor);
    limit = 0;
    assert(!snd_pcm_plugin_write(&music, source, sizeof(source)) && output.cursor == cursor);
    limit = -1;
    aa_audio_packet(5, stop, sizeof(stop));
    assert(!stream);
    unsigned pending = queued;
    for (unsigned i = 0; i < 4; i++) {
        assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == sizeof(source));
        for (unsigned j = 0; j < MAX_FRAMES * WIDTH; j++) assert(!written[j]);
        assert(queued == pending && !output.cursor);
    }
    limit = 31;
    assert(snd_pcm_plugin_write(&music, source, sizeof(source)) == -EIO);
    assert(!snd_pcm_close(&music) && !device);
    aa_route_enable(0);
    limit = -1;
    assert(!meter_log[0]);
    check_controls(p);
    puts("aa_output_test: 3072/24576 requests, SCENE to eight slots, stereo recovery, short writes, delay and resets "
         "PASS");
    return 0;
}
