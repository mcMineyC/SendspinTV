// The Sendspin time filter (spec: Clock Synchronization), a 2-D Kalman filter over
// clock offset and drift. All times are microseconds.
//
// The filter is updated on the network queue and read on the audio render thread, so
// conversions go through a snapshot published under a sequence lock: readers never
// block and never see a half-written state.

#ifndef SS_TIME_FILTER_H
#define SS_TIME_FILTER_H

#include <stdint.h>

typedef struct {
    double offset, drift, p_oo, p_od, p_dd;
    int64_t last_update;
    int count;
    int use_drift;
} ss_time_filter;

typedef struct {
    double offset, drift;      // drift is 0 unless use_drift
    int64_t last_update;
    int count;
    double error_us;           // sqrt(P_oo)
} ss_clock_snapshot;

typedef struct {
    volatile uint32_t seq;
    ss_clock_snapshot s;
} ss_clock;

void ss_tf_reset(ss_time_filter *f);
// Feeds one measurement; returns 1 if it was used.
int ss_tf_update(ss_time_filter *f, int64_t measurement, int64_t max_error, int64_t time_added);
void ss_tf_measure(int64_t t1, int64_t t2, int64_t t3, int64_t t4, int64_t *measurement, int64_t *max_error);

void ss_clock_publish(ss_clock *c, const ss_time_filter *f);
void ss_clock_clear(ss_clock *c);
void ss_clock_read(const ss_clock *c, ss_clock_snapshot *out);

int64_t ss_server_time(const ss_clock_snapshot *s, int64_t client_us);
int64_t ss_client_time(const ss_clock_snapshot *s, int64_t server_us);
// Fractional versions for the audio scheduler.
double ss_server_time_f(const ss_clock_snapshot *s, double client_us);

// The local monotonic clock in microseconds (mach_absolute_time).
int64_t ss_now_us(void);
int64_t ss_host_to_us(uint64_t host_time);

#endif
