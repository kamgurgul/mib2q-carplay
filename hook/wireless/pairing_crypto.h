/* Cryptographic primitives behind pairing_oss.c (wireless CarPlay Pair-Setup / Pair-Verify).
 *
 * Everything here is open source: Monocypher 4.0.3 (monocypher/) for SHA-512, HKDF, X25519,
 * Ed25519, ChaCha20 and Poly1305, plus the small pieces written for this file: SHA-1 (the MFi
 * coprocessor digest), the RFC 8439 AEAD construction and a fixed-size 3072-bit Montgomery
 * exponentiation for SRP-6a.  No Apple AccessorySDK code.
 */
#ifndef CARPLAY_WIRELESS_PAIRING_CRYPTO_H
#define CARPLAY_WIRELESS_PAIRING_CRYPTO_H

#include <stddef.h>
#include <stdint.h>

/* SHA-1 (FIPS 180-4). Only for the 20-byte digest the MFi 2.0C coprocessor signs. */
void cp_sha1(const void *data, size_t length, uint8_t digest[20]);

/* SHA-512 and HKDF-SHA-512 (RFC 5869); salt and info are NUL-terminated strings. */
void cp_sha512(const void *data, size_t length, uint8_t digest[64]);
void cp_hkdf_sha512(const uint8_t *ikm, size_t ikm_length, const char *salt, const char *info, uint8_t *out,
                    size_t out_length);

/* ChaCha20-Poly1305 (RFC 8439) with the 96-bit nonce 00 00 00 00 || nonce[8]: the
 * AccessorySDK "64x64" variant used by HomeKit/AirPlay pairing, the encrypted control
 * channel and the media streams.  cp_aead_open returns 0, or -1 when the tag is wrong
 * (the plaintext buffer is then wiped).  plain and cipher may be the same buffer. */
void cp_aead_seal(const uint8_t key[32], const uint8_t nonce[8], const void *aad, size_t aad_length, const void *plain,
                  size_t length, void *cipher, uint8_t tag[16]);
int cp_aead_open(const uint8_t key[32], const uint8_t nonce[8], const void *aad, size_t aad_length, const void *cipher,
                 size_t length, const uint8_t tag[16], void *plain);
/* The same with a full 96-bit nonce (RFC 8439 test vectors). */
void cp_aead_seal12(const uint8_t key[32], const uint8_t nonce[12], const void *aad, size_t aad_length,
                    const void *plain, size_t length, void *cipher, uint8_t tag[16]);

/* SRP-6a over the RFC 5054 3072-bit group, g = 5.  All numbers are 384-byte big-endian. */
#define CP_SRP_BYTES 384
const uint8_t *cp_srp_modulus(void);
/* out = g^exponent mod N (exponent big-endian, any length up to 384 bytes). */
void cp_srp_g_pow(const uint8_t *exponent, size_t exponent_length, uint8_t out[CP_SRP_BYTES]);
/* B = (k * v + g^b) mod N. */
void cp_srp_server_public(const uint8_t k[64], const uint8_t v[CP_SRP_BYTES], const uint8_t *b, size_t b_length,
                          uint8_t B[CP_SRP_BYTES]);
/* S = (A * v^u)^b mod N.  Returns -1 (and no S) when A mod N == 0. */
int cp_srp_server_secret(const uint8_t A[CP_SRP_BYTES], const uint8_t v[CP_SRP_BYTES], const uint8_t u[64],
                         const uint8_t *b, size_t b_length, uint8_t S[CP_SRP_BYTES]);

/* Fill with bytes from /dev/urandom; 0 or an errno. */
int cp_random(void *buffer, size_t length);
/* Wipe secrets (not optimised away). */
void cp_wipe(void *buffer, size_t length);
/* Constant-time comparison of 64-byte values: 0 when equal. */
int cp_equal64(const uint8_t a[64], const uint8_t b[64]);

#endif
