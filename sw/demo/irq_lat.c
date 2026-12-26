// irq_lat.c - timer interrupt wakeup latency / jitter test for the rv_soc
// Linux demo suite.  Sleeps with absolute CLOCK_MONOTONIC clock_nanosleep at
// a fixed period and measures how late the process wakes up relative to the
// deadline (timer IRQ delivery + scheduler + syscall return).
// Usage: irq_lat [--quick]
#define _POSIX_C_SOURCE 200809L
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static int cmp_i64(const void *a, const void *b)
{
    int64_t x = *(const int64_t *)a, y = *(const int64_t *)b;
    return (x > y) - (x < y);
}

static void add_ns(struct timespec *ts, int64_t ns)
{
    ts->tv_nsec += ns;
    while (ts->tv_nsec >= 1000000000L) {
        ts->tv_nsec -= 1000000000L;
        ts->tv_sec++;
    }
}

static int64_t diff_ns(const struct timespec *a, const struct timespec *b)
{
    return (int64_t)(a->tv_sec - b->tv_sec) * 1000000000LL +
           (int64_t)(a->tv_nsec - b->tv_nsec);
}

int main(int argc, char **argv)
{
    int quick = 0;
    for (int i = 1; i < argc; i++)
        if (!strcmp(argv[i], "--quick") || !strcmp(argv[i], "-q"))
            quick = 1;

    // Period must be much larger than the per-iteration overhead (syscalls,
    // printf at the end) at 33 MHz; 1 ms is too tight for this CPU and makes
    // absolute deadlines fall behind.
    const int64_t period_ns = quick ? 5000000LL : 10000000LL; // 5 ms / 10 ms
    int n = quick ? 100 : 500;
    int warm = quick ? 10 : 20;
    int64_t *lat = calloc((size_t)n, sizeof(int64_t));
    if (!lat) return 1;

    struct timespec next;
    clock_gettime(CLOCK_MONOTONIC, &next);

    // warm-up: let the timer/hrtimer path settle
    for (int i = 0; i < warm; i++) {
        add_ns(&next, period_ns);
        clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &next, NULL);
    }

    printf("irq_lat: %s mode (%d samples, period %lld ms)\n",
           quick ? "quick" : "full", n, (long long)(period_ns / 1000000));
    clock_gettime(CLOCK_MONOTONIC, &next);
    int missed = 0, cnt = 0;
    for (int i = 0; i < n; i++) {
        add_ns(&next, period_ns);
        clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &next, NULL);
        struct timespec now;
        clock_gettime(CLOCK_MONOTONIC, &now);
        int64_t late = diff_ns(&now, &next);
        if (late > period_ns) {
            // Deadline missed (CPU too slow / preempted): re-anchor instead
            // of accumulating the slip, and do not count this sample.
            missed++;
            next = now;
        } else {
            lat[cnt++] = late;
        }
    }
    if (cnt == 0) cnt = 1;

    int64_t sum = 0, mn = lat[0], mx = lat[0];
    for (int i = 0; i < cnt; i++) {
        if (lat[i] < mn) mn = lat[i];
        if (lat[i] > mx) mx = lat[i];
        sum += lat[i];
    }
    qsort(lat, (size_t)cnt, sizeof(int64_t), cmp_i64);
    int64_t p50 = lat[cnt / 2];
    int64_t p99 = lat[(cnt * 99) / 100 < cnt ? (cnt * 99) / 100 : cnt - 1];

    printf("irq_lat: min=%.1f us avg=%.1f us p50=%.1f us p99=%.1f us max=%.1f us missed=%d\n",
           (double)mn / 1000.0, (double)sum / (double)cnt / 1000.0,
           (double)p50 / 1000.0, (double)p99 / 1000.0, (double)mx / 1000.0,
           missed);
    int ok = (missed == 0 && mx >= 0 && mx < 20000000LL);
    printf("irq_lat: %s\n", ok ? "PASS" : "FAIL");
    free(lat);
    return ok ? 0 : 1;
}
