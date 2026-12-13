/*
 * Wireless Android Auto USBDI-over-TCP shim for stock MHI2Q gal (libaa_cluster_hook.so).
 *
 * Stock MHI2Q gal only speaks USBDI (libusbdi.so.2, 19 C functions) to an AOAP phone
 * (0x18D1:0x2D00) and passes the raw bulk byte stream directly into libautoreceiver.so.
 * Android Auto Wireless carries the exact same AAP framing + TLS 1.2 session over TCP
 * port 5277, which wireless-daemon's AaTcpBridge accepts and forwards to 127.0.0.1:19822.
 *
 * When AA_WIRELESS_MODE=1 is present in gal's environment (injected by libsi_adapter.so
 * ONLY for wireless GAL launches), these 19 interposed usbd_* functions present a virtual
 * AOAP USB device (0x18D1:0x2D00, Bulk IN 0x81, Bulk OUT 0x02) backed by the loopback TCP
 * socket to wireless-daemon. When AA_WIRELESS_MODE is absent or != "1", every single symbol
 * resolves the real libusbdi.so.2 symbol via dlsym(RTLD_NEXT, ...) so wired Android Auto and
 * USB wireless adapters (AAWireless / MA1) are 100% untouched.
 *
 * Zero firmware-specific offsets. Zero __thread / emutls usage (QNX 6.5 safe).
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#include "aa_hook.h"
#include "aa_usbdi_compat.h"

#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))

/* QNX 6.5 io-pkt rejects MSG_NOSIGNAL with ENOSYS; pipe_worker_thread blocks
 * SIGPIPE per-thread instead of mutating process-wide signal dispositions. */
#if defined(__QNX__) || defined(__QNXNTO__)
#define AA_WIRELESS_SEND_FLAGS 0
#elif defined(MSG_NOSIGNAL)
#define AA_WIRELESS_SEND_FLAGS MSG_NOSIGNAL
#else
#define AA_WIRELESS_SEND_FLAGS 0
#endif

#define AA_WIRELESS_PORT_DEFAULT 19822
#define AA_AOAP_VID              0x18D1u
#define AA_AOAP_PID              0x2D00u
#define AA_EP_IN                 0x81u
#define AA_EP_OUT                0x02u

/* ---- mode detection & RTLD_NEXT forwarding ------------------------------------------ */

static int wireless_mode_enabled(void) {
    const char *v = getenv("AA_WIRELESS_MODE");
    return v && v[0] == '1' && v[1] == '\0';
}

static uint16_t wireless_port(void) {
    const char *v = getenv("AA_WIRELESS_PORT");
    long p;
    if (!v || !*v) return AA_WIRELESS_PORT_DEFAULT;
    p = strtol(v, NULL, 10);
    if (p < 1 || p > 65535) return AA_WIRELESS_PORT_DEFAULT;
    return (uint16_t)p;
}

static void *next_sym(const char *name) {
    return dlsym(RTLD_NEXT, name);
}

/* ---- virtual USBDI objects ---------------------------------------------------------- */

struct usbd_desc_node {
    int kind; /* 1=dev, 2=cfg, 3=ifc, 4=ep_in, 5=ep_out */
};

struct usbd_urb {
    struct usbd_urb *link;
    struct usbd_urb *next;
    int is_vendor;
    uint32_t flags;
    uint16_t vendor_req;
    uint16_t vendor_rtype;
    uint16_t vendor_value;
    uint16_t vendor_index;
    void *buf;
    uint32_t len;
    uint32_t status;
    uint32_t actual_len;
    uint32_t timeout_ms;
    void (*callback)(struct usbd_urb *, struct usbd_pipe *, void *);
    void *cb_handle;
    int done;
    pthread_mutex_t sync_mu;
    pthread_cond_t sync_cv;
};

struct usbd_pipe {
    struct usbd_connection *conn;
    struct usbd_pipe *next;
    uint8_t ep_addr; /* 0x00=ctrl, 0x81=bulk IN, 0x02=bulk OUT */
    int wake_fd[2];
    pthread_mutex_t mu;
    pthread_cond_t cv;
    struct usbd_urb *head;
    struct usbd_urb *tail;
    int inflight;
    int aborted;
    int closed;
    int abort_waiters;
    int self_closed;
    int counted_in_pipe;
    int has_thread;
    pthread_t thread;
};

struct usbd_device {
    struct usbd_connection *conn;
    usbd_device_instance_t inst;
    usbd_descriptors_t desc_dev;
    usbd_descriptors_t desc_cfg;
    usbd_descriptors_t desc_ifc;
    usbd_descriptors_t desc_ep_in;
    usbd_descriptors_t desc_ep_out;
    struct usbd_desc_node node_dev;
    struct usbd_desc_node node_cfg;
    struct usbd_desc_node node_ifc;
    struct usbd_desc_node node_ep_in;
    struct usbd_desc_node node_ep_out;
    unsigned char extra[1]; /* flexible trailing storage for extra bytes */
};

struct usbd_connection {
    usbd_funcs_t funcs;
    int has_ident;
    usbd_device_ident_t ident;
    usbd_device_instance_t inst;
    uint16_t port;
    int sock_fd;
    int wake_fd[2];
    pthread_mutex_t mu;
    pthread_cond_t cv;
    int refcount;
    struct usbd_pipe *pipes;
    int inserted;
    int removed;
    int dead;
    int stop;
    int in_pipe_open;
    int has_thread;
    pthread_t thread;
};

/* ---- helpers ------------------------------------------------------------------------ */

static void wake_write(int fd) {
    char b = 1;
    if (fd >= 0) {
        ssize_t r = write(fd, &b, 1);
        (void)r;
    }
}

static void wake_drain(int fd) {
    char buf[32];
    if (fd < 0) return;
    while (read(fd, buf, sizeof(buf)) > 0) {}
}

static int make_wake_pipe(int fds[2]) {
    int i;
    fds[0] = -1;
    fds[1] = -1;
    if (pipe(fds) != 0) return -1;
    for (i = 0; i < 2; i++) {
        int fl = fcntl(fds[i], F_GETFL, 0);
        if (fl >= 0) (void)fcntl(fds[i], F_SETFL, fl | O_NONBLOCK);
        fl = fcntl(fds[i], F_GETFD, 0);
        if (fl >= 0) (void)fcntl(fds[i], F_SETFD, fl | FD_CLOEXEC);
    }
    return 0;
}

static void close_wake_pipe(int fds[2]) {
    if (fds[0] >= 0) {
        close(fds[0]);
        fds[0] = -1;
    }
    if (fds[1] >= 0) {
        close(fds[1]);
        fds[1] = -1;
    }
}

static uint64_t now_mono_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)(ts.tv_nsec / 1000000L);
}

static int ident_matches_aoap(const usbd_device_ident_t *id) {
    if (!id) return 1;
    if (id->vendor != USBD_CONNECT_WILDCARD && id->vendor != AA_AOAP_VID) return 0;
    if (id->device != USBD_CONNECT_WILDCARD && id->device != AA_AOAP_PID) return 0;
    if (id->dclass != USBD_CONNECT_WILDCARD && id->dclass != 0xFFu) return 0;
    if (id->subclass != USBD_CONNECT_WILDCARD && id->subclass != 0xFFu) return 0;
    if (id->protocol != USBD_CONNECT_WILDCARD && id->protocol != 0x00u) return 0;
    return 1;
}

static struct usbd_connection *conn_retain(struct usbd_connection *conn) {
    if (!conn) return NULL;
    pthread_mutex_lock(&conn->mu);
    conn->refcount++;
    pthread_mutex_unlock(&conn->mu);
    return conn;
}

static void conn_release(struct usbd_connection *conn) {
    int destroy = 0;
    if (!conn) return;
    pthread_mutex_lock(&conn->mu);
    if (conn->refcount > 0) conn->refcount--;
    destroy = (conn->refcount == 0);
    pthread_mutex_unlock(&conn->mu);
    if (destroy) {
        if (conn->sock_fd >= 0) {
            close(conn->sock_fd);
            conn->sock_fd = -1;
        }
        close_wake_pipe(conn->wake_fd);
        pthread_cond_destroy(&conn->cv);
        pthread_mutex_destroy(&conn->mu);
        free(conn);
    }
}

static void conn_wake_pipes_locked(struct usbd_connection *conn) {
    struct usbd_pipe *p;
    for (p = conn->pipes; p != NULL; p = p->next) { wake_write(p->wake_fd[1]); }
}

static void conn_mark_dead(struct usbd_connection *conn) {
    if (!conn) return;
    pthread_mutex_lock(&conn->mu);
    if (!conn->dead) {
        conn->dead = 1;
        if (conn->sock_fd >= 0) { shutdown(conn->sock_fd, SHUT_RDWR); }
        pthread_cond_broadcast(&conn->cv);
        wake_write(conn->wake_fd[1]);
        conn_wake_pipes_locked(conn);
    }
    pthread_mutex_unlock(&conn->mu);
}

static void pipe_unlink_conn(struct usbd_pipe *pipe) {
    struct usbd_connection *conn = pipe->conn;
    struct usbd_pipe **pp;
    if (!conn) return;
    pthread_mutex_lock(&conn->mu);
    for (pp = &conn->pipes; *pp != NULL; pp = &(*pp)->next) {
        if (*pp == pipe) {
            *pp = pipe->next;
            pipe->next = NULL;
            break;
        }
    }
    if (pipe->counted_in_pipe) {
        pipe->counted_in_pipe = 0;
        if (conn->in_pipe_open > 0) conn->in_pipe_open--;
        wake_write(conn->wake_fd[1]);
    }
    pthread_mutex_unlock(&conn->mu);
}

static void pipe_destroy(struct usbd_pipe *pipe) {
    pthread_mutex_lock(&pipe->mu);
    while (pipe->abort_waiters > 0) { pthread_cond_wait(&pipe->cv, &pipe->mu); }
    pthread_mutex_unlock(&pipe->mu);

    pipe_unlink_conn(pipe);
    conn_release(pipe->conn);
    pipe->conn = NULL;
    close_wake_pipe(pipe->wake_fd);
    pthread_cond_destroy(&pipe->cv);
    pthread_mutex_destroy(&pipe->mu);
    free(pipe);
}

static int connect_loopback(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in sa;
    int one = 1;
    int fl;
    if (fd < 0) return -1;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons(port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (connect(fd, (struct sockaddr *)&sa, sizeof(sa)) != 0) {
        close(fd);
        return -1;
    }
    fl = fcntl(fd, F_GETFL, 0);
    if (fl < 0 || fcntl(fd, F_SETFL, fl | O_NONBLOCK) != 0) {
        close(fd);
        return -1;
    }
    fl = fcntl(fd, F_GETFD, 0);
    if (fl >= 0) (void)fcntl(fd, F_SETFD, fl | FD_CLOEXEC);
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    (void)setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof(one));
#ifdef SO_NOSIGPIPE
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
    return fd;
}

static void complete_urb(struct usbd_urb *urb, struct usbd_pipe *pipe, uint32_t status, uint32_t actual_len) {
    void (*cb)(struct usbd_urb *, struct usbd_pipe *, void *);
    void *handle;

    pthread_mutex_lock(&urb->sync_mu);
    urb->status = status;
    urb->actual_len = actual_len;
    cb = urb->callback;
    handle = urb->cb_handle;
    urb->done = 1;
    pthread_cond_broadcast(&urb->sync_cv);
    pthread_mutex_unlock(&urb->sync_mu);

    if (cb) { cb(urb, pipe, handle); }
}

/* ---- connection monitor thread (insertion / removal lifecycle) ---------------------- */

static void *conn_monitor_thread(void *arg) {
    struct usbd_connection *conn = (struct usbd_connection *)arg;
    int fd = -1;
    int tries = 0;

    /* Connect to wireless-daemon's loopback bridge (retry up to ~10s). */
    while (tries < 100) {
        int stopped;
        pthread_mutex_lock(&conn->mu);
        stopped = conn->stop;
        pthread_mutex_unlock(&conn->mu);
        if (stopped) {
            conn_release(conn);
            return NULL;
        }

        fd = connect_loopback(conn->port);
        if (fd >= 0) break;

        struct pollfd pfd;
        pfd.fd = conn->wake_fd[0];
        pfd.events = POLLIN;
        pfd.revents = 0;
        (void)poll(&pfd, 1, 100);
        wake_drain(conn->wake_fd[0]);
        tries++;
    }

    if (fd < 0) {
        aa_log("wireless.usbdi connect 127.0.0.1:%u failed after retries", (unsigned)conn->port);
        conn_mark_dead(conn);
        conn_release(conn);
        return NULL;
    }

    pthread_mutex_lock(&conn->mu);
    if (conn->stop) {
        pthread_mutex_unlock(&conn->mu);
        /* gal disconnected while the bridge connect was in flight: its USB mode-switch
         * check opens a connection, attaches and disconnects without a transfer. */
        close(fd);
        conn_release(conn);
        return NULL;
    }
    conn->sock_fd = fd;
    pthread_mutex_unlock(&conn->mu);

    aa_debug("wireless.usbdi connected 127.0.0.1:%u -> synthetic AOAP 0x18D1:0x2D00", (unsigned)conn->port);

    if ((!conn->has_ident || ident_matches_aoap(&conn->ident)) && conn->funcs.insertion) {
        usbd_device_instance_t inst = conn->inst;
        pthread_mutex_lock(&conn->mu);
        conn->inserted = 1;
        pthread_mutex_unlock(&conn->mu);
        conn->funcs.insertion(conn, &inst);
    }

    /* Wait until the TCP bridge closes or usbd_disconnect stops us. */
    int unread_peeked = 0;
    for (;;) {
        struct pollfd pfds[2];
        int nfds = 1;
        int dead, stop, in_open;

        pthread_mutex_lock(&conn->mu);
        dead = conn->dead;
        stop = conn->stop;
        in_open = conn->in_pipe_open;
        pthread_mutex_unlock(&conn->mu);

        if (stop) break;
        if (dead) break;
        if (in_open) unread_peeked = 0;

        pfds[0].fd = conn->wake_fd[0];
        pfds[0].events = POLLIN;
        pfds[0].revents = 0;
        if (!in_open) {
            pfds[1].fd = fd;
            pfds[1].events = unread_peeked ? 0 : POLLIN;
            pfds[1].revents = 0;
            nfds = 2;
        }
        (void)poll(pfds, (nfds_t)nfds, 500);
        if (pfds[0].revents & POLLIN) { wake_drain(conn->wake_fd[0]); }
        if (nfds == 2 && (pfds[1].revents & (POLLERR | POLLHUP | POLLNVAL))) {
            conn_mark_dead(conn);
            break;
        }
        if (nfds == 2 && (pfds[1].revents & POLLIN)) {
            char peek;
            ssize_t r = recv(fd, &peek, 1, MSG_PEEK | MSG_DONTWAIT);
            if (r == 0 || (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) {
                conn_mark_dead(conn);
                break;
            }
            if (r > 0) unread_peeked = 1;
        }
    }

    /* Fire removal callback once if we fired insertion and we are not tearing down. */
    {
        int fire_removal = 0;
        usbd_device_instance_t inst;
        pthread_mutex_lock(&conn->mu);
        if (conn->inserted && !conn->removed && !conn->stop && conn->funcs.removal) {
            conn->removed = 1;
            inst = conn->inst;
            fire_removal = 1;
        }
        pthread_mutex_unlock(&conn->mu);
        if (fire_removal) {
            aa_debug("wireless.usbdi tcp closed -> firing removal");
            conn->funcs.removal(conn, &inst);
        }
    }
    conn_release(conn);
    return NULL;
}

/* ---- bulk pipe worker threads (IN / OUT) -------------------------------------------- */

static int wait_socket_or_wake(int sock_fd, short events, int wake_fd, uint32_t timeout_ms, uint64_t deadline_ms) {
    struct pollfd pfds[2];
    int wait_ms = -1;

    int has_deadline = (timeout_ms != USBD_TIME_DEFAULT && timeout_ms != USBD_TIME_INFINITY);

    pfds[0].fd = wake_fd;
    pfds[0].events = POLLIN;
    pfds[0].revents = 0;
    pfds[1].fd = sock_fd;
    pfds[1].events = events;
    pfds[1].revents = 0;

    for (;;) {
        if (has_deadline) {
            uint64_t now = now_mono_ms();
            if (now >= deadline_ms) return 0; /* timed out */
            uint64_t rem = deadline_ms - now;
            wait_ms = rem > 60000u ? 60000 : (int)rem;
        }
        int rc = poll(pfds, 2, wait_ms);
        if (rc < 0 && errno == EINTR) continue;
        if (rc == 0) {
            if (has_deadline && now_mono_ms() < deadline_ms) continue;
            return 0; /* timeout */
        }
        if (rc < 0) return -2; /* poll error */
        if (pfds[0].revents & POLLIN) {
            wake_drain(wake_fd);
            return -1; /* woken by abort/close */
        }
        if (pfds[1].revents & (POLLERR | POLLHUP | POLLNVAL)) {
            /* For POLLIN, still let recv() read buffered bytes before seeing EOF. */
            if ((events & POLLIN) && (pfds[1].revents & POLLIN)) return 1;
            return -2;
        }
        if (pfds[1].revents & events) return 1;
        return -2;
    }
}

static void *pipe_worker_thread(void *arg) {
    struct usbd_pipe *pipe = (struct usbd_pipe *)arg;
    struct usbd_connection *conn = pipe->conn;
    int is_in = (pipe->ep_addr & USB_ENDPOINT_IN) != 0;
    int self_closed = 0;
    {
        sigset_t pipe_sig;
        sigemptyset(&pipe_sig);
        sigaddset(&pipe_sig, SIGPIPE);
        (void)pthread_sigmask(SIG_BLOCK, &pipe_sig, NULL);
    }

    for (;;) {
        struct usbd_urb *urb = NULL;
        int sock_fd = -1;
        int dead = 0;

        pthread_mutex_lock(&pipe->mu);
        while (!pipe->head && !pipe->closed) {
            if (pipe->aborted) {
                pipe->aborted = 0;
                pthread_cond_broadcast(&pipe->cv);
            }
            pthread_cond_wait(&pipe->cv, &pipe->mu);
        }
        if (pipe->head) {
            urb = pipe->head;
            pipe->head = urb->next;
            if (!pipe->head) pipe->tail = NULL;
            urb->next = NULL;
            pipe->inflight = 1;
        } else if (pipe->closed) {
            self_closed = pipe->self_closed;
            pthread_mutex_unlock(&pipe->mu);
            break;
        }
        if (pipe->aborted || pipe->closed) {
            pthread_mutex_unlock(&pipe->mu);
            complete_urb(urb, pipe, USBD_STATUS_ABORTED, 0);
            pthread_mutex_lock(&pipe->mu);
            pipe->inflight = 0;
            if (!pipe->head) {
                if (pipe->aborted && !pipe->closed) pipe->aborted = 0;
                pthread_cond_broadcast(&pipe->cv);
            }
            pthread_mutex_unlock(&pipe->mu);
            continue;
        }
        pthread_mutex_unlock(&pipe->mu);

        pthread_mutex_lock(&conn->mu);
        sock_fd = conn->sock_fd;
        dead = conn->dead;
        pthread_mutex_unlock(&conn->mu);

        if (dead || sock_fd < 0) {
            complete_urb(urb, pipe, USBD_STATUS_CMP_ERR | USBD_STATUS_DEV_NOANSWER, 0);
        } else if (is_in) {
            uint32_t status = USBD_STATUS_CMP;
            uint32_t actual = 0;
            uint64_t deadline = (urb->timeout_ms != USBD_TIME_DEFAULT && urb->timeout_ms != USBD_TIME_INFINITY)
                                    ? (now_mono_ms() + urb->timeout_ms)
                                    : 0;
            if (urb->len > 0 && urb->buf) {
                for (;;) {
                    int w = wait_socket_or_wake(sock_fd, POLLIN, pipe->wake_fd[0], urb->timeout_ms, deadline);
                    if (w == -1) {
                        int ab, cdead;
                        pthread_mutex_lock(&pipe->mu);
                        ab = pipe->aborted || pipe->closed;
                        pthread_mutex_unlock(&pipe->mu);
                        if (ab) {
                            status = USBD_STATUS_ABORTED;
                            break;
                        }
                        pthread_mutex_lock(&conn->mu);
                        cdead = conn->dead;
                        pthread_mutex_unlock(&conn->mu);
                        if (cdead) {
                            status = USBD_STATUS_CMP_ERR | USBD_STATUS_DEV_NOANSWER;
                            break;
                        }
                        continue;
                    }
                    if (w == 0) {
                        status = USBD_STATUS_TIMEOUT;
                        break;
                    }
                    if (w < 0) {
                        conn_mark_dead(conn);
                        status = USBD_STATUS_CMP_ERR | USBD_STATUS_DEV_NOANSWER;
                        break;
                    }
                    ssize_t r = recv(sock_fd, urb->buf, urb->len, 0);
                    if (r > 0) {
                        actual = (uint32_t)r;
                        status = USBD_STATUS_CMP;
                        break;
                    }
                    if (r < 0 && errno == EINTR) continue;
                    if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) continue;
                    conn_mark_dead(conn);
                    status = USBD_STATUS_CMP_ERR | USBD_STATUS_DEV_NOANSWER;
                    break;
                }
            }
            complete_urb(urb, pipe, status, actual);
        } else {
            /* Bulk OUT: write all urb->len bytes over TCP. */
            uint32_t status = USBD_STATUS_CMP;
            uint32_t sent = 0;
            uint64_t deadline = (urb->timeout_ms != USBD_TIME_DEFAULT && urb->timeout_ms != USBD_TIME_INFINITY)
                                    ? (now_mono_ms() + urb->timeout_ms)
                                    : 0;
            int send_flags = AA_WIRELESS_SEND_FLAGS;
            while (sent < urb->len && urb->buf) {
                int w = wait_socket_or_wake(sock_fd, POLLOUT, pipe->wake_fd[0], urb->timeout_ms, deadline);
                if (w == -1) {
                    int ab, cdead;
                    pthread_mutex_lock(&pipe->mu);
                    ab = pipe->aborted || pipe->closed;
                    pthread_mutex_unlock(&pipe->mu);
                    if (ab) {
                        status = USBD_STATUS_ABORTED;
                        break;
                    }
                    pthread_mutex_lock(&conn->mu);
                    cdead = conn->dead;
                    pthread_mutex_unlock(&conn->mu);
                    if (cdead) {
                        status = USBD_STATUS_CMP_ERR | USBD_STATUS_DEV_NOANSWER;
                        break;
                    }
                    continue;
                }
                if (w == 0) {
                    status = USBD_STATUS_TIMEOUT;
                    break;
                }
                if (w < 0) {
                    conn_mark_dead(conn);
                    status = USBD_STATUS_CMP_ERR | USBD_STATUS_DEV_NOANSWER;
                    break;
                }
                ssize_t n = send(sock_fd, (const char *)urb->buf + sent, urb->len - sent, send_flags);
                if (n > 0) {
                    sent += (uint32_t)n;
                    continue;
                }
                if (n < 0 && errno == EINTR) continue;
                if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) continue;
                conn_mark_dead(conn);
                status = USBD_STATUS_CMP_ERR | USBD_STATUS_DEV_NOANSWER;
                break;
            }
            if ((status == USBD_STATUS_ABORTED || status == USBD_STATUS_TIMEOUT) && sent > 0 && sent < urb->len) {
                /* A partial Bulk OUT leaves an incomplete AAP/TLS frame on the TCP stream. */
                conn_mark_dead(conn);
            }
            complete_urb(urb, pipe, status, sent);
        }

        pthread_mutex_lock(&pipe->mu);
        pipe->inflight = 0;
        if (!pipe->head) {
            if (pipe->aborted && !pipe->closed) pipe->aborted = 0;
            pthread_cond_broadcast(&pipe->cv);
        }
        pthread_mutex_unlock(&pipe->mu);
    }

    if (self_closed) { pipe_destroy(pipe); }
    return NULL;
}

/* ---- 19 interposed USBDI functions -------------------------------------------------- */

EXPORT int usbd_connect(usbd_connect_parm_t *parm, struct usbd_connection **connection) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(usbd_connect_parm_t *, struct usbd_connection **);
        fn_t real_fn = (fn_t)next_sym("usbd_connect");
        return real_fn ? real_fn(parm, connection) : ENODEV;
    }
    if (!parm || !connection) return EINVAL;

    struct usbd_connection *conn = (struct usbd_connection *)calloc(1, sizeof(*conn));
    if (!conn) return ENOMEM;

    conn->sock_fd = -1;
    conn->port = wireless_port();
    if (parm->funcs) conn->funcs = *parm->funcs;
    if (parm->ident) {
        conn->has_ident = 1;
        conn->ident = *parm->ident;
    }
    conn->inst.path = 0;
    conn->inst.devno = 1;
    conn->inst.generation = 1;
    conn->inst.ident.vendor = AA_AOAP_VID;
    conn->inst.ident.device = AA_AOAP_PID;
    conn->inst.ident.dclass = 0xFFu;
    conn->inst.ident.subclass = 0xFFu;
    conn->inst.ident.protocol = 0x00u;
    conn->inst.config = 1;
    conn->inst.iface = 0;
    conn->inst.alternate = 0;

    if (make_wake_pipe(conn->wake_fd) != 0) {
        free(conn);
        return EMFILE;
    }
    pthread_mutex_init(&conn->mu, NULL);
    pthread_cond_init(&conn->cv, NULL);
    conn->refcount = 2; /* caller handle + conn_monitor_thread */

    pthread_mutex_lock(&conn->mu);
    if (pthread_create(&conn->thread, NULL, conn_monitor_thread, conn) != 0) {
        pthread_mutex_unlock(&conn->mu);
        pthread_cond_destroy(&conn->cv);
        pthread_mutex_destroy(&conn->mu);
        close_wake_pipe(conn->wake_fd);
        free(conn);
        return EAGAIN;
    }
    conn->has_thread = 1;
    pthread_mutex_unlock(&conn->mu);
    *connection = conn;
    return EOK;
}

EXPORT int usbd_disconnect(struct usbd_connection *connection) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_connection *);
        fn_t real_fn = (fn_t)next_sym("usbd_disconnect");
        return real_fn ? real_fn(connection) : ENODEV;
    }
    if (!connection) return EINVAL;

    int join_thread = 0;
    pthread_t tid;
    pthread_mutex_lock(&connection->mu);
    connection->stop = 1;
    connection->dead = 1;
    if (connection->sock_fd >= 0) { shutdown(connection->sock_fd, SHUT_RDWR); }
    pthread_cond_broadcast(&connection->cv);
    wake_write(connection->wake_fd[1]);
    conn_wake_pipes_locked(connection);
    if (connection->has_thread) {
        tid = connection->thread;
        connection->has_thread = 0;
        if (pthread_equal(pthread_self(), tid)) {
            (void)pthread_detach(tid);
        } else {
            join_thread = 1;
        }
    }
    pthread_mutex_unlock(&connection->mu);

    if (join_thread) { pthread_join(tid, NULL); }
    conn_release(connection);
    return EOK;
}

EXPORT int usbd_topology_ext(struct usbd_connection *connection, uint8_t busno, usbd_bus_topology_t *tp) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_connection *, uint8_t, usbd_bus_topology_t *);
        fn_t real_fn = (fn_t)next_sym("usbd_topology_ext");
        return real_fn ? real_fn(connection, busno, tp) : ENODEV;
    }
    if (!connection || !tp) return EINVAL;

    memset(tp, 0, sizeof(*tp));
    for (int i = 0; i < 64; i++) { tp->ports[i].upstream_devno = 0xFFu; }
    if (busno == 0) {
        tp->ports[0].upstream_devno = 0;
        tp->ports[0].upstream_port = 0;
        tp->ports[0].upstream_port_speed = 2; /* High-Speed */
        tp->ports[0].upstream_hc = 0;
        tp->ports[1].upstream_devno = 0;
        tp->ports[1].upstream_port = 1;
        tp->ports[1].upstream_port_speed = 2;
        tp->ports[1].upstream_hc = 0;
    }
    return EOK;
}

EXPORT int usbd_attach(struct usbd_connection *connection, usbd_device_instance_t *instance, size_t extra,
                       struct usbd_device **device) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_connection *, usbd_device_instance_t *, size_t, struct usbd_device **);
        fn_t real_fn = (fn_t)next_sym("usbd_attach");
        return real_fn ? real_fn(connection, instance, extra, device) : ENODEV;
    }
    if (!connection || !instance || !device) return EINVAL;

    struct usbd_device *dev = (struct usbd_device *)calloc(1, sizeof(*dev) + extra);
    if (!dev) return ENOMEM;

    dev->conn = conn_retain(connection);
    dev->inst = *instance;

    dev->desc_dev.device.bLength = 18;
    dev->desc_dev.device.bDescriptorType = USB_DESC_DEVICE;
    dev->desc_dev.device.bcdUSB = 0x0200;
    dev->desc_dev.device.bDeviceClass = 0xFF;
    dev->desc_dev.device.bDeviceSubClass = 0xFF;
    dev->desc_dev.device.bDeviceProtocol = 0x00;
    dev->desc_dev.device.bMaxPacketSize0 = 64;
    dev->desc_dev.device.idVendor = (uint16_t)AA_AOAP_VID;
    dev->desc_dev.device.idProduct = (uint16_t)AA_AOAP_PID;
    dev->desc_dev.device.bcdDevice = 0x0200;
    dev->desc_dev.device.iManufacturer = 1;
    dev->desc_dev.device.iProduct = 2;
    dev->desc_dev.device.iSerialNumber = 3;
    dev->desc_dev.device.bNumConfigurations = 1;

    dev->desc_cfg.configuration.bLength = 9;
    dev->desc_cfg.configuration.bDescriptorType = USB_DESC_CONFIGURATION;
    dev->desc_cfg.configuration.wTotalLength = 32;
    dev->desc_cfg.configuration.bNumInterfaces = 1;
    dev->desc_cfg.configuration.bConfigurationValue = 1;
    dev->desc_cfg.configuration.iConfiguration = 0;
    dev->desc_cfg.configuration.bmAttributes = 0xC0;
    dev->desc_cfg.configuration.MaxPower = 250;

    dev->desc_ifc.interface.bLength = 9;
    dev->desc_ifc.interface.bDescriptorType = USB_DESC_INTERFACE;
    dev->desc_ifc.interface.bInterfaceNumber = 0;
    dev->desc_ifc.interface.bAlternateSetting = 0;
    dev->desc_ifc.interface.bNumEndpoints = 2;
    dev->desc_ifc.interface.bInterfaceClass = 0xFF;
    dev->desc_ifc.interface.bInterfaceSubClass = 0xFF;
    dev->desc_ifc.interface.bInterfaceProtocol = 0x00;
    dev->desc_ifc.interface.iInterface = 0;

    dev->desc_ep_in.endpoint.bLength = 7;
    dev->desc_ep_in.endpoint.bDescriptorType = USB_DESC_ENDPOINT;
    dev->desc_ep_in.endpoint.bEndpointAddress = (uint8_t)AA_EP_IN;
    dev->desc_ep_in.endpoint.bmAttributes = USB_ATTRIB_BULK;
    dev->desc_ep_in.endpoint.wMaxPacketSize = 512;
    dev->desc_ep_in.endpoint.bInterval = 0;

    dev->desc_ep_out.endpoint.bLength = 7;
    dev->desc_ep_out.endpoint.bDescriptorType = USB_DESC_ENDPOINT;
    dev->desc_ep_out.endpoint.bEndpointAddress = (uint8_t)AA_EP_OUT;
    dev->desc_ep_out.endpoint.bmAttributes = USB_ATTRIB_BULK;
    dev->desc_ep_out.endpoint.wMaxPacketSize = 512;
    dev->desc_ep_out.endpoint.bInterval = 0;

    dev->node_dev.kind = 1;
    dev->node_cfg.kind = 2;
    dev->node_ifc.kind = 3;
    dev->node_ep_in.kind = 4;
    dev->node_ep_out.kind = 5;

    *device = dev;
    return EOK;
}

EXPORT int usbd_detach(struct usbd_device *device) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_device *);
        fn_t real_fn = (fn_t)next_sym("usbd_detach");
        return real_fn ? real_fn(device) : ENODEV;
    }
    if (!device) return EINVAL;
    conn_release(device->conn);
    device->conn = NULL;
    free(device);
    return EOK;
}

EXPORT usbd_descriptors_t *usbd_parse_descriptors(struct usbd_device *device, struct usbd_desc_node *root, uint8_t type,
                                                  int index, struct usbd_desc_node **node) {
    if (!wireless_mode_enabled()) {
        typedef usbd_descriptors_t *(*fn_t)(struct usbd_device *, struct usbd_desc_node *, uint8_t, int,
                                            struct usbd_desc_node **);
        fn_t real_fn = (fn_t)next_sym("usbd_parse_descriptors");
        return real_fn ? real_fn(device, root, type, index, node) : NULL;
    }
    if (!device || index < 0) return NULL;

    if (type == USB_DESC_DEVICE) {
        if (index != 0) return NULL;
        if (node) *node = &device->node_dev;
        return &device->desc_dev;
    }
    if (type == USB_DESC_CONFIGURATION) {
        if (index != 0) return NULL;
        if (node) *node = &device->node_cfg;
        return &device->desc_cfg;
    }
    if (type == USB_DESC_INTERFACE) {
        if (index != 0) return NULL;
        if (node) *node = &device->node_ifc;
        return &device->desc_ifc;
    }
    if (type == USB_DESC_ENDPOINT) {
        if (index == 0) {
            if (node) *node = &device->node_ep_in;
            return &device->desc_ep_in;
        }
        if (index == 1) {
            if (node) *node = &device->node_ep_out;
            return &device->desc_ep_out;
        }
        return NULL;
    }
    if (type == 0) {
        if (!root) {
            switch (index) {
            case 0:
                if (node) *node = &device->node_dev;
                return &device->desc_dev;
            case 1:
                if (node) *node = &device->node_cfg;
                return &device->desc_cfg;
            case 2:
                if (node) *node = &device->node_ifc;
                return &device->desc_ifc;
            case 3:
                if (node) *node = &device->node_ep_in;
                return &device->desc_ep_in;
            case 4:
                if (node) *node = &device->node_ep_out;
                return &device->desc_ep_out;
            default: return NULL;
            }
        }
        if (root->kind == 1 && index == 0) {
            if (node) *node = &device->node_cfg;
            return &device->desc_cfg;
        }
        if (root->kind == 2 && index == 0) {
            if (node) *node = &device->node_ifc;
            return &device->desc_ifc;
        }
        if (root->kind == 3) {
            if (index == 0) {
                if (node) *node = &device->node_ep_in;
                return &device->desc_ep_in;
            }
            if (index == 1) {
                if (node) *node = &device->node_ep_out;
                return &device->desc_ep_out;
            }
        }
    }
    return NULL;
}

EXPORT char *usbd_string(struct usbd_device *device, uint8_t index, int langid) {
    if (!wireless_mode_enabled()) {
        typedef char *(*fn_t)(struct usbd_device *, uint8_t, int);
        fn_t real_fn = (fn_t)next_sym("usbd_string");
        return real_fn ? real_fn(device, index, langid) : NULL;
    }
    (void)device;
    (void)langid;
    static char s_mfg[] = "Google";
    static char s_prod[] = "Android Auto Wireless";
    static char s_ser[] = "AA-WIRELESS-0001";
    static char s_empty[] = "";
    switch (index) {
    case 1: return s_mfg;
    case 2: return s_prod;
    case 3: return s_ser;
    default: return s_empty;
    }
}

EXPORT int usbd_open_pipe(struct usbd_device *device, usbd_descriptors_t *desc, struct usbd_pipe **pipe) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_device *, usbd_descriptors_t *, struct usbd_pipe **);
        fn_t real_fn = (fn_t)next_sym("usbd_open_pipe");
        return real_fn ? real_fn(device, desc, pipe) : ENODEV;
    }
    if (!device || !pipe) return EINVAL;

    struct usbd_pipe *p = (struct usbd_pipe *)calloc(1, sizeof(*p));
    if (!p) return ENOMEM;

    p->conn = conn_retain(device->conn);
    p->ep_addr = desc ? desc->endpoint.bEndpointAddress : 0x00u;
    p->wake_fd[0] = -1;
    p->wake_fd[1] = -1;
    pthread_mutex_init(&p->mu, NULL);
    pthread_cond_init(&p->cv, NULL);

    if (p->ep_addr != 0x00u) {
        if (make_wake_pipe(p->wake_fd) != 0) {
            conn_release(p->conn);
            pthread_cond_destroy(&p->cv);
            pthread_mutex_destroy(&p->mu);
            free(p);
            return EMFILE;
        }
        if (p->conn) {
            pthread_mutex_lock(&p->conn->mu);
            p->next = p->conn->pipes;
            p->conn->pipes = p;
            if ((p->ep_addr & USB_ENDPOINT_IN) != 0) {
                p->counted_in_pipe = 1;
                p->conn->in_pipe_open++;
                wake_write(p->conn->wake_fd[1]);
            }
            pthread_mutex_unlock(&p->conn->mu);
        }
        pthread_mutex_lock(&p->mu);
        if (pthread_create(&p->thread, NULL, pipe_worker_thread, p) != 0) {
            pthread_mutex_unlock(&p->mu);
            pipe_unlink_conn(p);
            conn_release(p->conn);
            close_wake_pipe(p->wake_fd);
            pthread_cond_destroy(&p->cv);
            pthread_mutex_destroy(&p->mu);
            free(p);
            return EAGAIN;
        }
        p->has_thread = 1;
        pthread_mutex_unlock(&p->mu);
    }

    *pipe = p;
    return EOK;
}

EXPORT int usbd_abort_pipe(struct usbd_pipe *pipe) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_pipe *);
        fn_t real_fn = (fn_t)next_sym("usbd_abort_pipe");
        return real_fn ? real_fn(pipe) : ENODEV;
    }
    if (!pipe) return EINVAL;

    pthread_mutex_lock(&pipe->mu);
    if (!pipe->has_thread) {
        pthread_mutex_unlock(&pipe->mu);
        return EOK;
    }
    pipe->aborted = 1;
    wake_write(pipe->wake_fd[1]);
    pthread_cond_broadcast(&pipe->cv);
    if (pthread_equal(pthread_self(), pipe->thread)) {
        /* Called from a completion callback on the worker thread: avoid self-deadlock
         * by leaving pipe->aborted set so the worker drains queued URBs once cb returns. */
        pthread_mutex_unlock(&pipe->mu);
        return EOK;
    }
    pipe->abort_waiters++;
    while (pipe->inflight || pipe->head) { pthread_cond_wait(&pipe->cv, &pipe->mu); }
    pipe->abort_waiters--;
    if (!pipe->closed) pipe->aborted = 0;
    pthread_cond_broadcast(&pipe->cv);
    pthread_mutex_unlock(&pipe->mu);
    return EOK;
}

EXPORT int usbd_reset_pipe(struct usbd_pipe *pipe) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_pipe *);
        fn_t real_fn = (fn_t)next_sym("usbd_reset_pipe");
        return real_fn ? real_fn(pipe) : ENODEV;
    }
    if (!pipe) return EINVAL;
    return EOK;
}

EXPORT int usbd_close_pipe(struct usbd_pipe *pipe) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_pipe *);
        fn_t real_fn = (fn_t)next_sym("usbd_close_pipe");
        return real_fn ? real_fn(pipe) : ENODEV;
    }
    if (!pipe) return EINVAL;

    int join_thread = 0;
    int defer_free = 0;
    pthread_t tid;
    pthread_mutex_lock(&pipe->mu);
    pipe->closed = 1;
    pipe->aborted = 1;
    wake_write(pipe->wake_fd[1]);
    pthread_cond_broadcast(&pipe->cv);
    if (pipe->has_thread) {
        tid = pipe->thread;
        pipe->has_thread = 0;
        if (pthread_equal(pthread_self(), tid)) {
            pipe->self_closed = 1;
            defer_free = 1;
            (void)pthread_detach(tid);
        } else {
            join_thread = 1;
        }
    }
    pthread_mutex_unlock(&pipe->mu);

    if (defer_free) return EOK;
    if (join_thread) { pthread_join(tid, NULL); }
    pipe_destroy(pipe);
    return EOK;
}

EXPORT void *usbd_alloc(size_t size) {
    if (!wireless_mode_enabled()) {
        typedef void *(*fn_t)(size_t);
        fn_t real_fn = (fn_t)next_sym("usbd_alloc");
        return real_fn ? real_fn(size) : NULL;
    }
    return calloc(1, size ? size : 1);
}

EXPORT void usbd_free(void *ptr) {
    if (!wireless_mode_enabled()) {
        typedef void (*fn_t)(void *);
        fn_t real_fn = (fn_t)next_sym("usbd_free");
        if (real_fn) real_fn(ptr);
        return;
    }
    free(ptr);
}

EXPORT struct usbd_urb *usbd_alloc_urb(struct usbd_urb *link) {
    if (!wireless_mode_enabled()) {
        typedef struct usbd_urb *(*fn_t)(struct usbd_urb *);
        fn_t real_fn = (fn_t)next_sym("usbd_alloc_urb");
        return real_fn ? real_fn(link) : NULL;
    }
    struct usbd_urb *u = (struct usbd_urb *)calloc(1, sizeof(*u));
    if (!u) return NULL;
    u->link = link;
    pthread_mutex_init(&u->sync_mu, NULL);
    pthread_cond_init(&u->sync_cv, NULL);
    return u;
}

EXPORT struct usbd_urb *usbd_free_urb(struct usbd_urb *urb) {
    if (!wireless_mode_enabled()) {
        typedef struct usbd_urb *(*fn_t)(struct usbd_urb *);
        fn_t real_fn = (fn_t)next_sym("usbd_free_urb");
        return real_fn ? real_fn(urb) : NULL;
    }
    if (!urb) return NULL;
    struct usbd_urb *link = urb->link;
    pthread_cond_destroy(&urb->sync_cv);
    pthread_mutex_destroy(&urb->sync_mu);
    free(urb);
    return link;
}

EXPORT int usbd_setup_bulk(struct usbd_urb *urb, uint32_t flags, void *addr, uint32_t len) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_urb *, uint32_t, void *, uint32_t);
        fn_t real_fn = (fn_t)next_sym("usbd_setup_bulk");
        return real_fn ? real_fn(urb, flags, addr, len) : ENODEV;
    }
    if (!urb) return EINVAL;
    urb->is_vendor = 0;
    urb->flags = flags;
    urb->buf = addr;
    urb->len = len;
    urb->status = USBD_STATUS_INPROG;
    urb->actual_len = 0;
    return EOK;
}

EXPORT int usbd_setup_vendor(struct usbd_urb *urb, uint32_t flags, uint16_t request, uint16_t rtype, uint16_t value,
                             uint16_t index, void *addr, uint32_t len) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_urb *, uint32_t, uint16_t, uint16_t, uint16_t, uint16_t, void *, uint32_t);
        fn_t real_fn = (fn_t)next_sym("usbd_setup_vendor");
        return real_fn ? real_fn(urb, flags, request, rtype, value, index, addr, len) : ENODEV;
    }
    if (!urb) return EINVAL;
    urb->is_vendor = 1;
    urb->flags = flags;
    urb->vendor_req = request;
    urb->vendor_rtype = rtype;
    urb->vendor_value = value;
    urb->vendor_index = index;
    urb->buf = addr;
    urb->len = len;
    urb->status = USBD_STATUS_INPROG;
    urb->actual_len = 0;
    return EOK;
}

EXPORT int usbd_io(struct usbd_urb *urb, struct usbd_pipe *pipe,
                   void (*func)(struct usbd_urb *, struct usbd_pipe *, void *), void *handle, uint32_t timeout) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_urb *, struct usbd_pipe *,
                            void (*)(struct usbd_urb *, struct usbd_pipe *, void *), void *, uint32_t);
        fn_t real_fn = (fn_t)next_sym("usbd_io");
        return real_fn ? real_fn(urb, pipe, func, handle, timeout) : ENODEV;
    }
    if (!urb || !pipe) return EINVAL;

    pthread_mutex_lock(&urb->sync_mu);
    urb->callback = func;
    urb->cb_handle = handle;
    urb->timeout_ms = timeout;
    urb->status = USBD_STATUS_INPROG;
    urb->actual_len = 0;
    urb->done = 0;
    urb->next = NULL;
    pthread_mutex_unlock(&urb->sync_mu);

    /* Control pipe (AOAP vendor requests, if ever probed on an already-AOAP device). */
    if (pipe->ep_addr == 0x00u || urb->is_vendor) {
        uint32_t actual = urb->len;
        if (urb->is_vendor && urb->vendor_req == 51u && urb->buf && urb->len >= 2u) {
            unsigned char *b = (unsigned char *)urb->buf;
            b[0] = 0x02;
            b[1] = 0x00;
            actual = 2u;
        }
        complete_urb(urb, pipe, USBD_STATUS_CMP, actual);
        return EOK;
    }

    pthread_mutex_lock(&pipe->mu);
    if (pipe->closed) {
        pthread_mutex_unlock(&pipe->mu);
        return ENODEV;
    }
    if (pipe->tail) {
        pipe->tail->next = urb;
        pipe->tail = urb;
    } else {
        pipe->head = urb;
        pipe->tail = urb;
    }
    pthread_cond_signal(&pipe->cv);
    pthread_mutex_unlock(&pipe->mu);

    /* Synchronous usbd_io (func == NULL) waits until completion. */
    if (!func) {
        pthread_mutex_lock(&urb->sync_mu);
        while (!urb->done) { pthread_cond_wait(&urb->sync_cv, &urb->sync_mu); }
        uint32_t st = urb->status;
        pthread_mutex_unlock(&urb->sync_mu);
        return (st == USBD_STATUS_CMP) ? EOK : EIO;
    }
    return EOK;
}

EXPORT int usbd_urb_status(struct usbd_urb *urb, uint32_t *status, uint32_t *length) {
    if (!wireless_mode_enabled()) {
        typedef int (*fn_t)(struct usbd_urb *, uint32_t *, uint32_t *);
        fn_t real_fn = (fn_t)next_sym("usbd_urb_status");
        return real_fn ? real_fn(urb, status, length) : ENODEV;
    }
    if (!urb) return EINVAL;
    pthread_mutex_lock(&urb->sync_mu);
    if (status) *status = urb->status;
    if (length) *length = urb->actual_len;
    pthread_mutex_unlock(&urb->sync_mu);
    return EOK;
}
