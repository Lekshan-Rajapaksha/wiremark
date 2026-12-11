#include <errno.h>
#include <limits.h>
#include <libproc.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/resource.h>
#include <time.h>

static long positive_number(const char *text, long maximum) {
    char *end;
    errno = 0;
    long value = strtol(text, &end, 10);
    return errno == 0 && *end == '\0' && value > 0 && value <= maximum ? value : 0;
}

static double elapsed_seconds(struct timespec start, struct timespec end) {
    return (double)(end.tv_sec - start.tv_sec) + (double)(end.tv_nsec - start.tv_nsec) / 1e9;
}

static uint64_t cpu_energy_nj(int pid) {
#ifdef RUSAGE_INFO_V6
    struct rusage_info_v6 usage;
    if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&usage) == 0) {
        return usage.ri_energy_nj;
    }
#endif
    (void)pid;
    return 0;
}

int main(int argc, char **argv) {
    long pid = argc == 3 ? positive_number(argv[1], INT_MAX) : 0;
    long seconds = argc == 3 ? positive_number(argv[2], 3600) : 0;
    if (!pid || !seconds) {
        fprintf(stderr, "Usage: %s <Wiremark PID> <seconds, 1–3600>\n", argv[0]);
        return 2;
    }

    struct rusage_info_v1 first, last;
    struct timespec start, end, remaining = { .tv_sec = seconds };
    if (proc_pid_rusage((int)pid, RUSAGE_INFO_V1, (rusage_info_t *)&first) != 0 ||
        clock_gettime(CLOCK_MONOTONIC, &start) != 0) {
        perror("Reading initial process usage");
        return 1;
    }
    const uint64_t first_energy = cpu_energy_nj((int)pid);
    while (nanosleep(&remaining, &remaining) != 0) {
        if (errno != EINTR) {
            perror("Waiting for the measurement interval");
            return 1;
        }
    }
    if (proc_pid_rusage((int)pid, RUSAGE_INFO_V1, (rusage_info_t *)&last) != 0 ||
        clock_gettime(CLOCK_MONOTONIC, &end) != 0) {
        perror("Reading final process usage");
        return 1;
    }
    if (first.ri_proc_start_abstime != last.ri_proc_start_abstime) {
        fputs("The process changed during the measurement.\n", stderr);
        return 1;
    }

    const double elapsed = elapsed_seconds(start, end);
    const double app_cpu = (double)((last.ri_user_time - first.ri_user_time) +
                                   (last.ri_system_time - first.ri_system_time)) / 1e9;
    const double child_cpu = (double)((last.ri_child_user_time - first.ri_child_user_time) +
                                     (last.ri_child_system_time - first.ri_child_system_time)) / 1e9;
    const uint64_t wakeups = (last.ri_pkg_idle_wkups - first.ri_pkg_idle_wkups) +
                             (last.ri_child_pkg_idle_wkups - first.ri_child_pkg_idle_wkups);
    const uint64_t last_energy = cpu_energy_nj((int)pid);
    printf("Seconds,Wiremark CPU %%,Exited child CPU %%,Combined CPU %%,Package idle wakeups/min,Physical memory MiB,Wiremark CPU power mW\n");
    printf("%.2f,%.3f,%.3f,%.3f,%.2f,%.1f,", elapsed, 100 * app_cpu / elapsed,
           100 * child_cpu / elapsed, 100 * (app_cpu + child_cpu) / elapsed,
           60 * (double)wakeups / elapsed, (double)last.ri_phys_footprint / (1024 * 1024));
    if (first_energy > 0 && last_energy >= first_energy) {
        printf("%.3f", (double)(last_energy - first_energy) / (elapsed * 1e6));
    }
    putchar('\n');
    return 0;
}
