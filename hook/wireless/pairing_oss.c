/* Wireless CarPlay Pair-Setup / Pair-Verify and the encrypted control transport, behind the
 * private boundary in pairing.h.
 *
 * Upstream (luka-dev/mib2q-carplay-rgi, hook/wireless/pairing_sdk.c + build_pairing.py) builds
 * this boundary from Apple's AccessorySDK PairingSession, an MFi-licensee source tree that is
 * not public.  This file implements the same protocol from its published description (HomeKit
 * pairing, as recorded in upstream docs/wireless-carplay/AIRPLAY280_PAIRING_RECIPE.md) on
 * open-source primitives (pairing_crypto.c, Monocypher).
 *
 *   Pair-Setup  M1 state 1, method 0 (PairSetup) or 1 (MFi PairSetup)
 *               M2 salt + B          SRP-6a, RFC 5054 3072-bit group, g 5, SHA-512,
 *                                    user "Pair-Setup", code "3939"
 *               M3 A + client proof  M4 server proof [+ method 1: encrypted MFi signature
 *                                    over SHA-1(HKDF(K, MFi-Pair-Setup-*)) and certificate]
 *               M5 controller identity (verified, stored)   M6 accessory identity
 *   Pair-Verify M1 X25519 key        M2 key + encrypted, signed accessory identity
 *               M3 signed controller identity (looked up in the store)   M4 done
 *   Keys        HKDF-SHA-512 over the Pair-Verify shared secret (cp_pair_derive);
 *               "Control-Salt" keys frame the HTTP/RTSP channel in 1024-byte ChaCha20-Poly1305
 *               records: u16le length (the AAD), ciphertext, 16-byte tag, u64le counter nonce.
 *
 * Authentication failures answer with a TLV Error (kTLVError_Authentication) inside the
 * response, as HomeKit does; malformed or out-of-order messages return an error status.
 * The on-disk store (identity.v1, peer-<sha512 prefix>) is byte-compatible with upstream's,
 * so a unit keeps its pairings when switching between the two builds.
 *
 * Copyright (c) 2026 Kamil Gurgul. Store layout and file handling follow upstream
 * pairing_sdk.c, Copyright (c) 2026 LuKa (@LuKa_dev). GPL-3.0-or-later.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

#include "monocypher/monocypher-ed25519.h"
#include "monocypher/monocypher.h"
#include "pairing.h"
#include "pairing_crypto.h"

#ifdef CP_PAIR_HOST_TEST
#define PAIR_LOG(...)      ((void)0)
#define kStateErr          (-6709)
#define kParamErr          (-6705)
#define kSizeErr           (-6743)
#define kNotFoundErr       (-6727)
#define kNoMemoryErr       (-6728)
#define kUnsupportedErr    (-6735)
#define kConnectionErr     (-6753)
#define kAuthenticationErr (-6754)
#else
#include "../framework/ap_status.h"
#include "../framework/logging.h"
DEFINE_LOG_MODULE(PAIRING);
#define PAIR_LOG(...) LOG_WARN(LOG_MODULE, __VA_ARGS__)
#endif

#ifndef O_NOFOLLOW
/* QNX 6.5 has no O_NOFOLLOW; lstat/fstat below verify regular file identity. */
#define O_NOFOLLOW 0
#endif
/* QNX 6.5 <sys/socket.h> defines MSG_NOSIGNAL, but io-pkt rejects it with ENOSYS
 * (matching hook/framework/bus.c and aa_hook/aa_wireless.c). */
#if defined(__QNX__) || defined(__QNXNTO__)
#define CP_PAIR_SEND_FLAGS 0
#elif defined(MSG_NOSIGNAL)
#define CP_PAIR_SEND_FLAGS MSG_NOSIGNAL
#else
#define CP_PAIR_SEND_FLAGS 0
#endif

/* ---- TLV8 ---------------------------------------------------------------------------- */

enum {
    TLV_METHOD = 0x00,
    TLV_IDENTIFIER = 0x01,
    TLV_SALT = 0x02,
    TLV_PUBLIC_KEY = 0x03,
    TLV_PROOF = 0x04,
    TLV_ENCRYPTED_DATA = 0x05,
    TLV_STATE = 0x06,
    TLV_ERROR = 0x07,
    TLV_CERTIFICATE = 0x09,
    TLV_SIGNATURE = 0x0A,
    TLV_FLAGS = 0x13,
};
enum { TLV_ERROR_UNKNOWN = 1, TLV_ERROR_AUTHENTICATION = 2 };

typedef struct {
    uint8_t *data;
    size_t length, capacity;
    int failed;
} tlv_out;

static void tlv_put(tlv_out *o, uint8_t type, const void *value, size_t length) {
    const uint8_t *p = value;
    do { /* values over 255 bytes continue in further items of the same type */
        size_t n = length > 255 ? 255 : length;
        if (o->failed) return;
        if (o->length + 2 + n > o->capacity) {
            size_t want = (o->length + 2 + n) * 2 + 64;
            uint8_t *grown = realloc(o->data, want);
            if (!grown) {
                o->failed = 1;
                return;
            }
            o->data = grown;
            o->capacity = want;
        }
        o->data[o->length++] = type;
        o->data[o->length++] = (uint8_t)n;
        if (n) memcpy(o->data + o->length, p, n);
        o->length += n;
        p += n;
        length -= n;
    } while (length);
}

static void tlv_put_byte(tlv_out *o, uint8_t type, uint8_t value) {
    tlv_put(o, type, &value, 1);
}

static void tlv_free(tlv_out *o) {
    if (o->data) cp_wipe(o->data, o->capacity);
    free(o->data);
    memset(o, 0, sizeof(*o));
}

/* Well-formed: every item fits. */
static int tlv_valid(const uint8_t *p, size_t length) {
    size_t i = 0;
    while (i < length) {
        if (length - i < 2 || length - i - 2 < p[i + 1]) return 0;
        i += 2 + p[i + 1];
    }
    return 1;
}

/* Copy the first item of `type`, joined with its continuation items (an item of exactly 255
 * bytes continues in the next item when that has the same type), into out[capacity].
 * Returns the length, -1 when absent, or -2 when too long.  The input must be tlv_valid(). */
static long tlv_get(const uint8_t *p, size_t length, uint8_t type, uint8_t *out, size_t capacity) {
    size_t i = 0, got = 0;
    int found = 0;
    while (i < length) {
        uint8_t t = p[i], n = p[i + 1];
        if (t == type) {
            if (got + n > capacity) return -2;
            memcpy(out + got, p + i + 2, n);
            got += n;
            found = 1;
            if (n < 255) break; /* a short item ends the value */
        } else if (found) {
            break;
        }
        i += 2 + n;
    }
    return found ? (long)got : -1;
}

static int tlv_byte(const uint8_t *p, size_t length, uint8_t type, int fallback) {
    uint8_t v[8];
    long n = tlv_get(p, length, type, v, sizeof(v));
    if (n == 1) return v[0];
    return n == -1 ? fallback : -1;
}

/* ---- store (format of upstream pairing_sdk.c) ------------------------------------------ */

/* Disk format is fixed-width bytes, independent of host endianness/ABI.
 * Identity: magic[8], id_length:u16LE, ID[252], EdPK[32], EdSK[32] (the Ed25519 seed).
 * Peer: the same prefix and ID followed by EdPK[32], without a secret key. */
#define STORE_PREFIX  262
#define IDENTITY_SIZE (STORE_PREFIX + 64)
#define PEER_SIZE     (STORE_PREFIX + 32)

struct cp_pair_store {
    char directory[768];
    int lock_fd;
    char id[CP_PAIR_ID_MAX + 1];
    uint8_t pk[32], seed[32], sk[64]; /* sk = Monocypher's seed || public key */
};

static int path_for(cp_pair_store *s, const char *name, char out[1024]) {
    int n = snprintf(out, 1024, "%s/%s", s->directory, name);
    return n > 0 && n < 1024 ? 0 : EINVAL;
}

static int read_record(cp_pair_store *s, const char *name, uint8_t *data, size_t size) {
    char path[1024];
    struct stat st, opened;
    size_t offset = 0;
    int fd, err = path_for(s, name, path);
    if (err) return err;
    /* The directory is private and locked by this store owner. */
    if (lstat(path, &st) != 0) return errno;
    if (!S_ISREG(st.st_mode) || st.st_uid != geteuid() || (st.st_mode & 077) || st.st_size != (off_t)size)
        return EINVAL;
    fd = open(path, O_RDONLY | O_NOFOLLOW);
    if (fd < 0) return errno;
    if (fstat(fd, &opened) != 0 || !S_ISREG(opened.st_mode) || opened.st_dev != st.st_dev ||
        opened.st_ino != st.st_ino) {
        close(fd);
        return EINVAL;
    }
    while (offset < size) {
        ssize_t n = read(fd, data + offset, size - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            err = n < 0 ? errno : EIO;
            break;
        }
        offset += (size_t)n;
    }
    close(fd);
    return err;
}

static int write_record(cp_pair_store *s, const char *name, const uint8_t *data, size_t size) {
    char path[1024], temporary[1056];
    size_t offset = 0;
    int fd, err = path_for(s, name, path);
    if (err) return err;
    snprintf(temporary, sizeof(temporary), "%s/.write.XXXXXX", s->directory);
    fd = mkstemp(temporary);
    if (fd < 0) return errno;
    if (fchmod(fd, 0600) != 0) err = errno;
    while (!err && offset < size) {
        ssize_t n = write(fd, data + offset, size - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            err = n < 0 ? errno : EIO;
            break;
        }
        offset += (size_t)n;
    }
    if (!err && fsync(fd) != 0) err = errno;
    if (close(fd) != 0 && !err) err = errno;
    if (!err && rename(temporary, path) != 0) err = errno;
    if (err) unlink(temporary);
    return err;
}

static int unpack(const uint8_t *record, const char magic[8], const void *id, size_t id_len) {
    size_t n = (size_t)record[8] | ((size_t)record[9] << 8);
    if (memcmp(record, magic, 8) || !n || n > CP_PAIR_ID_MAX) return EINVAL;
    if (id && (id_len != n || memcmp(record + 10, id, n))) return EINVAL;
    return 0;
}

static void pack(uint8_t *record, size_t size, const char magic[8], const void *id, size_t n) {
    memset(record, 0, size);
    memcpy(record, magic, 8);
    record[8] = (uint8_t)n;
    record[9] = (uint8_t)(n >> 8);
    memcpy(record + 10, id, n);
}

static void derive_signing_key(cp_pair_store *s) {
    uint8_t seed[32], pk[32];
    memcpy(seed, s->seed, 32); /* crypto_ed25519_key_pair wipes its seed */
    crypto_ed25519_key_pair(s->sk, pk, seed);
    cp_wipe(seed, sizeof(seed));
}

void cp_pair_store_close(cp_pair_store *s) {
    if (!s) return;
    if (s->lock_fd >= 0) close(s->lock_fd);
    cp_wipe(s, sizeof(*s));
    free(s);
}

int cp_pair_store_open(const char *directory, cp_pair_store **out) {
    cp_pair_store *s;
    char path[1024];
    uint8_t record[IDENTITY_SIZE], uuid[16];
    struct stat st, opened;
    struct flock lock;
    int err;
    if (!directory || !out || directory[0] != '/' || strlen(directory) >= 768) return EINVAL;
    *out = NULL;
    s = calloc(1, sizeof(*s));
    if (!s) return ENOMEM;
    s->lock_fd = -1;
    strcpy(s->directory, directory);
    if (mkdir(directory, 0700) != 0 && errno != EEXIST) {
        err = errno;
        goto fail;
    }
    if (lstat(directory, &st) != 0) {
        err = errno;
        goto fail;
    }
    if (!S_ISDIR(st.st_mode) || st.st_uid != geteuid() || (st.st_mode & 077)) {
        err = EACCES;
        goto fail;
    }
    path_for(s, ".owner", path);
    s->lock_fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW, 0600);
    if (s->lock_fd < 0) {
        err = errno;
        goto fail;
    }
    if (lstat(path, &st) || fstat(s->lock_fd, &opened) || !S_ISREG(st.st_mode) || st.st_uid != geteuid() ||
        (st.st_mode & 077) || st.st_dev != opened.st_dev || st.st_ino != opened.st_ino) {
        err = EACCES;
        goto fail;
    }
    if (fcntl(s->lock_fd, F_SETFD, FD_CLOEXEC) != 0) {
        err = errno;
        goto fail;
    }
    memset(&lock, 0, sizeof(lock));
    lock.l_type = F_WRLCK;
    lock.l_whence = SEEK_SET;
    if (fcntl(s->lock_fd, F_SETLK, &lock) != 0) {
        err = errno;
        goto fail;
    }
    err = read_record(s, "identity.v1", record, sizeof(record));
    if (!err && !unpack(record, "CPIDENT1", NULL, 0)) {
        uint8_t pk[32];
        memcpy(s->seed, record + STORE_PREFIX + 32, 32);
        derive_signing_key(s);
        memcpy(pk, s->sk + 32, 32);
        if (memcmp(pk, record + STORE_PREFIX, 32)) {
            /* Not an Ed25519 seed/public pair this file can sign with: start a new
             * identity. Phones paired with the old one pair again once. */
            PAIR_LOG("pairing identity unusable; creating a new one (phones pair again)");
            err = ENOENT;
        }
    }
    if (err == ENOENT) {
        uint8_t seed[32];
        err = cp_random(uuid, sizeof(uuid));
        if (!err) err = cp_random(s->seed, sizeof(s->seed));
        if (err) goto fail;
        uuid[6] = (uuid[6] & 15) | 64;
        uuid[8] = (uuid[8] & 63) | 128;
        snprintf(s->id, sizeof(s->id), "%02X%02X%02X%02X-%02X%02X-%02X%02X-%02X%02X-%02X%02X%02X%02X%02X%02X", uuid[0],
                 uuid[1], uuid[2], uuid[3], uuid[4], uuid[5], uuid[6], uuid[7], uuid[8], uuid[9], uuid[10], uuid[11],
                 uuid[12], uuid[13], uuid[14], uuid[15]);
        memcpy(seed, s->seed, 32);
        crypto_ed25519_key_pair(s->sk, s->pk, seed);
        pack(record, sizeof(record), "CPIDENT1", s->id, strlen(s->id));
        memcpy(record + STORE_PREFIX, s->pk, 32);
        memcpy(record + STORE_PREFIX + 32, s->seed, 32);
        err = write_record(s, "identity.v1", record, sizeof(record));
    } else if (!err) {
        err = unpack(record, "CPIDENT1", NULL, 0);
        if (!err) {
            size_t n = record[8] | ((size_t)record[9] << 8);
            memcpy(s->id, record + 10, n);
            if (memchr(s->id, 0, n)) {
                err = EINVAL;
                goto fail;
            }
            memcpy(s->pk, record + STORE_PREFIX, 32); /* seed and sk were set above */
        }
    }
    if (err) goto fail;
    cp_wipe(record, sizeof(record));
    *out = s;
    return 0;
fail:
    cp_wipe(record, sizeof(record));
    cp_pair_store_close(s);
    return err;
}

int cp_pair_identity(cp_pair_store *s, char id[CP_PAIR_ID_MAX + 1], uint8_t pk[32]) {
    if (!s) return EINVAL;
    if (id) strcpy(id, s->id);
    if (pk) memcpy(pk, s->pk, 32);
    return 0;
}

static int peer_name(const void *id, size_t n, char name[72]) {
    uint8_t digest[64];
    size_t i;
    if (!id || !n || n > CP_PAIR_ID_MAX) return kSizeErr;
    cp_sha512(id, n, digest);
    memcpy(name, "peer-", 5);
    /* QNX4 allows 48-byte names. 160 digest bits + prefix fit in 45 bytes;
     * the full identifier is checked inside the record as well. */
    for (i = 0; i < 20; ++i) snprintf(name + 5 + i * 2, 3, "%02x", digest[i]);
    return 0;
}

static int find_peer(cp_pair_store *s, const void *id, size_t n, uint8_t pk[32]) {
    char name[72];
    uint8_t record[PEER_SIZE];
    int err = peer_name(id, n, name);
    if (!err) err = read_record(s, name, record, sizeof(record));
    if (!err) err = unpack(record, "CPPEERS1", id, n);
    if (!err) memcpy(pk, record + STORE_PREFIX, 32);
    return err == ENOENT ? kNotFoundErr : err;
}

static int save_peer(cp_pair_store *s, const void *id, size_t n, const uint8_t pk[32]) {
    char name[72];
    uint8_t record[PEER_SIZE];
    int err = peer_name(id, n, name);
    if (err) return err;
    pack(record, sizeof(record), "CPPEERS1", id, n);
    memcpy(record + STORE_PREFIX, pk, 32);
    return write_record(s, name, record, sizeof(record));
}

/* ---- MFi signer: the stock libairplay's coprocessor access, never a dummy ---------------- */

static int mfi_proof(const uint8_t K[64], uint8_t **signature, size_t *signature_length, uint8_t **certificate,
                     size_t *certificate_length) {
    typedef int (*sign_fn)(const void *, size_t, uint8_t **, size_t *);
    typedef int (*cert_fn)(uint8_t **, size_t *);
    /* Both acquire and release the QNX I2C bus lock inside stock code. */
    sign_fn sign = (sign_fn)dlsym(RTLD_NEXT, "APSMFiPlatform_CreateSignature");
    cert_fn copy = (cert_fn)dlsym(RTLD_NEXT, "APSMFiPlatform_CopyCertificate");
    if (!sign) sign = (sign_fn)dlsym(RTLD_DEFAULT, "APSMFiPlatform_CreateSignature");
    if (!copy) copy = (cert_fn)dlsym(RTLD_DEFAULT, "APSMFiPlatform_CopyCertificate");
    uint8_t challenge[32], digest[20];
    int err;
    *signature = *certificate = NULL;
    *signature_length = *certificate_length = 0;
    if (!sign || !copy) return kUnsupportedErr;
    cp_hkdf_sha512(K, 64, "MFi-Pair-Setup-Salt", "MFi-Pair-Setup-Info", challenge, sizeof(challenge));
    cp_sha1(challenge, sizeof(challenge), digest);
    err = sign(digest, sizeof(digest), signature, signature_length);
    cp_wipe(challenge, sizeof(challenge));
    cp_wipe(digest, sizeof(digest));
    if (!err) err = copy(certificate, certificate_length);
    if (!err && (!*signature || !*signature_length || !*certificate || !*certificate_length)) err = kStateErr;
    if (err) {
        free(*signature);
        free(*certificate);
        *signature = *certificate = NULL;
    }
    return err;
}

/* ---- sessions ------------------------------------------------------------------------- */

#define RECORD_MAX 1024 /* plaintext bytes per encrypted record */

typedef struct {
    int fd;
    uint8_t read_key[32], write_key[32];
    uint64_t read_count, write_count;
    uint8_t in[2 + RECORD_MAX + 16];
    size_t in_length;
    uint8_t plain[RECORD_MAX];
    size_t plain_offset, plain_length;
    uint8_t out[2 + RECORD_MAX + 16];
    size_t out_offset, out_length;
} transport_t;

struct cp_pair_connection {
    cp_pair_store *store;
    /* Pair-Setup */
    int setup_state, setup_method; /* next client state expected: 1, 3 or 5 */
    uint8_t salt[16], b[32], v[CP_SRP_BYTES], B[CP_SRP_BYTES], K[64], setup_key[32];
    /* Pair-Verify */
    int verify_state;
    uint8_t verify_secret[32], verify_public[32], peer_public[32], shared[32], verify_key[32];
    int verify_done, encrypted, failed;
    transport_t transport;
};

static const char srp_user[] = "Pair-Setup";
static const char srp_code[] = "3939";

static void reset_setup(cp_pair_connection *c) {
    cp_wipe(c->salt, sizeof(c->salt));
    cp_wipe(c->b, sizeof(c->b));
    cp_wipe(c->v, sizeof(c->v));
    cp_wipe(c->B, sizeof(c->B));
    cp_wipe(c->K, sizeof(c->K));
    cp_wipe(c->setup_key, sizeof(c->setup_key));
    c->setup_state = 1;
    c->setup_method = 0;
}

static void reset_verify(cp_pair_connection *c) {
    cp_wipe(c->verify_secret, sizeof(c->verify_secret));
    cp_wipe(c->verify_public, sizeof(c->verify_public));
    cp_wipe(c->peer_public, sizeof(c->peer_public));
    cp_wipe(c->shared, sizeof(c->shared));
    cp_wipe(c->verify_key, sizeof(c->verify_key));
    c->verify_state = 1;
}

int cp_pair_connection_create(cp_pair_store *store, cp_pair_connection **out) {
    if (!store || !out) return EINVAL;
    *out = calloc(1, sizeof(**out));
    if (!*out) return ENOMEM;
    (*out)->store = store;
    (*out)->setup_state = 1;
    (*out)->verify_state = 1;
    (*out)->transport.fd = -1;
    return 0;
}

void cp_pair_connection_free(cp_pair_connection *c) {
    if (!c) return;
    cp_wipe(c, sizeof(*c));
    free(c);
}

static int error_reply(tlv_out *o, int state) {
    tlv_put_byte(o, TLV_STATE, (uint8_t)state);
    tlv_put_byte(o, TLV_ERROR, TLV_ERROR_AUTHENTICATION);
    return o->failed ? kNoMemoryErr : 0;
}

/* Encrypt `sub` into an EncryptedData item (ciphertext || tag). */
static int put_encrypted(tlv_out *o, const uint8_t key[32], const char nonce[8], const tlv_out *sub) {
    uint8_t *box;
    if (sub->failed) return kNoMemoryErr;
    box = malloc(sub->length + 16);
    if (!box) return kNoMemoryErr;
    cp_aead_seal(key, (const uint8_t *)nonce, NULL, 0, sub->data, sub->length, box, box + sub->length);
    tlv_put(o, TLV_ENCRYPTED_DATA, box, sub->length + 16);
    free(box);
    return o->failed ? kNoMemoryErr : 0;
}

/* Decrypt the EncryptedData item of `in` into *plain (caller frees). 0, or -1 on a bad tag. */
static int get_encrypted(const uint8_t *in, size_t n, const uint8_t key[32], const char nonce[8], uint8_t **plain,
                         size_t *length) {
    uint8_t *box = malloc(n ? n : 1);
    long got;
    *plain = NULL;
    *length = 0;
    if (!box) return kNoMemoryErr;
    got = tlv_get(in, n, TLV_ENCRYPTED_DATA, box, n);
    if (got < 16) {
        free(box);
        return kParamErr;
    }
    if (cp_aead_open(key, (const uint8_t *)nonce, NULL, 0, box, (size_t)got - 16, box + got - 16, box)) {
        free(box);
        return -1;
    }
    if (!tlv_valid(box, (size_t)got - 16)) {
        cp_wipe(box, (size_t)got);
        free(box);
        return kParamErr;
    }
    *plain = box;
    *length = (size_t)got - 16;
    return 0;
}

static void sha512_concat(uint8_t out[64], const void *a, size_t an, const void *b, size_t bn, const void *c,
                          size_t cn) {
    crypto_sha512_ctx ctx;
    crypto_sha512_init(&ctx);
    crypto_sha512_update(&ctx, a, an);
    if (b) crypto_sha512_update(&ctx, b, bn);
    if (c) crypto_sha512_update(&ctx, c, cn);
    crypto_sha512_final(&ctx, out);
}

static int setup_m1(cp_pair_connection *c, const uint8_t *in, size_t n, tlv_out *o) {
    uint8_t inner[64], x[64], k[64], padded_g[CP_SRP_BYTES];
    int method = tlv_byte(in, n, TLV_METHOD, 0);
    int err;
    uint8_t flags[4] = {0};
    if (method != 0 && method != 1) return kUnsupportedErr;
    /* Transient Setup (flag 0x10) would need its keys without Pair-Verify; the receiver
     * commits only after Pair-Verify, so it goes through as an ordinary Setup. */
    if (tlv_get(in, n, TLV_FLAGS, flags, sizeof(flags)) > 0 && (flags[0] & 0x10))
        PAIR_LOG("pair-setup: transient flag ignored");
    reset_setup(c);
    c->setup_method = method;
    err = cp_random(c->salt, sizeof(c->salt));
    if (!err) err = cp_random(c->b, sizeof(c->b));
    if (err) return err;
    /* x = H(s | H(I ":" P)), v = g^x */
    sha512_concat(inner, srp_user, sizeof(srp_user) - 1, ":", 1, srp_code, sizeof(srp_code) - 1);
    sha512_concat(x, c->salt, sizeof(c->salt), inner, sizeof(inner), NULL, 0);
    cp_srp_g_pow(x, sizeof(x), c->v);
    /* k = H(N | PAD(g)), B = k v + g^b */
    memset(padded_g, 0, sizeof(padded_g));
    padded_g[CP_SRP_BYTES - 1] = 5;
    sha512_concat(k, cp_srp_modulus(), CP_SRP_BYTES, padded_g, sizeof(padded_g), NULL, 0);
    cp_srp_server_public(k, c->v, c->b, sizeof(c->b), c->B);
    cp_wipe(x, sizeof(x));
    tlv_put_byte(o, TLV_STATE, 2);
    tlv_put(o, TLV_SALT, c->salt, sizeof(c->salt));
    tlv_put(o, TLV_PUBLIC_KEY, c->B, sizeof(c->B));
    c->setup_state = 3;
    return o->failed ? kNoMemoryErr : 0;
}

static int setup_m3(cp_pair_connection *c, const uint8_t *in, size_t n, tlv_out *o) {
    uint8_t A[CP_SRP_BYTES], client_proof[64], expected[64], server_proof[64], u[64], S[CP_SRP_BYTES];
    uint8_t hn[64], hg[64], hi[64], g = 5;
    crypto_sha512_ctx ctx;
    long a_length = tlv_get(in, n, TLV_PUBLIC_KEY, A, sizeof(A));
    int i, err = 0;
    if (a_length <= 0 || tlv_get(in, n, TLV_PROOF, client_proof, sizeof(client_proof)) != 64) return kParamErr;
    if (a_length < CP_SRP_BYTES) { /* left-pad A */
        memmove(A + CP_SRP_BYTES - a_length, A, (size_t)a_length);
        memset(A, 0, CP_SRP_BYTES - (size_t)a_length);
    }
    /* u = H(PAD(A) | PAD(B)) */
    sha512_concat(u, A, sizeof(A), c->B, sizeof(c->B), NULL, 0);
    if (cp_srp_server_secret(A, c->v, u, c->b, sizeof(c->b), S)) { /* A mod N == 0 */
        reset_setup(c);
        return error_reply(o, 4);
    }
    cp_sha512(S, sizeof(S), c->K); /* K = H(PAD(S)) */
    cp_wipe(S, sizeof(S));
    /* M1 = H(H(N) xor H(g) | H(I) | s | PAD(A) | PAD(B) | K) */
    cp_sha512(cp_srp_modulus(), CP_SRP_BYTES, hn);
    cp_sha512(&g, 1, hg);
    for (i = 0; i < 64; i++) hn[i] ^= hg[i];
    cp_sha512(srp_user, sizeof(srp_user) - 1, hi);
    crypto_sha512_init(&ctx);
    crypto_sha512_update(&ctx, hn, 64);
    crypto_sha512_update(&ctx, hi, 64);
    crypto_sha512_update(&ctx, c->salt, sizeof(c->salt));
    crypto_sha512_update(&ctx, A, sizeof(A));
    crypto_sha512_update(&ctx, c->B, sizeof(c->B));
    crypto_sha512_update(&ctx, c->K, sizeof(c->K));
    crypto_sha512_final(&ctx, expected);
    if (cp_equal64(expected, client_proof)) {
        PAIR_LOG("pair-setup: wrong client proof (setup code)");
        reset_setup(c);
        return error_reply(o, 4);
    }
    /* M2 = H(PAD(A) | M1 | K) */
    sha512_concat(server_proof, A, sizeof(A), client_proof, 64, c->K, sizeof(c->K));
    cp_hkdf_sha512(c->K, sizeof(c->K), "Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", c->setup_key,
                   sizeof(c->setup_key));
    tlv_put_byte(o, TLV_STATE, 4);
    tlv_put(o, TLV_PROOF, server_proof, sizeof(server_proof));
    if (c->setup_method == 1) {
        uint8_t *signature, *certificate;
        size_t signature_length, certificate_length;
        tlv_out sub = {0};
        err = mfi_proof(c->K, &signature, &signature_length, &certificate, &certificate_length);
        if (err) {
            PAIR_LOG("pair-setup: MFi signature unavailable status=%d", err);
            reset_setup(c);
            return err;
        }
        tlv_put(&sub, TLV_SIGNATURE, signature, signature_length);
        tlv_put(&sub, TLV_CERTIFICATE, certificate, certificate_length);
        free(signature);
        free(certificate);
        err = put_encrypted(o, c->setup_key, "PS-Msg04", &sub);
        tlv_free(&sub);
        if (err) return err;
    }
    c->setup_state = 5;
    return o->failed ? kNoMemoryErr : 0;
}

static int setup_m5(cp_pair_connection *c, const uint8_t *in, size_t n, tlv_out *o, int *done) {
    uint8_t *plain = NULL, id[CP_PAIR_ID_MAX], ltpk[32], signature[64], *info;
    uint8_t device_x[32];
    size_t plain_length;
    long id_length;
    int err = get_encrypted(in, n, c->setup_key, "PS-Msg05", &plain, &plain_length);
    if (err == -1) {
        reset_setup(c);
        return error_reply(o, 6);
    }
    if (err) return err;
    id_length = tlv_get(plain, plain_length, TLV_IDENTIFIER, id, sizeof(id));
    if (id_length <= 0 || tlv_get(plain, plain_length, TLV_PUBLIC_KEY, ltpk, 32) != 32 ||
        tlv_get(plain, plain_length, TLV_SIGNATURE, signature, 64) != 64) {
        cp_wipe(plain, plain_length);
        free(plain);
        return kParamErr;
    }
    cp_wipe(plain, plain_length);
    free(plain);
    /* iOSDeviceInfo = HKDF(K, Controller-Sign) || ID || LTPK */
    info = malloc(32 + (size_t)id_length + 32);
    if (!info) return kNoMemoryErr;
    cp_hkdf_sha512(c->K, sizeof(c->K), "Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info", device_x,
                   sizeof(device_x));
    memcpy(info, device_x, 32);
    cp_wipe(device_x, sizeof(device_x));
    memcpy(info + 32, id, (size_t)id_length);
    memcpy(info + 32 + id_length, ltpk, 32);
    err = crypto_ed25519_check(signature, ltpk, info, 64 + (size_t)id_length);
    cp_wipe(info, 64 + (size_t)id_length);
    free(info);
    if (err) {
        PAIR_LOG("pair-setup: controller signature rejected");
        reset_setup(c);
        return error_reply(o, 6);
    }
    err = save_peer(c->store, id, (size_t)id_length, ltpk);
    if (err) {
        PAIR_LOG("pair-setup: cannot store the controller status=%d", err);
        reset_setup(c);
        return err;
    }
    {
        /* AccessoryInfo = HKDF(K, Accessory-Sign) || accessory ID || accessory LTPK */
        cp_pair_store *s = c->store;
        size_t own = strlen(s->id);
        uint8_t accessory_x[32], own_signature[64], *own_info = malloc(32 + own + 32);
        tlv_out sub = {0};
        if (!own_info) return kNoMemoryErr;
        cp_hkdf_sha512(c->K, sizeof(c->K), "Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info",
                       accessory_x, sizeof(accessory_x));
        memcpy(own_info, accessory_x, 32);
        cp_wipe(accessory_x, sizeof(accessory_x));
        memcpy(own_info + 32, s->id, own);
        memcpy(own_info + 32 + own, s->pk, 32);
        crypto_ed25519_sign(own_signature, s->sk, own_info, 64 + own);
        cp_wipe(own_info, 64 + own);
        free(own_info);
        tlv_put(&sub, TLV_IDENTIFIER, s->id, own);
        tlv_put(&sub, TLV_PUBLIC_KEY, s->pk, 32);
        tlv_put(&sub, TLV_SIGNATURE, own_signature, 64);
        tlv_put_byte(o, TLV_STATE, 6);
        err = put_encrypted(o, c->setup_key, "PS-Msg06", &sub);
        tlv_free(&sub);
        if (err) return err;
    }
    reset_setup(c);
    *done = 1;
    return 0;
}

static int verify_m1(cp_pair_connection *c, const uint8_t *in, size_t n, tlv_out *o) {
    cp_pair_store *s = c->store;
    size_t own = strlen(s->id);
    uint8_t *info, signature[64];
    static const uint8_t zero[32];
    tlv_out sub = {0};
    int err;
    reset_verify(c);
    if (tlv_get(in, n, TLV_PUBLIC_KEY, c->peer_public, 32) != 32) return kParamErr;
    err = cp_random(c->verify_secret, sizeof(c->verify_secret));
    if (err) return err;
    crypto_x25519_public_key(c->verify_public, c->verify_secret);
    crypto_x25519(c->shared, c->verify_secret, c->peer_public);
    if (!crypto_verify32(c->shared, zero)) return kParamErr; /* low-order point */
    /* AccessoryInfo = accessory key || accessory ID || controller key */
    info = malloc(32 + own + 32);
    if (!info) return kNoMemoryErr;
    memcpy(info, c->verify_public, 32);
    memcpy(info + 32, s->id, own);
    memcpy(info + 32 + own, c->peer_public, 32);
    crypto_ed25519_sign(signature, s->sk, info, 64 + own);
    free(info);
    cp_hkdf_sha512(c->shared, sizeof(c->shared), "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", c->verify_key,
                   sizeof(c->verify_key));
    tlv_put(&sub, TLV_IDENTIFIER, s->id, own);
    tlv_put(&sub, TLV_SIGNATURE, signature, sizeof(signature));
    tlv_put_byte(o, TLV_STATE, 2);
    tlv_put(o, TLV_PUBLIC_KEY, c->verify_public, 32);
    err = put_encrypted(o, c->verify_key, "PV-Msg02", &sub);
    tlv_free(&sub);
    if (err) return err;
    c->verify_state = 3;
    return 0;
}

static int verify_m3(cp_pair_connection *c, const uint8_t *in, size_t n, tlv_out *o, int *done) {
    uint8_t *plain = NULL, id[CP_PAIR_ID_MAX], signature[64], ltpk[32], *info;
    size_t plain_length;
    long id_length;
    int err = get_encrypted(in, n, c->verify_key, "PV-Msg03", &plain, &plain_length);
    if (err == -1) {
        reset_verify(c);
        return error_reply(o, 4);
    }
    if (err) return err;
    id_length = tlv_get(plain, plain_length, TLV_IDENTIFIER, id, sizeof(id));
    if (id_length <= 0 || tlv_get(plain, plain_length, TLV_SIGNATURE, signature, 64) != 64) {
        cp_wipe(plain, plain_length);
        free(plain);
        return kParamErr;
    }
    cp_wipe(plain, plain_length);
    free(plain);
    err = find_peer(c->store, id, (size_t)id_length, ltpk);
    if (err) {
        PAIR_LOG("pair-verify: unknown controller (%s)", err == kNotFoundErr ? "not paired" : "store");
        reset_verify(c);
        return error_reply(o, 4);
    }
    /* iOSDeviceInfo = controller key || ID || accessory key */
    info = malloc(64 + (size_t)id_length);
    if (!info) return kNoMemoryErr;
    memcpy(info, c->peer_public, 32);
    memcpy(info + 32, id, (size_t)id_length);
    memcpy(info + 32 + id_length, c->verify_public, 32);
    err = crypto_ed25519_check(signature, ltpk, info, 64 + (size_t)id_length);
    free(info);
    if (err) {
        PAIR_LOG("pair-verify: controller signature rejected");
        reset_verify(c);
        return error_reply(o, 4);
    }
    tlv_put_byte(o, TLV_STATE, 4);
    if (o->failed) return kNoMemoryErr;
    cp_wipe(c->verify_secret, sizeof(c->verify_secret));
    cp_wipe(c->verify_key, sizeof(c->verify_key));
    c->verify_state = 0;
    *done = 1;
    return 0;
}

int cp_pair_exchange(cp_pair_connection *c, int verify, const void *input, size_t n, uint8_t **output, size_t *length,
                     int *done) {
    const uint8_t *in = input;
    tlv_out o = {0};
    int state, err;
    if (!c || !input || !n || n > CP_PAIR_BODY_MAX || !output || !length || !done || c->encrypted || c->verify_done ||
        c->failed)
        return kStateErr;
    *output = NULL;
    *length = 0;
    *done = 0;
    if (!tlv_valid(in, n)) return kParamErr;
    state = tlv_byte(in, n, TLV_STATE, -1);
    if (verify) {
        if (state == 1)
            err = verify_m1(c, in, n, &o);
        else if (state == 3 && c->verify_state == 3)
            err = verify_m3(c, in, n, &o, done);
        else
            err = kStateErr;
        if (err) reset_verify(c);
        if (!err && *done) c->verify_done = 1;
    } else {
        if (state == 1)
            err = setup_m1(c, in, n, &o);
        else if (state == 3 && c->setup_state == 3)
            err = setup_m3(c, in, n, &o);
        else if (state == 5 && c->setup_state == 5)
            err = setup_m5(c, in, n, &o, done);
        else
            err = kStateErr;
        if (err) reset_setup(c);
    }
    if (err) {
        tlv_free(&o);
        return err;
    }
    *output = o.data; /* the caller frees it */
    *length = o.length;
    return 0;
}

int cp_pair_derive(cp_pair_connection *c, const char *salt, const char *info, uint8_t key[32]) {
    if (!c || !c->verify_done || c->failed || !salt || !info || !key) return kStateErr;
    cp_hkdf_sha512(c->shared, sizeof(c->shared), salt, info, key, 32);
    return 0;
}

/* ---- encrypted transport (AccessorySDK NetTransportChaCha20Poly1305 framing) ----------- */

static void transport_init(transport_t *t, int fd, const uint8_t read_key[32], const uint8_t write_key[32]) {
    memset(t, 0, sizeof(*t));
    t->fd = fd;
    memcpy(t->read_key, read_key, 32);
    memcpy(t->write_key, write_key, 32);
}

static void counter_nonce(uint8_t nonce[8], uint64_t count) {
    int i;
    for (i = 0; i < 8; i++) nonce[i] = (uint8_t)(count >> (8 * i));
}

/* Hand out decrypted bytes.  The socket is read only as far as one record needs, so the
 * caller's readiness events stay true to what is left; EOF returns kConnectionErr (matching
 * SocketReadData / pairing_sdk.c so partial HTTP bodies never spin on a closed socket). */
static int transport_read(transport_t *t, void *buffer, size_t capacity, size_t *length) {
    *length = 0;
    if (!capacity) return 0;
    for (;;) {
        size_t need, record;
        ssize_t got;
        if (t->plain_offset < t->plain_length) {
            size_t take = t->plain_length - t->plain_offset;
            if (take > capacity) take = capacity;
            memcpy(buffer, t->plain + t->plain_offset, take);
            t->plain_offset += take;
            *length = take;
            if (t->plain_offset == t->plain_length) {
                cp_wipe(t->plain, t->plain_length);
                t->plain_offset = t->plain_length = 0;
            }
            return 0;
        }
        record = t->in_length >= 2 ? (size_t)t->in[0] | (size_t)t->in[1] << 8 : 0;
        if (record > RECORD_MAX) return kSizeErr;
        need = t->in_length < 2 ? 2 : 2 + record + 16;
        if (t->in_length < need) {
            got = recv(t->fd, t->in + t->in_length, need - t->in_length, 0);
            if (got > 0) {
                t->in_length += (size_t)got;
                continue;
            }
            if (got == 0) return kConnectionErr;
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) return EWOULDBLOCK;
            return errno ? errno : kConnectionErr;
        }
        {
            uint8_t nonce[8];
            if (t->read_count == UINT64_MAX) return kStateErr;
            counter_nonce(nonce, t->read_count);
            if (cp_aead_open(t->read_key, nonce, t->in, 2, t->in + 2, record, t->in + 2 + record, t->plain))
                return kAuthenticationErr;
            t->read_count++;
            t->plain_offset = 0;
            t->plain_length = record;
            t->in_length = 0;
        }
        if (!record) continue; /* an empty record carries nothing */
    }
}

/* SocketWriteData contract: consume the iovecs (advancing *vectors / *count and the current
 * entry in place); EWOULDBLOCK keeps the rest queued for the next call. */
static int transport_writev(transport_t *t, struct iovec **vectors, int *count) {
    for (;;) {
        while (t->out_offset < t->out_length) {
            ssize_t sent = send(t->fd, t->out + t->out_offset, t->out_length - t->out_offset, CP_PAIR_SEND_FLAGS);
            if (sent > 0) {
                t->out_offset += (size_t)sent;
                continue;
            }
            if (sent < 0 && errno == EINTR) continue;
            if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return EWOULDBLOCK;
            return sent < 0 && errno ? errno : kConnectionErr;
        }
        t->out_offset = t->out_length = 0;
        while (*count > 0 && (*vectors)->iov_len == 0) {
            (*vectors)++;
            (*count)--;
        }
        if (*count <= 0) return 0;
        {
            uint8_t plain[RECORD_MAX], nonce[8];
            size_t n = 0;
            if (t->write_count == UINT64_MAX) return kStateErr;
            while (n < RECORD_MAX && *count > 0) {
                struct iovec *v = *vectors;
                size_t take = v->iov_len;
                if (!take) {
                    (*vectors)++;
                    (*count)--;
                    continue;
                }
                if (!v->iov_base) return kParamErr;
                if (take > RECORD_MAX - n) take = RECORD_MAX - n;
                memcpy(plain + n, v->iov_base, take);
                n += take;
                v->iov_base = (uint8_t *)v->iov_base + take;
                v->iov_len -= take;
                if (!v->iov_len) {
                    (*vectors)++;
                    (*count)--;
                }
            }
            t->out[0] = (uint8_t)n;
            t->out[1] = (uint8_t)(n >> 8);
            counter_nonce(nonce, t->write_count++);
            cp_aead_seal(t->write_key, nonce, t->out, 2, plain, n, t->out + 2, t->out + 2 + n);
            cp_wipe(plain, n);
            t->out_length = 2 + n + 16;
        }
    }
}

int cp_pair_commit(cp_pair_connection *c, int fd) {
    uint8_t read_key[32], write_key[32];
    int err;
    if (!c || c->encrypted || c->failed || fd < 0) return kStateErr;
    /* The controller writes with Control-Write, so that is what this side reads. */
    err = cp_pair_derive(c, "Control-Salt", "Control-Write-Encryption-Key", read_key);
    if (!err) err = cp_pair_derive(c, "Control-Salt", "Control-Read-Encryption-Key", write_key);
    if (!err) transport_init(&c->transport, fd, read_key, write_key);
    cp_wipe(read_key, sizeof(read_key));
    cp_wipe(write_key, sizeof(write_key));
    if (err)
        c->failed = 1;
    else
        c->encrypted = 1;
    return err;
}

int cp_pair_is_encrypted(const cp_pair_connection *c) {
    return c && c->encrypted;
}

int cp_pair_transport_create(int fd, const uint8_t read_key[32], const uint8_t write_key[32],
                             cp_pair_connection **out) {
    cp_pair_connection *c;
    if (fd < 0 || !read_key || !write_key || !out) return EINVAL;
    *out = NULL;
    c = calloc(1, sizeof(*c));
    if (!c) return ENOMEM;
    transport_init(&c->transport, fd, read_key, write_key);
    c->encrypted = 1;
    *out = c;
    return 0;
}

int cp_pair_read(cp_pair_connection *c, void *buffer, size_t capacity, size_t *length) {
    int err;
    if (!cp_pair_is_encrypted(c) || c->failed || !length || (capacity > 0 && !buffer)) return kStateErr;
    err = transport_read(&c->transport, buffer, capacity, length);
    if (err && err != EWOULDBLOCK && err != EAGAIN) c->failed = 1;
    return err;
}

int cp_pair_writev(cp_pair_connection *c, struct iovec **vectors, int *count) {
    int err;
    if (!cp_pair_is_encrypted(c) || c->failed || !vectors || !count || (*count > 0 && !*vectors)) return kStateErr;
    err = transport_writev(&c->transport, vectors, count);
    if (err && err != EWOULDBLOCK && err != EAGAIN) c->failed = 1;
    return err;
}

int cp_pair_open(const uint8_t key[32], const uint8_t nonce[8], const void *aad, size_t aad_len, const void *cipher,
                 size_t length, const uint8_t tag[16], void *plain) {
    return cp_aead_open(key, nonce, aad, aad_len, cipher, length, tag, plain) ? kAuthenticationErr : 0;
}

void cp_pair_seal(const uint8_t key[32], const uint8_t nonce[8], const void *aad, size_t aad_len, const void *plain,
                  size_t length, void *cipher, uint8_t tag[16]) {
    cp_aead_seal(key, nonce, aad, aad_len, plain, length, cipher, tag);
}
