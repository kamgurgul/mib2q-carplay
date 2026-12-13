/*
 * Host unit test for aa_hook/aa_wireless.c (Wireless Android Auto USBDI-over-TCP shim).
 * Exercises all 19 interposed usbd_* functions over real loopback TCP sockets:
 *   - inactive mode (AA_WIRELESS_MODE unset) cleanly falls through without touching sockets;
 *   - active mode (AA_WIRELESS_MODE=1) connects to loopback TCP bridge, fires insertion with
 *     synthetic AOAP 0x18D1:0x2D00, reports valid topology, exposes device/config/interface/
 *     bulk endpoints 0x81/0x02 + strings, handles AOAP control vendor request 51, transfers
 *     asynchronous & synchronous Bulk OUT/IN URBs bidirectionally, honors Bulk IN timeouts,
 *     cleanly aborts in-flight URBs via usbd_abort_pipe, and fires removal on TCP peer EOF.
 *
 * SPDX-License-Identifier: GPL-3.0-or-later
 */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE
#endif
#undef NDEBUG
#include "aa_hook.h"
#include "aa_usbdi_compat.h"

#include <arpa/inet.h>
#include <assert.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

int aa_verbose = 1;
void aa_log(const char *fmt, ...) {
    (void)fmt;
}

/* ---- fake TCP bridge server --------------------------------------------------------- */

struct bridge_srv {
    int listen_fd;
    uint16_t port;
    pthread_mutex_t mu;
    pthread_cond_t cv;
    int close_client;
};

static void *bridge_thread(void *arg) {
    struct bridge_srv *s = (struct bridge_srv *)arg;
    int cfd = accept(s->listen_fd, NULL, NULL);
    assert(cfd >= 0);

    /* 1. Echo the first two messages ("HELLO_AAP_ASYNC" and "SYNC_PING") back. */
    char buf[64];
    ssize_t n = recv(cfd, buf, 15, MSG_WAITALL);
    assert(n == 15 && memcmp(buf, "HELLO_AAP_ASYNC", 15) == 0);
    assert(send(cfd, "REPLY_FROM_PHONE", 16, 0) == 16);

    n = recv(cfd, buf, 9, MSG_WAITALL);
    assert(n == 9 && memcmp(buf, "SYNC_PING", 9) == 0);

    /* Wait until test tells us to close the TCP peer (after timeout + abort tests). */
    pthread_mutex_lock(&s->mu);
    while (!s->close_client) { pthread_cond_wait(&s->cv, &s->mu); }
    pthread_mutex_unlock(&s->mu);

    close(cfd);
    return NULL;
}

/* ---- USBDI callback state ----------------------------------------------------------- */

struct cb_state {
    pthread_mutex_t mu;
    pthread_cond_t cv;
    int inserted;
    int removed;
    usbd_device_instance_t inst;
    int tx_done;
    int rx_done;
    uint32_t rx_status;
    uint32_t rx_len;
    int self_abort_done;
};

static struct cb_state g_cb;

static void on_insert(struct usbd_connection *c, usbd_device_instance_t *inst) {
    (void)c;
    pthread_mutex_lock(&g_cb.mu);
    g_cb.inst = *inst;
    g_cb.inserted++;
    pthread_cond_broadcast(&g_cb.cv);
    pthread_mutex_unlock(&g_cb.mu);
}

static void on_remove(struct usbd_connection *c, usbd_device_instance_t *inst) {
    (void)c;
    (void)inst;
    pthread_mutex_lock(&g_cb.mu);
    g_cb.removed++;
    pthread_cond_broadcast(&g_cb.cv);
    pthread_mutex_unlock(&g_cb.mu);
}

static void on_tx(struct usbd_urb *urb, struct usbd_pipe *pipe, void *h) {
    uint32_t st = 0, len = 0;
    (void)pipe;
    assert(h == (void *)0x1234);
    assert(usbd_urb_status(urb, &st, &len) == EOK);
    assert(st == USBD_STATUS_CMP && len == 15);
    pthread_mutex_lock(&g_cb.mu);
    g_cb.tx_done++;
    pthread_cond_broadcast(&g_cb.cv);
    pthread_mutex_unlock(&g_cb.mu);
}

static void on_rx(struct usbd_urb *urb, struct usbd_pipe *pipe, void *h) {
    uint32_t st = 0, len = 0;
    (void)pipe;
    (void)h;
    assert(usbd_urb_status(urb, &st, &len) == EOK);
    pthread_mutex_lock(&g_cb.mu);
    g_cb.rx_status = st;
    g_cb.rx_len = len;
    g_cb.rx_done++;
    pthread_cond_broadcast(&g_cb.cv);
    pthread_mutex_unlock(&g_cb.mu);
}

static void on_rx_self_abort(struct usbd_urb *urb, struct usbd_pipe *pipe, void *h) {
    (void)urb;
    (void)h;
    /* Must NOT self-deadlock when invoked from pipe_worker_thread. */
    assert(usbd_abort_pipe(pipe) == EOK);
    pthread_mutex_lock(&g_cb.mu);
    g_cb.self_abort_done++;
    pthread_cond_broadcast(&g_cb.cv);
    pthread_mutex_unlock(&g_cb.mu);
}

static void *silent_bridge_thread(void *arg) {
    struct bridge_srv *s = (struct bridge_srv *)arg;
    int cfd = accept(s->listen_fd, NULL, NULL);
    assert(cfd >= 0);
    /* Send 1 byte immediately before EP_IN opens (verifies no MSG_PEEK busy-spin). */
    assert(send(cfd, "X", 1, 0) == 1);
    pthread_mutex_lock(&s->mu);
    while (!s->close_client) { pthread_cond_wait(&s->cv, &s->mu); }
    pthread_mutex_unlock(&s->mu);
    close(cfd);
    return NULL;
}

static void test_teardown_and_self_abort(void) {
    struct bridge_srv srv;
    memset(&srv, 0, sizeof(srv));
    pthread_mutex_init(&srv.mu, NULL);
    pthread_cond_init(&srv.cv, NULL);
    srv.listen_fd = socket(AF_INET, SOCK_STREAM, 0);
    assert(srv.listen_fd >= 0);
    int one = 1;
    setsockopt(srv.listen_fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    sa.sin_port = 0;
    assert(bind(srv.listen_fd, (struct sockaddr *)&sa, sizeof(sa)) == 0);
    socklen_t sl = sizeof(sa);
    assert(getsockname(srv.listen_fd, (struct sockaddr *)&sa, &sl) == 0);
    srv.port = ntohs(sa.sin_port);
    assert(listen(srv.listen_fd, 2) == 0);

    pthread_t srv_tid;
    assert(pthread_create(&srv_tid, NULL, silent_bridge_thread, &srv) == 0);

    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%u", (unsigned)srv.port);
    setenv("AA_WIRELESS_MODE", "1", 1);
    setenv("AA_WIRELESS_PORT", port_str, 1);

    memset(&g_cb, 0, sizeof(g_cb));
    pthread_mutex_init(&g_cb.mu, NULL);
    pthread_cond_init(&g_cb.cv, NULL);

    usbd_funcs_t funcs = {3, on_insert, on_remove, NULL};
    usbd_connect_parm_t parm;
    memset(&parm, 0, sizeof(parm));
    parm.funcs = &funcs;
    struct usbd_connection *conn = NULL;
    assert(usbd_connect(&parm, &conn) == EOK && conn != NULL);

    pthread_mutex_lock(&g_cb.mu);
    while (!g_cb.inserted) pthread_cond_wait(&g_cb.cv, &g_cb.mu);
    pthread_mutex_unlock(&g_cb.mu);
    usleep(30000); /* Let monitor observe the 1 buffered byte while EP_IN is closed. */

    struct usbd_device *dev = NULL;
    assert(usbd_attach(conn, &g_cb.inst, 0, &dev) == EOK && dev != NULL);
    usbd_descriptors_t *d_ep_in = usbd_parse_descriptors(dev, NULL, USB_DESC_ENDPOINT, 0, NULL);
    usbd_descriptors_t *d_ep_out = usbd_parse_descriptors(dev, NULL, USB_DESC_ENDPOINT, 1, NULL);
    struct usbd_pipe *p_in = NULL, *p_out = NULL;
    assert(usbd_open_pipe(dev, d_ep_in, &p_in) == EOK);
    assert(usbd_open_pipe(dev, d_ep_out, &p_out) == EOK);

    /* 1. Self-abort from inside completion callback must not deadlock. */
    char *rx_buf = (char *)usbd_alloc(16);
    struct usbd_urb *u_rx = usbd_alloc_urb(NULL);
    struct usbd_urb *u_rx2 = usbd_alloc_urb(NULL);
    assert(rx_buf && u_rx && u_rx2);
    assert(usbd_setup_bulk(u_rx, URB_DIR_IN | URB_SHORT_XFER_OK, rx_buf, 16) == EOK);
    assert(usbd_setup_bulk(u_rx2, URB_DIR_IN | URB_SHORT_XFER_OK, rx_buf, 16) == EOK);
    assert(usbd_io(u_rx, p_in, on_rx_self_abort, NULL, 5000) == EOK);
    pthread_mutex_lock(&g_cb.mu);
    while (!g_cb.self_abort_done) pthread_cond_wait(&g_cb.cv, &g_cb.mu);
    pthread_mutex_unlock(&g_cb.mu);
    assert(rx_buf[0] == 'X');

    /* 2. Large Bulk OUT while peer never reads must stay non-blocking and abort cleanly. */
    size_t big_sz = 16u * 1024u * 1024u;
    char *big_buf = (char *)usbd_alloc(big_sz);
    struct usbd_urb *u_big = usbd_alloc_urb(NULL);
    assert(big_buf && u_big);
    assert(usbd_setup_bulk(u_big, URB_DIR_OUT, big_buf, (uint32_t)big_sz) == EOK);
    assert(usbd_io(u_big, p_out, on_rx, NULL, USBD_TIME_INFINITY) == EOK);
    usleep(30000);
    assert(usbd_abort_pipe(p_out) == EOK);

    /* 3. Out-of-order usbd_detach + usbd_disconnect while pipes/URBs are still active. */
    assert(usbd_io(u_rx2, p_in, on_rx, NULL, USBD_TIME_INFINITY) == EOK);
    assert(usbd_detach(dev) == EOK);
    assert(usbd_disconnect(conn) == EOK);
    assert(usbd_close_pipe(p_in) == EOK);
    assert(usbd_close_pipe(p_out) == EOK);

    pthread_mutex_lock(&srv.mu);
    srv.close_client = 1;
    pthread_cond_broadcast(&srv.cv);
    pthread_mutex_unlock(&srv.mu);
    pthread_join(srv_tid, NULL);
    close(srv.listen_fd);
    pthread_cond_destroy(&srv.cv);
    pthread_mutex_destroy(&srv.mu);
    pthread_cond_destroy(&g_cb.cv);
    pthread_mutex_destroy(&g_cb.mu);

    assert(usbd_free_urb(u_rx) == NULL);
    assert(usbd_free_urb(u_rx2) == NULL);
    assert(usbd_free_urb(u_big) == NULL);
    usbd_free(rx_buf);
    usbd_free(big_buf);
}

int main(void) {
    /* 1. Inactive mode (AA_WIRELESS_MODE unset) must not create virtual connections. */
    unsetenv("AA_WIRELESS_MODE");
    {
        struct usbd_connection *c = NULL;
        usbd_connect_parm_t p;
        memset(&p, 0, sizeof(p));
        assert(usbd_connect(&p, &c) == ENODEV);
        assert(c == NULL);
        assert(usbd_alloc(16) == NULL);
    }

    /* 2. Bind ephemeral loopback bridge server. */
    struct bridge_srv srv;
    memset(&srv, 0, sizeof(srv));
    pthread_mutex_init(&srv.mu, NULL);
    pthread_cond_init(&srv.cv, NULL);
    srv.listen_fd = socket(AF_INET, SOCK_STREAM, 0);
    assert(srv.listen_fd >= 0);
    int one = 1;
    setsockopt(srv.listen_fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    sa.sin_port = 0;
    assert(bind(srv.listen_fd, (struct sockaddr *)&sa, sizeof(sa)) == 0);
    socklen_t sl = sizeof(sa);
    assert(getsockname(srv.listen_fd, (struct sockaddr *)&sa, &sl) == 0);
    srv.port = ntohs(sa.sin_port);
    assert(listen(srv.listen_fd, 2) == 0);

    pthread_t srv_tid;
    assert(pthread_create(&srv_tid, NULL, bridge_thread, &srv) == 0);

    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%u", (unsigned)srv.port);
    setenv("AA_WIRELESS_MODE", "1", 1);
    setenv("AA_WIRELESS_PORT", port_str, 1);

    memset(&g_cb, 0, sizeof(g_cb));
    pthread_mutex_init(&g_cb.mu, NULL);
    pthread_cond_init(&g_cb.cv, NULL);

    usbd_device_ident_t ident = {USBD_CONNECT_WILDCARD, USBD_CONNECT_WILDCARD, USBD_CONNECT_WILDCARD,
                                 USBD_CONNECT_WILDCARD, USBD_CONNECT_WILDCARD};
    usbd_funcs_t funcs = {3, on_insert, on_remove, NULL};
    usbd_connect_parm_t parm;
    memset(&parm, 0, sizeof(parm));
    parm.ident = &ident;
    parm.funcs = &funcs;

    struct usbd_connection *conn = NULL;
    assert(usbd_connect(&parm, &conn) == EOK && conn != NULL);

    /* Wait for insertion callback. */
    pthread_mutex_lock(&g_cb.mu);
    while (!g_cb.inserted) pthread_cond_wait(&g_cb.cv, &g_cb.mu);
    pthread_mutex_unlock(&g_cb.mu);
    assert(g_cb.inserted == 1);
    assert(g_cb.inst.path == 0 && g_cb.inst.devno == 1);
    assert(g_cb.inst.ident.vendor == 0x18D1u && g_cb.inst.ident.device == 0x2D00u);

    /* Verify bus topology. */
    usbd_bus_topology_t tp;
    assert(usbd_topology_ext(conn, 0, &tp) == EOK);
    assert(tp.ports[0].upstream_devno == 0);
    assert(tp.ports[1].upstream_devno == 0 && tp.ports[1].upstream_port == 1);
    assert(tp.ports[2].upstream_devno == 0xFFu);

    /* Attach device and inspect descriptors + strings. */
    struct usbd_device *dev = NULL;
    assert(usbd_attach(conn, &g_cb.inst, 32, &dev) == EOK && dev != NULL);

    struct usbd_desc_node *n_cfg = NULL, *n_ifc = NULL;
    usbd_descriptors_t *d_dev = usbd_parse_descriptors(dev, NULL, USB_DESC_DEVICE, 0, NULL);
    assert(d_dev && d_dev->device.idVendor == 0x18D1u && d_dev->device.idProduct == 0x2D00u);
    usbd_descriptors_t *d_cfg = usbd_parse_descriptors(dev, NULL, USB_DESC_CONFIGURATION, 0, &n_cfg);
    assert(d_cfg && d_cfg->configuration.bNumInterfaces == 1 && n_cfg != NULL);
    usbd_descriptors_t *d_ifc = usbd_parse_descriptors(dev, n_cfg, 0, 0, &n_ifc);
    assert(d_ifc && d_ifc->interface.bNumEndpoints == 2 && n_ifc != NULL);
    usbd_descriptors_t *d_ep_in = usbd_parse_descriptors(dev, n_ifc, 0, 0, NULL);
    usbd_descriptors_t *d_ep_out = usbd_parse_descriptors(dev, n_ifc, 0, 1, NULL);
    assert(d_ep_in && d_ep_in->endpoint.bEndpointAddress == 0x81u);
    assert(d_ep_out && d_ep_out->endpoint.bEndpointAddress == 0x02u);
    assert(strcmp(usbd_string(dev, 1, 0x0409), "Google") == 0);
    assert(strcmp(usbd_string(dev, 2, 0x0409), "Android Auto Wireless") == 0);

    /* Open control, bulk IN, and bulk OUT pipes. */
    struct usbd_pipe *p_ctrl = NULL, *p_in = NULL, *p_out = NULL;
    assert(usbd_open_pipe(dev, NULL, &p_ctrl) == EOK);
    assert(usbd_open_pipe(dev, d_ep_in, &p_in) == EOK);
    assert(usbd_open_pipe(dev, d_ep_out, &p_out) == EOK);
    assert(usbd_reset_pipe(p_in) == EOK);

    /* AOAP Get Protocol vendor request (51) returns v2. */
    unsigned char proto[2] = {0, 0};
    struct usbd_urb *u_ctrl = usbd_alloc_urb(NULL);
    assert(u_ctrl != NULL);
    assert(usbd_setup_vendor(u_ctrl, URB_DIR_IN, 51, 0xC0, 0, 0, proto, 2) == EOK);
    assert(usbd_io(u_ctrl, p_ctrl, NULL, NULL, USBD_TIME_DEFAULT) == EOK);
    assert(proto[0] == 2 && proto[1] == 0);

    /* Async Bulk OUT + Async Bulk IN round-trip. */
    char *tx_buf = (char *)usbd_alloc(32);
    char *rx_buf = (char *)usbd_alloc(64);
    assert(tx_buf && rx_buf);
    memcpy(tx_buf, "HELLO_AAP_ASYNC", 15);

    struct usbd_urb *u_tx = usbd_alloc_urb(NULL);
    struct usbd_urb *u_rx = usbd_alloc_urb(NULL);
    assert(u_tx && u_rx);

    assert(usbd_setup_bulk(u_rx, URB_DIR_IN | URB_SHORT_XFER_OK, rx_buf, 64) == EOK);
    assert(usbd_io(u_rx, p_in, on_rx, NULL, 5000) == EOK);

    assert(usbd_setup_bulk(u_tx, URB_DIR_OUT, tx_buf, 15) == EOK);
    assert(usbd_io(u_tx, p_out, on_tx, (void *)0x1234, 5000) == EOK);

    pthread_mutex_lock(&g_cb.mu);
    while (!g_cb.tx_done || !g_cb.rx_done) pthread_cond_wait(&g_cb.cv, &g_cb.mu);
    pthread_mutex_unlock(&g_cb.mu);
    assert(g_cb.rx_status == USBD_STATUS_CMP && g_cb.rx_len == 16);
    assert(memcmp(rx_buf, "REPLY_FROM_PHONE", 16) == 0);

    /* Sync Bulk OUT (func == NULL). */
    memcpy(tx_buf, "SYNC_PING", 9);
    assert(usbd_setup_bulk(u_tx, URB_DIR_OUT, tx_buf, 9) == EOK);
    assert(usbd_io(u_tx, p_out, NULL, NULL, 5000) == EOK);

    /* Bulk IN finite timeout does not drop connection. */
    assert(usbd_setup_bulk(u_rx, URB_DIR_IN | URB_SHORT_XFER_OK, rx_buf, 64) == EOK);
    assert(usbd_io(u_rx, p_in, on_rx, NULL, 80) == EOK);
    pthread_mutex_lock(&g_cb.mu);
    while (g_cb.rx_done < 2) pthread_cond_wait(&g_cb.cv, &g_cb.mu);
    pthread_mutex_unlock(&g_cb.mu);
    assert(g_cb.rx_status == USBD_STATUS_TIMEOUT && g_cb.rx_len == 0);
    assert(g_cb.removed == 0);

    /* usbd_abort_pipe interrupts an in-flight Bulk IN URB cleanly. */
    assert(usbd_setup_bulk(u_rx, URB_DIR_IN | URB_SHORT_XFER_OK, rx_buf, 64) == EOK);
    assert(usbd_io(u_rx, p_in, on_rx, NULL, USBD_TIME_INFINITY) == EOK);
    usleep(30000);
    assert(usbd_abort_pipe(p_in) == EOK);
    pthread_mutex_lock(&g_cb.mu);
    while (g_cb.rx_done < 3) pthread_cond_wait(&g_cb.cv, &g_cb.mu);
    pthread_mutex_unlock(&g_cb.mu);
    assert(g_cb.rx_status == USBD_STATUS_ABORTED && g_cb.rx_len == 0);

    /* Peer TCP close triggers removal callback once. */
    assert(usbd_setup_bulk(u_rx, URB_DIR_IN | URB_SHORT_XFER_OK, rx_buf, 64) == EOK);
    assert(usbd_io(u_rx, p_in, on_rx, NULL, USBD_TIME_INFINITY) == EOK);
    pthread_mutex_lock(&srv.mu);
    srv.close_client = 1;
    pthread_cond_broadcast(&srv.cv);
    pthread_mutex_unlock(&srv.mu);

    pthread_mutex_lock(&g_cb.mu);
    while (!g_cb.removed) pthread_cond_wait(&g_cb.cv, &g_cb.mu);
    pthread_mutex_unlock(&g_cb.mu);
    assert(g_cb.removed == 1);

    /* Clean teardown. */
    assert(usbd_close_pipe(p_in) == EOK);
    assert(usbd_close_pipe(p_out) == EOK);
    assert(usbd_close_pipe(p_ctrl) == EOK);
    assert(usbd_free_urb(u_tx) == NULL);
    assert(usbd_free_urb(u_rx) == NULL);
    assert(usbd_free_urb(u_ctrl) == NULL);
    usbd_free(tx_buf);
    usbd_free(rx_buf);
    assert(usbd_detach(dev) == EOK);
    assert(usbd_disconnect(conn) == EOK);

    pthread_join(srv_tid, NULL);
    close(srv.listen_fd);
    pthread_cond_destroy(&srv.cv);
    pthread_mutex_destroy(&srv.mu);
    pthread_cond_destroy(&g_cb.cv);
    pthread_mutex_destroy(&g_cb.mu);

    test_teardown_and_self_abort();

    puts("aa_wireless_test: PASS");
    return 0;
}
