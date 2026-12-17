/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef AA_AUDIO_PROBE_H
#define AA_AUDIO_PROBE_H

/* Only called when the audio ABI matches and the marker was present at startup.
 * The sink address is an opaque identifier. Never retain a packet or dereference a saved sink. */
void aa_audio_config(const void *sink, int index, unsigned rate, unsigned bits, unsigned channels);
void aa_audio_discovery(const void *sink, unsigned service, unsigned codec);
void aa_audio_open(unsigned service, unsigned channel);
void aa_audio_packet(unsigned channel, const unsigned char *p, unsigned n);
void aa_audio_ack(const void *sink, int session, unsigned count);
void aa_audio_shutdown(void);
#endif
