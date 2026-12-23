/* SPDX-License-Identifier: GPL-3.0-or-later
 * Optional wired GAL meter. Only the worker touches filters or logs. Drop
 * measurement copies under contention. Never store PCM outside process memory.
 */
#include "aa_hook.h"
#include "aa_meter.h"
#include <math.h>
#include <pthread.h>
#include <string.h>

enum { BLOCK = 2048, DEPTH = 6, HOP = 4800, HOPS = 100, WINDOW = HOP * HOPS, CHANNELS = 10 };
static const char *const labels[] = {"inL", "inR", "L", "R", "C", "LFE", "Ls", "Rs", "TFL", "TFR"};
struct meter_packet {
    unsigned epoch, frames, wide, lost;
    int16_t input[2 * BLOCK];
    int32_t output[8 * BLOCK];
};
struct signal_stats {
    double sum, power, peak, cross, bands[3];
    unsigned full;
};
struct filters {
    double low, high, a, b, c, d;
};
struct window {
    unsigned frames, epoch, wide, lost;
    struct signal_stats channel[CHANNELS];
    double energy[2][HOPS];
};

static struct filters filter[CHANNELS];
static struct window stats;
static struct meter_packet packets[DEPTH];
static unsigned first, count, lost_frames;
static int running, stopping, flush_pending;
static pthread_t thread;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t available = PTHREAD_COND_INITIALIZER;

/* ITU-R BS.1770-5, Annex 1, Tables 1 and 2 at 48 kHz. */
static double weighted(struct filters *f, double x) {
    double y = 1.53512485958697 * x + f->a;
    f->a = -2.69169618940638 * x + 1.69065929318241 * y + f->b;
    f->b = 1.19839281085285 * x - 0.73248077421585 * y;
    double z = y + f->c;
    f->c = -2 * y + 1.99004745483398 * z + f->d;
    f->d = y - 0.99007225036621 * z;
    return z;
}

/* Gate overlapping 400 ms blocks independently per reporting window.
 * -160 is the log floor for silence or insufficient data. */
static double loudness(const double *energy, unsigned hops) {
    double threshold = pow(10.0, (-70.0 + 0.691) / 10.0), mean = 0;
    for (int pass = 0; pass < 2; ++pass) {
        double sum = 0;
        unsigned n = 0;
        for (unsigned i = 3; i < hops; i++) {
            double e = (energy[i - 3] + energy[i - 2] + energy[i - 1] + energy[i]) / (4 * HOP);
            if (e > threshold) {
                sum += e;
                n++;
            }
        }
        if (!n) return -160;
        mean = sum / n;
        if (mean / 10 > threshold) threshold = mean / 10;
    }
    return -0.691 + 10 * log10(mean);
}
static double db(double power) {
    return power > 1e-16 ? 10 * log10(power) : -160;
}
static double correlation(unsigned left) {
    const struct signal_stats *a = &stats.channel[left], *b = a + 1;
    double n = stats.frames, x = a->power - a->sum * a->sum / n, y = b->power - b->sum * b->sum / n;
    if (x <= 1e-12 || y <= 1e-12) return 0;
    double r = (a->cross - a->sum * b->sum / n) / sqrt(x * y);
    return r < -1 ? -1 : r > 1 ? 1 : r;
}

static void report_window(void) {
    if (!stats.frames) return;
    unsigned n = stats.frames;
    aa_log("audio.measure mode=%s epoch=%u frames=%u skipped_frames=%u input_lufs=%.2f input_corr=%.3f",
           stats.wide ? "upmix" : "stereo", stats.epoch, n, stats.lost, loudness(stats.energy[0], n / HOP),
           correlation(0));
    if (stats.wide)
        aa_log("audio.measure output_lufs=%.2f front_corr=%.3f surround_corr=%.3f height_corr=%.3f",
               loudness(stats.energy[1], n / HOP), correlation(2), correlation(6), correlation(8));
    for (unsigned ch = 0; ch < (stats.wide ? CHANNELS : 2); ch++) {
        const struct signal_stats *s = &stats.channel[ch];
        double rms = db(s->power / n), peak = db(s->peak * s->peak);
        aa_log("audio.measure channel=%s rms_dbfs=%.2f peak_dbfs=%.2f crest_db=%.2f full_scale=%u "
               "bands_dbfs=%.2f,%.2f,%.2f",
               labels[ch], rms, peak, peak - rms, s->full, db(s->bands[0] / n), db(s->bands[1] / n),
               db(s->bands[2] / n));
    }
    stats.frames = 0;
    memset(stats.channel, 0, sizeof(stats.channel));
    memset(stats.energy, 0, sizeof(stats.energy));
}

static void analyze(const struct meter_packet *p) {
    if (stats.epoch != p->epoch || stats.wide != p->wide || stats.lost != p->lost) {
        report_window();
        memset(filter, 0, sizeof(filter));
        stats.epoch = p->epoch;
        stats.wide = p->wide;
        stats.lost = p->lost;
    }
    for (unsigned i = 0; i < p->frames; i++) {
        double previous = 0;
        for (unsigned ch = 0; ch < (p->wide ? CHANNELS : 2); ch++) {
            int32_t v = ch < 2 ? (int32_t)p->input[i * 2 + ch] * 65536 : p->output[i * 8 + ch - 2];
            double x = v / 2147483648.0;
            struct signal_stats *s = &stats.channel[ch];
            struct filters *f = &filter[ch];
            if (fabs(x) > s->peak) s->peak = fabs(x);
            if (v == INT32_MIN || v >= (ch < 2 ? 2147418112 : 2147483392)) s->full++;
            s->sum += x;
            s->power += x * x;
            if (ch % 2) stats.channel[ch - 1].cross += previous * x;
            previous = x;
            /* First-order 200 Hz and 4 kHz splits for approximate band levels. */
            f->low += 0.0258402153 * (x - f->low);
            f->high += 0.407615152 * (x - f->high);
            double mid = f->high - f->low, high = x - f->high;
            s->bands[0] += f->low * f->low;
            s->bands[1] += mid * mid;
            s->bands[2] += high * high;
            /* Nominal 5.1.2 layout. Exclude LFE, weight side surrounds. */
            if (ch != 5) {
                double k = weighted(f, x);
                stats.energy[ch >= 2][stats.frames / HOP] += k * k * ((ch == 6 || ch == 7) ? 1.41 : 1);
            }
        }
        if (++stats.frames == WINDOW) report_window();
    }
}

static void *meter_worker(void *arg) {
    (void)arg;
    for (;;) {
        pthread_mutex_lock(&lock);
        while (!count && !stopping && !flush_pending) pthread_cond_wait(&available, &lock);
        if (!count) {
            int done = stopping;
            flush_pending = 0;
            pthread_mutex_unlock(&lock);
            report_window();
            memset(filter, 0, sizeof(filter));
            if (done) return NULL;
            continue;
        }
        struct meter_packet *p = &packets[first];
        pthread_mutex_unlock(&lock);
        analyze(p);
        memset(p, 0, sizeof(*p));
        pthread_mutex_lock(&lock);
        first = (first + 1) % DEPTH;
        count--;
        pthread_mutex_unlock(&lock);
    }
}

int aa_meter_start(void) {
    if (running) return 1;
    first = count = lost_frames = stopping = flush_pending = 0;
    memset(&stats, 0, sizeof(stats));
    if (pthread_create(&thread, NULL, meter_worker, NULL)) return 0;
    running = 1;
    return 1;
}

void aa_meter_submit(unsigned epoch, const void *input, const int32_t *output, unsigned frames) {
    if (!frames || !input || !epoch) return;
    if (frames > BLOCK || pthread_mutex_trylock(&lock)) {
        __atomic_add_fetch(&lost_frames, frames, __ATOMIC_RELAXED);
        return;
    }
    if (count == DEPTH) {
        __atomic_add_fetch(&lost_frames, frames, __ATOMIC_RELAXED);
    } else if (!stopping) {
        struct meter_packet *p = &packets[(first + count) % DEPTH];
        p->frames = frames;
        p->epoch = epoch;
        p->lost = __atomic_load_n(&lost_frames, __ATOMIC_RELAXED);
        p->wide = output != NULL;
        memcpy(p->input, input, frames * 4);
        if (output) memcpy(p->output, output, frames * 8 * sizeof(*output));
        count++;
        pthread_cond_signal(&available);
    }
    pthread_mutex_unlock(&lock);
}
void aa_meter_flush(void) {
    if (pthread_mutex_trylock(&lock)) return;
    flush_pending = 1;
    pthread_cond_signal(&available);
    pthread_mutex_unlock(&lock);
}
void aa_meter_stop(void) {
    if (!running) return;
    pthread_mutex_lock(&lock);
    stopping = 1;
    pthread_cond_signal(&available);
    pthread_mutex_unlock(&lock);
    pthread_join(thread, NULL);
    running = 0;
    aa_log("audio.measure stopped skipped_frames=%u", __atomic_load_n(&lost_frames, __ATOMIC_RELAXED));
}
