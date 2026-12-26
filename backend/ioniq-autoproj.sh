#!/bin/sh
# ioniq-autoproj.sh - Opt-in "Auto-open CarPlay / Android Auto" on boot & ignition wake.
#
# When enabled (/rw_data/ioniqapp/auto_projection), automatically brings an active Wireless/Wired
# CarPlay (app 110, reason 41) or Android Auto (app 111, reason 42) session to the foreground
# ONCE per ignition cycle — and ONLY while the head unit is still resting on APP_HOME (11).
#
# Safety invariants:
#   - Never interrupts APP_STANDBY (10, waits until disclaimer transitions to APP_HOME 11).
#   - Never interrupts Reverse Camera / SVM, Setup, Radio, Media, Navigation, or IONIQ Control:
#     if the driver has already left APP_HOME (drawing app != 10 and != 11), stands down for the
#     entire ignition cycle.
#   - Zero background processes when disabled.
#
# Usage: ioniq-autoproj.sh {on|off|state|watcher_state|watch|trip_once|restart|stop}
set -u

PATH=${PATH:-/usr/bin:/bin}:/usr/sbin:/sbin:/usr/bin:/bin
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
DBUS_SEND=${IONIQ_DBUS_SEND:-dbus-send}
IAP2_STATE=${IONIQAPP_IAP2_STATE:-/run/iap2bt/state}
AA_ACTIVE=${IONIQAPP_AA_ACTIVE:-/run/iap2bt/aa.active}
TCP_PROC=${IONIQAPP_TCP_PROC:-/proc/net/tcp /proc/net/tcp6}
POLL_SLEEP=${IONIQ_AUTOPROJ_POLL_SLEEP:-1.5}
SETTLE_SLEEP=${IONIQ_AUTOPROJ_SETTLE_SLEEP:-1}
MAX_STEPS=${IONIQ_AUTOPROJ_MAX_STEPS:-80}
STABILIZE_STEPS=${IONIQ_AUTOPROJ_STABILIZE_STEPS:-10}
MAX_ATTEMPTS=${IONIQ_AUTOPROJ_MAX_ATTEMPTS:-3}
LOGDIR="$BASE/logs"
mkdir -p "$LOGDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; RUNDIR=/tmp; }

FLAG="$BASE/auto_projection"
LOG="$LOGDIR/autoproj.log"
PGF="$RUNDIR/autoproj.pgid"

smack_open() {
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$@" 2>/dev/null || true
}
smack_open "$RUNDIR"

log_ap() {
    _sz=0
    if [ -f "$LOG" ]; then
        _sz=$(wc -c < "$LOG" 2>/dev/null | tr -d ' ' || echo 0)
    fi
    case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
    if [ "$_sz" -gt 65536 ]; then
        tail -n 250 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null || true
    fi
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    smack_open "$LOG"
}

is_enabled() {
    [ -f "$FLAG" ]
}

is_running() {
    [ -f "$PGF" ] || return 1
    _p=$(tr -d '\r\n ' < "$PGF" 2>/dev/null || echo "")
    case "$_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/cmdline" ]; then
        tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null | grep -q 'ioniq-autoproj.*watch' || return 1
    fi
    return 0
}

load_session_bus() {
    if [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
        export DBUS_SESSION_BUS_ADDRESS
        return 0
    fi
    if [ -f /tmp/session_appmgr.env ]; then
        . /tmp/session_appmgr.env 2>/dev/null || true
    fi
    if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -f /tmp/session_appmgr ]; then
        DBUS_SESSION_BUS_ADDRESS=$(head -n 1 /tmp/session_appmgr 2>/dev/null | tr -d '\r\n')
    fi
    [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || return 1
    export DBUS_SESSION_BUS_ADDRESS
    return 0
}

sleep_poll() {
    sleep "$POLL_SLEEP" 2>/dev/null || sleep 2
}

sleep_settle() {
    sleep "$SETTLE_SLEEP" 2>/dev/null || sleep 1
}

ask_appmgr_i32() {
    _member=$1
    shift
    _out=$("$DBUS_SEND" --session --print-reply --reply-timeout=1500 \
        --dest=com.lge.hyundai.avn.appmanager /Information \
        "com.lge.avn.appmanager.info.$_member" "$@" 2>/dev/null | tail -n 1 | tr -s ' ')
    case "$_out" in
        *"int32 "*)
            printf '%s\n' "${_out##*int32 }" | awk '{print $1}'
            return 0
            ;;
    esac
    return 1
}

latest_iap2_stage() {
    [ -r "$IAP2_STATE" ] || return 1
    tail -n 1 "$IAP2_STATE" 2>/dev/null | awk '
        {
            sub(/\r$/, "")
            if ($1 ~ /^[0-9]+(\.[0-9]+)?$/ && NF >= 2) {
                sub(/^[0-9]+(\.[0-9]+)?[[:space:]]+/, "")
            }
            gsub(/^[[:space:]]+|[[:space:]]+$/, "")
            print
        }
    '
}

cp_session_ready() {
    _cp_en=$(ask_appmgr_i32 ask_carplay_play_enable_status || echo 0)
    [ "$_cp_en" = "1" ] || return 1
    # iap2bt appends timestamped milestones ("44.6 tunnel_start") to /run/iap2bt/state.
    # Require the latest stage to be an active Wi-Fi CarPlay tunnel (tunnel_*, excluding
    # tunnel_end / tunnel_session_closed), while still allowing wired USB CarPlay when
    # iap2bt is idle (waiting_for_phone / listen_ok / receiver_info_*).
    if [ -r "$IAP2_STATE" ]; then
        _st=$(latest_iap2_stage || echo "")
        case "$_st" in
            ""|start|mfi_ok|adapter_found|listen_ok*|receiver_info_*|waiting_for_phone)
                return 0
                ;;
            tunnel_end*|tunnel_session_closed*)
                return 1
                ;;
            tunnel_*)
                return 0
                ;;
            *)
                return 1
                ;;
        esac
    fi
    return 0
}

first_wl() {
    for _d in /sys/class/net/wlan*; do
        [ -e "$_d" ] && { echo "${_d##*/}"; return 0; }
    done
    return 1
}

aa_session_ready() {
    _aa_en=$(ask_appmgr_i32 ask_android_auto_play_enable_status || echo 0)
    _aa_tcp=0
    # shellcheck disable=SC2086
    grep -qiE '^[[:space:]]*[0-9]+:[[:space:]]+[0-9A-Fa-f]+:14A8[[:space:]]+[0-9A-Fa-f:]+[[:space:]]+01[[:space:]]' $TCP_PROC 2>/dev/null && _aa_tcp=1
    if [ "$_aa_en" = "1" ]; then
        _aa_ok=1
    elif [ -f "$AA_ACTIVE" ] && [ "$_aa_tcp" = "1" ]; then
        _aa_ok=1
    else
        _aa_ok=0
    fi
    # Zero-ioctl check for Wireless AA: require an established :5288 TCP socket (never issue wl/iw ioctls on wlan0)
    if [ "$_aa_ok" = "1" ] && [ -f "$AA_ACTIVE" ] && [ "$_aa_tcp" != "1" ]; then
        _aa_ok=0
    fi
    [ "$_aa_ok" = "1" ]
}

# Watches ~15s after auto-opening projection so that if a cold-boot session resets
# (e.g. UserProfileManager Split-View resize reconnect or early RTSP teardown) and
# drops the screen back to APP_HOME (11), we re-open once Session #2 stabilizes —
# while standing down immediately if the driver manually returns to Home while the
# session is still active, or switches to any other app.
stabilize_after_open() {
    _why_s=$1
    _tgt_s=$2
    _kind_s=$3
    _stab=0
    _reached=0
    _home_stuck=0
    while [ "$_stab" -lt "$STABILIZE_STEPS" ] && [ "$_step" -lt "$MAX_STEPS" ] && is_enabled; do
        sleep_poll
        _stab=$((_stab + 1))
        _step=$((_step + 1))
        _ign_s=$(ask_appmgr_i32 ask_ign_status || echo 1)
        if [ "$_ign_s" = "0" ]; then
            log_ap "[$_why_s] ign_status=0 during stabilization -> done"
            return 0
        fi
        _s_rdy=0
        if [ "$_kind_s" = "cp" ]; then
            cp_session_ready && _s_rdy=1
        else
            aa_session_ready && _s_rdy=1
        fi
        _dr=$(ask_appmgr_i32 ask_drawing_application int32:1 || ask_appmgr_i32 ask_appmanager_application int32:1 || echo "$_tgt_s")
        if [ "$_dr" = "$_tgt_s" ]; then
            _reached=1
            _home_stuck=0
            continue
        fi
        if [ "$_dr" = "11" ] || [ "$_dr" = "10" ]; then
            if [ "$_s_rdy" != "1" ]; then
                log_ap "[$_why_s] $_kind_s session reset during cold-boot stabilization -> waiting to re-open on Home"
                return 1
            fi
            if [ "$_reached" = "1" ]; then
                log_ap "[$_why_s] driver returned to Home while $_kind_s stayed active -> standing down"
                return 0
            fi
            _home_stuck=$((_home_stuck + 1))
            if [ "$_home_stuck" -ge 2 ]; then
                log_ap "[$_why_s] still on Home after $_kind_s transition request -> retrying"
                return 1
            fi
            continue
        fi
        log_ap "[$_why_s] driver switched to app $_dr -> standing down"
        return 0
    done
    return 0
}

# Polls up to ~120s after boot / ignition wake to auto-foreground projection once on APP_HOME (11).
# Note: ApplicationManager's com.lge.avn.appmanager.info.ask_drawing_application and
# ask_appmanager_application take mandatory in-arg `int32:1` (front display plane = 1).
auto_foreground_for_trip() {
    _why=$1
    _step=0
    _saw_home=0
    _attempts=0
    while [ "$_step" -lt "$MAX_STEPS" ] && is_enabled; do
        _step=$((_step + 1))
        if ! load_session_bus; then
            sleep_poll
            continue
        fi
        _ign=$(ask_appmgr_i32 ask_ign_status || echo 1)
        if [ "$_ign" = "0" ]; then
            log_ap "[$_why] ign_status=0 -> aborting trip auto-open"
            return 1
        fi
        _draw=$(ask_appmgr_i32 ask_drawing_application int32:1 || ask_appmgr_i32 ask_appmanager_application int32:1 || echo "")
        case "$_draw" in
            ""|0|10)
                # Still booting or on Safety Disclaimer (APP_STANDBY = 10) -> keep waiting
                sleep_poll
                continue
                ;;
            110|111)
                log_ap "[$_why] projection already in foreground (app $_draw)"
                _k="cp"; [ "$_draw" = "111" ] && _k="aa"
                if stabilize_after_open "$_why" "$_draw" "$_k"; then
                    return 0
                fi
                continue
                ;;
            11)
                _saw_home=1
                ;;
            *)
                if [ "$_saw_home" = "1" ] || [ "$_step" -ge 4 ]; then
                    log_ap "[$_why] driver is on app $_draw (!= 11 Home) -> standing down for this trip"
                    return 0
                fi
                sleep_poll
                continue
                ;;
        esac

        # Drawing app is APP_HOME (11): check CarPlay (110) then Android Auto (111)
        if cp_session_ready; then
            sleep_settle
            cp_session_ready || continue
            _draw2=$(ask_appmgr_i32 ask_drawing_application int32:1 || ask_appmgr_i32 ask_appmanager_application int32:1 || echo 11)
            if [ "$_draw2" = "110" ] || [ "$_draw2" = "111" ]; then
                log_ap "[$_why] projection already in foreground (app $_draw2)"
                return 0
            fi
            [ "$_draw2" = "11" ] || { log_ap "[$_why] left Home ($_draw2) before CarPlay switch -> skipped"; return 0; }
            _attempts=$((_attempts + 1))
            "$DBUS_SEND" --session --print-reply --reply-timeout=2500 \
                --dest=com.lge.hyundai.avn.appmanager /transition \
                com.lge.avn.appmanager.screentransition.request \
                int32:304 int32:110 int32:41 int32:1 int32:0 >/dev/null 2>&1 || true
            log_ap "[$_why] APP_HOME (11) -> auto-opened Apple CarPlay (app 110, reason 41, attempt $_attempts)"
            if [ "$_attempts" -ge "$MAX_ATTEMPTS" ] || stabilize_after_open "$_why" 110 cp; then
                return 0
            fi
            continue
        fi

        if aa_session_ready; then
            sleep_settle
            aa_session_ready || continue
            _draw2=$(ask_appmgr_i32 ask_drawing_application int32:1 || ask_appmgr_i32 ask_appmanager_application int32:1 || echo 11)
            if [ "$_draw2" = "110" ] || [ "$_draw2" = "111" ]; then
                log_ap "[$_why] projection already in foreground (app $_draw2)"
                return 0
            fi
            [ "$_draw2" = "11" ] || { log_ap "[$_why] left Home ($_draw2) before Android Auto switch -> skipped"; return 0; }
            _attempts=$((_attempts + 1))
            "$DBUS_SEND" --session --print-reply --reply-timeout=2500 \
                --dest=com.lge.hyundai.avn.appmanager /transition \
                com.lge.avn.appmanager.screentransition.request \
                int32:304 int32:111 int32:42 int32:1 int32:0 >/dev/null 2>&1 || true
            log_ap "[$_why] APP_HOME (11) -> auto-opened Android Auto (app 111, reason 42, attempt $_attempts)"
            if [ "$_attempts" -ge "$MAX_ATTEMPTS" ] || stabilize_after_open "$_why" 111 aa; then
                return 0
            fi
            continue
        fi

        sleep_poll
    done
    log_ap "[$_why] no projection connected within window -> stayed on Home"
    return 0
}

start_watcher() {
    is_enabled || { stop_watcher; return 0; }
    is_running && return 0
    if command -v setsid >/dev/null 2>&1; then
        setsid /bin/sh "$0" watch </dev/null >/dev/null 2>&1 &
    else
        nohup /bin/sh "$0" watch </dev/null >/dev/null 2>&1 &
    fi
}

stop_watcher() {
    if [ -f "$PGF" ]; then
        _p=$(tr -d '\r\n ' < "$PGF" 2>/dev/null || echo "")
        [ -n "$_p" ] && is_running && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
        rm -f "$PGF" 2>/dev/null || true
    fi
}

case "${1:-state}" in
    on|enable)
        mkdir -p "$BASE" 2>/dev/null || true
        printf '1\n' > "$FLAG"
        chmod 644 "$FLAG" 2>/dev/null || true
        smack_open "$FLAG"
        sync 2>/dev/null || true
        start_watcher
        echo "on"
        ;;
    off|disable)
        rm -f "$FLAG" 2>/dev/null || true
        sync 2>/dev/null || true
        stop_watcher
        echo "off"
        ;;
    json)
        _en=false; is_enabled && _en=true
        _wr=false; is_running && _wr=true
        printf '{"enabled":%s,"watcher":%s}\n' "$_en" "$_wr"
        ;;
    state)
        is_enabled && echo "on" || echo "off"
        ;;
    watcher_state)
        is_running && echo "running" || echo "stopped"
        ;;
    restart)
        stop_watcher
        is_enabled && start_watcher
        ;;
    stop)
        stop_watcher
        ;;
    trip_once)
        is_enabled || exit 0
        auto_foreground_for_trip "${2:-test}"
        ;;
    watch)
        is_enabled || exit 0
        is_running && exit 0
        [ "${IONIQAPP_MOCK:-0}" = "1" ] && exit 0
        echo $$ > "$PGF"
        smack_open "$PGF"
        trap 'rm -f "$PGF"; exit 0' TERM INT
        log_ap "==== auto-projection watcher started (pid=$$) ===="

        _last_ign=-1
        _trip_done=0
        while is_enabled; do
            if load_session_bus; then
                _cur_ign=$(ask_appmgr_i32 ask_ign_status || echo "")
                case "$_cur_ign" in
                    1)
                        if [ "$_last_ign" != "1" ]; then
                            _why="ign_wake"
                            [ "$_last_ign" = "-1" ] && _why="boot"
                            _last_ign=1
                            _trip_done=0
                            auto_foreground_for_trip "$_why" || true
                            _trip_done=1
                        fi
                        ;;
                    0)
                        if [ "$_last_ign" != "0" ]; then
                            _last_ign=0
                            _trip_done=0
                            log_ap "ign_status=0 -> armed for next ignition wake"
                        fi
                        ;;
                esac
            fi
            sleep 3
        done
        rm -f "$PGF" 2>/dev/null || true
        log_ap "watcher stopped"
        ;;
    *)
        echo "Usage: $0 {on|off|state|watcher_state|watch|trip_once|restart|stop}" >&2
        exit 2
        ;;
esac
