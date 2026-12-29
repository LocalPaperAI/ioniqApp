/*
 * ioniqappd.c - Hardened static localhost HTTP/1.0 JSON daemon for Gen5W_L IONIQ Control.
 *
 * Listens ONLY on 127.0.0.1:8787 (override with -p PORT or IONIQAPP_PORT).
 * Bridges Qt 5.4 QML XMLHttpRequest calls from AppHomeScreen to ioniqapp-ctl.sh
 * running with root privileges, passing parameters strictly via environment variables
 * (never via shell interpolation).
 */
#define _GNU_SOURCE

#include <arpa/inet.h>
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define DEFAULT_PORT 8787
#define DEFAULT_CTL  "/rw_data/ioniqapp/bin/ioniqapp-ctl.sh"
#define MAX_REQ      8192
#define MAX_RESP     131072
#define MAX_SAVED    32768
#define MAX_FIELD    512
#define MAX_WORKERS  8

#define STATUS_FRESH_MS     1200
#define STATUS_FAST_MAX_MS  300000
#define SAVED_FRESH_MS      120000
#define WARM_STALE_GUARD_MS 15000

typedef struct {
    uint64_t gen;
    int      warming_status;
    int64_t  warming_status_since_ms;
    int      warming_saved;
    int64_t  warming_saved_since_ms;
    int64_t  status_ts_ms;
    size_t   status_len;
    char     status_json[MAX_RESP];
    int64_t  saved_ts_ms;
    size_t   saved_len;
    char     saved_json[MAX_SAVED];
} SharedCache;

static const char *g_ctl_path = DEFAULT_CTL;
static int g_mock_mode = 0;
static volatile sig_atomic_t g_sigchld_flag = 0;
static SharedCache *g_cache = NULL;
static int g_lock_fd = -1;
static int g_listen_fd = -1;
static int g_client_fd = -1;

static void on_sigchld(int sig) {
    (void)sig;
    g_sigchld_flag = 1;
}

static int64_t monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000 + (int64_t)(ts.tv_nsec / 1000000);
}

static void set_cloexec(int fd) {
    if (fd < 0) return;
    int fl = fcntl(fd, F_GETFD, 0);
    if (fl >= 0) fcntl(fd, F_SETFD, fl | FD_CLOEXEC);
}

static void close_fds_from(int min_fd) {
    DIR *d = opendir("/proc/self/fd");
    if (d) {
        int dfd = dirfd(d);
        struct dirent *de;
        while ((de = readdir(d)) != NULL) {
            if (de->d_name[0] < '0' || de->d_name[0] > '9') continue;
            int fd = atoi(de->d_name);
            if (fd >= min_fd && fd != dfd) {
                close(fd);
            }
        }
        closedir(d);
        return;
    }
    long maxfd = sysconf(_SC_OPEN_MAX);
    if (maxfd < 256) maxfd = 256;
    if (maxfd > 65536) maxfd = 65536;
    for (int fd = min_fd; fd < (int)maxfd; fd++) {
        close(fd);
    }
}

static int hex_val(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

static void url_decode(const char *src, size_t src_len, char *dst, size_t dst_cap) {
    size_t i = 0, o = 0;
    while (i < src_len && o + 1 < dst_cap) {
        if (src[i] == '%' && i + 2 < src_len) {
            int hi = hex_val((unsigned char)src[i + 1]);
            int lo = hex_val((unsigned char)src[i + 2]);
            if (hi >= 0 && lo >= 0) {
                char ch = (char)((hi << 4) | lo);
                if (ch != '\0' && ch != '\r' && ch != '\n') {
                    dst[o++] = ch;
                }
                i += 3;
                continue;
            }
        } else if (src[i] == '+') {
            dst[o++] = ' ';
            i++;
            continue;
        }
        if (src[i] != '\r' && src[i] != '\n') {
            dst[o++] = src[i];
        }
        i++;
    }
    dst[o] = '\0';
}

static int get_param(const char *qs, const char *key, char *out, size_t out_cap) {
    size_t klen = strlen(key);
    const char *p = qs;
    out[0] = '\0';
    if (!qs || !*qs) return 0;

    while (*p) {
        const char *amp = strchr(p, '&');
        size_t part_len = amp ? (size_t)(amp - p) : strlen(p);
        const char *eq = memchr(p, '=', part_len);
        if (eq) {
            size_t nlen = (size_t)(eq - p);
            if (nlen == klen && memcmp(p, key, klen) == 0) {
                url_decode(eq + 1, part_len - nlen - 1, out, out_cap);
                return 1;
            }
        }
        if (!amp) break;
        p = amp + 1;
    }
    return 0;
}

static void send_all(int fd, const char *buf, size_t len) {
    size_t sent = 0;
    while (sent < len) {
        ssize_t n = write(fd, buf + sent, len - sent);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        sent += (size_t)n;
    }
}

static void send_json_ex(int fd, int status_code, const char *status_text,
                         const char *body, int64_t cache_age_ms) {
    char hdr[640];
    size_t blen = strlen(body);
    int hlen;
    if (cache_age_ms >= 0) {
        hlen = snprintf(hdr, sizeof(hdr),
            "HTTP/1.0 %d %s\r\n"
            "Content-Type: application/json; charset=utf-8\r\n"
            "Content-Length: %zu\r\n"
            "X-Cache-Age-Ms: %lld\r\n"
            "Cache-Control: no-store\r\n"
            "Connection: close\r\n"
            "\r\n",
            status_code, status_text, blen, (long long)cache_age_ms);
    } else {
        hlen = snprintf(hdr, sizeof(hdr),
            "HTTP/1.0 %d %s\r\n"
            "Content-Type: application/json; charset=utf-8\r\n"
            "Content-Length: %zu\r\n"
            "Cache-Control: no-store\r\n"
            "Connection: close\r\n"
            "\r\n",
            status_code, status_text, blen);
    }
    if (hlen > 0) send_all(fd, hdr, (size_t)hlen);
    send_all(fd, body, blen);
}

static void send_json(int fd, int status_code, const char *status_text, const char *body) {
    send_json_ex(fd, status_code, status_text, body, -1);
}

static void cache_lock(void) {
    if (g_lock_fd < 0) return;
    struct flock fl;
    memset(&fl, 0, sizeof(fl));
    fl.l_type = F_WRLCK;
    fl.l_whence = SEEK_SET;
    while (fcntl(g_lock_fd, F_SETLKW, &fl) < 0 && errno == EINTR) {}
}

static void cache_unlock(void) {
    if (g_lock_fd < 0) return;
    struct flock fl;
    memset(&fl, 0, sizeof(fl));
    fl.l_type = F_UNLCK;
    fl.l_whence = SEEK_SET;
    while (fcntl(g_lock_fd, F_SETLK, &fl) < 0 && errno == EINTR) {}
}

static void cache_invalidate(int inv_status, int inv_saved) {
    if (!g_cache) return;
    cache_lock();
    g_cache->gen++;
    if (inv_status) {
        g_cache->status_ts_ms = 0;
        g_cache->status_len = 0;
        g_cache->status_json[0] = '\0';
    }
    if (inv_saved) {
        g_cache->saved_ts_ms = 0;
        g_cache->saved_len = 0;
        g_cache->saved_json[0] = '\0';
    }
    cache_unlock();
}

static void finish_client_socket(int cfd) {
    /* Graceful FIN + brief drain avoids Linux TCP RST dropping HTTP responses in Qt 5.4 */
    shutdown(cfd, SHUT_WR);
    struct pollfd pfd;
    pfd.fd = cfd;
    pfd.events = POLLIN;
    char drain[512];
    int64_t end_ms = monotonic_ms() + 100;
    for (;;) {
        int64_t rem = end_ms - monotonic_ms();
        if (rem <= 0) break;
        int rc = poll(&pfd, 1, (int)rem);
        if (rc <= 0) break;
        ssize_t n = read(cfd, drain, sizeof(drain));
        if (n <= 0) break;
    }
    close(cfd);
}

typedef enum {
    CTL_OK = 0,
    CTL_ERR = 1,
    CTL_TIMEOUT = 2,
    CTL_TRUNCATED = 3
} CtlResult;

static CtlResult run_ctl(const char *action, const char *ssid, const char *psk,
                         const char *use_saved, const char *extra, const char *lang,
                         char *out, size_t out_cap, int *exit_code_out) {
    if (out && out_cap > 0) out[0] = '\0';
    if (exit_code_out) *exit_code_out = -1;

    int pipefd[2];
    if (pipe(pipefd) != 0) return CTL_ERR;
    set_cloexec(pipefd[0]);
    set_cloexec(pipefd[1]);

    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return CTL_ERR;
    }

    if (pid == 0) {
        /* Own process group so timeout kills hung synchronous grandchildren too */
        setpgid(0, 0);
        signal(SIGPIPE, SIG_DFL);
        signal(SIGCHLD, SIG_DFL);

        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, STDIN_FILENO);
            dup2(devnull, STDERR_FILENO);
            if (devnull > 2) close(devnull);
        } else {
            close(STDIN_FILENO);
            close(STDERR_FILENO);
        }
        /* Close ALL inherited fds >= 3 (including client HTTP socket cfd!) */
        close_fds_from(3);

        setenv("PATH", "/usr/sbin:/sbin:/usr/bin:/bin", 1);
        setenv("IQ_ACTION", action ? action : "", 1);
        setenv("IQ_SSID", ssid ? ssid : "", 1);
        setenv("IQ_PSK", psk ? psk : "", 1);
        setenv("IQ_USE_SAVED", use_saved ? use_saved : "", 1);
        setenv("IQ_EXTRA", extra ? extra : "", 1);
        setenv("IQ_LANG", lang ? lang : "", 1);
        if (g_mock_mode) {
            setenv("IONIQAPP_MOCK", "1", 1);
        }

        char *argv[] = { "/bin/sh", (char *)g_ctl_path, (char *)action, NULL };
        execv("/bin/sh", argv);
        _exit(127);
    }

    /* Parent */
    setpgid(pid, pid);
    close(pipefd[1]);

    size_t total = 0;
    int truncated = 0;
    int timed_out = 0;
    int64_t timeout_ms = 30000;
    if (action) {
        if (strcmp(action, "wifi_connect") == 0) timeout_ms = 45000;
        else if (strcmp(action, "wifi_scan") == 0) timeout_ms = 20000;
        else if (strcmp(action, "carplay_live_on") == 0) timeout_ms = 35000;
        else if (strcmp(action, "logs_export") == 0) timeout_ms = 300000; /* CAN captures + DLT decoding on the Atom */
        else if (strcmp(action, "usb_run") == 0) timeout_ms = 15000;
        else if (strcmp(action, "bootlogo_set") == 0) timeout_ms = 45000;
    }
    int64_t deadline = monotonic_ms() + timeout_ms;
    char discard[1024];

    for (;;) {
        int64_t rem = deadline - monotonic_ms();
        if (rem <= 0) {
            timed_out = 1;
            break;
        }
        struct pollfd pfd;
        pfd.fd = pipefd[0];
        pfd.events = POLLIN;
        int rc = poll(&pfd, 1, (int)(rem > 1000 ? 1000 : rem));
        if (rc < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (rc == 0) continue;

        if (total + 1 < out_cap) {
            ssize_t n = read(pipefd[0], out + total, out_cap - 1 - total);
            if (n < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (n == 0) break;
            total += (size_t)n;
        } else {
            ssize_t n = read(pipefd[0], discard, sizeof(discard));
            if (n < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (n == 0) break;
            truncated = 1;
        }
    }
    close(pipefd[0]);
    out[total] = '\0';

    int status = 0;
    int reaped = 0;
    if (timed_out) {
        /* Graceful SIGTERM to entire process group so shell traps clean up locks */
        kill(-pid, SIGTERM);
        int64_t grace_end = monotonic_ms() + 500;
        while (monotonic_ms() < grace_end) {
            pid_t w = waitpid(pid, &status, WNOHANG);
            if (w == pid) { reaped = 1; break; }
            struct timespec ts = { 0, 50000000 };
            nanosleep(&ts, NULL);
        }
        if (!reaped) {
            kill(-pid, SIGKILL);
            while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        }
        return CTL_TIMEOUT;
    }

    /* Wait bounded (up to 2s) for child to exit after closing stdout */
    int64_t wait_end = monotonic_ms() + 2000;
    while (monotonic_ms() < wait_end) {
        pid_t w = waitpid(pid, &status, WNOHANG);
        if (w == pid) { reaped = 1; break; }
        if (w < 0 && errno != EINTR) { reaped = 1; break; }
        struct timespec ts = { 0, 25000000 };
        nanosleep(&ts, NULL);
    }
    if (!reaped) {
        kill(-pid, SIGTERM);
        struct timespec ts = { 0, 200000000 };
        nanosleep(&ts, NULL);
        if (waitpid(pid, &status, WNOHANG) != pid) {
            kill(-pid, SIGKILL);
            while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
        }
        return CTL_TIMEOUT;
    }

    if (WIFEXITED(status) && exit_code_out) {
        *exit_code_out = WEXITSTATUS(status);
    }
    if (truncated) return CTL_TRUNCATED;
    return (WIFEXITED(status) && WEXITSTATUS(status) == 0) ? CTL_OK : CTL_ERR;
}

static void cache_store_status(uint64_t expected_gen, const char *json) {
    if (!g_cache || !json) return;
    size_t len = strlen(json);
    if (len == 0 || len >= sizeof(g_cache->status_json)) return;
    int64_t now = monotonic_ms();
    cache_lock();
    if (g_cache->gen == expected_gen) {
        memcpy(g_cache->status_json, json, len + 1);
        g_cache->status_len = len;
        g_cache->status_ts_ms = now > 0 ? now : 1;
    }
    cache_unlock();
}

static void cache_store_saved(uint64_t expected_gen, const char *json) {
    if (!g_cache || !json) return;
    size_t len = strlen(json);
    if (len == 0 || len >= sizeof(g_cache->saved_json)) return;
    int64_t now = monotonic_ms();
    cache_lock();
    if (g_cache->gen == expected_gen) {
        memcpy(g_cache->saved_json, json, len + 1);
        g_cache->saved_len = len;
        g_cache->saved_ts_ms = now > 0 ? now : 1;
    }
    cache_unlock();
}

/* Detached background pre-warm / stale-while-revalidate worker (double-forked so PID 1 reaps it
 * without touching main()'s active_workers counter). */
static void trigger_async_warm(int want_status, int want_saved) {
    if (!g_cache || (!want_status && !want_saved)) return;
    int do_status = 0, do_saved = 0;
    int64_t now = monotonic_ms();

    cache_lock();
    if (want_status) {
        if (!g_cache->warming_status || (now - g_cache->warming_status_since_ms) > WARM_STALE_GUARD_MS) {
            g_cache->warming_status = 1;
            g_cache->warming_status_since_ms = now;
            do_status = 1;
        }
    }
    if (want_saved) {
        if (!g_cache->warming_saved || (now - g_cache->warming_saved_since_ms) > WARM_STALE_GUARD_MS) {
            g_cache->warming_saved = 1;
            g_cache->warming_saved_since_ms = now;
            do_saved = 1;
        }
    }
    cache_unlock();

    if (!do_status && !do_saved) return;

    pid_t pid = fork();
    if (pid < 0) {
        cache_lock();
        if (do_status) g_cache->warming_status = 0;
        if (do_saved) g_cache->warming_saved = 0;
        cache_unlock();
        return;
    }
    if (pid == 0) {
        pid_t gpid = fork();
        if (gpid < 0) {
            cache_lock();
            if (do_status) g_cache->warming_status = 0;
            if (do_saved) g_cache->warming_saved = 0;
            cache_unlock();
            _exit(1);
        }
        if (gpid > 0) {
            _exit(0);
        }
        if (g_listen_fd >= 0) { close(g_listen_fd); g_listen_fd = -1; }
        if (g_client_fd >= 0) { close(g_client_fd); g_client_fd = -1; }
        signal(SIGCHLD, SIG_DFL);
        char *buf = calloc(1, MAX_RESP);
        if (buf) {
            if (do_status) {
                uint64_t gen0;
                cache_lock();
                gen0 = g_cache->gen;
                cache_unlock();
                int ec = -1;
                buf[0] = '\0';
                if (run_ctl("status", "", "", "", "", "", buf, MAX_RESP, &ec) == CTL_OK) {
                    char *p = buf;
                    while (*p && isspace((unsigned char)*p)) p++;
                    if (*p == '{') cache_store_status(gen0, p);
                }
            }
            if (do_saved) {
                uint64_t gen0;
                cache_lock();
                gen0 = g_cache->gen;
                cache_unlock();
                int ec = -1;
                buf[0] = '\0';
                if (run_ctl("wifi_saved", "", "", "", "", "", buf, MAX_RESP, &ec) == CTL_OK) {
                    char *p = buf;
                    while (*p && isspace((unsigned char)*p)) p++;
                    if (*p == '{') cache_store_saved(gen0, p);
                }
            }
            free(buf);
        }
        cache_lock();
        if (do_status) g_cache->warming_status = 0;
        if (do_saved) g_cache->warming_saved = 0;
        cache_unlock();
        _exit(0);
    }
    while (waitpid(pid, NULL, 0) < 0 && errno == EINTR) {}
}

static int read_http_request(int cfd, char *req, size_t req_cap,
                             size_t *hdr_end_out, long *clen_out, int *has_origin_out) {
    size_t rlen = 0, hdr_end = 0;
    long clen = 0;
    int has_origin = 0;
    int64_t deadline = monotonic_ms() + 5000;

    while (rlen + 1 < req_cap) {
        int64_t rem = deadline - monotonic_ms();
        if (rem <= 0) return 408;

        struct pollfd pfd;
        pfd.fd = cfd;
        pfd.events = POLLIN;
        int rc = poll(&pfd, 1, (int)rem);
        if (rc < 0) {
            if (errno == EINTR) continue;
            return 400;
        }
        if (rc == 0) return 408;

        ssize_t n = read(cfd, req + rlen, req_cap - 1 - rlen);
        if (n < 0) {
            if (errno == EINTR) continue;
            return 400;
        }
        if (n == 0) break;
        rlen += (size_t)n;
        req[rlen] = '\0';

        if (!hdr_end) {
            char *sep = memmem(req, rlen, "\r\n\r\n", 4);
            if (sep) {
                hdr_end = (size_t)(sep - req) + 4;
                const char *p = req;
                while (p < sep) {
                    const char *nl = memchr(p, '\n', (size_t)(sep - p));
                    size_t line_len = nl ? (size_t)(nl - p) : (size_t)(sep - p);
                    if (line_len >= 15 && strncasecmp(p, "Content-Length:", 15) == 0) {
                        const char *v = p + 15;
                        while (v < p + line_len && (*v == ' ' || *v == '\t')) v++;
                        if (v >= p + line_len || !isdigit((unsigned char)*v)) return 400;
                        char *ep = NULL;
                        errno = 0;
                        long parsed = strtol(v, &ep, 10);
                        if (errno != 0 || parsed < 0 || parsed > (long)(req_cap - 1)) return 413;
                        while (ep < p + line_len && (*ep == ' ' || *ep == '\t' || *ep == '\r')) ep++;
                        if (ep != p + line_len) return 400;
                        clen = parsed;
                    } else if (line_len >= 7 && strncasecmp(p, "Origin:", 7) == 0) {
                        has_origin = 1;
                    }
                    if (!nl) break;
                    p = nl + 1;
                }
                if ((size_t)clen > req_cap - 1 - hdr_end) return 413;
            }
        }
        if (hdr_end && (long)(rlen - hdr_end) >= clen) {
            break;
        }
    }

    if (rlen == 0) return -1;
    if (!hdr_end) return 400;
    if ((long)(rlen - hdr_end) < clen) return 408;

    req[hdr_end + (size_t)clen] = '\0';
    *hdr_end_out = hdr_end;
    *clen_out = clen;
    *has_origin_out = has_origin;
    return 0;
}

/* The file of "ioniq-carinfo drive" (key=value lines) as {"ok":true,"age":seconds,"data":{...}}; age -1 = no file.
 * Only plain numbers, and "cur" with three letters, go into the answer. */
static void drive_data_json(char *out, size_t cap) {
    const char *path = getenv("IONIQAPP_DRIVE_FILE");
    char line[64], data[768] = "";
    double age = -1, up = 0;
    size_t len = 0;
    FILE *f = fopen(path ? path : "/run/ioniqapp/drive-data", "r");
    while (f && fgets(line, sizeof(line), f)) {
        char *v = strchr(line, '='), *end;
        if (!v || !strchr(v, '\n')) continue;
        *v++ = '\0';
        v[strcspn(v, "\n")] = '\0';
        if (!line[0] || line[strspn(line, "abcdefghijklmnopqrstuvwxyz0123456789_")] || !v[0]) continue;
        int text = strcmp(line, "cur") == 0;
        if (text ? strlen(v) != 3 || strspn(v, "ABCDEFGHIJKLMNOPQRSTUVWXYZ") != 3 : v[strspn(v, "-.0123456789")] != 0) continue;
        double n = strtod(v, &end);
        if (!text && *end) continue;
        if (strcmp(line, "up") == 0) {
            FILE *u = fopen("/proc/uptime", "r");
            if (u && fscanf(u, "%lf", &up) == 1) age = up > n / 100 ? up - n / 100 : 0;
            if (u) fclose(u);
            continue;
        }
        int k = text ? snprintf(data + len, sizeof(data) - len, "%s\"%s\":\"%s\"", len ? "," : "", line, v)
                     : snprintf(data + len, sizeof(data) - len, "%s\"%s\":%.2f", len ? "," : "", line, n);
        if (k < 0 || (size_t)k >= sizeof(data) - len) {
            data[len] = '\0';
            break;
        }
        len += (size_t)k;
    }
    if (f) fclose(f);
    snprintf(out, cap, "{\"ok\":true,\"age\":%.1f,\"data\":{%s}}", age, data);
}

/* How far the phone is, from iap2bt's milestones ("9.1 tunnel_start"): 0 = no phone, 1 = found, 2 = it gets the
 * Wi-Fi details, 3 = the session is on. A start that has not moved for 45 s is given up. */
static int link_stage(void)
{
    static const struct { const char *name; int stage; } marks[] = {
        { "phone_bt_connected", 1 }, { "connect_after_bt", 1 }, { "connect_early", 1 }, { "redial", 1 },
        { "spp_connected", 1 }, { "session_start", 1 }, { "wifi_config_sent", 2 }, { "carplay_start_sent", 2 },
        { "aa_wpp_start", 2 }, { "tunnel_start", 3 }, { "aa_projection_active", 3 },
        { "tunnel_end", 0 }, { "tunnel_session_closed", 0 }, { "aa_projection_ended", 0 }, { "waiting_for_phone", 0 },
    };
    const char *path = getenv("IONIQAPP_STATE_FILE");
    FILE *f = fopen(path ? path : "/run/iap2bt/state", "r");
    if (!f) return 0;
    char line[160], name[64];
    double t, last = 0, at = 0;
    int stage = 0;
    while (fgets(line, sizeof(line), f)) {
        if (sscanf(line, "%lf %63s", &t, name) != 2) continue;
        last = t;
        for (size_t i = 0; i < sizeof(marks) / sizeof(marks[0]); i++) {
            if (strcmp(name, marks[i].name) != 0) continue;
            if (stage == 3 && marks[i].stage != 0) break;	/* Bluetooth goes on beside the session */
            stage = marks[i].stage;
            at = t;
            break;
        }
    }
    struct stat st;
    double idle = fstat(fileno(f), &st) == 0 ? difftime(time(NULL), st.st_mtime) : 0;
    fclose(f);
    if (idle < 0) idle = 0;
    return stage < 3 && last - at + idle > 45 ? 0 : stage;
}

static int starkey_mode_file_armed(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    char buf[32] = "";
    int armed = 0;
    if (fgets(buf, sizeof(buf), f)) {
        size_t len = strlen(buf);
        while (len > 0 && (buf[len - 1] == '\n' || buf[len - 1] == '\r' || buf[len - 1] == ' ' || buf[len - 1] == '\t')) {
            buf[--len] = '\0';
        }
        char *s = buf;
        while (*s == ' ' || *s == '\t') s++;
        if (strcmp(s, "control") == 0 || strcmp(s, "carplay") == 0 ||
            strcmp(s, "carplay_home") == 0 || strcmp(s, "carplay_maps") == 0 ||
            strcmp(s, "carplay_music") == 0 || strcmp(s, "carplay_nowplaying") == 0 ||
            strcmp(s, "carplay_next") == 0 || strcmp(s, "climate") == 0 ||
            strcmp(s, "precond") == 0 || strcmp(s, "sli") == 0 ||
            strcmp(s, "script") == 0) {
            armed = 1;
        }
    }
    fclose(f);
    return armed;
}

static void handle_client(int cfd) {
    char req[MAX_REQ];
    size_t header_end = 0;
    long content_length = 0;
    int has_origin = 0;

    int rrc = read_http_request(cfd, req, sizeof(req), &header_end, &content_length, &has_origin);
    if (rrc < 0) return;
    if (rrc == 408) {
        send_json(cfd, 408, "Request Timeout", "{\"ok\":false,\"error\":\"request_timeout\"}");
        return;
    }
    if (rrc == 413) {
        send_json(cfd, 413, "Payload Too Large", "{\"ok\":false,\"error\":\"payload_too_large\"}");
        return;
    }
    if (rrc != 0) {
        send_json(cfd, 400, "Bad Request", "{\"ok\":false,\"error\":\"bad_request\"}");
        return;
    }

    /* Block cross-origin browser requests (QML XMLHttpRequest sends no Origin header) */
    if (has_origin) {
        send_json(cfd, 403, "Forbidden", "{\"ok\":false,\"error\":\"origin_forbidden\"}");
        return;
    }

    char method[16] = {0};
    char raw_path[512] = {0};
    if (sscanf(req, "%15s %511s", method, raw_path) != 2) {
        send_json(cfd, 400, "Bad Request", "{\"ok\":false,\"error\":\"bad_request\"}");
        return;
    }

    char path[512];
    char query[512] = {0};
    char *qmark = strchr(raw_path, '?');
    if (qmark) {
        size_t plen = (size_t)(qmark - raw_path);
        if (plen >= sizeof(path)) plen = sizeof(path) - 1;
        memcpy(path, raw_path, plen);
        path[plen] = '\0';
        snprintf(query, sizeof(query), "%s", qmark + 1);
    } else {
        snprintf(path, sizeof(path), "%s", raw_path);
    }

    int is_get = (strcmp(method, "GET") == 0);
    int is_post = (strcmp(method, "POST") == 0);

    if (strcmp(path, "/health") == 0) {
        if (!is_get) {
            send_json(cfd, 405, "Method Not Allowed", "{\"ok\":false,\"error\":\"method_not_allowed\"}");
            return;
        }
        send_json(cfd, 200, "OK", "{\"ok\":true,\"service\":\"ioniqappd\"}");
        return;
    }

    /* Fast zero-fork C handler for HomeScreen 3rd-paint readiness (/api/homeup?n=1|2|3) */
    if (strcmp(path, "/api/homeup") == 0) {
        if (!is_get) {
            send_json(cfd, 405, "Method Not Allowed", "{\"ok\":false,\"error\":\"method_not_allowed\"}");
            return;
        }
        char nbuf[16] = {0};
        get_param(query, "n", nbuf, sizeof(nbuf));
        int paint_n = atoi(nbuf);
        if (paint_n >= 1 && paint_n <= 9) {
            char upbuf[32] = "0";
            FILE *uf = fopen("/proc/uptime", "r");
            if (uf) {
                if (fscanf(uf, "%31s", upbuf) != 1) snprintf(upbuf, sizeof(upbuf), "0");
                fclose(uf);
            }
            const char *targets[2] = { "/run/ioniqapp/homeup", "/run/om_homeup" };
            for (int ti = 0; ti < 2; ti++) {
                FILE *hf = fopen(targets[ti], "a");
                if (hf) {
                    fprintf(hf, "%d %s\n", paint_n, upbuf);
                    fclose(hf);
                }
            }
        }
        send_json(cfd, 200, "OK", "{\"ok\":true}");
        return;
    }

    /* Fast zero-fork C handler for HomeScreen Star-button polling (reads tmpfs counter directly) */
    if (strcmp(path, "/api/starkey/poll") == 0) {
        if (!is_get) {
            send_json(cfd, 405, "Method Not Allowed", "{\"ok\":false,\"error\":\"method_not_allowed\"}");
            return;
        }
        long cnt = 0, ts = 0;
        FILE *sf = fopen("/run/ioniqapp/starkey.n", "r");
        if (sf) {
            if (fscanf(sf, "%ld %ld", &cnt, &ts) < 1) { cnt = 0; ts = 0; }
            fclose(sf);
        }
        char brand[16] = "hyundai";
        FILE *bf = fopen("/rw_data/ioniqapp/brand", "r");
        if (bf) {
            char raw_b[32] = "";
            if (fgets(raw_b, sizeof(raw_b), bf)) {
                size_t bl = strlen(raw_b);
                while (bl > 0 && (raw_b[bl - 1] == '\n' || raw_b[bl - 1] == '\r' || raw_b[bl - 1] == ' ')) {
                    raw_b[--bl] = '\0';
                }
                if (strcmp(raw_b, "kia") == 0 || strcmp(raw_b, "kia_blue") == 0) {
                    snprintf(brand, sizeof(brand), "%s", raw_b);
                }
            }
            fclose(bf);
        }
        /* Check mode files instead of starkey.pgid so Home never disables polling
         * during boot if ioniqappd answers before the starkey watcher finishes starting. */
        int armed = starkey_mode_file_armed("/rw_data/ioniqapp/starkey_mode") ||
                    starkey_mode_file_armed("/rw_data/ioniqapp/wheelkey_mode") ||
                    starkey_mode_file_armed("/rw_data/ioniqapp/mapkey_mode") ||
                    starkey_mode_file_armed("/rw_data/ioniqapp/navkey_mode") ||
                    starkey_mode_file_armed("/rw_data/ioniqapp/mediakey_mode") ||
                    starkey_mode_file_armed("/rw_data/ioniqapp/modekey_mode");
        char sbuf[192];
        snprintf(sbuf, sizeof(sbuf), "{\"ok\":true,\"count\":%ld,\"ts\":%ld,\"armed\":%s,\"toggle\":%s,\"brand\":\"%s\"}",
                 cnt, ts, armed ? "true" : "false",
                 access("/rw_data/ioniqapp/star_toggle", F_OK) == 0 ? "true" : "false", brand);
        send_json(cfd, 200, "OK", sbuf);
        return;
    }

    /* Zero-fork as well, Home asks often: is the car waiting for CarPlay's picture? addioCable's shim writes
     * "<phase> <uptime in s>": 1 = opening, whatever started it, 2 = the phone does not answer, 3 = the session broke
     * off while CarPlay was in front. */
    if (strcmp(path, "/api/carplay/opening") == 0) {
        if (!is_get) {
            send_json(cfd, 405, "Method Not Allowed", "{\"ok\":false,\"error\":\"method_not_allowed\"}");
            return;
        }
        int phase = 0;
        double at = 0, up = 0;
        const char *pf = getenv("IONIQAPP_OPENING_FILE");
        const char *ip = getenv("IONIQAPP_IAP2_DIR");
        int installed = (pf != NULL) ||
                        (access(ip ? ip : "/rw_data/om/iap2", F_OK) == 0) ||
                        (access("/run/iap2bt", F_OK) == 0);
        FILE *of = fopen(pf ? pf : "/run/iap2bt/cpaac.opening", "r");
        if (of) {
            if (fscanf(of, "%d %lf", &phase, &at) != 2 || phase < 0 || phase > 3) phase = 0;
            fclose(of);
        }
        if (phase) {	/* a file left behind counts for 12 s at most */
            installed = 1;
            FILE *uf = fopen("/proc/uptime", "r");
            if (!uf || fscanf(uf, "%lf", &up) != 1 || up - at > 12 || at - up > 2) phase = 0;
            if (uf) fclose(uf);
        }
        char obuf[96];
        snprintf(obuf, sizeof(obuf), "{\"ok\":true,\"installed\":%s,\"opening\":%d,\"stage\":%d}",
                 installed ? "true" : "false", phase, link_stage());
        send_json(cfd, 200, "OK", obuf);
        return;
    }

    if (strcmp(path, "/api/drive-data/live") == 0) {    /* zero-fork: the page asks every second */
        if (!is_get) {
            send_json(cfd, 405, "Method Not Allowed", "{\"ok\":false,\"error\":\"method_not_allowed\"}");
            return;
        }
        char dbuf[1024];
        drive_data_json(dbuf, sizeof(dbuf));
        send_json(cfd, 200, "OK", dbuf);
        return;
    }

    const char *action = NULL;
    int requires_post = 1;
    if (strcmp(path, "/api/status") == 0) {
        action = "status"; requires_post = 0;
    } else if (strcmp(path, "/api/wifi/scan") == 0) {
        action = "wifi_scan"; requires_post = 0;
    } else if (strcmp(path, "/api/wifi/saved") == 0) {
        action = "wifi_saved"; requires_post = 0;
    } else if (strcmp(path, "/api/carplay/enable") == 0) {
        action = "carplay_enable";
    } else if (strcmp(path, "/api/carplay/disable") == 0) {
        action = "carplay_disable";
    } else if (strcmp(path, "/api/carplay/live-on") == 0) {
        action = "carplay_live_on";
    } else if (strcmp(path, "/api/carplay/live-off") == 0) {
        action = "carplay_live_off";
    } else if (strcmp(path, "/api/carplay/autostart-on") == 0) {
        action = "carplay_autostart_on";
    } else if (strcmp(path, "/api/carplay/autostart-off") == 0) {
        action = "carplay_autostart_off";
    } else if (strcmp(path, "/api/carplay/hudshim-on") == 0) {
        action = "carplay_hudshim_on";
    } else if (strcmp(path, "/api/carplay/hudshim-off") == 0) {
        action = "carplay_hudshim_off";
    } else if (strcmp(path, "/api/carplay/switch") == 0) {
        action = "carplay_switch";
    } else if (strcmp(path, "/api/carplay/mode") == 0) {
        action = "carplay_mode";
    } else if (strcmp(path, "/api/carplay/ev") == 0) {
        action = "carplay_ev";
    } else if (strcmp(path, "/api/carplay/ultra") == 0) {
        action = "carplay_ultra";
    } else if (strcmp(path, "/api/carplay/ultra-style") == 0) {
        action = "carplay_ultra_style";
    } else if (strcmp(path, "/api/carplay/radio") == 0) {
        action = "carplay_radio";
    } else if (strcmp(path, "/api/carplay/dock") == 0) {
        action = "carplay_dock";
    } else if (strcmp(path, "/api/carplay/corners") == 0) {
        action = "carplay_corners";
    } else if (strcmp(path, "/api/carplay/theme") == 0) {
        action = "carplay_theme";
    } else if (strcmp(path, "/api/carplay/hotspot") == 0) {
        action = "carplay_hotspot";
    } else if (strcmp(path, "/api/mute_pause") == 0) {
        action = "mute_pause";
    } else if (strcmp(path, "/api/carplay/scale") == 0) {
        action = "carplay_scale";
    } else if (strcmp(path, "/api/carplay/aa-dpi") == 0) {
        action = "aa_dpi";
    } else if (strcmp(path, "/api/ssh/enable") == 0) {
        action = "ssh_enable";
    } else if (strcmp(path, "/api/ssh/disable") == 0) {
        action = "ssh_disable";
    } else if (strcmp(path, "/api/wifi/connect") == 0) {
        action = "wifi_connect";
    } else if (strcmp(path, "/api/wifi/disconnect") == 0) {
        action = "wifi_disconnect";
    } else if (strcmp(path, "/api/wifi/forget") == 0) {
        action = "wifi_forget";
    } else if (strcmp(path, "/api/system/reboot") == 0) {
        action = "system_reboot";
    } else if (strcmp(path, "/api/settings/lang") == 0) {
        action = "set_lang";
    } else if (strcmp(path, "/api/settings/vehicle") == 0) {
        action = "set_vehicle";
    } else if (strcmp(path, "/api/settings/brand") == 0) {
        /* Manual vehicle brand/theme override: "auto" | "hyundai" | "kia" */
        action = "set_brand";
    } else if (strcmp(path, "/api/settings/syslang") == 0) {
        /* One-shot boot report of detected vehicle display language from AppHomeScreen QML */
        action = "sync_syslang";
    } else if (strcmp(path, "/api/confirm/enable") == 0) {
        action = "confirm_enable";
    } else if (strcmp(path, "/api/confirm/disable") == 0) {
        action = "confirm_disable";
    } else if (strcmp(path, "/api/fastboot/enable") == 0) {
        action = "fastboot_enable";
    } else if (strcmp(path, "/api/fastboot/disable") == 0) {
        action = "fastboot_disable";
    } else if (strcmp(path, "/api/autoproj/enable") == 0) {
        action = "autoproj_enable";
    } else if (strcmp(path, "/api/autoproj/disable") == 0) {
        action = "autoproj_disable";
    } else if (strcmp(path, "/api/carplay/wait") == 0) {
        action = "carplay_wait"; requires_post = 0;
    } else if (strcmp(path, "/api/carplay/front") == 0) {
        action = "carplay_front";
    } else if (strcmp(path, "/api/precond/start") == 0) {
        action = "precond_start";
    } else if (strcmp(path, "/api/precond/stop") == 0) {
        action = "precond_stop";
    } else if (strcmp(path, "/api/precond/toggle") == 0) {
        action = "precond_toggle";
    } else if (strcmp(path, "/api/precond/auto") == 0) {
        action = "precond_auto";
    } else if (strcmp(path, "/api/precond/min-soc") == 0) {
        action = "precond_min_soc";
    } else if (strcmp(path, "/api/precond/max-min") == 0) {
        action = "precond_max_min";
    } else if (strcmp(path, "/api/ota/enable") == 0) {
        action = "ota_enable";
    } else if (strcmp(path, "/api/ota/disable") == 0) {
        action = "ota_disable";
    } else if (strcmp(path, "/api/starkey/mode") == 0) {
        action = "starkey_mode";
    } else if (strcmp(path, "/api/starkey/toggle") == 0) {
        action = "starkey_toggle";
    } else if (strcmp(path, "/api/starkey/wheel") == 0) {
        action = "wheelkey_mode";
    } else if (strcmp(path, "/api/starkey/map") == 0) {
        action = "mapkey_mode";
    } else if (strcmp(path, "/api/starkey/nav") == 0) {
        action = "navkey_mode";
    } else if (strcmp(path, "/api/starkey/media") == 0) {
        action = "mediakey_mode";
    } else if (strcmp(path, "/api/starkey/modekey") == 0) {
        action = "modekey_mode";
    } else if (strcmp(path, "/api/swrc_swap") == 0) {
        action = "swrc_swap";
    } else if (strcmp(path, "/api/dual_nav") == 0) {
        action = "dual_nav";
    } else if (strcmp(path, "/api/tbt_source") == 0) {
        action = "tbt_source";
    } else if (strcmp(path, "/api/sli/mode") == 0) {
        action = "sli_mode";
    } else if (strcmp(path, "/api/sli/trigger") == 0) {
        action = "sli_trigger";
    } else if (strcmp(path, "/api/faw/set") == 0) {
        action = "faw_set";
    } else if (strcmp(path, "/api/faw/trigger") == 0) {
        action = "faw_trigger";
    } else if (strcmp(path, "/api/lka") == 0 || strcmp(path, "/api/lka/set") == 0) {
        action = "lka_set";
    } else if (strcmp(path, "/api/lka/test") == 0 || strcmp(path, "/api/lka/trigger") == 0) {
        action = "lka_trigger";
    } else if (strcmp(path, "/api/hud/set") == 0 || strcmp(path, "/api/vehicle/hud-brightness") == 0) {
        action = "hud_set";
    } else if (strcmp(path, "/api/hud/trigger") == 0) {
        action = "hud_trigger";
    } else if (strcmp(path, "/api/autoheat/set") == 0) {
        action = "autoheat_set";
    } else if (strcmp(path, "/api/autoheat/trigger") == 0) {
        action = "autoheat_trigger";
    } else if (strcmp(path, "/api/rclimate/set") == 0) {
        action = "rclimate_set";
    } else if (strcmp(path, "/api/rclimate/seats") == 0) {
        action = "rclimate_seats";
    } else if (strcmp(path, "/api/rclimate/extend") == 0) {
        action = "rclimate_extend";
    } else if (strcmp(path, "/api/rclimate/log") == 0) {
        action = "rclimate_log";
    } else if (strcmp(path, "/api/statusbar/enable") == 0) {
        action = "statusbar_enable";
    } else if (strcmp(path, "/api/statusbar/disable") == 0) {
        action = "statusbar_disable";
    } else if (strcmp(path, "/api/evpanel/enable") == 0) {
        action = "evpanel_enable";
    } else if (strcmp(path, "/api/evpanel/disable") == 0) {
        action = "evpanel_disable";
    } else if (strcmp(path, "/api/evpanel/slot") == 0) {
        action = "evpanel_slot";
    } else if (strcmp(path, "/api/evpanel/hero") == 0) {
        action = "evpanel_hero";
    } else if (strcmp(path, "/api/fuelpanel/slot") == 0) {
        action = "fuelpanel_slot";
    } else if (strcmp(path, "/api/service/remind") == 0) {
        action = "service_remind";
    } else if (strcmp(path, "/api/drives/list") == 0) {
        action = "drives_list"; requires_post = 0;
    } else if (strcmp(path, "/api/drives/record") == 0) {
        action = "drives_record";
    } else if (strcmp(path, "/api/drives/export") == 0) {
        action = "drives_export";
    } else if (strcmp(path, "/api/drives/clear") == 0) {
        action = "drives_clear";
    } else if (strcmp(path, "/api/drive-data/set") == 0) {
        action = "drivedata_set";
    } else if (strcmp(path, "/api/drive-data/price") == 0) {
        action = "drivedata_price";
    } else if (strcmp(path, "/api/popup/test") == 0) {
        action = "popup_test";
    } else if (strcmp(path, "/api/canlog/start") == 0) {
        action = "canlog_start";
    } else if (strcmp(path, "/api/canlog/stop") == 0) {
        action = "canlog_stop";
    } else if (strcmp(path, "/api/canlog/mark") == 0) {
        action = "canlog_mark";
    } else if (strcmp(path, "/api/radiolog/start") == 0) {
        action = "radiolog_start";
    } else if (strcmp(path, "/api/radiolog/stop") == 0) {
        action = "radiolog_stop";
    } else if (strcmp(path, "/api/logs/list") == 0) {
        action = "logs_list"; requires_post = 0;
    } else if (strcmp(path, "/api/logs/read") == 0) {
        action = "logs_read"; requires_post = 0;
    } else if (strcmp(path, "/api/logs/export") == 0) {
        action = "logs_export";
    } else if (strcmp(path, "/api/logs/delete") == 0) {
        action = "logs_delete";
    } else if (strcmp(path, "/api/usb/list") == 0) {
        action = "usb_list"; requires_post = 0;
    } else if (strcmp(path, "/api/usb/run") == 0) {
        action = "usb_run";
    } else if (strcmp(path, "/api/bootlogo/set") == 0) {
        action = "bootlogo_set";
    } else if (strcmp(path, "/api/bootlogo/restore") == 0) {
        action = "bootlogo_restore";
    } else if (strcmp(path, "/api/sli/3mode") == 0) {
        action = "sli_3mode";
    } else if (strcmp(path, "/api/camnav/set") == 0) {
        action = "camnav_set";
    } else if (strcmp(path, "/api/selfota/check") == 0) {
        action = "selfota_check";
    } else if (strcmp(path, "/api/selfota/install") == 0) {
        action = "selfota_install";
    } else if (strcmp(path, "/api/selfota/auto") == 0) {
        action = "selfota_auto";
    } else if (strcmp(path, "/api/avatar/list") == 0) {
        action = "avatar_list"; requires_post = 0;
    } else if (strcmp(path, "/api/avatar/set") == 0) {
        action = "avatar_set";
    } else if (strcmp(path, "/api/avatar/restore") == 0) {
        action = "avatar_restore";
    } else {
        send_json(cfd, 404, "Not Found", "{\"ok\":false,\"error\":\"not_found\"}");
        return;
    }

    if (requires_post ? !is_post : !is_get) {
        send_json(cfd, 405, "Method Not Allowed", "{\"ok\":false,\"error\":\"method_not_allowed\"}");
        return;
    }

    const char *params = requires_post ? (req + header_end) : query;

    char ssid[MAX_FIELD], psk[MAX_FIELD], use_saved[32], extra[MAX_FIELD], lang[16], fast_q[16];
    get_param(params, "ssid", ssid, sizeof(ssid));
    get_param(params, "psk", psk, sizeof(psk));
    get_param(params, "use_saved", use_saved, sizeof(use_saved));
    get_param(params, "extra", extra, sizeof(extra));
    if (!extra[0]) get_param(params, "addr", extra, sizeof(extra));
    if (!extra[0]) get_param(params, "path", extra, sizeof(extra));
    if (!extra[0]) get_param(params, "mode", extra, sizeof(extra));
    if (!extra[0]) get_param(params, "level", extra, sizeof(extra));
    if (!extra[0]) get_param(params, "text", extra, sizeof(extra));
    if (!extra[0]) get_param(params, "preset", extra, sizeof(extra));
    if (!extra[0] && strcmp(action, "fuelpanel_slot") == 0) get_param(params, "slot", extra, sizeof(extra));
    if (!extra[0] && strcmp(action, "service_remind") == 0) get_param(params, "km", extra, sizeof(extra));
    get_param(params, "lang", lang, sizeof(lang));
    get_param(query, "fast", fast_q, sizeof(fast_q));
    int is_status = (strcmp(action, "status") == 0);
    int is_saved = (strcmp(action, "wifi_saved") == 0);
    int is_fast = (strcmp(fast_q, "1") == 0);
    int is_saved_mut = (strcmp(action, "wifi_connect") == 0 || strcmp(action, "wifi_forget") == 0);

    char *resp = calloc(1, MAX_RESP);
    if (!resp) {
        send_json(cfd, 500, "Internal Server Error", "{\"ok\":false,\"error\":\"oom\"}");
        return;
    }

    uint64_t start_gen = 0;
    if (g_cache && (is_status || is_saved)) {
        int64_t now = monotonic_ms();
        int hit = 0;
        int64_t age = 0;
        cache_lock();
        start_gen = g_cache->gen;
        if (is_status && g_cache->status_ts_ms > 0 && g_cache->status_len > 0) {
            age = now - g_cache->status_ts_ms;
            if (age < 0) age = 0;
            if (age <= STATUS_FRESH_MS || (is_fast && age <= STATUS_FAST_MAX_MS)) {
                memcpy(resp, g_cache->status_json, g_cache->status_len + 1);
                hit = 1;
            }
        } else if (is_saved && g_cache->saved_ts_ms > 0 && g_cache->saved_len > 0) {
            age = now - g_cache->saved_ts_ms;
            if (age < 0) age = 0;
            if (age <= SAVED_FRESH_MS) {
                memcpy(resp, g_cache->saved_json, g_cache->saved_len + 1);
                hit = 1;
            }
        }
        cache_unlock();

        if (hit) {
            send_json_ex(cfd, 200, "OK", resp, age);
            free(resp);
            if (is_status && age > 1000) {
                trigger_async_warm(1, 0);
            }
            return;
        }
    }

    if (requires_post) {
        cache_invalidate(1, is_saved_mut);
    }

    int exit_code = -1;
    CtlResult cres = run_ctl(action, ssid, psk, use_saved, extra, lang, resp, MAX_RESP, &exit_code);
    char *p = resp;
    while (*p && isspace((unsigned char)*p)) p++;

    /* The polls (status, saved) run all the time and would fill the log; the app shows those as offline */
    if (!is_status && !is_saved && (cres != CTL_OK || (*p != '{' && *p != '[')))
        fprintf(stderr, "ioniqappd: action %s failed: %s, rc=%d\n", action,
                cres == CTL_TIMEOUT ? "timeout" : cres == CTL_TRUNCATED ? "answer too long" :
                cres == CTL_OK ? "no JSON answer" : "error", exit_code);

    if (cres == CTL_TIMEOUT) {
        send_json(cfd, 504, "Gateway Timeout", "{\"ok\":false,\"error\":\"ctl_timeout\"}");
    } else if (cres == CTL_TRUNCATED) {
        send_json(cfd, 500, "Internal Server Error", "{\"ok\":false,\"error\":\"ctl_truncated\"}");
    } else if (cres == CTL_OK && (*p == '{' || *p == '[')) {
        if (is_status) {
            cache_store_status(start_gen, p);
            send_json_ex(cfd, 200, "OK", p, 0);
        } else if (is_saved) {
            cache_store_saved(start_gen, p);
            send_json_ex(cfd, 200, "OK", p, 0);
        } else {
            if (requires_post) {
                cache_invalidate(1, is_saved_mut);
            }
            send_json(cfd, 200, "OK", p);
            if (requires_post) {
                trigger_async_warm(1, is_saved_mut);
            }
        }
    } else {
        char errbuf[256];
        snprintf(errbuf, sizeof(errbuf),
                 "{\"ok\":false,\"error\":\"ctl_failed\",\"rc\":%d}", exit_code);
        send_json(cfd, 500, "Internal Server Error", errbuf);
    }
    free(resp);
}

int main(int argc, char **argv) {
    int port = DEFAULT_PORT;
    const char *env_port = getenv("IONIQAPP_PORT");
    if (env_port && *env_port) port = atoi(env_port);
    const char *env_ctl = getenv("IONIQAPP_CTL");
    if (env_ctl && *env_ctl) g_ctl_path = env_ctl;
    const char *env_mock = getenv("IONIQAPP_MOCK");
    if (env_mock && strcmp(env_mock, "1") == 0) g_mock_mode = 1;

    for (int i = 1; i < argc; i++) {
        if ((strcmp(argv[i], "-p") == 0 || strcmp(argv[i], "--port") == 0) && i + 1 < argc) {
            port = atoi(argv[++i]);
        } else if ((strcmp(argv[i], "-c") == 0 || strcmp(argv[i], "--ctl") == 0) && i + 1 < argc) {
            g_ctl_path = argv[++i];
        } else if (strcmp(argv[i], "--mock") == 0) {
            g_mock_mode = 1;
        }
    }

    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_sigchld;
    sa.sa_flags = SA_NOCLDSTOP;
    sigaction(SIGCHLD, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    int sfd = socket(AF_INET, SOCK_STREAM, 0);
    if (sfd < 0) {
        perror("socket");
        return 1;
    }
    set_cloexec(sfd);

    int yes = 1;
    setsockopt(sfd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    addr.sin_addr.s_addr = htonl(0x7f000001u);

    if (bind(sfd, (struct sockaddr *)&addr, sizeof(addr)) < 0) {
        perror("bind");
        close(sfd);
        return 1;
    }

    if (listen(sfd, 16) < 0) {
        perror("listen");
        close(sfd);
        return 1;
    }
    g_listen_fd = sfd;

    void *sh = mmap(NULL, sizeof(SharedCache), PROT_READ | PROT_WRITE,
                    MAP_SHARED | MAP_ANONYMOUS, -1, 0);
    if (sh != MAP_FAILED) {
        g_cache = (SharedCache *)sh;
        memset(g_cache, 0, sizeof(*g_cache));
        char lpath[128];
        snprintf(lpath, sizeof(lpath), "/tmp/.ioniqappd.%d.lock", port);
        g_lock_fd = open(lpath, O_CREAT | O_RDWR, 0600);
        if (g_lock_fd >= 0) {
            unlink(lpath);
            set_cloexec(g_lock_fd);
        }
    }

    fprintf(stderr, "ioniqappd listening on 127.0.0.1:%d (ctl=%s mock=%d)\n",
            port, g_ctl_path, g_mock_mode);
    fflush(stderr);

    /* Pre-warm status + saved Wi-Fi snapshot immediately in the background so opening
     * IONIQ Control responds in < 1 ms without waiting for a cold shell fork. */
    trigger_async_warm(1, 1);

    int active_workers = 0;
    for (;;) {
        while (waitpid(-1, NULL, WNOHANG) > 0) {
            if (active_workers > 0) active_workers--;
        }
        g_sigchld_flag = 0;

        int cfd = accept(sfd, NULL, NULL);
        if (cfd < 0) {
            if (errno == EINTR) continue;
            struct timespec ts = { 0, 50000000 };
            nanosleep(&ts, NULL);
            continue;
        }
        set_cloexec(cfd);

        while (waitpid(-1, NULL, WNOHANG) > 0) {
            if (active_workers > 0) active_workers--;
        }

        if (active_workers >= MAX_WORKERS) {
            send_json(cfd, 503, "Service Unavailable", "{\"ok\":false,\"error\":\"too_many_requests\"}");
            finish_client_socket(cfd);
            continue;
        }

        pid_t pid = fork();
        if (pid < 0) {
            send_json(cfd, 503, "Service Unavailable", "{\"ok\":false,\"error\":\"fork_failed\"}");
            finish_client_socket(cfd);
            continue;
        }
        if (pid == 0) {
            close(sfd);
            g_listen_fd = -1;
            g_client_fd = cfd;
            signal(SIGCHLD, SIG_DFL);
            handle_client(cfd);
            finish_client_socket(cfd);
            _exit(0);
        }
        active_workers++;
        close(cfd);
    }

    return 0;
}
