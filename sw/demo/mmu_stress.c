// mmu_stress.c - Sv32 page-fault / mprotect / fork-COW stress test for the
// rv_soc Linux demo suite.  Usage: mmu_stress [--quick]
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/wait.h>

static double now_s(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static uint32_t pattern(size_t page, uint32_t salt)
{
    return (uint32_t)(page * 2654435761u) ^ salt;
}

static int fill_pages(uint32_t *base, size_t npages, uint32_t salt)
{
    for (size_t p = 0; p < npages; p++)
        base[p * 1024] = pattern(p, salt);
    return 0;
}

static int check_pages(uint32_t *base, size_t npages, uint32_t salt)
{
    for (size_t p = 0; p < npages; p++) {
        if (base[p * 1024] != pattern(p, salt)) {
            printf("  MISMATCH at page %zu: got %08x want %08x\n", p,
                   base[p * 1024], pattern(p, salt));
            return 1;
        }
    }
    return 0;
}

int main(int argc, char **argv)
{
    int quick = 0;
    for (int i = 1; i < argc; i++)
        if (!strcmp(argv[i], "--quick") || !strcmp(argv[i], "-q"))
            quick = 1;

    size_t mb = quick ? 1 : 4;
    size_t bytes = mb * 1024 * 1024;
    size_t npages = bytes / 4096;
    int prot_loops = quick ? 8 : 64;
    int nkids = quick ? 2 : 4;
    int errors = 0;

    printf("mmu_stress: %s mode (%zu MB = %zu pages, %d mprotect loops, %d forks)\n",
           quick ? "quick" : "full", mb, npages, prot_loops, nkids);
    double t0 = now_s();

    uint32_t *base = mmap(NULL, bytes, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (base == MAP_FAILED) {
        perror("mmap");
        return 1;
    }

    // 1. first touch: one minor fault per page
    double t = now_s();
    fill_pages(base, npages, 0xA5A5A5A5u);
    errors += check_pages(base, npages, 0xA5A5A5A5u);
    printf("  fault-in %zu pages: %.3fs\n", npages, now_s() - t);

    // 2. mprotect PROT_READ <-> PROT_READ|PROT_WRITE (TLB shootdowns)
    t = now_s();
    for (int i = 0; i < prot_loops; i++) {
        if (mprotect(base, bytes, PROT_READ) != 0) { perror("mprotect R"); errors++; break; }
        errors += check_pages(base, npages, 0xA5A5A5A5u);
        if (mprotect(base, bytes, PROT_READ | PROT_WRITE) != 0) { perror("mprotect RW"); errors++; break; }
        fill_pages(base, npages, 0xA5A5A5A5u);
    }
    errors += check_pages(base, npages, 0xA5A5A5A5u);
    printf("  mprotect x%d: %.3fs\n", prot_loops, now_s() - t);

    // 3. fork: child writes all pages (COW faults), parent keeps its data
    t = now_s();
    for (int k = 0; k < nkids; k++) {
        pid_t pid = fork();
        if (pid == 0) {
            uint32_t salt = 0x1000u + (uint32_t)k;
            fill_pages(base, npages, salt);
            int e = check_pages(base, npages, salt);
            _exit(e ? 1 : 0);
        } else if (pid < 0) {
            perror("fork");
            errors++;
        } else {
            int st = 0;
            if (waitpid(pid, &st, 0) != pid || !WIFEXITED(st) || WEXITSTATUS(st) != 0) {
                printf("  child %d failed (status=%04x)\n", k, (unsigned)st);
                errors++;
            }
        }
    }
    errors += check_pages(base, npages, 0xA5A5A5A5u);
    printf("  fork x%d COW: %.3fs\n", nkids, now_s() - t);

    munmap(base, bytes);
    printf("mmu_stress: %s (total %.3fs, errors=%d)\n",
           errors ? "FAIL" : "PASS", now_s() - t0, errors);
    return errors ? 1 : 0;
}
