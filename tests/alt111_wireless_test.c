/* Cockpit map over wireless CarPlay: the shipping AltScreen receiver (libaltscreen111_gen2.c)
 * in a wireless dio_manager generation, against stand-ins for the three libcarplay_hook.so
 * entry points (hook/wireless/altscreen_bridge.c) and the real AEAD (pairing_crypto.c).
 *
 *   - /info offers the cluster only when the hook admits stream 111; maxFPS is capped on Wi-Fi
 *   - the receiver claims the paired key once per SETUP and never falls back to the AES path
 *   - frames are ChaCha20-Poly1305 records: header as AAD, counter nonce, tag after the body;
 *     only VIDEO_FRAME consumes a nonce; a forged, replayed or skipped frame ends the stream
 *     and wipes the key
 *
 * Linux: -rdynamic so dlsym(RTLD_DEFAULT) finds the stand-ins in the executable. */
#define ALT111_TARGET_MHI2Q 1
#include "../altscreen_hook/libaltscreen111_gen2.c"
#include "../hook/wireless/pairing_crypto.h"
#include <assert.h>
#include <netinet/in.h>
#include <stddef.h>
#include <sys/time.h>

#define FAKE_SESSION ((void *)0x5e55)
#define CID          4242u

static int fake_available = 1;
static int fake_claims;
static uint8_t fake_key[32];

int carplay_wireless_alt_available(void) {
    return fake_available;
}

int carplay_wireless_alt_claim(void *session, uint64_t connection_id, uint8_t key[32]) {
    memset(key, 0, 32);
    ++fake_claims;
    /* media.c: one claim per active stream, matching session and streamConnectionID. */
    if (session != FAKE_SESSION || connection_id != CID || fake_claims > 1) return -6709; /* kStateErr */
    memcpy(key, fake_key, 32);
    return 0;
}

int carplay_wireless_alt_open(const uint8_t *key, const uint8_t *nonce, const void *aad, size_t aad_len,
                              const void *cipher, size_t length, const uint8_t *tag, void *plain) {
    return cp_aead_open(key, nonce, aad, aad_len, cipher, length, tag, plain) ? -6754 : 0;
}

static void put(const char *path, const char *value) {
    FILE *f = fopen(path, "w");
    assert(f);
    assert(fputs(value, f) >= 0);
    assert(!fclose(f));
}

/* One record as the phone sends it: header (opcode, LE length incl. tag) + body + tag. */
static void send_frame(int fd, uint8_t opcode, uint64_t nonce, int sealed, int forge) {
    uint8_t header[128], body[64 + 16], plain[64], n8[8];
    uint32_t length = sealed ? (uint32_t)sizeof(body) : (uint32_t)sizeof(plain);
    unsigned i;
    memset(header, 0, sizeof(header));
    header[0] = (uint8_t)length;
    header[1] = (uint8_t)(length >> 8);
    header[4] = opcode;
    header[8] = (uint8_t)nonce; /* sender PTS, part of the AAD */
    for (i = 0; i < sizeof(plain); ++i) plain[i] = (uint8_t)(i * 7u + nonce);
    if (sealed) {
        for (i = 0; i < 8; ++i) n8[i] = (uint8_t)(nonce >> (8 * i));
        cp_aead_seal(fake_key, n8, header, sizeof(header), plain, sizeof(plain), body, body + sizeof(plain));
        if (forge) body[3] ^= 0x40;
    } else {
        memcpy(body, plain, sizeof(plain));
    }
    assert(write(fd, header, sizeof(header)) == (ssize_t)sizeof(header));
    assert(write(fd, body, length) == (ssize_t)length);
}

static uint64_t paired_nonce(void) {
    return __atomic_load_n(&g_alt_paired.nonce, __ATOMIC_ACQUIRE);
}

static void wait_nonce(uint64_t want) {
    int i;
    for (i = 0; i < 400 && paired_nonce() != want; ++i) usleep(5000);
    assert(paired_nonce() == want);
}

static int connect_loopback(int port) {
    struct sockaddr_in sa;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    assert(fd >= 0);
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((uint16_t)port);
    sa.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    assert(!connect(fd, (struct sockaddr *)&sa, sizeof(sa)));
    return fd;
}

/* The receiver closed the connection (EOF or reset) after a bad record. */
static void expect_closed(int fd) {
    char c;
    struct timeval tv = {3, 0};
    assert(!setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)));
    errno = 0;
    assert(read(fd, &c, 1) <= 0 && errno != EAGAIN && errno != EWOULDBLOCK);
}

static void expect_key_wiped(void) {
    int i;
    unsigned zero = 0;
    for (i = 0; i < 400 && __atomic_load_n(&g_alt_paired_valid, __ATOMIC_ACQUIRE); ++i) usleep(5000);
    assert(!g_alt_paired_valid);
    for (i = 0; i < 32; ++i) zero |= g_alt_paired_key[i];
    assert(!zero);
}

static int start_wireless(void) {
    fake_claims = 0;
    return start_alt_receiver(FAKE_SESSION, CID, 0);
}

static void test_layout(void) {
    /* paired_screen_crypto.h reads the length at header[0..3] and the opcode at header[4]. */
    assert(sizeof(AirPlayScreenHeaderCompat) == 128);
    assert(offsetof(AirPlayScreenHeaderCompat, bodySize) == 0);
    assert(offsetof(AirPlayScreenHeaderCompat, opcode) == 4);
}

/* Paths the hook keeps pointers to: static, not on the stack. */
static char fps[512], wfps[512], absent[512], state[512];

static void test_advert_and_fps(const char *dir) {
    snprintf(fps, sizeof(fps), "%s/fps", dir);
    snprintf(wfps, sizeof(wfps), "%s/wireless-fps", dir);
    snprintf(absent, sizeof(absent), "%s/absent", dir);
    g_fps_override_path = absent;
    g_wireless_fps_path = absent;
    g_advertise_off_marker = absent;
    g_advertise = 1;
    g_sender_noadvertise = 0;
    g_fps = 30;

    unsetenv("CARPLAY_DIO_OWNER_MODE");
    fake_available = 0;
    assert(!alt_wireless() && advertise_enabled() && current_advertised_fps() == 30);

    setenv("CARPLAY_DIO_OWNER_MODE", "wired", 1);
    assert(!alt_wireless() && advertise_enabled());

    setenv("CARPLAY_DIO_OWNER_MODE", "wireless", 1);
    assert(alt_wireless() && !advertise_enabled()); /* hook would refuse the SETUP */
    fake_available = 1;
    assert(advertise_enabled());
    assert(current_advertised_fps() == 24);
    setenv("ALTSCREEN_WIRELESS_MAX_FPS", "30", 1);
    assert(current_advertised_fps() == 30);
    setenv("ALTSCREEN_WIRELESS_MAX_FPS", "100", 1); /* out of range: default cap */
    assert(current_advertised_fps() == 24);
    g_wireless_fps_path = wfps; /* the persistent file wins over the env */
    put(wfps, "30\n");
    assert(current_advertised_fps() == 30);
    put(wfps, "3");
    assert(current_advertised_fps() == 24);
    g_wireless_fps_path = absent;
    unsetenv("ALTSCREEN_WIRELESS_MAX_FPS");
    g_fps_override_path = fps;
    put(fps, "15");
    assert(current_advertised_fps() == 15); /* the MMI setting below the cap stands */
    put(fps, "60");
    assert(current_advertised_fps() == 24);
    unsetenv("CARPLAY_DIO_OWNER_MODE");
    assert(current_advertised_fps() == 60);
    g_fps_override_path = absent;
}

static void test_stream(void) {
    int port, fd;
    unsigned i;
    for (i = 0; i < sizeof(fake_key); ++i) fake_key[i] = (uint8_t)(0xa0 + i);
    setenv("CARPLAY_DIO_OWNER_MODE", "wireless", 1);
    fake_available = 1;
    g_alt_port = 0; /* ephemeral: the test may share the host with a real 7100 */

    port = start_wireless();
    assert(port > 0 && fake_claims == 1 && g_alt_paired_valid && !g_alt_aes_valid);
    fd = connect_loopback(port);
    send_frame(fd, K_SCREEN_VIDEO_FRAME, 0, 1, 0);
    wait_nonce(1);
    send_frame(fd, K_SCREEN_KEEPALIVE, 0, 0, 0); /* no nonce for the rest of the opcodes */
    send_frame(fd, K_SCREEN_VIDEO_CONFIG, 0, 0, 0);
    send_frame(fd, K_SCREEN_VIDEO_FRAME, 1, 1, 0);
    wait_nonce(2);
    send_frame(fd, K_SCREEN_VIDEO_FRAME, 2, 1, 1); /* forged */
    expect_closed(fd);
    close(fd);
    expect_key_wiped();

    /* The key was claimed once; the same SETUP cannot start another listener. */
    assert(start_alt_receiver(FAKE_SESSION, CID, 0) == -1 && fake_claims == 2);

    /* Replay and skip end the stream too. */
    port = start_wireless();
    assert(port > 0);
    fd = connect_loopback(port);
    send_frame(fd, K_SCREEN_VIDEO_FRAME, 0, 1, 0);
    wait_nonce(1);
    send_frame(fd, K_SCREEN_VIDEO_FRAME, 0, 1, 0); /* replay */
    expect_closed(fd);
    close(fd);
    expect_key_wiped();
    port = start_wireless();
    assert(port > 0);
    fd = connect_loopback(port);
    send_frame(fd, K_SCREEN_VIDEO_FRAME, 1, 1, 0); /* skipped frame 0 */
    expect_closed(fd);
    close(fd);
    expect_key_wiped();

    /* Hook without stream 111 (CP_WIRELESS_ALT=0): no claim, no listener. */
    fake_available = 0;
    fake_claims = 0;
    assert(start_alt_receiver(FAKE_SESSION, CID, 0) == -1 && fake_claims == 0);
    /* Wired never asks the wireless hook, and still needs the captured AES key. */
    fake_available = 1;
    unsetenv("CARPLAY_DIO_OWNER_MODE");
    assert(!g_master_valid && start_alt_receiver(FAKE_SESSION, CID, 0) == -1 && fake_claims == 0);
    stop_alt_receiver();
}

int main(int argc, char **argv) {
    assert(argc == 2);
    snprintf(state, sizeof(state), "%s/state", argv[1]);
    g_state_path = state;
    signal(SIGPIPE, SIG_IGN);
    alarm(20);
    test_layout();
    test_advert_and_fps(argv[1]);
    test_stream();
    alarm(0);
    puts("OK: wireless stream 111 offered only when admitted, Wi-Fi fps cap, one key claim, "
         "authenticated frames, forged/replayed/skipped frame closes and wipes");
    return 0;
}
