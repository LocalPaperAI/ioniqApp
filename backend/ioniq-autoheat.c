/*
 * ioniq-autoheat.c - Event-driven Auto-Heated Seats & Steering Wheel on Ignition for Gen5W_L.
 *
 * Designed for Linux Gen5W_L (IONIQ 5, IONIQ 6, Kia EV6, and compatible 3DHigh/3DExtend units).
 * Compiled statically for Intel Atom E39xx (Silvermont, zero AVX/BMI/FMA).
 *
 * Architecture (100% firmware-verified against 260128/260820 AppVH, AppHomeScreen, TmsRemoteApp,
 * and micommanager_userspace):
 *   1. Executed from tmpfs as /run/ioniqapp/TestCrypto so /proc/<pid>/exe satisfies
 *      micommanager_userspace's sender whitelist without colliding with /navi/Bin/CANService
 *      (killed by AppNavi on launch), /tmp/CANService (iap2vs), /run/ioniqapp/AppHomeScreen
 *      (ioniq-sli.sh), or `pidof AppHomeScreen`.
 *   2. Watches System D-Bus (com.lge.car.micom.tmu):
 *        - NotifyTMUPowerConditionEvent (0x8340, ay): real vehicle IGN bit ((b[0] >> 1) & 1),
 *          distinct from Bluelink Remote Climate IGN3 ((b[0] >> 5) & 1).
 *        - NotifyTMUBCANCARIFEvent (0x834B, ay): per-door Open bits ((b[0] >> 4) & 0x0F:
 *          0x10=Driver, 0x20=Front Passenger, 0x40=Rear Left, 0x80=Rear Right) and Unlock bits
 *          (b[0] & 0x0F; b[0]==0x00 = all doors closed & locked).
 *      Also attaches to Session D-Bus (/tmp/session_appmgr) for ApplicationManager ign_status
 *      and initial ask_ign_status sync.
 *   3. At IGN ON + 5s (plus event-driven full-trip passenger boarding whenever a passenger/rear
 *      door opens while IGN is ON, or via can1 SBR/seatbelt signals where wired):
 *        - Primes read-only SetDATCInitialRequest + SetUSMInitialRequest + SetClusterInitialRequest.
 *        - Reads SocketCAN (AF_CAN ifindex=0):
 *            * Outside temp: 0x31C / 0x0C431A02 (d[0]*0.5 - 41.0 C, valid d[0]=3..202) with
 *              fallback 0x226 / 0x08822501 (d[3] - 40.0 C, valid d[3]=1..140; rejects 0/0xFF).
 *            * Seat SHVU options & live states: 0x496 (Drv), 0x475 (Pas), 0x438 (RL), 0x453 (RR)
 *              -> opt = d[0] & 0x07 (2-step vs 3-step heat), state = (d[0] >> 3) & 0x0F (2 = Off).
 *            * Per-seat Low / Med / High outside-temperature thresholds (drv_t1..3, pas_t1..3,
 *              rl_t1..3, rr_t1..3, plus t_wheel).
 *            * Steering wheel heater live state: 0x418 ((d[1] & 0x04) != 0 -> ON).
 *            * Occupancy signals: MICOM 0x834B per-door bitmaps + can0 0x411 3M door switches,
 *              plus can1 ValetModeCommon SBR/seatbelt signals (0x411 Warn_PassStOccSta /
 *              Warn_AsstStBltSwSta, 0x418 Warn_RrLftSBRMATSwSta / Warn_RrRhtSBRMATSwSta,
 *              0x541 CF_Gway_AstSeatBeltSw) on platforms with wired can1.
 *        - Never overwrites a seat or wheel already ON (e.g. Bluelink Remote Climate or manual tap).
 *        - Sends AppHomeScreen's exact 3DHigh SetCANMicomRecv pulses:
 *            * 0x04A2 d4/d5 seat state (6=Low, 7=Med on 3-step, 8=High / 2-step Level 2),
 *              followed 120 ms later by neutral 04 A2 08 FF FF FF FF FF FF FF FF.
 *            * 0x04CA d6=0x7F press, followed 300 ms later by d6=0x3F release (only when 0x418==0).
 */
#define _GNU_SOURCE

#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#ifdef __linux__
#include <linux/can.h>
#include <linux/can/raw.h>
#include <net/if.h>
#include <sys/xattr.h>
#endif

#define ZONE_DRV 0
#define ZONE_PAS 1
#define ZONE_RL  2
#define ZONE_RR  3
#define NUM_SEATS 4

typedef enum {
    MODE_OFF    = 0,
    MODE_AUTO   = 1, /* Driver & Steering Wheel */
    MODE_DOOR   = 2, /* Passenger & Rear seats: heat only when door opened for this trip */
    MODE_ALWAYS = 3, /* Passenger & Rear seats: always heat on cold ignition */
    MODE_SOLO   = 4  /* Driver Only HVAC: ON when solo, OFF when passenger/rear door boards */
} ZoneMode;

typedef enum {
    VENT_OFF    = 0,
    VENT_DRIVER = 1, /* Front Driver seat on warm ignition */
    VENT_DOOR   = 2, /* Front Driver + occupied Front Passenger (including mid-trip boarding) */
    VENT_ALWAYS = 3  /* Both Front Driver and Front Passenger on warm ignition */
} VentIgnMode;

typedef struct {
    ZoneMode seat_mode[NUM_SEATS];
    ZoneMode wheel_mode;
    ZoneMode driver_only_mode;
    VentIgnMode vent_ign;
    int t_lvl1;              /* Global/Driver Low  when temp_c < t_lvl1 (default 10 C) */
    int t_lvl2;              /* Global/Driver Med  when temp_c < t_lvl2 (default  5 C) */
    int t_lvl3;              /* Global/Driver High when temp_c < t_lvl3 (default  0 C) */
    int seat_t1[NUM_SEATS];  /* Per-seat Low  threshold (< seat_t1[z], default 10 C) */
    int seat_t2[NUM_SEATS];  /* Per-seat Med  threshold (< seat_t2[z], default  5 C) */
    int seat_t3[NUM_SEATS];  /* Per-seat High threshold (< seat_t3[z], default  0 C) */
    int t_wheel;             /* Steering wheel ON when temp_c < t_wheel (default 10 C) */
    int vent_t1;             /* Front seat Vent Low  when temp_c >= vent_t1 (default 22 C) */
    int vent_t2;             /* Front seat Vent Med  when temp_c >= vent_t2 (default 26 C) */
    int vent_t3;             /* Front seat Vent High when temp_c >= vent_t3 (default 30 C) */
} AutoHeatConfig;

typedef struct {
    int has_temp;
    double temp_c;
    int has_31c;
    double temp_31c;
    int has_31c_m40;
    int has_226;
    double temp_226;
    int used_cached_226;
    double cached_226;

    int seat_seen[NUM_SEATS];
    uint8_t seat_opt[NUM_SEATS];
    uint8_t seat_state[NUM_SEATS];

    int wheel_seen;
    int wheel_on;

    int has_380;
    uint8_t d380[8];
    int has_382;
    uint8_t d382[8];
    int has_383;
    int is_29bit_383;
    uint8_t d383[8];
    int has_384;
    int is_29bit_384;
    uint8_t d384[8];

    int hvac_seen;
    int hvac_active;
    int driver_only_seen;
    int driver_only_on;
    int ac_seen;
    int ac_on;
    int auto_seen;
    int auto_on;
    int recirc_seen;
    int recirc_on;
    int blower_seen;
    int blower_step;
    int target_seen;
    double target_c;

    uint8_t can_door_open_mask; /* Bitmask (1<<zone) from can0 3M 0x411 door switches */
    uint8_t sbr_seen_mask;      /* Bitmask (1<<zone) when can1 SBR/seatbelt frames are present */
    uint8_t sbr_occ_mask;       /* Bitmask (1<<zone) occupied via can1 SBR pressure mat / belt */

    int saw_3dhigh;
    int saw_2d;
    int frames_total;
} CanSnapshot;

typedef struct {
    uint8_t cur_open_mask;
    uint8_t cur_unlock_mask;
    int64_t pre_ign_boarded_ms[NUM_SEATS];
    int64_t ign_off_ms;
    int saw_all_locked_since_ign_off;
    int live_boarded_mask;
} DoorTracker;

#define EXIT_COOLDOWN_MS    90000LL   /* Ignore exit door openings for 90s after IGN OFF unless locked */
#define PRE_IGN_EXPIRE_MS   600000LL  /* Pre-ignition door open valid for 10 min before IGN ON */
#define CLU_CACHE_EXPIRE_MS 1800000LL /* Recent cluster 0x226 integer C cache valid for 30 min across IGN OFF -> Bluelink IGN3 */
#define CLU_31C_MAX_DIFF_C  2.0       /* Max normal cluster rounding/damping offset vs live DATC 0x31C */
#define IGN_SETTLE_MS       5000LL    /* Wait 5s after IGN ON for DATC/SHVU/ICU CAN readiness */
#define BOARDING_SETTLE_MS  1500LL    /* 1.5s settle after passenger door opens during trip */
#define LOG_MAX_BYTES       131072L   /* 128 KB log cap on /rw_data */

static volatile sig_atomic_t g_stop_flag = 0;
static volatile sig_atomic_t g_reload_flag = 0;

static void on_term_sig(int sig) {
    (void)sig;
    g_stop_flag = 1;
}

static void on_hup_sig(int sig) {
    (void)sig;
    g_reload_flag = 1;
}

static int64_t monotonic_ms(void) {
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000L);
}

static void sleep_ms(int ms) {
    if (ms <= 0) return;
    struct timespec req, rem;
    req.tv_sec = ms / 1000;
    req.tv_nsec = (long)(ms % 1000) * 1000000L;
    while (nanosleep(&req, &rem) != 0 && errno == EINTR) {
        req = rem;
        if (g_stop_flag) break;
    }
}

static void smack_floor(const char *path) {
#ifdef __linux__
    if (path && *path) {
        (void)setxattr(path, "security.SMACK64", "_", 1, 0);
    }
#else
    (void)path;
#endif
}

static const char *base_dir(void) {
    const char *b = getenv("IONIQAPP_BASE");
    return (b && *b) ? b : "/rw_data/ioniqapp";
}

static const char *run_dir(void) {
    const char *r = getenv("IONIQAPP_RUNDIR");
    return (r && *r) ? r : "/run/ioniqapp";
}

static int is_mock_mode(void) {
    const char *m = getenv("IONIQAPP_MOCK");
    return (m && strcmp(m, "1") == 0) ? 1 : 0;
}

static void log_msg(const char *fmt, ...) {
    char log_path[PATH_MAX];
    char tmp_path[PATH_MAX];
    snprintf(log_path, sizeof(log_path), "%s/logs/autoheat.log", base_dir());

    int lfd = open(log_path, O_RDONLY);
    if (lfd >= 0) {
        off_t sz = lseek(lfd, 0, SEEK_END);
        if (sz > LOG_MAX_BYTES) {
            off_t keep = LOG_MAX_BYTES / 2;
            if (lseek(lfd, sz - keep, SEEK_SET) >= 0) {
                char *buf = malloc((size_t)keep);
                if (buf) {
                    ssize_t n = read(lfd, buf, (size_t)keep);
                    if (n > 0) {
                        snprintf(tmp_path, sizeof(tmp_path), "%s.tmp", log_path);
                        int tfd = open(tmp_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
                        if (tfd >= 0) {
                            const char *nl = memchr(buf, '\n', (size_t)n);
                            const char *start = nl ? (nl + 1) : buf;
                            size_t wlen = (size_t)(n - (start - buf));
                            if (wlen > 0) (void)write(tfd, start, wlen);
                            close(tfd);
                            smack_floor(tmp_path);
                            (void)rename(tmp_path, log_path);
                        }
                    }
                    free(buf);
                }
            }
        }
        close(lfd);
    }

    FILE *fp = fopen(log_path, "a");
    if (!fp) return;

    time_t now = time(NULL);
    struct tm tmv;
    char tbuf[32] = "0000-00-00 00:00:00";
    if (localtime_r(&now, &tmv)) {
        strftime(tbuf, sizeof(tbuf), "%Y-%m-%d %H:%M:%S", &tmv);
    }
    fprintf(fp, "[%s] ", tbuf);

    va_list ap;
    va_start(ap, fmt);
    vfprintf(fp, fmt, ap);
    va_end(ap);

    fputc('\n', fp);
    fclose(fp);
    smack_floor(log_path);
}

static void write_last_event(const char *detail) {
    char last_path[PATH_MAX];
    char tmp_path[PATH_MAX];
    snprintf(last_path, sizeof(last_path), "%s/autoheat.last", run_dir());
    snprintf(tmp_path, sizeof(tmp_path), "%s/autoheat.last.tmp.%d", run_dir(), (int)getpid());

    time_t now = time(NULL);
    struct tm tmv;
    char tbuf[16] = "now";
    if (localtime_r(&now, &tmv)) {
        strftime(tbuf, sizeof(tbuf), "%H:%M:%S", &tmv);
    }

    FILE *fp = fopen(tmp_path, "w");
    if (!fp) return;
    fprintf(fp, "%s (%s)\n", tbuf, (detail && *detail) ? detail : "done");
    fclose(fp);
    chmod(tmp_path, 0644);
    smack_floor(tmp_path);
    (void)rename(tmp_path, last_path);
    smack_floor(last_path);
}

/*
 * Publish per-ignition front-seat ownership to /run/ioniqapp/autoheat.ign_seats so
 * ioniq-rclimate.sh leaves alone (0xF nibble) any front seat that autoheat is about
 * to evaluate (pending=1) or has activated/preserved for the current ignition (#24).
 */
static void write_ign_seats_state(int pending, int drv_active, int pas_active) {
    char st_path[PATH_MAX];
    char tmp_path[PATH_MAX];
    snprintf(st_path, sizeof(st_path), "%s/autoheat.ign_seats", run_dir());
    snprintf(tmp_path, sizeof(tmp_path), "%s/autoheat.ign_seats.tmp.%d", run_dir(), (int)getpid());

    FILE *fp = fopen(tmp_path, "w");
    if (!fp) return;
    fprintf(fp, "pending=%d\ndrv=%d\npas=%d\n",
            pending ? 1 : 0, drv_active ? 1 : 0, pas_active ? 1 : 0);
    fclose(fp);
    chmod(tmp_path, 0644);
    smack_floor(tmp_path);
    (void)rename(tmp_path, st_path);
    smack_floor(st_path);
}

static void clear_ign_seats_state(void) {
    char st_path[PATH_MAX];
    snprintf(st_path, sizeof(st_path), "%s/autoheat.ign_seats", run_dir());
    (void)unlink(st_path);
}

/* ============================================================================
 * Configuration Parsing & Validation
 * ============================================================================ */

static void config_init_defaults(AutoHeatConfig *cfg) {
    memset(cfg, 0, sizeof(*cfg));
    for (int i = 0; i < NUM_SEATS; i++) {
        cfg->seat_mode[i] = MODE_OFF;
        cfg->seat_t1[i] = 10;
        cfg->seat_t2[i] = 5;
        cfg->seat_t3[i] = 0;
    }
    cfg->wheel_mode = MODE_OFF;
    cfg->driver_only_mode = MODE_OFF;
    cfg->vent_ign = VENT_OFF;
    cfg->t_lvl1 = 10;
    cfg->t_lvl2 = 5;
    cfg->t_lvl3 = 0;
    cfg->t_wheel = 10;
    cfg->vent_t1 = 22;
    cfg->vent_t2 = 26;
    cfg->vent_t3 = 30;
}

static int clamp_temp(int v) {
    if (v < -25) return -25;
    if (v > 25) return 25;
    return v;
}

static int clamp_vent_temp(int v) {
    if (v < 10) return 10;
    if (v > 40) return 40;
    return v;
}

static void config_normalize(AutoHeatConfig *cfg) {
    if (cfg->seat_mode[ZONE_DRV] != MODE_AUTO) cfg->seat_mode[ZONE_DRV] = MODE_OFF;
    if (cfg->wheel_mode != MODE_AUTO) cfg->wheel_mode = MODE_OFF;
    if (cfg->driver_only_mode != MODE_SOLO) cfg->driver_only_mode = MODE_OFF;
    if (cfg->vent_ign < VENT_OFF || cfg->vent_ign > VENT_ALWAYS) cfg->vent_ign = VENT_OFF;
    for (int i = ZONE_PAS; i < NUM_SEATS; i++) {
        if (cfg->seat_mode[i] != MODE_DOOR && cfg->seat_mode[i] != MODE_ALWAYS) {
            cfg->seat_mode[i] = MODE_OFF;
        }
    }
    for (int i = 0; i < NUM_SEATS; i++) {
        cfg->seat_t1[i] = clamp_temp(cfg->seat_t1[i]);
        cfg->seat_t2[i] = clamp_temp(cfg->seat_t2[i]);
        cfg->seat_t3[i] = clamp_temp(cfg->seat_t3[i]);
        if (cfg->seat_t2[i] > cfg->seat_t1[i]) cfg->seat_t2[i] = cfg->seat_t1[i];
        if (cfg->seat_t3[i] > cfg->seat_t2[i]) cfg->seat_t3[i] = cfg->seat_t2[i];
    }
    cfg->t_lvl1 = cfg->seat_t1[ZONE_DRV];
    cfg->t_lvl2 = cfg->seat_t2[ZONE_DRV];
    cfg->t_lvl3 = cfg->seat_t3[ZONE_DRV];
    cfg->t_wheel = clamp_temp(cfg->t_wheel);

    int front_heat_max = (cfg->seat_t1[ZONE_DRV] > cfg->seat_t1[ZONE_PAS])
                       ? cfg->seat_t1[ZONE_DRV] : cfg->seat_t1[ZONE_PAS];
    int min_vt1 = front_heat_max + 2;
    if (min_vt1 < 10) min_vt1 = 10;
    if (min_vt1 > 40) min_vt1 = 40;
    cfg->vent_t1 = clamp_vent_temp(cfg->vent_t1);
    if (cfg->vent_t1 < min_vt1) cfg->vent_t1 = min_vt1;
    cfg->vent_t2 = clamp_vent_temp(cfg->vent_t2);
    if (cfg->vent_t2 < cfg->vent_t1) cfg->vent_t2 = cfg->vent_t1;
    cfg->vent_t3 = clamp_vent_temp(cfg->vent_t3);
    if (cfg->vent_t3 < cfg->vent_t2) cfg->vent_t3 = cfg->vent_t2;
}

static ZoneMode parse_mode_str(const char *s, int allow_door_always) {
    if (!s) return MODE_OFF;
    if (strcasecmp(s, "auto") == 0 || strcasecmp(s, "on") == 0 || strcmp(s, "1") == 0) {
        return allow_door_always ? MODE_ALWAYS : MODE_AUTO;
    }
    if (allow_door_always) {
        if (strcasecmp(s, "door") == 0 || strcasecmp(s, "occ") == 0) return MODE_DOOR;
        if (strcasecmp(s, "always") == 0) return MODE_ALWAYS;
    }
    return MODE_OFF;
}

static ZoneMode parse_driver_only_str(const char *s) {
    if (!s) return MODE_OFF;
    if (strcasecmp(s, "solo") == 0 || strcasecmp(s, "auto") == 0 ||
        strcasecmp(s, "door") == 0 || strcasecmp(s, "on") == 0 || strcmp(s, "1") == 0) {
        return MODE_SOLO;
    }
    return MODE_OFF;
}

static const char *mode_to_str(ZoneMode m) {
    switch (m) {
        case MODE_AUTO:   return "auto";
        case MODE_DOOR:   return "door";
        case MODE_ALWAYS: return "always";
        case MODE_SOLO:   return "solo";
        default:          return "off";
    }
}

static VentIgnMode parse_vent_ign_str(const char *s) {
    if (!s) return VENT_OFF;
    if (strcasecmp(s, "driver") == 0 || strcasecmp(s, "drv") == 0) return VENT_DRIVER;
    if (strcasecmp(s, "door") == 0 || strcasecmp(s, "auto") == 0 || strcasecmp(s, "occ") == 0) return VENT_DOOR;
    if (strcasecmp(s, "always") == 0 || strcasecmp(s, "on") == 0 || strcmp(s, "1") == 0) return VENT_ALWAYS;
    return VENT_OFF;
}

static const char *vent_ign_to_str(VentIgnMode m) {
    switch (m) {
        case VENT_DRIVER: return "driver";
        case VENT_DOOR:   return "door";
        case VENT_ALWAYS: return "always";
        default:          return "off";
    }
}

static void config_parse_text(AutoHeatConfig *cfg, const char *text) {
    config_init_defaults(cfg);
    if (!text) return;
    int has_t1[NUM_SEATS] = {0, 0, 0, 0};
    int has_t2[NUM_SEATS] = {0, 0, 0, 0};
    int has_t3[NUM_SEATS] = {0, 0, 0, 0};
    const char *p = text;
    while (*p) {
        const char *nl = strchr(p, '\n');
        size_t len = nl ? (size_t)(nl - p) : strlen(p);
        char line[256];
        if (len >= sizeof(line)) len = sizeof(line) - 1;
        memcpy(line, p, len);
        line[len] = '\0';

        char *s = line;
        while (*s && isspace((unsigned char)*s)) s++;
        if (*s && *s != '#') {
            char *eq = strchr(s, '=');
            if (eq) {
                *eq = '\0';
                char *k = s;
                char *v = eq + 1;
                char *kend = eq - 1;
                while (kend >= k && isspace((unsigned char)*kend)) *kend-- = '\0';
                while (*v && isspace((unsigned char)*v)) v++;
                char *vend = v + strlen(v) - 1;
                while (vend >= v && isspace((unsigned char)*vend)) *vend-- = '\0';

                if (strcmp(k, "drv") == 0) cfg->seat_mode[ZONE_DRV] = parse_mode_str(v, 0);
                else if (strcmp(k, "wheel") == 0) cfg->wheel_mode = parse_mode_str(v, 0);
                else if (strcmp(k, "driver_only") == 0) cfg->driver_only_mode = parse_driver_only_str(v);
                else if (strcmp(k, "pas") == 0) cfg->seat_mode[ZONE_PAS] = parse_mode_str(v, 1);
                else if (strcmp(k, "rl") == 0) cfg->seat_mode[ZONE_RL] = parse_mode_str(v, 1);
                else if (strcmp(k, "rr") == 0) cfg->seat_mode[ZONE_RR] = parse_mode_str(v, 1);
                else if (strcmp(k, "t_lvl1") == 0) {
                    int tv = atoi(v);
                    cfg->t_lvl1 = tv;
                    for (int z = 0; z < NUM_SEATS; z++) if (!has_t1[z]) cfg->seat_t1[z] = tv;
                } else if (strcmp(k, "t_lvl2") == 0) {
                    int tv = atoi(v);
                    cfg->t_lvl2 = tv;
                    for (int z = 0; z < NUM_SEATS; z++) if (!has_t2[z]) cfg->seat_t2[z] = tv;
                } else if (strcmp(k, "t_lvl3") == 0) {
                    int tv = atoi(v);
                    cfg->t_lvl3 = tv;
                    for (int z = 0; z < NUM_SEATS; z++) if (!has_t3[z]) cfg->seat_t3[z] = tv;
                } else if (strcmp(k, "drv_t1") == 0) { cfg->seat_t1[ZONE_DRV] = atoi(v); has_t1[ZONE_DRV] = 1; }
                else if (strcmp(k, "drv_t2") == 0)   { cfg->seat_t2[ZONE_DRV] = atoi(v); has_t2[ZONE_DRV] = 1; }
                else if (strcmp(k, "drv_t3") == 0)   { cfg->seat_t3[ZONE_DRV] = atoi(v); has_t3[ZONE_DRV] = 1; }
                else if (strcmp(k, "pas_t1") == 0)   { cfg->seat_t1[ZONE_PAS] = atoi(v); has_t1[ZONE_PAS] = 1; }
                else if (strcmp(k, "pas_t2") == 0)   { cfg->seat_t2[ZONE_PAS] = atoi(v); has_t2[ZONE_PAS] = 1; }
                else if (strcmp(k, "pas_t3") == 0)   { cfg->seat_t3[ZONE_PAS] = atoi(v); has_t3[ZONE_PAS] = 1; }
                else if (strcmp(k, "rl_t1") == 0)    { cfg->seat_t1[ZONE_RL] = atoi(v);  has_t1[ZONE_RL] = 1; }
                else if (strcmp(k, "rl_t2") == 0)    { cfg->seat_t2[ZONE_RL] = atoi(v);  has_t2[ZONE_RL] = 1; }
                else if (strcmp(k, "rl_t3") == 0)    { cfg->seat_t3[ZONE_RL] = atoi(v);  has_t3[ZONE_RL] = 1; }
                else if (strcmp(k, "rr_t1") == 0)    { cfg->seat_t1[ZONE_RR] = atoi(v);  has_t1[ZONE_RR] = 1; }
                else if (strcmp(k, "rr_t2") == 0)    { cfg->seat_t2[ZONE_RR] = atoi(v);  has_t2[ZONE_RR] = 1; }
                else if (strcmp(k, "rr_t3") == 0)    { cfg->seat_t3[ZONE_RR] = atoi(v);  has_t3[ZONE_RR] = 1; }
                else if (strcmp(k, "t_wheel") == 0)  cfg->t_wheel = atoi(v);
                else if (strcmp(k, "vent_ign") == 0) cfg->vent_ign = parse_vent_ign_str(v);
                else if (strcmp(k, "vent_t1") == 0)  cfg->vent_t1 = atoi(v);
                else if (strcmp(k, "vent_t2") == 0)  cfg->vent_t2 = atoi(v);
                else if (strcmp(k, "vent_t3") == 0)  cfg->vent_t3 = atoi(v);
            }
        }
        if (!nl) break;
        p = nl + 1;
    }
    config_normalize(cfg);
}

static void config_load(AutoHeatConfig *cfg) {
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/autoheat.conf", base_dir());
    FILE *fp = fopen(path, "r");
    if (!fp) {
        config_init_defaults(cfg);
        return;
    }
    char buf[2048];
    size_t n = fread(buf, 1, sizeof(buf) - 1, fp);
    buf[n] = '\0';
    fclose(fp);
    config_parse_text(cfg, buf);
}

static int config_any_heater_enabled(const AutoHeatConfig *cfg) {
    if (cfg->wheel_mode != MODE_OFF) return 1;
    for (int i = 0; i < NUM_SEATS; i++) {
        if (cfg->seat_mode[i] != MODE_OFF) return 1;
    }
    return 0;
}

static int config_any_enabled(const AutoHeatConfig *cfg) {
    if (cfg->driver_only_mode != MODE_OFF) return 1;
    if (cfg->vent_ign != VENT_OFF) return 1;
    return config_any_heater_enabled(cfg);
}

/* ============================================================================
 * Pure Hardware Protocol Logic (Seats, Wheel, CAN Decoding, Door Boarding)
 * ============================================================================ */

static int desired_seat_level_zone(double temp_c, const AutoHeatConfig *cfg, int zone) {
    if (zone < 0 || zone >= NUM_SEATS) return 0;
    if (temp_c < (double)cfg->seat_t3[zone]) return 3;
    if (temp_c < (double)cfg->seat_t2[zone]) return 2;
    if (temp_c < (double)cfg->seat_t1[zone]) return 1;
    return 0;
}

static int desired_seat_level(double temp_c, const AutoHeatConfig *cfg) {
    return desired_seat_level_zone(temp_c, cfg, ZONE_DRV);
}

static int seat_heat_steps(uint8_t opt) {
    switch (opt & 0x07) {
        case 1:
        case 5:
            return 2; /* 2-step heat (Low=6, High=8; state 7 does not exist) */
        case 2:
        case 6:
            return 3; /* 3-step heat (Low=6, Med=7, High=8) */
        default:
            return 0; /* 0=none, 3/4=vent-only, 7=invalid */
    }
}

static int desired_seat_level_for_opt(double temp_c, const AutoHeatConfig *cfg, int zone, uint8_t opt) {
    if (zone < 0 || zone >= NUM_SEATS) return 0;
    if (seat_heat_steps(opt) == 2) {
        if (temp_c < (double)cfg->seat_t3[zone]) return 3;
        if (temp_c < (double)cfg->seat_t1[zone]) return 1;
        return 0;
    }
    return desired_seat_level_zone(temp_c, cfg, zone);
}

static uint8_t seat_target_can_state(int desired_lvl, uint8_t opt) {
    int steps = seat_heat_steps(opt);
    if (steps <= 0 || desired_lvl <= 0) return 0;
    if (steps == 2) {
        return (desired_lvl == 1) ? 6 : 8;
    }
    if (desired_lvl == 1) return 6;
    if (desired_lvl == 2) return 7;
    return 8;
}

static int seat_vent_steps(uint8_t opt) {
    switch (opt & 0x07) {
        case 3:
        case 4:
        case 6:
            return 3; /* 3-step ventilation (Low=3, Med=4, High=5) */
        case 5:
            return 2; /* 2-step ventilation (Low=3, High=5; state 4 does not exist) */
        default:
            return 0; /* 0=none/unseen, 1/2=heat-only, 7=invalid */
    }
}

static uint8_t desired_vent_can_state(double temp_c, const AutoHeatConfig *cfg, int seat_seen, uint8_t opt) {
    if (temp_c < (double)cfg->vent_t1) return 0;
    if (seat_seen && seat_vent_steps(opt) == 0) return 0;
    int steps = seat_seen ? seat_vent_steps(opt) : 3;
    if (temp_c >= (double)cfg->vent_t3) return 5;
    if (temp_c >= (double)cfg->vent_t2) return (steps == 2) ? 5 : 4;
    return 3;
}

static int build_seat_4a2_frames(int zone, uint8_t can_state, uint8_t press_out[11], uint8_t rel_out[11]) {
    if (zone < 0 || zone >= NUM_SEATS) return -1;
    if (can_state < 3 || can_state > 8) return -1;

    memset(press_out, 0xFF, 11);
    press_out[0] = 0x04;
    press_out[1] = 0xA2;
    press_out[2] = 0x08;

    switch (zone) {
        case ZONE_DRV: press_out[3 + 4] = (uint8_t)((can_state << 4) | 0x0F); break;
        case ZONE_PAS: press_out[3 + 4] = (uint8_t)(0xF0 | can_state); break;
        case ZONE_RL:  press_out[3 + 5] = (uint8_t)((can_state << 4) | 0x0F); break;
        case ZONE_RR:  press_out[3 + 5] = (uint8_t)(0xF0 | can_state); break;
        default: return -1;
    }

    memset(rel_out, 0xFF, 11);
    rel_out[0] = 0x04;
    rel_out[1] = 0xA2;
    rel_out[2] = 0x08;
    return 0;
}

static void build_wheel_4ca_frames(uint8_t press_out[11], uint8_t rel_out[11]) {
    memset(press_out, 0xFF, 11);
    press_out[0] = 0x04;
    press_out[1] = 0xCA;
    press_out[2] = 0x08;
    press_out[3 + 6] = 0x7F;

    memset(rel_out, 0xFF, 11);
    rel_out[0] = 0x04;
    rel_out[1] = 0xCA;
    rel_out[2] = 0x08;
    rel_out[3 + 6] = 0x3F;
}

/*
 * AppHomeScreen HU_DATC_PE_02 (0x041D) "Driver Only" command:
 *   enable = 1 (ON):  d[4] = 0xFD, followed 150 ms later by neutral d[4] = 0xFF
 *   enable = 0 (OFF): d[4] = 0xFC, followed 150 ms later by neutral d[4] = 0xFF
 */
static void build_driver_only_41d_frames(int enable, uint8_t press_out[11], uint8_t rel_out[11]) {
    memset(press_out, 0xFF, 11);
    press_out[0] = 0x04;
    press_out[1] = 0x1D;
    press_out[2] = 0x08;
    press_out[3 + 4] = enable ? 0xFDu : 0xFCu;

    memset(rel_out, 0xFF, 11);
    rel_out[0] = 0x04;
    rel_out[1] = 0x1D;
    rel_out[2] = 0x08;
}

static void can_snapshot_finalize(CanSnapshot *snap) {
    snap->has_temp = 0;
    snap->temp_c = 0.0;
    /*
     * Prefer CLU_02 (0x226 / 0x08822501, integer C shown on the instrument cluster) whenever it is
     * present and within normal rounding/damping hysteresis (<= 2.0 C) of DATC_04 (0x31C / 0x0C431A02),
     * so user-configured integer C thresholds match the dashboard display 1:1 (#24). If 0x226 differs
     * by > 2.0 C (e.g. a stale cached frame after an overnight temperature swing), trust live 0x31C.
     */
    if (snap->has_31c_m40 && snap->has_226 && snap->temp_226 <= -38.0) {
        snap->has_temp = 1;
        snap->temp_c = -40.0;
    } else if (snap->has_226 && (!snap->has_31c || fabs(snap->temp_226 - snap->temp_31c) <= CLU_31C_MAX_DIFF_C)) {
        snap->has_temp = 1;
        snap->temp_c = snap->temp_226;
    } else if (snap->has_31c) {
        snap->has_temp = 1;
        snap->temp_c = snap->temp_31c;
    }

    snap->hvac_seen = 0;
    snap->hvac_active = 0;
    snap->driver_only_seen = 0;
    snap->driver_only_on = 0;
    snap->ac_seen = 0;
    snap->ac_on = 0;
    snap->auto_seen = 0;
    snap->auto_on = 0;
    snap->recirc_seen = 0;
    snap->recirc_on = 0;
    snap->blower_seen = 0;
    snap->blower_step = 0;
    snap->target_seen = 0;
    snap->target_c = 0.0;

    /* On 2D 11-bit platforms (e.g. CN7_PE Elantra), 0x383/0x384 belong to non-HVAC ECUs.
     * Require a 3DHigh anchor (0x380, 0x382, 29-bit 0x0E038301/0x0E038401, or 3DHigh SHVU/wheel
     * with no 2D frames) before decoding 0x383/0x384. */
    int allow_383_384 = snap->has_380 || snap->has_382 ||
                        snap->is_29bit_383 || snap->is_29bit_384 ||
                        (!snap->saw_2d && (snap->seat_seen[0] || snap->seat_seen[1] || snap->wheel_seen));
    if (allow_383_384 && (snap->has_380 || snap->has_382 || snap->has_383 || snap->has_384)) {
        snap->saw_3dhigh = 1;
        uint8_t blower = snap->has_384 ? (uint8_t)(snap->d384[3] & 0x0Fu) : 0u;
        uint8_t run = snap->has_383 ? (uint8_t)(snap->d383[4] & 0x03u) : 0u;
        uint8_t shown = snap->has_380 ? snap->d380[3] : 0u;

        if (snap->has_380) {
            if (shown == 1u) {
                snap->target_seen = 1;
                snap->target_c = 16.0;
            } else if (shown == 254u) {
                snap->target_seen = 1;
                snap->target_c = 28.0;
            } else if (shown >= 6u && shown <= 26u) {
                snap->target_seen = 1;
                snap->target_c = 14.0 + (double)shown * 0.5;
            }
        }

        if (snap->has_382) {
            /* 0x382 / 0x0E038201 (AppVH VH_ThirdHighCanParser):
             *   d[5] bits 3:2 = DATC_AutoDisp (1 = ON, 0/2 = OFF)
             *   d[6] bits 1:0 = DATC_AcDisp   (1 = ON, 0/2 = OFF)
             *   d[6] bits 3:2 = intake        (1 = Recirc, 0/2 = Fresh) */
            uint8_t auto_bits = (uint8_t)((snap->d382[5] >> 2) & 0x03u);
            uint8_t ac_bits = (uint8_t)(snap->d382[6] & 0x03u);
            uint8_t rec_bits = (uint8_t)((snap->d382[6] >> 2) & 0x03u);
            if (auto_bits <= 2u) {
                snap->auto_seen = 1;
                snap->auto_on = (auto_bits == 1u) ? 1 : 0;
            }
            if (ac_bits <= 2u) {
                snap->ac_seen = 1;
                snap->ac_on = (ac_bits == 1u) ? 1 : 0;
            }
            if (rec_bits <= 2u) {
                snap->recirc_seen = 1;
                snap->recirc_on = (rec_bits == 1u) ? 1 : 0;
            }
        }

        if (snap->has_384 && blower <= 9u) {
            snap->blower_seen = 1;
            snap->blower_step = (blower == 0u) ? 0 : (int)(blower > 1u ? (blower - 1u) : 1u);
        }

        if (snap->has_384 && blower > 0u) {
            snap->hvac_seen = 1;
            snap->hvac_active = 1;
        } else if (snap->has_383 && run == 1u) {
            snap->hvac_seen = 1;
            snap->hvac_active = 1;
        } else if (snap->has_383 && run == 2u) {
            snap->hvac_seen = 1;
            snap->hvac_active = 0;
        } else if (snap->has_380) {
            snap->hvac_seen = 1;
            snap->hvac_active = (shown != 0u && shown != 0xFFu) ? 1 : 0;
        }

        if (snap->has_384) {
            uint8_t do_bits = (uint8_t)((snap->d384[4] >> 4) & 0x03u);
            if (do_bits == 1u) {
                snap->driver_only_seen = 1;
                snap->driver_only_on = 1;
            } else if (do_bits == 0u || do_bits == 2u) {
                snap->driver_only_seen = 1;
                snap->driver_only_on = 0;
            }
        }
    }
}

/*
 * Note on Gen5W_L SocketCAN (`can0` MICOM SPI bridge):
 *   The kernel driver sets CAN_EFF_FLAG (0x80000000) even on standard 11-bit frames (id <= 0x7FF).
 *   Because all 29-bit CAN-FD sub-frame IDs on Gen5W_L are >= 0x00010000 ((key << 8) | chunk),
 *   there is zero overlap with 11-bit IDs (0x000..0x7FF). Always mask with 0x1FFFFFFF and match
 *   both 11-bit and 29-bit IDs regardless of CAN_EFF_FLAG.
 */
static void parse_can_frame_bus(uint32_t raw_id, int is_eff, int is_can1, uint8_t dlc,
                                const uint8_t d[8], CanSnapshot *snap) {
    (void)is_eff;
    if (raw_id & 0x60000000u) return; /* Ignore RTR (0x40000000) and ERR (0x20000000) */
    uint32_t id = raw_id & 0x1FFFFFFFu;
    snap->frames_total++;

    /* Outside temperature: DATC_04 (0x31C / 29-bit 0x0C431A02), 0.5 C resolution */
    if (id == 0x31Cu || id == 0x0C431A02u) {
        if (dlc >= 1) {
            if (d[0] >= 3 && d[0] <= 202) {
                snap->has_31c = 1;
                snap->temp_31c = (double)d[0] * 0.5 - 41.0;
            } else if (d[0] == 2) {
                snap->has_31c_m40 = 1;
            }
        }
    }

    /* Outside temperature fallback: CLU_02 (0x226 / 29-bit 0x08822501), 1.0 C resolution */
    if (id == 0x226u || id == 0x08822501u) {
        if (dlc >= 4 && d[3] >= 1 && d[3] <= 140) {
            snap->has_226 = 1;
            snap->temp_226 = (double)d[3] - 40.0;
        }
    }

    /* 4 Seat Heat/Vent Unit status frames (AppVH VH_ThirdHighCanParser) */
    if (dlc >= 1) {
        int z = -1;
        if (id == 0x496u) z = ZONE_DRV;
        else if (id == 0x475u) z = ZONE_PAS;
        else if (id == 0x438u) z = ZONE_RL;
        else if (id == 0x453u) z = ZONE_RR;
        if (z >= 0) {
            snap->seat_seen[z] = 1;
            snap->seat_opt[z] = (uint8_t)(d[0] & 0x07);
            snap->seat_state[z] = (uint8_t)((d[0] >> 3) & 0x0F);
            snap->saw_3dhigh = 1;
        }
    }

    /* ICU_08_200ms (0x418): steering wheel heater status (d[1] bit 2 = 0x04),
     * plus Rear Left / Rear Right SBR pressure mat & belt status when received on can1
     * (TmsFgApp canInterface::set_ICU_08_200ms / ValetModeCommon::checkBeltAndSeatStatus). */
    if (id == 0x418u && dlc >= 2) {
        snap->wheel_seen = 1;
        snap->wheel_on = (d[1] & 0x04) ? 1 : 0;
        snap->saw_3dhigh = 1;
        if (is_can1 && dlc >= 3) {
            uint8_t rl_sbr = (uint8_t)((d[2] >> 2) & 0x03u);
            uint8_t rr_sbr = (uint8_t)((d[2] >> 4) & 0x03u);
            if (rl_sbr != 3u) {
                snap->sbr_seen_mask |= (uint8_t)(1u << ZONE_RL);
                if (rl_sbr == 1u) snap->sbr_occ_mask |= (uint8_t)(1u << ZONE_RL);
                else              snap->sbr_occ_mask &= (uint8_t)~(1u << ZONE_RL);
            }
            if (rr_sbr != 3u) {
                snap->sbr_seen_mask |= (uint8_t)(1u << ZONE_RR);
                if (rr_sbr == 1u) snap->sbr_occ_mask |= (uint8_t)(1u << ZONE_RR);
                else              snap->sbr_occ_mask &= (uint8_t)~(1u << ZONE_RR);
            }
        }
    }

    /* ICU_02_200ms (0x411):
     *   - On can0 (MICOM SPI 3M E-GMP layout, TmsFgApp check_ICU_02_200ms_3M):
     *     d[3] bits 1:0 = Drv door, d[4] bits 3:2 = Pas door, d[6] bits 5:4 = RL door, d[7] bits 1:0 = RR door.
     *   - On can1 (direct vehicle CAN, TmsFgApp canInterface::set_ICU_02_200ms):
     *     d[4] bits 5:4 = Warn_AsstStBltSwSta, d[5] bits 3:2 = Warn_DrvStBltSwSta,
     *     d[5] bits 7:6 = Warn_PassStOccSta (1 = front passenger seat pressure sensor occupied). */
    if (id == 0x411u && dlc >= 8) {
        if (!is_can1) {
            uint8_t dm = 0;
            if ((d[3] & 0x03u) == 1u)        dm |= (uint8_t)(1u << ZONE_DRV);
            if (((d[4] >> 2) & 0x03u) == 1u) dm |= (uint8_t)(1u << ZONE_PAS);
            if (((d[6] >> 4) & 0x03u) == 1u) dm |= (uint8_t)(1u << ZONE_RL);
            if ((d[7] & 0x03u) == 1u)        dm |= (uint8_t)(1u << ZONE_RR);
            snap->can_door_open_mask = dm;
        } else {
            uint8_t ast_blt = (uint8_t)((d[4] >> 4) & 0x03u);
            uint8_t drv_blt = (uint8_t)((d[5] >> 2) & 0x03u);
            uint8_t pas_occ = (uint8_t)((d[5] >> 6) & 0x03u);
            if (drv_blt != 3u) {
                snap->sbr_seen_mask |= (uint8_t)(1u << ZONE_DRV);
                if (drv_blt == 1u) snap->sbr_occ_mask |= (uint8_t)(1u << ZONE_DRV);
            }
            if (ast_blt != 3u || pas_occ != 3u) {
                snap->sbr_seen_mask |= (uint8_t)(1u << ZONE_PAS);
                if (ast_blt == 1u || pas_occ == 1u) snap->sbr_occ_mask |= (uint8_t)(1u << ZONE_PAS);
                else                                snap->sbr_occ_mask &= (uint8_t)~(1u << ZONE_PAS);
            }
        }
    }

    /* ICU_03_200ms (0x412) & CGW1 (0x541) on can1 (TmsFgApp ValetModeCommon) */
    if (is_can1 && id == 0x412u && dlc >= 3) {
        uint8_t drv_occ = (uint8_t)((d[2] >> 2) & 0x07u);
        if (drv_occ != 7u) {
            snap->sbr_seen_mask |= (uint8_t)(1u << ZONE_DRV);
            if (drv_occ == 1u) snap->sbr_occ_mask |= (uint8_t)(1u << ZONE_DRV);
        }
    }
    if (is_can1 && id == 0x541u && dlc >= 2) {
        uint8_t drv_sw = (uint8_t)((d[1] >> 2) & 0x03u);
        uint8_t ast_sw = (uint8_t)((d[1] >> 6) & 0x03u);
        if (drv_sw != 3u) {
            snap->sbr_seen_mask |= (uint8_t)(1u << ZONE_DRV);
            if (drv_sw != 0u) snap->sbr_occ_mask |= (uint8_t)(1u << ZONE_DRV);
        }
        if (ast_sw != 3u) {
            snap->sbr_seen_mask |= (uint8_t)(1u << ZONE_PAS);
            if (ast_sw == 2u) snap->sbr_occ_mask |= (uint8_t)(1u << ZONE_PAS);
        }
    }

    /* 3DHigh / 3DExtend DATC climate frames (0x380..0x384 and 29-bit 0x0E038001..0x0E038401) */
    if ((id == 0x380u || id == 0x0E038001u) && dlc >= 8) {
        snap->has_380 = 1;
        memcpy(snap->d380, d, 8);
        snap->saw_3dhigh = 1;
    } else if ((id == 0x382u || id == 0x0E038201u) && dlc >= 8) {
        snap->has_382 = 1;
        memcpy(snap->d382, d, 8);
        snap->saw_3dhigh = 1;
    } else if ((id == 0x383u || id == 0x0E038301u) && dlc >= 8) {
        snap->has_383 = 1;
        if (id > 0x7FFu) {
            snap->is_29bit_383 = 1;
            snap->saw_3dhigh = 1;
        }
        memcpy(snap->d383, d, 8);
    } else if ((id == 0x384u || id == 0x0E038401u) && dlc >= 8) {
        snap->has_384 = 1;
        if (id > 0x7FFu) {
            snap->is_29bit_384 = 1;
            snap->saw_3dhigh = 1;
        }
        memcpy(snap->d384, d, 8);
    }

    /* 2D SecondeLow climate markers */
    if ((id >= 0x131u && id <= 0x135u) || id == 0x15Eu || id == 0x19Eu) {
        snap->saw_2d = 1;
    }
}

static void parse_can_frame(uint32_t raw_id, int is_eff, uint8_t dlc, const uint8_t d[8], CanSnapshot *snap) {
    parse_can_frame_bus(raw_id, is_eff, 0, dlc, d, snap);
}

static void door_tracker_init(DoorTracker *dt) {
    memset(dt, 0, sizeof(*dt));
}

static void door_tracker_on_ign_edge(DoorTracker *dt, int new_ign_on, int64_t now_ms) {
    if (!new_ign_on) {
        dt->ign_off_ms = now_ms;
        dt->saw_all_locked_since_ign_off = (dt->cur_open_mask == 0 && dt->cur_unlock_mask == 0) ? 1 : 0;
        for (int i = 0; i < NUM_SEATS; i++) {
            dt->pre_ign_boarded_ms[i] = 0;
        }
        dt->live_boarded_mask = 0;
    } else {
        dt->live_boarded_mask = 0;
    }
}

/*
 * Process MICOM 0x834B NotifyTMUBCANCARIFEvent byte[0]:
 *   low nibble  (0x01..0x08) = Unlock DD, AD, RL, RR (0x00 = all locked)
 *   high nibble (0x10..0x80) = Open   DD, AD, RL, RR
 * Returns bitmask (1<<zone) of doors newly opened while ign_on == 1.
 */
static int door_tracker_on_carif(DoorTracker *dt, uint8_t b0, int64_t now_ms, int ign_on) {
    uint8_t open_mask = (uint8_t)((b0 >> 4) & 0x0F);
    uint8_t unlock_mask = (uint8_t)(b0 & 0x0F);
    uint8_t newly_opened = (uint8_t)(open_mask & ~dt->cur_open_mask);

    dt->cur_open_mask = open_mask;
    dt->cur_unlock_mask = unlock_mask;

    if (!ign_on) {
        if (b0 == 0x00) {
            /* All 4 doors closed and locked: clear any prior exit/entry history */
            for (int i = 0; i < NUM_SEATS; i++) dt->pre_ign_boarded_ms[i] = 0;
            dt->saw_all_locked_since_ign_off = 1;
            return 0;
        }
        /* Ignore passenger exit door openings right after IGN OFF if car was not locked yet */
        if (dt->ign_off_ms > 0 && !dt->saw_all_locked_since_ign_off &&
            (now_ms - dt->ign_off_ms) < EXIT_COOLDOWN_MS) {
            return 0;
        }
        for (int i = 0; i < NUM_SEATS; i++) {
            if (open_mask & (1u << i)) {
                dt->pre_ign_boarded_ms[i] = now_ms > 0 ? now_ms : 1;
            }
        }
        return 0;
    }

    int live_new = 0;
    for (int i = 0; i < NUM_SEATS; i++) {
        if ((open_mask & (1u << i)) || (newly_opened & (1u << i))) {
            dt->live_boarded_mask |= (1 << i);
            if (newly_opened & (1u << i)) {
                live_new |= (1 << i);
            }
        }
    }
    return live_new;
}

static int door_zone_is_boarded(const DoorTracker *dt, int zone, int64_t eval_ms) {
    if (zone < 0 || zone >= NUM_SEATS) return 0;
    if (dt->cur_open_mask & (1u << zone)) return 1;
    if (dt->live_boarded_mask & (1 << zone)) return 1;
    int64_t t = dt->pre_ign_boarded_ms[zone];
    if (t > 0 && (eval_ms <= t || (eval_ms - t) <= PRE_IGN_EXPIRE_MS)) {
        return 1;
    }
    return 0;
}

static int zone_is_occupied(const DoorTracker *dt, const CanSnapshot *snap, int zone, int64_t eval_ms) {
    if (zone < 0 || zone >= NUM_SEATS) return 0;
    if (dt && door_zone_is_boarded(dt, zone, eval_ms)) return 1;
    if (snap) {
        if (snap->can_door_open_mask & (1u << zone)) return 1;
        if (snap->sbr_occ_mask & (1u << zone)) return 1;
    }
    return 0;
}

static int any_passenger_occupied(const DoorTracker *dt, const CanSnapshot *snap, int64_t eval_ms) {
    for (int z = ZONE_PAS; z < NUM_SEATS; z++) {
        if (zone_is_occupied(dt, snap, z, eval_ms)) return 1;
    }
    return 0;
}

static void clu_temp_cache_save(double temp_226, int64_t now_ms) {
    if (now_ms <= 0) return;
    char path[PATH_MAX];
    char tmp[PATH_MAX];
    snprintf(path, sizeof(path), "%s/autoheat.clu_temp", run_dir());
    snprintf(tmp, sizeof(tmp), "%s/autoheat.clu_temp.tmp.%d", run_dir(), (int)getpid());
    FILE *fp = fopen(tmp, "w");
    if (!fp) return;
    fprintf(fp, "temp_226=%.1f\nsaved_ms=%lld\n", temp_226, (long long)now_ms);
    fclose(fp);
    chmod(tmp, 0644);
    smack_floor(tmp);
    (void)rename(tmp, path);
    smack_floor(path);
}

static void clu_temp_cache_apply(CanSnapshot *snap, int64_t now_ms) {
    if (!snap || snap->has_226 || !snap->has_31c || now_ms <= 0) return;
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/autoheat.clu_temp", run_dir());
    FILE *fp = fopen(path, "r");
    if (!fp) return;
    int got_t = 0;
    double c_temp = 0.0;
    int64_t saved_ms = -1;
    char line[128];
    while (fgets(line, sizeof(line), fp)) {
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        if (strcmp(line, "temp_226") == 0) {
            c_temp = strtod(eq + 1, NULL);
            got_t = 1;
        } else if (strcmp(line, "saved_ms") == 0) {
            saved_ms = (int64_t)strtoll(eq + 1, NULL, 10);
        }
    }
    fclose(fp);
    if (!got_t || saved_ms <= 0 || now_ms < saved_ms) return;
    if ((now_ms - saved_ms) > CLU_CACHE_EXPIRE_MS) return;
    if (c_temp < -39.0 || c_temp > 100.0) return;
    if (fabs(c_temp - snap->temp_31c) <= CLU_31C_MAX_DIFF_C) {
        snap->used_cached_226 = 1;
        snap->cached_226 = c_temp;
        snap->has_temp = 1;
        snap->temp_c = c_temp;
    }
}

static void door_tracker_save(const DoorTracker *dt, int ign_on, int64_t now_ms) {
    if (!dt) return;
    char path[PATH_MAX];
    char tmp[PATH_MAX];
    snprintf(path, sizeof(path), "%s/autoheat.doors", run_dir());
    snprintf(tmp, sizeof(tmp), "%s/autoheat.doors.tmp.%d", run_dir(), (int)getpid());
    FILE *fp = fopen(tmp, "w");
    if (!fp) return;

    long long ign_off_age = -1;
    if (dt->ign_off_ms > 0 && now_ms >= dt->ign_off_ms) {
        ign_off_age = (long long)(now_ms - dt->ign_off_ms);
    }
    long long pre_age[NUM_SEATS];
    for (int i = 0; i < NUM_SEATS; i++) {
        if (dt->pre_ign_boarded_ms[i] > 0 && now_ms >= dt->pre_ign_boarded_ms[i]) {
            pre_age[i] = (long long)(now_ms - dt->pre_ign_boarded_ms[i]);
        } else {
            pre_age[i] = -1;
        }
    }

    fprintf(fp,
            "ign_on=%d\n"
            "open_mask=%u\n"
            "unlock_mask=%u\n"
            "live_mask=%d\n"
            "saw_locked=%d\n"
            "saved_ms=%lld\n"
            "ign_off_age_ms=%lld\n"
            "pre_age_0=%lld\n"
            "pre_age_1=%lld\n"
            "pre_age_2=%lld\n"
            "pre_age_3=%lld\n",
            ign_on ? 1 : 0,
            (unsigned)dt->cur_open_mask,
            (unsigned)dt->cur_unlock_mask,
            dt->live_boarded_mask,
            dt->saw_all_locked_since_ign_off ? 1 : 0,
            (long long)now_ms,
            ign_off_age,
            pre_age[0], pre_age[1], pre_age[2], pre_age[3]);
    fclose(fp);
    chmod(tmp, 0644);
    smack_floor(tmp);
    (void)rename(tmp, path);
    smack_floor(path);
}

static int door_tracker_load(DoorTracker *dt, int *ign_on_out, int64_t now_ms) {
    if (!dt) return -1;
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/autoheat.doors", run_dir());
    FILE *fp = fopen(path, "r");
    if (!fp) return -1;

    door_tracker_init(dt);
    int ign_on = 0;
    int64_t saved_ms = -1;
    int64_t ign_off_age = -1;
    int64_t pre_age[NUM_SEATS] = { -1, -1, -1, -1 };
    char line[128];
    while (fgets(line, sizeof(line), fp)) {
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq = '\0';
        const char *k = line;
        const char *v = eq + 1;
        if (strcmp(k, "ign_on") == 0) ign_on = atoi(v) ? 1 : 0;
        else if (strcmp(k, "open_mask") == 0) dt->cur_open_mask = (uint8_t)(strtoul(v, NULL, 10) & 0x0Fu);
        else if (strcmp(k, "unlock_mask") == 0) dt->cur_unlock_mask = (uint8_t)(strtoul(v, NULL, 10) & 0x0Fu);
        else if (strcmp(k, "live_mask") == 0) dt->live_boarded_mask = atoi(v) & 0x0F;
        else if (strcmp(k, "saw_locked") == 0) dt->saw_all_locked_since_ign_off = atoi(v) ? 1 : 0;
        else if (strcmp(k, "saved_ms") == 0) saved_ms = (int64_t)strtoll(v, NULL, 10);
        else if (strcmp(k, "ign_off_age_ms") == 0) ign_off_age = (int64_t)strtoll(v, NULL, 10);
        else if (strcmp(k, "pre_age_0") == 0) pre_age[0] = (int64_t)strtoll(v, NULL, 10);
        else if (strcmp(k, "pre_age_1") == 0) pre_age[1] = (int64_t)strtoll(v, NULL, 10);
        else if (strcmp(k, "pre_age_2") == 0) pre_age[2] = (int64_t)strtoll(v, NULL, 10);
        else if (strcmp(k, "pre_age_3") == 0) pre_age[3] = (int64_t)strtoll(v, NULL, 10);
    }
    fclose(fp);

    if (saved_ms < 0 || now_ms < saved_ms) return -1;
    int64_t delta = now_ms - saved_ms;
    if (ign_off_age >= 0) {
        int64_t total_off = ign_off_age + delta;
        dt->ign_off_ms = (now_ms > total_off) ? (now_ms - total_off) : 1;
    }
    for (int i = 0; i < NUM_SEATS; i++) {
        if (pre_age[i] >= 0) {
            int64_t total_age = pre_age[i] + delta;
            if (total_age <= PRE_IGN_EXPIRE_MS) {
                dt->pre_ign_boarded_ms[i] = (now_ms > total_age) ? (now_ms - total_age) : 1;
            }
        }
    }
    if (ign_on_out) *ign_on_out = ign_on;
    return 0;
}

static int detect_oem_2d_proc(void) {
    DIR *d = opendir("/proc");
    if (!d) return 0;
    int is_2d = 0;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (de->d_name[0] < '0' || de->d_name[0] > '9') continue;
        char cpath[128];
        snprintf(cpath, sizeof(cpath), "/proc/%s/cmdline", de->d_name);
        int fd = open(cpath, O_RDONLY);
        if (fd < 0) continue;
        char buf[512];
        ssize_t n = read(fd, buf, sizeof(buf) - 1);
        close(fd);
        if (n <= 0) continue;
        buf[n] = '\0';

        /* Check OEM /app/bin/CANService <arg1> <gen_id> where gen_id == "0" means 2D SecondeLow */
        const char *argv0 = buf;
        size_t l0 = strlen(argv0);
        if (l0 >= 10 && strcmp(argv0 + l0 - 10, "CANService") == 0 &&
            strncmp(argv0, "/run/", 5) != 0 && strncmp(argv0, "/tmp/", 5) != 0) {
            const char *p = argv0 + l0 + 1;
            const char *end = buf + n;
            int idx = 1;
            while (p < end) {
                size_t al = strlen(p);
                if (al > 0) {
                    if (idx == 2) {
                        if (strcmp(p, "0") == 0) is_2d = 1;
                        break;
                    }
                    idx++;
                }
                p += al + 1;
            }
            if (is_2d) break;
        }
    }
    closedir(d);
    return is_2d;
}

/* ============================================================================
 * Minimal Raw D-Bus Wire Protocol Client (Zero External Binary Dependencies)
 * ============================================================================ */

#define DBUS_RX_CAP 65536

typedef struct {
    int fd;
    uint32_t next_serial;
    uint8_t rx_buf[DBUS_RX_CAP];
    size_t rx_len;
} DbusConn;

typedef struct {
    uint8_t msg_type;
    uint32_t serial;
    uint32_t reply_serial;
    char interface_name[128];
    char member_name[128];
    char signature[32];
    const uint8_t *body;
    uint32_t body_len;
} DbusMsgView;

static void dbus_conn_init(DbusConn *c) {
    c->fd = -1;
    c->next_serial = 1;
    c->rx_len = 0;
}

static void dbus_conn_close(DbusConn *c) {
    if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
    c->rx_len = 0;
}

static int write_full_timeout(int fd, const uint8_t *buf, size_t len, int timeout_ms) {
    size_t off = 0;
    int64_t deadline = monotonic_ms() + timeout_ms;
    while (off < len) {
        int64_t rem = deadline - monotonic_ms();
        if (rem <= 0) return -ETIMEDOUT;
        struct pollfd pfd;
        pfd.fd = fd;
        pfd.events = POLLOUT;
        int rc = poll(&pfd, 1, (int)rem);
        if (rc < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        if (rc == 0) return -ETIMEDOUT;
        ssize_t n = write(fd, buf + off, len - off);
        if (n < 0) {
            if (errno == EINTR || errno == EAGAIN) continue;
            return -errno;
        }
        if (n == 0) return -EPIPE;
        off += (size_t)n;
    }
    return 0;
}

static size_t pad_to(uint8_t *buf, size_t pos, size_t align) {
    size_t rem = pos % align;
    if (rem == 0) return pos;
    size_t add = align - rem;
    memset(buf + pos, 0, add);
    return pos + add;
}

static void put_u32_le(uint8_t *p, uint32_t v) {
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
    p[2] = (uint8_t)((v >> 16) & 0xFFu);
    p[3] = (uint8_t)((v >> 24) & 0xFFu);
}

static uint32_t get_u32_le(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) | ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static size_t append_hdr_field(uint8_t *buf, size_t pos, uint8_t code, char sig, const char *str) {
    pos = pad_to(buf, pos, 8);
    buf[pos++] = code;
    buf[pos++] = 1;
    buf[pos++] = (uint8_t)sig;
    buf[pos++] = 0;
    size_t slen = strlen(str);
    if (sig == 'g') {
        buf[pos++] = (uint8_t)slen;
    } else {
        pos = pad_to(buf, pos, 4);
        put_u32_le(buf + pos, (uint32_t)slen);
        pos += 4;
    }
    memcpy(buf + pos, str, slen);
    pos += slen;
    buf[pos++] = 0;
    return pos;
}

static int dbus_send_call(DbusConn *c, const char *dest, const char *path, const char *iface,
                          const char *member, const char *sig, const uint8_t *body, size_t body_len,
                          uint32_t *serial_out) {
    if (c->fd < 0) return -ENOTCONN;
    uint8_t msg[2048];
    if (body_len > 1024) return -EMSGSIZE;

    uint32_t serial = c->next_serial++;
    if (c->next_serial == 0) c->next_serial = 1;

    msg[0] = 'l';
    msg[1] = 1; /* METHOD_CALL */
    msg[2] = 0;
    msg[3] = 1;
    put_u32_le(msg + 4, (uint32_t)body_len);
    put_u32_le(msg + 8, serial);
    put_u32_le(msg + 12, 0);

    size_t pos = 16;
    if (path && *path) pos = append_hdr_field(msg, pos, 1, 'o', path);
    if (iface && *iface) pos = append_hdr_field(msg, pos, 2, 's', iface);
    if (member && *member) pos = append_hdr_field(msg, pos, 3, 's', member);
    if (dest && *dest) pos = append_hdr_field(msg, pos, 6, 's', dest);
    if (sig && *sig) pos = append_hdr_field(msg, pos, 8, 'g', sig);

    put_u32_le(msg + 12, (uint32_t)(pos - 16));
    pos = pad_to(msg, pos, 8);
    if (body && body_len > 0) {
        memcpy(msg + pos, body, body_len);
        pos += body_len;
    }

    if (serial_out) *serial_out = serial;
    return write_full_timeout(c->fd, msg, pos, 2000);
}

/*
 * Try to parse one complete D-Bus message from c->rx_buf.
 * Note: caller MUST finish inspecting `out->body` BEFORE calling dbus_consume_msg().
 * Returns >0 (total message bytes) if complete, 0 if more bytes needed, <0 on protocol error.
 */
static ssize_t dbus_peek_msg(const DbusConn *c, DbusMsgView *out) {
    if (c->rx_len < 16) return 0;
    const uint8_t *h = c->rx_buf;
    if (h[0] != 'l' || h[3] != 1) return -EBADMSG;

    uint32_t body_len = get_u32_le(h + 4);
    uint32_t serial = get_u32_le(h + 8);
    uint32_t fields_len = get_u32_le(h + 12);
    if (body_len > 32768 || fields_len > 16384) return -EBADMSG;

    size_t padded_fields = ((size_t)fields_len + 7u) & ~7u;
    size_t total = 16u + padded_fields + (size_t)body_len;
    if (total > DBUS_RX_CAP) return -EMSGSIZE;
    if (c->rx_len < total) return 0;

    memset(out, 0, sizeof(*out));
    out->msg_type = h[1];
    out->serial = serial;
    out->body = h + 16u + padded_fields;
    out->body_len = body_len;

    const uint8_t *f = h + 16;
    size_t at = 0;
    while (at < (size_t)fields_len) {
        if (at + 4 > (size_t)fields_len) break;
        uint8_t code = f[at];
        uint8_t sig_len = f[at + 1];
        char kind = (char)f[at + 2];
        size_t val_off = at + 2u + (size_t)sig_len + 1u;
        if (val_off > (size_t)fields_len) break;

        size_t end = val_off;
        if (kind == 'u' || kind == 'i' || kind == 'b') {
            val_off = (val_off + 3u) & ~3u;
            if (val_off + 4u > (size_t)fields_len) break;
            if (code == 5) out->reply_serial = get_u32_le(f + val_off);
            end = val_off + 4u;
        } else if (kind == 's' || kind == 'o') {
            val_off = (val_off + 3u) & ~3u;
            if (val_off + 4u > (size_t)fields_len) break;
            uint32_t slen = get_u32_le(f + val_off);
            if (val_off + 4u + (size_t)slen + 1u > (size_t)fields_len) break;
            const char *str = (const char *)(f + val_off + 4u);
            if (code == 2) snprintf(out->interface_name, sizeof(out->interface_name), "%.*s", (int)slen, str);
            else if (code == 3) snprintf(out->member_name, sizeof(out->member_name), "%.*s", (int)slen, str);
            end = val_off + 4u + (size_t)slen + 1u;
        } else if (kind == 'g') {
            if (val_off + 1u > (size_t)fields_len) break;
            uint8_t glen = f[val_off];
            if (val_off + 1u + (size_t)glen + 1u > (size_t)fields_len) break;
            const char *str = (const char *)(f + val_off + 1u);
            if (code == 8) snprintf(out->signature, sizeof(out->signature), "%.*s", (int)glen, str);
            end = val_off + 1u + (size_t)glen + 1u;
        } else if (kind == 'y') {
            end = val_off + 1u;
        } else if (kind == 'n' || kind == 'q') {
            val_off = (val_off + 1u) & ~1u;
            end = val_off + 2u;
        } else if (kind == 'x' || kind == 't' || kind == 'd') {
            val_off = (val_off + 7u) & ~7u;
            end = val_off + 8u;
        } else {
            /* Unhandled header variant type; body bounds remain known, stop header scan cleanly */
            break;
        }
        at = (end + 7u) & ~7u;
    }

    return (ssize_t)total;
}

static void dbus_consume_msg(DbusConn *c, size_t nbytes) {
    if (nbytes >= c->rx_len) {
        c->rx_len = 0;
    } else {
        memmove(c->rx_buf, c->rx_buf + nbytes, c->rx_len - nbytes);
        c->rx_len -= nbytes;
    }
}

static int dbus_fill_once(DbusConn *c, int timeout_ms) {
    if (c->fd < 0) return -ENOTCONN;
    if (c->rx_len >= DBUS_RX_CAP) return -EMSGSIZE;
    if (timeout_ms >= 0) {
        struct pollfd pfd;
        pfd.fd = c->fd;
        pfd.events = POLLIN;
        int rc = poll(&pfd, 1, timeout_ms);
        if (rc < 0) return (errno == EINTR) ? 0 : -errno;
        if (rc == 0) return -ETIMEDOUT;
    }
    ssize_t n = read(c->fd, c->rx_buf + c->rx_len, DBUS_RX_CAP - c->rx_len);
    if (n < 0) {
        if (errno == EINTR || errno == EAGAIN) return 0;
        return -errno;
    }
    if (n == 0) return -EPIPE;
    c->rx_len += (size_t)n;
    return (int)n;
}

static int dbus_wait_reply(DbusConn *c, uint32_t want_serial, int timeout_ms, int32_t *i32_out) {
    int64_t deadline = monotonic_ms() + timeout_ms;
    for (int guard = 0; guard < 128; guard++) {
        DbusMsgView mv;
        ssize_t mlen = dbus_peek_msg(c, &mv);
        if (mlen < 0) return (int)mlen;
        if (mlen > 0) {
            if (mv.reply_serial == want_serial) {
                int rc = (mv.msg_type == 2) ? 0 : -EPROTO;
                if (rc == 0 && i32_out && mv.body_len >= 4) {
                    *i32_out = (int32_t)get_u32_le(mv.body);
                }
                dbus_consume_msg(c, (size_t)mlen);
                return rc;
            }
            dbus_consume_msg(c, (size_t)mlen);
            continue;
        }
        int64_t rem = deadline - monotonic_ms();
        if (rem <= 0) return -ETIMEDOUT;
        int frc = dbus_fill_once(c, (int)rem);
        if (frc < 0) return frc;
    }
    return -EPROTO;
}

static int dbus_auth_and_hello(DbusConn *c) {
    char uid_str[32];
    snprintf(uid_str, sizeof(uid_str), "%u", (unsigned)getuid());
    char auth_cmd[128];
    size_t pos = 0;
    auth_cmd[pos++] = '\0';
    pos += (size_t)snprintf(auth_cmd + pos, sizeof(auth_cmd) - pos, "AUTH EXTERNAL ");
    for (size_t i = 0; uid_str[i] && pos + 4 < sizeof(auth_cmd); i++) {
        pos += (size_t)snprintf(auth_cmd + pos, sizeof(auth_cmd) - pos, "%02x", (unsigned char)uid_str[i]);
    }
    auth_cmd[pos++] = '\r';
    auth_cmd[pos++] = '\n';

    int rc = write_full_timeout(c->fd, (const uint8_t *)auth_cmd, pos, 2000);
    if (rc != 0) return rc;

    char line[512];
    size_t lpos = 0;
    int64_t deadline = monotonic_ms() + 2000;
    while (lpos + 1 < sizeof(line)) {
        int64_t rem = deadline - monotonic_ms();
        if (rem <= 0) return -ETIMEDOUT;
        struct pollfd pfd;
        pfd.fd = c->fd;
        pfd.events = POLLIN;
        int prc = poll(&pfd, 1, (int)rem);
        if (prc < 0) {
            if (errno == EINTR) continue;
            return -errno;
        }
        if (prc == 0) return -ETIMEDOUT;
        char ch = 0;
        ssize_t n = read(c->fd, &ch, 1);
        if (n <= 0) return -EPIPE;
        line[lpos++] = ch;
        if (lpos >= 2 && line[lpos - 2] == '\r' && line[lpos - 1] == '\n') break;
    }
    line[lpos] = '\0';
    if (strncmp(line, "OK ", 3) != 0) return -EACCES;

    rc = write_full_timeout(c->fd, (const uint8_t *)"BEGIN\r\n", 7, 2000);
    if (rc != 0) return rc;

    uint32_t ser = 0;
    rc = dbus_send_call(c, "org.freedesktop.DBus", "/org/freedesktop/DBus",
                        "org.freedesktop.DBus", "Hello", NULL, NULL, 0, &ser);
    if (rc != 0) return rc;
    return dbus_wait_reply(c, ser, 2000, NULL);
}

static int connect_unix_addr(const char *path, int is_abstract) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -errno;
    int fl = fcntl(fd, F_GETFD, 0);
    if (fl >= 0) fcntl(fd, F_SETFD, fl | FD_CLOEXEC);

    struct sockaddr_un addr;
    memset(&addr, 0, sizeof(addr));
    addr.sun_family = AF_UNIX;
    size_t plen = strlen(path);

    if (is_abstract) {
#ifdef __linux__
        if (plen + 1 > sizeof(addr.sun_path)) {
            close(fd);
            return -ENAMETOOLONG;
        }
        addr.sun_path[0] = '\0';
        memcpy(addr.sun_path + 1, path, plen);
        socklen_t alen = (socklen_t)(offsetof(struct sockaddr_un, sun_path) + 1u + plen);
        if (connect(fd, (struct sockaddr *)&addr, alen) != 0) {
            int e = -errno;
            close(fd);
            return e;
        }
        return fd;
#else
        close(fd);
        return -ENOSYS;
#endif
    }

    if (plen >= sizeof(addr.sun_path)) {
        close(fd);
        return -ENAMETOOLONG;
    }
    memcpy(addr.sun_path, path, plen + 1);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = -errno;
        close(fd);
        return e;
    }
    return fd;
}

static int dbus_connect_system(DbusConn *c) {
    dbus_conn_close(c);
    const char *socks[2] = { "/run/dbus/system_bus_socket", "/var/run/dbus/system_bus_socket" };
    const char *ov = getenv("IONIQAPP_SYSTEM_BUS_PATH");
    if (ov && *ov) {
        socks[0] = ov;
        socks[1] = ov;
    }
    int fd = connect_unix_addr(socks[0], 0);
    if (fd < 0 && socks[1] != socks[0]) fd = connect_unix_addr(socks[1], 0);
    if (fd < 0) return fd;

    c->fd = fd;
    int rc = dbus_auth_and_hello(c);
    if (rc != 0) {
        dbus_conn_close(c);
        return rc;
    }
    return 0;
}

static int read_first_line(const char *path, char *out, size_t cap) {
    out[0] = '\0';
    FILE *fp = fopen(path, "r");
    if (!fp) return -1;
    if (!fgets(out, (int)cap, fp)) {
        fclose(fp);
        return -1;
    }
    fclose(fp);
    size_t l = strlen(out);
    while (l > 0 && (out[l - 1] == '\r' || out[l - 1] == '\n' || out[l - 1] == ' ')) {
        out[--l] = '\0';
    }
    return l > 0 ? 0 : -1;
}

static int discover_session_bus_addr(char *out, size_t cap) {
    const char *env_a = getenv("DBUS_SESSION_BUS_ADDRESS");
    if (env_a && *env_a) {
        snprintf(out, cap, "%s", env_a);
        return 0;
    }
    char line[512];
    if (read_first_line("/tmp/session_appmgr", line, sizeof(line)) == 0) {
        snprintf(out, cap, "%s", line);
        return 0;
    }
    FILE *fp = fopen("/tmp/session_appmgr.env", "r");
    if (fp) {
        while (fgets(line, sizeof(line), fp)) {
            char *p = strstr(line, "DBUS_SESSION_BUS_ADDRESS=");
            if (p) {
                p += strlen("DBUS_SESSION_BUS_ADDRESS=");
                if (*p == '"' || *p == '\'') p++;
                size_t l = strcspn(p, "\"'\r\n");
                if (l > 0) {
                    if (l >= cap) l = cap - 1;
                    memcpy(out, p, l);
                    out[l] = '\0';
                    fclose(fp);
                    return 0;
                }
            }
        }
        fclose(fp);
    }
    return -1;
}

static int dbus_connect_session(DbusConn *c) {
    dbus_conn_close(c);
    char raw[512];
    if (discover_session_bus_addr(raw, sizeof(raw)) != 0) return -ENOENT;

    int is_abs = 0;
    const char *p = NULL;
    if ((p = strstr(raw, "unix:abstract=")) != NULL) {
        p += strlen("unix:abstract=");
        is_abs = 1;
    } else if ((p = strstr(raw, "unix:path=")) != NULL) {
        p += strlen("unix:path=");
        is_abs = 0;
    } else {
        return -EINVAL;
    }

    size_t plen = strcspn(p, ",;\r\n");
    if (plen == 0 || plen >= 256) return -EINVAL;
    char spath[256];
    memcpy(spath, p, plen);
    spath[plen] = '\0';

    int fd = connect_unix_addr(spath, is_abs);
    if (fd < 0) return fd;

    c->fd = fd;
    int rc = dbus_auth_and_hello(c);
    if (rc != 0) {
        dbus_conn_close(c);
        return rc;
    }
    return 0;
}

static int dbus_add_match(DbusConn *c, const char *rule) {
    size_t rlen = strlen(rule);
    if (rlen > 512) return -EMSGSIZE;
    uint8_t body[520];
    put_u32_le(body, (uint32_t)rlen);
    memcpy(body + 4, rule, rlen);
    body[4 + rlen] = 0;
    uint32_t ser = 0;
    int rc = dbus_send_call(c, "org.freedesktop.DBus", "/org/freedesktop/DBus",
                            "org.freedesktop.DBus", "AddMatch", "s", body, 4u + rlen + 1u, &ser);
    if (rc != 0) return rc;
    return dbus_wait_reply(c, ser, 2000, NULL);
}

static int dbus_query_session_ign(DbusConn *sess) {
    uint32_t ser = 0;
    int rc = dbus_send_call(sess, "com.lge.hyundai.avn.appmanager", "/Information",
                            "com.lge.avn.appmanager.info", "ask_ign_status", NULL, NULL, 0, &ser);
    if (rc != 0) return -1;
    int32_t val = -1;
    if (dbus_wait_reply(sess, ser, 1500, &val) != 0) return -1;
    return (val == 0 || val == 1) ? (int)val : -1;
}

#ifdef __linux__
static int micom_prime_initial(DbusConn *sys_bus) {
    uint32_t s1 = 0, s2 = 0, s3 = 0;
    int rc1 = dbus_send_call(sys_bus, "com.lge.car.micom", "/Can",
                             "com.lge.car.micom.can", "SetDATCInitialRequest", NULL, NULL, 0, &s1);
    if (rc1 == 0) (void)dbus_wait_reply(sys_bus, s1, 1200, NULL);
    int rc2 = dbus_send_call(sys_bus, "com.lge.car.micom", "/Can",
                             "com.lge.car.micom.can", "SetUSMInitialRequest", NULL, NULL, 0, &s2);
    if (rc2 == 0) (void)dbus_wait_reply(sys_bus, s2, 1200, NULL);
    int rc3 = dbus_send_call(sys_bus, "com.lge.car.micom", "/Can",
                             "com.lge.car.micom.can", "SetClusterInitialRequest", NULL, NULL, 0, &s3);
    if (rc3 == 0) (void)dbus_wait_reply(sys_bus, s3, 1200, NULL);
    return (rc1 == 0 || rc2 == 0 || rc3 == 0) ? 0 : (rc1 != 0 ? rc1 : rc2);
}
#endif

static int micom_send_can_11(DbusConn *sys_bus, const uint8_t frame[11]) {
    /* Closed safety whitelist: ONLY 0x04A2 (SHVU seat heat), 0x04CA (wheel heat), 0x041D (Driver Only) */
    uint16_t id = (uint16_t)(((uint16_t)frame[0] << 8) | frame[1]);
    if (frame[2] != 8) return -EPERM;
    if (id != 0x04A2u && id != 0x04CAu && id != 0x041Du) return -EPERM;

    uint8_t body[15];
    put_u32_le(body, 11);
    memcpy(body + 4, frame, 11);
    uint32_t ser = 0;
    int rc = dbus_send_call(sys_bus, "com.lge.car.micom", "/Can",
                            "com.lge.car.micom.can", "SetCANMicomRecv", "ay", body, sizeof(body), &ser);
    if (rc != 0) return rc;
    return dbus_wait_reply(sys_bus, ser, 2000, NULL);
}

/* ============================================================================
 * Live SocketCAN Readback + Mock Readback
 * ============================================================================ */

static void fill_mock_snapshot(CanSnapshot *snap, DoorTracker *dt, int64_t now_ms) {
    memset(snap, 0, sizeof(*snap));
    double mock_t = 2.5;
    const char *env_t = getenv("IONIQAPP_MOCK_TEMP_C");
    if (env_t && *env_t) mock_t = strtod(env_t, NULL);
    snap->has_31c = 1;
    snap->temp_31c = mock_t;
    snap->saw_3dhigh = 1;
    snap->frames_total = 20;

    for (int i = 0; i < NUM_SEATS; i++) {
        snap->seat_seen[i] = 1;
        snap->seat_opt[i] = (i < 2) ? 6 : 2; /* Front 3-step heat+vent, Rear 3-step heat */
        snap->seat_state[i] = 2;             /* Off */
    }
    snap->wheel_seen = 1;
    snap->wheel_on = 0;

    snap->has_380 = 1;
    snap->d380[3] = 16; /* 22.0 C shown */
    snap->has_382 = 1;
    snap->has_383 = 1;
    snap->d383[4] = 1;  /* HVAC running */
    snap->has_384 = 1;
    snap->d384[3] = 3;  /* Blower step 3 */
    snap->d384[4] = 0x20; /* Driver Only = 2 (Off) */
    can_snapshot_finalize(snap);

    if (dt) {
        const char *env_d = getenv("IONIQAPP_MOCK_DOORS");
        uint8_t dmask = env_d && *env_d ? (uint8_t)strtoul(env_d, NULL, 0) : 0x10u;
        door_tracker_on_carif(dt, dmask, now_ms, 0);
    }
}

#ifdef __linux__
static int open_live_can_socket(void) {
    int s = socket(PF_CAN, SOCK_RAW, CAN_RAW);
    if (s < 0) return -errno;
    int fl = fcntl(s, F_GETFD, 0);
    if (fl >= 0) fcntl(s, F_SETFD, fl | FD_CLOEXEC);
    int rcvbuf = 262144;
    (void)setsockopt(s, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof(rcvbuf));

    struct sockaddr_can addr;
    memset(&addr, 0, sizeof(addr));
    addr.can_family = AF_CAN;
    addr.can_ifindex = 0; /* Any CAN interface (can0, can1, can2) */
    if (bind(s, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = -errno;
        close(s);
        return e;
    }
    return s;
}

/*
 * Passive kernel-filtered PF_CAN socket watching ONLY CLU_02 (0x226 / 0x08822501) so cmd_watch()
 * records the cluster's displayed integer C in /run/ioniqapp/autoheat.clu_temp with near-zero wakeups.
 * Mask omits CAN_EFF_FLAG so both standard 0x226 and MICOM SPI EFF-tagged 0x80000226 match.
 */
static int open_clu_226_can_socket(void) {
    int s = socket(PF_CAN, SOCK_RAW, CAN_RAW);
    if (s < 0) return -errno;
    int fl = fcntl(s, F_GETFD, 0);
    if (fl >= 0) fcntl(s, F_SETFD, fl | FD_CLOEXEC);
    int nb = fcntl(s, F_GETFL, 0);
    if (nb >= 0) fcntl(s, F_SETFL, nb | O_NONBLOCK);

    struct can_filter flt[2];
    memset(flt, 0, sizeof(flt));
    flt[0].can_id = 0x226u;
    flt[0].can_mask = CAN_EFF_MASK | CAN_RTR_FLAG;
    flt[1].can_id = 0x08822501u;
    flt[1].can_mask = CAN_EFF_MASK | CAN_RTR_FLAG;
    if (setsockopt(s, SOL_CAN_RAW, CAN_RAW_FILTER, flt, sizeof(flt)) != 0) {
        int e = -errno;
        close(s);
        return e;
    }

    struct sockaddr_can addr;
    memset(&addr, 0, sizeof(addr));
    addr.can_family = AF_CAN;
    addr.can_ifindex = 0;
    if (bind(s, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        int e = -errno;
        close(s);
        return e;
    }
    return s;
}
#endif

static int snapshot_has_wanted_frames(const CanSnapshot *snap, const AutoHeatConfig *cfg_opt) {
    if (!(snap->has_31c || snap->has_226)) return 0;
    if (!cfg_opt) {
        return snap->seat_seen[ZONE_DRV] && snap->seat_seen[ZONE_PAS] &&
               snap->wheel_seen && snap->has_384;
    }
    for (int z = 0; z < NUM_SEATS; z++) {
        if (cfg_opt->seat_mode[z] != MODE_OFF && !snap->seat_seen[z]) return 0;
    }
    if (cfg_opt->vent_ign != VENT_OFF) {
        if (!snap->seat_seen[ZONE_DRV]) return 0;
        if ((cfg_opt->vent_ign == VENT_DOOR || cfg_opt->vent_ign == VENT_ALWAYS) &&
            !snap->seat_seen[ZONE_PAS]) {
            return 0;
        }
    }
    if (cfg_opt->wheel_mode != MODE_OFF && !snap->wheel_seen) return 0;
    if (cfg_opt->driver_only_mode != MODE_OFF && !(snap->has_383 && snap->has_384)) return 0;
    return 1;
}

/*
 * Opens and binds PF_CAN *before* calling micom_prime_initial() so MICOM's immediate reply burst
 * (DATC 0x380..0x384/0x31C, USM/SHVU 0x496/0x475/0x438/0x453/0x418, Cluster 0x226) is queued in
 * the kernel socket buffer instead of being missed during D-Bus round-trips.
 */
static int prime_and_read_can_snapshot(DbusConn *prime_bus, const AutoHeatConfig *cfg_opt,
                                       CanSnapshot *snap, int max_ms) {
    memset(snap, 0, sizeof(*snap));
#ifdef __linux__
    int s = open_live_can_socket();
    if (s < 0) return s;
    int can1_ifidx = (int)if_nametoindex("can1");

    if (prime_bus && prime_bus->fd >= 0) {
        (void)micom_prime_initial(prime_bus);
    }

    int64_t start = monotonic_ms();
    int64_t deadline = start + max_ms;
    int reprimed = 0;

    while (!g_stop_flag) {
        /* Drain all queued frames without blocking first */
        for (;;) {
            struct pollfd dfd;
            dfd.fd = s;
            dfd.events = POLLIN;
            if (poll(&dfd, 1, 0) <= 0) break;
            struct can_frame cf;
            struct sockaddr_can src_addr;
            socklen_t src_len = sizeof(src_addr);
            memset(&src_addr, 0, sizeof(src_addr));
            ssize_t n = recvfrom(s, &cf, sizeof(cf), 0, (struct sockaddr *)&src_addr, &src_len);
            if (n != (ssize_t)sizeof(cf)) break;
            if (cf.can_id & (CAN_RTR_FLAG | CAN_ERR_FLAG)) continue;
            int is_eff = (cf.can_id & CAN_EFF_FLAG) ? 1 : 0;
            int is_can1 = (can1_ifidx > 0 && src_addr.can_ifindex == can1_ifidx) ? 1 : 0;
            uint8_t dlc = cf.can_dlc <= 8 ? cf.can_dlc : 8;
            parse_can_frame_bus(cf.can_id, is_eff, is_can1, dlc, cf.data, snap);
        }

        int64_t now = monotonic_ms();
        int64_t elapsed = now - start;
        int64_t rem = deadline - now;
        if (rem <= 0) break;

        if (elapsed >= 450 && snapshot_has_wanted_frames(snap, cfg_opt) &&
            (snap->has_226 || elapsed >= 850)) {
            break;
        }
        if (!reprimed && prime_bus && prime_bus->fd >= 0 && elapsed >= 750 &&
            (!snapshot_has_wanted_frames(snap, cfg_opt) || !snap->has_226)) {
            reprimed = 1;
            (void)micom_prime_initial(prime_bus);
            continue;
        }

        struct pollfd pfd;
        pfd.fd = s;
        pfd.events = POLLIN;
        int prc = poll(&pfd, 1, (int)(rem > 80 ? 80 : rem));
        if (prc < 0) {
            if (errno == EINTR) continue;
            break;
        }
    }
    close(s);
    can_snapshot_finalize(snap);
    int64_t fin_ms = monotonic_ms();
    if (snap->has_226) {
        clu_temp_cache_save(snap->temp_226, fin_ms);
    } else {
        clu_temp_cache_apply(snap, fin_ms);
    }
    return 0;
#else
    (void)prime_bus;
    (void)cfg_opt;
    (void)max_ms;
    return -ENOSYS;
#endif
}

/* ============================================================================
 * Core Evaluation & Execution Pass
 * ============================================================================ */

static const char *const kZoneShort[NUM_SEATS] = { "Drv", "Pas", "RL", "RR" };

static int run_autoheat_pass(DbusConn *sys_bus_opt, const AutoHeatConfig *cfg,
                             DoorTracker *dt, const char *reason, int is_manual_test,
                             int zone_done[NUM_SEATS], int *wheel_done, int *drv_only_state,
                             int front_active_out[2],
                             char *summary_out, size_t summary_cap) {
    int64_t now = monotonic_ms();
    int mock = is_mock_mode();
    if (front_active_out) {
        front_active_out[0] = 0;
        front_active_out[1] = 0;
    }
    CanSnapshot snap;
    DbusConn local_bus;
    dbus_conn_init(&local_bus);
    DbusConn *bus = sys_bus_opt;

    if (!mock) {
        if (!bus || bus->fd < 0) {
            int brc = dbus_connect_system(&local_bus);
            if (brc != 0) {
                snprintf(summary_out, summary_cap, "err:dbus(%d)", brc);
                log_msg("ABORT [%s]: system D-Bus connect failed (%d)", reason, brc);
                write_last_event("D-Bus unavailable");
                return 1;
            }
            bus = &local_bus;
        }
        int crc = prime_and_read_can_snapshot(bus, cfg, &snap, 1600);
        if (crc != 0) {
            snprintf(summary_out, summary_cap, "err:can(%d)", crc);
            log_msg("ABORT [%s]: SocketCAN read failed (%d)", reason, crc);
            write_last_event("CAN unavailable");
            dbus_conn_close(&local_bus);
            return 1;
        }
    } else {
        fill_mock_snapshot(&snap, dt, now);
    }

    if (!mock && (detect_oem_2d_proc() || (snap.saw_2d && !snap.saw_3dhigh))) {
        snprintf(summary_out, summary_cap, "skip:2d_platform");
        log_msg("SKIP [%s]: 2D CAN platform detected (3DHigh 0x04A2/0x04CA/0x041D refused)", reason);
        write_last_event("2D platform unsupported");
        dbus_conn_close(&local_bus);
        return 0;
    }

    int heaters_cfg = config_any_heater_enabled(cfg);
    int thermal_cfg = heaters_cfg || (cfg->vent_ign != VENT_OFF);
    if (!snap.has_temp && (thermal_cfg || cfg->driver_only_mode == MODE_OFF)) {
        if (cfg->driver_only_mode == MODE_OFF || !snap.hvac_seen) {
            snprintf(summary_out, summary_cap, "skip:no_outside_temp");
            log_msg("SKIP [%s]: no valid outside temperature on 0x31C/0x226 (frames=%d)", reason, snap.frames_total);
            write_last_event("no outside temp");
            dbus_conn_close(&local_bus);
            return 0;
        }
        log_msg("WARN [%s]: no outside temp on 0x31C/0x226 (frames=%d) -> skipping heaters/vent, evaluating Driver Only",
                reason, snap.frames_total);
    }

    if (!config_any_enabled(cfg)) {
        if (snap.has_temp) {
            snprintf(summary_out, summary_cap, "%.1f C · all Off", snap.temp_c);
            log_msg("PROBE [%s]: temp=%.1f C (all zones Off)", reason, snap.temp_c);
        } else {
            snprintf(summary_out, summary_cap, "all Off");
            log_msg("PROBE [%s]: all zones Off", reason);
        }
        write_last_event(summary_out);
        dbus_conn_close(&local_bus);
        return 0;
    }

    int want_wheel = (snap.has_temp && cfg->wheel_mode == MODE_AUTO && !(*wheel_done) &&
                      snap.temp_c < (double)cfg->t_wheel) ? 1 : 0;
    int any_heat_wanted = want_wheel;
    int any_vent_wanted = 0;
    int heat_wanted_zone[NUM_SEATS] = {0, 0, 0, 0};

    uint8_t target_seat_state[NUM_SEATS] = {0, 0, 0, 0};
    int seat_sent[NUM_SEATS] = {0, 0, 0, 0};
    int wheel_sent = 0;
    int drv_only_sent = 0;
    int drv_only_want = 0;
    char actions[224] = "";
    size_t apos = 0;

    if (snap.has_temp) {
        for (int z = 0; z < NUM_SEATS; z++) {
            ZoneMode zm = cfg->seat_mode[z];
            if (zm == MODE_OFF || zone_done[z]) continue;

            if (zm == MODE_DOOR) {
                if (!zone_is_occupied(dt, &snap, z, now)) {
                    log_msg("ZONE %s [%s]: unoccupied (no door/SBR for this trip) -> keeping off", kZoneShort[z], reason);
                    continue;
                }
            }

            /* From here, this zone was eligible to be evaluated (auto / always / occupied) */
            int z_lvl = snap.seat_seen[z]
                      ? desired_seat_level_for_opt(snap.temp_c, cfg, z, snap.seat_opt[z])
                      : desired_seat_level_zone(snap.temp_c, cfg, z);
            if (z_lvl <= 0) {
                log_msg("ZONE %s [%s]: temp=%.1f C >= %d C threshold -> keeping off",
                        kZoneShort[z], reason, snap.temp_c, cfg->seat_t1[z]);
                if (!((z == ZONE_DRV || z == ZONE_PAS) && cfg->vent_ign != VENT_OFF)) {
                    zone_done[z] = 1;
                }
                continue;
            }
            any_heat_wanted = 1;
            heat_wanted_zone[z] = 1;
            if (!snap.seat_seen[z]) {
                log_msg("ZONE %s [%s]: SHVU frame not present on CAN -> skipped", kZoneShort[z], reason);
                zone_done[z] = 1;
                continue;
            }
            uint8_t tgt = seat_target_can_state(z_lvl, snap.seat_opt[z]);
            if (tgt == 0) {
                log_msg("ZONE %s [%s]: seat option %u has no heater -> skipped", kZoneShort[z], reason, snap.seat_opt[z]);
                zone_done[z] = 1;
                continue;
            }
            if (snap.seat_state[z] != 2) {
                log_msg("ZONE %s [%s]: already active (state=%u != 2) -> preserving existing state",
                        kZoneShort[z], reason, snap.seat_state[z]);
                if (front_active_out && (z == ZONE_DRV || z == ZONE_PAS)) {
                    front_active_out[z] = 1;
                }
                zone_done[z] = 1;
                continue;
            }

            uint8_t f_press[11], f_rel[11];
            if (build_seat_4a2_frames(z, tgt, f_press, f_rel) == 0) {
                int rc1 = 0, rc2 = 0;
                if (!mock) {
                    rc1 = micom_send_can_11(bus, f_press);
                    sleep_ms(120);
                    rc2 = micom_send_can_11(bus, f_rel);
                    sleep_ms(200);
                }
                if (rc1 == 0 && rc2 == 0) {
                    target_seat_state[z] = tgt;
                    seat_sent[z] = 1;
                    zone_done[z] = 1;
                    if (front_active_out && (z == ZONE_DRV || z == ZONE_PAS)) {
                        front_active_out[z] = 1;
                    }
                    int disp_lvl = (tgt == 6) ? 1 : ((tgt == 7) ? 2 : (seat_heat_steps(snap.seat_opt[z]) == 2 ? 2 : 3));
                    apos += (size_t)snprintf(actions + apos, sizeof(actions) - apos, "%s%s L%d",
                                             apos > 0 ? ", " : "", kZoneShort[z], disp_lvl);
                    log_msg("TX %s [%s]: temp=%.1f C (T=%d/%d/%d) opt=%u -> 0x04A2 state=%u (L%d) OK",
                            kZoneShort[z], reason, snap.temp_c,
                            cfg->seat_t1[z], cfg->seat_t2[z], cfg->seat_t3[z],
                            snap.seat_opt[z], tgt, disp_lvl);
                } else {
                    log_msg("WARN %s [%s]: SetCANMicomRecv 0x04A2 failed (%d/%d)", kZoneShort[z], reason, rc1, rc2);
                }
            }
        }

        if (cfg->vent_ign != VENT_OFF) {
            for (int z = ZONE_DRV; z <= ZONE_PAS; z++) {
                if (heat_wanted_zone[z] || zone_done[z]) continue;

                if (z == ZONE_PAS) {
                    if (cfg->vent_ign == VENT_DRIVER) continue;
                    if (cfg->vent_ign == VENT_DOOR && !(is_manual_test || zone_is_occupied(dt, &snap, z, now))) {
                        log_msg("ZONE %s [%s]: unoccupied (no door/SBR for this trip) -> keeping vent off",
                                kZoneShort[z], reason);
                        continue;
                    }
                }

                if (snap.temp_c < (double)cfg->vent_t1) {
                    log_msg("ZONE %s [%s]: temp=%.1f C < %d C vent threshold -> keeping vent off",
                            kZoneShort[z], reason, snap.temp_c, cfg->vent_t1);
                    zone_done[z] = 1;
                    continue;
                }
                any_vent_wanted = 1;
                uint8_t vst = desired_vent_can_state(snap.temp_c, cfg, snap.seat_seen[z], snap.seat_opt[z]);
                if (vst < 3 || vst > 5) {
                    log_msg("ZONE %s [%s]: seat option %u has no ventilation -> skipped",
                            kZoneShort[z], reason, snap.seat_opt[z]);
                    zone_done[z] = 1;
                    continue;
                }
                if (snap.seat_seen[z] && snap.seat_state[z] != 2) {
                    log_msg("ZONE %s [%s]: already active (state=%u != 2) -> preserving existing state",
                            kZoneShort[z], reason, snap.seat_state[z]);
                    if (front_active_out && (z == ZONE_DRV || z == ZONE_PAS)) {
                        front_active_out[z] = 1;
                    }
                    zone_done[z] = 1;
                    continue;
                }

                uint8_t f_press[11], f_rel[11];
                if (build_seat_4a2_frames(z, vst, f_press, f_rel) == 0) {
                    int rc1 = 0, rc2 = 0;
                    if (!mock) {
                        rc1 = micom_send_can_11(bus, f_press);
                        sleep_ms(120);
                        rc2 = micom_send_can_11(bus, f_rel);
                        sleep_ms(200);
                    }
                    if (rc1 == 0 && rc2 == 0) {
                        target_seat_state[z] = vst;
                        seat_sent[z] = 1;
                        zone_done[z] = 1;
                        if (front_active_out && (z == ZONE_DRV || z == ZONE_PAS)) {
                            front_active_out[z] = 1;
                        }
                        int vsteps = snap.seat_seen[z] ? seat_vent_steps(snap.seat_opt[z]) : 3;
                        int disp_vlvl = (vst == 3) ? 1 : ((vst == 4) ? 2 : (vsteps == 2 ? 2 : 3));
                        apos += (size_t)snprintf(actions + apos, sizeof(actions) - apos, "%s%s:V%d",
                                                 apos > 0 ? ", " : "", kZoneShort[z], disp_vlvl);
                        log_msg("TX %s [%s]: temp=%.1f C (V=%d/%d/%d) opt=%u -> 0x04A2 state=%u (V%d) OK",
                                kZoneShort[z], reason, snap.temp_c,
                                cfg->vent_t1, cfg->vent_t2, cfg->vent_t3,
                                snap.seat_opt[z], vst, disp_vlvl);
                    } else {
                        log_msg("WARN %s [%s]: SetCANMicomRecv 0x04A2 vent failed (%d/%d)",
                                kZoneShort[z], reason, rc1, rc2);
                    }
                }
            }
        }

        if (cfg->wheel_mode == MODE_AUTO && !(*wheel_done)) {
            if (!want_wheel) {
                *wheel_done = 1;
            } else if (!snap.wheel_seen) {
                log_msg("WHEEL [%s]: 0x418 not present on CAN -> skipped", reason);
                *wheel_done = 1;
            } else if (snap.wheel_on) {
                log_msg("WHEEL [%s]: already ON (0x418 d1&0x04) -> preserving", reason);
                *wheel_done = 1;
            } else {
                uint8_t w_press[11], w_rel[11];
                build_wheel_4ca_frames(w_press, w_rel);
                int rc1 = 0, rc2 = 0;
                if (!mock) {
                    rc1 = micom_send_can_11(bus, w_press);
                    sleep_ms(300);
                    rc2 = micom_send_can_11(bus, w_rel);
                    sleep_ms(150);
                }
                if (rc1 == 0 && rc2 == 0) {
                    wheel_sent = 1;
                    *wheel_done = 1;
                    apos += (size_t)snprintf(actions + apos, sizeof(actions) - apos, "%sWhl ON",
                                             apos > 0 ? ", " : "");
                    log_msg("TX WHEEL [%s]: temp=%.1f C -> 0x04CA 7F/3F OK", reason, snap.temp_c);
                } else {
                    log_msg("WARN WHEEL [%s]: SetCANMicomRecv 0x04CA failed (%d/%d)", reason, rc1, rc2);
                }
            }
        }
    }

    /*
     * Optional Solo-Driver "Driver Only" Climate (0x041D):
     *   - Solo trip (no passenger/rear occupancy via door or can1 SBR): turns Driver Only ON if HVAC is active.
     *   - Passenger/rear occupied (pre-ignition or at ANY point during the drive): turns Driver Only OFF
     *     if HVAC is active and Driver Only is currently ON, restoring full-cabin airflow automatically.
     */
    if (cfg->driver_only_mode == MODE_SOLO && drv_only_state) {
        int pas_boarded = any_passenger_occupied(dt, &snap, now);
        if (!pas_boarded && *drv_only_state == 0) {
            if (!snap.hvac_seen) {
                log_msg("DRIVER_ONLY [%s]: 0x383/0x384 DATC frame not present -> skipped", reason);
                *drv_only_state = 1;
            } else if (!snap.hvac_active) {
                log_msg("DRIVER_ONLY [%s]: HVAC is Off -> keeping climate off", reason);
                *drv_only_state = 1;
            } else if (snap.driver_only_seen && snap.driver_only_on) {
                log_msg("DRIVER_ONLY [%s]: already ON (0x384) -> preserving", reason);
                *drv_only_state = 1;
            } else {
                uint8_t dp[11], dr[11];
                build_driver_only_41d_frames(1, dp, dr);
                int rc1 = 0, rc2 = 0;
                if (!mock) {
                    rc1 = micom_send_can_11(bus, dp);
                    sleep_ms(150);
                    rc2 = micom_send_can_11(bus, dr);
                }
                if (rc1 == 0 && rc2 == 0) {
                    drv_only_sent = 1;
                    drv_only_want = 1;
                    *drv_only_state = 1;
                    apos += (size_t)snprintf(actions + apos, sizeof(actions) - apos, "%sDrvOnly ON",
                                             apos > 0 ? ", " : "");
                    log_msg("TX DRIVER_ONLY [%s]: solo driver + HVAC active -> 0x041D d4=0xFD/0xFF (ON) OK", reason);
                } else {
                    log_msg("WARN DRIVER_ONLY [%s]: SetCANMicomRecv 0x041D ON failed (%d/%d)", reason, rc1, rc2);
                }
            }
        } else if (pas_boarded && *drv_only_state != 2) {
            if (snap.hvac_seen && snap.hvac_active && snap.driver_only_seen && snap.driver_only_on) {
                uint8_t dp[11], dr[11];
                build_driver_only_41d_frames(0, dp, dr);
                int rc1 = 0, rc2 = 0;
                if (!mock) {
                    rc1 = micom_send_can_11(bus, dp);
                    sleep_ms(150);
                    rc2 = micom_send_can_11(bus, dr);
                }
                if (rc1 == 0 && rc2 == 0) {
                    drv_only_sent = 1;
                    drv_only_want = 0;
                    *drv_only_state = 2;
                    apos += (size_t)snprintf(actions + apos, sizeof(actions) - apos, "%sDrvOnly OFF",
                                             apos > 0 ? ", " : "");
                    log_msg("TX DRIVER_ONLY [%s]: passenger door boarded -> 0x041D d4=0xFC/0xFF (OFF) OK", reason);
                } else {
                    log_msg("WARN DRIVER_ONLY [%s]: SetCANMicomRecv 0x041D OFF failed (%d/%d)", reason, rc1, rc2);
                }
            } else {
                log_msg("DRIVER_ONLY [%s]: passenger door boarded -> keeping Driver Only off", reason);
                *drv_only_state = 2;
            }
        }
    }

    /* Single bounded ACK check + at most 1 retry if an ECU was still waking or busy */
    int any_sent = wheel_sent || drv_only_sent || seat_sent[0] || seat_sent[1] || seat_sent[2] || seat_sent[3];
    (void)is_manual_test;
    if (!mock && any_sent && !g_stop_flag) {
        sleep_ms(850);
        CanSnapshot ack;
        if (prime_and_read_can_snapshot(bus, cfg, &ack, 700) == 0) {
            for (int z = 0; z < NUM_SEATS; z++) {
                if (seat_sent[z] && ack.seat_seen[z] && ack.seat_state[z] == 2) {
                    uint8_t fp[11], fr[11];
                    if (build_seat_4a2_frames(z, target_seat_state[z], fp, fr) == 0) {
                        log_msg("RETRY %s [%s]: still Off on SHVU readback -> 1 bounded retry", kZoneShort[z], reason);
                        (void)micom_send_can_11(bus, fp);
                        sleep_ms(120);
                        (void)micom_send_can_11(bus, fr);
                        sleep_ms(200);
                    }
                }
            }
            if (wheel_sent && ack.wheel_seen && !ack.wheel_on) {
                uint8_t wp[11], wr[11];
                build_wheel_4ca_frames(wp, wr);
                log_msg("RETRY WHEEL [%s]: still Off on 0x418 -> 1 bounded retry", reason);
                (void)micom_send_can_11(bus, wp);
                sleep_ms(300);
                (void)micom_send_can_11(bus, wr);
                sleep_ms(150);
            }
            if (drv_only_sent && ack.driver_only_seen && ack.driver_only_on != drv_only_want) {
                uint8_t dp[11], dr[11];
                build_driver_only_41d_frames(drv_only_want, dp, dr);
                log_msg("RETRY DRIVER_ONLY [%s]: 0x384 readback != %d -> 1 bounded retry", reason, drv_only_want);
                (void)micom_send_can_11(bus, dp);
                sleep_ms(150);
                (void)micom_send_can_11(bus, dr);
            }
        }
    }

    if (apos > 0) {
        if (snap.has_temp) {
            snprintf(summary_out, summary_cap, "%.1f C: %s", snap.temp_c, actions);
        } else {
            snprintf(summary_out, summary_cap, "%s", actions);
        }
    } else if (snap.has_temp && !any_heat_wanted && !any_vent_wanted && thermal_cfg) {
        if (heaters_cfg && cfg->vent_ign != VENT_OFF) {
            snprintf(summary_out, summary_cap, "%.1f C: neutral (off)", snap.temp_c);
        } else if (cfg->vent_ign != VENT_OFF) {
            snprintf(summary_out, summary_cap, "%.1f C: cool (off)", snap.temp_c);
        } else {
            snprintf(summary_out, summary_cap, "%.1f C: warm (off)", snap.temp_c);
        }
        log_msg("SKIP [%s]: temp=%.1f C outside enabled thresholds (no seat heat/vent needed)", reason, snap.temp_c);
    } else if (snap.has_temp) {
        snprintf(summary_out, summary_cap, "%.1f C: no change", snap.temp_c);
    } else {
        snprintf(summary_out, summary_cap, "skip:no_outside_temp");
    }

    write_last_event(summary_out);
    dbus_conn_close(&local_bus);
    return 0;
}

/* ============================================================================
 * Probe & Event-Driven Daemon (`watch`)
 * ============================================================================ */

static int cmd_probe(void) {
    CanSnapshot snap;
    if (is_mock_mode()) {
        fill_mock_snapshot(&snap, NULL, monotonic_ms());
    } else {
        DbusConn sys_bus;
        dbus_conn_init(&sys_bus);
        (void)dbus_connect_system(&sys_bus);
        int rc = prime_and_read_can_snapshot(&sys_bus, NULL, &snap, 1600);
        dbus_conn_close(&sys_bus);
        if (rc != 0) {
            printf("{\"ok\":false,\"error\":\"can_open_failed\",\"rc\":%d}\n", rc);
            return 1;
        }
    }
    const char *plat = (detect_oem_2d_proc() || (snap.saw_2d && !snap.saw_3dhigh))
                       ? "2d" : (snap.saw_3dhigh ? "3dhigh" : "unknown");
    printf("{\"ok\":true,\"has_temp\":%s,\"temp_c\":%.1f,\"platform\":\"%s\",\"frames\":%d,"
           "\"has_31c\":%s,\"temp_31c\":%.1f,\"has_226\":%s,\"temp_226\":%.1f,\"clu_cached\":%s,"
           "\"occupancy\":{\"can_doors\":%u,\"sbr_seen\":%u,\"sbr_occ\":%u},"
           "\"hvac\":{\"seen\":%s,\"active\":%s,\"driver_only_seen\":%s,\"driver_only\":%s,"
           "\"ac_seen\":%s,\"ac\":%s,\"auto_seen\":%s,\"auto\":%s,\"recirc_seen\":%s,\"recirc\":%s,"
           "\"blower_seen\":%s,\"blower\":%d,\"target_seen\":%s,\"target_c\":%.1f},"
           "\"wheel\":{\"seen\":%s,\"on\":%s},\"seats\":[",
           snap.has_temp ? "true" : "false", snap.temp_c, plat, snap.frames_total,
           snap.has_31c ? "true" : "false", snap.temp_31c,
           snap.has_226 ? "true" : "false", snap.has_226 ? snap.temp_226 : (snap.used_cached_226 ? snap.cached_226 : 0.0),
           snap.used_cached_226 ? "true" : "false",
           (unsigned)snap.can_door_open_mask, (unsigned)snap.sbr_seen_mask, (unsigned)snap.sbr_occ_mask,
           snap.hvac_seen ? "true" : "false", snap.hvac_active ? "true" : "false",
           snap.driver_only_seen ? "true" : "false", snap.driver_only_on ? "true" : "false",
           snap.ac_seen ? "true" : "false", snap.ac_on ? "true" : "false",
           snap.auto_seen ? "true" : "false", snap.auto_on ? "true" : "false",
           snap.recirc_seen ? "true" : "false", snap.recirc_on ? "true" : "false",
           snap.blower_seen ? "true" : "false", snap.blower_step,
           snap.target_seen ? "true" : "false", snap.target_c,
           snap.wheel_seen ? "true" : "false", snap.wheel_on ? "true" : "false");
    for (int i = 0; i < NUM_SEATS; i++) {
        printf("%s{\"zone\":\"%s\",\"seen\":%s,\"opt\":%u,\"steps\":%d,\"state\":%u}",
               i > 0 ? "," : "", kZoneShort[i], snap.seat_seen[i] ? "true" : "false",
               snap.seat_opt[i], seat_heat_steps(snap.seat_opt[i]), snap.seat_state[i]);
    }
    printf("]}\n");
    return 0;
}

static int cmd_trigger(const char *reason) {
    AutoHeatConfig cfg;
    config_load(&cfg);
    DoorTracker dt;
    door_tracker_init(&dt);
    int64_t now = monotonic_ms();
    if (!is_mock_mode()) {
        int live_ign = 0;
        if (door_tracker_load(&dt, &live_ign, now) == 0 &&
            (live_ign || dt.cur_open_mask != 0 || dt.live_boarded_mask != 0 ||
             any_passenger_occupied(&dt, NULL, now))) {
            /* Preserve live passenger/rear door boarding state tracked by watch daemon while
             * always treating the driver seat as occupied during an interactive UI Test. */
            dt.live_boarded_mask |= (1 << ZONE_DRV);
        } else {
            dt.cur_open_mask = (cfg.driver_only_mode == MODE_SOLO) ? (1u << ZONE_DRV) : 0x0Fu;
        }
    }
    int zone_done[NUM_SEATS] = {0, 0, 0, 0};
    int wheel_done = 0;
    int drv_only_state = 0;
    char summary[256] = "";
    int rc = run_autoheat_pass(NULL, &cfg, &dt, reason ? reason : "manual_test", 1,
                               zone_done, &wheel_done, &drv_only_state, NULL, summary, sizeof(summary));
    printf("%s\n", summary[0] ? summary : "err");
    return rc;
}

static void write_pidfile(char *out_path, size_t cap) {
    snprintf(out_path, cap, "%s/autoheat.pgid", run_dir());
    FILE *fp = fopen(out_path, "w");
    if (fp) {
        fprintf(fp, "%d\n", (int)getpid());
        fclose(fp);
        chmod(out_path, 0644);
        smack_floor(out_path);
    }
}

static int cmd_watch(void) {
    (void)setpgid(0, 0);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = on_term_sig;
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);
    sa.sa_handler = on_hup_sig;
    sigaction(SIGHUP, &sa, NULL);
    signal(SIGPIPE, SIG_IGN);

    AutoHeatConfig cfg;
    config_load(&cfg);
    if (!config_any_enabled(&cfg)) {
        return 0;
    }

    char lock_path[PATH_MAX];
    snprintf(lock_path, sizeof(lock_path), "%s/autoheat.lock", run_dir());
    int lock_fd = open(lock_path, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
    if (lock_fd >= 0) {
        smack_floor(lock_path);
        if (flock(lock_fd, LOCK_EX | LOCK_NB) != 0) {
            close(lock_fd);
            return 0;
        }
    }

    char pgf[PATH_MAX];
    write_pidfile(pgf, sizeof(pgf));
    log_msg("==== autoheat watcher started (pid=%d drv=%s[%d/%d/%d] pas=%s[%d/%d/%d] rl=%s[%d/%d/%d] rr=%s[%d/%d/%d] wheel=%s[%d] vent_ign=%s[%d/%d/%d] drv_only=%s) ====",
            (int)getpid(),
            mode_to_str(cfg.seat_mode[ZONE_DRV]), cfg.seat_t1[ZONE_DRV], cfg.seat_t2[ZONE_DRV], cfg.seat_t3[ZONE_DRV],
            mode_to_str(cfg.seat_mode[ZONE_PAS]), cfg.seat_t1[ZONE_PAS], cfg.seat_t2[ZONE_PAS], cfg.seat_t3[ZONE_PAS],
            mode_to_str(cfg.seat_mode[ZONE_RL]),  cfg.seat_t1[ZONE_RL],  cfg.seat_t2[ZONE_RL],  cfg.seat_t3[ZONE_RL],
            mode_to_str(cfg.seat_mode[ZONE_RR]),  cfg.seat_t1[ZONE_RR],  cfg.seat_t2[ZONE_RR],  cfg.seat_t3[ZONE_RR],
            mode_to_str(cfg.wheel_mode), cfg.t_wheel,
            vent_ign_to_str(cfg.vent_ign), cfg.vent_t1, cfg.vent_t2, cfg.vent_t3,
            mode_to_str(cfg.driver_only_mode));

    if (is_mock_mode()) {
        DoorTracker mdt;
        door_tracker_init(&mdt);
        int zd[NUM_SEATS] = {0, 0, 0, 0}, wd = 0, dos = 0, mfa[2] = {0, 0};
        char sum[256] = "";
        (void)run_autoheat_pass(NULL, &cfg, &mdt, "mock_boot", 0, zd, &wd, &dos, mfa, sum, sizeof(sum));
        write_ign_seats_state(0, mfa[0], mfa[1]);
        while (!g_stop_flag) {
            if (g_reload_flag) {
                g_reload_flag = 0;
                config_load(&cfg);
                if (!config_any_enabled(&cfg)) break;
            }
            sleep_ms(1000);
        }
        clear_ign_seats_state();
        unlink(pgf);
        return 0;
    }

    DbusConn sys_bus, sess_bus;
    dbus_conn_init(&sys_bus);
    dbus_conn_init(&sess_bus);
    int clu_can_fd = -1;
#ifdef __linux__
    clu_can_fd = open_clu_226_can_socket();
#endif

    DoorTracker dt;
    door_tracker_init(&dt);

    int ign_on = 0;
    int loaded_ign = 0;
    if (door_tracker_load(&dt, &loaded_ign, monotonic_ms()) == 0) {
        /* Preserve any pre-ignition or mid-trip door boarding across watcher reload/restart */
        (void)loaded_ign;
    }
    int synced_initial_ign = 0;
    int64_t eval_due_ms = 0;
    const char *eval_reason = "ign_on";
    int initial_pass_done = 0;
    int zone_done[NUM_SEATS] = {0, 0, 0, 0};
    int front_ign_active[2] = {0, 0};
    int wheel_done = 0;
    int drv_only_state = 0;
    int64_t last_sess_try_ms = 0;

    while (!g_stop_flag) {
        if (g_reload_flag) {
            g_reload_flag = 0;
            config_load(&cfg);
            log_msg("reloaded autoheat.conf (drv=%s[%d/%d/%d] pas=%s[%d/%d/%d] rl=%s[%d/%d/%d] rr=%s[%d/%d/%d] wheel=%s[%d] vent_ign=%s[%d/%d/%d] drv_only=%s)",
                    mode_to_str(cfg.seat_mode[ZONE_DRV]), cfg.seat_t1[ZONE_DRV], cfg.seat_t2[ZONE_DRV], cfg.seat_t3[ZONE_DRV],
                    mode_to_str(cfg.seat_mode[ZONE_PAS]), cfg.seat_t1[ZONE_PAS], cfg.seat_t2[ZONE_PAS], cfg.seat_t3[ZONE_PAS],
                    mode_to_str(cfg.seat_mode[ZONE_RL]),  cfg.seat_t1[ZONE_RL],  cfg.seat_t2[ZONE_RL],  cfg.seat_t3[ZONE_RL],
                    mode_to_str(cfg.seat_mode[ZONE_RR]),  cfg.seat_t1[ZONE_RR],  cfg.seat_t2[ZONE_RR],  cfg.seat_t3[ZONE_RR],
                    mode_to_str(cfg.wheel_mode), cfg.t_wheel,
                    vent_ign_to_str(cfg.vent_ign), cfg.vent_t1, cfg.vent_t2, cfg.vent_t3,
                    mode_to_str(cfg.driver_only_mode));
            if (!config_any_enabled(&cfg)) break;
        }

        int64_t now = monotonic_ms();

        if (sys_bus.fd < 0) {
            if (dbus_connect_system(&sys_bus) == 0) {
                (void)dbus_add_match(&sys_bus, "type='signal',interface='com.lge.car.micom.tmu'");
            } else {
                sleep_ms(2000);
                continue;
            }
        }

        if (sess_bus.fd < 0 && (last_sess_try_ms == 0 || (now - last_sess_try_ms) >= 3000)) {
            last_sess_try_ms = now;
            if (dbus_connect_session(&sess_bus) == 0) {
                (void)dbus_add_match(&sess_bus,
                    "type='signal',interface='com.lge.avn.appmanager.info',member='ign_status'");
                if (!synced_initial_ign) {
                    int q = dbus_query_session_ign(&sess_bus);
                    if (q >= 0) {
                        synced_initial_ign = 1;
                        if (q == 1 && !ign_on) {
                            ign_on = 1;
                            initial_pass_done = 0;
                            memset(zone_done, 0, sizeof(zone_done));
                            front_ign_active[0] = 0;
                            front_ign_active[1] = 0;
                            wheel_done = 0;
                            drv_only_state = 0;
                            eval_due_ms = now + IGN_SETTLE_MS;
                            eval_reason = "boot_ign_on";
                            write_ign_seats_state(1, 0, 0);
                            door_tracker_save(&dt, ign_on, now);
                            log_msg("initial ask_ign_status=1 -> scheduling auto-heat in %lld ms",
                                    (long long)IGN_SETTLE_MS);
                        }
                    }
                }
            }
        }

        now = monotonic_ms();
        if (eval_due_ms > 0 && now >= eval_due_ms) {
            eval_due_ms = 0;
            if (ign_on) {
                config_load(&cfg);
                if (!config_any_enabled(&cfg)) break;
                char sum[256] = "";
                int pass_front[2] = {0, 0};
                (void)run_autoheat_pass(&sys_bus, &cfg, &dt, eval_reason, 0,
                                        zone_done, &wheel_done, &drv_only_state, pass_front, sum, sizeof(sum));
                front_ign_active[0] |= pass_front[0];
                front_ign_active[1] |= pass_front[1];
                write_ign_seats_state(0, front_ign_active[0], front_ign_active[1]);
                initial_pass_done = 1;
            }
            continue;
        }

        int timeout_ms = (sess_bus.fd < 0) ? 3000 : -1;
        if (eval_due_ms > 0) {
            int64_t rem = eval_due_ms - now;
            if (rem < 0) rem = 0;
            if (timeout_ms < 0 || rem < timeout_ms) timeout_ms = (int)rem;
        }

        struct pollfd pfds[3];
        int nfds = 0;
        int sess_pidx = -1;
        int clu_pidx = -1;
        pfds[nfds].fd = sys_bus.fd;
        pfds[nfds].events = POLLIN;
        nfds++;
        if (sess_bus.fd >= 0) {
            sess_pidx = nfds;
            pfds[nfds].fd = sess_bus.fd;
            pfds[nfds].events = POLLIN;
            nfds++;
        }
        if (clu_can_fd >= 0) {
            clu_pidx = nfds;
            pfds[nfds].fd = clu_can_fd;
            pfds[nfds].events = POLLIN;
            nfds++;
        }

        int prc = poll(pfds, (nfds_t)nfds, timeout_ms);
        if (prc < 0) {
            if (errno == EINTR) continue;
            sleep_ms(500);
            continue;
        }
        if (prc == 0) continue;

        now = monotonic_ms();

#ifdef __linux__
        if (clu_pidx >= 0 && (pfds[clu_pidx].revents & (POLLIN | POLLHUP | POLLERR))) {
            for (;;) {
                struct can_frame cf;
                ssize_t cn = read(clu_can_fd, &cf, sizeof(cf));
                if (cn != (ssize_t)sizeof(cf)) {
                    if (cn < 0 && (errno == EAGAIN || errno == EINTR)) break;
                    close(clu_can_fd);
                    clu_can_fd = -1;
                    break;
                }
                if (cf.can_id & (CAN_RTR_FLAG | CAN_ERR_FLAG)) continue;
                uint32_t cid = cf.can_id & 0x1FFFFFFFu;
                if ((cid == 0x226u || cid == 0x08822501u) && cf.can_dlc >= 4 &&
                    cf.data[3] >= 1 && cf.data[3] <= 140) {
                    clu_temp_cache_save((double)cf.data[3] - 40.0, now);
                }
            }
        }
#else
        (void)clu_pidx;
#endif

        /* Drain System D-Bus signals (0x8340 power & 0x834B per-door CAR_IF) */
        if (pfds[0].revents & (POLLIN | POLLHUP | POLLERR)) {
            if (dbus_fill_once(&sys_bus, 0) < 0) {
                dbus_conn_close(&sys_bus);
            } else {
                for (;;) {
                    DbusMsgView mv;
                    ssize_t mlen = dbus_peek_msg(&sys_bus, &mv);
                    if (mlen < 0) { dbus_conn_close(&sys_bus); break; }
                    if (mlen == 0) break;

                    if (mv.msg_type == 4 && strcmp(mv.interface_name, "com.lge.car.micom.tmu") == 0 &&
                        strcmp(mv.signature, "ay") == 0 && mv.body_len >= 5) {
                        uint32_t alen = get_u32_le(mv.body);
                        if (alen >= 1 && 4u + alen <= mv.body_len) {
                            uint8_t b0 = mv.body[4];
                            if (strcmp(mv.member_name, "NotifyTMUPowerConditionEvent") == 0) {
                                int new_ign = (b0 >> 1) & 1;
                                synced_initial_ign = 1;
                                if (new_ign != ign_on) {
                                    ign_on = new_ign;
                                    door_tracker_on_ign_edge(&dt, ign_on, now);
                                    door_tracker_save(&dt, ign_on, now);
                                    if (ign_on) {
                                        initial_pass_done = 0;
                                        memset(zone_done, 0, sizeof(zone_done));
                                        front_ign_active[0] = 0;
                                        front_ign_active[1] = 0;
                                        wheel_done = 0;
                                        drv_only_state = 0;
                                        eval_due_ms = now + IGN_SETTLE_MS;
                                        eval_reason = "ign_on";
                                        write_ign_seats_state(1, 0, 0);
                                        log_msg("MICOM 0x8340 IGN 0 -> 1 (open=0x%X) -> scheduling auto-heat in 5s",
                                                dt.cur_open_mask);
                                    } else {
                                        eval_due_ms = 0;
                                        initial_pass_done = 0;
                                        front_ign_active[0] = 0;
                                        front_ign_active[1] = 0;
                                        clear_ign_seats_state();
                                        log_msg("MICOM 0x8340 IGN 1 -> 0 -> disarmed & armed for next ignition");
                                    }
                                }
                            } else if (strcmp(mv.member_name, "NotifyTMUBCANCARIFEvent") == 0) {
                                int live_new = door_tracker_on_carif(&dt, b0, now, ign_on);
                                door_tracker_save(&dt, ign_on, now);
                                if (ign_on && initial_pass_done && live_new != 0) {
                                    int need_board_eval = 0;
                                    for (int z = ZONE_PAS; z < NUM_SEATS; z++) {
                                        if (live_new & (1 << z)) {
                                            if (cfg.seat_mode[z] == MODE_DOOR && !zone_done[z]) {
                                                need_board_eval = 1;
                                            }
                                            if (z == ZONE_PAS && cfg.vent_ign == VENT_DOOR && !zone_done[ZONE_PAS]) {
                                                need_board_eval = 1;
                                            }
                                            if (cfg.driver_only_mode == MODE_SOLO && drv_only_state != 2) {
                                                need_board_eval = 1;
                                            }
                                        }
                                    }
                                    if (need_board_eval && eval_due_ms == 0) {
                                        eval_due_ms = now + BOARDING_SETTLE_MS;
                                        eval_reason = "door_boarded";
                                        log_msg("mid-trip passenger door opened (mask=0x%X) -> evaluating in 1.5s",
                                                live_new);
                                    }
                                }
                            }
                        }
                    }
                    dbus_consume_msg(&sys_bus, (size_t)mlen);
                }
            }
        }

        /* Drain Session D-Bus signals (ApplicationManager ign_status) */
        if (sess_pidx >= 0 && (pfds[sess_pidx].revents & (POLLIN | POLLHUP | POLLERR))) {
            if (dbus_fill_once(&sess_bus, 0) < 0) {
                dbus_conn_close(&sess_bus);
            } else {
                for (;;) {
                    DbusMsgView mv;
                    ssize_t mlen = dbus_peek_msg(&sess_bus, &mv);
                    if (mlen < 0) { dbus_conn_close(&sess_bus); break; }
                    if (mlen == 0) break;

                    if (mv.msg_type == 4 &&
                        strcmp(mv.interface_name, "com.lge.avn.appmanager.info") == 0 &&
                        strcmp(mv.member_name, "ign_status") == 0 &&
                        mv.body_len >= 4) {
                        int32_t v = (int32_t)get_u32_le(mv.body);
                        if (v == 0 || v == 1) {
                            synced_initial_ign = 1;
                            if (v != ign_on) {
                                ign_on = (int)v;
                                door_tracker_on_ign_edge(&dt, ign_on, now);
                                door_tracker_save(&dt, ign_on, now);
                                if (ign_on) {
                                    initial_pass_done = 0;
                                    memset(zone_done, 0, sizeof(zone_done));
                                    front_ign_active[0] = 0;
                                    front_ign_active[1] = 0;
                                    wheel_done = 0;
                                    drv_only_state = 0;
                                    eval_due_ms = now + IGN_SETTLE_MS;
                                    eval_reason = "ign_status";
                                    write_ign_seats_state(1, 0, 0);
                                    log_msg("Session ign_status 0 -> 1 -> scheduling auto-heat in 5s");
                                } else {
                                    eval_due_ms = 0;
                                    initial_pass_done = 0;
                                    front_ign_active[0] = 0;
                                    front_ign_active[1] = 0;
                                    clear_ign_seats_state();
                                    log_msg("Session ign_status 1 -> 0 -> armed for next ignition");
                                }
                            }
                        }
                    }
                    dbus_consume_msg(&sess_bus, (size_t)mlen);
                }
            }
        }
    }

    dbus_conn_close(&sys_bus);
    dbus_conn_close(&sess_bus);
    if (clu_can_fd >= 0) close(clu_can_fd);
    clear_ign_seats_state();
    unlink(pgf);
    if (lock_fd >= 0) close(lock_fd);
    log_msg("watcher stopped cleanly");
    return 0;
}

/* ============================================================================
 * Raw SocketCAN ID Inventory (`candump [secs]`, #28)
 * ============================================================================ */

#define CANDUMP_MAX_IDS 256

typedef struct {
    int ifindex;
    uint32_t raw_id;
    uint8_t dlc;
    uint32_t count;
    uint8_t first[8];
    uint8_t last[8];
    uint8_t minb[8];
    uint8_t maxb[8];
} CanIdStat;

static int can_id_needs_payload_redact(uint32_t raw_id) {
    uint32_t id = raw_id & 0x1FFFFFFFu;
    /* Redact CAN-TP navigation street-name frames (0x6E7, 0x49B) and OBD/UDS (0x7DF, 0x7E0..0x7EF) */
    if (id == 0x6E7u || id == 0x49Bu || id == 0x7DFu || (id >= 0x7E0u && id <= 0x7EFu)) {
        return 1;
    }
    return 0;
}

static void candump_record_stat(CanIdStat *tab, int max_n, int *cur_n,
                                int ifindex, uint32_t raw_id, uint8_t dlc, const uint8_t *data) {
    uint8_t clen = dlc > 8 ? 8 : dlc;
    for (int i = 0; i < *cur_n; i++) {
        if (tab[i].ifindex == ifindex && tab[i].raw_id == raw_id) {
            tab[i].count++;
            if (clen > tab[i].dlc) tab[i].dlc = clen;
            memset(tab[i].last, 0, 8);
            for (uint8_t b = 0; b < clen; b++) {
                tab[i].last[b] = data[b];
                if (data[b] < tab[i].minb[b]) tab[i].minb[b] = data[b];
                if (data[b] > tab[i].maxb[b]) tab[i].maxb[b] = data[b];
            }
            return;
        }
    }
    if (*cur_n >= max_n) return;
    CanIdStat *st = &tab[(*cur_n)++];
    memset(st, 0, sizeof(*st));
    st->ifindex = ifindex;
    st->raw_id = raw_id;
    st->dlc = clen;
    st->count = 1;
    for (uint8_t b = 0; b < clen; b++) {
        st->first[b] = data[b];
        st->last[b] = data[b];
        st->minb[b] = data[b];
        st->maxb[b] = data[b];
    }
}

#ifdef __linux__
static int cmp_can_id_stat(const void *a, const void *b) {
    const CanIdStat *sa = (const CanIdStat *)a;
    const CanIdStat *sb = (const CanIdStat *)b;
    if (sa->ifindex != sb->ifindex) return (sa->ifindex < sb->ifindex) ? -1 : 1;
    uint32_t ida = sa->raw_id & 0x1FFFFFFFu;
    uint32_t idb = sb->raw_id & 0x1FFFFFFFu;
    if (ida != idb) return (ida < idb) ? -1 : 1;
    return (sa->raw_id < sb->raw_id) ? -1 : (sa->raw_id > sb->raw_id ? 1 : 0);
}
#endif

static int cmd_candump(int secs) {
    if (secs < 1) secs = 3;
    if (secs > 30) secs = 30;
#ifdef __linux__
    int s = open_live_can_socket();
    if (s < 0) {
        printf("# Raw SocketCAN unavailable (err=%d)\n", -s);
        return 0;
    }
#ifdef CAN_RAW_FD_FRAMES
    int en_fd = 1;
    (void)setsockopt(s, SOL_CAN_RAW, CAN_RAW_FD_FRAMES, &en_fd, sizeof(en_fd));
#endif

    static CanIdStat stats[CANDUMP_MAX_IDS];
    int n_ids = 0;
    uint32_t total_frames = 0;
    int64_t deadline = monotonic_ms() + (int64_t)secs * 1000;

    for (;;) {
        int64_t now = monotonic_ms();
        if (now >= deadline) break;
        int wait_ms = (int)(deadline - now);
        if (wait_ms > 250) wait_ms = 250;

        struct pollfd pfd;
        pfd.fd = s;
        pfd.events = POLLIN;
        pfd.revents = 0;
        int pr = poll(&pfd, 1, wait_ms);
        if (pr <= 0) continue;

        for (;;) {
            uint8_t raw_buf[72];
            struct sockaddr_can raddr;
            socklen_t rlen = sizeof(raddr);
            memset(&raddr, 0, sizeof(raddr));
            ssize_t n = recvfrom(s, raw_buf, sizeof(raw_buf), MSG_DONTWAIT,
                                 (struct sockaddr *)&raddr, &rlen);
            if (n < (ssize_t)sizeof(struct can_frame)) break;

            uint32_t cid = 0;
            memcpy(&cid, raw_buf, sizeof(cid));
            if (cid & (CAN_RTR_FLAG | CAN_ERR_FLAG)) continue;
            uint8_t dlc = raw_buf[4];
            if (dlc > 8) dlc = 8;
            total_frames++;
            candump_record_stat(stats, CANDUMP_MAX_IDS, &n_ids,
                                raddr.can_ifindex, cid, dlc, raw_buf + 8);
        }
    }
    close(s);

    if (n_ids > 1) {
        qsort(stats, (size_t)n_ids, sizeof(stats[0]), cmp_can_id_stat);
    }

    printf("# Raw SocketCAN inventory (%ds, %u frames, %d unique IDs)\n",
           secs, total_frames, n_ids);
    for (int i = 0; i < n_ids; i++) {
        const CanIdStat *st = &stats[i];
        char ifname[IF_NAMESIZE];
        memset(ifname, 0, sizeof(ifname));
        if (!if_indextoname((unsigned int)st->ifindex, ifname)) {
            snprintf(ifname, sizeof(ifname), "if%d", st->ifindex);
        }
        uint32_t clean_id = st->raw_id & 0x1FFFFFFFu;
        const char *flag = (st->raw_id & CAN_EFF_FLAG) ? "EFF" : "SFF";
        if (can_id_needs_payload_redact(st->raw_id)) {
            printf("%-5s 0x%08X %s dlc=%u n=%-5u <CANTP/UDS-REDACTED>\n",
                   ifname, clean_id, flag, (unsigned)st->dlc, st->count);
            continue;
        }
        printf("%-5s 0x%08X %s dlc=%u n=%-5u first=[",
               ifname, clean_id, flag, (unsigned)st->dlc, st->count);
        for (uint8_t b = 0; b < st->dlc; b++) {
            printf("%s%02x", b ? " " : "", st->first[b]);
        }
        printf("] last=[");
        for (uint8_t b = 0; b < st->dlc; b++) {
            printf("%s%02x", b ? " " : "", st->last[b]);
        }
        printf("] range=[");
        for (uint8_t b = 0; b < st->dlc; b++) {
            if (st->minb[b] == st->maxb[b]) {
                printf("%s%02x", b ? " " : "", st->minb[b]);
            } else {
                printf("%s%02x..%02x", b ? " " : "", st->minb[b], st->maxb[b]);
            }
        }
        printf("]\n");
    }
    return 0;
#else
    printf("# Raw SocketCAN not available on non-Linux host (%ds)\n", secs);
    return 0;
#endif
}

/* ============================================================================
 * Built-In Deterministic Self-Test (`--selftest`)
 * ============================================================================ */

#define CHECK(cond, msg) do { \
    if (!(cond)) { \
        fprintf(stderr, "SELFTEST FAIL (%s:%d): %s\n", __FILE__, __LINE__, msg); \
        return 1; \
    } \
} while (0)

static int run_selftest(void) {
    /* 1. Config parsing & monotonic threshold clamping (t_lvl3 <= t_lvl2 <= t_lvl1) */
    AutoHeatConfig cfg;
    config_parse_text(&cfg, "drv=auto\nwheel=auto\npas=door\nrl=always\nrr=off\ndriver_only=solo\nt_lvl1=8\nt_lvl2=12\nt_lvl3=15\nt_wheel=9\n");
    CHECK(cfg.seat_mode[ZONE_DRV] == MODE_AUTO, "drv=auto");
    CHECK(cfg.wheel_mode == MODE_AUTO, "wheel=auto");
    CHECK(cfg.seat_mode[ZONE_PAS] == MODE_DOOR, "pas=door");
    CHECK(cfg.seat_mode[ZONE_RL] == MODE_ALWAYS, "rl=always");
    CHECK(cfg.seat_mode[ZONE_RR] == MODE_OFF, "rr=off");
    CHECK(cfg.driver_only_mode == MODE_SOLO, "driver_only=solo");
    CHECK(cfg.t_lvl1 == 8 && cfg.t_lvl2 == 8 && cfg.t_lvl3 == 8, "threshold ordering clamp");
    CHECK(cfg.t_wheel == 9, "t_wheel=9");

    config_parse_text(&cfg, "driver_only=solo\n");
    CHECK(config_any_enabled(&cfg) == 1 && config_any_heater_enabled(&cfg) == 0, "driver_only standalone enable");

    /* Warm seat-ventilation config, non-overlapping vent_t1 >= max(drv_t1, pas_t1) + 2 clamping, & desired_vent_can_state */
    config_parse_text(&cfg, "vent_ign=auto\n");
    CHECK(cfg.vent_ign == VENT_DOOR, "vent_ign=auto alias for door");
    CHECK(cfg.vent_t1 == 22 && cfg.vent_t2 == 26 && cfg.vent_t3 == 30, "vent_t1..3 defaults 22/26/30");
    CHECK(config_any_enabled(&cfg) == 1 && config_any_heater_enabled(&cfg) == 0, "vent_ign standalone enable");

    config_parse_text(&cfg, "vent_ign=driver\ndrv_t1=25\npas_t1=12\nvent_t1=22\nvent_t2=26\nvent_t3=30\n");
    CHECK(cfg.vent_ign == VENT_DRIVER, "vent_ign=driver");
    CHECK(cfg.vent_t1 == 27 && cfg.vent_t2 == 27 && cfg.vent_t3 == 30, "vent_t1 clamped >= drv_t1(25)+2=27 and vent_t2>=vent_t1");

    config_parse_text(&cfg, "vent_ign=always\ndrv_t1=10\npas_t1=24\nvent_t1=20\nvent_t2=22\nvent_t3=25\n");
    CHECK(cfg.vent_ign == VENT_ALWAYS, "vent_ign=always");
    CHECK(cfg.vent_t1 == 26 && cfg.vent_t2 == 26 && cfg.vent_t3 == 26, "vent_t1..3 clamped >= pas_t1(24)+2=26");

    config_parse_text(&cfg, "vent_ign=door\nvent_t1=22\nvent_t2=26\nvent_t3=30\n");
    CHECK(desired_vent_can_state(21.5, &cfg, 1, 6) == 0, "21.5 C < vent_t1 -> 0");
    CHECK(desired_vent_can_state(22.0, &cfg, 1, 6) == 3, "22.0 C -> Vent Low (3)");
    CHECK(desired_vent_can_state(26.0, &cfg, 1, 6) == 4, "26.0 C -> Vent Med (4)");
    CHECK(desired_vent_can_state(30.0, &cfg, 1, 6) == 5, "30.0 C -> Vent High (5)");
    CHECK(desired_vent_can_state(27.0, &cfg, 1, 5) == 5, "2-step vent opt=5 maps Med to High (5)");
    CHECK(desired_vent_can_state(27.0, &cfg, 0, 0) == 4, "unseen seat_seen=0 treats opt=0 as 3-step (4)");
    CHECK(desired_vent_can_state(32.0, &cfg, 1, 2) == 0, "heat-only opt=2 rejected for ventilation");
    CHECK(desired_vent_can_state(32.0, &cfg, 1, 1) == 0, "heat-only opt=1 rejected for ventilation");

    config_parse_text(&cfg, "drv=auto\nt_lvl1=10\nt_lvl2=5\nt_lvl3=0\nt_wheel=10\n");
    CHECK(desired_seat_level(10.0, &cfg) == 0, "10.0 C -> off");
    CHECK(desired_seat_level(9.5, &cfg) == 1, "9.5 C -> L1");
    CHECK(desired_seat_level(5.0, &cfg) == 1, "5.0 C -> L1");
    CHECK(desired_seat_level(4.5, &cfg) == 2, "4.5 C -> L2");
    CHECK(desired_seat_level(0.0, &cfg) == 2, "0.0 C -> L2");
    CHECK(desired_seat_level(-0.5, &cfg) == 3, "-0.5 C -> L3");

    /* Per-seat granular thresholds (@blfarkas example: Driver 10/5/0 C, Passenger 7/3/-2 C, Rear independent) */
    config_parse_text(&cfg,
        "drv=auto\npas=door\nrl=door\nrr=door\n"
        "drv_t1=10\ndrv_t2=5\ndrv_t3=0\n"
        "pas_t1=7\npas_t2=3\npas_t3=-2\n"
        "rl_t1=6\nrl_t2=2\nrl_t3=-4\n"
        "rr_t1=8\nrr_t2=4\nrr_t3=-1\n");
    CHECK(desired_seat_level_zone(8.0, &cfg, ZONE_DRV) == 1, "8.0 C -> Drv L1 (<10)");
    CHECK(desired_seat_level_zone(8.0, &cfg, ZONE_PAS) == 0, "8.0 C -> Pas Off (>=7)");
    CHECK(desired_seat_level_zone(4.0, &cfg, ZONE_DRV) == 2, "4.0 C -> Drv L2 (<5)");
    CHECK(desired_seat_level_zone(4.0, &cfg, ZONE_PAS) == 1, "4.0 C -> Pas L1 (<7)");
    CHECK(desired_seat_level_zone(-1.0, &cfg, ZONE_DRV) == 3, "-1.0 C -> Drv L3 (<0)");
    CHECK(desired_seat_level_zone(-1.0, &cfg, ZONE_PAS) == 2, "-1.0 C -> Pas L2 (<3, >=-2)");
    CHECK(desired_seat_level_zone(-2.5, &cfg, ZONE_PAS) == 3, "-2.5 C -> Pas L3 (<-2)");
    CHECK(desired_seat_level_zone(5.5, &cfg, ZONE_RL) == 1 && desired_seat_level_zone(6.5, &cfg, ZONE_RL) == 0, "RL 6/2/-4");
    CHECK(desired_seat_level_zone(-1.5, &cfg, ZONE_RR) == 3 && desired_seat_level_zone(-0.5, &cfg, ZONE_RR) == 2, "RR 8/4/-1");

    /* 2. 2-step vs 3-step vs vent-only seat option mapping */
    CHECK(seat_target_can_state(2, 0) == 0, "opt 0 has no heater");
    CHECK(seat_target_can_state(2, 3) == 0, "opt 3 vent-only has no heater");
    CHECK(seat_target_can_state(2, 4) == 0, "opt 4 vent-only has no heater");
    CHECK(seat_target_can_state(1, 1) == 6, "2-step L1 -> 6");
    CHECK(seat_target_can_state(2, 1) == 8, "2-step L2 -> 8 (High)");
    CHECK(seat_target_can_state(3, 5) == 8, "2-step heat+vent L3 -> 8");
    CHECK(seat_target_can_state(1, 6) == 6, "3-step L1 -> 6");
    CHECK(seat_target_can_state(2, 6) == 7, "3-step L2 -> 7");
    CHECK(seat_target_can_state(3, 2) == 8, "3-step L3 -> 8");
    CHECK(desired_seat_level_for_opt(1.0, &cfg, ZONE_RL, 1) == 1, "2-step rear uses Low (t1) until High (t3)");
    CHECK(desired_seat_level_for_opt(-4.5, &cfg, ZONE_RL, 1) == 3, "2-step rear uses High below t3");
    CHECK(desired_seat_level_for_opt(1.0, &cfg, ZONE_RL, 6) == 2, "3-step seat uses Med below t2");

    /* 3. Exact 0x04A2 (all 4 seats) and 0x04CA (wheel) frame bytes vs AppHomeScreen */
    uint8_t fp[11], fr[11];
    const uint8_t want_rel[11] = { 0x04, 0xA2, 0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    CHECK(build_seat_4a2_frames(ZONE_DRV, 7, fp, fr) == 0, "drv 4a2");
    CHECK(fp[0] == 0x04 && fp[1] == 0xA2 && fp[2] == 0x08 && fp[7] == 0x7F && fp[8] == 0xFF, "drv d4=0x7F");
    CHECK(memcmp(fr, want_rel, 11) == 0, "4a2 release all FF");

    CHECK(build_seat_4a2_frames(ZONE_PAS, 6, fp, fr) == 0, "pas 4a2");
    CHECK(fp[7] == 0xF6 && fp[8] == 0xFF, "pas d4=0xF6");

    CHECK(build_seat_4a2_frames(ZONE_RL, 8, fp, fr) == 0, "rl 4a2");
    CHECK(fp[7] == 0xFF && fp[8] == 0x8F, "rl d5=0x8F");

    CHECK(build_seat_4a2_frames(ZONE_RR, 7, fp, fr) == 0, "rr 4a2");
    CHECK(fp[7] == 0xFF && fp[8] == 0xF7, "rr d5=0xF7");

    CHECK(build_seat_4a2_frames(ZONE_DRV, 4, fp, fr) == 0 && fp[7] == 0x4F, "drv vent Med d4=0x4F");
    CHECK(build_seat_4a2_frames(ZONE_PAS, 3, fp, fr) == 0 && fp[7] == 0xF3, "pas vent Low d4=0xF3");

    build_wheel_4ca_frames(fp, fr);
    CHECK(fp[0] == 0x04 && fp[1] == 0xCA && fp[2] == 0x08 && fp[9] == 0x7F, "wheel press 04 CA .. 7F FF");
    CHECK(fr[0] == 0x04 && fr[1] == 0xCA && fr[2] == 0x08 && fr[9] == 0x3F, "wheel rel 04 CA .. 3F FF");

    const uint8_t want_41d_rel[11] = { 0x04, 0x1D, 0x08, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    build_driver_only_41d_frames(1, fp, fr);
    CHECK(fp[0] == 0x04 && fp[1] == 0x1D && fp[2] == 0x08 && fp[7] == 0xFD && fp[8] == 0xFF, "41d ON d4=0xFD");
    CHECK(memcmp(fr, want_41d_rel, 11) == 0, "41d ON release all FF");
    build_driver_only_41d_frames(0, fp, fr);
    CHECK(fp[0] == 0x04 && fp[1] == 0x1D && fp[2] == 0x08 && fp[7] == 0xFC && fp[8] == 0xFF, "41d OFF d4=0xFC");
    CHECK(memcmp(fr, want_41d_rel, 11) == 0, "41d OFF release all FF");

    /* 4. Outside temperature decoding, CAN_EFF_FLAG-tagged 11-bit frames (can0 SPI), and 0x383/0x384 */
    CanSnapshot s;
    memset(&s, 0, sizeof(s));
    uint8_t zero8[8] = {0};
    parse_can_frame(0x31Cu, 0, 8, zero8, &s); /* d[0]=0 invalid */
    parse_can_frame(0x226u, 0, 8, zero8, &s); /* d[3]=0 uninitialized -40 C */
    can_snapshot_finalize(&s);
    CHECK(!s.has_temp, "reject uninitialized 0x00 (-40 C)");

    uint8_t d31c_m40[8] = { 2, 0, 0, 0, 0, 0, 0, 0 };
    parse_can_frame(0x31Cu, 0, 8, d31c_m40, &s);
    can_snapshot_finalize(&s);
    CHECK(!s.has_temp, "reject unconfirmed d[0]=2 (-40 C) without 0x226 confirmation");

    /* Replay Gen5W_L MICOM SPI can0 frames carrying CAN_EFF_FLAG (0x80000000) on 11-bit IDs */
    memset(&s, 0, sizeof(s));
    uint8_t d31c_eff[8] = { 91, 0, 0, 0, 0, 0, 0, 0 };        /* 91*0.5 - 41 = 4.5 C */
    uint8_t d226_eff[8] = { 0, 0, 0, 44, 0, 0, 0, 0 };        /* 44 - 40 = 4.0 C */
    uint8_t shvu_drv[8] = { (uint8_t)((2u << 3) | 6u), 0 };   /* state=2 Off, opt=6 */
    uint8_t icu_418[8] = { 0, 0x04, 0 };                      /* wheel ON */
    uint8_t datc_380[8] = { 0, 0, 0, 16, 0, 16, 0, 0 };       /* 22.0 C */
    uint8_t datc_383[8] = { 0, 0, 0, 0x10, 0x01, 0, 0, 0 };   /* run=1 */
    uint8_t datc_384[8] = { 0, 0, 0, 0x03, 0x10, 0, 0, 0 };   /* blower=3, driver_only=1 (ON) */
    parse_can_frame(0x8000031Cu, 1, 8, d31c_eff, &s);
    parse_can_frame(0x80000226u, 1, 8, d226_eff, &s);
    parse_can_frame(0x80000496u, 1, 8, shvu_drv, &s);
    parse_can_frame(0x80000418u, 1, 8, icu_418, &s);
    parse_can_frame(0x80000380u, 1, 8, datc_380, &s);
    parse_can_frame(0x80000383u, 1, 8, datc_383, &s);
    parse_can_frame(0x80000384u, 1, 8, datc_384, &s);
    can_snapshot_finalize(&s);
    CHECK(s.has_31c && fabs(s.temp_31c - 4.5) < 0.01, "EFF-tagged 11-bit 0x8000031C -> 4.5 C");
    CHECK(s.has_226 && fabs(s.temp_226 - 4.0) < 0.01, "EFF-tagged 11-bit 0x80000226 -> 4.0 C");
    CHECK(s.has_temp && fabs(s.temp_c - 4.0) < 0.01, "prefers cluster 0x226 (4.0 C) when within 2.0 C of 0x31C (4.5 C)");

    /* #24 regression: cluster 0x08822501 reports 15 C while DATC 0x0C431A02 reports 14.0 C -> matches cluster 15.0 C */
    CanSnapshot s24;
    memset(&s24, 0, sizeof(s24));
    uint8_t d31c_14[8] = { 110, 0, 0, 0, 0, 0, 0, 0 }; /* 110*0.5 - 41 = 14.0 C */
    uint8_t d226_15[8] = { 0, 0, 0, 55, 0, 0, 0, 0 };  /* 55 - 40 = 15.0 C */
    parse_can_frame(0x0C431A02u, 1, 8, d31c_14, &s24);
    parse_can_frame(0x08822501u, 1, 8, d226_15, &s24);
    can_snapshot_finalize(&s24);
    CHECK(s24.has_temp && fabs(s24.temp_c - 15.0) < 0.01, "#24 cluster 15 C preferred over DATC 14.0 C");

    /* Stale 0x226 guard: if cached/stale 0x226 (15 C) diverges > 2.0 C from live 0x31C (2.0 C), trust live 0x31C */
    memset(&s24, 0, sizeof(s24));
    uint8_t d31c_02[8] = { 86, 0, 0, 0, 0, 0, 0, 0 };  /* 86*0.5 - 41 = 2.0 C */
    parse_can_frame(0x0C431A02u, 1, 8, d31c_02, &s24);
    parse_can_frame(0x08822501u, 1, 8, d226_15, &s24);
    can_snapshot_finalize(&s24);
    CHECK(s24.has_temp && fabs(s24.temp_c - 2.0) < 0.01, "divergent stale 0x226 (>2 C) rejected in favor of live 0x31C");
    CHECK(s.seat_seen[ZONE_DRV] && s.seat_opt[ZONE_DRV] == 6 && s.seat_state[ZONE_DRV] == 2, "EFF-tagged 0x496 decode");
    CHECK(s.wheel_seen && s.wheel_on == 1, "EFF-tagged 0x418 wheel ON decode");
    CHECK(s.hvac_seen && s.hvac_active == 1, "EFF-tagged 0x383/0x384 HVAC active");
    CHECK(s.driver_only_seen && s.driver_only_on == 1, "EFF-tagged 0x384 Driver Only ON");
    config_parse_text(&cfg, "drv=auto\nwheel=auto\ndriver_only=solo\n");
    CHECK(snapshot_has_wanted_frames(&s, &cfg) == 1, "snapshot_has_wanted_frames satisfied");

    /* Also verify 29-bit CAN-FD sub-frame IDs */
    memset(&s, 0, sizeof(s));
    uint8_t d31c_ok[8] = { 89, 0, 0, 0, 0, 0, 0, 0 }; /* 89*0.5 - 41 = 3.5 C */
    uint8_t datc_384_off[8] = { 0, 0, 0, 0x00, 0x20, 0, 0, 0 }; /* blower=0, driver_only=2 (OFF) */
    uint8_t datc_383_off[8] = { 0, 0, 0, 0x00, 0x02, 0, 0, 0 }; /* run=2 (OFF) */
    parse_can_frame(0x0C431A02u, 1, 8, d31c_ok, &s);
    parse_can_frame(0x0E038301u, 1, 8, datc_383_off, &s);
    parse_can_frame(0x0E038401u, 1, 8, datc_384_off, &s);
    can_snapshot_finalize(&s);
    CHECK(s.has_temp && fabs(s.temp_c - 3.5) < 0.01, "29-bit 0x0C431A02 -> 3.5 C");
    CHECK(s.hvac_seen && s.hvac_active == 0, "29-bit 0x0E038301 HVAC Off");
    CHECK(s.driver_only_seen && s.driver_only_on == 0, "29-bit 0x0E038401 Driver Only Off");

    /* 5. Door boarding, lock-reset, 90s exit cooldown, and 60s post-ignition window */
    DoorTracker dt;
    door_tracker_init(&dt);
    /* Driver & Passenger board at t=10s, then car is locked (b0=0x00) at t=15s -> wiped! */
    (void)door_tracker_on_carif(&dt, 0x33u, 10000, 0);
    CHECK(door_zone_is_boarded(&dt, ZONE_PAS, 12000) == 1, "pas boarded pre-lock");
    (void)door_tracker_on_carif(&dt, 0x00u, 15000, 0);
    CHECK(door_zone_is_boarded(&dt, ZONE_PAS, 16000) == 0, "all-locked b0=0x00 clears prior doors");

    /* Next morning t=100s: unlock all (0x0F), only Driver opens door (0x1F -> 0x0F) */
    (void)door_tracker_on_carif(&dt, 0x0Fu, 100000, 0);
    (void)door_tracker_on_carif(&dt, 0x1Fu, 101000, 0);
    (void)door_tracker_on_carif(&dt, 0x0Fu, 104000, 0);
    CHECK(door_zone_is_boarded(&dt, ZONE_DRV, 110000) == 1, "driver boarded");
    CHECK(door_zone_is_boarded(&dt, ZONE_PAS, 110000) == 0, "passenger NOT boarded");
    CHECK(any_passenger_occupied(&dt, NULL, 110000) == 0, "solo driver -> no passenger boarded");

    /* IGN ON at t=110s; Rear Left passenger opens door 15 minutes into trip (t=1010s) -> full-trip boarding! */
    door_tracker_on_ign_edge(&dt, 1, 110000);
    int lnew = door_tracker_on_carif(&dt, 0x4Fu, 1010000, 1);
    CHECK((lnew & (1 << ZONE_RL)) != 0, "mid-trip boarding RL detected without 60s cap");
    CHECK(door_zone_is_boarded(&dt, ZONE_RL, 1011500) == 1, "RL marked boarded mid-trip");
    CHECK(any_passenger_occupied(&dt, NULL, 1011500) == 1, "mid-trip boarding cancels solo state");

    /* Verify can0 3M 0x411 door switches (from real 2021 IONIQ 5 capture) vs can1 SBR/seatbelt signals */
    CanSnapshot s_occ;
    memset(&s_occ, 0, sizeof(s_occ));
    /* Real 2021 IONIQ 5 can0 0x411 frames: 00 02 40 50 00 00 10 00 -> RL door open, Pas/RR closed */
    uint8_t c0_411_rl[8] = { 0x00, 0x02, 0x40, 0x50, 0x00, 0x00, 0x10, 0x00 };
    parse_can_frame_bus(0x80000411u, 1, 0, 8, c0_411_rl, &s_occ);
    CHECK(s_occ.can_door_open_mask == (1u << ZONE_RL) && s_occ.sbr_occ_mask == 0, "can0 3M 0x411 RL door");
    uint8_t c0_411_closed[8] = { 0x00, 0x02, 0x40, 0x50, 0x00, 0x00, 0x00, 0x00 };
    parse_can_frame_bus(0x80000411u, 1, 0, 8, c0_411_closed, &s_occ);
    CHECK(s_occ.can_door_open_mask == 0, "can0 3M 0x411 all doors closed");

    /* can1 ValetModeCommon SBR pressure mat (Warn_PassStOccSta=1 on 0x411, Warn_RrRhtSBRMATSwSta=1 on 0x418) */
    uint8_t c1_411_pas[8] = { 0x00, 0x00, 0x00, 0x00, 0x00, 0x40, 0x00, 0x00 }; /* d[5] bits 7:6 = 1 */
    uint8_t c1_418_rr[8]  = { 0x00, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x00 }; /* d[2] bits 5:4 = 1 */
    parse_can_frame_bus(0x411u, 0, 1, 8, c1_411_pas, &s_occ);
    parse_can_frame_bus(0x418u, 0, 1, 8, c1_418_rr, &s_occ);
    DoorTracker empty_dt;
    door_tracker_init(&empty_dt);
    CHECK(zone_is_occupied(&empty_dt, &s_occ, ZONE_PAS, 200000) == 1, "can1 PassStOccSta marks Pas occupied");
    CHECK(zone_is_occupied(&empty_dt, &s_occ, ZONE_RR, 200000) == 1, "can1 RrRhtSBRMAT marks RR occupied");
    CHECK(zone_is_occupied(&empty_dt, &s_occ, ZONE_RL, 200000) == 0, "can1 RrLftSBRMAT=0 stays unoccupied");
    CHECK(any_passenger_occupied(&empty_dt, &s_occ, 200000) == 1, "can1 SBR cancels solo Driver Only");

    /* End of trip: IGN OFF at t=500s, passenger opens door at t=510s to exit without locking */
    (void)door_tracker_on_carif(&dt, 0x0Fu, 499000, 1);
    door_tracker_on_ign_edge(&dt, 0, 500000);
    (void)door_tracker_on_carif(&dt, 0x2Fu, 510000, 0); /* within 90s exit cooldown */
    (void)door_tracker_on_carif(&dt, 0x0Fu, 515000, 0);
    CHECK(door_zone_is_boarded(&dt, ZONE_PAS, 550000) == 0, "90s exit cooldown ignores passenger exit");

    /* 6. autoheat.doors save/load persistence across cmd_watch & cmd_trigger */
    char prev_rd[PATH_MAX] = "";
    const char *erd = getenv("IONIQAPP_RUNDIR");
    if (erd) snprintf(prev_rd, sizeof(prev_rd), "%s", erd);
    char test_rd[128];
    snprintf(test_rd, sizeof(test_rd), "/tmp/ioniq-ah-selftest-%d", (int)getpid());
    mkdir(test_rd, 0755);
    setenv("IONIQAPP_RUNDIR", test_rd, 1);
    {
        DoorTracker sdt, ldt;
        door_tracker_init(&sdt);
        (void)door_tracker_on_carif(&sdt, 0x3Fu, 200000, 0); /* Drv+Pas pre-ign */
        door_tracker_on_ign_edge(&sdt, 1, 205000);
        (void)door_tracker_on_carif(&sdt, 0x4Fu, 210000, 1); /* RL mid-trip */
        door_tracker_save(&sdt, 1, 210000);

        int lign = 0;
        CHECK(door_tracker_load(&ldt, &lign, 215000) == 0, "door_tracker_load ok");
        CHECK(lign == 1, "loaded ign_on=1");
        CHECK(door_zone_is_boarded(&ldt, ZONE_PAS, 215000) == 1, "loaded pre-ign Pas boarding");
        CHECK(door_zone_is_boarded(&ldt, ZONE_RL, 215000) == 1, "loaded live RL boarding");
        CHECK(door_zone_is_boarded(&ldt, ZONE_RR, 215000) == 0, "loaded RR stays unboarded");

        /* Verify recent cluster 0x226 tmpfs cache bridges IGN OFF -> Bluelink IGN3=1 when CLU is dark */
        clu_temp_cache_save(15.0, 210000);
        CanSnapshot s_ign3;
        memset(&s_ign3, 0, sizeof(s_ign3));
        uint8_t f31c_14[8] = { 110, 0, 0, 0, 0, 0, 0, 0 }; /* 14.0 C */
        parse_can_frame(0x0C431A02u, 1, 8, f31c_14, &s_ign3);
        can_snapshot_finalize(&s_ign3);
        clu_temp_cache_apply(&s_ign3, 230000); /* 20 s after IGN OFF */
        CHECK(s_ign3.used_cached_226 == 1 && fabs(s_ign3.temp_c - 15.0) < 0.01,
              "recent cluster 15 C cache applied during Bluelink IGN3 when 0x31C=14.0 C");

        /* Expired (> 30 min) cluster cache must NOT override live 0x31C */
        memset(&s_ign3, 0, sizeof(s_ign3));
        parse_can_frame(0x0C431A02u, 1, 8, f31c_14, &s_ign3);
        can_snapshot_finalize(&s_ign3);
        clu_temp_cache_apply(&s_ign3, 210000 + CLU_CACHE_EXPIRE_MS + 1000);
        CHECK(s_ign3.used_cached_226 == 0 && fabs(s_ign3.temp_c - 14.0) < 0.01,
              "expired cluster cache (>30m) ignored in favor of live 0x31C");

        /* Verify per-ignition front-seat ownership marker for ioniq-rclimate.sh handoff (#24) */
        write_ign_seats_state(1, 0, 0);
        char isp[PATH_MAX];
        snprintf(isp, sizeof(isp), "%s/autoheat.ign_seats", test_rd);
        FILE *isf = fopen(isp, "r");
        CHECK(isf != NULL, "autoheat.ign_seats created");
        char isbuf[128] = "";
        size_t isn = fread(isbuf, 1, sizeof(isbuf) - 1, isf);
        isbuf[isn] = '\0';
        fclose(isf);
        CHECK(strcmp(isbuf, "pending=1\ndrv=0\npas=0\n") == 0, "autoheat.ign_seats pending=1");
        write_ign_seats_state(0, 1, 0);
        isf = fopen(isp, "r");
        CHECK(isf != NULL, "autoheat.ign_seats updated");
        isn = fread(isbuf, 1, sizeof(isbuf) - 1, isf);
        isbuf[isn] = '\0';
        fclose(isf);
        CHECK(strcmp(isbuf, "pending=0\ndrv=1\npas=0\n") == 0, "autoheat.ign_seats pending=0 drv=1 pas=0");
        clear_ign_seats_state();
        CHECK(access(isp, F_OK) != 0, "autoheat.ign_seats cleared on IGN OFF");

        /* Verify 0x380 / 0x382 / 0x384 DATC A/C, AUTO, Recirc, Blower, and Target readback (#24) */
        CanSnapshot s_datc;
        memset(&s_datc, 0, sizeof(s_datc));
        uint8_t f380[8] = { 0, 0, 0, 12, 0, 12, 0, 1 }; /* 20.0 C */
        uint8_t f382[8] = { 0, 0, 0, 2, 0, 0x04, 0x01, 0 }; /* AUTO=1 (d5>>2=1), A/C=1 (d6&3=1), Fresh (d6>>2=0) */
        uint8_t f384[8] = { 0, 0, 0, 5, 0, 0, 0, 0 }; /* raw blower 5 -> panel step 4 */
        parse_can_frame(0x380u, 0, 8, f380, &s_datc);
        parse_can_frame(0x382u, 0, 8, f382, &s_datc);
        parse_can_frame(0x384u, 0, 8, f384, &s_datc);
        can_snapshot_finalize(&s_datc);
        CHECK(s_datc.target_seen && fabs(s_datc.target_c - 20.0) < 0.01, "0x380 target_c 20.0 C");
        CHECK(s_datc.auto_seen && s_datc.auto_on == 1, "0x382 AUTO=1");
        CHECK(s_datc.ac_seen && s_datc.ac_on == 1, "0x382 AC=1");
        CHECK(s_datc.recirc_seen && s_datc.recirc_on == 0, "0x382 Fresh Air");
        CHECK(s_datc.blower_seen && s_datc.blower_step == 4, "0x384 blower step 4");
        f382[5] = 0x08; /* AUTO=2 (OFF) */
        f382[6] = 0x06; /* A/C=2 (OFF), Recirc=1 (ON) */
        parse_can_frame(0x382u, 0, 8, f382, &s_datc);
        can_snapshot_finalize(&s_datc);
        CHECK(s_datc.auto_seen && s_datc.auto_on == 0, "0x382 AUTO=0");
        CHECK(s_datc.ac_seen && s_datc.ac_on == 0, "0x382 AC=0");
        CHECK(s_datc.recirc_seen && s_datc.recirc_on == 1, "0x382 Recirc=1");

        /* Verify raw SocketCAN inventory privacy redaction & range tracker (#28) */
        CHECK(can_id_needs_payload_redact(0x6E7u) == 1, "redact 0x6E7 CAN-TP road name");
        CHECK(can_id_needs_payload_redact(0x49Bu) == 1, "redact 0x49B 2D CAN-TP road name");
        CHECK(can_id_needs_payload_redact(0x7E8u) == 1, "redact 0x7E8 UDS OBD response");
        CHECK(can_id_needs_payload_redact(0x410u) == 0, "keep 0x410 ICU 12V SoC");
        CHECK(can_id_needs_payload_redact(0x09425502u) == 0, "keep 0x09425502 LDC 100ms");
        CanIdStat st_tab[4];
        int st_n = 0;
        uint8_t d_a[8] = { 0, 0, 84, 0x23, 0, 0, 0, 0 };
        uint8_t d_b[8] = { 0, 0, 86, 0x25, 0, 0, 0, 0 };
        candump_record_stat(st_tab, 4, &st_n, 2, 0x80000410u, 8, d_a);
        candump_record_stat(st_tab, 4, &st_n, 2, 0x80000410u, 8, d_b);
        CHECK(st_n == 1 && st_tab[0].count == 2 && st_tab[0].minb[2] == 84 && st_tab[0].maxb[2] == 86,
              "candump_record_stat aggregates min/max per byte");

        char dp[PATH_MAX];
        snprintf(dp, sizeof(dp), "%s/autoheat.doors", test_rd);
        unlink(dp);
        snprintf(dp, sizeof(dp), "%s/autoheat.clu_temp", test_rd);
        unlink(dp);
        rmdir(test_rd);
    }
    if (prev_rd[0]) setenv("IONIQAPP_RUNDIR", prev_rd, 1);
    else unsetenv("IONIQAPP_RUNDIR");

    printf("SELFTEST OK\n");
    return 0;
}

int main(int argc, char **argv) {
    const char *cmd = (argc > 1) ? argv[1] : "probe";
    if (strcmp(cmd, "--selftest") == 0 || strcmp(cmd, "selftest") == 0) {
        return run_selftest();
    }
    if (strcmp(cmd, "probe") == 0) {
        return cmd_probe();
    }
    if (strcmp(cmd, "candump") == 0) {
        int secs = (argc > 2) ? atoi(argv[2]) : 3;
        return cmd_candump(secs);
    }
    if (strcmp(cmd, "trigger") == 0) {
        return cmd_trigger((argc > 2) ? argv[2] : "manual_test");
    }
    if (strcmp(cmd, "watch") == 0) {
        return cmd_watch();
    }
    fprintf(stderr, "Usage: %s {watch|trigger [reason]|probe|candump [secs]|--selftest}\n", argv[0]);
    return 2;
}
