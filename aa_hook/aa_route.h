/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef AA_ROUTE_H
#define AA_ROUTE_H
#include <stddef.h>
#include <stdint.h>

/* QSA lab builds. GAL remains the sole owner of its playback device. */
#ifdef AA_OUTPUT_LAB
int aa_output_requested(void);
int aa_output_configure(void);
void aa_output_finish(void);
int aa_upmix_read(unsigned epoch, unsigned sequence, int32_t *pcm, uint64_t deadline_us);
#endif
void aa_route_enable(int enabled);
void aa_route_stream(unsigned stream);
void aa_route_report(void);
void aa_upmix_route_summary(void);
int aa_upmix_accepted(unsigned epoch, const void *pcm, size_t bytes, uint64_t deadline_us);
#endif
