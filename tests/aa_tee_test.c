/*
 * Host test for aa_hook/aa_tee.c over real loopback sockets: nothing before the first
 * keyframe, SPS/PPS prepended to it, live delivery, a client joining mid-stream starts on
 * the cached keyframe, a newer client replaces the old one, reset closes the client, and an
 * overflowed cache makes a new client wait for the next keyframe. Issue #48: a SIGPIPE raised
 * at the writer thread (QNX io-pkt does that when the renderer closed its end) must not end
 * the process, and a client that resets mid-stream costs only that client. Each client's first
 * key frame is logged with where it came from (issue #79: the freeze after a main-screen yield
 * is the "waited for the phone's next one" case).
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "aa_hook.h"

#undef NDEBUG
#include <arpa/inet.h>
#include <assert.h>
#include <errno.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

/* The writer logs from its own thread: remember which thread that is, and count lost clients. */
static pthread_mutex_t seen_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_t writer_thread;
static int writer_seen, clients_lost, clients_closed;
static int kf_cached, kf_start, kf_phone, kf_gone, drop_logs;

int aa_verbose = 1;
void aa_log(const char *fmt, ...) {
    pthread_mutex_lock(&seen_lock);
    if (!strncmp(fmt, "tee.client connected", 20)) {
        writer_thread = pthread_self();
        writer_seen = 1;
    }
    if (!strncmp(fmt, "tee.client lost", 15)) clients_lost++;
    if (!strncmp(fmt, "tee.client closed its end", 25)) clients_closed++;
    if (!strncmp(fmt, "tee.client keyframe after", 25)) {
        if (strstr(fmt, "(cached)"))
            kf_cached++;
        else if (strstr(fmt, "(stream start)"))
            kf_start++;
        else if (strstr(fmt, "phone's next one"))
            kf_phone++;
    }
    if (!strncmp(fmt, "tee.client gone after waiting", 29)) kf_gone++;
    if (!strncmp(fmt, "tee.drop", 8)) drop_logs++;
    pthread_mutex_unlock(&seen_lock);
}

/* The key-frame log lines reach these counts within 1.5 s. The writer thread logs right after
 * the send (or the close), so the client can see its data before the line is counted. */
static int kf_counts(int cached, int start, int phone, int gone) {
    int i, ok = 0;
    for (i = 0; i < 75 && !ok; i++) {
        pthread_mutex_lock(&seen_lock);
        ok = kf_cached == cached && kf_start == start && kf_phone == phone && kf_gone == gone;
        pthread_mutex_unlock(&seen_lock);
        if (!ok) usleep(20000);
    }
    if (!ok)
        printf("FAIL: key-frame log cached=%d start=%d phone=%d gone=%d, wanted %d %d %d %d\n", kf_cached, kf_start,
               kf_phone, kf_gone, cached, start, phone, gone);
    return ok;
}
int aa_marker(const char *path) {
    (void)path;
    return 0;
}

static int lost(void) {
    int n;
    pthread_mutex_lock(&seen_lock);
    n = clients_lost;
    pthread_mutex_unlock(&seen_lock);
    return n;
}

static int closed_end(void) {
    int n;
    pthread_mutex_lock(&seen_lock);
    n = clients_closed;
    pthread_mutex_unlock(&seen_lock);
    return n;
}

static int port;

static int client(void) {
    struct sockaddr_in sa;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    assert(fd >= 0);
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    assert(connect(fd, (struct sockaddr *)&sa, sizeof(sa)) == 0);
    usleep(300000);   /* the writer accepts within its 200 ms poll */
    return fd;
}

/* Read exactly n bytes within ms; returns bytes read (n on success, 0 on EOF). */
static size_t read_n(int fd, unsigned char *buf, size_t n, int ms) {
    size_t got = 0;
    while (got < n) {
        struct pollfd p = {fd, POLLIN, 0};
        ssize_t r;
        if (poll(&p, 1, ms) <= 0) break;
        r = recv(fd, buf + got, n - got, 0);
        if (r <= 0) break;
        got += (size_t)r;
    }
    return got;
}

static int nothing_for(int fd, int ms) {
    struct pollfd p = {fd, POLLIN, 0};
    return poll(&p, 1, ms) == 0;
}

static int closed_within(int fd, int ms) {
    unsigned char b;
    struct pollfd p = {fd, POLLIN, 0};
    if (poll(&p, 1, ms) <= 0) return 0;
    return recv(fd, &b, 1, 0) == 0;
}

static const unsigned char SPS_PPS[] = {0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 0, 1, 0x68, 4, 5};
static const unsigned char IDR[] = {0, 0, 0, 1, 0x65, 0xaa, 0xbb, 0xcc};
static const unsigned char P1[] = {0, 0, 0, 1, 0x41, 0x11};
static const unsigned char P2[] = {0, 0, 0, 1, 0x41, 0x22};
static const unsigned char P3[] = {0, 0, 0, 1, 0x41, 0x33};

static void expect(int fd, const unsigned char *a, size_t an, const unsigned char *b, size_t bn, const char *what) {
    unsigned char buf[64];
    assert(an + bn <= sizeof(buf));
    if (read_n(fd, buf, an + bn, 1500) != an + bn || memcmp(buf, a, an) != 0 || (bn && memcmp(buf + an, b, bn) != 0)) {
        printf("FAIL: %s\n", what);
        exit(1);
    }
}

int main(void) {
    int a, b, c, d, e, f, i;
    pthread_t writer;
    struct linger rst = {1, 0};
    static unsigned char big[300 * 1024];

    signal(SIGPIPE, SIG_DFL);           /* gal's disposition: the default ends the process */

    for (i = 0; i < 50; i++) {
        port = 41000 + (int)(getpid() % 9000) + i;
        if (aa_tee_start(port) == 0) break;
    }
    assert(i < 50);

    /* No keyframe yet: a P frame (and the codec message alone) send nothing. */
    a = client();
    aa_tee_codec(SPS_PPS, sizeof(SPS_PPS));
    aa_tee_frame(P1, sizeof(P1));
    assert(nothing_for(a, 300));

    /* Keyframe goes out with SPS/PPS in front, then live P frames. */
    aa_tee_frame(IDR, sizeof(IDR));
    expect(a, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "keyframe with SPS/PPS");
    aa_tee_frame(P1, sizeof(P1));
    expect(a, P1, sizeof(P1), NULL, 0, "live P frame");
    assert(kf_counts(0, 1, 0, 0));      /* the stream's first key frame, after the client came */

    /* A newer client replaces the old one and starts on the cached keyframe. */
    b = client();
    assert(closed_within(a, 1500));
    close(a);
    expect(b, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "join: cached keyframe");
    expect(b, P1, sizeof(P1), NULL, 0, "join: cached P frame");
    aa_tee_frame(P2, sizeof(P2));
    expect(b, P2, sizeof(P2), NULL, 0, "join: then live");
    assert(kf_counts(1, 1, 0, 0));      /* logged once per client, not per AU */

    /* Reset (new stream) closes the client; the renderer reconnects for a fresh decoder. */
    aa_tee_reset("test");
    assert(closed_within(b, 1500));
    close(b);

    /* After reset: codec + keyframe again, then overflow the 8 MB cache with P frames. */
    aa_tee_codec(SPS_PPS, sizeof(SPS_PPS));
    aa_tee_frame(IDR, sizeof(IDR));
    memset(big, 0x5a, sizeof(big));
    memcpy(big, P1, sizeof(P1));
    for (i = 0; i < 40; i++) aa_tee_frame(big, sizeof(big));   /* 12 MB > budget */
    (void)aa_tee_keyframe_wanted();
    f = client();
    assert(nothing_for(f, 400));        /* the keyframe was dropped: wait for the next one */
    c = client();                       /* a renderer that reconnects while it waits */
    assert(closed_within(f, 1500));
    close(f);
    assert(kf_counts(1, 1, 0, 1));      /* the replaced client's wait is logged when it goes */
    assert(nothing_for(c, 400));
    /* ... and the tee records that the client needs one (aa_focus.c may ask the phone). */
    assert(aa_tee_keyframe_wanted() == 1);
    usleep(250000);
    assert(aa_tee_keyframe_wanted() == 1);   /* stands while the client still waits */
    aa_tee_frame(IDR, sizeof(IDR));
    expect(c, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "after overflow: next keyframe");
    assert(kf_counts(1, 1, 1, 1));      /* issue #79: the wait for the phone's next key frame */
    aa_tee_frame(P3, sizeof(P3));
    expect(c, P3, sizeof(P3), NULL, 0, "after overflow: live");
    (void)aa_tee_keyframe_wanted();
    usleep(250000);
    assert(aa_tee_keyframe_wanted() == 0);   /* a client that has a keyframe wants nothing */

    /* Back-channel: one byte 'K' from the renderer (damaged picture) raises the request. It
     * stands until a key frame has reached the client, then clears, so aa_focus.c never serves
     * an answered request again (issue #79, car log 001: a second bounce 10 s later). */
    {
        int kf = 0;
        assert(write(c, "K", 1) == 1);
        for (i = 0; i < 50 && !kf; i++) {
            usleep(20000);
            kf = aa_tee_keyframe_wanted();
        }
        assert(kf);
        usleep(250000);
        assert(aa_tee_keyframe_wanted() == 1);   /* reading it changes nothing */
        aa_tee_frame(IDR, sizeof(IDR));
        expect(c, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "back-channel: next keyframe");
        for (i = 0; i < 50 && aa_tee_keyframe_wanted(); i++) usleep(20000);
        assert(aa_tee_keyframe_wanted() == 0);   /* answered */
        aa_tee_frame(P3, sizeof(P3));
        expect(c, P3, sizeof(P3), NULL, 0, "back-channel: then live");
        /* A request goes with the client that made it. */
        assert(write(c, "K", 1) == 1);
        kf = 0;
        for (i = 0; i < 50 && !kf; i++) {
            usleep(20000);
            kf = aa_tee_keyframe_wanted();
        }
        assert(kf);
    }
    /* A renderer that closes its end is dropped on the next read, not at the next send. */
    close(c);
    for (i = 0; i < 50 && !closed_end(); i++) usleep(20000);
    assert(closed_end() == 1);
    for (i = 0; i < 50 && aa_tee_keyframe_wanted(); i++) usleep(20000);
    assert(aa_tee_keyframe_wanted() == 0);

    /* Issue #48. QNX io-pkt generates SIGPIPE for the writer thread on its first send after
     * the renderer closed its end (the 120 s reconnect), and gal keeps the default action, so
     * that ended gal and the Android Auto session. Deliver it the same way: the writer must
     * have it blocked, and it must go on serving. Without the fix this process dies here. */
    d = client();
    expect(d, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "sigpipe: join on the cached keyframe");
    expect(d, P3, sizeof(P3), NULL, 0, "sigpipe: cached P frame");
    pthread_mutex_lock(&seen_lock);
    assert(writer_seen && !pthread_equal(writer_thread, pthread_self()));
    writer = writer_thread;
    pthread_mutex_unlock(&seen_lock);
    assert(pthread_kill(writer, SIGPIPE) == 0);
    usleep(200000);
    aa_tee_frame(P1, sizeof(P1));
    expect(d, P1, sizeof(P1), NULL, 0, "sigpipe: the writer still serves after SIGPIPE");

    /* A renderer that resets mid-stream (crash, close with unread data) costs only that client:
     * the writer drops it and the next one starts on the cached keyframe. */
#ifdef __APPLE__
    {   /* XNU sends a socket's SIGPIPE to the process, not to the sending thread as POSIX
         * (and QNX) do, so this thread's default action would end the test. The per-thread
         * case is covered by the pthread_kill() above. */
        sigset_t pipe_sig;
        sigemptyset(&pipe_sig);
        sigaddset(&pipe_sig, SIGPIPE);
        pthread_sigmask(SIG_BLOCK, &pipe_sig, NULL);
    }
#endif
    assert(setsockopt(d, SOL_SOCKET, SO_LINGER, &rst, sizeof(rst)) == 0);
    close(d);
    for (i = 0; i < 50 && !lost(); i++) {
        aa_tee_frame(P2, sizeof(P2));
        usleep(20000);
    }
    assert(lost() >= 1);
    e = client();
    expect(e, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "after a reset client: cached keyframe");
    close(e);
    assert(kf_counts(3, 1, 1, 1));      /* b, d and e joined on the cached one */

    /* A picture the tee cannot keep (over its 2 MB AU limit) in a running group: every later
     * AU is dropped until the phone's next key frame. Until 1.6 nothing asked for one (only an
     * evicted key frame did), so the cockpit map stood still for a minute or two. */
    {
        static unsigned char huge[2u * 1024u * 1024u + 16u];
        int g, h, kf = 0, drops_seen;
        memcpy(huge, P1, sizeof(P1));
        aa_tee_reset("drop test");
        g = client();
        aa_tee_codec(SPS_PPS, sizeof(SPS_PPS));
        aa_tee_frame(IDR, sizeof(IDR));
        expect(g, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "drop: stream start");
        aa_tee_frame(P1, sizeof(P1));
        expect(g, P1, sizeof(P1), NULL, 0, "drop: live");
        assert(aa_tee_keyframe_wanted() == 0);
        aa_tee_frame(huge, sizeof(huge));
        aa_tee_frame(huge, sizeof(huge));        /* the second one is already in the wait */
        aa_tee_frame(P2, sizeof(P2));            /* undecodable without the dropped picture */
        for (i = 0; i < 50 && !kf; i++) {
            usleep(20000);
            kf = aa_tee_keyframe_wanted();
        }
        assert(kf);                              /* the watching client needs a key frame */
        assert(nothing_for(g, 300));
        assert(aa_tee_keyframe_wanted() == 1);   /* stands until one comes */
        aa_tee_frame(IDR, sizeof(IDR));
        expect(g, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "drop: next keyframe");
        for (i = 0; i < 50 && aa_tee_keyframe_wanted(); i++) usleep(20000);
        assert(aa_tee_keyframe_wanted() == 0);   /* answered, and the stream is whole again */
        aa_tee_frame(P3, sizeof(P3));
        expect(g, P3, sizeof(P3), NULL, 0, "drop: then live");
        usleep(250000);
        assert(aa_tee_keyframe_wanted() == 0);
        assert(kf_counts(3, 2, 2, 1));           /* g: stream start, then the phone's next one */

        /* With no client nothing is asked; a client that joins gets the cached group, then
         * asks once it has caught up to the lost picture. */
        drops_seen = closed_end();
        close(g);
        for (i = 0; i < 50 && closed_end() == drops_seen; i++) usleep(20000);
        assert(closed_end() == drops_seen + 1);
        aa_tee_frame(huge, sizeof(huge));
        usleep(300000);
        assert(aa_tee_keyframe_wanted() == 0);
        h = client();
        expect(h, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "lost stream: cached keyframe");
        expect(h, P3, sizeof(P3), NULL, 0, "lost stream: cached P frame");
        kf = 0;
        for (i = 0; i < 50 && !kf; i++) {
            usleep(20000);
            kf = aa_tee_keyframe_wanted();
        }
        assert(kf);
        aa_tee_frame(IDR, sizeof(IDR));
        expect(h, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "lost stream: next keyframe");
        for (i = 0; i < 50 && aa_tee_keyframe_wanted(); i++) usleep(20000);
        assert(aa_tee_keyframe_wanted() == 0);
        assert(kf_counts(4, 2, 3, 1));           /* h: cached, then the phone's next one */
        close(h);

        /* One log line per lost group, not per dropped AU; none for a drop at stream start. */
        aa_tee_reset("drop test: start");
        aa_tee_codec(SPS_PPS, sizeof(SPS_PPS));
        aa_tee_frame(huge, sizeof(huge));
        pthread_mutex_lock(&seen_lock);
        drops_seen = drop_logs;
        pthread_mutex_unlock(&seen_lock);
        if (drops_seen != 2) {
            printf("FAIL: %d tee.drop lines, wanted 2\n", drops_seen);
            return 1;
        }
    }

    /* Partial inline config (SPS without PPS) still receives cached SPS/PPS; next_playback
     * preserves a fresh codec[] received before any frame of the new stream, and clears a used one. */
    {
        static const unsigned char SPS_IDR[] = {0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 0, 1, 0x65, 0xdd};
        int k;
        aa_tee_reset("partial config");
        k = client();
        aa_tee_codec(SPS_PPS, sizeof(SPS_PPS));
        aa_tee_frame(SPS_IDR, sizeof(SPS_IDR));
        expect(k, SPS_PPS, sizeof(SPS_PPS), SPS_IDR, sizeof(SPS_IDR), "SPS-only IDR gets cached SPS/PPS");
        aa_tee_codec(SPS_PPS, sizeof(SPS_PPS));
        aa_tee_next_playback("next_playback fresh");
        assert(closed_within(k, 1500));
        close(k);
        k = client();
        aa_tee_frame(IDR, sizeof(IDR));
        expect(k, SPS_PPS, sizeof(SPS_PPS), IDR, sizeof(IDR), "next_playback kept fresh codec");
        aa_tee_next_playback("next_playback used");
        assert(closed_within(k, 1500));
        close(k);
        k = client();
        aa_tee_frame(IDR, sizeof(IDR));
        assert(nothing_for(k, 300));
        close(k);
    }

    /* NAL scan used by the producer. */
    assert(aa_nal_types(IDR, sizeof(IDR)) == (1u << 5));
    assert(aa_nal_types(SPS_PPS, sizeof(SPS_PPS)) == ((1u << 7) | (1u << 8)));

    printf("aa_tee_test: keyframe gating, SPS/PPS prefix, live, mid-stream join, client replace, "
           "reset, overflow, key frame wanted until served, key-frame wait log, back-channel, "
           "SIGPIPE at the writer, client reset, key frame wanted after a mid-stream drop PASS\n");
    return 0;
}
