#define _QNX_SOURCE
#include <devctl.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/neutrino.h>
#include <sys/procfs.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <time.h>
#include <unistd.h>

enum state { OK, WARNING, CRITICAL };
static const char *const states[] = {"OK", "WARNING", "CRITICAL"};
static volatile sig_atomic_t stopped;

struct config {
    long interval_ms, count;
    double cpu_warn, cpu_crit, disk_warn, disk_crit;
    const char *evidence_dir;
    long evidence_bytes;
};

struct cpu_snapshot {
    long cores;
    uint64_t idle_ns;
    struct timespec time;
};

struct measurement {
    double value;
    int error;
};

static void stop(int signal_number)
{
    (void)signal_number;
    stopped = 1;
}

static int integer(const char *text, long min, long max, long *result)
{
    char *end;
    errno = 0;
    const long value = strtol(text, &end, 10);
    if (errno || end == text || *end || value < min || value > max)
        return 0;
    *result = value;
    return 1;
}

static int threshold(const char *text, double *result)
{
    char *end;
    errno = 0;
    const double value = strtod(text, &end);
    if (errno || end == text || *end || !(value >= 0 && value <= 100))
        return 0;
    *result = value;
    return 1;
}

static int configure(int argc, char **argv, struct config *config)
{
    for (int i = 1; i < argc; i += 2) {
        const char *key = argv[i];
        if (argc - i < 2)
            return 0;
        const char *value = argv[i + 1];
        int valid = 0;
        if (!strcmp(key, "--interval-ms"))
            valid = integer(value, 1, 3600000, &config->interval_ms);
        else if (!strcmp(key, "--count"))
            valid = integer(value, 1, LONG_MAX, &config->count);
        else if (!strcmp(key, "--cpu-warning"))
            valid = threshold(value, &config->cpu_warn);
        else if (!strcmp(key, "--cpu-critical"))
            valid = threshold(value, &config->cpu_crit);
        else if (!strcmp(key, "--disk-warning"))
            valid = threshold(value, &config->disk_warn);
        else if (!strcmp(key, "--disk-critical"))
            valid = threshold(value, &config->disk_crit);
        else if (!strcmp(key, "--evidence-dir")) {
            config->evidence_dir = value;
            valid = *value != '\0';
        } else if (!strcmp(key, "--evidence-bytes"))
            valid = integer(value, 512, 16 * 1024 * 1024, &config->evidence_bytes);
        if (!valid)
            return 0;
    }
    return config->cpu_warn < config->cpu_crit && config->disk_crit < config->disk_warn;
}

static struct measurement disk_blocks(uintmax_t available, uintmax_t total)
{
    if (total == 0 || available > total)
        return (struct measurement){0, EIO};
    return (struct measurement){100.0L * available / total, 0};
}

#ifndef INSPECTOR_TEST_FIXTURES
static int cpu_snapshot(struct cpu_snapshot *snapshot)
{
    errno = 0;
    const long cores = sysconf(_SC_NPROCESSORS_ONLN);
    if (cores < 1 || cores >= INT_MAX)
        return errno ? errno : EIO;

    const int fd = open("/proc/1/as", O_RDONLY);
    if (fd < 0)
        return errno;

    uint64_t idle_ns = 0;
    int error = 0;
    for (int tid = 1; tid <= cores; ++tid) {
        procfs_status thread = {0};
        thread.tid = tid;
        error = devctl(fd, DCMD_PROC_TIDSTATUS, &thread, sizeof(thread), NULL);
        if (error)
            break;
        // The per-CPU idle threads are the initial threads of procnto.
        if (thread.tid != tid || thread.priority != 0) {
            error = EIO;
            break;
        }
        const int clock = ClockId(1, tid);
        uint64_t runtime;
        if (clock == -1 || ClockTime(clock, NULL, &runtime) == -1) {
            error = errno;
            break;
        }
        if (UINT64_MAX - idle_ns < runtime) {
            error = EOVERFLOW;
            break;
        }
        idle_ns += runtime;
    }
    close(fd);
    if (error)
        return error;
    if (clock_gettime(CLOCK_MONOTONIC, &snapshot->time) == -1)
        return errno;
    snapshot->cores = cores;
    snapshot->idle_ns = idle_ns;
    return 0;
}

static struct measurement read_disk(void)
{
    struct statvfs storage;
    if (statvfs("/data", &storage) == -1)
        return (struct measurement){0, errno};
    return disk_blocks(storage.f_bavail, storage.f_blocks);
}
#else
static unsigned fixture_index;
static uint64_t fixture_tail;

static int cpu_snapshot(struct cpu_snapshot *snapshot)
{
    static const uint64_t idle_seconds[] = {0, 90, 110, 115, 205, 295, 385, 475, 565, 655, 745};
    const unsigned index = fixture_index;
    if (index == 8)
        return EIO;
    *snapshot = (struct cpu_snapshot){1, (idle_seconds[index] + 90 * fixture_tail) * UINT64_C(1000000000),
                                      {(time_t)(index + fixture_tail) * 100, 0}};
    return 0;
}

static struct measurement read_disk(void)
{
    static const unsigned available[] = {5000, 5000, 5000, 1500, 1500, 499,
                                         1500, 1500, 1500, 1500, 1500};
    if (fixture_index == 8)
        return (struct measurement){0, ENOENT};
    return disk_blocks(available[fixture_index], 10000);
}
#endif

static struct measurement cpu_usage(struct cpu_snapshot previous, int previous_error,
                                    struct cpu_snapshot current, int current_error)
{
    if (current_error || previous_error)
        return (struct measurement){0, current_error ? current_error : previous_error};
    const double elapsed_ns = 1e9 * (current.time.tv_sec - previous.time.tv_sec) +
                              current.time.tv_nsec - previous.time.tv_nsec;
    if (elapsed_ns <= 0 || previous.cores != current.cores || previous.idle_ns > current.idle_ns)
        return (struct measurement){0, EIO};
    const double idle_ratio = (current.idle_ns - previous.idle_ns) / (elapsed_ns * current.cores);
    // Small overshoots are possible because idle clocks are read sequentially.
    if (idle_ratio > 1.05)
        return (struct measurement){0, EIO};
    return (struct measurement){idle_ratio >= 1 ? 0 : 100 - 100 * idle_ratio, 0};
}

static const char *metric_json(struct measurement metric, char buffer[32])
{
    if (metric.error)
        return "null";
    snprintf(buffer, 32, "%.10g", metric.value);
    return buffer;
}


#define ACTIVE "evidence.jsonl"
#define ARCHIVE "evidence.previous.jsonl"
#define RECORD_SIZE 512

struct evidence {
    int directory, lock, file;
    off_t size, limit;
    char run_id[33];
};

static int open_private_file(int dir, const char *name, int flags, struct stat *info)
{
    const int fd = openat(dir, name, flags | O_NOFOLLOW | O_NONBLOCK, 0600);
    if (fd < 0)
        return -1;
    if (fstat(fd, info) == -1) {
        const int error = errno;
        close(fd);
        errno = error;
        return -1;
    }
    if (!S_ISREG(info->st_mode) || info->st_uid != geteuid() ||
        info->st_nlink != 1 || (info->st_mode & 0777) != 0600) {
        close(fd);
        errno = EPERM;
        return -1;
    }
    return fd;
}

static int open_active(struct evidence *log)
{
    struct stat info;
    log->file = open_private_file(log->directory, ACTIVE, O_RDWR | O_APPEND | O_CREAT, &info);
    if (log->file < 0)
        return -1;
    log->size = info.st_size;
    if (log->size > log->limit) {
        errno = EFBIG;
        return -1;
    }
    // A crash mid-write can leave one incomplete record at the end.
    if (log->size) {
        char tail[RECORD_SIZE];
        const size_t length = log->size < RECORD_SIZE ? (size_t)log->size : RECORD_SIZE;
        const ssize_t n = pread(log->file, tail, length, log->size - length);
        if (n != (ssize_t)length) {
            if (n >= 0)
                errno = EIO;
            return -1;
        }
        size_t complete = length;
        while (complete && tail[complete - 1] != '\n')
            --complete;
        if (!complete && log->size >= RECORD_SIZE) {
            errno = EINVAL;
            return -1;
        }
        if (complete != length) {
            log->size -= length - complete;
            if (ftruncate(log->file, log->size) == -1 || fsync(log->file) == -1)
                return -1;
        }
    }
    return 0;
}

static int init_evidence(struct evidence *log, const struct config *settings)
{
    char path[PATH_MAX];
    const size_t length = strlen(settings->evidence_dir);
    if (length >= sizeof(path)) {
        errno = ENAMETOOLONG;
        return -1;
    }
    memcpy(path, settings->evidence_dir, length + 1);
    size_t end = length;
    while (end > 1 && path[end - 1] == '/')
        path[--end] = '\0';
    if (mkdir(path, 0700) == -1 && errno != EEXIST)
        return -1;
    log->directory = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
    if (log->directory < 0)
        return -1;
    struct stat info;
    if (fstat(log->directory, &info) == -1)
        return -1;
    if (info.st_uid != geteuid() || (info.st_mode & 0777) != 0700) {
        errno = EPERM;
        return -1;
    }

    log->lock = open_private_file(log->directory, ".writer.lock", O_RDWR | O_CREAT, &info);
    if (log->lock < 0)
        return -1;
    struct flock lock = {.l_type = F_WRLCK, .l_whence = SEEK_SET};
    if (fcntl(log->lock, F_SETLK, &lock) == -1)
        return -1;

    const int archive = open_private_file(log->directory, ARCHIVE, O_RDONLY, &info);
    if (archive >= 0) {
        close(archive);
        if (info.st_size > log->limit) {
            errno = EFBIG;
            return -1;
        }
    } else if (errno != ENOENT) {
        return -1;
    }
    if (open_active(log) == -1)
        return -1;

    const int random = open("/dev/urandom", O_RDONLY);
    if (random < 0)
        return -1;
    unsigned char bytes[16];
    size_t collected = 0;
    while (collected < sizeof(bytes)) {
        const ssize_t n = read(random, bytes + collected, sizeof(bytes) - collected);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0) {
            const int error = n == 0 ? EIO : errno;
            close(random);
            errno = error;
            return -1;
        }
        collected += (size_t)n;
    }
    close(random);
    for (size_t i = 0; i < sizeof(bytes); ++i)
        snprintf(log->run_id + 2 * i, 3, "%02x", (unsigned)bytes[i]);
    return 0;
}

static int record_evidence(struct evidence *log, const char *line, size_t length)
{
    if (log->size + (off_t)length > log->limit) {
        if (renameat(log->directory, ACTIVE, log->directory, ARCHIVE) == -1)
            return -1;
        close(log->file);
        if (open_active(log) == -1)
            return -1;
    }
    const ssize_t n = write(log->file, line, length);
    if (n != (ssize_t)length) {
        if (n > 0) {
            if (ftruncate(log->file, log->size) == -1 || fsync(log->file) == -1)
                return -1;
        }
        if (n >= 0)
            errno = EIO;
        return -1;
    }
    log->size += (off_t)length;
    return fsync(log->file);
}

static int emit(struct evidence *log, unsigned long sample, struct measurement cpu, struct measurement disk,
                enum state state, int previous, const char *reason)
{
    const time_t now = time(NULL);
    struct tm utc;
    char timestamp[32], cpu_text[32], disk_text[32];
    if (now == (time_t)-1 || !gmtime_r(&now, &utc) ||
        !strftime(timestamp, sizeof(timestamp), "%Y-%m-%dT%H:%M:%SZ", &utc)) {
        fputs("Unable to obtain UTC timestamp\n", stderr);
        return 0;
    }

#ifdef INSPECTOR_TEST_FIXTURES
    const char *source = "fixture";
#else
    const char *source = "live";
#endif
    if (printf("{\"type\":\"sample\",\"timestamp\":\"%s\",\"sample\":%lu,"
               "\"source\":\"%s\",\"cpu_pct\":%s,\"data_free_pct\":%s,"
               "\"cpu_errno\":%d,\"data_errno\":%d,\"state\":\"%s\",\"reason\":\"%s\"}\n",
               timestamp, sample, source, metric_json(cpu, cpu_text), metric_json(disk, disk_text),
               cpu.error, disk.error, states[state], reason) < 0)
        return 0;
    if (previous >= 0 && previous != (int)state) {
        char alert[RECORD_SIZE];
        const int length = snprintf(alert, sizeof(alert),
            "{\"type\":\"alert\",\"timestamp\":\"%s\",\"sample\":%lu,\"source\":\"%s\","
            "\"event_id\":\"%s-%lu\",\"previous\":\"%s\",\"state\":\"%s\",\"reason\":\"%s\","
            "\"cpu_pct\":%s,\"data_free_pct\":%s,\"cpu_errno\":%d,\"data_errno\":%d}\n",
            timestamp, sample, source, log->run_id, sample, states[previous], states[state],
            reason, metric_json(cpu, cpu_text), metric_json(disk, disk_text), cpu.error, disk.error);
        if (length < 0 || (size_t)length >= sizeof(alert))
            return 0;
        if ((previous == CRITICAL || state == CRITICAL) &&
            record_evidence(log, alert, (size_t)length) == -1) {
            perror("record evidence");
            // Keep the alert available on stdout and fail the run visibly.
            fputs(alert, stdout);
            fflush(stdout);
            return 0;
        }
        if (fputs(alert, stdout) == EOF)
            return 0;
    }
    return fflush(stdout) == 0;
}

int main(int argc, char **argv)
{
    struct config settings = {1000, 0, 80, 95, 15, 5, "mehecske-evidence", 65536};
    const int help = argc == 2 && !strcmp(argv[1], "--help");
    if (help || !configure(argc, argv, &settings)) {
        fprintf(help ? stdout : stderr,
                "Usage: %s [--interval-ms 1000] [--count N] [--cpu-warning 80]"
                " [--cpu-critical 95] [--disk-warning 15] [--disk-critical 5]"
                " [--evidence-dir mehecske-evidence] [--evidence-bytes 65536]\n", argv[0]);
        return help ? 0 : 2;
    }

    struct sigaction action = {0};
    action.sa_handler = stop;
    sigemptyset(&action.sa_mask);
    if (sigaction(SIGINT, &action, NULL) == -1 || sigaction(SIGTERM, &action, NULL) == -1 ||
        signal(SIGPIPE, SIG_IGN) == SIG_ERR) {
        perror("signal setup");
        return 2;
    }

    struct evidence log = {.limit = settings.evidence_bytes};
    if (init_evidence(&log, &settings) == -1) {
        perror("initialize evidence");
        return 2;
    }

    int previous_state = -1;
    int failed = 0;
    struct cpu_snapshot previous = {0};
    int previous_error = cpu_snapshot(&previous);
#ifdef INSPECTOR_TEST_FIXTURES
    if (settings.count == 0)
        settings.count = 10;
#endif
    for (unsigned long sample = 1;
         !stopped && (!settings.count || sample <= (unsigned long)settings.count); ++sample) {
        struct timespec delay = {settings.interval_ms / 1000,
                                 settings.interval_ms % 1000 * 1000000};
        while (!stopped && nanosleep(&delay, &delay) == -1) {
            if (errno != EINTR) {
                perror("nanosleep");
                return 2;
            }
        }
        if (stopped)
            break;

#ifdef INSPECTOR_TEST_FIXTURES
        if (fixture_index < 10)
            ++fixture_index;
        else
            ++fixture_tail;
#endif
        struct cpu_snapshot current = {0};
        const int current_error = cpu_snapshot(&current);
        const struct measurement cpu = cpu_usage(previous, previous_error, current, current_error);
        const struct measurement disk = read_disk();
        previous = current;
        previous_error = current_error;

        const enum state cpu_state = cpu.error || cpu.value >= settings.cpu_crit ? CRITICAL :
                                     cpu.value >= settings.cpu_warn ? WARNING : OK;
        const enum state disk_state = disk.error || disk.value < settings.disk_crit ? CRITICAL :
                                      disk.value < settings.disk_warn ? WARNING : OK;
        const enum state state = cpu_state > disk_state ? cpu_state : disk_state;
        const char *reason = cpu.error && disk.error ? "cpu_and_data_unavailable" :
                             cpu.error ? "cpu_unavailable" : disk.error ? "data_unavailable" :
                             state == OK ? "within_limits" :
                             cpu_state == disk_state ? "cpu_and_data_threshold" :
                             cpu_state > disk_state ? "cpu_threshold" : "data_threshold";
        if (!emit(&log, sample, cpu, disk, state, previous_state, reason)) {
            fputs("Unable to emit telemetry\n", stderr);
            return 2;
        }
        previous_state = state;
        failed |= cpu.error || disk.error;
    }
    return failed ? 2 : 0;
}
