/* SPDX-License-Identifier: GPL-3.0-or-later
 * Passive Android Auto media diagnostics. The receiver still handles every packet and ACK.
 * Both the router and the renderer can call us. Never hold the lock across receiver calls.
 */
#include "aa_hook.h"
#include "aa_audio_probe.h"
#include "aa_pb.h"
#include <pthread.h>
#include <string.h>
#include <time.h>

#ifdef AA_UPMIX_LAB
#include "aa_upmix.h"
#ifdef AA_ROUTE_LAB
#include "aa_route.h"
#endif
static unsigned generation;
static unsigned next_stream(void) {
    generation++;
    if (generation == 0) generation++;
    return generation;
}
#endif

enum { MAX_SINKS = 4, UNBOUND = 256, LOG_LIMIT = 128 };

struct playback {
    int active;
    unsigned session, packets, acks, backwards;
    uint64_t bytes, first_pts, last_pts, max_pts_step, last_ack_ms, max_ack_gap_ms;
#ifdef AA_UPMIX_LAB
    unsigned stream;
#endif
};

#ifdef AA_UPMIX_LAB
static void reset_stream(struct playback *s) {
#ifdef AA_ROUTE_LAB
    if (s->stream) aa_route_stream(0);
#endif
    s->stream = 0;
}
#endif

struct media_sink {
    const void *sink;
    unsigned service, channel;
#ifdef AA_UPMIX_LAB
    int stereo_at_index_zero, pcm_offer, pcm_setup;
#endif
    struct playback play;
};

static struct media_sink media[MAX_SINKS];
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static unsigned lines;

#define TRACE(...)                        \
    do {                                  \
        if (lines < LOG_LIMIT) {          \
            lines++;                      \
            aa_log("audio." __VA_ARGS__); \
        }                                 \
    } while (0)

static struct media_sink *find_sink(const void *sink, int create) {
    unsigned i;
    for (i = 0; i < MAX_SINKS; i++) {
        struct media_sink *m = &media[i];
        if (m->sink == sink) return m;
        if (create && !m->sink) {
            m->sink = sink;
            m->service = m->channel = UNBOUND;
            return m;
        }
    }
    return NULL;
}

static void summary(struct media_sink *m, const char *why) {
    const struct playback *s = &m->play;
    if (!s->active) return;
    TRACE("stats reason=%s channel=%u session=%u packets=%u bytes=%llu first_pts=%llu last_pts=%llu "
          "pts_backwards=%u ack_frames=%u max_ack_gap_ms=%llu max_pts_step=%llu",
          why, m->channel, s->session, s->packets, (unsigned long long)s->bytes, (unsigned long long)s->first_pts,
          (unsigned long long)s->last_pts, s->backwards, s->acks, (unsigned long long)s->max_ack_gap_ms,
          (unsigned long long)s->max_pts_step);
}

static void end_playback(struct media_sink *m, const char *why) {
    summary(m, why);
#ifdef AA_ROUTE_LAB
    if (m->play.stream) {
        aa_route_stream(0);
        aa_upmix_route_summary();
    }
#endif
    memset(&m->play, 0, sizeof(m->play));
}

/* Configuration precedes service registration. A local slot joins the offer to its eventual service id. */
void aa_audio_config(const void *sink, int index, unsigned rate, unsigned bits, unsigned channels) {
    struct media_sink *m;
    pthread_mutex_lock(&lock);
    m = find_sink(sink, 1);
#ifdef AA_UPMIX_LAB
    if (m && index == 0) {
        reset_stream(&m->play);
        m->stereo_at_index_zero = rate == 48000 && bits == 16 && channels == 2;
    }
#endif
    if (m)
        TRACE("config slot=%u index=%d rate=%u bits=%u channels=%u", (unsigned)(m - media), index, rate, bits,
              channels);
    pthread_mutex_unlock(&lock);
}

void aa_audio_discovery(const void *sink, unsigned service, unsigned codec) {
    struct media_sink *m;
    unsigned i;
    pthread_mutex_lock(&lock);
    /* A replacement sink may reuse an old service id before the process exits. */
    for (i = 0; i < MAX_SINKS; i++) {
        struct media_sink *old = &media[i];
        if (old->sink && old->sink != sink && old->service == service) {
            end_playback(old, "replaced");
            old->service = old->channel = UNBOUND;
        }
    }
    m = find_sink(sink, 1);
    if (m) {
        end_playback(m, "discovery");
#ifdef AA_UPMIX_LAB
        m->pcm_offer = codec == 1;
        m->pcm_setup = 0;
#endif
        m->service = service;
        m->channel = UNBOUND;
        TRACE("discovery slot=%u service=%u codec=%u", (unsigned)(m - media), service, codec);
    }
    pthread_mutex_unlock(&lock);
}

void aa_audio_open(unsigned service, unsigned channel) {
    unsigned i;
    pthread_mutex_lock(&lock);
    for (i = 0; i < MAX_SINKS; i++) {
        struct media_sink *m = &media[i];
        if (!m->sink || m->service == UNBOUND) continue;
        if (m->channel == channel || m->service == service) {
            end_playback(m, "rebind");
            m->channel = UNBOUND;
        }
        if (m->service == service) {
#ifdef AA_UPMIX_LAB
            m->pcm_setup = 0;
#endif
            m->channel = channel;
            TRACE("open service=%u channel=%u", service, channel);
        }
    }
    pthread_mutex_unlock(&lock);
}

/* Setup field 1 is the codec. Start fields 1 and 2 are the session and selected config index.
 * Skip extensions without printing their contents. Reject incomplete messages before changing state. */
static int control(aa_pb body, unsigned *first, unsigned *second) {
    unsigned f, w, seen = 0;
    uint64_t v;
    aa_pb sub;
    if (body.n > 4096) return 0;
    while (body.n) {
        if (!aa_pb_field(&body, &f, &w, &v, &sub)) return 0;
        if (f == 1 || (f == 2 && second)) {
            if (w || v > UINT32_MAX) return 0;
            if (f == 1)
                *first = (unsigned)v;
            else
                *second = (unsigned)v;
            seen |= f;
        }
    }
    return seen == (second ? 3u : 1u);
}

static void observe(struct media_sink *m, const unsigned char *p, unsigned n) {
    struct playback *s = &m->play;
    unsigned id, i, first = 0, index = 0;
    uint64_t pts = 0;
    if (!p || n < 2) return;
    id = ((unsigned)p[0] << 8) | p[1];
    p += 2;
    n -= 2;
    switch (id) {
    case 0x8000:
#ifdef AA_UPMIX_LAB
        m->pcm_setup = 0;
        reset_stream(s);
#endif
        if (!control((aa_pb){p, n}, &first, NULL)) break;
#ifdef AA_UPMIX_LAB
        m->pcm_setup = first == 1;
#endif
        TRACE("setup channel=%u codec=%u", m->channel, first);
        return;
    case 0x8001:
        if (!control((aa_pb){p, n}, &first, &index)) break;
        end_playback(m, "restart");
        s->active = 1;
        s->session = first;
#ifdef AA_UPMIX_LAB
        /* Only the measured P5152 PCM offer. Never feed an encoded or discrete stream to SCENE. */
        if (m->stereo_at_index_zero && m->pcm_offer && m->pcm_setup && index == 0) {
            s->stream = next_stream();
#ifdef AA_OUTPUT_LAB
            /* GAL may configure the sink before the first data packet. */
            aa_route_stream(s->stream);
#endif
        }
#endif
        TRACE("start channel=%u session=%u index=%u", m->channel, first, index);
        return;
    case 0x8002: end_playback(m, "stop"); return;
    case 0x0001:
    case 0x8014: TRACE("metadata channel=%u id=0x%04x bytes=%u", m->channel, id, n); return;
    case 0x0000:
        if (!s->active) return;
        if (n <= 8) break;
        for (i = 0; i < 8; i++) pts = (pts << 8) | p[i];
#ifdef AA_UPMIX_LAB
        if (s->stream) {
            /* Measured PTS increments are about 42667 us per 2048-frame packet. */
            if (s->packets && (pts <= s->last_pts || pts - s->last_pts > 100000)) s->stream = next_stream();
#ifdef AA_ROUTE_LAB
            aa_route_stream(s->stream);
#else
            aa_upmix_submit(s->stream, p + 8, n - 8);
#endif
        }
#endif
        if (!s->packets)
            s->first_pts = pts;
        else if (pts < s->last_pts)
            s->backwards++;
        else if (pts - s->last_pts > s->max_pts_step)
            s->max_pts_step = pts - s->last_pts;
        s->last_pts = pts;
        s->packets++;
        s->bytes += n - 8;
        if (s->packets == 1 || s->packets % 512 == 0) summary(m, "data");
        return;
    default: return;
    }
#ifdef AA_UPMIX_LAB
    reset_stream(s);
#endif
    TRACE("invalid channel=%u id=0x%04x bytes=%u", m->channel, id, n);
}

void aa_audio_packet(unsigned channel, const unsigned char *p, unsigned n) {
    unsigned i;
    pthread_mutex_lock(&lock);
    for (i = 0; i < MAX_SINKS; i++)
        if (media[i].sink && media[i].channel == channel) {
            observe(&media[i], p, n);
            break;
        }
    pthread_mutex_unlock(&lock);
}

void aa_audio_ack(const void *sink, int session, unsigned count) {
    struct media_sink *m;
    pthread_mutex_lock(&lock);
    m = find_sink(sink, 0);
    if (m && m->play.active && m->play.session == (unsigned)session) {
        struct playback *s = &m->play;
        struct timespec t;
        s->acks += count;
        if (clock_gettime(CLOCK_MONOTONIC, &t) == 0) {
            uint64_t now = (uint64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
            if (s->last_ack_ms && now >= s->last_ack_ms && now - s->last_ack_ms > s->max_ack_gap_ms)
                s->max_ack_gap_ms = now - s->last_ack_ms;
            s->last_ack_ms = now;
        }
    }
    pthread_mutex_unlock(&lock);
}

void aa_audio_shutdown(void) {
    unsigned i;
    pthread_mutex_lock(&lock);
    for (i = 0; i < MAX_SINKS; i++) end_playback(&media[i], "shutdown");
    memset(media, 0, sizeof(media));
    pthread_mutex_unlock(&lock);
}
