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
        char sbuf[128];
        snprintf(sbuf, sizeof(sbuf), "{\"ok\":true,\"count\":%ld,\"ts\":%ld}", cnt, ts);
        send_json(cfd, 200, "OK", sbuf);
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
    } else if (strcmp(path, "/api/carplay/dock") == 0) {
        action = "carplay_dock";
    } else if (strcmp(path, "/api/carplay/corners") == 0) {
        action = "carplay_corners";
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
    } else if (strcmp(path, "/api/carplay/front") == 0) {
        action = "carplay_front";
    } else if (strcmp(path, "/api/precond/start") == 0) {
        action = "precond_start";
    } else if (strcmp(path, "/api/precond/stop") == 0) {
        action = "precond_stop";
    } else if (strcmp(path, "/api/precond/toggle") == 0) {
        action = "precond_toggle";
    } else if (strcmp(path, "/api/ota/enable") == 0) {
        action = "ota_enable";
    } else if (strcmp(path, "/api/ota/disable") == 0) {
        action = "ota_disable";
    } else if (strcmp(path, "/api/starkey/mode") == 0) {
        action = "starkey_mode";
    } else if (strcmp(path, "/api/starkey/wheel") == 0) {
        action = "wheelkey_mode";
    } else if (strcmp(path, "/api/sli/mode") == 0) {
        action = "sli_mode";
    } else if (strcmp(path, "/api/sli/trigger") == 0) {
        action = "sli_trigger";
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
    } else if (strcmp(path, "/api/popup/test") == 0) {
        action = "popup_test";
    } else if (strcmp(path, "/api/canlog/start") == 0) {
        action = "canlog_start";
    } else if (strcmp(path, "/api/canlog/stop") == 0) {
        action = "canlog_stop";
    } else if (strcmp(path, "/api/canlog/mark") == 0) {
        action = "canlog_mark";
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
