// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Braden Bowdish
// Faster loading (FO3_FAST_LOAD=0 turns both off).
// 1. Prefetch: at startup, background threads read the game's archives (Data/*.bsa) and the active masters and
//    plugins once, in parallel, while the intro video and the main menu play, so the game's own reads during
//    loading come from memory. Apple Silicon storage reads several GB/s with parallel requests; the game itself reads
//    one file at a time. Capped at a quarter of the Mac's memory; macOS keeps what fits in its file cache.
// 2. Waits: the task thread polls with Sleep(50) while it catches up; that poll now sleeps 1 ms (hooks.txt), so the
//    load continues as soon as the condition clears.
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#include <pthread.h>
#include <pthread/qos.h>
#include <sys/stat.h>
#include <sys/mman.h>
#include <sys/sysctl.h>
#include <time.h>
#include "rt32.h"
#include "cpu32.h"

static int fast_load_on(void) {
    static int on = -1;
    if (on < 0) {
        const char *e = getenv("FO3_FAST_LOAD");
        on = !e || *e != '0';
    }
    return on;
}

static int env_on(const char *k) {
    const char *e = getenv(k);
    return !e || *e != '0';
}
int fo3_short_sleep_on(void) {   // hooks.txt, at "call Sleep"
    static int on = -1;
    if (on < 0) on = fast_load_on() && env_on("FO3_FAST_WAITS");
    return on;
}

#define NTHREADS 4
#define CHUNK (8u << 20)
static char **files;
static int nfiles, next_file;
static long long budget, done_bytes;
static pthread_mutex_t mu = PTHREAD_MUTEX_INITIALIZER;
static double t0;
static double now(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec / 1e9;
}

static void *prefetch_thread(void *arg) {
    (void)arg;
    pthread_set_qos_class_self_np(QOS_CLASS_UTILITY, 0);
    char *buf = malloc(CHUNK);
    for (;;) {
        pthread_mutex_lock(&mu);
        if (next_file >= nfiles || done_bytes >= budget) {
            pthread_mutex_unlock(&mu);
            break;
        }
        const char *p = files[next_file++];
        pthread_mutex_unlock(&mu);
        int fd = open(p, O_RDONLY);
        if (fd < 0) continue;
        struct stat st;
        if (fstat(fd, &st) || st.st_size <= 0) {
            close(fd);
            continue;
        }
        // only what isn't in memory already: a warm file cache (the game ran recently) makes this a no-op
        void *map = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_SHARED, fd, 0);
        size_t pg = (size_t)getpagesize(), npg = ((size_t)st.st_size + pg - 1) / pg;
        char *res = map != MAP_FAILED ? calloc(npg, 1) : NULL;
        if (res && mincore(map, (size_t)st.st_size, res)) {
            free(res);
            res = NULL;
        }
        for (off_t off = 0; off < st.st_size; off += CHUNK) {
            size_t n = (size_t)(st.st_size - off < CHUNK ? st.st_size - off : CHUNK);
            if (res) {   // skip chunks that are fully resident
                size_t a = (size_t)off / pg, b = ((size_t)off + n + pg - 1) / pg, k = a;
                while (k < b && (res[k] & 1))
                    k++;
                if (k == b) continue;
            }
            ssize_t r = pread(fd, buf, n, off);
            if (r <= 0) break;
            pthread_mutex_lock(&mu);
            done_bytes += r;
            int over = done_bytes >= budget;
            pthread_mutex_unlock(&mu);
            if (over) break;
        }
        free(res);
        if (map != MAP_FAILED) munmap(map, (size_t)st.st_size);
        close(fd);
    }
    free(buf);
    pthread_mutex_lock(&mu);
    static int left = NTHREADS;
    if (--left == 0)
        rt_log("[fastload] prefetched %d files, %.0f MB in %.1f s", next_file, done_bytes / 1048576.0, now() - t0);
    pthread_mutex_unlock(&mu);
    return NULL;
}

static void add(const char *dir, const char *name) {
    files = realloc(files, sizeof *files * (size_t)(nfiles + 1));
    size_t n = strlen(dir) + strlen(name) + 2;
    files[nfiles] = malloc(n);
    snprintf(files[nfiles++], n, "%s/%s", dir, name);
}
static int ends(const char *s, const char *ext) {
    size_t a = strlen(s), b = strlen(ext);
    return a > b && !strcasecmp(s + a - b, ext);
}

void fo3_fastload_start(void) {
    if (!fast_load_on() || !env_on("FO3_PREFETCH")) return;
    char data[1200];
    snprintf(data, sizeof data, "%s/Data", rt_game_dir);
    DIR *d = opendir(data);
    if (!d) return;
    // active plugins: plugins.txt (Local AppData\Fallout3); masters always
    char ptxt[1200];
    snprintf(ptxt, sizeof ptxt, "%s/Fallout3/plugins.txt", rt_data_dir);
    char *active = NULL;
    {
        FILE *f = fopen(ptxt, "rb");
        if (f) {
            fseek(f, 0, SEEK_END);
            long n = ftell(f);
            rewind(f);
            active = calloc(1, (size_t)n + 1);
            fread(active, 1, (size_t)n, f);
            fclose(f);
        }
    }
    struct dirent *de;
    while ((de = readdir(d))) {
        const char *n = de->d_name;
        if (ends(n, ".bsa") || ends(n, ".esm"))
            add(data, n);
        else if (ends(n, ".esp") && active && strcasestr(active, n))
            add(data, n);
    }
    closedir(d);
    free(active);
    // the masters and plugins first (small, read first at load), then the archives
    for (int i = 0, j = 0; i < nfiles; i++)
        if (!ends(files[i], ".bsa")) {
            char *t = files[i];
            files[i] = files[j];
            files[j++] = t;
        }
    uint64_t mem = 0;
    size_t ml = sizeof mem;
    sysctlbyname("hw.memsize", &mem, &ml, NULL, 0);
    budget = mem ? (long long)(mem / 4) : (4ll << 30);
    t0 = now();
    for (int i = 0; i < NTHREADS; i++) {
        pthread_t t;
        pthread_create(&t, NULL, prefetch_thread, NULL);
        pthread_detach(t);
    }
    rt_log("[fastload] prefetching %d files (up to %lld MB)", nfiles, budget >> 20);
}
