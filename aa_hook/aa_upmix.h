/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef AA_UPMIX_H
#define AA_UPMIX_H

/* Lab build only. One worker for the media probe. No QSA handle or receiver callbacks.
 * Start before packet delivery, finish at unload. Route builds observe accepted writes instead of packets. */
void aa_upmix_start(const char *model, unsigned channels);
#ifndef AA_ROUTE_LAB
void aa_upmix_submit(unsigned stream, const unsigned char *pcm, unsigned bytes);
#endif
void aa_upmix_finish(void);

#endif
