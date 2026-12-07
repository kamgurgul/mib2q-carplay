/*
 * Wireless stream 111 for the fork's own cluster receiver.
 *
 * Upstream runs its AltScreen module inside this hook and calls
 * cp_media_alt_claim() directly. This fork keeps AltScreen in a separate
 * preload (libaltscreen111_mhi2q.so, altscreen_hook/), next in LD_PRELOAD after
 * this hook. Over Wi-Fi it finds these three entry points with
 * dlsym(RTLD_DEFAULT): the paired session's stream-111 key stays derived and
 * owned here (media.c), and the receiver only ever sees the one key it claims
 * per SETUP, plus the AEAD that opens the frames (paired_screen_crypto.h).
 */
#include <stddef.h>
#include <stdint.h>

#include "../framework/common.h"
#include "media.h"
#include "pairing.h"

#ifdef CARPLAY_WIRELESS_ALT

/* 1 while a wireless dio_manager generation admits stream 111 (CP_WIRELESS_ALT unset or not "0"). */
HOOK_EXPORT int carplay_wireless_alt_available(void) {
    return cp_media_alt_available();
}

/* Copies the key of the session's active stream 111 with this streamConnectionID, once. */
HOOK_EXPORT int carplay_wireless_alt_claim(void *session, uint64_t connection_id, uint8_t key[32]) {
    return cp_media_alt_claim(session, connection_id, key);
}

/* Releases stream-111 slot state if AltScreen SETUP fails soft, so a later SETUP retry succeeds. */
HOOK_EXPORT void carplay_wireless_alt_release(void *session, uint64_t connection_id) {
    cp_media_alt_release(session, connection_id);
}

/* ChaCha20-Poly1305 open, the primitive paired_screen_crypto.h's cp_screen_open() expects. */
HOOK_EXPORT int carplay_wireless_alt_open(const uint8_t *key, const uint8_t *nonce, const void *aad, size_t aad_len,
                                          const void *cipher, size_t length, const uint8_t *tag, void *plain) {
    return cp_pair_open(key, nonce, aad, aad_len, cipher, length, tag, plain);
}

#endif
