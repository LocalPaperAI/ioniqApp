#!/bin/sh
# ioniq-camnav.sh - Keep stock AppNavi alive during CarPlay / Android Auto so the instrument
# cluster keeps showing speed camera (POI) warnings from the stock map data.
#
# Why: the cluster camera icon and distance beep come from AppNavi's map database. When wireless
# projection (addioCable) takes over and the user navigates with Apple Maps / Google Maps, some
# units suspend or kill AppNavi and the camera alerts disappear. This watcher notices AppNavi
# going away while projection is active and relaunches it in the BACKGROUND via the same
# applauncher D-Bus call ioniq-fastboot.sh uses (never steals the screen).
#
# Enable: marker file /rw_data/ioniqapp/cam_nav (toggled from IONIQ Control -> Vehicle & Controls).
# Usage: ioniq-camnav.sh {watch|ensure|state}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
mkdir -p "$RUNDIR" 2>/dev/null || RUNDIR=/tmp

FLAG="$BASE/cam_nav"
PGF="$RUNDIR/camnav.pgid"
LOGDIR="$BASE/logs"
mkdir -p "$LOGDIR" 2>/dev/null || LOGDIR=/tmp
LOG="$LOGDIR/camnav.log"

NAVI_BINS=${IONIQAPP_NAVI_SLOTS:-"/navi/Bin/AppNavi /navi2/Bin/AppNavi"}

smack_open() {
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$@" 2>/dev/null || true
}
smack_open "$RUNDIR"

log_cn() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    smack_open "$LOG"
}

camnav_enabled() {
    [ -f "$FLAG" ]
}

is_running() {
    [ -f "$PGF" ] || return 1
    _p=$(cat "$PGF" 2>/dev/null || echo "")
    case "$_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/cmdline" ]; then
        tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null | grep -q 'ioniq-camnav' || return 1
    fi
    return 0
}

# Session D-Bus of the HMI (same resolution order as ioniq-sli.sh / ioniq-popup.sh)
load_session_bus() {
    DBUS_SESSION_BUS_ADDRESS=""
    if [ -f /tmp/session_appmgr.env ]; then
        . /tmp/session_appmgr.env 2>/dev/null || true
    fi
    if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -f /tmp/session_appmgr ]; then
        DBUS_SESSION_BUS_ADDRESS=$(head -n 1 /tmp/session_appmgr 2>/dev/null | tr -d '\r\n')
    fi
    if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
        for _sp in $(pidof ApplicationManager AppHomeScreen 2>/dev/null || true); do
            [ -r "/proc/$_sp/environ" ] || continue
            DBUS_SESSION_BUS_ADDRESS=$(tr '\0' '\n' < "/proc/$_sp/environ" 2>/dev/null | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p' | head -n 1)
            [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] && break
        done
    fi
    [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || return 1
    export DBUS_SESSION_BUS_ADDRESS
    return 0
}

# Projection (CarPlay 110 / Android Auto 111) on the front screen?
projection_is_front() {
    command -v dbus-send >/dev/null 2>&1 || return 1
    load_session_bus || return 1
    _fr=$(dbus-send --session --print-reply --reply-timeout=1000 \
        --dest=com.lge.hyundai.avn.appmanager /Information \
        com.lge.avn.appmanager.info.ask_drawing_application int32:1 2>/dev/null | tail -n 1)
    case "$_fr" in
        *"int32 110"|*"int32 111") return 0 ;;
    esac
    return 1
}

# First existing AppNavi binary (fastboot keeps the slot on /run when held; prefer the live path)
find_navi_bin() {
    for _nb in $NAVI_BINS; do
        [ -f "$_nb" ] || continue
        printf '%s\n' "$_nb"
        return 0
    done
    # fastboot holds a RAM bind over the slot; ask it where the real binary is
    _held=""
    for _hf in /run/om_navi.bin /run/ioniqapp/navi.bin; do
        [ -r "$_hf" ] && { _held=$(head -n 1 "$_hf" 2>/dev/null | tr -d '\r\n'); break; }
    done
    [ -n "$_held" ] && [ -f "$_held" ] && { printf '%s\n' "$_held"; return 0; }
    return 1
}

# Background launch, same call as ioniq-fastboot.sh release_navi_and_launch()
launch_navi_bg() {
    command -v dbus-send >/dev/null 2>&1 || return 1
    load_session_bus || return 1
    _nb=$(find_navi_bin) || return 1
    _r=$(dbus-send --session --print-reply --reply-timeout=2500 \
        --dest=com.lge.avn.applauncher /Request \
        com.lge.avn.applauncher.request.launch int32:30 string:AppNavi "string:$_nb" 2>&1 | tail -n 1)
    _try=0
    while [ "$_try" -lt 6 ]; do
        _try=$((_try + 1))
        pidof AppNavi >/dev/null 2>&1 && { log_cn "AppNavi relaunched in background (pid $(pidof AppNavi), try $_try)"; return 0; }
        sleep 1
    done
    log_cn "WARN: AppNavi did not start after 6 tries ($_r)"
    return 1
}

ensure() {
    camnav_enabled || return 0
    [ "${IONIQAPP_MOCK:-0}" = "1" ] && { echo "ok:mock"; return 0; }
    pidof AppNavi >/dev/null 2>&1 && { echo "running"; return 0; }
    if projection_is_front; then
        launch_navi_bg && { echo "launched"; return 0; }
        echo "err:launch_failed"
        return 1
    fi
    echo "idle"
    return 0
}

watch() {
    is_running && exit 0
    echo $$ > "$PGF"
    smack_open "$PGF"
    _sp=""
    trap 'trap "" TERM INT; [ -n "${_sp:-}" ] && kill "$_sp" 2>/dev/null || true; [ "$(cat "$PGF" 2>/dev/null || true)" = "$$" ] && rm -f "$PGF" 2>/dev/null || true; exit 0' TERM INT
    log_cn "camera-alert watcher started (AppNavi kept alive during CarPlay/AA)"
    while camnav_enabled; do
        if [ "${IONIQAPP_MOCK:-0}" != "1" ] && ! pidof AppNavi >/dev/null 2>&1; then
            if projection_is_front; then
                launch_navi_bg || true
                sleep 5 & _sp=$!; wait "$_sp" 2>/dev/null || true; _sp=""
                continue
            fi
        fi
        sleep 10 & _sp=$!
        wait "$_sp" 2>/dev/null || true
        _sp=""
    done
    [ "$(cat "$PGF" 2>/dev/null || true)" = "$$" ] && rm -f "$PGF" 2>/dev/null || true
    log_cn "camera-alert watcher ended (cam_nav marker gone)"
}

case "${1:-state}" in
    watch)  watch ;;
    ensure) ensure ;;
    state)  camnav_enabled && echo "on" || echo "off" ;;
    *)      echo "Usage: $0 {watch|ensure|state}" >&2; exit 2 ;;
esac
