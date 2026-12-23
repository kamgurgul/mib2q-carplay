/* SPDX-License-Identifier: GPL-3.0-or-later */
#ifndef AA_METER_H
#define AA_METER_H
#include <stdint.h>

int aa_meter_start(void);
void aa_meter_stop(void);
void aa_meter_flush(void);
/* Accepted stereo frames and optional time-aligned eight-channel output. */
void aa_meter_submit(unsigned epoch, const void *input, const int32_t *output, unsigned frames);
#endif
