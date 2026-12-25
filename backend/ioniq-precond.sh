#!/bin/sh
# ioniq-precond.sh - On-demand manual battery pre-conditioning for Gen5W_L (E-GMP).
# Emulates stock navigation-to-charger CAN frames via micom UART (/dev/ttyS1):
#   0x4ED (9 km, 18 min to charger), 10ms, 0x0C7=(2,3), 130ms, 0x0C7=(7,7), refresh 0x4ED every 2s.
# Auto-cancels after 30 minutes (car limit).
# Usage: ioniq-precond.sh {start|stop|toggle [bar|star|ui]|state|elapsed|session}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
BIN="$BASE/bin"
LOGDIR="$BASE/logs"
RUNDIR=/run/ioniqapp
mkdir -p "$LOGDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; RUNDIR=/tmp; }

TTY=${IONIQAPP_TTY:-/dev/ttyS1}
LOG="$LOGDIR/precond.log"
PIDF="$RUNDIR/precond.pid"
TSF="$RUNDIR/precond.ts"
PRECOND_OWN="/run/om_precond_own"
SETTINGS_FILE="$BASE/settings.conf"
. "${0%/*}/ioniq-lang.sh"
. "${0%/*}/ioniq-vehicle.sh"
MAX_S=1800

# Micommanager UART wire frames: AA 04 00 0B <id_hi> <id_lo> 08 <d0..d7> <xor> (pure POSIX octal)
META_ON='\252\004\000\013\004\355\010\377\000\000\000\000\011\220\000\042'
META_OFF='\252\004\000\013\004\355\010\377\000\000\000\000\377\377\037\244'
EVT_START='\252\004\000\013\000\307\010\377\000\000\100\003\000\000\000\326'
EVT_INVALID='\252\004\000\013\000\307\010\377\000\000\340\007\000\000\000\162'
EVT_CANCEL='\252\004\000\013\000\307\010\377\000\000\000\000\000\000\000\225'

log_pc() {
    printf '[%s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    chsmack -a '_' "$LOG" 2>/dev/null || true
}

touch_own() {
    : > "$PRECOND_OWN" 2>/dev/null || true
    chmod 644 "$PRECOND_OWN" 2>/dev/null || true
    chsmack -a '*' "$PRECOND_OWN" 2>/dev/null || true
}

# Require positive EV identification (VEHICLE_TYPE="ev" or explicit VEHICLE_SETTING="ev"),
# never transmitting 0x4ED/0x0C7 on unknown (auto:unknown) or non-EV vehicles.
is_positive_ev() {
    detect_vehicle
    case "$VEHICLE_SETTING:$VEHICLE_TYPE" in
        ev:*|auto:ev) return 0 ;;
        *) return 1 ;;
    esac
}

mark_can() {
    [ -x "$BIN/ioniq-canlog.sh" ] && /bin/sh "$BIN/ioniq-canlog.sh" mark "$*" >/dev/null 2>&1 || true
}

popup() {
    [ -x "$BIN/ioniq-popup.sh" ] && /bin/sh "$BIN/ioniq-popup.sh" "$1" "$2" "${3:-7000}" >/dev/null 2>&1 || true
}

carplay_notice() {
    [ -p /run/iap2bt/vs.notice ] || return 0
    ( exec 3<>/run/iap2bt/vs.notice && printf '%s\n' "$1" >&3 ) 2>/dev/null || true
}

send_frame() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ] || [ ! -c "$TTY" ]; then
        return 0
    fi
    printf "$1" > "$TTY" 2>/dev/null || { log_pc "ERROR: write to $TTY failed"; return 1; }
}

is_running() {
    [ -f "$PIDF" ] || return 1
    _p=$(cat "$PIDF" 2>/dev/null || echo "")
    [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null && grep -q 'ioniq-precond' "/proc/$_p/cmdline" 2>/dev/null
}

elapsed_sec() {
    is_running || { echo 0; return; }
    _t0=$(cat "$TSF" 2>/dev/null || echo 0)
    case "$_t0" in ''|*[!0-9]*) echo 0; return ;; esac
    _now=$(date +%s 2>/dev/null || echo 0)
    _d=$((_now - _t0))
    [ "$_d" -lt 0 ] && _d=0
    [ "$_d" -gt "$MAX_S" ] && _d=$MAX_S
    echo "$_d"
}

send_cancel() {
    send_frame "$META_OFF" || true
    send_frame "$EVT_CANCEL" || true
    sleep 0.13 2>/dev/null || sleep 1
    send_frame "$EVT_INVALID" || true
    mark_can "precond STOP: TX 0x4ED invalid, 0x0C7 (0,0) then (7,7)"
}

on_term() {
    trap '' TERM INT
    rm -f "$PRECOND_OWN" "$PIDF" "$TSF" 2>/dev/null || true
    send_cancel
    log_pc "STOP sent (signal)"
    exit 0
}

run_session() {
    if ! is_positive_ev; then
        refuse_non_ev >/dev/null
        rm -f "$PRECOND_OWN" "$PIDF" "$TSF" 2>/dev/null || true
        exit 0
    fi
    trap 'on_term' TERM INT
    touch_own
    send_frame "$META_ON" || { rm -f "$PRECOND_OWN" "$PIDF" "$TSF" 2>/dev/null || true; exit 1; }
    sleep 0.01 2>/dev/null || true
    send_frame "$EVT_START" || true
    sleep 0.13 2>/dev/null || sleep 1
    send_frame "$EVT_INVALID" || true
    if [ "${IONIQAPP_MOCK:-0}" = "1" ] || [ ! -c "$TTY" ]; then
        log_pc "START (simulated: no $TTY or mock mode) - refreshing every 2s up to 30 min"
    else
        log_pc "START sent to $TTY (0x4ED 9km/18min, 0x0C7 (2,3)->(7,7)); refreshing 0x4ED every 2s"
    fi
    mark_can "precond START: TX 0x4ED 9km/18min, 0x0C7 (2,3) then (7,7)"
    i=0
    while [ "$i" -lt 900 ]; do
        sleep 2
        i=$((i + 1))
        touch_own
        send_frame "$META_ON" || true
    done
    log_pc "30 min limit reached - auto-cancelling"
    rm -f "$PRECOND_OWN" "$PIDF" "$TSF" 2>/dev/null || true
    send_cancel
}

do_start() {
    if is_running; then
        echo "already_on"
        return 0
    fi
    : > "$LOG"
    chsmack -a '_' "$LOG" 2>/dev/null || true
    date +%s > "$TSF" 2>/dev/null || true
    chsmack -a '_' "$TSF" 2>/dev/null || true
    if command -v setsid >/dev/null 2>&1; then
        setsid /bin/sh "$0" session </dev/null >/dev/null 2>&1 &
    else
        nohup /bin/sh "$0" session </dev/null >/dev/null 2>&1 &
    fi
    echo $! > "$PIDF"
    chsmack -a '_' "$PIDF" 2>/dev/null || true
    echo "started"
}

do_stop() {
    _was_running=0
    if is_running; then
        _was_running=1
        _p=$(cat "$PIDF" 2>/dev/null || echo "")
        if [ -n "$_p" ]; then
            kill -TERM "-$_p" 2>/dev/null || kill -TERM "$_p" 2>/dev/null || true
            _w=0
            while [ "$_w" -lt 10 ]; do
                kill -0 "$_p" 2>/dev/null || break
                sleep 0.1 2>/dev/null || sleep 1
                _w=$((_w + 1))
            done
        fi
    fi
    if [ -f "$PRECOND_OWN" ]; then
        rm -f "$PRECOND_OWN" "$PIDF" "$TSF" 2>/dev/null || true
        if is_positive_ev; then
            send_cancel
            log_pc "STOP sent (0x4ED invalid, 0x0C7 (0,0)->(7,7))"
        fi
    else
        rm -f "$PRECOND_OWN" "$PIDF" "$TSF" 2>/dev/null || true
        if [ "$_was_running" = "0" ]; then
            log_pc "STOP: not running (no CAN TX)"
        fi
    fi
    echo "stopped"
}

# These CAN frames are for positively identified electric cars only
refuse_non_ev() {
    log_pc "refused: vehicle not positively identified as EV (setting=${VEHICLE_SETTING:-?} type=${VEHICLE_TYPE:-?})"
    echo "unavailable"
}

case "${1:-state}" in
    start)
        if is_positive_ev; then do_start; else refuse_non_ev; exit 0; fi
        ;;
    stop)
        do_stop
        ;;
    toggle)
        src=${2:-bar}
        if is_running; then
            do_stop >/dev/null
            log_pc "toggled OFF from $src"
            [ "$src" = "star" ] && sleep 1.5 2>/dev/null || true
            popup "$(msg precond_stopped_title)" "$(msg precond_stopped_body)" 5000
            carplay_notice "bolt.car|$(msg precond_stopped_title)|$(msg precond_stopped)"
            echo "stopped"
        elif ! is_positive_ev; then
            refuse_non_ev
            exit 0
        else
            do_start >/dev/null
            log_pc "toggled ON from $src"
            [ "$src" = "star" ] && sleep 1.5 2>/dev/null || true
            popup "$(msg precond_requested_title)" "$(msg precond_requested_body)" 8000
            carplay_notice "bolt.car|$(msg precond_requested_title)|$(msg precond_requested_eta)"
            echo "started"
        fi
        ;;
    session)
        run_session
        ;;
    state)
        is_running && echo "on" || echo "off"
        ;;
    elapsed)
        elapsed_sec
        ;;
    *)
        echo "Usage: $0 {start|stop|toggle [bar|star|ui]|state|elapsed}" >&2
        exit 2
        ;;
esac
