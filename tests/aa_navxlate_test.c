/* Host test for aa_hook/aa_navxlate.c: hand-encoded 0x8006/0x8007 bodies (aa-proxy-rs schema) ->
 * legacy 0x8004/0x8005, and 0x8006 steps[0].lanes -> the /tmp/aa_lanes record.
 * Adapted from wasimlhr/mib2q-android-auto-cluster android_auto/hook/tests/navx_test.c (GPL-3.0).
 * SPDX-License-Identifier: GPL-3.0-or-later */
#define AA_HOST_TEST
#include "../aa_hook/aa_navxlate.c"
#undef NDEBUG
#include <assert.h>
#include <stdio.h>
int aa_verbose = 1;
void aa_log(const char *fmt, ...) {
    (void)fmt;
}
int aa_marker(const char *path) {
    (void)path;
    return 0;
}
void aa_trip_reset(void) {}

typedef struct {
    unsigned char b[512];
    unsigned n;
} buf;
static void v(buf *o, uint64_t x) {
    o->n += put_varint(o->b + o->n, x);
}
static void tagv(buf *o, unsigned f, uint64_t x) {
    v(o, (uint64_t)f << 3);
    v(o, x);
}
static void tagb(buf *o, unsigned f, const buf *in) {
    v(o, ((uint64_t)f << 3) | 2);
    v(o, in->n);
    memcpy(o->b + o->n, in->b, in->n);
    o->n += in->n;
}
static void tags(buf *o, unsigned f, const char *s) {
    buf t = {{0}, 0};
    memcpy(t.b, s, strlen(s));
    t.n = (unsigned)strlen(s);
    tagb(o, f, &t);
}

/* decoded legacy fields */
typedef struct {
    char road[96];
    long f[8];
    int has[8];
} leg;
static leg parse(const unsigned char *p, int n) {
    leg L;
    pb b = {p, p + n}, s;
    unsigned f, w;
    uint64_t x;
    memset(&L, 0, sizeof L);
    while (pb_next(&b, &f, &w, &x, &s)) {
        if (w == 2 && f == 1) {
            unsigned k = (unsigned)(s.e - s.p);
            memcpy(L.road, s.p, k);
            L.road[k] = 0;
            L.has[1] = 1;
        } else if (w == 0 && f < 8) {
            L.f[f] = (long)x;
            L.has[f] = 1;
        }
    }
    return L;
}
static int state(unsigned type, const char *road, int exitn, int angle, unsigned char *out, const char *fallback) {
    buf m = {{0}, 0}, r = {{0}, 0}, cue = {{0}, 0}, lane = {{0}, 0}, ld = {{0}, 0}, step = {{0}, 0}, st = {{0}, 0};
    tagv(&m, 1, type);
    if (exitn >= 0) tagv(&m, 2, (uint64_t)exitn);
    if (angle >= 0) tagv(&m, 3, (uint64_t)angle);
    if (road) tags(&r, 1, road);
    tags(&cue, 1, "Turn left onto something long enough to be realistic");
    tagv(&ld, 1, 3);
    tagv(&ld, 2, 1);
    tagb(&lane, 1, &ld);
    tagb(&step, 1, &m);
    if (road) tagb(&step, 2, &r);
    tagb(&step, 3, &lane);
    tagb(&step, 4, &cue);
    tagb(&st, 1, &step);
    {
        buf d = {{0}, 0};
        tags(&d, 1, "123 Main St");
        tagb(&st, 2, &d);
    }
    return aa_nav_state_to_legacy(st.b, st.n, out, 512, fallback);
}
/* one NavigationLane: pairs of (shape, highlighted) */
static void lane(buf *step, const int *d, int k) {
    buf l = {{0}, 0};
    int i;
    for (i = 0; i < k; i += 2) {
        buf ld = {{0}, 0};
        tagv(&ld, 1, (uint64_t)d[i]);
        if (d[i + 1] >= 0) tagv(&ld, 2, (uint64_t)d[i + 1]);
        tagb(&l, 1, &ld);
    }
    tagb(step, 3, &l);
}
static int lanes_of(const buf *step, char *text) {
    buf st = {{0}, 0};
    tagb(&st, 1, step);
    {
        buf d = {{0}, 0};
        tags(&d, 1, "123 Main St");
        tagb(&st, 2, &d);
    }
    return aa_nav_state_lanes(st.b, st.n, text);
}
static int maneuver_of(int type, int exitn, int angle, int out[3]) {
    buf m = {{0}, 0}, step = {{0}, 0}, st = {{0}, 0};
    if (type >= 0) tagv(&m, 1, (uint64_t)type);
    if (exitn >= 0) tagv(&m, 2, (uint64_t)exitn);
    if (angle >= 0) tagv(&m, 3, (uint64_t)angle);
    tagb(&step, 1, &m);
    tagb(&st, 1, &step);
    tagb(&st, 1, &step);
    return nav_state_maneuver(st.b, st.n, out);
}
static void maneuvers(void) {
    int o[3];
    /* the raw values survive although legacy_event() maps both 0 and unlisted types to event 0 */
    assert(maneuver_of(0, -1, -1, o) && o[0] == 0 && o[1] == -1 && o[2] == -1);
    assert(maneuver_of(43, -1, -1, o) && o[0] == 43 && o[1] == -1 && o[2] == -1);
    assert(legacy_event(0) == 0 && legacy_event(51) == 0);
    assert(maneuver_of(32, 3, -1, o) && o[0] == 32 && o[1] == 3 && o[2] == -1);
    assert(maneuver_of(33, 2, 180, o) && o[0] == 33 && o[1] == 2 && o[2] == 180);
    assert(maneuver_of(-1, -1, -1, o) && o[0] == -1);
    assert(!nav_state_maneuver((const unsigned char *)"", 0, o));
    /* truncated maneuver: no read past the end */
    assert(nav_state_maneuver((const unsigned char *)"\x0a\x04\x0a\x02\x08\xff", 6, o) && o[0] == -1);
}
static void lanes(void) {
    char text[NAV_LANES_BODY], rec[NAV_LANES_REC];
    unsigned char out[512];
    int n, i;
    leg L;
    /* real 0x8006 from the car (after the 80 06 id): one step, no lanes; translation unchanged */
    static const char real[] =
        "\x0a\x30\x0a\x02\x08\x01\x12\x14\x0a\x12toward Goodyear St\x22\x14\x0a\x12toward Goodyear St"
        "\x12\x1a\x0a\x18"
        "5751 Pacific Center Blvd";
    assert(sizeof(real) - 1 == 2 + 0x30 + 2 + 0x1a);
    assert(aa_nav_state_lanes((const unsigned char *)real, sizeof(real) - 1, text) == 0 && text[0] == 0);
    n = aa_nav_state_to_legacy((const unsigned char *)real, sizeof(real) - 1, out, 512, NULL);
    assert(n > 0);
    L = parse(out, n);
    assert(!strcmp(L.road, "toward Goodyear St") && L.f[3] == 1 && L.f[2] == 3);
    /* the state() fixture: one lane, SLIGHT_RIGHT highlighted */
    {
        unsigned char in[512];
        buf m = {{0}, 0}, step = {{0}, 0}, lz = {{0}, 0}, ld = {{0}, 0}, st = {{0}, 0};
        tagv(&m, 1, 7);
        tagv(&ld, 1, 3);
        tagv(&ld, 2, 1);
        tagb(&lz, 1, &ld);
        tagb(&step, 1, &m);
        tagb(&step, 3, &lz);
        tagb(&st, 1, &step);
        memcpy(in, st.b, st.n);
        assert(aa_nav_state_lanes(in, st.n, text) == 1 && !strcmp(text, "3,1"));
    }
    /* 3 lanes: straight/left, straight (highlighted), right (highlighted)/straight; is_highlighted absent = 0 */
    {
        buf step = {{0}, 0}, m = {{0}, 0};
        int a[] = {1, 0, 4, -1}, b2[] = {1, 1}, c[] = {5, 1, 1, 0};
        tagv(&m, 1, 8);
        tagb(&step, 1, &m);
        lane(&step, a, 4);
        lane(&step, b2, 2);
        lane(&step, c, 4);
        assert(lanes_of(&step, text) == 3 && !strcmp(text, "1,0,4,0|1,1|5,1,1,0"));
    }
    /* U-turns, sharp, unknown shape 12 -> 0, empty lane kept */
    {
        buf step = {{0}, 0};
        int a[] = {8, 1, 9, 0, 6, 0, 7, 0}, b2[] = {12, 1};
        lane(&step, a, 8);
        lane(&step, b2, 2);
        {
            buf l = {{0}, 0};
            tagb(&step, 3, &l);
        }
        assert(lanes_of(&step, text) == 3 && !strcmp(text, "8,1,9,0,6,0,7,0|0,1|"));
    }
    /* more than 4 directions: first 4 kept */
    {
        buf step = {{0}, 0};
        int a[] = {1, 0, 2, 0, 3, 0, 4, 0, 5, 1};
        lane(&step, a, 10);
        assert(lanes_of(&step, text) == 1 && !strcmp(text, "1,0,2,0,3,0,4,0"));
    }
    /* 8 lanes ok, 9 lanes -> none */
    {
        buf step = {{0}, 0};
        int a[] = {1, 1};
        for (i = 0; i < 8; i++) lane(&step, a, 2);
        assert(lanes_of(&step, text) == 8 && strlen(text) == 8 * 3 + 7);
        lane(&step, a, 2);
        assert(lanes_of(&step, text) == 0 && text[0] == 0);
    }
    /* malformed lane direction (truncated inner length) -> none */
    {
        unsigned char bad[] = {0x0a, 0x06, 0x1a, 0x04, 0x0a, 0x05, 0x08, 0x01};
        assert(aa_nav_state_lanes(bad, sizeof bad, text) == 0 && text[0] == 0);
    }
    {
        unsigned char junk[4] = {0xff, 0xff, 0xff, 0xff};
        assert(aa_nav_state_lanes(junk, 4, text) == 0);
    }
    assert(aa_nav_state_lanes(NULL, 0, text) == 0 && text[0] == 0);
    /* record: fixed length, seq at both ends, padded, '\n' last; worst case fits */
    assert(nav_lanes_record(7, 3, "1,0,4,0|1,1|5,1,1,0", rec) == NAV_LANES_REC);
    {
        static const char want[] = "SQ5L1 7\nlanes=3\n1,0,4,0|1,1|5,1,1,0\nend=7\n";
        assert(!memcmp(rec, want, sizeof(want) - 1) && rec[NAV_LANES_REC - 1] == '\n');
        for (i = (int)sizeof(want) - 1; i < NAV_LANES_REC - 1; i++) assert(rec[i] == ' ');
    }
    assert(nav_lanes_record(1, 0, "", rec) == NAV_LANES_REC && !memcmp(rec, "SQ5L1 1\nlanes=0\n\nend=1\n ", 24));
    {
        char big[NAV_LANES_BODY];
        memset(big, '9', 8 * 15 + 7);
        big[8 * 15 + 7] = 0;
        assert(nav_lanes_record(4294967295u, 8, big, rec) == NAV_LANES_REC);
    }
}
int main(void) {
    unsigned char out[512];
    char road[96];
    int n;
    leg L;
    /* 1. TURN_NORMAL_LEFT onto "W Alma Ave" */
    n = state(7, "W Alma Ave", -1, -1, out, NULL);
    assert(n > 0);
    L = parse(out, n);
    assert(!strcmp(L.road, "W Alma Ave") && L.f[2] == 1 && L.f[3] == 4 && !L.has[5] && !L.has[6]);
    /* 2. roundabout CCW with angle (right-hand traffic): exit 2 at 180 deg */
    n = state(35, "Roundabout Rd", 2, 180, out, NULL);
    assert(n > 0);
    L = parse(out, n);
    assert(L.f[3] == 13 && L.f[2] == 2 && L.f[5] == 2 && L.f[6] == 180);
    /* 3. position: 15 m, "50" FEET(6), 4 s, current road "Palm St" */
    {
        buf d = {{0}, 0}, sd = {{0}, 0}, cr = {{0}, 0}, pos = {{0}, 0};
        tagv(&d, 1, 15);
        tags(&d, 2, "50");
        tagv(&d, 3, 6);
        tagb(&sd, 1, &d);
        tagv(&sd, 2, 4);
        tags(&cr, 1, "Palm St");
        tagb(&pos, 1, &sd);
        tagb(&pos, 3, &cr);
        n = aa_nav_position_to_legacy(pos.b, pos.n, out, 512, road, sizeof road);
        assert(n > 0);
        L = parse(out, n);
        assert(L.f[1] == 15 && L.f[2] == 4 && L.f[3] == 50000 && L.f[4] == 6 && !strcmp(road, "Palm St"));
        /* "0.3" miles */
        memset(&d, 0, sizeof d);
        memset(&sd, 0, sizeof sd);
        memset(&pos, 0, sizeof pos);
        tagv(&d, 1, 483);
        tags(&d, 2, "0.3");
        tagv(&d, 3, 4);
        tagb(&sd, 1, &d);
        tagv(&sd, 2, 40);
        tagb(&pos, 1, &sd);
        n = aa_nav_position_to_legacy(pos.b, pos.n, out, 512, road, sizeof road);
        L = parse(out, n);
        assert(L.f[1] == 483 && L.f[3] == 300 && L.f[4] == 4);
    }
    /* 4. step without road -> fallback current road; DEPART */
    n = state(1, NULL, -1, -1, out, "Palm St");
    assert(n > 0);
    L = parse(out, n);
    assert(!strcmp(L.road, "Palm St") && L.f[3] == 1 && L.f[2] == 3);
    /* 5. DESTINATION_RIGHT -> DESTINATION(19), RIGHT */
    n = state(42, "Home", -1, -1, out, NULL);
    L = parse(out, n);
    assert(L.f[3] == 19 && L.f[2] == 2);
    /* 5b. #131: separate roundabout entry (43 CW, 45 CCW) and exit (44, 46), ferries with a side (47..50) */
    {
        static const int want[8][2] = {{11, 1}, {12, 1}, {11, 2}, {12, 2}, {16, 1}, {16, 2}, {17, 1}, {17, 2}};
        int t;
        for (t = 43; t <= 50; t++) {
            n = state((unsigned)t, "High St", -1, -1, out, NULL);
            assert(n > 0);
            L = parse(out, n);
            assert(L.f[3] == want[t - 43][0] && L.f[2] == want[t - 43][1] && !L.has[5] && !L.has[6]);
        }
        /* an exit number the phone does send is kept */
        n = state(43, "High St", 3, -1, out, NULL);
        L = parse(out, n);
        assert(L.f[3] == 11 && L.f[5] == 3 && !L.has[6]);
        /* past the table: unknown, no side */
        n = state(51, "High St", -1, -1, out, NULL);
        L = parse(out, n);
        assert(L.f[3] == 0 && L.f[2] == 3);
    }
    /* 6. legacy is always shorter than the new body it replaces (in-place rewrite) */
    {
        unsigned char in2[512];
        buf m = {{0}, 0}, r = {{0}, 0}, step = {{0}, 0}, st = {{0}, 0};
        tagv(&m, 1, 8);
        tags(&r, 1, "A");
        tagb(&step, 1, &m);
        tagb(&step, 2, &r);
        tagb(&st, 1, &step);
        memcpy(in2, st.b, st.n);
        n = aa_nav_state_to_legacy(in2, st.n, out, 512, NULL);
        assert(n > 0 && (unsigned)n <= st.n + 2);
    }
    /* 7. garbage / empty -> 0 (left untouched) */
    {
        unsigned char junk[4] = {0xff, 0xff, 0xff, 0xff};
        assert(aa_nav_state_to_legacy(junk, 4, out, 512, NULL) == 0);
        assert(aa_nav_position_to_legacy(junk, 0, out, 512, road, sizeof road) == 0);
    }
    /* 8. e3() overflow capped at INT32_MAX; position fits exact 24-byte buffer with extreme values */
    {
        unsigned char exact[24];
        buf d = {{0}, 0}, sd = {{0}, 0}, pos = {{0}, 0};
        assert(e3((const unsigned char *)"2147483.647", 11) == INT32_MAX);
        assert(e3((const unsigned char *)"2147483.648", 11) == INT32_MAX);
        assert(e3((const unsigned char *)"999999999999999999999", 21) == INT32_MAX);
        assert(e3((const unsigned char *)"99999999abc", 11) == -1);
        tagv(&d, 1, (uint64_t)INT32_MAX);
        tags(&d, 2, "9999999999");
        tagv(&d, 3, 0xffffffffu);
        tagb(&sd, 1, &d);
        tagv(&sd, 2, (uint64_t)INT64_MAX);
        tagb(&pos, 1, &sd);
        assert(aa_nav_position_to_legacy(pos.b, pos.n, exact, 23, NULL, 0) == 0);
        n = aa_nav_position_to_legacy(pos.b, pos.n, exact, sizeof exact, NULL, 0);
        assert(n == 24);
        L = parse(exact, n);
        assert(L.f[1] == INT32_MAX && L.f[2] == INT32_MAX && L.f[3] == INT32_MAX && (uint32_t)L.f[4] == 0xffffffffu);
        memset(&sd, 0, sizeof sd);
        memset(&pos, 0, sizeof pos);
        tagb(&sd, 1, &d);
        tagv(&sd, 2, (uint64_t)-5);
        tagb(&pos, 1, &sd);
        n = aa_nav_position_to_legacy(pos.b, pos.n, exact, sizeof exact, NULL, 0);
        assert(n > 0);
        L = parse(exact, n);
        assert(L.f[2] == 0);
    }
    maneuvers();
    lanes();
    puts("aa_navxlate_test: PASS navxlate 0x8006->0x8004 (turn, roundabout exit/angle, depart fallback road, "
         "destination side), "
         "0x8007->0x8005 (meters, seconds, display e3, units), garbage rejected; "
         "lanes (real sample, 3 lanes, >8 lanes, >4 directions, bad shape, malformed, record)");
    return 0;
}
