// See SSTimeFilter.h. Parameters and update steps are the spec's, verbatim.

#include "SSTimeFilter.h"

#include <math.h>
#include <mach/mach_time.h>
#include <string.h>

#define PROCESS_STD_DEV 0.0
#define DRIFT_PROCESS_STD_DEV 1e-11
#define FORGET_FACTOR 2.0
#define ADAPTIVE_CUTOFF 3.0
#define MIN_SAMPLES 100
#define DRIFT_SIGNIFICANCE 2.0
#define MAX_ERROR_SCALE 0.5

void ss_tf_reset(ss_time_filter *f) {
    memset(f, 0, sizeof(*f));
    f->p_oo = INFINITY;
}

void ss_tf_measure(int64_t t1, int64_t t2, int64_t t3, int64_t t4, int64_t *measurement, int64_t *max_error) {
    // C integer division truncates toward zero, as the spec requires.
    *measurement = ((t2 - t1) + (t3 - t4)) / 2;
    *max_error = ((t4 - t1) - (t3 - t2)) / 2;
}

int ss_tf_update(ss_time_filter *f, int64_t measurement, int64_t max_error, int64_t time_added) {
    if (time_added <= f->last_update || max_error <= 0) return 0;
    double dt = (double)(time_added - f->last_update);
    f->last_update = time_added;
    double m = (double)measurement;
    double r = (MAX_ERROR_SCALE * (double)max_error) * (MAX_ERROR_SCALE * (double)max_error);
    if (f->count == 0) {
        f->offset = m; f->p_oo = r; f->drift = 0; f->count = 1;
        return 1;
    }
    if (f->count == 1) {
        f->drift = (m - f->offset) / dt;
        f->p_dd = (f->p_oo + r) / (dt * dt);
        f->offset = m; f->p_oo = r; f->count = 2;
        return 1;
    }
    double offset_p = f->offset + f->drift * dt;
    double p_oo_p = f->p_oo + 2 * f->p_od * dt + f->p_dd * dt * dt + PROCESS_STD_DEV * PROCESS_STD_DEV * dt;
    double p_od_p = f->p_od + f->p_dd * dt;
    double p_dd_p = f->p_dd + DRIFT_PROCESS_STD_DEV * DRIFT_PROCESS_STD_DEV * dt;
    double y = m - offset_p;
    if (f->count < MIN_SAMPLES) {
        f->count++;
    } else if (fabs(y) > ADAPTIVE_CUTOFF * (double)max_error) {
        double k = FORGET_FACTOR * FORGET_FACTOR;
        p_oo_p *= k; p_od_p *= k; p_dd_p *= k;
    }
    double s = p_oo_p + r;
    double k_o = p_oo_p / s, k_d = p_od_p / s;
    f->offset = offset_p + k_o * y;
    f->drift = f->drift + k_d * y;
    f->p_oo = p_oo_p - k_o * p_oo_p;
    f->p_od = p_od_p - k_d * p_oo_p;
    f->p_dd = p_dd_p - k_d * p_od_p;
    f->use_drift = f->drift * f->drift > DRIFT_SIGNIFICANCE * DRIFT_SIGNIFICANCE * f->p_dd;
    return 1;
}

// ---- snapshot ------------------------------------------------------------------
void ss_clock_publish(ss_clock *c, const ss_time_filter *f) {
    __atomic_add_fetch(&c->seq, 1, __ATOMIC_ACQ_REL);           // odd: writing
    c->s.offset = f->offset;
    c->s.drift = f->use_drift ? f->drift : 0;
    c->s.last_update = f->last_update;
    c->s.count = f->count;
    c->s.error_us = f->count ? sqrt(f->p_oo) : INFINITY;
    __atomic_add_fetch(&c->seq, 1, __ATOMIC_ACQ_REL);           // even: stable
}

void ss_clock_clear(ss_clock *c) {
    ss_time_filter f;
    ss_tf_reset(&f);
    ss_clock_publish(c, &f);
}

void ss_clock_read(const ss_clock *c, ss_clock_snapshot *out) {
    for (;;) {
        uint32_t a = __atomic_load_n(&c->seq, __ATOMIC_ACQUIRE);
        if (a & 1) continue;
        *out = c->s;
        __atomic_thread_fence(__ATOMIC_ACQUIRE);
        if (__atomic_load_n(&c->seq, __ATOMIC_ACQUIRE) == a) return;
    }
}

// round(): halves away from zero, as the spec asks.
int64_t ss_server_time(const ss_clock_snapshot *s, int64_t t) {
    return t + (int64_t)llround(s->offset + s->drift * (double)(t - s->last_update));
}

int64_t ss_client_time(const ss_clock_snapshot *s, int64_t t) {
    return (int64_t)llround(((double)t - s->offset + s->drift * (double)s->last_update) / (1.0 + s->drift));
}

double ss_server_time_f(const ss_clock_snapshot *s, double t) {
    return t + s->offset + s->drift * (t - (double)s->last_update);
}

// ---- local clock ----------------------------------------------------------------
static double g_us_per_tick;

static double us_per_tick(void) {
    if (g_us_per_tick == 0) {
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        g_us_per_tick = (double)tb.numer / (double)tb.denom / 1000.0;
    }
    return g_us_per_tick;
}

int64_t ss_host_to_us(uint64_t host) { return (int64_t)((double)host * us_per_tick()); }
int64_t ss_now_us(void) { return ss_host_to_us(mach_absolute_time()); }
