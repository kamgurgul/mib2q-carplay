/* SPDX-License-Identifier: GPL-3.0-or-later
 * Bounded, read-only protobuf cursor shared by trip and media diagnostics.
 */
#ifndef AA_PB_H
#define AA_PB_H

#include <stdint.h>

typedef struct {
    const unsigned char *p;
    unsigned n;
} aa_pb;

static int aa_pb_varint(aa_pb *p, uint64_t *v) {
    unsigned i;
    *v = 0;
    for (i = 0; i < 10 && p->n; i++) {
        unsigned c = *p->p++;
        p->n--;
        if (i == 9 && c > 1) return 0;
        *v |= (uint64_t)(c & 127) << (i * 7);
        if (!(c & 128)) return 1;
    }
    return 0;
}

/* The caller loops on remaining bytes, so a truncated field can never look like EOF. */
static int aa_pb_field(aa_pb *p, unsigned *field, unsigned *wire, uint64_t *v, aa_pb *sub) {
    uint64_t tag, len;
    if (!aa_pb_varint(p, &tag) || !(tag >> 3) || (tag >> 3) > 0x1fffffff) return 0;
    *field = (unsigned)(tag >> 3);
    *wire = (unsigned)(tag & 7);
    if (*wire == 0) return aa_pb_varint(p, v);
    if (*wire == 2) {
        if (!aa_pb_varint(p, &len)) return 0;
    } else if (*wire == 1)
        len = 8;
    else if (*wire == 5)
        len = 4;
    else
        return 0;
    if (len > p->n) return 0;
    sub->p = p->p;
    sub->n = (unsigned)len;
    p->p += len;
    p->n -= (unsigned)len;
    return 1;
}

#endif
