/* Host stand-in for the stock libairplay MFi signer used by hook/wireless/pairing_oss.c.
 * The "signature" embeds the 20-byte digest so the test can check what was signed; the
 * certificate is long enough to need TLV8 continuation items. */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

int APSMFiPlatform_CreateSignature(const void *digest, size_t length, uint8_t **out, size_t *out_length) {
    if (length != 20 || !out || !out_length) return -1;
    *out = malloc(64);
    if (!*out) return -1;
    memcpy(*out, "MFISIG--", 8);
    memcpy(*out + 8, digest, 20);
    memset(*out + 28, 0xA5, 36);
    *out_length = 64;
    return 0;
}

int APSMFiPlatform_CopyCertificate(uint8_t **out, size_t *out_length) {
    size_t i;
    if (!out || !out_length) return -1;
    *out = malloc(700);
    if (!*out) return -1;
    for (i = 0; i < 700; i++) (*out)[i] = (uint8_t)(i * 7 + 3);
    *out_length = 700;
    return 0;
}
