// rvbench.c - deterministic integer CPU benchmark for the rv_soc Linux demo
// suite.  All workloads are fixed (checksums printed so results can be
// compared across builds).  Usage: rvbench [--quick]
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

static double now_s(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static uint32_t sieve(int n)
{
    uint8_t *s = calloc((size_t)n + 1, 1);
    if (!s) return 0;
    int count = 0;
    uint64_t sum = 0;
    for (int i = 2; i <= n; i++) {
        if (!s[i]) {
            count++;
            sum += (uint64_t)i;
            for (int j = i + i; j <= n; j += i)
                s[j] = 1;
        }
    }
    free(s);
    printf("  sieve(%d): primes=%d sum=%llu\n", n, count,
           (unsigned long long)sum);
    return (uint32_t)count;
}

#define MAXN 96
static int A[MAXN][MAXN], B[MAXN][MAXN], C[MAXN][MAXN];

static uint32_t matmul(int n)
{
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++) {
            A[i][j] = (i * 31 + j * 17 + 7) & 0xff;
            B[i][j] = (i * 13 + j * 29 + 3) & 0xff;
            C[i][j] = 0;
        }
    for (int i = 0; i < n; i++)
        for (int k = 0; k < n; k++) {
            int a = A[i][k];
            for (int j = 0; j < n; j++)
                C[i][j] += a * B[k][j];
        }
    uint32_t sum = 0;
    for (int i = 0; i < n; i++)
        for (int j = 0; j < n; j++)
            sum += (uint32_t)C[i][j];
    printf("  matmul(%dx%d): checksum=%08x\n", n, n, sum);
    return sum;
}

static uint32_t crc32_buf(const uint8_t *p, size_t n)
{
    uint32_t crc = ~0u;
    for (size_t i = 0; i < n; i++) {
        crc ^= p[i];
        for (int b = 0; b < 8; b++)
            crc = (crc >> 1) ^ (0xEDB88320u & (uint32_t)(-(int32_t)(crc & 1)));
    }
    return ~crc;
}

static uint32_t crc_test(size_t n)
{
    uint8_t *buf = malloc(n);
    if (!buf) return 0;
    uint32_t x = 0x12345678u;
    for (size_t i = 0; i < n; i++) {
        x = x * 1664525u + 1013904223u;
        buf[i] = (uint8_t)(x >> 24);
    }
    uint32_t c1 = crc32_buf(buf, n);
    uint32_t c2 = crc32_buf(buf, n);
    free(buf);
    printf("  crc32(%zu B): crc=%08x (repeat=%08x %s)\n", n, c1, c2,
           c1 == c2 ? "OK" : "MISMATCH");
    return c1;
}

static uint32_t divmod_test(int n)
{
    uint32_t acc = 0;
    for (uint32_t i = 1; i <= (uint32_t)n; i++) {
        uint32_t a = i * 2654435761u;
        acc += a / (i | 1u);
        acc ^= a % (i + 3u);
    }
    printf("  divmod(%d): checksum=%08x\n", n, acc);
    return acc;
}

int main(int argc, char **argv)
{
    int quick = 0;
    for (int i = 1; i < argc; i++)
        if (!strcmp(argv[i], "--quick") || !strcmp(argv[i], "-q"))
            quick = 1;

    int n_sieve = quick ? 30000 : 200000;
    int n_mat   = quick ? 32 : 64;
    size_t n_crc = quick ? 32768 : 262144;
    int n_div   = quick ? 10000 : 80000;

    printf("rvbench: %s mode\n", quick ? "quick" : "full");
    double t0 = now_s();

    double t = now_s();
    sieve(n_sieve);
    double d_sieve = now_s() - t;

    t = now_s();
    matmul(n_mat);
    double d_mat = now_s() - t;

    t = now_s();
    crc_test(n_crc);
    double d_crc = now_s() - t;

    t = now_s();
    divmod_test(n_div);
    double d_div = now_s() - t;

    double total = now_s() - t0;
    printf("rvbench: sieve=%.3fs matmul=%.3fs crc=%.3fs divmod=%.3fs total=%.3fs\n",
           d_sieve, d_mat, d_crc, d_div, total);
    if (total > 0.0)
        printf("rvbench: approx %.2f M simple-ops/s (workload-weighted)\n",
               (double)(n_sieve + (long)n_mat * n_mat * n_mat +
                        (long)n_crc * 8 + n_div * 8) / (total * 1e6));
    return 0;
}
