#!/bin/sh
# ioniq-rclimate.sh - Bluelink Remote Climate v2 controller & watcher for Gen5W_L (3GEN / 2GEN EV):
#   1. Front seat auto-heating (CAN 0x04A2 states 6/7/8) on cold/heating Bluelink starts.
#   2. Front seat auto-ventilation (CAN 0x04A2 states 3/4/5) on warm/cooling & Vent-Only starts.
#   3. Summer "Vent-Only" mode (no PTC heater, no A/C compressor, Fresh Air intake, blower step 4):
#        - off:    stock Bluelink climate
#        - smart:  Normal Bluelink starts => normal A/C cooling / heating (no change);
#                  Max Cooling (LO / 17.0 C, tempvalue <= 0x06) => max cooling (no change);
#                  Max Heating (heating1 != 0 or defrost != 0) => Vent-Only (+ Seat Ventilation,
#                  cancelling Defrost/Rear Defogger/Wheel Heat) when outside temp >= Seat Cool Low
#                  threshold (vent_t1 in autoheat.conf), else full Max Heating (no change)
#        - always: every non-defrost remote start runs Vent-Only (+ Seat Ventilation)
#   4. Air-intake / Recirculation override (stock | fresh | recirc via 0x049F d4 = 0xF3 / 0xF7).
#   5. Configurable Min / Max climatization duration (5..1440 min, up to 24 hours):
#        - Auto-extends up to Max minutes while parked & locked (HV SoC >= 20%) using TmsRemoteApp's
#          exact Cycle-1 C-CAN HVAC frame (TMU11 0x039B / 0x0596) + Micom wakeup sequence.
#        - Between Min and Max minutes (when not in fixed manual Vent-Only mode), checks live DATC
#          AUTO blower taper (<= 2) to stop extending once the cabin target has settled.
#        - Stops cleanly via TmsRemoteApp's stop sequence when Max minutes is reached (including <15m).
#   6. Optional DLT trace logger to /rw_data/ioniqapp/logs/remote-climate.log.
#
# Usage: ioniq-rclimate.sh {get|json|set <k=v>...|seats off|auto|6|7|8|vent_seats off|auto|3|4|5|extend 0|1|2|off|log on|off|seatstate|extendstate|logstate|watcher_state|sim_once|watch|restart}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
BIN="$BASE/bin"
LOGDIR="$BASE/logs"
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
DLT=${IONIQAPP_DLTDIR:-/log_data/dltlog}
TTY=${IONIQAPP_TTY:-/dev/ttyS1}
mkdir -p "$LOGDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; RUNDIR=/tmp; }

CONF="$BASE/rclimate.conf"
LOG="$LOGDIR/remote-climate.log"
LOG_FLAG="$BASE/rclimate_log"
SEAT_FLAG="$BASE/rclimate_seats"
EXT_FLAG="$BASE/rclimate_extend"
PGF="$RUNDIR/rclimate.pgid"
IDX="$RUNDIR/rclimate.idx"
MAXF="$RUNDIR/rclimate.max"
ST="$RUNDIR/rclimate.st"
ST_TS="$RUNDIR/rclimate.st_ts"
REQF="$RUNDIR/rclimate.req"
NEW="$RUNDIR/rclimate.new"
EXT_ACTF="$RUNDIR/rclimate.ext_active"
# Stage busctl inside a dedicated subdir as TestCrypto so /proc/<pid>/exe basename satisfies
# micommanager_userspace's D-Bus whitelist without colliding with TmsRemoteApp or /run/ioniqapp/TestCrypto.
BUSCTL_DIR="$RUNDIR/rcbus"
BUSCTL_STAGE="$BUSCTL_DIR/TestCrypto"

MIN_CYCLE_S=${IONIQAPP_MIN_CYCLE_S:-120}
MAX_EXT_S=${IONIQAPP_MAX_EXT_S:-960}
IGN3_CONFIRM_S=${IONIQAPP_IGN3_CONFIRM_S:-30}

PAT='\[RSC\]|\[REQUEST\]|\[Climate\]|\[POWER\]|\[CAR_IF\]|SHVU|SeatHeat|seatheatopt|HeatVent|Seat/Vent|RemoteService|Teleheating|TeleSeat|OBC_WakeUP|EV_MMCanOBCWakeup|SetTMU|04 a2 08|04 a1 08|04 a0 08|04 9f 08|04 ca 08|00 3d 08'

smack_open() {
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$@" 2>/dev/null || true
}
smack_open "$RUNDIR"

now_s() {
    if [ -n "${IONIQAPP_NOW_FILE:-}" ] && [ -f "${IONIQAPP_NOW_FILE}" ]; then
        cat "${IONIQAPP_NOW_FILE}" 2>/dev/null || echo 0
        return
    fi
    date +%s 2>/dev/null || echo 0
}

sleep_s() {
    [ "${IONIQAPP_FAST_SIM:-0}" = "1" ] && return 0
    sleep "$1" 2>/dev/null || true
}

sleep_pulse() {
    [ "${IONIQAPP_FAST_SIM:-0}" = "1" ] && return 0
    sleep 0.2 2>/dev/null || sleep 1
}

# Match TmsRemoteApp::RemoteServiceSendSeatHeating's 0.3s MakeThreadTimer pulse width on 0x04A2
sleep_seat_pulse() {
    [ "${IONIQAPP_FAST_SIM:-0}" = "1" ] && return 0
    sleep 0.35 2>/dev/null || sleep 1
}

log_rc() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 0)" "$*" >> "$LOG" 2>/dev/null || true
    smack_open "$LOG"
}

trim_log() {
    _lines=$(wc -l < "$LOG" 2>/dev/null || echo 0)
    if [ "$_lines" -gt 2500 ]; then
        tail -n 1500 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null || true
        smack_open "$LOG"
    fi
}

is_running() {
    [ -f "$PGF" ] || return 1
    _p=$(tr -d '\r\n ' < "$PGF" 2>/dev/null || echo "")
    case "$_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/cmdline" ]; then
        grep -q 'ioniq-rclimate' "/proc/$_p/cmdline" 2>/dev/null || return 1
    fi
    return 0
}

# ============================================================================
# Configuration (rclimate.conf + seamless legacy marker compatibility)
# ============================================================================
RC_SEATS_HEAT="off"   # off | auto | 6 | 7 | 8
RC_SEATS_VENT="off"   # off | auto | 3 | 4 | 5
RC_VENT_ONLY="off"    # off | smart | always
RC_VENT_FAN=4         # 1..8 (default 4)
RC_RECIRC="stock"     # stock | fresh | recirc
RC_MIN_MIN=15         # 5..1440
RC_MAX_MIN=15         # 5..1440 (>= RC_MIN_MIN)
RC_LOG="off"          # off | on

_RC_CR=$(printf '\r')
strip_ws_into() {
    _sw=$1
    _sw=${_sw%"$_RC_CR"}
    while :; do
        case "$_sw" in ' '*|'	'*|"$_RC_CR"*) _sw=${_sw#?} ;; *) break ;; esac
    done
    while :; do
        case "$_sw" in *' '|*'	'|*"$_RC_CR") _sw=${_sw%?} ;; *) break ;; esac
    done
    eval "$2=\$_sw"
}

norm_heat_seat() {
    case "$(printf '%s' "${1:-off}" | tr 'A-Z' 'a-z')" in
        auto)  echo "auto" ;;
        6|7|8) echo "$1" ;;
        *)     echo "off" ;;
    esac
}

norm_vent_seat() {
    case "$(printf '%s' "${1:-off}" | tr 'A-Z' 'a-z')" in
        auto)  echo "auto" ;;
        3|4|5) echo "$1" ;;
        *)     echo "off" ;;
    esac
}

norm_vent_only() {
    case "$(printf '%s' "${1:-off}" | tr 'A-Z' 'a-z')" in
        smart|auto) echo "smart" ;;
        always|on|1) echo "always" ;;
        *) echo "off" ;;
    esac
}

norm_recirc() {
    case "$(printf '%s' "${1:-stock}" | tr 'A-Z' 'a-z')" in
        fresh|off|0) echo "fresh" ;;
        recirc|on|1) echo "recirc" ;;
        *) echo "stock" ;;
    esac
}

clamp_minutes() {
    _m=${1:-15}
    case "$_m" in ''|*[!0-9]*) _m=${2:-15} ;; esac
    [ "$_m" -lt 5 ] && _m=5
    [ "$_m" -gt 1440 ] && _m=1440
    echo "$_m"
}

clamp_fan() {
    _f=${1:-4}
    case "$_f" in ''|*[!0-9]*) _f=4 ;; esac
    [ "$_f" -lt 1 ] && _f=1
    [ "$_f" -gt 8 ] && _f=8
    echo "$_f"
}

load_conf() {
    RC_SEATS_HEAT="off"
    RC_SEATS_VENT="off"
    RC_VENT_ONLY="off"
    RC_VENT_FAN=4
    RC_RECIRC="stock"
    RC_MIN_MIN=15
    RC_MAX_MIN=15
    RC_LOG="off"

    # Seed from legacy marker files first so existing installs preserve all preferences
    if [ -f "$SEAT_FLAG" ]; then
        RC_SEATS_HEAT=$(norm_heat_seat "$(tr -d '\r\n ' < "$SEAT_FLAG" 2>/dev/null)")
    fi
    if [ -f "$EXT_FLAG" ]; then
        _efv=$(tr -d '\r\n ' < "$EXT_FLAG" 2>/dev/null)
        case "$_efv" in
            [1-9]|[1-9][0-9])
                _em=$(( (_efv + 1) * 15 ))
                [ "$_em" -gt 1440 ] && _em=1440
                RC_MIN_MIN=$_em
                RC_MAX_MIN=$_em
                ;;
        esac
    fi
    [ -f "$LOG_FLAG" ] && RC_LOG="on"

    if [ -f "$CONF" ]; then
        while IFS='=' read -r _k _v || [ -n "${_k:-}" ]; do
            strip_ws_into "${_k:-}" _k
            strip_ws_into "${_v:-}" _v
            case "$_k" in
                ''|'#'*) ;;
                seats_heat|seats) RC_SEATS_HEAT=$(norm_heat_seat "$_v") ;;
                seats_vent)       RC_SEATS_VENT=$(norm_vent_seat "$_v") ;;
                vent_only)        RC_VENT_ONLY=$(norm_vent_only "$_v") ;;
                vent_fan)         RC_VENT_FAN=$(clamp_fan "$_v") ;;
                recirc)           RC_RECIRC=$(norm_recirc "$_v") ;;
                min_min)          RC_MIN_MIN=$(clamp_minutes "$_v" 15) ;;
                max_min)          RC_MAX_MIN=$(clamp_minutes "$_v" 15) ;;
                log)
                    case "$(printf '%s' "$_v" | tr 'A-Z' 'a-z')" in
                        on|1|true) RC_LOG="on" ;;
                        *)         RC_LOG="off" ;;
                    esac
                    ;;
            esac
        done < "$CONF"
    fi
    [ "$RC_MAX_MIN" -lt "$RC_MIN_MIN" ] && RC_MAX_MIN=$RC_MIN_MIN
    return 0
}

derived_extend_cycles() {
    if [ "$RC_MAX_MIN" -gt 15 ]; then
        echo "$(( (RC_MAX_MIN - 1) / 15 ))"
    else
        echo "0"
    fi
}

AH_DRV_T1=10; AH_DRV_T2=5; AH_DRV_T3=0
AH_PAS_T1=10; AH_PAS_T2=5; AH_PAS_T3=0
AH_TW=10; AH_WHEEL="off"
AH_VT1=22; AH_VT2=26; AH_VT3=30

rc_clamp_heat_t() {
    _ht=${1:-0}
    case "$_ht" in
        -[0-9]|-[0-9][0-9]|[0-9]|[0-9][0-9]) ;;
        +[0-9]|+[0-9][0-9]) _ht=${_ht#+} ;;
        *) _ht=${2:-0} ;;
    esac
    [ "$_ht" -lt -25 ] && _ht=-25
    [ "$_ht" -gt 25 ] && _ht=25
    echo "$_ht"
}

rc_clamp_vent_t() {
    _vt=${1:-22}
    case "$_vt" in
        -[0-9]|-[0-9][0-9]|[0-9]|[0-9][0-9]|[0-9][0-9][0-9]) ;;
        +[0-9]|+[0-9][0-9]|+[0-9][0-9][0-9]) _vt=${_vt#+} ;;
        *) _vt=${2:-22} ;;
    esac
    [ "$_vt" -lt 10 ] && _vt=10
    [ "$_vt" -gt 40 ] && _vt=40
    echo "$_vt"
}

load_autoheat_thresholds() {
    AH_DRV_T1=10; AH_DRV_T2=5; AH_DRV_T3=0
    AH_PAS_T1=10; AH_PAS_T2=5; AH_PAS_T3=0
    AH_TW=10; AH_WHEEL="off"
    AH_VT1=22; AH_VT2=26; AH_VT3=30
    _hd1=0; _hd2=0; _hd3=0
    _hp1=0; _hp2=0; _hp3=0
    if [ -f "$BASE/autoheat.conf" ]; then
        while IFS='=' read -r _ak _av || [ -n "${_ak:-}" ]; do
            strip_ws_into "${_ak:-}" _ak
            strip_ws_into "${_av:-}" _av
            case "$_ak" in
                ''|'#'*) ;;
                wheel)
                    case "$(printf '%s' "$_av" | tr 'A-Z' 'a-z')" in
                        auto|on|1) AH_WHEEL="auto" ;;
                        *)         AH_WHEEL="off" ;;
                    esac ;;
                t_lvl1)
                    _tv=$(rc_clamp_heat_t "$_av" 10)
                    [ "$_hd1" = 0 ] && AH_DRV_T1=$_tv
                    [ "$_hp1" = 0 ] && AH_PAS_T1=$_tv ;;
                t_lvl2)
                    _tv=$(rc_clamp_heat_t "$_av" 5)
                    [ "$_hd2" = 0 ] && AH_DRV_T2=$_tv
                    [ "$_hp2" = 0 ] && AH_PAS_T2=$_tv ;;
                t_lvl3)
                    _tv=$(rc_clamp_heat_t "$_av" 0)
                    [ "$_hd3" = 0 ] && AH_DRV_T3=$_tv
                    [ "$_hp3" = 0 ] && AH_PAS_T3=$_tv ;;
                drv_t1)  AH_DRV_T1=$(rc_clamp_heat_t "$_av" 10); _hd1=1 ;;
                drv_t2)  AH_DRV_T2=$(rc_clamp_heat_t "$_av" 5);  _hd2=1 ;;
                drv_t3)  AH_DRV_T3=$(rc_clamp_heat_t "$_av" 0);  _hd3=1 ;;
                pas_t1)  AH_PAS_T1=$(rc_clamp_heat_t "$_av" 10); _hp1=1 ;;
                pas_t2)  AH_PAS_T2=$(rc_clamp_heat_t "$_av" 5);  _hp2=1 ;;
                pas_t3)  AH_PAS_T3=$(rc_clamp_heat_t "$_av" 0);  _hp3=1 ;;
                t_wheel) AH_TW=$(rc_clamp_heat_t "$_av" 10) ;;
                vent_t1) AH_VT1=$(rc_clamp_vent_t "$_av" 22) ;;
                vent_t2) AH_VT2=$(rc_clamp_vent_t "$_av" 26) ;;
                vent_t3) AH_VT3=$(rc_clamp_vent_t "$_av" 30) ;;
            esac
        done < "$BASE/autoheat.conf"
    fi
    [ "$AH_DRV_T2" -gt "$AH_DRV_T1" ] && AH_DRV_T2=$AH_DRV_T1
    [ "$AH_DRV_T3" -gt "$AH_DRV_T2" ] && AH_DRV_T3=$AH_DRV_T2
    [ "$AH_PAS_T2" -gt "$AH_PAS_T1" ] && AH_PAS_T2=$AH_PAS_T1
    [ "$AH_PAS_T3" -gt "$AH_PAS_T2" ] && AH_PAS_T3=$AH_PAS_T2
    _fh_max=$AH_DRV_T1
    [ "$AH_PAS_T1" -gt "$_fh_max" ] && _fh_max=$AH_PAS_T1
    _vmin=$((_fh_max + 2))
    [ "$_vmin" -lt 10 ] && _vmin=10
    [ "$_vmin" -gt 40 ] && _vmin=40
    [ "$AH_VT1" -lt "$_vmin" ] && AH_VT1=$_vmin
    [ "$AH_VT1" -gt 40 ] && AH_VT1=40
    [ "$AH_VT2" -lt "$AH_VT1" ] && AH_VT2=$AH_VT1
    [ "$AH_VT2" -gt 40 ] && AH_VT2=40
    [ "$AH_VT3" -lt "$AH_VT2" ] && AH_VT3=$AH_VT2
    [ "$AH_VT3" -gt 40 ] && AH_VT3=40
}

HAS_TEMP=0
TEMP_X10=0
PROBE_WHEEL_SEEN_ON=0
PROBE_TEMP_DESC="none"

parse_temp_c_to_x10() {
    _raw=${1:-}
    [ -n "$_raw" ] || return 1
    _neg=0
    case "$_raw" in
        -*) _neg=1; _raw=${_raw#-} ;;
        +*) _raw=${_raw#+} ;;
    esac
    case "$_raw" in
        *.*) _ip=${_raw%%.*}; _fp=${_raw#*.} ;;
        *)   _ip=$_raw; _fp="0" ;;
    esac
    [ -n "$_ip" ] || _ip="0"
    case "$_ip" in *[!0-9]*) return 1 ;; esac
    _fd=$(printf '%.1s' "${_fp}0")
    case "$_fd" in [0-9]) ;; *) return 1 ;; esac
    while :; do
        case "$_ip" in 0?*) _ip=${_ip#0} ;; *) break ;; esac
    done
    _abs=$(( _ip * 10 + _fd ))
    if [ "$_neg" = "1" ] && [ "$_abs" -gt 0 ]; then
        TEMP_X10=$(( -_abs ))
    else
        TEMP_X10=$_abs
    fi
    HAS_TEMP=1
    return 0
}

probe_outside_temp_x10() {
    HAS_TEMP=0
    TEMP_X10=0
    PROBE_WHEEL_SEEN_ON=0
    PROBE_TEMP_DESC="none"
    if [ -n "${IONIQAPP_SIM_TEMP_C:-}" ]; then
        if [ "${IONIQAPP_SIM_TEMP_C}" = "none" ]; then
            PROBE_TEMP_DESC="sim:none"
            return 0
        fi
        parse_temp_c_to_x10 "$IONIQAPP_SIM_TEMP_C" || true
        PROBE_TEMP_DESC="sim:${IONIQAPP_SIM_TEMP_C}"
        return 0
    fi
    _ah_sh="$BIN/ioniq-autoheat.sh"
    if [ ! -x "$_ah_sh" ] && [ -x "${0%/*}/ioniq-autoheat.sh" ]; then
        _ah_sh="${0%/*}/ioniq-autoheat.sh"
    fi
    [ -x "$_ah_sh" ] || return 0
    _pjson=$(/bin/sh "$_ah_sh" probe 2>/dev/null || echo "")
    case "$_pjson" in
        *'"wheel":{"seen":true,"on":true}'*) PROBE_WHEEL_SEEN_ON=1 ;;
    esac
    case "$_pjson" in
        *'"has_temp":true,"temp_c":'*)
            _tpart=${_pjson#*'"has_temp":true,"temp_c":'}
            _tval=${_tpart%%[,}]*}
            parse_temp_c_to_x10 "$_tval" || true
            PROBE_TEMP_DESC="can:${_tval}"
            case "$_pjson" in
                *'"has_31c":'*)
                    _dpart=${_pjson#*'"has_31c":'}
                    _dpart=${_dpart%%',"occupancy"'*}
                    PROBE_TEMP_DESC="can:${_tval}(has_31c:${_dpart})"
                    ;;
            esac
            ;;
        *'"frames":'*)
            _fpart=${_pjson#*'"frames":'}
            PROBE_TEMP_DESC="no_temp(frames:${_fpart%%[,}]*})"
            ;;
    esac
    return 0
}

save_conf() {
    mkdir -p "$BASE" 2>/dev/null || true
    [ "$RC_MAX_MIN" -lt "$RC_MIN_MIN" ] && RC_MAX_MIN=$RC_MIN_MIN
    _tmp="$CONF.tmp.$$"
    cat > "$_tmp" <<EOF
seats_heat=$RC_SEATS_HEAT
seats_vent=$RC_SEATS_VENT
vent_only=$RC_VENT_ONLY
vent_fan=$RC_VENT_FAN
recirc=$RC_RECIRC
min_min=$RC_MIN_MIN
max_min=$RC_MAX_MIN
log=$RC_LOG
EOF
    chmod 644 "$_tmp" 2>/dev/null || true
    smack_open "$_tmp"
    mv -f "$_tmp" "$CONF" 2>/dev/null || return 1
    smack_open "$CONF"

    # Keep legacy marker files in sync for status fast-path & backwards compatibility
    if [ "$RC_SEATS_HEAT" != "off" ]; then
        printf '%s\n' "$RC_SEATS_HEAT" > "$SEAT_FLAG"
        chmod 644 "$SEAT_FLAG" 2>/dev/null || true
        smack_open "$SEAT_FLAG"
    else
        rm -f "$SEAT_FLAG" 2>/dev/null || true
    fi
    _ext=$(derived_extend_cycles)
    if [ "$_ext" != "0" ]; then
        printf '%s\n' "$_ext" > "$EXT_FLAG"
        chmod 644 "$EXT_FLAG" 2>/dev/null || true
        smack_open "$EXT_FLAG"
    else
        rm -f "$EXT_FLAG" 2>/dev/null || true
    fi
    if [ "$RC_LOG" = "on" ]; then
        printf '1\n' > "$LOG_FLAG"
        chmod 644 "$LOG_FLAG" 2>/dev/null || true
        smack_open "$LOG_FLAG"
    else
        rm -f "$LOG_FLAG" 2>/dev/null || true
    fi
    return 0
}

seat_level() {
    load_conf
    echo "$RC_SEATS_HEAT"
}

extend_cycles() {
    load_conf
    derived_extend_cycles
}

log_enabled() {
    load_conf
    echo "$RC_LOG"
}

should_watch() {
    load_conf
    [ "$RC_LOG" = "on" ] || \
    [ "$RC_SEATS_HEAT" != "off" ] || \
    [ "$RC_SEATS_VENT" != "off" ] || \
    [ "$RC_VENT_ONLY" != "off" ] || \
    [ "$RC_RECIRC" != "stock" ] || \
    [ "$RC_MIN_MIN" != "15" ] || \
    [ "$RC_MAX_MIN" != "15" ]
}

ensure_busctl_stage() {
    rm -f "$RUNDIR/TmsRemoteApp" 2>/dev/null || true
    [ -x "$BUSCTL_STAGE" ] && return 0
    [ -x /usr/bin/busctl ] || return 1
    mkdir -p "$BUSCTL_DIR" 2>/dev/null || return 1
    cp -f /usr/bin/busctl "$BUSCTL_STAGE.tmp" 2>/dev/null || return 1
    chmod 755 "$BUSCTL_DIR" "$BUSCTL_STAGE.tmp" 2>/dev/null || true
    smack_open "$RUNDIR" "$BUSCTL_DIR" "$BUSCTL_STAGE.tmp"
    mv -f "$BUSCTL_STAGE.tmp" "$BUSCTL_STAGE" 2>/dev/null || return 1
    smack_open "$BUSCTL_STAGE"
    return 0
}

micom_call() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        log_rc "EXTEND (sim): busctl call com.lge.car.micom $*"
        return 0
    fi
    if ensure_busctl_stage; then
        "$BUSCTL_STAGE" call com.lge.car.micom "$@" >/dev/null 2>&1
    elif command -v busctl >/dev/null 2>&1; then
        busctl call com.lge.car.micom "$@" >/dev/null 2>&1
    else
        log_rc "EXTEND ERROR: busctl unavailable"
        return 1
    fi
    _mrc=$?
    [ "$_mrc" -ne 0 ] && log_rc "EXTEND WARN: busctl $* rc=$_mrc"
    return "$_mrc"
}

tmu_service_ctl() {
    _on=${1:-0}
    _svc=8
    [ "${2:-3}" = "2" ] && _svc=7
    micom_call /Tmu com.lge.car.micom.tmu SetTMUServiceControl ay 2 "$_svc" "$_on" || true
}

tmu_obc_wakeup() {
    _on=${1:-0}
    _gen=${2:-3}
    micom_call /Tmu com.lge.car.micom.tmu SetTMUOBCWakeUp ay 1 "$_on" || true
    if [ "$_gen" = "3" ]; then
        # Verified in micommanager_userspace XML (ayiii: canid, startbit, size, data) &
        # TmsRemoteApp::EV_MMCanOBCWakeup (MCAN_3GEN_HU_IG3_REQUEST 0x04F1, startbit=12, size=2, data=1/0).
        micom_call /Can com.lge.car.micom.can SetCANFixedMicomRecv ayiii 2 4 241 12 2 "$_on" || true
    fi
}

ccan_tx() {
    micom_call /Can com.lge.car.micom.can SetCCANMicomRecv ay 11 "$@" || true
    if [ "${IONIQAPP_MOCK:-0}" != "1" ] && [ -x "$BIN/ioniq-canlog.sh" ]; then
        /bin/sh "$BIN/ioniq-canlog.sh" mark "rclimate SetCCANMicomRecv $*" >/dev/null 2>&1 || true
    fi
}

# Check known HV SoC files if available; returns 0 (OK) when unknown or >= 20%, 1 when known 1..19%.
LAST_SOC=""
hv_soc_ok() {
    LAST_SOC=""
    for _sf in "${IONIQAPP_SOC_FILE:-}" /run/iap2bt/ev-soc; do
        [ -n "$_sf" ] && [ -f "$_sf" ] || continue
        _sv=$(tr -d '\r\n %' < "$_sf" 2>/dev/null)
        case "$_sv" in
            ''|*[!0-9]*) ;;
            *)
                if [ "$_sv" -gt 0 ] && [ "$_sv" -lt 20 ]; then
                    LAST_SOC="$_sv"
                    return 1
                fi
                return 0
                ;;
        esac
    done
    if [ -f /tmp/ioniq_panel/line ]; then
        _sv=$(sed -n 's/.*soc=\([0-9][0-9]*\).*/\1/p' /tmp/ioniq_panel/line 2>/dev/null | head -n 1)
        case "$_sv" in
            ''|*[!0-9]*) ;;
            *)
                if [ "$_sv" -gt 0 ] && [ "$_sv" -lt 20 ]; then
                    LAST_SOC="$_sv"
                    return 1
                fi
                ;;
        esac
    fi
    return 0
}

# Verify 3DHigh / 3DExtend platform before transmitting 3DHigh-only CAN 0x049F/0x04A0/0x04A2 frames.
# Refuse on 2D SecondeLow (CANService argv[2] == 0) or unknown platforms.
is_3dhigh_platform() {
    [ "${IONIQAPP_MOCK:-0}" = "1" ] && return 0
    _saw_cs=0
    for _pdir in /proc/[0-9]*; do
        [ -r "$_pdir/cmdline" ] || continue
        _a0=$(tr '\0' '\n' < "$_pdir/cmdline" 2>/dev/null | sed -n '1p')
        case "$_a0" in
            /run/*|/tmp/*) continue ;;
            */CANService|CANService)
                _saw_cs=1
                _a2=$(tr '\0' '\n' < "$_pdir/cmdline" 2>/dev/null | sed -n '3p')
                case "$_a2" in
                    2|3) return 0 ;;
                    0)   return 1 ;;
                esac
                ;;
        esac
    done
    if [ "$_saw_cs" = "0" ]; then
        for _p in $(pidof AppHomeScreen 2>/dev/null) $(pidof ApplicationManager 2>/dev/null); do
            _dt=$(tr '\0' '\n' < "/proc/$_p/cmdline" 2>/dev/null | sed -n 's/^-dt:\([0-9][0-9]*\)$/\1/p' | sed -n '1p')
            [ "$_dt" = "4" ] && return 0
        done
    fi
    return 1
}

# Closed-whitelist 3DHigh M-CAN TX (0x049F, 0x04A0, 0x04A1[d1-only], 0x04A2, 0x04CA) via micommanager
# SetCANMicomRecv (serialized by micommanager_userspace), with atomic /dev/ttyS1 UART fallback if busctl is absent.
tx_mcan11() {
    _hi=$1; _lo=$2; shift 2
    case "$_hi:$_lo" in
        4:159|4:160|4:162|4:202) ;;
        4:161)
            # 0x04A1 shares d0/d3 with side windows: strictly permit rear-window defogger d1 ONLY!
            if [ "${1:-}" != "255" ] || [ "${3:-}" != "255" ] || [ "${4:-}" != "255" ] || \
               [ "${5:-}" != "255" ] || [ "${6:-}" != "255" ] || [ "${7:-}" != "255" ] || [ "${8:-}" != "255" ]; then
                log_rc "CAN REFUSED: 0x04A1 non-defogger byte pattern ($*)"
                return 1
            fi
            ;;
        *) log_rc "CAN REFUSED: non-whitelisted ID $_hi:$_lo"; return 1 ;;
    esac
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        log_rc "CAN (sim): TX [$_hi $_lo 8] $*"
        return 0
    fi
    if ! is_3dhigh_platform; then
        log_rc "CAN REFUSED: non-3DHigh or unknown platform ([$_hi $_lo] TX blocked)"
        return 1
    fi
    if micom_call /Can com.lge.car.micom.can SetCANMicomRecv ay 11 "$_hi" "$_lo" 8 "$@"; then
        log_rc "CAN: sent [$_hi $_lo 8] $*"
        [ -x "$BIN/ioniq-canlog.sh" ] && /bin/sh "$BIN/ioniq-canlog.sh" mark "rclimate TX [$_hi $_lo 8] $*" >/dev/null 2>&1 || true
        return 0
    fi
    if [ -c "$TTY" ]; then
        x=0
        seq=""
        for b in 170 4 0 11 "$_hi" "$_lo" 8 "$@"; do
            x=$((x ^ b))
            seq="$seq$(printf '\\%03o' "$b")"
        done
        seq="$seq$(printf '\\%03o' "$x")"
        printf "$seq" > "$TTY" 2>/dev/null || { log_rc "CAN ERROR: write to $TTY failed"; return 1; }
        log_rc "CAN (uart): sent [$_hi $_lo 8] $*"
        [ -x "$BIN/ioniq-canlog.sh" ] && /bin/sh "$BIN/ioniq-canlog.sh" mark "rclimate UART [$_hi $_lo 8] $*" >/dev/null 2>&1 || true
        return 0
    fi
    return 1
}

tx4a2() {
    tx_mcan11 4 162 "$@"
}

wheel_pulse() {
    tx_mcan11 4 202 255 255 255 255 255 255 127 255 || true
    sleep_pulse
    tx_mcan11 4 202 255 255 255 255 255 255 63 255 || true
}

# Send 0x04A2 front seat state (3..5 = Vent Low/Med/High, 6..8 = Heat Low/Med/High, or raw:<dec>) + 0xFF button release
seats_apply_state() {
    _st=${1:-off}
    case "$_st" in
        3) byte=51 ;;  # 0x33 (Vent Low)
        4) byte=68 ;;  # 0x44 (Vent Med)
        5) byte=85 ;;  # 0x55 (Vent High)
        6) byte=102 ;; # 0x66 (Heat Low)
        7) byte=119 ;; # 0x77 (Heat Med)
        8) byte=136 ;; # 0x88 (Heat High)
        raw:*)
            byte=${_st#raw:}
            case "$byte" in ''|*[!0-9]*) return 1 ;; esac
            if [ "$byte" -lt 0 ] || [ "$byte" -ge 255 ]; then
                return 1
            fi
            ;;
        *) return 1 ;;
    esac
    tx4a2 255 255 255 255 "$byte" 255 255 255 || true
    sleep_seat_pulse
    tx4a2 255 255 255 255 255 255 255 255 || true
    sleep_s 2
    tx4a2 255 255 255 255 "$byte" 255 255 255 || true
    sleep_seat_pulse
    tx4a2 255 255 255 255 255 255 255 255 || true
    if _spj=$(read_hvac_probe_json 2>/dev/null) && [ -n "$_spj" ]; then
        _ss=${_spj#*'"seats":['}
        if [ "$_ss" != "$_spj" ]; then
            _ss=${_ss%%']'*}
            log_rc "SEATS READBACK (after 0x04A2 d4=$byte): [$_ss]"
        fi
    fi
}

seats_neutral() {
    # Explicit state 2 (0x22 = Front Driver & Passenger Seat OFF) followed by neutral 0xFF release
    tx4a2 255 255 255 255 34 255 255 255 || true
    sleep_seat_pulse
    tx4a2 255 255 255 255 255 255 255 255 || true
}

autoheat_watcher_running() {
    _apgf="$RUNDIR/autoheat.pgid"
    [ -f "$_apgf" ] || return 1
    _ap=$(tr -d '\r\n ' < "$_apgf" 2>/dev/null || echo "")
    case "$_ap" in ''|*[!0-9]*) return 1 ;; esac
    [ "${IONIQAPP_MOCK:-0}" = "1" ] && return 0
    kill -0 "$_ap" 2>/dev/null || return 1
    return 0
}

# On Vehicle ON (IGN/ACC/READY), preserve (0xF nibble) any front seat that ioniq-autoheat
# activated or preserved for the new ignition cycle (#24, reported by @MMMZZZZ).
seats_neutral_vehicle_on() {
    _isf="$RUNDIR/autoheat.ign_seats"
    _ah_drv=0
    _ah_pas=0
    if autoheat_watcher_running || [ -f "$_isf" ]; then
        _iw=0
        while [ "$_iw" -lt 8 ]; do
            if [ -f "$_isf" ] && grep -q '^pending=0$' "$_isf" 2>/dev/null; then
                break
            fi
            autoheat_watcher_running || break
            sleep_s 1
            _iw=$((_iw + 1))
        done
    fi
    if [ -f "$_isf" ]; then
        while IFS='=' read -r _ik _iv || [ -n "${_ik:-}" ]; do
            strip_ws_into "${_ik:-}" _ik
            strip_ws_into "${_iv:-}" _iv
            case "$_ik:$_iv" in
                drv:1) _ah_drv=1 ;;
                pas:1) _ah_pas=1 ;;
            esac
        done < "$_isf"
    elif [ -f "$RUNDIR/autoheat.last" ]; then
        _al=$(cat "$RUNDIR/autoheat.last" 2>/dev/null || echo "")
        case "$_al" in *"Drv L"*|*"Drv:V"*) _ah_drv=1 ;; esac
        case "$_al" in *"Pas L"*|*"Pas:V"*) _ah_pas=1 ;; esac
    fi

    if [ "$_ah_drv" = "1" ] && [ "$_ah_pas" = "1" ]; then
        log_rc "SEATS: vehicle ON -> keeping both front seats set by autoheat (0xFF)"
        return 0
    elif [ "$_ah_drv" = "1" ]; then
        # 0xF2 = 242: driver untouched (0xF), passenger OFF (0x2)
        log_rc "SEATS: vehicle ON -> passenger OFF, keeping driver seat set by autoheat (0xF2)"
        tx4a2 255 255 255 255 242 255 255 255 || true
        sleep_seat_pulse
        tx4a2 255 255 255 255 255 255 255 255 || true
    elif [ "$_ah_pas" = "1" ]; then
        # 0x2F = 47: driver OFF (0x2), passenger untouched (0xF)
        log_rc "SEATS: vehicle ON -> driver OFF, keeping passenger seat set by autoheat (0x2F)"
        tx4a2 255 255 255 255 47 255 255 255 || true
        sleep_seat_pulse
        tx4a2 255 255 255 255 255 255 255 255 || true
    else
        log_rc "SEATS: vehicle ON -> neutral frame"
        seats_neutral
    fi
}

# Neutral GEN3 0x039B target temperature byte d[1] = (target_C - 14.0) * 2, clamped to 7..25
# (17.5..26.5 C; 0x06 = 17.0 C LO Max Cool, 0x1A = 27.0 C HI Max Heat).
# Note: 0x039B has no A/C-off or Vent-Only bit in Hyundai's C-CAN protocol, so d[1] ONLY prevents
# latching LO/HI while airCtrl=1 holds IGN3 closed; actual A/C OFF & HEAT OFF are commanded via
# M-CAN 0x049F (AUTO OFF d4=0x3F + A/C OFF d5=0x3F) and 0x04A0 (HEAT OFF d2=0xF7) and verified
# on CAN 0x382 (DATC_AcDisp / DATC_AutoDisp) (#24).
vent_only_target_d1() {
    if [ "$HAS_TEMP" != "1" ]; then
        echo 12
        return 0
    fi
    if [ "$TEMP_X10" -le 175 ]; then
        echo 7
    elif [ "$TEMP_X10" -ge 265 ]; then
        echo 25
    else
        _tv=$(( ((TEMP_X10 * 2 + 5) / 10) - 28 ))
        [ "$_tv" -lt 7 ] && _tv=7
        [ "$_tv" -gt 25 ] && _tv=25
        echo "$_tv"
    fi
}

update_vent_only_tmu11_frames() {
    _vd1=${1:-12}
    [ "$EXT_GEN" = "3" ] || return 0
    _vb0=16
    if [ "$((EXT_B0 & 64))" -ne 0 ]; then
        _vb0=80
    fi
    EXT_START_FRAME="$EXT_HI $EXT_LO 8 $_vb0 $_vd1 0 0 0 3 16 0"
    EXT_HOLD_FRAME="$EXT_HI $EXT_LO 8 $_vb0 $_vd1 0 0 0 0 0 0"
}

read_hvac_probe_json() {
    if [ -n "${IONIQAPP_SIM_PROBE_JSON:-}" ]; then
        printf '%s\n' "$IONIQAPP_SIM_PROBE_JSON"
        return 0
    fi
    [ "${IONIQAPP_MOCK:-0}" = "1" ] && return 1
    _ah_sh="$BIN/ioniq-autoheat.sh"
    if [ ! -x "$_ah_sh" ] && [ -x "${0%/*}/ioniq-autoheat.sh" ]; then
        _ah_sh="${0%/*}/ioniq-autoheat.sh"
    fi
    [ -x "$_ah_sh" ] || return 1
    /bin/sh "$_ah_sh" probe 2>/dev/null || return 1
}

# Read back live 0x380/0x382/0x384 DATC state after Vent-Only override; if DATC still reports
# A/C ON (0x382 DATC_AcDisp == 1), execute 1 bounded retry of AUTO OFF + A/C OFF + HEAT OFF (#24).
verify_vent_only_hvac_readback() {
    sleep_s 2
    _pj=$(read_hvac_probe_json) || return 0
    [ -n "$_pj" ] || return 0
    _hv=${_pj#*'"hvac":{'}
    [ "$_hv" != "$_pj" ] && _hv=${_hv%%'}'*} || _hv=""
    [ -n "$_hv" ] && log_rc "HVAC READBACK: {$_hv}"
    case "$_hv" in
        *'"ac_seen":true,"ac":true'*)
            log_rc "HVAC RETRY: DATC 0x382 still reports A/C=ON -> escalating TMU11 hold to 26.5 C (d1=25) and re-pulsing AUTO OFF (0x049F d4=63) + A/C OFF (0x049F d5=63) + HEAT OFF (0x04A0 d2=247)"
            if [ "$EXT_GEN" = "3" ]; then
                update_vent_only_tmu11_frames 25
                # shellcheck disable=SC2086
                ccan_tx $EXT_HOLD_FRAME
                sleep_pulse
            fi
            tx_mcan11 4 160 25 255 255 255 255 255 25 255 || true
            sleep_pulse
            tx_mcan11 4 160 255 255 255 255 255 255 255 255 || true
            sleep_pulse
            tx_mcan11 4 159 255 255 255 255 63 255 255 255 || true
            sleep_pulse
            tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
            sleep_pulse
            tx_mcan11 4 159 255 255 255 255 255 63 255 255 || true
            sleep_pulse
            tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
            sleep_pulse
            tx_mcan11 4 160 255 255 247 255 255 255 255 255 || true
            sleep_pulse
            tx_mcan11 4 160 255 255 255 255 255 255 255 255 || true
            sleep_s 2
            _pj2=$(read_hvac_probe_json || echo "")
            _hv2=${_pj2#*'"hvac":{'}
            if [ "$_hv2" != "$_pj2" ]; then
                _hv2=${_hv2%%'}'*}
                log_rc "HVAC READBACK (after retry): {$_hv2}"
            fi
            ;;
    esac
}

# AppHomeScreen 3DHigh HVAC overrides (verified in AppClimateModel::mmusSetUSMCANMicomRecv3DHigh):
#   - AUTO OFF:                0x049F d[4] = 0x3F (63)
#   - Manual blower step 1..8: 0x049F d[1] = ((fan + 1) << 4) | 0x0F
#   - A/C OFF:                 0x049F d[5] = 0x3F (63)
#   - HEAT OFF:                0x04A0 d[2] = 0xF7 (247)
#   - Fresh Air (Recirc OFF):  0x049F d[4] = 0xF3 (243)
#   - Recirculation ON:        0x049F d[4] = 0xF7 (247)
apply_vent_only_hvac() {
    _cyc=${1:-1}
    _fan=$(clamp_fan "$RC_VENT_FAN")
    _d1=$(( ((_fan + 1) * 16) + 15 ))
    _vd1=$(vent_only_target_d1)
    _vc_str="$((14 + _vd1 / 2)).$(( (_vd1 % 2) * 5 ))"
    log_rc "HVAC: applying Vent-Only (AUTO=OFF, A/C=OFF, HEAT=OFF, blower=$_fan, intake=Fresh, tmu11_neutral=${_vc_str} C [d1=$_vd1], from_max_heat=$SMART_FROM_MAX_HEAT, cycle=$_cyc)"
    if [ "$_cyc" = "1" ] && [ "$EXT_GEN" = "3" ]; then
        # Replace TmsRemoteApp's latched C-CAN TMU11 [03 9b] periodic frame in Micom
        # (e.g. 10 1a 00 01 = 27.0 C HI + Front Defrost) so LO/HI & Defrost are cleared (#24).
        update_vent_only_tmu11_frames "$_vd1"
        log_rc "HVAC: replacing C-CAN TMU11 [03 9b] with non-LO/HI neutral ${_vc_str} C (d1=$_vd1, defrost=0)"
        # shellcheck disable=SC2086
        ccan_tx $EXT_START_FRAME
        sleep_s 3
        # shellcheck disable=SC2086
        ccan_tx $EXT_HOLD_FRAME
        sleep_pulse
    fi
    if [ "$SMART_FROM_MAX_HEAT" = "1" ]; then
        # Cancel Front Windshield Defrost -> Face+Feet airflow (0x049F d3 = 0x2F = 47)
        tx_mcan11 4 159 255 255 255 47 255 255 255 255 || true
        sleep_pulse
        tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
        sleep_pulse
        # Align Driver & Passenger M-CAN setpoint with non-LO/HI neutral _vd1
        tx_mcan11 4 160 "$_vd1" 255 255 255 255 255 "$_vd1" 255 || true
        sleep_pulse
        tx_mcan11 4 160 255 255 255 255 255 255 255 255 || true
        sleep_pulse
        # Turn Rear Window Defogger OFF (0x04A1 d1 = 0x3F = 63)
        tx_mcan11 4 161 255 63 255 255 255 255 255 255 || true
        sleep_pulse
        tx_mcan11 4 161 255 255 255 255 255 255 255 255 || true
        sleep_pulse
        # Toggle Heated Steering Wheel OFF on Cycle 1 if RemoteServiceSendHeating[1] enabled it
        if [ "$_cyc" = "1" ]; then
            case "$MAX_HEAT_H:$STRG_WHL_ON" in
                3:*|4:*|*:1)
                    log_rc "WHEEL: Smart Vent-Only cancelling Max Heating steering wheel heater (0x04CA)"
                    wheel_pulse
                    STRG_WHL_ON=0
                    ;;
            esac
        fi
    fi
    # 0. Explicit AUTO OFF (0x049F d4 = 0x3F = 63) so DATC does not re-engage A/C or PTC heat in AUTO
    tx_mcan11 4 159 255 255 255 255 63 255 255 255 || true
    sleep_pulse
    tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
    sleep_pulse
    # 1. Manual blower step
    tx_mcan11 4 159 255 "$_d1" 255 255 255 255 255 255 || true
    sleep_pulse
    tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
    sleep_pulse
    # 2. A/C compressor OFF (0x049F d5 = 0x3F = 63)
    tx_mcan11 4 159 255 255 255 255 255 63 255 255 || true
    sleep_pulse
    tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
    sleep_pulse
    # 3. PTC Heater OFF (0x04A0 d2 = 0xF7 = 247)
    tx_mcan11 4 160 255 255 247 255 255 255 255 255 || true
    sleep_pulse
    tx_mcan11 4 160 255 255 255 255 255 255 255 255 || true
    sleep_pulse
    # 4. Fresh Air intake (unless user explicitly forced recirc=recirc)
    _intake_b=243
    [ "$RC_RECIRC" = "recirc" ] && _intake_b=247
    tx_mcan11 4 159 255 255 255 255 "$_intake_b" 255 255 255 || true
    sleep_pulse
    tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
    verify_vent_only_hvac_readback
}

apply_recirc_override() {
    case "$RC_RECIRC" in
        fresh)  _ib=243; _lbl="Fresh Air" ;;
        recirc) _ib=247; _lbl="Recirculate" ;;
        *)      return 0 ;;
    esac
    log_rc "HVAC: applying air-intake override ($_lbl)"
    tx_mcan11 4 159 255 255 255 255 "$_ib" 255 255 255 || true
    sleep_pulse
    tx_mcan11 4 159 255 255 255 255 255 255 255 255 || true
}

extract_field() {
    printf '%s\n' "$2" | sed -n "s/.*[ ,:]$1\[\([0-9a-fA-F]*\)\].*/\1/p"
}

P_HI=0; P_LO=0; P_B0=0; P_D5=0; P_D6=0; P_FRAME=""; P_HOLD_FALLBACK=""
parse_tmu11_line() {
    _rest=${1#*'TMU11 ['}
    [ "$_rest" = "$1" ] && return 1
    _idpart=${_rest%%']'*}
    _after=${_rest#*'][8] '}
    [ "$_after" = "$_rest" ] && return 1
    set -- $_idpart $_after
    [ $# -ge 10 ] || return 1
    _hi=$1; _lo=$2
    _b0=$3; _b1=$4; _b2=$5; _b3=$6; _b4=$7; _b5=$8; _b6=$9; _b7=${10}
    for _hx in "$_hi" "$_lo" "$_b0" "$_b1" "$_b2" "$_b3" "$_b4" "$_b5" "$_b6" "$_b7"; do
        case "$_hx" in ''|*[!0-9a-fA-F]*) return 1 ;; esac
    done
    P_HI=$((0x$_hi)); P_LO=$((0x$_lo))
    P_B0=$((0x$_b0)); _d1=$((0x$_b1)); _d2=$((0x$_b2)); _d3=$((0x$_b3))
    _d4=$((0x$_b4)); _d5=$((0x$_b5)); _d6=$((0x$_b6)); _d7=$((0x$_b7))
    P_D5=$_d5; P_D6=$_d6
    P_FRAME="$P_HI $P_LO 8 $P_B0 $_d1 $_d2 $_d3 $_d4 $_d5 $_d6 $_d7"
    P_HOLD_FALLBACK="$P_HI $P_LO 8 $P_B0 $_d1 $_d2 $_d3 $_d4 0 0 $_d7"
    return 0
}

# In-memory watcher state (persists across loop ticks and Linux suspend-to-RAM)
ST_MEM="idle"
ST_SENT_TS=0
SEAT_SESSION=0
SEAT_TARGET="off"
WANT_WHEEL=0
WHEEL_SESSION=0
HVAC_OVERRIDE_WANT="none" # none | vent_only | recirc_only
HVAC_OVERRIDE_APPLIED=0
SMART_FROM_MAX_HEAT=0
MAX_HEAT_H=0
STRG_WHL_ON=0
REQ_SEEN=0
REQ_NEED_TEMP=0
REQ_IS_HEAT=0
REQ_SD="0"; REQ_SA="0"; REQ_SL="0"; REQ_SR="0"
REQ_H="0"; REQ_DF="0"; REQ_TV="10"; REQ_TV_NUM=16
SESSION_START_TS=0
LAST_BLOWER_STEP=0
EXT_REM=0
EXT_NUM=0
EXT_ACTIVE=0
EXT_GEN=3
EXT_HI=3
EXT_LO=155
EXT_B0=16
EXT_START_FRAME=""
EXT_HOLD_FRAME=""
TMU11_START_SEEN=0
TMU11_HOLD_SEEN=0
WANT_DOORSTATE_ACT=0
IGN3_WAS_ON=0
DOOR_OPEN=0
CAR_UNLOCKED=0
CAR_ON=0
CYCLE_START_TS=0
EXT_LAUNCH_TS=0
EXT_DEADLINE=0
WANT_EXT_LAUNCH=0
LAUNCH_ABORTED=0
NO_TX=0
IN_LAUNCH=0

# Cleanly stop an active Cycle-1 or extended Bluelink HVAC cycle using TmsRemoteApp's verified stop sequence
remote_hvac_stop() {
    _why=${1:-max_duration}
    log_rc "DURATION: stopping remote climate ($_why)"
    tmu_service_ctl 1 "$EXT_GEN"
    tmu_obc_wakeup 1 "$EXT_GEN"
    sleep_s 1
    if [ "$EXT_GEN" = "3" ]; then
        ccan_tx "$EXT_HI" "$EXT_LO" 8 0 0 0 1 0 3 20 0
        sleep_s 1
    fi
    ccan_tx "$EXT_HI" "$EXT_LO" 8 0 0 0 0 0 0 0 0
    tmu_obc_wakeup 0 "$EXT_GEN"
    if [ "$ST_MEM" = "sent" ]; then
        log_rc "SEATS: duration limit ($_why) -> neutral OFF frame"
        seats_neutral
        ST_MEM="idle"
        ST_SENT_TS=0
        echo "idle" > "$ST"
        rm -f "$ST_TS" 2>/dev/null || true
    fi
    SEAT_SESSION=0
    SEAT_TARGET="off"
    WANT_WHEEL=0
    WHEEL_SESSION=0
    HVAC_OVERRIDE_WANT="none"
    HVAC_OVERRIDE_APPLIED=0
    clear_pending_req
    SESSION_START_TS=0
    tmu_service_ctl 0 "$EXT_GEN"
    EXT_ACTIVE=0
    EXT_REM=0
    EXT_DEADLINE=0
    EXT_LAUNCH_TS=0
    WANT_EXT_LAUNCH=0
    LAUNCH_ABORTED=1
    rm -f "$EXT_ACTF" 2>/dev/null || true
}

extend_cancel() {
    _why=${1:-abort}
    _veh_on=${2:-0}
    log_rc "EXTEND: cancelling extended cycle $EXT_NUM ($_why)"
    tmu_obc_wakeup 0 "$EXT_GEN"
    if [ "$EXT_GEN" = "3" ]; then
        ccan_tx "$EXT_HI" "$EXT_LO" 8 0 0 0 0 0 0 4 0
        sleep_s 1
    fi
    ccan_tx "$EXT_HI" "$EXT_LO" 8 0 0 0 0 0 0 0 0
    if [ "$ST_MEM" = "sent" ]; then
        if [ "$_veh_on" = "1" ]; then
            seats_neutral_vehicle_on
        else
            log_rc "SEATS: extended cycle cancelled ($_why) -> neutral frame"
            seats_neutral
        fi
        ST_MEM="idle"
        ST_SENT_TS=0
        echo "idle" > "$ST"
        rm -f "$ST_TS" 2>/dev/null || true
    fi
    SEAT_SESSION=0
    SEAT_TARGET="off"
    WANT_WHEEL=0
    WHEEL_SESSION=0
    HVAC_OVERRIDE_WANT="none"
    HVAC_OVERRIDE_APPLIED=0
    clear_pending_req
    SESSION_START_TS=0
    tmu_service_ctl 0 "$EXT_GEN"
    EXT_ACTIVE=0
    EXT_REM=0
    EXT_DEADLINE=0
    EXT_LAUNCH_TS=0
    WANT_EXT_LAUNCH=0
    LAUNCH_ABORTED=1
    rm -f "$EXT_ACTF" 2>/dev/null || true
}

cancel_external_active() {
    [ -f "$EXT_ACTF" ] || return 0
    _act=$(cat "$EXT_ACTF" 2>/dev/null || echo "")
    rm -f "$EXT_ACTF" 2>/dev/null || true
    set -- $_act
    _g=${1:-3}; _h=${2:-3}; _l=${3:-155}
    log_rc "EXTEND: user reduced duration while extended cycle active -> sending cancel & neutral"
    tmu_obc_wakeup 0 "$_g"
    if [ "$_g" = "3" ]; then
        ccan_tx "$_h" "$_l" 8 0 0 0 0 0 0 4 0
        sleep_s 1
    fi
    ccan_tx "$_h" "$_l" 8 0 0 0 0 0 0 0 0
    if [ "$(cat "$ST" 2>/dev/null || echo idle)" = "sent" ]; then
        seats_neutral
        echo "idle" > "$ST"
    fi
    tmu_service_ctl 0 "$_g"
}

clear_pending_req() {
    REQ_SEEN=0
    REQ_NEED_TEMP=0
    rm -f "$REQF" 2>/dev/null || true
}

save_pending_req() {
    printf '%s %s %s %s %s %s %s %s %s %s %s %s %s %s\n' \
        "$REQ_SEEN" "$REQ_NEED_TEMP" "$HAS_TEMP" "$REQ_IS_HEAT" \
        "${REQ_SD:-0}" "${REQ_SA:-0}" "${REQ_SL:-0}" "${REQ_SR:-0}" \
        "${REQ_H:-0}" "${REQ_DF:-0}" "${REQ_TV:-10}" "$REQ_TV_NUM" \
        "$HVAC_OVERRIDE_WANT" "$SEAT_TARGET" > "$REQF" 2>/dev/null || true
}

load_pending_req() {
    [ -f "$REQF" ] || return 0
    _rq=$(cat "$REQF" 2>/dev/null || echo "")
    [ -n "$_rq" ] || return 0
    set -- $_rq
    [ $# -ge 14 ] || return 0
    REQ_SEEN=$1; REQ_NEED_TEMP=$2; HAS_TEMP=$3; REQ_IS_HEAT=$4
    REQ_SD=$5; REQ_SA=$6; REQ_SL=$7; REQ_SR=$8
    REQ_H=$9; REQ_DF=${10}; REQ_TV=${11}; REQ_TV_NUM=${12}
    HVAC_OVERRIDE_WANT=${13}; SEAT_TARGET=${14}
}

cabin_target_settled() {
    # In manual Vent-Only mode there is no closed-loop thermostat target; run until max_min.
    [ "$HVAC_OVERRIDE_APPLIED" = "1" ] && [ "$HVAC_OVERRIDE_WANT" = "vent_only" ] && return 1
    # Check live DATC AUTO blower taper (1..2 = cabin reached steady-state target temperature)
    if [ -n "${IONIQAPP_SIM_BLOWER:-}" ]; then
        case "$IONIQAPP_SIM_BLOWER" in 1|2) return 0 ;; *) return 1 ;; esac
    fi
    if [ "$LAST_BLOWER_STEP" -ge 1 ] && [ "$LAST_BLOWER_STEP" -le 2 ]; then
        return 0
    fi
    return 1
}

evaluate_remote_request() {
    _ev_src=${1:-request}
    load_conf
    sd=$REQ_SD; sa=$REQ_SA; sl=$REQ_SL; sr=$REQ_SR
    h=$REQ_H; df=$REQ_DF; tv=$REQ_TV; tv_num=$REQ_TV_NUM
    _is_heat_req=$REQ_IS_HEAT

    REQ_NEED_TEMP=0
    if [ "$RC_SEATS_HEAT" = "auto" ] || [ "$RC_SEATS_VENT" = "auto" ] || \
       { [ "$RC_VENT_ONLY" = "smart" ] && [ "$_is_heat_req" = "1" ]; }; then
        REQ_NEED_TEMP=1
        load_autoheat_thresholds
        probe_outside_temp_x10
    fi

    # 1. Decide HVAC override (Vent-Only vs Recirculation override)
    HVAC_OVERRIDE_WANT="none"
    SMART_FROM_MAX_HEAT=0
    MAX_HEAT_H="${h:-0}"
    if [ "$RC_VENT_ONLY" = "always" ] && [ "${df:-0}" = "0" ]; then
        HVAC_OVERRIDE_WANT="vent_only"
    elif [ "$RC_VENT_ONLY" = "smart" ]; then
        # Smart Vent-Only (#24):
        #   - Normal Bluelink starts (_is_heat_req=0, tv_num > 6) => normal A/C cooling / heating (no change)
        #   - Max Cooling over Bluelink (tv_num <= 6, LO / 17.0 C) => max cooling (no change)
        #   - Max Heating over Bluelink (_is_heat_req=1) => Vent-Only if outside temp >= Seat Cool Low (AH_VT1),
        #     else Max Heating (no change)
        if [ "$_is_heat_req" = "1" ]; then
            if [ "$HAS_TEMP" = "1" ] && [ "$TEMP_X10" -ge $((AH_VT1 * 10)) ]; then
                HVAC_OVERRIDE_WANT="vent_only"
                SMART_FROM_MAX_HEAT=1
                [ "$NO_TX" = "0" ] && log_rc "HVAC: Smart Vent-Only triggered on Max Heating [$_ev_src] (temp_x10=$TEMP_X10 >= $((AH_VT1 * 10)), $PROBE_TEMP_DESC)"
            elif [ "$HAS_TEMP" = "1" ]; then
                [ "$NO_TX" = "0" ] && log_rc "HVAC: Smart Vent-Only kept Max Heating [$_ev_src] (temp_x10=$TEMP_X10 < $((AH_VT1 * 10)) threshold, $PROBE_TEMP_DESC)"
            else
                [ "$NO_TX" = "0" ] && log_rc "HVAC: Smart Vent-Only waiting/kept Max Heating [$_ev_src] (outside temp unavailable, $PROBE_TEMP_DESC)"
            fi
        fi
        if [ "$HVAC_OVERRIDE_WANT" = "none" ] && [ "$RC_RECIRC" != "stock" ]; then
            HVAC_OVERRIDE_WANT="recirc_only"
        fi
    elif [ "$RC_RECIRC" != "stock" ]; then
        HVAC_OVERRIDE_WANT="recirc_only"
    fi

    # 2. Decide Front Seat Heating vs Front Seat Ventilation (+ optional Steering Wheel)
    SEAT_TARGET="off"
    WANT_WHEEL=0
    if [ "${sd:-0}${sa:-0}${sl:-0}${sr:-0}" != "0000" ]; then
        [ "$NO_TX" = "0" ] && log_rc "SEATS: Bluelink requested seats ($sd $sa $sl $sr) - leaving to car"
    elif [ "$RC_SEATS_HEAT" = "auto" ] || [ "$RC_SEATS_VENT" = "auto" ]; then
        if [ "$HAS_TEMP" = "1" ]; then
            if [ "$TEMP_X10" -lt $((AH_DRV_T3 * 10)) ]; then drv_nib=8
            elif [ "$TEMP_X10" -lt $((AH_DRV_T2 * 10)) ]; then drv_nib=7
            elif [ "$TEMP_X10" -lt $((AH_DRV_T1 * 10)) ]; then drv_nib=6
            else drv_nib=15; fi

            if [ "$TEMP_X10" -lt $((AH_PAS_T3 * 10)) ]; then pas_nib=8
            elif [ "$TEMP_X10" -lt $((AH_PAS_T2 * 10)) ]; then pas_nib=7
            elif [ "$TEMP_X10" -lt $((AH_PAS_T1 * 10)) ]; then pas_nib=6
            else pas_nib=15; fi

            if [ "$RC_SEATS_HEAT" = "auto" ] && [ "$HVAC_OVERRIDE_WANT" != "vent_only" ] && \
               [ "$AH_WHEEL" = "auto" ] && [ "$TEMP_X10" -lt $((AH_TW * 10)) ] && [ "$PROBE_WHEEL_SEEN_ON" = "0" ]; then
                WANT_WHEEL=1
            fi

            if [ "$RC_SEATS_HEAT" = "auto" ] && [ "$HVAC_OVERRIDE_WANT" != "vent_only" ] && \
               { [ "$drv_nib" != "15" ] || [ "$pas_nib" != "15" ]; }; then
                SEAT_TARGET="raw:$(( drv_nib * 16 + pas_nib ))"
                [ "$NO_TX" = "0" ] && log_rc "SEATS: auto heat (temp_x10=$TEMP_X10 drv=$drv_nib pas=$pas_nib) -> arming $SEAT_TARGET"
            elif [ "$RC_SEATS_VENT" = "auto" ] && \
                 { [ "$_is_heat_req" = "0" ] || [ "$HVAC_OVERRIDE_WANT" = "vent_only" ]; } && \
                 [ "$TEMP_X10" -ge $((AH_VT1 * 10)) ]; then
                if [ "$TEMP_X10" -ge $((AH_VT3 * 10)) ]; then SEAT_TARGET="5"
                elif [ "$TEMP_X10" -ge $((AH_VT2 * 10)) ]; then SEAT_TARGET="4"
                else SEAT_TARGET="3"; fi
                [ "$NO_TX" = "0" ] && log_rc "SEATS: auto vent (temp_x10=$TEMP_X10) -> arming front seat ventilation level $SEAT_TARGET"
            elif [ "$HVAC_OVERRIDE_WANT" = "vent_only" ]; then
                case "$RC_SEATS_VENT" in
                    3|4|5)
                        SEAT_TARGET="$RC_SEATS_VENT"
                        [ "$NO_TX" = "0" ] && log_rc "SEATS: Vent-Only climate -> arming front seat ventilation level $SEAT_TARGET"
                        ;;
                    *)
                        [ "$NO_TX" = "0" ] && log_rc "SEATS: auto deadband (temp_x10=$TEMP_X10) -> seats left off"
                        ;;
                esac
            elif [ "$_is_heat_req" = "1" ]; then
                case "$RC_SEATS_HEAT" in
                    6|7|8)
                        SEAT_TARGET="$RC_SEATS_HEAT"
                        [ "$NO_TX" = "0" ] && log_rc "SEATS: cold remote climate (heating1=$h defrost=$df) -> arming front seat heating level $SEAT_TARGET"
                        ;;
                    *)
                        [ "$NO_TX" = "0" ] && log_rc "SEATS: auto deadband (temp_x10=$TEMP_X10) -> seats left off"
                        ;;
                esac
            else
                case "$RC_SEATS_VENT" in
                    3|4|5)
                        SEAT_TARGET="$RC_SEATS_VENT"
                        [ "$NO_TX" = "0" ] && log_rc "SEATS: warm remote climate -> arming front seat ventilation level $SEAT_TARGET"
                        ;;
                    *)
                        [ "$NO_TX" = "0" ] && log_rc "SEATS: auto deadband (temp_x10=$TEMP_X10) -> seats left off"
                        ;;
                esac
            fi
        else
            # Fallback when CAN outside temp is unavailable
            if [ "$HVAC_OVERRIDE_WANT" = "vent_only" ]; then
                case "$RC_SEATS_VENT" in
                    auto)  SEAT_TARGET="3" ;;
                    3|4|5) SEAT_TARGET="$RC_SEATS_VENT" ;;
                esac
                [ "$SEAT_TARGET" != "off" ] && [ "$NO_TX" = "0" ] && log_rc "SEATS: Vent-Only climate (no CAN temp) -> arming front seat ventilation level $SEAT_TARGET"
            elif [ "$_is_heat_req" = "1" ]; then
                case "$RC_SEATS_HEAT" in
                    auto)  [ "$_ev_src" != "request" ] && SEAT_TARGET="6" ;;
                    6|7|8) SEAT_TARGET="$RC_SEATS_HEAT" ;;
                esac
                [ "$SEAT_TARGET" != "off" ] && [ "$NO_TX" = "0" ] && log_rc "SEATS: cold remote climate (no CAN temp) -> arming front seat heating level $SEAT_TARGET"
            else
                case "$RC_SEATS_VENT" in
                    3|4|5)
                        SEAT_TARGET="$RC_SEATS_VENT"
                        [ "$NO_TX" = "0" ] && log_rc "SEATS: cooling remote climate (no CAN temp) -> arming front seat ventilation level $SEAT_TARGET"
                        ;;
                    *)
                        [ "$_ev_src" != "request" ] && [ "$NO_TX" = "0" ] && log_rc "SEATS: remote climate (no CAN temp, heating/defrost=0) -> seats left off"
                        ;;
                esac
            fi
        fi
    elif [ "$HVAC_OVERRIDE_WANT" = "vent_only" ]; then
        if [ "$RC_SEATS_VENT" != "off" ]; then
            SEAT_TARGET="$RC_SEATS_VENT"
            [ "$NO_TX" = "0" ] && log_rc "SEATS: Vent-Only climate -> arming front seat ventilation level $SEAT_TARGET"
        fi
    elif [ "$_is_heat_req" = "1" ]; then
        if [ "$RC_SEATS_HEAT" != "off" ]; then
            SEAT_TARGET="$RC_SEATS_HEAT"
            [ "$NO_TX" = "0" ] && log_rc "SEATS: cold remote climate (heating1=$h defrost=$df) -> arming front seat heating level $SEAT_TARGET"
        fi
    else
        if [ "$RC_SEATS_VENT" != "off" ]; then
            SEAT_TARGET="$RC_SEATS_VENT"
            [ "$NO_TX" = "0" ] && log_rc "SEATS: cooling/warm remote climate (temp=0x${tv:-10}) -> arming front seat ventilation level $SEAT_TARGET"
        else
            [ "$NO_TX" = "0" ] && log_rc "SEATS: remote climate without heating/defrost -> seats left off"
        fi
    fi

    if [ "$SEAT_TARGET" != "off" ] || [ "$WANT_WHEEL" = "1" ] || [ "$HVAC_OVERRIDE_WANT" != "none" ]; then
        ST_MEM="want"; echo "want" > "$ST"
    elif [ "$_ev_src" = "request" ] && [ "$REQ_NEED_TEMP" = "1" ] && [ "$HAS_TEMP" = "0" ]; then
        # Center Receive Data arrived while IGN3=0 (car CAN still asleep); stay armed to re-probe at DoorState[0]
        ST_MEM="want"; echo "want" > "$ST"
    else
        ST_MEM="idle"; echo "idle" > "$ST"
    fi
}

process_line() {
    l=$1
    case "$l" in
        *"Remote Start URI[/evc/startFATC/stop]"*)
            WANT_DOORSTATE_ACT=0
            WANT_EXT_LAUNCH=0
            LAUNCH_ABORTED=1
            if [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ]; then
                extend_cancel "Bluelink stop"
            else
                EXT_REM=0
                EXT_ACTIVE=0
                rm -f "$EXT_ACTF" 2>/dev/null || true
            fi
            if [ "$ST_MEM" = "sent" ] && [ "$NO_TX" = "0" ]; then
                log_rc "SEATS: remote climate stopped -> neutral frame"
                seats_neutral
            fi
            ST_MEM="idle"
            ST_SENT_TS=0
            echo "idle" > "$ST"
            rm -f "$ST_TS" 2>/dev/null || true
            SEAT_SESSION=0
            SEAT_TARGET="off"
            WANT_WHEEL=0
            WHEEL_SESSION=0
            HVAC_OVERRIDE_WANT="none"
            HVAC_OVERRIDE_APPLIED=0
            clear_pending_req
            SESSION_START_TS=0
            LAST_BLOWER_STEP=0
            ;;
        *"Remote Start URI[/evc/startFATC]"*)
            load_conf
            if [ "$EXT_ACTIVE" = "1" ]; then
                EXT_ACTIVE=0
                EXT_DEADLINE=0
                EXT_LAUNCH_TS=0
                rm -f "$EXT_ACTF" 2>/dev/null || true
            fi
            ST_MEM="start"
            echo "start" > "$ST"
            SEAT_SESSION=0
            SEAT_TARGET="off"
            WANT_WHEEL=0
            WHEEL_SESSION=0
            HVAC_OVERRIDE_WANT="none"
            HVAC_OVERRIDE_APPLIED=0
            SMART_FROM_MAX_HEAT=0
            MAX_HEAT_H=0
            STRG_WHL_ON=0
            clear_pending_req
            LAST_BLOWER_STEP=0
            EXT_REM=$(derived_extend_cycles)
            EXT_NUM=0
            EXT_B0=16
            EXT_START_FRAME=""
            EXT_HOLD_FRAME=""
            TMU11_START_SEEN=0
            TMU11_HOLD_SEEN=0
            WANT_DOORSTATE_ACT=0
            IGN3_WAS_ON=0
            DOOR_OPEN=0
            CAR_UNLOCKED=0
            CAR_ON=0
            WANT_EXT_LAUNCH=0
            LAUNCH_ABORTED=1
            CYCLE_START_TS=$(now_s)
            SESSION_START_TS=$CYCLE_START_TS
            ;;
        *"EVRemoteServiceSendIG3Rly() TMU11 ["*)
            if parse_tmu11_line "$l" && [ "$P_B0" -ne 0 ]; then
                EXT_HI=$P_HI
                EXT_LO=$P_LO
                EXT_B0=$P_B0
                [ "$P_HI" -eq 5 ] && EXT_GEN=2 || EXT_GEN=3
                if [ "$P_D5" -ne 0 ] || [ "$P_D6" -ne 0 ]; then
                    TMU11_START_SEEN=1
                    TMU11_HOLD_SEEN=0
                else
                    TMU11_HOLD_SEEN=1
                fi
                if [ "$HVAC_OVERRIDE_APPLIED" != "1" ] || [ "$HVAC_OVERRIDE_WANT" != "vent_only" ]; then
                    if [ -z "$EXT_START_FRAME" ]; then
                        EXT_START_FRAME="$P_FRAME"
                        if [ "$EXT_GEN" = "3" ]; then
                            EXT_HOLD_FRAME="$P_HOLD_FALLBACK"
                        else
                            EXT_HOLD_FRAME="$P_FRAME"
                        fi
                    else
                        EXT_HOLD_FRAME="$P_FRAME"
                    fi
                fi
            fi
            ;;
        *"Center Receive Data :"*)
            [ "$ST_MEM" = "start" ] || return 0
            REQ_SD=$(extract_field seatdrv "$l"); REQ_SA=$(extract_field seatast "$l")
            REQ_SL=$(extract_field seatrl "$l");  REQ_SR=$(extract_field seatrr "$l")
            REQ_H=$(extract_field heating1 "$l"); REQ_DF=$(extract_field defrost "$l")
            REQ_TV=$(extract_field tempvalue "$l")
            case "$REQ_TV" in ''|*[!0-9a-fA-F]*) REQ_TV_NUM=16 ;; *) REQ_TV_NUM=$((0x$REQ_TV)) ;; esac
            REQ_IS_HEAT=0
            if [ "${REQ_H:-0}" != "0" ] || [ "${REQ_DF:-0}" != "0" ]; then
                REQ_IS_HEAT=1
            fi
            REQ_SEEN=1
            evaluate_remote_request "request"
            save_pending_req
            ;;
        *"DATC_MainBlowerDisp["*|*"DATC_FrDrvBlwDis["*)
            _bl=$(extract_field DATC_MainBlowerDisp "$l")
            [ -n "$_bl" ] || _bl=$(extract_field DATC_FrDrvBlwDis "$l")
            case "$_bl" in [0-9]) LAST_BLOWER_STEP=$_bl ;; esac
            ;;
        *"[Climate]DoorState["*)
            _ds=$(extract_field DoorState "$l")
            if [ -n "$_ds" ] && [ "$_ds" != "0" ]; then
                DOOR_OPEN=1
                WANT_EXT_LAUNCH=0
                LAUNCH_ABORTED=1
                if [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ]; then
                    extend_cancel "DoorState[$_ds]"
                fi
            else
                if [ "$REQ_SEEN" = "1" ] && [ "$REQ_NEED_TEMP" = "1" ] && [ "$HAS_TEMP" = "0" ]; then
                    [ "$NO_TX" = "0" ] && log_rc "HVAC: re-probing outside temperature after IGN3/MCAN wakeup (DoorState[0])"
                    evaluate_remote_request "doorstate_wakeup"
                fi
                clear_pending_req
                if [ "$ST_MEM" = "want" ]; then
                    if [ "$NO_TX" = "0" ]; then
                        WANT_DOORSTATE_ACT=1
                    else
                        ST_MEM="idle"; echo "idle" > "$ST"
                    fi
                fi
            fi
            ;;
        *"[CAR_IF]0x834B "*)
            _op=$(extract_field Open "$l")
            _ul=$(extract_field Unlock "$l")
            _tr=$(extract_field trunk "$l")
            _hd=$(extract_field hood "$l")
            _ac=$(extract_field ACC "$l")
            _ig=$(extract_field IGN "$l")
            _er=$(extract_field EngRun "$l")
            _sw=$(extract_field strg_whlheat "$l")
            [ -n "$_sw" ] && { [ "$_sw" != "0" ] && STRG_WHL_ON=1 || STRG_WHL_ON=0; }
            if [ "${_op:-0000}" != "0000" ] || [ "${_tr:-0}" != "0" ] || [ "${_hd:-0}" != "0" ]; then
                DOOR_OPEN=1
            else
                DOOR_OPEN=0
            fi
            if [ -n "$_ul" ]; then
                [ "$_ul" = "0000" ] && CAR_UNLOCKED=0 || CAR_UNLOCKED=1
            fi
            if [ "${_ac:-0}" != "0" ] || [ "${_ig:-0}" != "0" ] || [ "${_er:-0}" != "0" ]; then
                CAR_ON=1
                WANT_DOORSTATE_ACT=0
                WANT_EXT_LAUNCH=0
                LAUNCH_ABORTED=1
                SESSION_START_TS=0
                if [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ]; then
                    extend_cancel "vehicle ACC/IGN ON" 1
                else
                    EXT_REM=0; EXT_ACTIVE=0; rm -f "$EXT_ACTF" 2>/dev/null || true
                fi
            elif [ "$DOOR_OPEN" = "1" ]; then
                WANT_EXT_LAUNCH=0
                LAUNCH_ABORTED=1
                if [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ]; then
                    extend_cancel "door/trunk/hood opened"
                fi
            elif [ "$CAR_UNLOCKED" = "1" ] && [ "$IN_LAUNCH" = "1" ] && [ "$EXT_ACTIVE" = "0" ]; then
                WANT_EXT_LAUNCH=0
                LAUNCH_ABORTED=1
            fi
            ;;
        *"[POWER]0x8340 "*)
            _ac=$(extract_field ACC "$l")
            _ig=$(extract_field IGN "$l")
            _i3=$(extract_field IGN3 "$l")
            _mv=$(extract_field Moving "$l")
            _ev=$(extract_field EvRdy "$l")
            [ -n "$_i3" ] || return 0
            if [ "${_ac:-0}" != "0" ] || [ "${_ig:-0}" != "0" ] || [ "${_mv:-0}" != "0" ] || [ "${_ev:-0}" != "0" ]; then
                CAR_ON=1
                WANT_DOORSTATE_ACT=0
                WANT_EXT_LAUNCH=0
                LAUNCH_ABORTED=1
                SESSION_START_TS=0
                if [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ]; then
                    extend_cancel "vehicle ACC/IGN/READY" 1
                else
                    EXT_REM=0; EXT_ACTIVE=0; rm -f "$EXT_ACTF" 2>/dev/null || true
                fi
                if [ "$ST_MEM" = "sent" ] && [ "$NO_TX" = "0" ]; then
                    seats_neutral_vehicle_on
                fi
                ST_MEM="idle"; ST_SENT_TS=0; echo "idle" > "$ST"; rm -f "$ST_TS" 2>/dev/null || true
                SEAT_SESSION=0
                SEAT_TARGET="off"
                WANT_WHEEL=0
                WHEEL_SESSION=0
                HVAC_OVERRIDE_WANT="none"
                HVAC_OVERRIDE_APPLIED=0
                clear_pending_req
            elif [ "$_i3" = "1" ]; then
                CAR_ON=0
                if [ "$IGN3_WAS_ON" = "0" ]; then
                    IGN3_WAS_ON=1
                    CYCLE_START_TS=$(now_s)
                    [ "$SESSION_START_TS" -le 0 ] && SESSION_START_TS=$CYCLE_START_TS
                    [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ] && log_rc "EXTEND: VCU confirmed IGN3[1] for extended cycle $EXT_NUM"
                fi
            elif [ "$_i3" = "0" ]; then
                CAR_ON=0
                if [ "$IGN3_WAS_ON" = "1" ]; then
                    IGN3_WAS_ON=0
                    load_conf
                    _cfg_ext=$(derived_extend_cycles)
                    [ "$_cfg_ext" = "0" ] && EXT_REM=0
                    _now_chk=$(now_s)
                    _tot_el=0
                    [ "$SESSION_START_TS" -gt 0 ] && _tot_el=$((_now_chk - SESSION_START_TS))
                    _min_s=$((RC_MIN_MIN * 60))
                    _max_s=$((RC_MAX_MIN * 60))
                    if [ "$EXT_REM" -gt 0 ] && [ "$NO_TX" = "0" ] && [ "$IN_LAUNCH" = "0" ]; then
                        _dur=$(( _now_chk - CYCLE_START_TS ))
                        if [ -z "$EXT_START_FRAME" ]; then
                            log_rc "EXTEND: no Cycle-1 HVAC frame captured — skipping extension"
                            EXT_REM=0
                        elif [ "$DOOR_OPEN" != "0" ] || [ "$CAR_UNLOCKED" != "0" ]; then
                            log_rc "EXTEND: car unlocked ($CAR_UNLOCKED) or door open ($DOOR_OPEN) — skipping extension"
                            EXT_REM=0
                        elif [ "$_dur" -lt "$MIN_CYCLE_S" ]; then
                            log_rc "EXTEND: cycle ended early (${_dur}s < ${MIN_CYCLE_S}s) — skipping extension"
                            EXT_REM=0
                        elif [ "$_tot_el" -ge $((_max_s - 60)) ]; then
                            log_rc "EXTEND: reached max duration (${RC_MAX_MIN}m) — ending cleanly"
                            EXT_REM=0
                        elif [ "$_tot_el" -ge $((_min_s - 30)) ] && cabin_target_settled; then
                            log_rc "EXTEND: min duration (${RC_MIN_MIN}m) reached and DATC AUTO blower settled ($LAST_BLOWER_STEP) — skipping extension"
                            EXT_REM=0
                        elif ! hv_soc_ok; then
                            log_rc "EXTEND: HV battery SoC (${LAST_SOC}%) < 20% — skipping extension"
                            EXT_REM=0
                        else
                            WANT_EXT_LAUNCH=1
                        fi
                    else
                        EXT_REM=0
                    fi

                    if [ "$WANT_EXT_LAUNCH" = "0" ]; then
                        if [ "$EXT_ACTIVE" = "1" ]; then
                            [ "$NO_TX" = "0" ] && log_rc "EXTEND: extended cycle $EXT_NUM completed naturally (IGN3 off)"
                            [ "$NO_TX" = "0" ] && ccan_tx "$EXT_HI" "$EXT_LO" 8 0 0 0 0 0 0 0 0
                            EXT_ACTIVE=0
                            EXT_DEADLINE=0
                            EXT_LAUNCH_TS=0
                            rm -f "$EXT_ACTF" 2>/dev/null || true
                        fi
                        if [ "$ST_MEM" = "sent" ]; then
                            [ "$NO_TX" = "0" ] && { log_rc "SEATS: IGN3 off -> neutral frame"; seats_neutral; }
                        fi
                        case "$ST_MEM" in sent|want) ST_MEM="idle"; ST_SENT_TS=0; echo "idle" > "$ST"; rm -f "$ST_TS" 2>/dev/null || true ;; esac
                        SEAT_SESSION=0
                        SEAT_TARGET="off"
                        WANT_WHEEL=0
                        WHEEL_SESSION=0
                        HVAC_OVERRIDE_WANT="none"
                        HVAC_OVERRIDE_APPLIED=0
                        clear_pending_req
                        SESSION_START_TS=0
                    fi
                fi
            fi
            ;;
    esac
}

drain_new_lines() {
    [ -s "$NEW" ] || return 0
    mv -f "$NEW" "$NEW.proc" 2>/dev/null || return 0
    : > "$NEW"
    while IFS= read -r _line; do
        process_line "$_line"
    done < "$NEW.proc"
    rm -f "$NEW.proc" 2>/dev/null || true
}

run_doorstate_actions() {
    WANT_DOORSTATE_ACT=0
    [ "$ST_MEM" = "want" ] && [ "$CAR_ON" = "0" ] || return 0
    if [ "$HVAC_OVERRIDE_WANT" = "vent_only" ]; then
        # Wait until TmsRemoteApp's own TMU11 [03 9b] hold frame (signalName[30], signalMode[0],
        # d5=0 d6=0, sent 3..11s after start) has been logged in DLT so it never overwrites our
        # Vent-Only C-CAN target & defrost=0 replacement (#24).
        if [ "$EXT_GEN" = "3" ] && [ "$TMU11_START_SEEN" = "1" ] && [ "$TMU11_HOLD_SEEN" = "0" ]; then
            _hw=0
            while [ "$TMU11_HOLD_SEEN" = "0" ] && [ "$CAR_ON" = "0" ] && [ "$ST_MEM" = "want" ] && [ "$_hw" -lt 13 ]; do
                sleep_s 1
                scan_dlt
                drain_new_lines
                _hw=$((_hw + 1))
            done
            WANT_DOORSTATE_ACT=0
        fi
        [ "$ST_MEM" = "want" ] && [ "$CAR_ON" = "0" ] || return 0
        sleep_s 1
        apply_vent_only_hvac 1
        HVAC_OVERRIDE_APPLIED=1
    elif [ "$HVAC_OVERRIDE_WANT" = "recirc_only" ]; then
        apply_recirc_override
        HVAC_OVERRIDE_APPLIED=1
    fi
    if [ "$WANT_WHEEL" = "1" ] && [ "$WHEEL_SESSION" = "0" ] && [ "$PROBE_WHEEL_SEEN_ON" = "0" ]; then
        log_rc "WHEEL: cold remote climate -> pulsing steering wheel heater ON (0x04CA)"
        wheel_pulse
        WHEEL_SESSION=1
        WANT_WHEEL=0
    fi
    if [ "$SEAT_TARGET" != "off" ]; then
        seats_apply_state "$SEAT_TARGET"
        ST_MEM="sent"; echo "sent" > "$ST"
        ST_SENT_TS=$(now_s)
        echo "$ST_SENT_TS" > "$ST_TS" 2>/dev/null || true
        SEAT_SESSION=1
    else
        ST_MEM="idle"; echo "idle" > "$ST"
    fi
}

extend_launch() {
    WANT_EXT_LAUNCH=0
    LAUNCH_ABORTED=0
    IN_LAUNCH=1
    load_conf

    # Hold Micom awake across the 3-second TmsRemoteApp teardown window
    tmu_service_ctl 1 "$EXT_GEN"
    sleep_s 3
    scan_dlt
    drain_new_lines
    if [ "$LAUNCH_ABORTED" = "1" ] || [ "$CAR_ON" = "1" ] || [ "$DOOR_OPEN" = "1" ] || [ "$CAR_UNLOCKED" = "1" ] || [ "$(derived_extend_cycles)" = "0" ]; then
        log_rc "EXTEND: aborted during 3s pre-wakeup settle"
        tmu_service_ctl 0 "$EXT_GEN"
        EXT_REM=0
        if [ "$ST_MEM" = "sent" ]; then
            seats_neutral
            ST_MEM="idle"; ST_SENT_TS=0; echo "idle" > "$ST"; rm -f "$ST_TS" 2>/dev/null || true
        fi
        SEAT_SESSION=0
        SEAT_TARGET="off"
        SESSION_START_TS=0
        IN_LAUNCH=0
        return 0
    fi

    EXT_REM=$((EXT_REM - 1))
    EXT_NUM=$((EXT_NUM + 1))
    EXT_ACTIVE=1
    IGN3_WAS_ON=0
    EXT_LAUNCH_TS=$(now_s)
    EXT_DEADLINE=$((EXT_LAUNCH_TS + MAX_EXT_S))
    printf '%s %s %s\n' "$EXT_GEN" "$EXT_HI" "$EXT_LO" > "$EXT_ACTF"
    smack_open "$EXT_ACTF"

    if [ "$HVAC_OVERRIDE_WANT" = "vent_only" ] && [ "$EXT_GEN" = "3" ]; then
        _prev_ht=$HAS_TEMP; _prev_tx=$TEMP_X10
        probe_outside_temp_x10
        if [ "$HAS_TEMP" != "1" ] && [ "$_prev_ht" = "1" ]; then
            HAS_TEMP=1; TEMP_X10=$_prev_tx
        fi
        update_vent_only_tmu11_frames "$(vent_only_target_d1)"
    fi

    log_rc "EXTEND: starting extended cycle $EXT_NUM ($EXT_REM remaining after this) start=[$EXT_START_FRAME]"
    tmu_obc_wakeup 1 "$EXT_GEN"

    sleep_s 2
    scan_dlt
    drain_new_lines
    if [ "$EXT_ACTIVE" = "0" ]; then
        IN_LAUNCH=0
        return 0
    fi

    # Unquoted on purpose so the 11 validated decimal bytes pass as 11 positional arguments
    # shellcheck disable=SC2086
    ccan_tx $EXT_START_FRAME

    for _step in 1 2; do
        sleep_s 5
        scan_dlt
        drain_new_lines
        if [ "$EXT_ACTIVE" = "0" ]; then
            IN_LAUNCH=0
            return 0
        fi
    done

    tmu_obc_wakeup 0 "$EXT_GEN"
    # shellcheck disable=SC2086
    ccan_tx $EXT_HOLD_FRAME

    if [ "$HVAC_OVERRIDE_WANT" = "vent_only" ]; then
        apply_vent_only_hvac 2
    elif [ "$HVAC_OVERRIDE_WANT" = "recirc_only" ]; then
        apply_recirc_override
    fi

    if [ "$SEAT_SESSION" = "1" ] && [ "$SEAT_TARGET" != "off" ]; then
        log_rc "SEATS: re-applying front seats state $SEAT_TARGET for extended cycle $EXT_NUM"
        seats_apply_state "$SEAT_TARGET"
        ST_MEM="sent"
        ST_SENT_TS=$(now_s)
        echo "sent" > "$ST"
        echo "$ST_SENT_TS" > "$ST_TS" 2>/dev/null || true
    fi

    tmu_service_ctl 0 "$EXT_GEN"
    log_rc "EXTEND: extended cycle $EXT_NUM latched hold=[$EXT_HOLD_FRAME]"
    IN_LAUNCH=0
}

check_seat_deadline() {
    [ "$ST_MEM" = "sent" ] || return 0
    [ "$EXT_ACTIVE" = "0" ] || return 0
    if [ "$ST_SENT_TS" -le 0 ] && [ -f "$ST_TS" ]; then
        ST_SENT_TS=$(cat "$ST_TS" 2>/dev/null || echo 0)
    fi
    case "$ST_SENT_TS" in ''|*[!0-9]*) ST_SENT_TS=0 ;; esac
    if [ "$ST_SENT_TS" -le 0 ]; then
        ST_SENT_TS=$(now_s)
        echo "$ST_SENT_TS" > "$ST_TS" 2>/dev/null || true
        return 0
    fi
    _now=$(now_s)
    if [ $((_now - ST_SENT_TS)) -ge "$MAX_EXT_S" ]; then
        log_rc "SEATS: Cycle-1 wall-clock fallback (${MAX_EXT_S}s) reached without stop/IGN3=0 -> neutral frame"
        seats_neutral
        ST_MEM="idle"
        ST_SENT_TS=0
        echo "idle" > "$ST"
        rm -f "$ST_TS" 2>/dev/null || true
        SEAT_SESSION=0
        SEAT_TARGET="off"
    fi
}

check_ext_timers() {
    check_seat_deadline
    load_conf
    _now=$(now_s)

    # Enforce user-configured max_min wall-clock cap (supports both <15m early stop and multi-cycle caps)
    if [ "$SESSION_START_TS" -gt 0 ] && [ "$CAR_ON" = "0" ] && { [ "$IGN3_WAS_ON" = "1" ] || [ "$EXT_ACTIVE" = "1" ]; }; then
        _max_s=$((RC_MAX_MIN * 60))
        _min_s=$((RC_MIN_MIN * 60))
        _el=$((_now - SESSION_START_TS))
        if [ "$RC_MAX_MIN" -ne 15 ] && [ "$_el" -ge "$_max_s" ]; then
            remote_hvac_stop "max duration ${RC_MAX_MIN}m reached"
            return 0
        fi
        if [ "$EXT_ACTIVE" = "1" ] && [ "$_el" -ge "$_min_s" ] && cabin_target_settled; then
            remote_hvac_stop "min duration ${RC_MIN_MIN}m reached & cabin settled (blower=$LAST_BLOWER_STEP)"
            return 0
        fi
    fi

    [ "$EXT_ACTIVE" = "1" ] || return 0
    if [ "$(derived_extend_cycles)" = "0" ]; then
        extend_cancel "disabled in UI"
        return 0
    fi
    if ! hv_soc_ok; then
        extend_cancel "HV battery SoC (${LAST_SOC}%) < 20%"
        return 0
    fi
    if [ "$IGN3_WAS_ON" = "0" ] && [ "$EXT_LAUNCH_TS" -gt 0 ] && [ $((_now - EXT_LAUNCH_TS)) -ge "$IGN3_CONFIRM_S" ]; then
        extend_cancel "VCU did not close IGN3 within ${IGN3_CONFIRM_S}s"
        return 0
    fi
    if [ "$EXT_DEADLINE" -gt 0 ] && [ "$_now" -ge "$EXT_DEADLINE" ]; then
        extend_cancel "max cycle timeout (${MAX_EXT_S}s)"
        return 0
    fi
}

act_on_lines() {
    WANT_EXT_LAUNCH=0
    drain_new_lines
    if [ "$WANT_DOORSTATE_ACT" = "1" ] && [ "$NO_TX" = "0" ]; then
        run_doorstate_actions
    fi
    if [ "$WANT_EXT_LAUNCH" = "1" ] && [ "$NO_TX" = "0" ]; then
        extend_launch
    fi
    [ "$NO_TX" = "0" ] && check_ext_timers
}

scan_dlt() {
    if [ -n "${IONIQAPP_SIM_FEED:-}" ]; then
        if [ -s "${IONIQAPP_SIM_FEED}" ]; then
            [ -f "$LOG_FLAG" ] && cat "${IONIQAPP_SIM_FEED}" >> "$LOG" 2>/dev/null || true
            cat "${IONIQAPP_SIM_FEED}" >> "$NEW" 2>/dev/null || true
            : > "${IONIQAPP_SIM_FEED}"
        fi
        return 0
    fi
    command -v dlt-convert >/dev/null 2>&1 || return 0
    ls "$DLT"/*.dlt >/dev/null 2>&1 || return 0
    _cur=$(cat "$IDX" 2>/dev/null || echo "")
    set -- $_cur
    lf=${1:-}; li=${2:--1}
    files=""
    if [ -n "$lf" ]; then
        files=$(ls "$DLT"/*.dlt 2>/dev/null | IQ_L="$lf" awk '{n=$0; sub(/.*\//,"",n); if (n >= ENVIRON["IQ_L"]) print}')
    fi
    [ -n "$files" ] || files=$(ls "$DLT"/*.dlt 2>/dev/null | tail -n 3)
    for f in $files; do
        k=${f##*/}
        last=-1
        [ "$k" = "$lf" ] && last=$li
        if grep -a -q -E "$PAT" "$f" 2>/dev/null; then
            dlt-convert -a "$f" 2>/dev/null | IQ_LAST="$last" IQ_MAXF="$MAXF" awk '
                BEGIN { l = ENVIRON["IQ_LAST"] + 0; m = l }
                $1 ~ /^[0-9]+$/ && $2 ~ /^20[0-9][0-9]\// {
                    if ($1 + 0 <= l) next
                    if ($1 + 0 > m) m = $1 + 0
                    s = $0; i = index(s, " V "); if (i) s = substr(s, i + 5); else next
                    if ($7 == "TMSS") {
                        if (s !~ /\[RSC\]|\[REQUEST\]|\[Climate\]|\[POWER\]|\[CAR_IF\]|SHVU|SeatHeat|seatheatopt|HeatVent|Seat\/Vent|RemoteService|Teleheating|TeleSeat|OBC_WakeUP|EV_MMCanOBCWakeup|SetTMU/) next
                        if (!sub(/^\[\[REMOTE\]/, "", s)) sub(/^\[/, "", s)
                    } else if (index(s, "WRITE Data(")) {
                        if (s !~ /aa 04 00 0b (04 a2|04 a0|04 9f|04 ca|00 3d) 08/) next
                        sub(/^\[/, "", s); s = "TX " s
                    } else next
                    sub(/\]$/, "", s); d = $2; gsub(/\//, "-", d); split($3, t, ".")
                    print d " " t[1] "  " s
                }
                END { print m > ENVIRON["IQ_MAXF"] }
            ' > "$NEW.t" 2>/dev/null || true
            if [ -s "$NEW.t" ]; then
                [ -f "$LOG_FLAG" ] && cat "$NEW.t" >> "$LOG" 2>/dev/null || true
                cat "$NEW.t" >> "$NEW" 2>/dev/null || true
            fi
            rm -f "$NEW.t" 2>/dev/null || true
            printf '%s %s\n' "$k" "$(cat "$MAXF" 2>/dev/null || echo -1)" > "$IDX"
        else
            [ "$k" = "$lf" ] || printf '%s -1\n' "$k" > "$IDX"
        fi
    done
}

start_watcher() {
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
    rm -f "$BUSCTL_STAGE" "$RUNDIR/TmsRemoteApp" 2>/dev/null || true
}

print_json() {
    load_conf
    _ext=$(derived_extend_cycles)
    _lg=false; [ "$RC_LOG" = "on" ] && _lg=true
    _w=false; is_running && _w=true
    printf '{"seats":"%s","seats_heat":"%s","seats_vent":"%s","vent_only":"%s","vent_fan":%d,"recirc":"%s","min_min":%d,"max_min":%d,"extend":"%s","log_enabled":%s,"watcher":%s}\n' \
        "$RC_SEATS_HEAT" "$RC_SEATS_HEAT" "$RC_SEATS_VENT" "$RC_VENT_ONLY" "$RC_VENT_FAN" "$RC_RECIRC" \
        "$RC_MIN_MIN" "$RC_MAX_MIN" "$_ext" "$_lg" "$_w"
}

apply_tokens() {
    load_conf
    _prev_ext=$(derived_extend_cycles)
    _changed=0
    for _arg in "$@"; do
        OIFS=$IFS; IFS=',;& '
        for _tok in $_arg; do
            IFS=$OIFS
            [ -n "$_tok" ] || continue
            case "$_tok" in
                *=*|*:*)
                    _k=${_tok%%[=:]*}
                    _v=${_tok#*[=:]}
                    case "$_k" in
                        seats|seats_heat)
                            case "$(printf '%s' "$_v" | tr 'A-Z' 'a-z')" in
                                off|auto|6|7|8) RC_SEATS_HEAT=$(norm_heat_seat "$_v"); _changed=1 ;;
                                *) return 1 ;;
                            esac ;;
                        seats_vent)
                            case "$(printf '%s' "$_v" | tr 'A-Z' 'a-z')" in
                                off|auto|3|4|5) RC_SEATS_VENT=$(norm_vent_seat "$_v"); _changed=1 ;;
                                *) return 1 ;;
                            esac ;;
                        vent_only)
                            case "$_v" in off|smart|auto|always|on|1) RC_VENT_ONLY=$(norm_vent_only "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        vent_fan)
                            case "$_v" in [1-8]) RC_VENT_FAN=$_v; _changed=1 ;; *) return 1 ;; esac ;;
                        recirc)
                            case "$_v" in stock|fresh|recirc|off|on|0|1) RC_RECIRC=$(norm_recirc "$_v"); _changed=1 ;; *) return 1 ;; esac ;;
                        min_min)
                            case "$_v" in [0-9]|[0-9][0-9]|[0-9][0-9][0-9]|[0-9][0-9][0-9][0-9])
                                RC_MIN_MIN=$(clamp_minutes "$_v" "$RC_MIN_MIN")
                                [ "$RC_MAX_MIN" -lt "$RC_MIN_MIN" ] && RC_MAX_MIN=$RC_MIN_MIN
                                _changed=1 ;;
                                *) return 1 ;;
                            esac ;;
                        max_min)
                            case "$_v" in [0-9]|[0-9][0-9]|[0-9][0-9][0-9]|[0-9][0-9][0-9][0-9])
                                RC_MAX_MIN=$(clamp_minutes "$_v" "$RC_MAX_MIN")
                                [ "$RC_MIN_MIN" -gt "$RC_MAX_MIN" ] && RC_MIN_MIN=$RC_MAX_MIN
                                _changed=1 ;;
                                *) return 1 ;;
                            esac ;;
                        extend)
                            case "$_v" in
                                0|off) RC_MIN_MIN=15; RC_MAX_MIN=15; _changed=1 ;;
                                1)     RC_MIN_MIN=30; RC_MAX_MIN=30; _changed=1 ;;
                                2)     RC_MIN_MIN=45; RC_MAX_MIN=45; _changed=1 ;;
                                *)     return 1 ;;
                            esac ;;
                        log)
                            case "$_v" in
                                on|1|true)  RC_LOG="on"; _changed=1 ;;
                                off|0|false) RC_LOG="off"; _changed=1 ;;
                                *) return 1 ;;
                            esac ;;
                        *) return 1 ;;
                    esac
                    ;;
                *) return 1 ;;
            esac
        done
        IFS=$OIFS
    done
    [ "$_changed" = "1" ] || return 1
    save_conf || return 1
    sync 2>/dev/null || true
    if [ "$_prev_ext" != "0" ] && [ "$(derived_extend_cycles)" = "0" ]; then
        cancel_external_active
    fi
    if should_watch; then
        start_watcher
    else
        stop_watcher
    fi
    log_rc "==== config updated (heat=$RC_SEATS_HEAT vent=$RC_SEATS_VENT vent_only=$RC_VENT_ONLY fan=$RC_VENT_FAN recirc=$RC_RECIRC min=${RC_MIN_MIN}m max=${RC_MAX_MIN}m log=$RC_LOG) ===="
    return 0
}

case "${1:-seatstate}" in
    get|state)
        load_conf
        printf 'seats_heat=%s\nseats_vent=%s\nvent_only=%s\nvent_fan=%d\nrecirc=%s\nmin_min=%d\nmax_min=%d\nlog=%s\n' \
            "$RC_SEATS_HEAT" "$RC_SEATS_VENT" "$RC_VENT_ONLY" "$RC_VENT_FAN" "$RC_RECIRC" "$RC_MIN_MIN" "$RC_MAX_MIN" "$RC_LOG"
        ;;
    json)
        print_json
        ;;
    set)
        shift
        if ! apply_tokens "$@"; then
            echo "err:invalid"
            exit 1
        fi
        print_json
        ;;
    seats)
        case "$(printf '%s' "${2:-off}" | tr 'A-Z' 'a-z')" in
            auto|6|7|8) _sv=$(norm_heat_seat "$2"); apply_tokens "seats_heat=$_sv" >/dev/null && echo "$_sv" ;;
            *)          apply_tokens "seats_heat=off" >/dev/null && echo "off" ;;
        esac
        ;;
    vent_seats)
        case "$(printf '%s' "${2:-off}" | tr 'A-Z' 'a-z')" in
            auto|3|4|5) _sv=$(norm_vent_seat "$2"); apply_tokens "seats_vent=$_sv" >/dev/null && echo "$_sv" ;;
            *)          apply_tokens "seats_vent=off" >/dev/null && echo "off" ;;
        esac
        ;;
    extend)
        case "${2:-0}" in
            1|2) apply_tokens "extend=$2" >/dev/null && echo "$2" ;;
            *)   apply_tokens "extend=0" >/dev/null && echo "0" ;;
        esac
        ;;
    log)
        case "${2:-off}" in
            on|1|true) apply_tokens "log=on" >/dev/null && echo "on" ;;
            *)         apply_tokens "log=off" >/dev/null && echo "off" ;;
        esac
        ;;
    seatstate)
        seat_level
        ;;
    extendstate)
        extend_cycles
        ;;
    logstate)
        log_enabled
        ;;
    watcher_state)
        is_running && echo "running" || echo "stopped"
        ;;
    restart)
        stop_watcher
        should_watch && start_watcher
        ;;
    sim_once)
        # Deterministic single-pass simulation entrypoint for automated tests
        load_conf
        _sim_mem="$RUNDIR/rclimate.sim_mem"
        if [ -f "$ST" ] && [ -f "$_sim_mem" ]; then
            # shellcheck disable=SC1090
            . "$_sim_mem"
        else
            rm -f "$_sim_mem" 2>/dev/null || true
        fi
        ST_MEM=$(cat "$ST" 2>/dev/null || echo "idle")
        [ -f "$ST_TS" ] && ST_SENT_TS=$(cat "$ST_TS" 2>/dev/null || echo 0)
        load_pending_req
        scan_dlt
        act_on_lines
        cat > "$_sim_mem" <<EOF
SEAT_SESSION=$SEAT_SESSION
SEAT_TARGET="$SEAT_TARGET"
WANT_WHEEL=$WANT_WHEEL
WHEEL_SESSION=$WHEEL_SESSION
HVAC_OVERRIDE_WANT="$HVAC_OVERRIDE_WANT"
HVAC_OVERRIDE_APPLIED=$HVAC_OVERRIDE_APPLIED
SMART_FROM_MAX_HEAT=$SMART_FROM_MAX_HEAT
MAX_HEAT_H="$MAX_HEAT_H"
STRG_WHL_ON=$STRG_WHL_ON
HAS_TEMP=$HAS_TEMP
TEMP_X10=$TEMP_X10
SESSION_START_TS=$SESSION_START_TS
CYCLE_START_TS=$CYCLE_START_TS
LAST_BLOWER_STEP=$LAST_BLOWER_STEP
EXT_REM=$EXT_REM
EXT_NUM=$EXT_NUM
EXT_ACTIVE=$EXT_ACTIVE
EXT_GEN=$EXT_GEN
EXT_HI=$EXT_HI
EXT_LO=$EXT_LO
EXT_B0=$EXT_B0
EXT_START_FRAME="$EXT_START_FRAME"
EXT_HOLD_FRAME="$EXT_HOLD_FRAME"
TMU11_START_SEEN=$TMU11_START_SEEN
TMU11_HOLD_SEEN=$TMU11_HOLD_SEEN
IGN3_WAS_ON=$IGN3_WAS_ON
DOOR_OPEN=$DOOR_OPEN
CAR_UNLOCKED=$CAR_UNLOCKED
CAR_ON=$CAR_ON
EXT_LAUNCH_TS=$EXT_LAUNCH_TS
EXT_DEADLINE=$EXT_DEADLINE
EOF
        ;;
    watch)
        is_running && exit 0
        [ "${IONIQAPP_MOCK:-0}" = "1" ] && exit 0
        load_conf
        echo $$ > "$PGF"
        smack_open "$PGF"
        trap 'rm -f "$PGF"; exit 0' TERM INT
        log_rc "==== remote-climate watcher started (heat=$RC_SEATS_HEAT, vent=$RC_SEATS_VENT, vent_only=$RC_VENT_ONLY, recirc=$RC_RECIRC, min=${RC_MIN_MIN}m, max=${RC_MAX_MIN}m, log=$RC_LOG) ===="
        : > "$NEW"
        ST_MEM=$(cat "$ST" 2>/dev/null || echo "idle")
        if [ "$ST_MEM" = "sent" ]; then
            [ -f "$ST_TS" ] && ST_SENT_TS=$(cat "$ST_TS" 2>/dev/null || echo 0)
            case "$ST_SENT_TS" in ''|*[!0-9]*|0) ST_SENT_TS=$(now_s); echo "$ST_SENT_TS" > "$ST_TS" 2>/dev/null || true ;; esac
        else
            ST_MEM="idle"; ST_SENT_TS=0; echo "idle" > "$ST"; rm -f "$ST_TS" 2>/dev/null || true
        fi
        # Seed initial DLT index without firing TX side-effects on stale historical sessions,
        # while still capturing an already-running live Cycle 1 if IGN3[1] is currently active.
        if [ ! -f "$IDX" ] && [ -z "${IONIQAPP_SIM_FEED:-}" ]; then
            NO_TX=1
            scan_dlt
            act_on_lines
            NO_TX=0
        fi
        prev=$(now_s)
        while should_watch; do
            scan_dlt
            act_on_lines
            trim_log
            sleep 5
            now=$(now_s)
            [ $((now - prev)) -gt 60 ] && log_rc "==== woke up after $((now - prev))s ===="
            prev=$now
        done
        rm -f "$PGF" 2>/dev/null || true
        log_rc "watcher stopped"
        ;;
    *)
        echo "Usage: $0 {get|json|set <k=v>...|seats off|auto|6|7|8|vent_seats off|auto|3|4|5|extend 0|1|2|off|log on|off|seatstate|extendstate|logstate|watcher_state|watch|restart}" >&2
        exit 2
        ;;
esac
