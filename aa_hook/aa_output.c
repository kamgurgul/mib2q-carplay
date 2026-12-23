/* SPDX-License-Identifier: GPL-3.0-or-later
 * Opt-in wired J525 trial. Adapt GAL's plugin handle in place. GAL still owns
 * the device, focus, write pacing and every acknowledgement. Never open DIO.
 */
#include "aa_route.h"
#include "aa_hook.h"
#include "aa_playout.h"
#include "aa_meter.h"
#include <sys/types.h>
#include <sys/asoundlib.h>
#include <dlfcn.h>
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#ifdef __QNXNTO__
#include <devctl.h>
#endif

#define EXPORT    __attribute__((visibility("default")))
#define GET(x)    __atomic_load_n(&(x), __ATOMIC_ACQUIRE)
#define SET(x, v) __atomic_store_n(&(x), (v), __ATOMIC_RELEASE)
#define ADD(x, v) __atomic_add_fetch(&(x), (v), __ATOMIC_RELAXED)
enum { PLAY = SND_PCM_CHANNEL_PLAYBACK, WIDTH = 8, MAX_FRAMES = 2048, FRAME_BYTES = WIDTH * 4 };
enum { STEREO_FRAGMENT = AA_FRAMES * 4, NATIVE_FRAGMENT = AA_FRAMES * FRAME_BYTES };
typedef char output_channels_check[AA_UPMIX_LAB == WIDTH && AA_SAMPLES == WIDTH * AA_FRAMES ? 1 : -1];

#include "aa_gal.h"

#ifndef AA_OUTPUT_POLICY
#define AA_OUTPUT_POLICY "/mnt/app/root/hooks/carplay_audio.env"
#endif
#ifndef AA_OPTIONS_DIR
#define AA_OPTIONS_DIR "/mnt/app/root/"
#endif
int aa_output_requested(void) {
    const char *wireless = getenv("AA_WIRELESS_MODE");
    if (wireless && !strcmp(wireless, "1")) return 0;
    FILE *f = fopen(AA_OUTPUT_POLICY, "r");
    if (!f) return 0;
    char data[96] = {0};
    static const char policy[] = "export AUDIO_AMP_MODE=external_512\n# AA_OUTPUT=8\n";
    size_t n = fread(data, 1, sizeof(data), f);
    int ok = !ferror(f) && n == sizeof(policy) - 1 && !memcmp(data, policy, n);
    fclose(f);
    return ok;
}

static int (*info_fn)(snd_pcm_t *, snd_pcm_info_t *);
static int (*caps_fn)(snd_pcm_t *, snd_pcm_channel_info_t *);
static int (*fd_fn)(snd_pcm_t *, int);
static int (*control_fn)(int, int, void *, size_t, int *);
static int (*params_fn)(snd_pcm_t *, snd_pcm_channel_params_t *);
static int (*setup_fn)(snd_pcm_t *, snd_pcm_channel_setup_t *);
static int (*prepare_fn)(snd_pcm_t *, int);
static int (*flush_fn)(snd_pcm_t *, int);
static int (*close_fn)(snd_pcm_t *);
static ssize_t (*write_fn)(snd_pcm_t *, const void *, size_t);

/* Wrappers must also forward before initialization and on unsupported units. */
#define RESOLVE(fn, symbol)                                   \
    do {                                                      \
        if (!GET(fn)) {                                       \
            int saved = errno;                                \
            __typeof__(fn) found = dlsym(RTLD_NEXT, #symbol); \
            if (!found) return -ENOSYS;                       \
            SET(fn, found);                                   \
            errno = saved;                                    \
        }                                                     \
    } while (0)

static unsigned enabled, stream, generation, opened, refused, rollbacks, errors, writes, shorts;
static unsigned wet_frames, dry_frames, priming, gaps, busy;
static const char *last_issue = "none";
static snd_pcm_t *device;
static snd_pcm_t *stereo_device;
static unsigned metering, observe_stereo;
static snd_pcm_channel_params_t original;
enum state { INVALID, CONFIGURED, PREPARED };
static enum state state;
static pthread_mutex_t io = PTHREAD_MUTEX_INITIALIZER;
static pthread_t owner;
static int inside;

static int enter(void) {
    if (pthread_mutex_trylock(&io)) return 0;
    SET(owner, pthread_self());
    SET(inside, 1);
    return 1;
}
static void leave(void) {
    SET(inside, 0);
    pthread_mutex_unlock(&io);
}
static int internal(void) {
    return GET(inside) && pthread_equal(GET(owner), pthread_self());
}

/* Read once per verified wired connection, never from a playback callback. */
int aa_output_configure(void) {
    int upmix = !aa_marker(AA_OPTIONS_DIR "aa_upmix.off");
    int measure = aa_marker(AA_OPTIONS_DIR "aa_audio.measure");
    if (measure && !upmix) info_fn = dlsym(RTLD_NEXT, "snd_pcm_info");
    int active = measure && (upmix || info_fn) && aa_meter_start();
    SET(metering, active);
    SET(observe_stereo, active && !upmix);
    aa_log("audio.options upmix=%s measurements=%s", upmix ? "on" : "off",
           active    ? "on"
           : measure ? "unavailable"
                     : "off");
    return upmix;
}

void aa_output_finish(void) {
    SET(observe_stereo, 0);
    SET(stereo_device, NULL);
    SET(metering, 0);
    aa_meter_stop();
}

void aa_route_enable(int on) {
    if (on) {
        info_fn = dlsym(RTLD_NEXT, "snd_pcm_info");
        caps_fn = dlsym(RTLD_NEXT, "snd_pcm_channel_info");
        fd_fn = dlsym(RTLD_NEXT, "snd_pcm_file_descriptor");
        control_fn = dlsym(RTLD_NEXT, "devctl");
        SET(setup_fn, dlsym(RTLD_NEXT, "snd_pcm_plugin_setup"));
        SET(params_fn, dlsym(RTLD_NEXT, "snd_pcm_plugin_params"));
        SET(prepare_fn, dlsym(RTLD_NEXT, "snd_pcm_plugin_prepare"));
        SET(write_fn, dlsym(RTLD_NEXT, "snd_pcm_plugin_write"));
        SET(flush_fn, dlsym(RTLD_NEXT, "snd_pcm_plugin_flush"));
        on = info_fn && caps_fn && fd_fn && control_fn && GET(setup_fn) && GET(params_fn) && GET(prepare_fn) &&
             GET(write_fn) && GET(flush_fn);
    }
    SET(enabled, on);
    ADD(generation, 1);
}

void aa_route_stream(unsigned id) {
    if (GET(stream) != id) {
        SET(stream, 0);
        ADD(generation, 1);
        SET(stream, id);
        if (!id && GET(metering)) aa_meter_flush();
    }
}

/* The params wrapper is serialized by io. Only the SCENE worker drains
 * these snapshots. Never write the log from a QSA callback. */
struct caps_event {
    int mode, rate, voices, format, interleave, fragment;
    int caps_rc, params_rc;
    int min_voices, max_voices, min_rate, max_rate, min_fragment, max_fragment;
    unsigned formats;
    const char *result;
};
enum { CAPS_EVENTS = 8 };
static struct caps_event events[CAPS_EVENTS];
static unsigned produced, consumed, skipped;

static void publish_caps(const struct caps_event *event) {
    unsigned next = GET(produced);
    if (next - GET(consumed) < CAPS_EVENTS) {
        events[next % CAPS_EVENTS] = *event;
        SET(produced, next + 1);
    } else
        ADD(skipped, 1);
    /* A refusal produces no DSP periods, so request a report immediately. */
    aa_upmix_route_summary();
}

void aa_route_report(void) {
    unsigned end = GET(produced);
    for (unsigned i = GET(consumed); i != end; i++) {
        struct caps_event e = events[i % CAPS_EVENTS];
        SET(consumed, i + 1);
        aa_log("audio.caps attempt=%u device=mpl6_gal_ent req_mode=%d req_rate=%d req_voices=%d req_format=%d "
               "req_interleave=%d req_frag=%d caps_rc=%d voices=%d..%d rate=%d..%d frag=%d..%d formats=%#x "
               "target_voices=%d target_frag=%d params_rc=%d result=%s skipped=%u",
               i + 1, e.mode, e.rate, e.voices, e.format, e.interleave, e.fragment, e.caps_rc, e.min_voices,
               e.max_voices, e.min_rate, e.max_rate, e.min_fragment, e.max_fragment, e.formats, WIDTH, NATIVE_FRAGMENT,
               e.params_rc, e.result, GET(skipped));
    }
    aa_log("audio.output enabled=%u opened=%u refused=%u rollback=%u errors=%u writes=%u short=%u "
           "wet_frames=%u dry_frames=%u priming=%u gaps=%u busy=%u delay_frames=%u last_issue=%s",
           GET(enabled), GET(opened), GET(refused), GET(rollbacks), GET(errors), GET(writes), GET(shorts),
           GET(wet_frames), GET(dry_frames), GET(priming), GET(gaps), GET(busy), AA_DELAY, GET(last_issue));
}

static const char *request_issue(const struct caps_event *e, const snd_pcm_channel_info_t *caps) {
    if (!GET(enabled)) return "disabled";
    if (!GET(stream)) return "no_stream";
    if (e->mode != SND_PCM_MODE_BLOCK) return "client_mode";
    if (e->rate != 48000) return "client_rate";
    if (e->voices != 2) return "client_voices";
    if (e->interleave != 1) return "client_interleave";
    if (e->format != SND_PCM_SFMT_S16_LE) return "client_format";
    /* GAL can copy the device fragment into its stereo request (capture 006).
     * Both byte counts describe one 768-frame period in their own formats. */
    if (e->fragment != STEREO_FRAGMENT && e->fragment != NATIVE_FRAGMENT) return "client_fragment";
    if (e->caps_rc) return "channel_info";
    return gal_caps_issue(caps, WIDTH);
}

static int readback(snd_pcm_t *h, int wide) {
    snd_pcm_channel_setup_t s = {0};
    s.channel = PLAY;
    if (setup_fn(h, &s) || s.mode != SND_PCM_MODE_BLOCK || s.format.interleave != 1 || s.format.rate != 48000) return 0;
    if (wide)
        return s.format.voices == WIDTH && s.format.format == SND_PCM_SFMT_S32_LE &&
               s.buf.block.frag_size == NATIVE_FRAGMENT;
    /* On rollback QSA may echo the saved request or normalize to stereo. */
    return s.format.voices == 2 && s.format.format == SND_PCM_SFMT_S16_LE &&
           (s.buf.block.frag_size == STEREO_FRAGMENT || s.buf.block.frag_size == original.buf.block.frag_size);
}

static int stereo(snd_pcm_t *h, int prepare) {
    state = INVALID;
    snd_pcm_channel_params_t p = original;
    int rc = params_fn(h, &p);
    if (!rc && !readback(h, 0)) rc = -EIO;
    if (!rc && prepare) rc = prepare_fn(h, PLAY);
    if (!rc) {
        SET(device, NULL);
        ADD(rollbacks, 1);
    } else {
        SET(last_issue, "restore");
        ADD(errors, 1);
    }
    return rc;
}

EXPORT int snd_pcm_plugin_params(snd_pcm_t *h, snd_pcm_channel_params_t *p) {
    RESOLVE(params_fn, snd_pcm_plugin_params);
    if (!h || !p || p->channel != PLAY || internal()) return params_fn(h, p);
    if (GET(observe_stereo)) {
        /* Pass through unchanged. Observe only confirmed media writes, never navigation. */
        if (GET(stereo_device) == h) SET(stereo_device, NULL);
        int rc = params_fn(h, p);
        int saved = errno;
        snd_pcm_info_t info = {0};
        if (!rc && p->mode == SND_PCM_MODE_BLOCK && p->format.rate == 48000 && p->format.voices == 2 &&
            p->format.interleave == 1 && p->format.format == SND_PCM_SFMT_S16_LE && !info_fn(h, &info) &&
            !memcmp(info.name, "mpl6_gal_ent", sizeof("mpl6_gal_ent"))) {
            ADD(generation, 1);
            SET(stereo_device, h);
        }
        errno = saved;
        return rc;
    }
    if (!GET(enabled) && h != GET(device)) return params_fn(h, p);
    snd_pcm_info_t info = {0};
    int saved = errno;
    if (h != GET(device) && (info_fn(h, &info) || memcmp(info.name, "mpl6_gal_ent", sizeof("mpl6_gal_ent")))) {
        errno = saved;
        return params_fn(h, p);
    }
    if (!enter()) return -EBUSY;
    if (GET(device) && GET(device) != h) {
        leave();
        return -EBUSY;
    }
    ADD(generation, 1);
    state = INVALID;
    snd_pcm_channel_info_t caps = {0};
    caps.channel = PLAY;
    int caps_rc = caps_fn(h, &caps);
    struct caps_event event = {.mode = p->mode,
                               .rate = p->format.rate,
                               .voices = p->format.voices,
                               .format = p->format.format,
                               .interleave = p->format.interleave,
                               .fragment = p->mode == SND_PCM_MODE_BLOCK ? p->buf.block.frag_size : 0,
                               .caps_rc = caps_rc,
                               .min_voices = caps.min_voices,
                               .max_voices = caps.max_voices,
                               .min_rate = caps.min_rate,
                               .max_rate = caps.max_rate,
                               .min_fragment = caps.min_fragment_size,
                               .max_fragment = caps.max_fragment_size,
                               .formats = caps.formats};
    const char *issue = request_issue(&event, &caps);
    errno = saved;
    int rc;
    if (!issue) {
        original = *p;
        snd_pcm_channel_params_t wide = *p;
        wide.format.format = SND_PCM_SFMT_S32_LE;
        wide.format.voices = WIDTH;
        wide.buf.block.frag_size = NATIVE_FRAGMENT;
        SET(device, h);
        rc = params_fn(h, &wide);
        event.params_rc = rc;
        if (!rc && readback(h, 1)) {
            state = CONFIGURED;
            event.result = "configured";
        } else {
            event.result = rc ? "params" : "readback";
            SET(last_issue, event.result);
            rc = stereo(h, 0);
        }
    } else {
        event.result = issue;
        SET(last_issue, issue);
        ADD(refused, 1);
        rc = params_fn(h, p);
        event.params_rc = rc;
        if (!rc) SET(device, NULL);
    }
    saved = errno;
    publish_caps(&event);
    leave();
    errno = saved;
    return rc;
}

/* QSA's plugin write helper calls setup internally. It needs the physical
 * geometry. Only GAL should see the original stereo client settings. */
EXPORT int snd_pcm_plugin_setup(snd_pcm_t *h, snd_pcm_channel_setup_t *s) {
    RESOLVE(setup_fn, snd_pcm_plugin_setup);
    if (!h || h != GET(device) || !s || s->channel != PLAY || internal()) return setup_fn(h, s);
    if (!enter()) return -EBUSY;
    int rc = setup_fn(h, s);
    if (h == GET(device)) {
        if (rc || state == INVALID || s->format.voices != WIDTH || s->format.format != SND_PCM_SFMT_S32_LE ||
            s->format.rate != 48000 || s->format.interleave != 1 || s->mode != SND_PCM_MODE_BLOCK ||
            s->buf.block.frag_size != NATIVE_FRAGMENT) {
            state = INVALID;
            SET(last_issue, "setup");
            ADD(errors, 1);
            if (!rc) rc = -EIO;
        } else {
            s->format = original.format;
            s->buf.block.frag_size = STEREO_FRAGMENT;
        }
    }
    leave();
    return rc;
}

static int sad_write(int fd, struct gal_sad value) {
    struct gal_sad check = {0};
    return !control_fn(fd, (int)0x8018fa01u, &value, sizeof(value), NULL) &&
           !control_fn(fd, 0x4018fa00, &check, sizeof(check), NULL) && gal_sad_equal(&check, &value);
}

EXPORT int snd_pcm_plugin_prepare(snd_pcm_t *h, int channel) {
    RESOLVE(prepare_fn, snd_pcm_plugin_prepare);
    if (!h || h != GET(device) || channel != PLAY || internal()) return prepare_fn(h, channel);
    if (!enter()) return -EBUSY;
    ADD(generation, 1);
    int rc = -EIO;
    if (h == GET(device) && state != INVALID) {
        int fd = fd_fn(h, PLAY);
        struct gal_sad prior = {0};
        if (fd < 0 || control_fn(fd, 0x4018fa00, &prior, sizeof(prior), NULL)) {
            SET(last_issue, "metadata_read");
            if (state == CONFIGURED)
                rc = stereo(h, 1);
            else {
                state = INVALID;
                ADD(errors, 1);
            }
        } else {
            struct gal_sad wide = prior, dry = prior;
            gal_set_pcm(&wide, WIDTH);
            gal_set_pcm(&dry, 2);
            if (!gal_sad_equal(&prior, &dry) && !gal_sad_equal(&prior, &wide)) {
                /* Never overwrite an unknown descriptor on this handle. */
                SET(last_issue, "metadata_unknown");
                state = INVALID;
                ADD(errors, 1);
            } else if (GET(enabled) && GET(stream) && sad_write(fd, wide) && !prepare_fn(h, PLAY) && readback(h, 1)) {
                state = PREPARED;
                ADD(opened, 1);
                rc = 0;
            } else {
                SET(last_issue, "prepare");
                state = INVALID;
                flush_fn(h, PLAY);
                if (sad_write(fd, dry))
                    rc = stereo(h, 1);
                else {
                    SET(last_issue, "metadata_restore");
                    ADD(errors, 1);
                }
            }
        }
    }
    leave();
    return rc;
}

EXPORT int snd_pcm_plugin_flush(snd_pcm_t *h, int channel) {
    RESOLVE(flush_fn, snd_pcm_plugin_flush);
    if (h && h == GET(stereo_device) && channel == PLAY) ADD(generation, 1);
    if (!h || h != GET(device) || channel != PLAY || internal()) return flush_fn(h, channel);
    if (!enter()) return -EBUSY;
    ADD(generation, 1);
    int rc = flush_fn(h, channel);
    leave();
    return rc;
}

EXPORT int snd_pcm_close(snd_pcm_t *h) {
    RESOLVE(close_fn, snd_pcm_close);
    if (h && h == GET(stereo_device)) {
        SET(stereo_device, NULL);
        ADD(generation, 1);
        aa_meter_flush();
    }
    if (!h || h != GET(device) || internal()) return close_fn(h);
    if (!enter()) return -EBUSY;
    ADD(generation, 1);
    int rc = close_fn(h);
    SET(device, NULL);
    state = INVALID;
    leave();
    return rc;
}

/* Only the GAL writer touches these buffers. Snapshot the whole period at its
 * first write so a split or retried write cannot switch source halfway through. */
struct output_period {
    int32_t pcm[AA_SAMPLES];
    int wet;
};
static struct {
    unsigned generation, epoch, sequence, offset, cursor, warmup;
    int16_t dry[AA_DELAY][2];
    struct output_period plan[4];
    int32_t out[MAX_FRAMES][WIDTH];
} output;

static void reset_worker(void) {
    output.sequence = output.offset = 0;
    if (!++output.epoch) output.epoch++;
}

static void preview(unsigned frames, uint64_t deadline) {
    unsigned pos = 0, i = 0;
    while (pos < frames) {
        struct output_period *p = &output.plan[i];
        unsigned offset = i ? 0 : output.offset;
        unsigned n = AA_FRAMES - offset;
        if (n > frames - pos) n = frames - pos;
        if (!offset) {
            unsigned seq = output.sequence + i + 1;
            p->wet = GET(enabled) && seq > AA_LEAD && aa_upmix_read(output.epoch, seq - AA_LEAD, p->pcm, deadline);
        }
        if (p->wet) {
            memcpy(output.out[pos], p->pcm + offset * WIDTH, n * FRAME_BYTES);
        } else {
            memset(output.out[pos], 0, n * FRAME_BYTES);
            for (unsigned k = pos; k < pos + n; k++) {
                const int16_t *d = output.dry[(output.cursor + k) % AA_DELAY];
                output.out[k][0] = (int32_t)d[0] * 65536;
                output.out[k][1] = (int32_t)d[1] * 65536;
            }
        }
        pos += n;
        i++;
    }
}

/* Advance by exactly the frames accepted by QSA. On worker backpressure
 * re-prime SCENE only. The independent dry delay must stay continuous. */
static void commit(const void *src, unsigned frames, uint64_t deadline) {
    unsigned pos = 0, i = 0;
    while (pos < frames) {
        unsigned n = AA_FRAMES - output.offset;
        if (n > frames - pos) n = frames - pos;
        if (output.plan[i].wet)
            ADD(wet_frames, n);
        else if (output.sequence < AA_LEAD)
            ADD(priming, n);
        else
            ADD(dry_frames, n);
        output.offset += n;
        if (output.offset == AA_FRAMES) {
            output.offset = 0;
            output.sequence++;
        } else if (i)
            output.plan[0] = output.plan[i];
        pos += n;
        i++;
    }
    unsigned first = AA_DELAY - output.cursor;
    if (first > frames) first = frames;
    /* Compare accepted output with the stereo samples from the same point
     * in the song. Copy before overwriting the dry delay, skipping startup. */
    if (GET(metering)) {
        unsigned skip = output.warmup < frames ? output.warmup : frames;
        output.warmup -= skip;
        if (skip < first)
            aa_meter_submit(output.generation, output.dry[output.cursor + skip], output.out[skip], first - skip);
        unsigned next = skip > first ? skip : first;
        if (next < frames)
            aa_meter_submit(output.generation, output.dry[next - first], output.out[next], frames - next);
    }
    memcpy(output.dry[output.cursor], src, first * 4);
    if (first < frames) memcpy(output.dry, (const unsigned char *)src + first * 4, (frames - first) * 4);
    output.cursor = (output.cursor + frames) % AA_DELAY;
    if (GET(enabled) && !aa_upmix_accepted(output.epoch, src, frames * 4, deadline)) {
        ADD(gaps, 1);
        reset_worker();
    }
}

EXPORT ssize_t snd_pcm_plugin_write(snd_pcm_t *h, const void *src, size_t bytes) {
    RESOLVE(write_fn, snd_pcm_plugin_write);
    if (h && h == GET(stereo_device) && GET(stream)) {
        unsigned gen = GET(generation);
        ssize_t rc = write_fn(h, src, bytes);
        int saved = errno;
        if (rc > 0 && (size_t)rc <= bytes && !(rc % 4) && gen == GET(generation) && h == GET(stereo_device))
            aa_meter_submit(gen, src, NULL, (unsigned)rc / 4);
        errno = saved;
        return rc;
    }
    if (!h || h != GET(device) || internal()) return write_fn(h, src, bytes);
    if (!bytes) return 0;
    if (!src || bytes % 4) return -EINVAL;
    if (!enter()) {
        ADD(busy, 1);
        return -EAGAIN;
    }
    if (h != GET(device) || state != PREPARED) {
        leave();
        return -EIO;
    }
    unsigned gen = GET(generation);
    if (gen != output.generation) {
        reset_worker();
        output.generation = gen;
        output.warmup = AA_DELAY;
        output.cursor = 0;
        memset(output.dry, 0, sizeof(output.dry));
    }
    struct timespec t;
    uint64_t deadline = clock_gettime(CLOCK_MONOTONIC, &t) ? 0 : (uint64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
    unsigned frames = bytes / 4 > MAX_FRAMES ? MAX_FRAMES : bytes / 4;
    int active = GET(stream) != 0;
    if (active)
        preview(frames, deadline);
    else
        memset(output.out, 0, frames * FRAME_BYTES);
    if (gen != GET(generation)) {
        leave();
        return -EAGAIN;
    }
    ssize_t rc = write_fn(h, output.out, frames * FRAME_BYTES);
    int saved = errno;
    ADD(writes, 1);
    if (rc < 0 || (size_t)rc > frames * FRAME_BYTES || rc % FRAME_BYTES) {
        SET(last_issue, "write");
        ADD(errors, 1);
        if (rc >= 0) {
            state = INVALID;
            rc = -EIO;
        }
    } else {
        unsigned accepted = (unsigned)rc / FRAME_BYTES;
        if (accepted * 4 < bytes) ADD(shorts, 1);
        if (active && accepted && gen == GET(generation)) commit(src, accepted, deadline);
        rc = accepted * 4;
    }
    leave();
    errno = saved;
    return rc;
}
