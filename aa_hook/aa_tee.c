/*
 * Loopback Annex-B tee: Android Auto cluster pictures -> altscreen_render.
 *
 * gal's receiver thread hands every access unit (AU) to aa_tee_frame(). It is
 * appended to a bounded in-memory list under one short mutex hold and the call
 * returns; it never waits for the consumer. A writer thread serves one TCP client
 * on 127.0.0.1:<port> (altscreen_render, which also reads the CarPlay tee).
 *
 * The list keeps every AU since the last keyframe (IDR, with the SPS/PPS from the
 * codec message prepended), so a renderer that connects mid-stream - or restarts -
 * starts on a keyframe at once instead of waiting for the phone's next one. When
 * the list exceeds its byte/AU budget the oldest AUs are dropped; a new client then
 * waits for the next keyframe, and a client that falls behind skips to it.
 *
 * aa_tee_reset() (new playback session, sink gone) drops the list and closes the
 * client, so the renderer reconnects with a fresh decoder for the next stream.
 *
 * The writer thread blocks SIGPIPE: the renderer closing its end must cost only the
 * client, never gal (issue #48, see writer()).
 *
 * Back-channel: the renderer may send one byte 'K' when its decoder reports a damaged
 * picture. The tee cannot make a key frame itself; it records the request, as it does
 * when a client connects or falls behind after the cached key frame was dropped for the
 * byte budget, and aa_focus.c asks the phone for one (on by default from 1.6, off with
 * aa_cluster.keyframe_refocus_off). The request stands until a key frame has gone out to
 * the client, or the client is gone: a request raised while the phone was already restarting
 * the stream must not cost a second focus bounce 10 s later (issue #79, car log 001). A
 * client that closes its end is noticed on the next read instead of the next failed send.
 *
 * A picture the tee cannot keep mid-stream (over TEE_AU_MAX, out of memory) breaks the
 * group: every later AU is dropped until the phone's next key frame. A client that has
 * caught up to that point raises the same request, so the cockpit map does not stand still
 * for the minute or two Android Auto takes to send one on its own.
 *
 * Each client's first key frame is logged with how long it took and where it came from
 * (`tee.client keyframe after N ms (cached | stream start | ...the phone's next one)`). The
 * last case is the cockpit freeze of issue #79: the renderer reconnected after a main-screen
 * yield, the cached key frame was gone, and the map stood still until the phone sent one.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "aa_hook.h"

#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#define TEE_AU_MAX      (2u * 1024u * 1024u)   /* one AU */
#define TEE_CACHE_BYTES (8u * 1024u * 1024u)   /* ~8 s at the phone's 1080p rate */
#define TEE_CACHE_AUS   512u
#define TEE_CODEC_MAX   4096u

struct au {
    struct au *next;
    uint64_t seq;
    size_t size;
    int key;
    unsigned char data[1];
};

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t more = PTHREAD_COND_INITIALIZER;
static struct au *head, *tail;      /* oldest .. newest retained AU */
static size_t cache_bytes;
static unsigned cache_aus;
static uint64_t next_seq = 1;
static uint64_t epoch = 1;          /* bumped by aa_tee_reset: the client is closed */
static int need_idr = 1;            /* nothing is kept until the stream (re)starts on a keyframe */
static unsigned char codec[TEE_CODEC_MAX];
static size_t codec_size;
static unsigned codec_types;
static int codec_fresh;             /* codec[] arrived since the last accepted frame */
static unsigned long drops, sent_aus;
static int started;
static int keyframe_wanted;          /* the client needs a key frame; writer thread sets and clears */
static int stream_lost;              /* an AU was dropped mid-stream: nothing more until a key frame */

/* Timed waits on CLOCK_MONOTONIC where the condition variable takes it (QNX, Linux): a
 * wall-clock step back would otherwise stall the writer until the next AU. Stays on
 * CLOCK_REALTIME when pthread_condattr_setclock refuses (aa_tee_start): deadlines from one
 * clock on a condition variable of the other would all be in the past (a busy loop in gal). */
static clockid_t tee_clock = CLOCK_REALTIME;

static uint64_t tee_mono_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000u + (uint64_t)(t.tv_nsec / 1000000L);
}

int aa_tee_keyframe_wanted(void) {
    int w;
    pthread_mutex_lock(&lock);
    w = keyframe_wanted;
    pthread_mutex_unlock(&lock);
    return w;
}

/* The client got a key frame, or is gone: nothing is wanted any more. */
static void keyframe_done(void) {
    pthread_mutex_lock(&lock);
    keyframe_wanted = 0;
    pthread_mutex_unlock(&lock);
}

unsigned aa_nal_types(const void *data, size_t size) {
    const unsigned char *p = data;
    size_t i;
    unsigned types = 0;
    if (!p) return 0;
    for (i = 0; i + 3 < size; ++i)
        if (!p[i] && !p[i + 1] && p[i + 2] == 1) types |= 1u << (p[i + 3] & 31);
    return types;
}

/* caller holds lock */
static void drop_oldest_locked(void) {
    struct au *a = head;
    if (!a) return;
    head = a->next;
    if (!head) tail = NULL;
    cache_bytes -= a->size;
    cache_aus--;
    free(a);
}

/* caller holds lock */
static void clear_locked(void) {
    while (head) drop_oldest_locked();
}

void aa_tee_codec(const void *data, size_t size) {
    unsigned types;
    if (!data || !size) return;
    types = aa_nal_types(data, size);
    pthread_mutex_lock(&lock);
    /* Codec messages normally carry SPS and PPS together. Keep split messages too,
     * starting over when a new SPS announces a new configuration. */
    if (types & (1u << 7)) {
        codec_size = 0;
        codec_types = 0;
        need_idr = 1;
    }
    if (size <= sizeof(codec) - codec_size) {
        memcpy(codec + codec_size, data, size);
        codec_size += size;
        codec_types |= types;
        codec_fresh = 1;
    } else {
        codec_size = 0;
        codec_types = 0;
        codec_fresh = 0;
        need_idr = 1;
    }
    pthread_mutex_unlock(&lock);
}

void aa_tee_frame(const void *data, size_t size) {
    struct au *a;
    unsigned types;
    size_t extra;
    int key;
    const char *lost = NULL;
    if (!started || !data || !size) return;
    types = aa_nal_types(data, size);
    key = (types & (1u << 5)) != 0;
    pthread_mutex_lock(&lock);
    if (!key && need_idr) goto out;
    /* A keyframe is only decodable with its SPS (7) and PPS (8). */
    if (key && ((types | codec_types) & 0x180u) != 0x180u) {
        lost = "key frame without SPS/PPS";
        goto drop;
    }
    extra = key && (types & 0x180u) != 0x180u ? codec_size : 0;
    if (size > TEE_AU_MAX - extra) {
        drops++;
        lost = "picture over 2 MB";
        goto drop;
    }
    a = malloc(sizeof(*a) + extra + size);
    if (!a) {
        drops++;
        lost = "out of memory";
        goto drop;
    }
    if (extra) memcpy(a->data, codec, extra);
    memcpy(a->data + extra, data, size);
    a->size = extra + size;
    a->key = key;
    a->seq = next_seq++;
    a->next = NULL;
    /* A keyframe starts a new self-contained group: older AUs are no longer needed. */
    if (key) clear_locked();
    if (tail)
        tail->next = a;
    else
        head = a;
    tail = a;
    cache_bytes += a->size;
    cache_aus++;
    while (head != tail && (cache_bytes > TEE_CACHE_BYTES || cache_aus > TEE_CACHE_AUS)) drop_oldest_locked();
    need_idr = 0;
    codec_fresh = 0;
    if (key) stream_lost = 0;
    pthread_cond_broadcast(&more);
    goto out;
drop:
    /* Mid-stream (a group was running): every later AU is dropped until the phone's next
     * key frame. The writer asks for one for a client that has caught up (writer()). At
     * stream start nothing was shown yet, and the phone's first key frame is on its way. */
    if (need_idr)
        lost = NULL;
    else
        stream_lost = 1;
    need_idr = 1;
    pthread_cond_broadcast(&more);
out:
    pthread_mutex_unlock(&lock);
    if (lost) aa_log("tee.drop %s mid-stream: waiting for the phone's next key frame", lost);
}

/* caller holds lock */
static void reset_locked(int keep_codec) {
    clear_locked();
    if (!keep_codec) {
        codec_size = 0;
        codec_types = 0;
        codec_fresh = 0;
    }
    need_idr = 1;
    stream_lost = 0;                   /* the next stream starts on its own key frame */
    epoch++;
    pthread_cond_broadcast(&more);
}

void aa_tee_reset(const char *reason) {
    pthread_mutex_lock(&lock);
    reset_locked(0);
    pthread_mutex_unlock(&lock);
    aa_debug("tee.reset reason=%s", reason);
}

void aa_tee_next_playback(const char *reason) {
    int kept;
    pthread_mutex_lock(&lock);
    kept = codec_fresh && codec_size > 0;
    reset_locked(kept);
    pthread_mutex_unlock(&lock);
    aa_debug("tee.reset reason=%s%s", reason, kept ? " keep_codec=1" : "");
}

/* ---- writer thread ---- */

static int send_all(int fd, const unsigned char *p, size_t n) {
    while (n) {
        ssize_t w = send(fd, p, n, 0);
        if (w < 0 && errno == EINTR) continue;
        if (w <= 0) return -1;
        p += w;
        n -= (size_t)w;
    }
    return 0;
}

/* Next AU for a client whose last sent seq is *cursor (0 = new client). Copies it into
 * *buf. Returns its size, 0 when there is nothing yet; *keyless is set when the client
 * needs a key frame and the list holds none, *key when the AU returned is one. caller
 * holds lock. */
static size_t next_au_locked(uint64_t *cursor, unsigned char **buf, size_t *cap, int *keyless, int *key) {
    struct au *a = head;
    if (!a) return 0;
    if (*cursor == 0 || *cursor + 1 < a->seq) {
        /* New, or fell behind the retained list: resume on the first kept keyframe. */
        while (a && !a->key) a = a->next;
        if (!a) {                     /* evicted for the byte budget: only a new one helps */
            keyframe_wanted = 1;
            *keyless = 1;
        }
    } else {
        while (a && a->seq <= *cursor) a = a->next;
    }
    if (!a) return 0;
    if (*cap < a->size) {
        unsigned char *n = realloc(*buf, a->size);
        if (!n) return 0;
        *buf = n;
        *cap = a->size;
    }
    memcpy(*buf, a->data, a->size);
    *cursor = a->seq;
    *key = a->key;
    return a->size;
}

static int accept_client(int lfd) {
    struct timeval tv = {2, 0};
    int fd = accept(lfd, NULL, NULL);
    if (fd < 0) return -1;
    /* A stuck consumer must not hold the writer forever: give up the client instead. */
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
    return fd;
}

/* How long the current client waits for its first key frame (issue #79). since = when it
 * started to need one (0 = it has one), fresh_seq = the first AU it did not find cached,
 * had_none = the tee had no key frame for it, so it waited for the phone's next one. */
struct kf_wait {
    uint64_t since, fresh_seq;
    int had_none;
};

static void kf_wait_served(struct kf_wait *w, uint64_t seq) {
    unsigned long long ms;
    if (!w->since) return;
    ms = (unsigned long long)(tee_mono_ms() - w->since);
    if (w->had_none)
        aa_debug("tee.client keyframe after %llu ms (the tee had none: waited for the phone's next one)", ms);
    else if (seq < w->fresh_seq)
        aa_debug("tee.client keyframe after %llu ms (cached)", ms);
    else
        aa_debug("tee.client keyframe after %llu ms (stream start)", ms);
    w->since = 0;
    w->had_none = 0;
}

/* The client goes before its key frame came: say how long it had waited for the phone. Its
 * request goes with it; the next client raises its own if it has to wait. */
static void kf_wait_dropped(struct kf_wait *w) {
    if (w->since && w->had_none)
        aa_log("tee.client gone after waiting %llu ms for the phone's next key frame",
               (unsigned long long)(tee_mono_ms() - w->since));
    w->since = 0;
    w->had_none = 0;
    keyframe_done();
}

static void *writer(void *arg) {
    int lfd = (int)(intptr_t)arg, cfd = -1;
    uint64_t cursor = 0, client_epoch = 0;
    struct kf_wait kw = {0, 0, 0};
    unsigned char *buf = NULL;
    size_t cap = 0;
    sigset_t pipe_sig;

    /* send() to a peer that closed or reset its end fails with EPIPE and generates SIGPIPE
     * for the calling thread (POSIX). QNX io-pkt does that on the first send after the
     * renderer let go (planned reconnect, restart, crash) and has no MSG_NOSIGNAL (it fails
     * with ENOSYS). gal leaves SIGPIPE at its default, so it killed gal and the whole Android
     * Auto session with it (issue #48: the 120 s software -> hardware reconnect). Blocked in
     * this thread only: send() returns EPIPE, the client is dropped below, gal's own signal
     * dispositions stay untouched. */
    sigemptyset(&pipe_sig);
    sigaddset(&pipe_sig, SIGPIPE);
    pthread_sigmask(SIG_BLOCK, &pipe_sig, NULL);
    for (;;) {
        struct pollfd lp;
        size_t n = 0;
        int keyless, key;
        struct timespec until;

        /* A newer client (renderer restart) replaces the current one. */
        lp.fd = lfd;
        lp.events = POLLIN;
        lp.revents = 0;
        if (poll(&lp, 1, cfd < 0 ? 200 : 0) > 0 && (lp.revents & POLLIN)) {
            int nfd = accept_client(lfd);
            if (nfd >= 0) {
                if (cfd >= 0) {
                    close(cfd);
                    kf_wait_dropped(&kw);
                }
                cfd = nfd;
                cursor = 0;
                pthread_mutex_lock(&lock);
                client_epoch = epoch;
                kw.fresh_seq = next_seq;
                pthread_mutex_unlock(&lock);
                kw.since = tee_mono_ms();
                kw.had_none = 0;
                aa_debug("tee.client connected");
            }
        }
        if (cfd < 0) continue;

        {
            /* Back-channel: 'K' = key frame wanted; 0 bytes = client gone. Read only what
             * poll() reports: the socket is blocking and this thread sends every picture,
             * so it must not depend on io-pkt honouring MSG_DONTWAIT (it has no MSG_NOSIGNAL). */
            unsigned char in[16];
            ssize_t r = -1;
            struct pollfd cp;
            cp.fd = cfd;
            cp.events = POLLIN;
            cp.revents = 0;
            if (poll(&cp, 1, 0) > 0 && (cp.revents & (POLLIN | POLLHUP | POLLERR))) r = recv(cfd, in, sizeof(in), 0);
            if (r == 0) {
                close(cfd);
                cfd = -1;
                aa_debug("tee.client closed its end sent=%lu drops=%lu", sent_aus, drops);
                kf_wait_dropped(&kw);
                continue;
            }
            if (r > 0 && memchr(in, 'K', (size_t)r)) {
                pthread_mutex_lock(&lock);
                keyframe_wanted = 1;
                pthread_mutex_unlock(&lock);
                aa_log("tee.client keyframe_request (damaged picture)");
            }
        }

        pthread_mutex_lock(&lock);
        if (client_epoch != epoch) {
            pthread_mutex_unlock(&lock);
            close(cfd);
            cfd = -1;
            aa_debug("tee.client closed (new stream)");
            kf_wait_dropped(&kw);
            continue;
        }
        keyless = key = 0;
        n = next_au_locked(&cursor, &buf, &cap, &keyless, &key);
        if (!n && stream_lost) {
            /* The client has everything the tee kept, and the stream lost a picture after
             * that: only the phone's next key frame moves the map again. A client that joins
             * gets the cached group first and asks once it has caught up. */
            keyframe_wanted = 1;
            keyless = 1;
        }
        if (keyless) {
            kw.had_none = 1;
            if (!kw.since) kw.since = tee_mono_ms();   /* fell behind past the kept key frame */
        }
        if (!n) {
            clock_gettime(tee_clock, &until);
            until.tv_nsec += 100000000L;
            if (until.tv_nsec >= 1000000000L) {
                until.tv_sec++;
                until.tv_nsec -= 1000000000L;
            }
            pthread_cond_timedwait(&more, &lock, &until);
            pthread_mutex_unlock(&lock);
            continue;
        }
        pthread_mutex_unlock(&lock);
        if (send_all(cfd, buf, n) != 0) {
            close(cfd);
            cfd = -1;
            aa_log("tee.client lost errno=%d sent=%lu drops=%lu", errno, sent_aus, drops);
            kf_wait_dropped(&kw);
            continue;
        }
        sent_aus++;
        kf_wait_served(&kw, cursor);
        if (key) keyframe_done();
    }
    return NULL;
}

int aa_tee_start(int port) {
    struct sockaddr_in sa;
    pthread_t t;
    int one = 1, fd;
    fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);   /* never leaves the head unit */
    if (bind(fd, (struct sockaddr *)&sa, sizeof(sa)) != 0 || listen(fd, 2) != 0) {
        aa_log("tee.listen port=%d failed errno=%d", port, errno);
        close(fd);
        return -1;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
#if !defined(__APPLE__)
    {
        /* Before the writer exists and before any frame: nothing waits on or signals it yet. */
        pthread_condattr_t ca;
        pthread_condattr_init(&ca);
        if (pthread_condattr_setclock(&ca, CLOCK_MONOTONIC) == 0) {
            pthread_cond_destroy(&more);
            if (pthread_cond_init(&more, &ca) == 0) {
                tee_clock = CLOCK_MONOTONIC;
            } else {
                pthread_cond_init(&more, NULL);
                aa_log("tee.clock monotonic condition variable refused; wall clock");
            }
        } else {
            aa_log("tee.clock CLOCK_MONOTONIC refused; wall clock");
        }
        pthread_condattr_destroy(&ca);
    }
#endif
    if (pthread_create(&t, NULL, writer, (void *)(intptr_t)fd) != 0) {
        close(fd);
        return -1;
    }
    pthread_detach(t);
    started = 1;
    aa_debug("tee.listen 127.0.0.1:%d", port);
    return 0;
}
