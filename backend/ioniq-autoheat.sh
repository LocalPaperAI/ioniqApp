#!/bin/sh
# ioniq-autoheat.sh - Lifecycle & configuration controller for Auto-Heated Seats & Steering Wheel
# on Ignition (Gen5W_L 3DHigh / 3DExtend: IONIQ 5, IONIQ 6, Kia EV6, and compatible units).
#
# Config (/rw_data/ioniqapp/autoheat.conf):
#   drv=off|auto             (Front Driver seat)
#   wheel=off|auto           (Steering Wheel heater)
#   pas=off|door|always      (Front Passenger seat: Off | Door/SBR occupied | Always)
#   rl=off|door|always       (Rear Left seat:       Off | Door/SBR occupied | Always)
#   rr=off|door|always       (Rear Right seat:      Off | Door/SBR occupied | Always)
#   driver_only=off|solo     (Driver Only HVAC:     Off | Solo when no passenger occupied)
#   t_lvl1=10 / t_lvl2=5 / t_lvl3=0   (Global/Driver Low / Med / High outside °C, -25..25)
#   drv_t1..3 / pas_t1..3 / rl_t1..3 / rr_t1..3  (Independent per-seat Low / Med / High °C)
#   t_wheel=10               (Steering Wheel ON   below this outside °C, -25..25)
#   vent_ign=off|driver|door|always  (Front seat cooling on warm ignition; auto = door)
#   vent_t1=22 / vent_t2=26 / vent_t3=30 (Front seat Vent Low / Med / High °C, 10..40, >= max(drv_t1,pas_t1)+2)
#
# Stages the static ioniq-autoheat binary to /run/ioniqapp/TestCrypto ONLY while enabled so
# /proc/<pid>/exe satisfies micommanager_userspace's D-Bus sender whitelist without colliding with
# /navi/Bin/CANService (AppNavi kills all CANService processes on launch), /tmp/CANService (iap2vs),
# /run/ioniqapp/AppHomeScreen (ioniq-sli.sh), or `pidof AppHomeScreen`.
#
# Usage: ioniq-autoheat.sh {get|json|set <k=v>...|preset <off|driver|all_doors>|trigger|probe|watcher_state|last_event|restart|stop}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
LOGDIR="$BASE/logs"
mkdir -p "$LOGDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; RUNDIR=/tmp; }

CONF="$BASE/autoheat.conf"
LOG="$LOGDIR/autoheat.log"
PGF="$RUNDIR/autoheat.pgid"
LASTF="$RUNDIR/autoheat.last"
STAGE_BIN="$RUNDIR/TestCrypto"
LEGACY_STAGE_BIN="$RUNDIR/CANService"

SELF_DIR=${0%/*}
SRC_BIN="$BASE/bin/ioniq-autoheat"
if [ ! -x "$SRC_BIN" ]; then
    if [ -x "$SELF_DIR/ioniq-autoheat" ]; then
        SRC_BIN="$SELF_DIR/ioniq-autoheat"
    elif [ -x "$SELF_DIR/../build/ioniq-autoheat" ]; then
        SRC_BIN="$SELF_DIR/../build/ioniq-autoheat"
    fi
fi

smack_open() {
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$@" 2>/dev/null || true
}
smack_open "$RUNDIR"

jesc() {
    case "$1" in
        *\\*|*\"*|*[[:cntrl:]]*)
            printf '%s' "$1" | awk '
                BEGIN { RS=""; ORS="" }
                {
                    gsub(/\\/, "\\\\")
                    gsub(/"/, "\\\"")
                    gsub(/\r/, "")
                    gsub(/\t/, " ")
                    gsub(/\n/, " ")
                    printf "%s", $0
                }
            '
            ;;
        *)
            printf '%s' "$1"
            ;;
    esac
}

AH_DRV="off"
AH_WHEEL="off"
AH_PAS="off"
AH_RL="off"
AH_RR="off"
AH_DO="off"
AH_VENT_IGN="off"
AH_DRV_T1=10; AH_DRV_T2=5; AH_DRV_T3=0
AH_PAS_T1=10; AH_PAS_T2=5; AH_PAS_T3=0
AH_RL_T1=10;  AH_RL_T2=5;  AH_RL_T3=0
AH_RR_T1=10;  AH_RR_T2=5;  AH_RR_T3=0
AH_TW=10
AH_VENT_T1=22; AH_VENT_T2=26; AH_VENT_T3=30

clamp_int() {
    _v=${1:-0}
    case "$_v" in
        -[0-9]|-[0-9][0-9]|[0-9]|[0-9][0-9]) ;;
        +[0-9]|+[0-9][0-9]) _v=${_v#+} ;;
        *) _v=${2:-0} ;;
    esac
    [ "$_v" -lt -25 ] && _v=-25
    [ "$_v" -gt 25 ] && _v=25
    echo "$_v"
}

clamp_vent_int() {
    _v=${1:-22}
    case "$_v" in
        -[0-9]|-[0-9][0-9]|[0-9]|[0-9][0-9]|[0-9][0-9][0-9]) ;;
        +[0-9]|+[0-9][0-9]|+[0-9][0-9][0-9]) _v=${_v#+} ;;
        *) _v=${2:-22} ;;
    esac
    [ "$_v" -lt 10 ] && _v=10
    [ "$_v" -gt 40 ] && _v=40
    echo "$_v"
}

norm_drv() {
    case "$(printf '%s' "${1:-off}" | tr 'A-Z' 'a-z')" in
        auto|on|1) echo "auto" ;;
        *)         echo "off" ;;
    esac
}

norm_pas() {
    case "$(printf '%s' "${1:-off}" | tr 'A-Z' 'a-z')" in
        door|occ)      echo "door" ;;
        always|auto|1) echo "always" ;;
        *)             echo "off" ;;
    esac
}

norm_do() {
    case "$(printf '%s' "${1:-off}" | tr 'A-Z' 'a-z')" in
        solo|auto|door|on|1) echo "solo" ;;
        *)                   echo "off" ;;
    esac
}

norm_vent_ign() {
    case "$(printf '%s' "${1:-off}" | tr 'A-Z' 'a-z')" in
        driver|drv)    echo "driver" ;;
        door|auto|occ) echo "door" ;;
        always|on|1)   echo "always" ;;
        *)             echo "off" ;;
    esac
}

normalize_vent_thresholds() {
    _fh_max=$AH_DRV_T1
    [ "$AH_PAS_T1" -gt "$_fh_max" ] && _fh_max=$AH_PAS_T1
    _vmin=$((_fh_max + 2))
    [ "$_vmin" -lt 10 ] && _vmin=10
    [ "$_vmin" -gt 40 ] && _vmin=40
    [ "$AH_VENT_T1" -lt "$_vmin" ] && AH_VENT_T1=$_vmin
    [ "$AH_VENT_T1" -gt 40 ] && AH_VENT_T1=40
    [ "$AH_VENT_T2" -lt "$AH_VENT_T1" ] && AH_VENT_T2=$AH_VENT_T1
    [ "$AH_VENT_T2" -gt 40 ] && AH_VENT_T2=40
    [ "$AH_VENT_T3" -lt "$AH_VENT_T2" ] && AH_VENT_T3=$AH_VENT_T2
    [ "$AH_VENT_T3" -gt 40 ] && AH_VENT_T3=40
}

_AH_CR=$(printf '\r')
strip_ws_into() {
    _sw=$1
    _sw=${_sw%"$_AH_CR"}
    while :; do
        case "$_sw" in ' '*|'	'*|"$_AH_CR"*) _sw=${_sw#?} ;; *) break ;; esac
    done
    while :; do
        case "$_sw" in *' '|*'	'|*"$_AH_CR") _sw=${_sw%?} ;; *) break ;; esac
    done
    eval "$2=\$_sw"
}

load_conf() {
    AH_DRV="off"; AH_WHEEL="off"; AH_PAS="off"; AH_RL="off"; AH_RR="off"; AH_DO="off"; AH_VENT_IGN="off"
    AH_DRV_T1=10; AH_DRV_T2=5; AH_DRV_T3=0
    AH_PAS_T1=10; AH_PAS_T2=5; AH_PAS_T3=0
    AH_RL_T1=10;  AH_RL_T2=5;  AH_RL_T3=0
    AH_RR_T1=10;  AH_RR_T2=5;  AH_RR_T3=0
    AH_TW=10
    AH_VENT_T1=22; AH_VENT_T2=26; AH_VENT_T3=30
    _hd1=0; _hd2=0; _hd3=0
    _hp1=0; _hp2=0; _hp3=0
    _hl1=0; _hl2=0; _hl3=0
    _hr1=0; _hr2=0; _hr3=0
    [ -f "$CONF" ] || return 0
    while IFS='=' read -r _k _v || [ -n "${_k:-}" ]; do
        strip_ws_into "${_k:-}" _k
        strip_ws_into "${_v:-}" _v
        case "$_k" in
            ''|'#'*) ;;
            drv)         AH_DRV=$(norm_drv "$_v") ;;
            wheel)       AH_WHEEL=$(norm_drv "$_v") ;;
            pas)         AH_PAS=$(norm_pas "$_v") ;;
            rl)          AH_RL=$(norm_pas "$_v") ;;
            rr)          AH_RR=$(norm_pas "$_v") ;;
            driver_only) AH_DO=$(norm_do "$_v") ;;
            t_lvl1)
                _tv=$(clamp_int "$_v" 10)
                [ "$_hd1" = 0 ] && AH_DRV_T1=$_tv
                [ "$_hp1" = 0 ] && AH_PAS_T1=$_tv
                [ "$_hl1" = 0 ] && AH_RL_T1=$_tv
                [ "$_hr1" = 0 ] && AH_RR_T1=$_tv
                ;;
            t_lvl2)
                _tv=$(clamp_int "$_v" 5)
                [ "$_hd2" = 0 ] && AH_DRV_T2=$_tv
                [ "$_hp2" = 0 ] && AH_PAS_T2=$_tv
                [ "$_hl2" = 0 ] && AH_RL_T2=$_tv
                [ "$_hr2" = 0 ] && AH_RR_T2=$_tv
                ;;
            t_lvl3)
                _tv=$(clamp_int "$_v" 0)
                [ "$_hd3" = 0 ] && AH_DRV_T3=$_tv
                [ "$_hp3" = 0 ] && AH_PAS_T3=$_tv
                [ "$_hl3" = 0 ] && AH_RL_T3=$_tv
                [ "$_hr3" = 0 ] && AH_RR_T3=$_tv
                ;;
            drv_t1)      AH_DRV_T1=$(clamp_int "$_v" 10); _hd1=1 ;;
            drv_t2)      AH_DRV_T2=$(clamp_int "$_v" 5);  _hd2=1 ;;
            drv_t3)      AH_DRV_T3=$(clamp_int "$_v" 0);  _hd3=1 ;;
            pas_t1)      AH_PAS_T1=$(clamp_int "$_v" 10); _hp1=1 ;;
            pas_t2)      AH_PAS_T2=$(clamp_int "$_v" 5);  _hp2=1 ;;
            pas_t3)      AH_PAS_T3=$(clamp_int "$_v" 0);  _hp3=1 ;;
            rl_t1)       AH_RL_T1=$(clamp_int "$_v" 10);  _hl1=1 ;;
            rl_t2)       AH_RL_T2=$(clamp_int "$_v" 5);   _hl2=1 ;;
            rl_t3)       AH_RL_T3=$(clamp_int "$_v" 0);   _hl3=1 ;;
            rr_t1)       AH_RR_T1=$(clamp_int "$_v" 10);  _hr1=1 ;;
            rr_t2)       AH_RR_T2=$(clamp_int "$_v" 5);   _hr2=1 ;;
            rr_t3)       AH_RR_T3=$(clamp_int "$_v" 0);   _hr3=1 ;;
            t_wheel)     AH_TW=$(clamp_int "$_v" 10) ;;
            vent_ign)    AH_VENT_IGN=$(norm_vent_ign "$_v") ;;
            vent_t1)     AH_VENT_T1=$(clamp_vent_int "$_v" 22) ;;
            vent_t2)     AH_VENT_T2=$(clamp_vent_int "$_v" 26) ;;
            vent_t3)     AH_VENT_T3=$(clamp_vent_int "$_v" 30) ;;
        esac
    done < "$CONF"
    [ "$AH_DRV_T2" -gt "$AH_DRV_T1" ] && AH_DRV_T2=$AH_DRV_T1
    [ "$AH_DRV_T3" -gt "$AH_DRV_T2" ] && AH_DRV_T3=$AH_DRV_T2
    [ "$AH_PAS_T2" -gt "$AH_PAS_T1" ] && AH_PAS_T2=$AH_PAS_T1
    [ "$AH_PAS_T3" -gt "$AH_PAS_T2" ] && AH_PAS_T3=$AH_PAS_T2
    [ "$AH_RL_T2"  -gt "$AH_RL_T1" ]  && AH_RL_T2=$AH_RL_T1
    [ "$AH_RL_T3"  -gt "$AH_RL_T2" ]  && AH_RL_T3=$AH_RL_T2
    [ "$AH_RR_T2"  -gt "$AH_RR_T1" ]  && AH_RR_T2=$AH_RR_T1
    [ "$AH_RR_T3"  -gt "$AH_RR_T2" ]  && AH_RR_T3=$AH_RR_T2
    normalize_vent_thresholds
    return 0
}

save_conf() {
    mkdir -p "$BASE" 2>/dev/null || true
    normalize_vent_thresholds
    _tmp="$CONF.tmp.$$"
    cat > "$_tmp" <<EOF
drv=$AH_DRV
wheel=$AH_WHEEL
pas=$AH_PAS
rl=$AH_RL
rr=$AH_RR
driver_only=$AH_DO
t_lvl1=$AH_DRV_T1
t_lvl2=$AH_DRV_T2
t_lvl3=$AH_DRV_T3
drv_t1=$AH_DRV_T1
drv_t2=$AH_DRV_T2
drv_t3=$AH_DRV_T3
pas_t1=$AH_PAS_T1
pas_t2=$AH_PAS_T2
pas_t3=$AH_PAS_T3
rl_t1=$AH_RL_T1
rl_t2=$AH_RL_T2
rl_t3=$AH_RL_T3
rr_t1=$AH_RR_T1
rr_t2=$AH_RR_T2
rr_t3=$AH_RR_T3
t_wheel=$AH_TW
vent_ign=$AH_VENT_IGN
vent_t1=$AH_VENT_T1
vent_t2=$AH_VENT_T2
vent_t3=$AH_VENT_T3
EOF
    chmod 644 "$_tmp" 2>/dev/null || true
    smack_open "$_tmp"
    mv -f "$_tmp" "$CONF" 2>/dev/null || return 1
    smack_open "$CONF"
    return 0
}

any_enabled() {
    [ "$AH_DRV" != "off" ] || [ "$AH_WHEEL" != "off" ] || \
    [ "$AH_PAS" != "off" ] || [ "$AH_RL" != "off" ] || [ "$AH_RR" != "off" ] || \
    [ "$AH_DO" != "off" ] || [ "$AH_VENT_IGN" != "off" ]
}

is_running() {
    [ -f "$PGF" ] || return 1
    _p=$(tr -d '\r\n ' < "$PGF" 2>/dev/null || echo "")
    case "$_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/cmdline" ]; then
        tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null | grep -qE '(TestCrypto|CANService|ioniq-autoheat).*watch' || return 1
    fi
    return 0
}

stage_binary() {
    [ -x "$SRC_BIN" ] || return 1
    mkdir -p "$RUNDIR" 2>/dev/null || return 1
    rm -f "$LEGACY_STAGE_BIN" 2>/dev/null || true
    if [ ! -x "$STAGE_BIN" ] || ! cmp -s "$SRC_BIN" "$STAGE_BIN" 2>/dev/null; then
        cp -f "$SRC_BIN" "$STAGE_BIN.tmp.$$" 2>/dev/null || return 1
        chmod 755 "$STAGE_BIN.tmp.$$" 2>/dev/null || true
        smack_open "$RUNDIR" "$STAGE_BIN.tmp.$$"
        mv -f "$STAGE_BIN.tmp.$$" "$STAGE_BIN" 2>/dev/null || {
            rm -f "$STAGE_BIN.tmp.$$" 2>/dev/null || true
            return 1
        }
        smack_open "$STAGE_BIN"
    fi
    return 0
}

start_or_reload_watcher() {
    load_conf
    if ! any_enabled; then
        stop_watcher
        return 0
    fi
    stage_binary || return 1
    if is_running; then
        _p=$(tr -d '\r\n ' < "$PGF" 2>/dev/null || echo "")
        [ -n "$_p" ] && kill -HUP "$_p" 2>/dev/null || true
        return 0
    fi
    IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$RUNDIR" export IONIQAPP_BASE IONIQAPP_RUNDIR
    if command -v setsid >/dev/null 2>&1; then
        setsid "$STAGE_BIN" watch </dev/null >/dev/null 2>&1 &
    else
        nohup "$STAGE_BIN" watch </dev/null >/dev/null 2>&1 &
    fi
    return 0
}

stop_watcher() {
    if [ -f "$PGF" ]; then
        _p=$(tr -d '\r\n ' < "$PGF" 2>/dev/null || echo "")
        if [ -n "$_p" ] && is_running; then
            kill -TERM "-$_p" 2>/dev/null || kill -TERM "$_p" 2>/dev/null || true
            _i=0
            while [ "$_i" -lt 15 ] && kill -0 "$_p" 2>/dev/null; do
                sleep 0.1 2>/dev/null || sleep 1
                _i=$((_i + 1))
            done
            kill -9 "$_p" 2>/dev/null || true
        fi
        rm -f "$PGF" 2>/dev/null || true
    fi
    rm -f "$STAGE_BIN" "$LEGACY_STAGE_BIN" 2>/dev/null || true
}

get_last_event() {
    if [ -f "$LASTF" ]; then
        head -n 1 "$LASTF" 2>/dev/null | tr -d '\r\n'
    else
        printf 'none'
    fi
}

apply_tokens() {
    load_conf
    _changed=0
    for _arg in "$@"; do
        OIFS=$IFS; IFS=',; '
        for _tok in $_arg; do
            IFS=$OIFS
            [ -n "$_tok" ] || continue
            case "$_tok" in
                preset=*|preset:*)
                    _pv=${_tok#preset?}
                    case "$(printf '%s' "$_pv" | tr 'A-Z' 'a-z')" in
                        off)
                            AH_DRV="off"; AH_WHEEL="off"; AH_PAS="off"; AH_RL="off"; AH_RR="off"; AH_DO="off"; AH_VENT_IGN="off"
                            _changed=1 ;;
                        driver)
                            AH_DRV="auto"; AH_WHEEL="auto"; AH_PAS="off"; AH_RL="off"; AH_RR="off"
                            _changed=1 ;;
                        all_doors|doors|all)
                            AH_DRV="auto"; AH_WHEEL="auto"; AH_PAS="door"; AH_RL="door"; AH_RR="door"
                            _changed=1 ;;
                        *) return 1 ;;
                    esac
                    ;;
                *=*|*:*)
                    _k=${_tok%%[=:]*}
                    _v=${_tok#*[=:]}
                    case "$_k" in
                        drv)
                            case "$_v" in off|auto|on|1) AH_DRV=$(norm_drv "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        wheel)
                            case "$_v" in off|auto|on|1) AH_WHEEL=$(norm_drv "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        pas)
                            case "$_v" in off|door|occ|always) AH_PAS=$(norm_pas "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        rl)
                            case "$_v" in off|door|occ|always) AH_RL=$(norm_pas "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        rr)
                            case "$_v" in off|door|occ|always) AH_RR=$(norm_pas "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        driver_only)
                            case "$_v" in off|solo|auto|door|on|1) AH_DO=$(norm_do "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        t_lvl1)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            _nv=$(clamp_int "$_v" "$AH_DRV_T1")
                            AH_DRV_T1=$_nv; [ "$AH_DRV_T2" -gt "$AH_DRV_T1" ] && AH_DRV_T2=$AH_DRV_T1; [ "$AH_DRV_T3" -gt "$AH_DRV_T2" ] && AH_DRV_T3=$AH_DRV_T2
                            AH_PAS_T1=$_nv; [ "$AH_PAS_T2" -gt "$AH_PAS_T1" ] && AH_PAS_T2=$AH_PAS_T1; [ "$AH_PAS_T3" -gt "$AH_PAS_T2" ] && AH_PAS_T3=$AH_PAS_T2
                            AH_RL_T1=$_nv;  [ "$AH_RL_T2"  -gt "$AH_RL_T1" ]  && AH_RL_T2=$AH_RL_T1;   [ "$AH_RL_T3"  -gt "$AH_RL_T2" ]  && AH_RL_T3=$AH_RL_T2
                            AH_RR_T1=$_nv;  [ "$AH_RR_T2"  -gt "$AH_RR_T1" ]  && AH_RR_T2=$AH_RR_T1;   [ "$AH_RR_T3"  -gt "$AH_RR_T2" ]  && AH_RR_T3=$AH_RR_T2
                            _changed=1 ;;
                        t_lvl2)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            _nv=$(clamp_int "$_v" "$AH_DRV_T2")
                            AH_DRV_T2=$_nv; [ "$AH_DRV_T1" -lt "$AH_DRV_T2" ] && AH_DRV_T1=$AH_DRV_T2; [ "$AH_DRV_T3" -gt "$AH_DRV_T2" ] && AH_DRV_T3=$AH_DRV_T2
                            AH_PAS_T2=$_nv; [ "$AH_PAS_T1" -lt "$AH_PAS_T2" ] && AH_PAS_T1=$AH_PAS_T2; [ "$AH_PAS_T3" -gt "$AH_PAS_T2" ] && AH_PAS_T3=$AH_PAS_T2
                            AH_RL_T2=$_nv;  [ "$AH_RL_T1"  -lt "$AH_RL_T2" ]  && AH_RL_T1=$AH_RL_T2;   [ "$AH_RL_T3"  -gt "$AH_RL_T2" ]  && AH_RL_T3=$AH_RL_T2
                            AH_RR_T2=$_nv;  [ "$AH_RR_T1"  -lt "$AH_RR_T2" ]  && AH_RR_T1=$AH_RR_T2;   [ "$AH_RR_T3"  -gt "$AH_RR_T2" ]  && AH_RR_T3=$AH_RR_T2
                            _changed=1 ;;
                        t_lvl3)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            _nv=$(clamp_int "$_v" "$AH_DRV_T3")
                            AH_DRV_T3=$_nv; [ "$AH_DRV_T2" -lt "$AH_DRV_T3" ] && AH_DRV_T2=$AH_DRV_T3; [ "$AH_DRV_T1" -lt "$AH_DRV_T2" ] && AH_DRV_T1=$AH_DRV_T2
                            AH_PAS_T3=$_nv; [ "$AH_PAS_T2" -lt "$AH_PAS_T3" ] && AH_PAS_T2=$AH_PAS_T3; [ "$AH_PAS_T1" -lt "$AH_PAS_T2" ] && AH_PAS_T1=$AH_PAS_T2
                            AH_RL_T3=$_nv;  [ "$AH_RL_T2"  -lt "$AH_RL_T3" ]  && AH_RL_T2=$AH_RL_T3;   [ "$AH_RL_T1"  -lt "$AH_RL_T2" ]  && AH_RL_T1=$AH_RL_T2
                            AH_RR_T3=$_nv;  [ "$AH_RR_T2"  -lt "$AH_RR_T3" ]  && AH_RR_T2=$AH_RR_T3;   [ "$AH_RR_T1"  -lt "$AH_RR_T2" ]  && AH_RR_T1=$AH_RR_T2
                            _changed=1 ;;
                        drv_t1)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_DRV_T1=$(clamp_int "$_v" "$AH_DRV_T1")
                            [ "$AH_DRV_T2" -gt "$AH_DRV_T1" ] && AH_DRV_T2=$AH_DRV_T1
                            [ "$AH_DRV_T3" -gt "$AH_DRV_T2" ] && AH_DRV_T3=$AH_DRV_T2
                            _changed=1 ;;
                        drv_t2)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_DRV_T2=$(clamp_int "$_v" "$AH_DRV_T2")
                            [ "$AH_DRV_T1" -lt "$AH_DRV_T2" ] && AH_DRV_T1=$AH_DRV_T2
                            [ "$AH_DRV_T3" -gt "$AH_DRV_T2" ] && AH_DRV_T3=$AH_DRV_T2
                            _changed=1 ;;
                        drv_t3)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_DRV_T3=$(clamp_int "$_v" "$AH_DRV_T3")
                            [ "$AH_DRV_T2" -lt "$AH_DRV_T3" ] && AH_DRV_T2=$AH_DRV_T3
                            [ "$AH_DRV_T1" -lt "$AH_DRV_T2" ] && AH_DRV_T1=$AH_DRV_T2
                            _changed=1 ;;
                        pas_t1)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_PAS_T1=$(clamp_int "$_v" "$AH_PAS_T1")
                            [ "$AH_PAS_T2" -gt "$AH_PAS_T1" ] && AH_PAS_T2=$AH_PAS_T1
                            [ "$AH_PAS_T3" -gt "$AH_PAS_T2" ] && AH_PAS_T3=$AH_PAS_T2
                            _changed=1 ;;
                        pas_t2)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_PAS_T2=$(clamp_int "$_v" "$AH_PAS_T2")
                            [ "$AH_PAS_T1" -lt "$AH_PAS_T2" ] && AH_PAS_T1=$AH_PAS_T2
                            [ "$AH_PAS_T3" -gt "$AH_PAS_T2" ] && AH_PAS_T3=$AH_PAS_T2
                            _changed=1 ;;
                        pas_t3)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_PAS_T3=$(clamp_int "$_v" "$AH_PAS_T3")
                            [ "$AH_PAS_T2" -lt "$AH_PAS_T3" ] && AH_PAS_T2=$AH_PAS_T3
                            [ "$AH_PAS_T1" -lt "$AH_PAS_T2" ] && AH_PAS_T1=$AH_PAS_T2
                            _changed=1 ;;
                        rl_t1)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_RL_T1=$(clamp_int "$_v" "$AH_RL_T1")
                            [ "$AH_RL_T2" -gt "$AH_RL_T1" ] && AH_RL_T2=$AH_RL_T1
                            [ "$AH_RL_T3" -gt "$AH_RL_T2" ] && AH_RL_T3=$AH_RL_T2
                            _changed=1 ;;
                        rl_t2)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_RL_T2=$(clamp_int "$_v" "$AH_RL_T2")
                            [ "$AH_RL_T1" -lt "$AH_RL_T2" ] && AH_RL_T1=$AH_RL_T2
                            [ "$AH_RL_T3" -gt "$AH_RL_T2" ] && AH_RL_T3=$AH_RL_T2
                            _changed=1 ;;
                        rl_t3)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_RL_T3=$(clamp_int "$_v" "$AH_RL_T3")
                            AH_RL_T2=$AH_RL_T3
                            [ "$AH_RL_T1" -lt "$AH_RL_T3" ] && AH_RL_T1=$AH_RL_T3
                            _changed=1 ;;
                        rr_t1)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_RR_T1=$(clamp_int "$_v" "$AH_RR_T1")
                            [ "$AH_RR_T2" -gt "$AH_RR_T1" ] && AH_RR_T2=$AH_RR_T1
                            [ "$AH_RR_T3" -gt "$AH_RR_T2" ] && AH_RR_T3=$AH_RR_T2
                            _changed=1 ;;
                        rr_t2)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_RR_T2=$(clamp_int "$_v" "$AH_RR_T2")
                            [ "$AH_RR_T1" -lt "$AH_RR_T2" ] && AH_RR_T1=$AH_RR_T2
                            [ "$AH_RR_T3" -gt "$AH_RR_T2" ] && AH_RR_T3=$AH_RR_T2
                            _changed=1 ;;
                        rr_t3)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_RR_T3=$(clamp_int "$_v" "$AH_RR_T3")
                            AH_RR_T2=$AH_RR_T3
                            [ "$AH_RR_T1" -lt "$AH_RR_T3" ] && AH_RR_T1=$AH_RR_T3
                            _changed=1 ;;
                        t_wheel)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_TW=$(clamp_int "$_v" "$AH_TW")
                            _changed=1 ;;
                        vent_ign)
                            case "$(printf '%s' "$_v" | tr 'A-Z' 'a-z')" in
                                off|0|driver|drv|door|auto|occ|always|on|1)
                                    AH_VENT_IGN=$(norm_vent_ign "$_v")
                                    _changed=1 ;;
                                *) return 1 ;;
                            esac ;;
                        vent_t1)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_VENT_T1=$(clamp_vent_int "$_v" "$AH_VENT_T1")
                            [ "$AH_VENT_T2" -lt "$AH_VENT_T1" ] && AH_VENT_T2=$AH_VENT_T1
                            [ "$AH_VENT_T3" -lt "$AH_VENT_T2" ] && AH_VENT_T3=$AH_VENT_T2
                            _changed=1 ;;
                        vent_t2)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_VENT_T2=$(clamp_vent_int "$_v" "$AH_VENT_T2")
                            [ "$AH_VENT_T1" -gt "$AH_VENT_T2" ] && AH_VENT_T1=$AH_VENT_T2
                            [ "$AH_VENT_T3" -lt "$AH_VENT_T2" ] && AH_VENT_T3=$AH_VENT_T2
                            _changed=1 ;;
                        vent_t3)
                            case "$_v" in -[0-9]*|+[0-9]*|[0-9]*) ;; *) return 1 ;; esac
                            AH_VENT_T3=$(clamp_vent_int "$_v" "$AH_VENT_T3")
                            [ "$AH_VENT_T2" -gt "$AH_VENT_T3" ] && AH_VENT_T2=$AH_VENT_T3
                            [ "$AH_VENT_T1" -gt "$AH_VENT_T2" ] && AH_VENT_T1=$AH_VENT_T2
                            _changed=1 ;;
                        *)
                            return 1 ;;
                    esac
                    ;;
                *)
                    return 1 ;;
            esac
        done
        IFS=$OIFS
    done
    [ "$_changed" = "1" ] || return 1
    normalize_vent_thresholds
    save_conf || return 1
    sync 2>/dev/null || true
    start_or_reload_watcher || true
    return 0
}

case "${1:-get}" in
    get|state)
        load_conf
        printf 'drv=%s\nwheel=%s\npas=%s\nrl=%s\nrr=%s\ndriver_only=%s\nt_lvl1=%d\nt_lvl2=%d\nt_lvl3=%d\ndrv_t1=%d\ndrv_t2=%d\ndrv_t3=%d\npas_t1=%d\npas_t2=%d\npas_t3=%d\nrl_t1=%d\nrl_t2=%d\nrl_t3=%d\nrr_t1=%d\nrr_t2=%d\nrr_t3=%d\nt_wheel=%d\nvent_ign=%s\nvent_t1=%d\nvent_t2=%d\nvent_t3=%d\n' \
            "$AH_DRV" "$AH_WHEEL" "$AH_PAS" "$AH_RL" "$AH_RR" "$AH_DO" \
            "$AH_DRV_T1" "$AH_DRV_T2" "$AH_DRV_T3" \
            "$AH_DRV_T1" "$AH_DRV_T2" "$AH_DRV_T3" \
            "$AH_PAS_T1" "$AH_PAS_T2" "$AH_PAS_T3" \
            "$AH_RL_T1" "$AH_RL_T2" "$AH_RL_T3" \
            "$AH_RR_T1" "$AH_RR_T2" "$AH_RR_T3" \
            "$AH_TW" "$AH_VENT_IGN" "$AH_VENT_T1" "$AH_VENT_T2" "$AH_VENT_T3"
        ;;
    json)
        load_conf
        _en=false; any_enabled && _en=true
        _w=false; is_running && _w=true
        _le=$(get_last_event)
        printf '{"enabled":%s,"watcher":%s,"drv":"%s","wheel":"%s","pas":"%s","rl":"%s","rr":"%s","driver_only":"%s","t_lvl1":%d,"t_lvl2":%d,"t_lvl3":%d,"drv_t1":%d,"drv_t2":%d,"drv_t3":%d,"pas_t1":%d,"pas_t2":%d,"pas_t3":%d,"rl_t1":%d,"rl_t2":%d,"rl_t3":%d,"rr_t1":%d,"rr_t2":%d,"rr_t3":%d,"t_wheel":%d,"vent_ign":"%s","vent_t1":%d,"vent_t2":%d,"vent_t3":%d,"last_event":"%s"}\n' \
            "$_en" "$_w" "$AH_DRV" "$AH_WHEEL" "$AH_PAS" "$AH_RL" "$AH_RR" "$AH_DO" \
            "$AH_DRV_T1" "$AH_DRV_T2" "$AH_DRV_T3" \
            "$AH_DRV_T1" "$AH_DRV_T2" "$AH_DRV_T3" \
            "$AH_PAS_T1" "$AH_PAS_T2" "$AH_PAS_T3" \
            "$AH_RL_T1" "$AH_RL_T2" "$AH_RL_T3" \
            "$AH_RR_T1" "$AH_RR_T2" "$AH_RR_T3" \
            "$AH_TW" "$AH_VENT_IGN" "$AH_VENT_T1" "$AH_VENT_T2" "$AH_VENT_T3" "$(jesc "$_le")"
        ;;
    set)
        shift
        if ! apply_tokens "$@"; then
            echo "err:invalid"
            exit 1
        fi
        /bin/sh "$0" json
        ;;
    preset)
        if ! apply_tokens "preset=${2:-off}"; then
            echo "err:invalid"
            exit 1
        fi
        /bin/sh "$0" json
        ;;
    trigger)
        load_conf
        _keep_stage=0
        is_running && _keep_stage=1
        if ! stage_binary; then
            echo "err:no_binary"
            exit 1
        fi
        IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$RUNDIR" "$STAGE_BIN" trigger manual_test
        _rc=$?
        if [ "$_keep_stage" = "0" ] && ! any_enabled; then
            rm -f "$STAGE_BIN" 2>/dev/null || true
        fi
        exit "$_rc"
        ;;
    probe)
        _keep_stage=0
        is_running && _keep_stage=1
        if ! stage_binary; then
            printf '{"ok":false,"error":"no_binary"}\n'
            exit 1
        fi
        IONIQAPP_BASE="$BASE" IONIQAPP_RUNDIR="$RUNDIR" "$STAGE_BIN" probe
        _rc=$?
        load_conf
        if [ "$_keep_stage" = "0" ] && ! any_enabled; then
            rm -f "$STAGE_BIN" 2>/dev/null || true
        fi
        exit "$_rc"
        ;;
    watcher_state)
        is_running && echo "running" || echo "stopped"
        ;;
    last_event)
        get_last_event
        echo ""
        ;;
    restart)
        stop_watcher
        load_conf
        any_enabled && start_or_reload_watcher || true
        ;;
    stop)
        stop_watcher
        ;;
    *)
        echo "Usage: $0 {get|json|set <k=v>...|preset <off|driver|all_doors>|trigger|probe|watcher_state|last_event|restart|stop}" >&2
        exit 2
        ;;
esac
