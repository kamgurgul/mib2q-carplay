/* SPDX-License-Identifier: GPL-3.0-or-later
 * Observe only successful GAL entertainment writes. QSA's plugin can itself call
 * the raw API, so record the outer params API and count only writes at that layer.
 * Never change parameters, metadata, caller buffers, return values or errno.
 */
#include "aa_route.h"
#include "aa_hook.h"
#include <dlfcn.h>
#include <errno.h>
#include <string.h>
#include <sys/asoundlib.h>
#include <sys/types.h>
#include <time.h>

#define EXPORT      __attribute__((visibility("default")))
#define LOAD(x)     __atomic_load_n(&(x), __ATOMIC_ACQUIRE)
#define STORE(x, v) __atomic_store_n(&(x), (v), __ATOMIC_RELEASE)
#define COUNT(x)    __atomic_add_fetch(&(x), 1u, __ATOMIC_RELAXED)
enum { RAW = 1, PLUGIN = 2 };
static snd_pcm_t *media;
static unsigned enabled, stream, epoch, api, rejected;
static unsigned setups, format, channels, rate, fragment, writes, first_size, last_size, short_writes, failures;
static int (*pcm_info)(snd_pcm_t *, snd_pcm_info_t *);

void aa_route_enable(int on) {
    if (on) pcm_info = dlsym(RTLD_NEXT, "snd_pcm_info");
    STORE(enabled, on && pcm_info);
    if (!on) {
        STORE(media, NULL);
        COUNT(epoch);
    }
}

void aa_route_stream(unsigned id) {
    if (LOAD(stream) != id) {
        STORE(stream, 0);
        COUNT(epoch);
        STORE(stream, id);
    }
}

/* Only the DSP worker and its shutdown path log these counters. */
void aa_route_report(void) {
    aa_log("audio.route enabled=%u setups=%u api=%u format=%u channels=%u rate=%u frag=%u "
           "writes=%u first_bytes=%u last_bytes=%u short=%u errors=%u rejected=%u",
           LOAD(enabled), LOAD(setups), LOAD(api), LOAD(format), LOAD(channels), LOAD(rate), LOAD(fragment),
           LOAD(writes), LOAD(first_size), LOAD(last_size), LOAD(short_writes), LOAD(failures), LOAD(rejected));
}

static void configured(snd_pcm_t *handle, const snd_pcm_channel_params_t *p, unsigned layer, int rc) {
    if (!LOAD(enabled) || !handle || !p || p->channel != SND_PCM_CHANNEL_PLAYBACK) return;
    if (handle == LOAD(media)) {
        STORE(media, NULL);
        COUNT(epoch);
    }
    if (rc) return;
    snd_pcm_info_t info;
    memset(&info, 0, sizeof(info));
    if (pcm_info(handle, &info) || memcmp(info.name, "mpl6_gal_ent", sizeof("mpl6_gal_ent"))) return;
    COUNT(setups);
    STORE(api, layer);
    STORE(format, p->format.format);
    STORE(rate, p->format.rate);
    STORE(channels, p->format.voices);
    STORE(fragment, p->mode == SND_PCM_MODE_BLOCK ? p->buf.block.frag_size : 0);
    if (p->mode != SND_PCM_MODE_BLOCK || p->format.format != SND_PCM_SFMT_S16_LE || p->format.voices != 2 ||
        p->format.rate != 48000 || p->format.interleave != 1) {
        COUNT(rejected);
        return;
    }
    COUNT(epoch);
    STORE(media, handle);
}

/* Resolve once, including when a library calls into QSA before gal's constructor. */
#define RESOLVE(name)                      \
    static __typeof__(&name) cached;       \
    __typeof__(&name) real = LOAD(cached); \
    if (!real) {                           \
        int saved = errno;                 \
        real = dlsym(RTLD_NEXT, #name);    \
        if (!real) {                       \
            errno = ENOSYS;                \
            return -1;                     \
        }                                  \
        STORE(cached, real);               \
        errno = saved;                     \
    }

#define PARAMS(name, layer)                                      \
    EXPORT int name(snd_pcm_t *h, snd_pcm_channel_params_t *p) { \
        RESOLVE(name);                                           \
        int rc = real(h, p);                                     \
        int saved = errno;                                       \
        configured(h, p, layer, rc);                             \
        errno = saved;                                           \
        return rc;                                               \
    }

typedef ssize_t (*write_fn)(snd_pcm_t *, const void *, size_t);

/* A completed render is useful only if it was ready when the write began.
 * Time spent sleeping inside QSA must not count as extra processing budget. */
static ssize_t observe_write(write_fn real, unsigned layer, snd_pcm_t *h, const void *buf, size_t n) {
    unsigned generation = LOAD(epoch);
    if (!h || h != LOAD(media) || LOAD(api) != layer || !LOAD(stream)) return real(h, buf, n);
    int saved = errno;
    struct timespec t;
    uint64_t deadline = clock_gettime(CLOCK_MONOTONIC, &t) ? 0 : (uint64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
    errno = saved;
    ssize_t rc = real(h, buf, n);
    saved = errno;
    if (generation == LOAD(epoch) && h == LOAD(media)) {
        if (COUNT(writes) == 1) STORE(first_size, (unsigned)n);
        STORE(last_size, (unsigned)n);
        if (rc < 0 || (size_t)rc > n || !buf || rc % 4 || !deadline) {
            COUNT(failures);
            COUNT(epoch);
        } else {
            if ((size_t)rc < n) COUNT(short_writes);
            if (rc && !aa_upmix_accepted(generation, buf, (size_t)rc, deadline)) COUNT(epoch);
        }
    }
    errno = saved;
    return rc;
}

EXPORT ssize_t snd_pcm_plugin_write(snd_pcm_t *h, const void *buf, size_t n) {
    RESOLVE(snd_pcm_plugin_write);
    return observe_write(real, PLUGIN, h, buf, n);
}

EXPORT ssize_t snd_pcm_write(snd_pcm_t *h, const void *buf, size_t n) {
    RESOLVE(snd_pcm_write);
    return observe_write(real, RAW, h, buf, n);
}

#define BOUNDARY(name)                                                                  \
    EXPORT int name(snd_pcm_t *h, int channel) {                                        \
        RESOLVE(name);                                                                  \
        if (h && h == LOAD(media) && channel == SND_PCM_CHANNEL_PLAYBACK) COUNT(epoch); \
        return real(h, channel);                                                        \
    }

PARAMS(snd_pcm_plugin_params, PLUGIN)
PARAMS(snd_pcm_channel_params, RAW)
BOUNDARY(snd_pcm_plugin_flush)
BOUNDARY(snd_pcm_channel_flush)
BOUNDARY(snd_pcm_plugin_prepare)
BOUNDARY(snd_pcm_channel_prepare)

EXPORT int snd_pcm_close(snd_pcm_t *h) {
    RESOLVE(snd_pcm_close);
    if (h && h == LOAD(media)) {
        STORE(media, NULL);
        COUNT(epoch);
    }
    return real(h);
}
