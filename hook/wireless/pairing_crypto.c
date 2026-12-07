/* Cryptographic primitives behind pairing_oss.c; see pairing_crypto.h.
 *
 * Copyright (c) 2026 Kamil Gurgul. GPL-3.0-or-later.
 */
#include "pairing_crypto.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <string.h>
#include <unistd.h>

#include "monocypher/monocypher-ed25519.h"
#include "monocypher/monocypher.h"

void cp_wipe(void *buffer, size_t length) {
    crypto_wipe(buffer, length);
}

int cp_equal64(const uint8_t a[64], const uint8_t b[64]) {
    return crypto_verify64(a, b) ? 1 : 0;
}

int cp_random(void *buffer, size_t length) {
    uint8_t *p = buffer;
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd < 0) return errno ? errno : EIO;
    while (length) {
        ssize_t n = read(fd, p, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {
            int err = n < 0 ? errno : EIO;
            close(fd);
            return err;
        }
        p += n;
        length -= (size_t)n;
    }
    close(fd);
    return 0;
}

/* ---- SHA-1 (FIPS 180-4) ------------------------------------------------------------- */

static uint32_t rol32(uint32_t x, int n) {
    return (x << n) | (x >> (32 - n));
}

static void sha1_block(uint32_t h[5], const uint8_t block[64]) {
    uint32_t w[80], a, b, c, d, e, f, k, t;
    int i;
    for (i = 0; i < 16; i++)
        w[i] = (uint32_t)block[4 * i] << 24 | (uint32_t)block[4 * i + 1] << 16 | (uint32_t)block[4 * i + 2] << 8 |
               block[4 * i + 3];
    for (i = 16; i < 80; i++) w[i] = rol32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    a = h[0];
    b = h[1];
    c = h[2];
    d = h[3];
    e = h[4];
    for (i = 0; i < 80; i++) {
        if (i < 20) {
            f = (b & c) | (~b & d);
            k = 0x5a827999;
        } else if (i < 40) {
            f = b ^ c ^ d;
            k = 0x6ed9eba1;
        } else if (i < 60) {
            f = (b & c) | (b & d) | (c & d);
            k = 0x8f1bbcdc;
        } else {
            f = b ^ c ^ d;
            k = 0xca62c1d6;
        }
        t = rol32(a, 5) + f + e + k + w[i];
        e = d;
        d = c;
        c = rol32(b, 30);
        b = a;
        a = t;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
    crypto_wipe(w, sizeof(w));
}

void cp_sha1(const void *data, size_t length, uint8_t digest[20]) {
    uint32_t h[5] = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0};
    const uint8_t *p = data;
    uint8_t block[64];
    uint64_t bits = (uint64_t)length * 8;
    size_t rest;
    int i;
    while (length >= 64) {
        sha1_block(h, p);
        p += 64;
        length -= 64;
    }
    rest = length;
    memset(block, 0, sizeof(block));
    if (rest) memcpy(block, p, rest);
    block[rest] = 0x80;
    if (rest >= 56) {
        sha1_block(h, block);
        memset(block, 0, sizeof(block));
    }
    for (i = 0; i < 8; i++) block[63 - i] = (uint8_t)(bits >> (8 * i));
    sha1_block(h, block);
    for (i = 0; i < 20; i++) digest[i] = (uint8_t)(h[i / 4] >> (24 - 8 * (i % 4)));
    crypto_wipe(block, sizeof(block));
    crypto_wipe(h, sizeof(h));
}

/* ---- SHA-512 / HKDF ------------------------------------------------------------------- */

void cp_sha512(const void *data, size_t length, uint8_t digest[64]) {
    crypto_sha512(digest, data, length);
}

void cp_hkdf_sha512(const uint8_t *ikm, size_t ikm_length, const char *salt, const char *info, uint8_t *out,
                    size_t out_length) {
    crypto_sha512_hkdf(out, out_length, ikm, ikm_length, (const uint8_t *)salt, strlen(salt), (const uint8_t *)info,
                       strlen(info));
}

/* ---- ChaCha20-Poly1305, RFC 8439 section 2.8 ------------------------------------------ */

static void le64(uint8_t out[8], uint64_t v) {
    int i;
    for (i = 0; i < 8; i++) out[i] = (uint8_t)(v >> (8 * i));
}

static void aead_tag(const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t aad_length,
                     const void *cipher, size_t length, uint8_t tag[16]) {
    static const uint8_t zero[16];
    uint8_t poly_key[64], lengths[16];
    crypto_poly1305_ctx ctx;
    crypto_chacha20_ietf(poly_key, NULL, sizeof(poly_key), key, nonce, 0);
    crypto_poly1305_init(&ctx, poly_key);
    crypto_poly1305_update(&ctx, aad, aad_length);
    crypto_poly1305_update(&ctx, zero, (16 - aad_length % 16) % 16);
    crypto_poly1305_update(&ctx, cipher, length);
    crypto_poly1305_update(&ctx, zero, (16 - length % 16) % 16);
    le64(lengths, aad_length);
    le64(lengths + 8, length);
    crypto_poly1305_update(&ctx, lengths, sizeof(lengths));
    crypto_poly1305_final(&ctx, tag);
    crypto_wipe(poly_key, sizeof(poly_key));
}

void cp_aead_seal12(const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t aad_length,
                    const void *plain, size_t length, void *cipher, uint8_t tag[16]) {
    crypto_chacha20_ietf(cipher, plain, length, key, nonce, 1);
    aead_tag(key, nonce, aad, aad_length, cipher, length, tag);
}

static void nonce12(uint8_t out[12], const uint8_t nonce[8]) {
    memset(out, 0, 4);
    memcpy(out + 4, nonce, 8);
}

void cp_aead_seal(const uint8_t key[32], const uint8_t nonce[8], const void *aad, size_t aad_length, const void *plain,
                  size_t length, void *cipher, uint8_t tag[16]) {
    uint8_t n[12];
    nonce12(n, nonce);
    cp_aead_seal12(key, n, aad, aad_length, plain, length, cipher, tag);
}

int cp_aead_open(const uint8_t key[32], const uint8_t nonce[8], const void *aad, size_t aad_length, const void *cipher,
                 size_t length, const uint8_t tag[16], void *plain) {
    uint8_t n[12], expected[16];
    nonce12(n, nonce);
    aead_tag(key, n, aad, aad_length, cipher, length, expected);
    if (crypto_verify16(expected, tag)) {
        crypto_wipe(plain, length);
        return -1;
    }
    crypto_chacha20_ietf(plain, cipher, length, key, n, 1);
    return 0;
}

/* ---- SRP-6a arithmetic: 3072-bit Montgomery, 32-bit limbs ------------------------------ */

#define LIMBS (CP_SRP_BYTES / 4)
typedef struct {
    uint32_t v[LIMBS]; /* little-endian limbs */
} bn_t;

/* RFC 3526 group 15 = RFC 5054 3072-bit group; generator 5. */
static const uint8_t srp_n[CP_SRP_BYTES] = {
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xC9, 0x0F, 0xDA, 0xA2, 0x21, 0x68, 0xC2, 0x34, 0xC4, 0xC6, 0x62,
    0x8B, 0x80, 0xDC, 0x1C, 0xD1, 0x29, 0x02, 0x4E, 0x08, 0x8A, 0x67, 0xCC, 0x74, 0x02, 0x0B, 0xBE, 0xA6, 0x3B, 0x13,
    0x9B, 0x22, 0x51, 0x4A, 0x08, 0x79, 0x8E, 0x34, 0x04, 0xDD, 0xEF, 0x95, 0x19, 0xB3, 0xCD, 0x3A, 0x43, 0x1B, 0x30,
    0x2B, 0x0A, 0x6D, 0xF2, 0x5F, 0x14, 0x37, 0x4F, 0xE1, 0x35, 0x6D, 0x6D, 0x51, 0xC2, 0x45, 0xE4, 0x85, 0xB5, 0x76,
    0x62, 0x5E, 0x7E, 0xC6, 0xF4, 0x4C, 0x42, 0xE9, 0xA6, 0x37, 0xED, 0x6B, 0x0B, 0xFF, 0x5C, 0xB6, 0xF4, 0x06, 0xB7,
    0xED, 0xEE, 0x38, 0x6B, 0xFB, 0x5A, 0x89, 0x9F, 0xA5, 0xAE, 0x9F, 0x24, 0x11, 0x7C, 0x4B, 0x1F, 0xE6, 0x49, 0x28,
    0x66, 0x51, 0xEC, 0xE4, 0x5B, 0x3D, 0xC2, 0x00, 0x7C, 0xB8, 0xA1, 0x63, 0xBF, 0x05, 0x98, 0xDA, 0x48, 0x36, 0x1C,
    0x55, 0xD3, 0x9A, 0x69, 0x16, 0x3F, 0xA8, 0xFD, 0x24, 0xCF, 0x5F, 0x83, 0x65, 0x5D, 0x23, 0xDC, 0xA3, 0xAD, 0x96,
    0x1C, 0x62, 0xF3, 0x56, 0x20, 0x85, 0x52, 0xBB, 0x9E, 0xD5, 0x29, 0x07, 0x70, 0x96, 0x96, 0x6D, 0x67, 0x0C, 0x35,
    0x4E, 0x4A, 0xBC, 0x98, 0x04, 0xF1, 0x74, 0x6C, 0x08, 0xCA, 0x18, 0x21, 0x7C, 0x32, 0x90, 0x5E, 0x46, 0x2E, 0x36,
    0xCE, 0x3B, 0xE3, 0x9E, 0x77, 0x2C, 0x18, 0x0E, 0x86, 0x03, 0x9B, 0x27, 0x83, 0xA2, 0xEC, 0x07, 0xA2, 0x8F, 0xB5,
    0xC5, 0x5D, 0xF0, 0x6F, 0x4C, 0x52, 0xC9, 0xDE, 0x2B, 0xCB, 0xF6, 0x95, 0x58, 0x17, 0x18, 0x39, 0x95, 0x49, 0x7C,
    0xEA, 0x95, 0x6A, 0xE5, 0x15, 0xD2, 0x26, 0x18, 0x98, 0xFA, 0x05, 0x10, 0x15, 0x72, 0x8E, 0x5A, 0x8A, 0xAA, 0xC4,
    0x2D, 0xAD, 0x33, 0x17, 0x0D, 0x04, 0x50, 0x7A, 0x33, 0xA8, 0x55, 0x21, 0xAB, 0xDF, 0x1C, 0xBA, 0x64, 0xEC, 0xFB,
    0x85, 0x04, 0x58, 0xDB, 0xEF, 0x0A, 0x8A, 0xEA, 0x71, 0x57, 0x5D, 0x06, 0x0C, 0x7D, 0xB3, 0x97, 0x0F, 0x85, 0xA6,
    0xE1, 0xE4, 0xC7, 0xAB, 0xF5, 0xAE, 0x8C, 0xDB, 0x09, 0x33, 0xD7, 0x1E, 0x8C, 0x94, 0xE0, 0x4A, 0x25, 0x61, 0x9D,
    0xCE, 0xE3, 0xD2, 0x26, 0x1A, 0xD2, 0xEE, 0x6B, 0xF1, 0x2F, 0xFA, 0x06, 0xD9, 0x8A, 0x08, 0x64, 0xD8, 0x76, 0x02,
    0x73, 0x3E, 0xC8, 0x6A, 0x64, 0x52, 0x1F, 0x2B, 0x18, 0x17, 0x7B, 0x20, 0x0C, 0xBB, 0xE1, 0x17, 0x57, 0x7A, 0x61,
    0x5D, 0x6C, 0x77, 0x09, 0x88, 0xC0, 0xBA, 0xD9, 0x46, 0xE2, 0x08, 0xE2, 0x4F, 0xA0, 0x74, 0xE5, 0xAB, 0x31, 0x43,
    0xDB, 0x5B, 0xFC, 0xE0, 0xFD, 0x10, 0x8E, 0x4B, 0x82, 0xD1, 0x20, 0xA9, 0x3A, 0xD2, 0xCA, 0xFF, 0xFF, 0xFF, 0xFF,
    0xFF, 0xFF, 0xFF, 0xFF,
};

const uint8_t *cp_srp_modulus(void) {
    return srp_n;
}

static struct {
    bn_t n, r2, one; /* N, R^2 mod N, R mod N (Montgomery 1); R = 2^3072 */
    uint32_t n0inv;  /* -N^-1 mod 2^32 */
} mont;
static pthread_once_t mont_once = PTHREAD_ONCE_INIT;

static void bn_from_be(bn_t *r, const uint8_t *in, size_t length) {
    size_t i;
    memset(r, 0, sizeof(*r));
    if (length > CP_SRP_BYTES) { /* keep the low-order bytes */
        in += length - CP_SRP_BYTES;
        length = CP_SRP_BYTES;
    }
    for (i = 0; i < length; i++) r->v[i / 4] |= (uint32_t)in[length - 1 - i] << (8 * (i % 4));
}

static void bn_to_be(const bn_t *a, uint8_t out[CP_SRP_BYTES]) {
    size_t i;
    for (i = 0; i < CP_SRP_BYTES; i++) out[CP_SRP_BYTES - 1 - i] = (uint8_t)(a->v[i / 4] >> (8 * (i % 4)));
}

/* Returns 1 when a >= b. */
static int bn_ge(const bn_t *a, const bn_t *b) {
    int i;
    for (i = LIMBS - 1; i >= 0; i--)
        if (a->v[i] != b->v[i]) return a->v[i] > b->v[i];
    return 1;
}

static uint32_t bn_sub(bn_t *r, const bn_t *a, const bn_t *b) {
    uint64_t borrow = 0;
    int i;
    for (i = 0; i < LIMBS; i++) {
        uint64_t d = (uint64_t)a->v[i] - b->v[i] - borrow;
        r->v[i] = (uint32_t)d;
        borrow = (d >> 32) & 1;
    }
    return (uint32_t)borrow;
}

static uint32_t bn_add(bn_t *r, const bn_t *a, const bn_t *b) {
    uint64_t carry = 0;
    int i;
    for (i = 0; i < LIMBS; i++) {
        carry += (uint64_t)a->v[i] + b->v[i];
        r->v[i] = (uint32_t)carry;
        carry >>= 32;
    }
    return (uint32_t)carry;
}

static int bn_is_zero(const bn_t *a) {
    uint32_t acc = 0;
    int i;
    for (i = 0; i < LIMBS; i++) acc |= a->v[i];
    return acc == 0;
}

/* r = a * b * R^-1 mod N for a, b < N (CIOS, Koc et al.). r may alias a or b. */
static void mont_mul(bn_t *r, const bn_t *a, const bn_t *b) {
    uint32_t t[LIMBS + 2];
    int i, j;
    memset(t, 0, sizeof(t));
    for (i = 0; i < LIMBS; i++) {
        uint64_t c = 0;
        uint32_t m;
        for (j = 0; j < LIMBS; j++) {
            c += (uint64_t)a->v[j] * b->v[i] + t[j];
            t[j] = (uint32_t)c;
            c >>= 32;
        }
        c += t[LIMBS];
        t[LIMBS] = (uint32_t)c;
        t[LIMBS + 1] = (uint32_t)(c >> 32);
        m = t[0] * mont.n0inv;
        c = ((uint64_t)m * mont.n.v[0] + t[0]) >> 32;
        for (j = 1; j < LIMBS; j++) {
            c += (uint64_t)m * mont.n.v[j] + t[j];
            t[j - 1] = (uint32_t)c;
            c >>= 32;
        }
        c += t[LIMBS];
        t[LIMBS - 1] = (uint32_t)c;
        t[LIMBS] = t[LIMBS + 1] + (uint32_t)(c >> 32);
    }
    {
        bn_t out;
        memcpy(out.v, t, sizeof(out.v));
        if (t[LIMBS] || bn_ge(&out, &mont.n)) bn_sub(&out, &out, &mont.n);
        *r = out;
    }
    crypto_wipe(t, sizeof(t));
}

static void mont_init(void) {
    uint32_t x = 1;
    int i;
    bn_from_be(&mont.n, srp_n, sizeof(srp_n));
    for (i = 0; i < 5; i++) x *= 2 - mont.n.v[0] * x; /* Newton: x = N^-1 mod 2^32 */
    mont.n0inv = (uint32_t)0 - x;
    /* R mod N = 2^3072 - N, since 2^3071 < N < 2^3072. */
    {
        bn_t zero;
        memset(&zero, 0, sizeof(zero));
        bn_sub(&mont.one, &zero, &mont.n);
    }
    /* R^2 mod N: double R mod N 3072 times. */
    mont.r2 = mont.one;
    for (i = 0; i < CP_SRP_BYTES * 8; i++) {
        uint32_t carry = bn_add(&mont.r2, &mont.r2, &mont.r2);
        if (carry || bn_ge(&mont.r2, &mont.n)) bn_sub(&mont.r2, &mont.r2, &mont.n);
    }
}

/* x mod N for any 384-byte x: x < 2^3072 < 2N, so one subtraction suffices. */
static void bn_reduce_once(bn_t *x) {
    if (bn_ge(x, &mont.n)) bn_sub(x, x, &mont.n);
}

static void to_mont(bn_t *r, const bn_t *a) {
    bn_t t = *a;
    bn_reduce_once(&t);
    mont_mul(r, &t, &mont.r2);
}

static void from_mont(bn_t *r, const bn_t *a) {
    bn_t one;
    memset(&one, 0, sizeof(one));
    one.v[0] = 1;
    mont_mul(r, a, &one);
}

/* r = base^e (Montgomery domain in and out), left to right; every bit multiplies, the
 * select is branch-free so the timing does not depend on the secret exponent. */
static void mont_pow(bn_t *r, const bn_t *base, const uint8_t *e, size_t e_length) {
    bn_t acc = mont.one, product;
    size_t i;
    int bit, j;
    for (i = 0; i < e_length; i++) {
        for (bit = 7; bit >= 0; bit--) {
            uint32_t mask = (uint32_t)0 - (uint32_t)((e[i] >> bit) & 1);
            mont_mul(&acc, &acc, &acc);
            mont_mul(&product, &acc, base);
            for (j = 0; j < LIMBS; j++) acc.v[j] = (acc.v[j] & ~mask) | (product.v[j] & mask);
        }
    }
    *r = acc;
    crypto_wipe(&product, sizeof(product));
    crypto_wipe(&acc, sizeof(acc));
}

static void generator_mont(bn_t *g) {
    bn_t five;
    memset(&five, 0, sizeof(five));
    five.v[0] = 5;
    to_mont(g, &five);
}

void cp_srp_g_pow(const uint8_t *exponent, size_t exponent_length, uint8_t out[CP_SRP_BYTES]) {
    bn_t g, r;
    pthread_once(&mont_once, mont_init);
    generator_mont(&g);
    mont_pow(&r, &g, exponent, exponent_length);
    from_mont(&r, &r);
    bn_to_be(&r, out);
    crypto_wipe(&r, sizeof(r));
}

void cp_srp_server_public(const uint8_t k[64], const uint8_t v[CP_SRP_BYTES], const uint8_t *b, size_t b_length,
                          uint8_t B[CP_SRP_BYTES]) {
    bn_t g, kk, vv, gb, kv;
    pthread_once(&mont_once, mont_init);
    generator_mont(&g);
    bn_from_be(&kk, k, 64);
    bn_from_be(&vv, v, CP_SRP_BYTES);
    to_mont(&kk, &kk);
    to_mont(&vv, &vv);
    mont_mul(&kv, &kk, &vv);
    mont_pow(&gb, &g, b, b_length);
    /* Montgomery representatives add like plain residues: (kv + gb) mod N. */
    if (bn_add(&kv, &kv, &gb) || bn_ge(&kv, &mont.n)) bn_sub(&kv, &kv, &mont.n);
    from_mont(&kv, &kv);
    bn_to_be(&kv, B);
    crypto_wipe(&gb, sizeof(gb));
    crypto_wipe(&vv, sizeof(vv));
    crypto_wipe(&kv, sizeof(kv));
}

int cp_srp_server_secret(const uint8_t A[CP_SRP_BYTES], const uint8_t v[CP_SRP_BYTES], const uint8_t u[64],
                         const uint8_t *b, size_t b_length, uint8_t S[CP_SRP_BYTES]) {
    bn_t a, vv, vu, base, s;
    uint8_t u_acc = 0;
    int i;
    pthread_once(&mont_once, mont_init);
    for (i = 0; i < 64; i++) u_acc |= u[i];
    if (!u_acc) return -1;
    bn_from_be(&a, A, CP_SRP_BYTES);
    bn_reduce_once(&a);
    if (bn_is_zero(&a)) return -1;
    to_mont(&a, &a);
    bn_from_be(&vv, v, CP_SRP_BYTES);
    to_mont(&vv, &vv);
    mont_pow(&vu, &vv, u, 64);
    mont_mul(&base, &a, &vu);
    mont_pow(&s, &base, b, b_length);
    from_mont(&s, &s);
    bn_to_be(&s, S);
    crypto_wipe(&s, sizeof(s));
    crypto_wipe(&base, sizeof(base));
    crypto_wipe(&vu, sizeof(vu));
    crypto_wipe(&vv, sizeof(vv));
    return 0;
}
