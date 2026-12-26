#!/bin/sh
# ioniq-fastboot.sh - Safe non-destructive Fast Boot ("Navigation later" + "Home screen first")
# and zero-CPU boot progress feeder (/tmp/om_bootstat) for IONIQ Tools on Gen5W_L.
#
# Never remounts / read-write or modifies firmware files on disk:
#   - Supports both Gen5W_L A/B navigation partitions (/navi and /navi2) via /update/activeNaviPath.
#   - Uses temporary RAM bind-mounts over /navi*/Bin/AppNavi.sign and /navi*/Bin/AppNavi during the
#     first ~25 s of cold boot so AppLauncher does not block preloadcomplete on the 144 MB AppNavi
#     signature check + startup (~10-15 s faster Home screen).
#   - Temporarily boosts AppHomeScreen (-10) and mildly lowers non-audio background apps (+5)
#     until Home finishes its initial 3 paints, immediately restores background app priorities to 0
#     so ApplicationManager's 10 s watchdog never starves or restarts them, then unmounts the
#     temporary binds and launches AppNavi in the background.
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=/run/ioniqapp
LOGDIR="$BASE/logs"
mkdir -p "$RUNDIR" "$LOGDIR" 2>/dev/null || { RUNDIR=/tmp; LOGDIR=/tmp; }

FLAG="$BASE/fast_boot"
ETA_FILE="$BASE/.fc_eta"
LOG="$LOGDIR/fast-boot.log"
ACTIVE_NAVI_FILE=${IONIQAPP_ACTIVE_NAVI_FILE:-/update/activeNaviPath}
NAVI_SLOTS=${IONIQAPP_NAVI_SLOTS:-"/navi/Bin/AppNavi /navi2/Bin/AppNavi"}
EMPTY="$RUNDIR/navlate_empty"
EMPTYX="$RUNDIR/navlate_emptyx"
HELD=/run/om_navlate.held
HOMEUP="$RUNDIR/homeup"
ALT_HOMEUP=/run/om_homeup
MON="$RUNDIR/fastboot.mon"
PIDF="$RUNDIR/fastboot.pid"
STAT_PIDF="$RUNDIR/bootstat.pid"

HOME_APP=AppHomeScreen
HOMEPRIO=-5
LOWPRIO=3
TRANS="ApplicationManager weston AppStandbyClock"
LATER="AppSetup:60 TmsGuiApp:200 TmsFgApp:212 AppVH:40 TmsVcrmApp:209 BluetoothHMI:121"

up() { [ -r /proc/uptime ] && read _u _ < /proc/uptime 2>/dev/null && echo "$_u" || echo 0; }
upn() { _u=$(up); echo "${_u%.*}"; }

log_fb() {
    printf '[%s up %s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$(up)" "$*" >> "$LOG" 2>/dev/null || true
    chsmack -a '_' "$LOG" 2>/dev/null || true
}

is_bound() {
    grep -qF " $1 " /proc/mounts 2>/dev/null
}

configured_navi_bin() {
    _cand=""
    if [ -r "$ACTIVE_NAVI_FILE" ]; then
        _raw=$(sed -n '1p' "$ACTIVE_NAVI_FILE" 2>/dev/null | tr -d '\r\n ')
        case "$_raw" in
            */AppNavi) _cand="$_raw" ;;
            /navi/Bin|/navi2/Bin) _cand="$_raw/AppNavi" ;;
        esac
    fi
    printf '%s\n' "$_cand"
}

active_navi_bin() {
    _cfg=$(configured_navi_bin)
    if [ -n "$_cfg" ] && [ -f "$_cfg" ]; then
        printf '%s\n' "$_cfg"
        return 0
    fi
    if [ -n "$_cfg" ]; then
        # Configured OTA slot (/navi2/Bin/AppNavi or /navi/Bin/AppNavi) may not be mounted yet at t=2..5 s
        printf '%s\n' "$_cfg"
        return 0
    fi
    for _nb in $NAVI_SLOTS; do
        if [ -f "$_nb" ]; then
            printf '%s\n' "$_nb"
            return 0
        fi
    done
    set -- $NAVI_SLOTS
    printf '%s\n' "${1:-/navi/Bin/AppNavi}"
}

any_navi_bound() {
    _act=$(active_navi_bin)
    for _nb in $_act $NAVI_SLOTS; do
        [ -n "$_nb" ] || continue
        if is_bound "${_nb}.sign" || is_bound "$_nb"; then
            return 0
        fi
    done
    return 1
}

active_sign_bound() {
    _act=$(active_navi_bin)
    [ -n "$_act" ] && is_bound "${_act}.sign"
}

navi_pid() {
    pidof AppNavi 2>/dev/null || true
}

session_bus() {
    [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] && return 0
    [ -s /tmp/session_appmgr.env ] || return 1
    . /tmp/session_appmgr.env 2>/dev/null || return 1
    export DBUS_SESSION_BUS_ADDRESS
    [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ]
}

launcher_call() {
    dbus-send --session --print-reply --reply-timeout=2500 --dest=com.lge.avn.applauncher "$@" 2>&1 | tail -n 1
}

setprio() {
    _sp_pid=$1; _sp_from=$2; _sp_to=$3; _ids=""
    for _t in /proc/"$_sp_pid"/task/*; do
        [ -r "$_t/stat" ] || continue
        read _l < "$_t/stat" 2>/dev/null || continue
        _l=${_l##*) }
        set -- $_l
        [ "${17:-}" = "$_sp_from" ] && _ids="$_ids ${_t##*/}"
    done
    [ -n "$_ids" ] && renice "$_sp_to" -p $_ids >/dev/null 2>&1 || true
}

restore_later_prios() {
    for _a in $LATER; do
        for _p in $(pidof "${_a%%:*}" 2>/dev/null); do
            setprio "$_p" "$LOWPRIO" 0
            setprio "$_p" 5 0
            setprio "$_p" 18 0
        done
    done
}

restore_all_prios() {
    _names="$HOME_APP $TRANS"
    for _a in $LATER; do _names="$_names ${_a%%:*}"; done
    for _c in $_names; do
        for _p in $(pidof "$_c" 2>/dev/null); do
            setprio "$_p" "$HOMEPRIO" 0
            setprio "$_p" -10 0
            setprio "$_p" "$LOWPRIO" 0
            setprio "$_p" 5 0
            setprio "$_p" 18 0
        done
    done
}

hide_navi() {
    : > "$EMPTY" 2>/dev/null || return 1
    chmod 644 "$EMPTY" 2>/dev/null || true
    chsmack -a '_' "$EMPTY" 2>/dev/null || true
    : > "$EMPTYX" 2>/dev/null || true
    chmod 755 "$EMPTYX" 2>/dev/null || true
    chsmack -a '_' "$EMPTYX" 2>/dev/null || true

    _act=$(active_navi_bin)
    for _nb in $_act $NAVI_SLOTS; do
        [ -n "$_nb" ] || continue
        _sg="${_nb}.sign"
        if ! is_bound "$_sg" && [ -f "$_sg" ]; then
            mount --bind "$EMPTY" "$_sg" 2>> "$LOG" || true
        fi
        if ! is_bound "$_nb" && [ -f "$_nb" ]; then
            mount --bind "$EMPTYX" "$_nb" 2>> "$LOG" || true
        fi
    done

    if active_sign_bound; then
        : > "$HELD" 2>/dev/null || true
        chmod 644 "$HELD" 2>/dev/null || true
        chsmack -a '*' "$HELD" 2>/dev/null || true
        return 0
    fi
    return 1
}

unmount_navi_binds() {
    _act=$(active_navi_bin)
    for _nb in $_act $NAVI_SLOTS; do
        [ -n "$_nb" ] || continue
        _n=0
        while is_bound "$_nb" && [ "$_n" -lt 5 ]; do
            umount "$_nb" 2>> "$LOG" || umount -l "$_nb" 2>> "$LOG" || break
            _n=$((_n + 1))
        done
        _sg="${_nb}.sign"
        _n=0
        while is_bound "$_sg" && [ "$_n" -lt 5 ]; do
            umount "$_sg" 2>> "$LOG" || umount -l "$_sg" 2>> "$LOG" || break
            _n=$((_n + 1))
        done
    done
    rm -f "$HELD" 2>/dev/null || true
}

# True while AppProjection is inside its critical 13 s AppLauncher startup window
# (appLoadTimeoutSlot = 10.0 s) or an active Wireless Android Auto handover is in flight,
# so launching the 144 MB AppNavi binary never starves AppProjection past SIGTERM.
proj_starting_window() {
    [ -f /run/iap2bt/aa.handover ] && return 0
    _pp=$(pidof AppProjection 2>/dev/null || echo "")
    [ -n "$_pp" ] || return 1
    _sfiles=""
    for _one in $_pp; do
        [ -r "/proc/$_one/stat" ] && _sfiles="$_sfiles /proc/$_one/stat"
    done
    [ -n "$_sfiles" ] || return 1
    awk '
        NR == FNR { up = $1 * 100; next }
        {
            i = index($0, ") ")
            if (i > 0) {
                n = split(substr($0, i + 2), a, " ")
                if (n >= 20 && (up - a[20]) < 1300) found = 1
            }
        }
        END { exit(found ? 0 : 1) }
    ' /proc/uptime $_sfiles 2>/dev/null
}

release_navi_and_launch() {
    restore_all_prios
    unmount_navi_binds
    if any_navi_bound; then
        log_fb "WARN: bind over AppNavi still present after unmount attempt"
        return 1
    fi
    _np=$(navi_pid)
    if [ -n "$_np" ]; then
        log_fb "AppNavi already running (pid $_np)"
        return 0
    fi
    _nbin=$(active_navi_bin)
    if [ ! -f "$_nbin" ]; then
        for _cand in $NAVI_SLOTS; do
            if [ -f "$_cand" ]; then
                _nbin="$_cand"
                break
            fi
        done
    fi
    [ -f "$_nbin" ] || return 0
    _pw=0
    while [ "$_pw" -lt 24 ] && proj_starting_window; do
        [ "$_pw" = "0" ] && log_fb "AppProjection is inside 13s startup/handover window -> deferring AppNavi launch"
        sleep 0.5 2>/dev/null || sleep 1
        _pw=$((_pw + 1))
    done
    _try=0
    while [ "$_try" -lt 6 ]; do
        _try=$((_try + 1))
        if session_bus; then
            _r=$(launcher_call /Request com.lge.avn.applauncher.request.launch int32:30 string:AppNavi "string:$_nbin")
        else
            _r="no session bus"
        fi
        _i=0
        while [ "$_i" -lt 25 ] && [ -z "$(navi_pid)" ]; do
            sleep 0.2 2>/dev/null || sleep 1
            _i=$((_i + 1))
        done
        _np=$(navi_pid)
        if [ -n "$_np" ]; then
            log_fb "AppNavi ($_nbin) launched in background (pid $_np, try $_try)"
            return 0
        fi
        log_fb "AppNavi ($_nbin) launch try $_try pending ($_r)"
        sleep 3
    done
    log_fb "WARN: AppNavi ($_nbin) did not start after 6 tries"
    return 1
}

home_painted_3() {
    grep -q '^3 ' "$HOMEUP" 2>/dev/null || grep -q '^3 ' "$ALT_HOMEUP" 2>/dev/null
}

front_app_drawn() {
    [ -f "$MON" ] || return 1
    _w=""
    while IFS= read -r _l; do
        case "$_l" in
            *member=front_drawing_application*) _w=1 ;;
            *int32*)
                if [ -n "$_w" ]; then
                    case "$_l" in
                        *"int32 10"*) ;;
                        *) return 0 ;;
                    esac
                fi
                _w=""
                ;;
            *) _w="" ;;
        esac
    done < "$MON" 2>/dev/null
    return 1
}

run_bootstat_loop() {
    _u0=$(upn)
    case "$_u0" in ''|*[!0-9]*) _u0=0 ;; esac
    [ "$_u0" -lt 120 ] || exit 0
    echo $$ > "$STAT_PIDF" 2>/dev/null || true
    _eta=$(cat "$ETA_FILE" 2>/dev/null || echo "")
    case "$_eta" in ''|*[!0-9]*) _eta=36 ;; esac
    [ "$_eta" -lt 18 ] && _eta=18
    [ "$_eta" -gt 90 ] && _eta=90

    _c=0
    while [ "$_c" -lt 95 ]; do
        _now=$(upn)
        case "$_now" in ''|*[!0-9]*) _now=0 ;; esac
        _s=""
        if session_bus; then
            _names=$(dbus-send --session --print-reply --reply-timeout=1200 --dest=org.freedesktop.DBus / org.freedesktop.DBus.ListNames 2>/dev/null || echo "")
            for _k in home:avn.appfunc.AppHomeScreen media:avn.mediaplayer radio:avn.AppEURadio bt:avn.BluetoothHMI setup:avn.appfunc.AppSetup; do
                case "$_names" in
                    *"\"com.lge.hkmc.${_k#*:}\""*) _s="$_s ${_k%%:*}" ;;
                esac
            done
        fi
        [ -f "$HELD" ] && _s="$_s nonav"
        _pc=$(( _now * 100 / _eta ))
        [ "$_pc" -gt 95 ] && _pc=95
        [ "$_pc" -lt 5 ] && _pc=5
        printf 'pct=%d up=%s \n' "$_pc" "$_s" > /tmp/.om_bootstat.new 2>/dev/null && \
            chmod 644 /tmp/.om_bootstat.new 2>/dev/null && \
            { chsmack -a '*' /tmp/.om_bootstat.new 2>/dev/null || chsmack -a '_' /tmp/.om_bootstat.new 2>/dev/null || true; } && \
            mv -f /tmp/.om_bootstat.new /tmp/om_bootstat 2>/dev/null || true

        if home_painted_3 && [ "$_now" -ge 15 ]; then
            if [ "$_now" -ge 18 ] && [ "$_now" -le 85 ]; then
                printf '%d\n' "$_now" > "$ETA_FILE" 2>/dev/null || true
                chsmack -a '_' "$ETA_FILE" 2>/dev/null || true
            fi
            # Keep feeding for a few more seconds until transition completes
            _tail=0
            while [ "$_tail" -lt 8 ]; do
                sleep 1
                _tail=$((_tail + 1))
                _s2="$_s"
                [ ! -f "$HELD" ] && _s2=$(printf '%s' "$_s" | sed 's/ nonav//g')
                printf 'pct=95 up=%s \n' "$_s2" > /tmp/.om_bootstat.new 2>/dev/null && \
                    chmod 644 /tmp/.om_bootstat.new 2>/dev/null && \
                    { chsmack -a '*' /tmp/.om_bootstat.new 2>/dev/null || true; } && \
                    mv -f /tmp/.om_bootstat.new /tmp/om_bootstat 2>/dev/null || true
            done
            break
        fi
        sleep 1
        _c=$((_c + 1))
    done
    rm -f "$STAT_PIDF" 2>/dev/null || true
}

run_late() {
    echo $$ > "$PIDF" 2>/dev/null || true
    _mon=""
    trap '[ -n "$_mon" ] && kill "$_mon" 2>/dev/null || true; rm -f "$MON" "$PIDF" 2>/dev/null || true; restore_all_prios; unmount_navi_binds' EXIT TERM INT

    # 1. If active /navi or /navi2 partition was not mounted yet when boot ran, bind-hide as soon as it appears
    _n=0
    while ! active_sign_bound; do
        if [ -n "$(navi_pid)" ]; then
            log_fb "AppLauncher started AppNavi before bind - normal boot"
            exit 0
        fi
        if hide_navi; then
            log_fb "AppNavi signature hidden (active=$(active_navi_bin))"
            break
        fi
        _n=$((_n + 1))
        if [ "$_n" -gt 400 ]; then
            log_fb "No $(active_navi_bin).sign within 20 s - leaving stock boot"
            exit 0
        fi
        sleep 0.05 2>/dev/null || sleep 1
    done

    # 2. Priority boost for AppHomeScreen & background deferral while waiting for session bus + 3rd paint
    renice -15 -p $$ >/dev/null 2>&1 || true
    : > "$MON" 2>/dev/null || true
    _boosted_home=0
    _boosted_trans=0
    _restored_later=0
    _told_navi=0
    _pre_at=""
    _cap=35

    while :; do
        _now=$(upn)
        case "$_now" in ''|*[!0-9]*) _now=0 ;; esac

        if [ "$_boosted_home" = "0" ]; then
            _hp=$(pidof "$HOME_APP" 2>/dev/null || echo "")
            if [ -n "$_hp" ] && any_navi_bound; then
                for _p in $_hp; do setprio "$_p" 0 "$HOMEPRIO"; done
                _boosted_home=1
                log_fb "boosted $HOME_APP (pid $_hp) to $HOMEPRIO"
            fi
        fi

        if [ "$_told_navi" = "0" ] && [ "$_now" -lt 22 ]; then
            for _entry in $LATER; do
                _cname=${_entry%%:*}
                for _lp in $(pidof "$_cname" 2>/dev/null); do
                    setprio "$_lp" 0 "$LOWPRIO"
                done
            done
        elif [ "$_restored_later" = "0" ]; then
            restore_later_prios
            _restored_later=1
        fi

        if [ -z "$_mon" ] && session_bus; then
            dbus-monitor --session \
                "type='signal',interface='com.lge.avn.applauncher.inform',member='preloadcomplete'" \
                "type='signal',interface='com.lge.avn.appmanager.info',member='front_drawing_application'" \
                > "$MON" 2>&1 &
            _mon=$!
        fi

        if [ "$_told_navi" = "0" ]; then
            if [ -n "$(navi_pid)" ]; then
                log_fb "AppNavi already running - releasing fast-boot hold"
                break
            fi
            if home_painted_3 || [ "$_now" -ge "$_cap" ]; then
                restore_later_prios
                _restored_later=1
                if session_bus; then
                    # Only AppNavi is announced: it is the app Fast Boot hides, so AppLauncher would
                    # otherwise wait for it. The $LATER apps are running and send their own
                    # "launched"; announcing them here as well made AppManager SIGTERM and relaunch
                    # exactly those apps (and AppProjection) every ~10 s for minutes on a Gen5W_L
                    # 260128 EV6 (AppNavi itself was never killed), until it gave up on
                    # AppProjection - no CarPlay/Android Auto that boot.
                    _lr=$(launcher_call /Inform com.lge.avn.applauncher.inform.launched int32:30 string:AppNavi)
                    log_fb "Home ready (up=${_now}s) -> restored background priorities & signaled AppNavi launched ($_lr)"
                else
                    log_fb "Home ready (up=${_now}s) -> restored background priorities (session bus not ready)"
                fi
                _told_navi=1
            fi
        fi

        if [ "$_boosted_trans" = "0" ] && grep -q "member=preloadcomplete" "$MON" 2>/dev/null; then
            _boosted_trans=1
            _pre_at="$_now"
            for _tc in $TRANS; do
                for _tp in $(pidof "$_tc" 2>/dev/null); do setprio "$_tp" 0 "$HOMEPRIO"; done
            done
            log_fb "preloadcomplete seen at ${_now}s -> boosted screen transition processes"
        fi

        if [ "$_told_navi" = "1" ]; then
            if [ "$_boosted_trans" = "1" ] && front_app_drawn; then
                log_fb "Home screen drawn in front at ${_now}s -> waiting 2s before starting AppNavi"
                sleep 2
                break
            fi
            if [ -n "$_pre_at" ] && [ $((_now - _pre_at)) -ge 3 ]; then
                log_fb "3s elapsed since preloadcomplete -> releasing AppNavi"
                break
            fi
            if [ "$_now" -ge 68 ]; then
                log_fb "68s uptime cap reached -> releasing AppNavi"
                break
            fi
        fi

        sleep 0.2 2>/dev/null || sleep 1
    done

    [ -n "$_mon" ] && kill "$_mon" 2>/dev/null || true
    _mon=""
    rm -f "$MON" "$PIDF" 2>/dev/null || true
    trap - EXIT TERM INT
    release_navi_and_launch
}

case "${1:-state}" in
    on)
        mkdir -p "$BASE" 2>/dev/null || true
        printf '1\n' > "$FLAG"
        chmod 644 "$FLAG" 2>/dev/null || true
        chsmack -a '_' "$FLAG" 2>/dev/null || true
        echo "on"
        ;;
    off)
        rm -f "$FLAG" 2>/dev/null || true
        if any_navi_bound || [ -f "$HELD" ] || [ -f "$PIDF" ]; then
            /bin/sh "$0" release >/dev/null 2>&1 || true
        fi
        echo "off"
        ;;
    state)
        [ -f "$FLAG" ] && echo "on" || echo "off"
        ;;
    active)
        if [ -f "$HELD" ] || any_navi_bound; then
            echo "true"
        else
            echo "false"
        fi
        ;;
    bootstat)
        run_bootstat_loop
        ;;
    boot)
        [ -f "$FLAG" ] || exit 0
        [ "${IONIQAPP_MOCK:-0}" = "1" ] && exit 0
        pidof AppLauncher >/dev/null 2>&1 && exit 0
        rm -f "$HOMEUP" "$ALT_HOMEUP" 2>/dev/null || true
        tail -n 120 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null || : > "$LOG"
        log_fb "==== cold boot: Fast Boot (Navigation later + Home priority, target=$(active_navi_bin)) active ===="
        if hide_navi; then
            log_fb "bound temporary empty files over AppNavi.sign + AppNavi (active=$(active_navi_bin))"
        else
            log_fb "AppNavi.sign ($(active_navi_bin).sign) not yet mounted - background watcher will catch mount"
        fi
        if command -v setsid >/dev/null 2>&1; then
            setsid /bin/sh "$0" late </dev/null >/dev/null 2>&1 &
        else
            nohup /bin/sh "$0" late </dev/null >/dev/null 2>&1 &
        fi
        ;;
    late)
        run_late
        ;;
    release)
        if [ -f "$PIDF" ]; then
            _p=$(cat "$PIDF" 2>/dev/null || echo "")
            if [ -n "$_p" ]; then
                kill -- "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true
            fi
            rm -f "$PIDF" "$MON" 2>/dev/null || true
        fi
        if [ -f "$STAT_PIDF" ]; then
            _sp=$(cat "$STAT_PIDF" 2>/dev/null || echo "")
            [ -n "$_sp" ] && kill "$_sp" 2>/dev/null || true
            rm -f "$STAT_PIDF" 2>/dev/null || true
        fi
        if any_navi_bound || [ -f "$HELD" ]; then
            log_fb "release requested -> restoring priorities & launching AppNavi"
            release_navi_and_launch || true
        else
            restore_all_prios
        fi
        ;;
    *)
        echo "Usage: $0 {on|off|state|active|boot|bootstat|release}" >&2
        exit 2
        ;;
esac
