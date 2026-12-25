#!/bin/sh
# ioniq-rclimate.sh - Bluelink Remote Climate helper for Gen5W_L (3GEN / 2GEN EV):
#   1. Front seat auto-heat (CAN 0x4A2 via micom UART) on cold Bluelink start.
#   2. Auto-extend parked & locked remote cabin climate (1x stock | 2x | 3x cycles) by
#      capturing TmsRemoteApp's exact Cycle-1 C-CAN HVAC frame (TMU11 0x039B / 0x0596) and
#      replaying TmsRemoteApp's Micom D-Bus wakeup + hold sequence on natural IGN3 expiry,
#      with immediate safety cancel on Bluelink stop, door/trunk/hood open, unlock, ACC/IGN/READY,
#      low HV battery SoC (< 20%), VCU refusal, or 16-minute per-cycle timeout.
#   3. Optional DLT trace logger to /rw_data/ioniqapp/logs/remote-climate.log.
#
# Usage: ioniq-rclimate.sh {seats off|6|7|8 | extend 0|1|2|off | log on|off | seatstate | extendstate | logstate | watcher_state | watch | restart}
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

LOG="$LOGDIR/remote-climate.log"
LOG_FLAG="$BASE/rclimate_log"
SEAT_FLAG="$BASE/rclimate_seats"
EXT_FLAG="$BASE/rclimate_extend"
PGF="$RUNDIR/rclimate.pgid"
IDX="$RUNDIR/rclimate.idx"
MAXF="$RUNDIR/rclimate.max"
ST="$RUNDIR/rclimate.st"
ST_TS="$RUNDIR/rclimate.st_ts"
NEW="$RUNDIR/rclimate.new"
EXT_ACTF="$RUNDIR/rclimate.ext_active"
BUSCTL_STAGE="$RUNDIR/TmsRemoteApp"

MIN_CYCLE_S=${IONIQAPP_MIN_CYCLE_S:-120}
MAX_EXT_S=${IONIQAPP_MAX_EXT_S:-960}
IGN3_CONFIRM_S=${IONIQAPP_IGN3_CONFIRM_S:-30}

PAT='\[RSC\]|\[REQUEST\]|\[Climate\]|\[POWER\]|\[CAR_IF\]|SHVU|SeatHeat|seatheatopt|HeatVent|Seat/Vent|RemoteService|Teleheating|TeleSeat|OBC_WakeUP|EV_MMCanOBCWakeup|SetTMU|04 a2 08|00 3d 08'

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
    _p=$(cat "$PGF" 2>/dev/null || echo "")
    [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/cmdline" ]; then
        grep -q 'ioniq-rclimate' "/proc/$_p/cmdline" 2>/dev/null || return 1
    fi
    return 0
}

seat_level() {
    [ -f "$SEAT_FLAG" ] || { echo "off"; return; }
    case "$(tr -d '\r\n ' < "$SEAT_FLAG" 2>/dev/null)" in
        6) echo "6" ;;
        7) echo "7" ;;
        8) echo "8" ;;
        *) echo "off" ;;
    esac
}

extend_cycles() {
    [ -f "$EXT_FLAG" ] || { echo "0"; return; }
    case "$(tr -d '\r\n ' < "$EXT_FLAG" 2>/dev/null)" in
        1) echo "1" ;;
        2) echo "2" ;;
        *) echo "0" ;;
    esac
}

log_enabled() {
    [ -f "$LOG_FLAG" ] && echo "on" || echo "off"
}

should_watch() {
    [ -f "$LOG_FLAG" ] || [ "$(seat_level)" != "off" ] || [ "$(extend_cycles)" != "0" ]
}

ensure_busctl_stage() {
    [ -x "$BUSCTL_STAGE" ] && return 0
    [ -x /usr/bin/busctl ] || return 1
    mkdir -p "$RUNDIR" 2>/dev/null || return 1
    cp -f /usr/bin/busctl "$BUSCTL_STAGE.tmp" 2>/dev/null || return 1
    chmod 755 "$BUSCTL_STAGE.tmp" 2>/dev/null || true
    smack_open "$RUNDIR" "$BUSCTL_STAGE.tmp"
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
        micom_call /Can com.lge.car.micom.can SetCANFixedMicomRecv ayii 2 4 241 12 "$_on" || true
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

# Verify 3DHigh / 3DExtend platform before transmitting 3DHigh-only CAN 0x4A2 seat-heat frames.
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

# Send CAN 0x4A2 in micommanager UART wire form using pure POSIX octal escapes
tx4a2() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ] || [ ! -c "$TTY" ]; then
        log_rc "SEATS (sim): TX 0x4A2 $*"
        return 0
    fi
    if ! is_3dhigh_platform; then
        log_rc "SEATS REFUSED: non-3DHigh or unknown platform (0x4A2 TX blocked)"
        return 1
    fi
    x=0
    seq=""
    for b in 170 4 0 11 4 162 8 "$@"; do
        x=$((x ^ b))
        seq="$seq$(printf '\\%03o' "$b")"
    done
    seq="$seq$(printf '\\%03o' "$x")"
    printf "$seq" > "$TTY" 2>/dev/null || { log_rc "SEATS ERROR: write to $TTY failed"; return 1; }
    log_rc "SEATS: sent 0x4A2 $*"
    [ -x "$BIN/ioniq-canlog.sh" ] && /bin/sh "$BIN/ioniq-canlog.sh" mark "rclimate TX 0x4A2 $*" >/dev/null 2>&1 || true
}

seats_on() {
    lvl=$(seat_level)
    case "$lvl" in
        6) byte=102 ;; # 0x66
        7) byte=119 ;; # 0x77
        8) byte=136 ;; # 0x88
        *) return 1 ;;
    esac
    tx4a2 255 255 255 255 "$byte" 255 255 255 || true
    sleep_s 2
    tx4a2 255 255 255 255 "$byte" 255 255 255 || true
}

seats_neutral() {
    tx4a2 255 255 255 255 255 255 255 255 || true
}

extract_field() {
    printf '%s\n' "$2" | sed -n "s/.*[ ,:]$1\[\([0-9a-fA-F]*\)\].*/\1/p"
}

P_HI=0; P_LO=0; P_B0=0; P_FRAME=""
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
    P_FRAME="$P_HI $P_LO 8 $P_B0 $_d1 $_d2 $_d3 $_d4 $_d5 $_d6 $_d7"
    P_HOLD_FALLBACK="$P_HI $P_LO 8 $P_B0 $_d1 $_d2 $_d3 $_d4 0 0 $_d7"
    return 0
}

# In-memory watcher state (persists across loop ticks and Linux suspend-to-RAM)
ST_MEM="idle"
ST_SENT_TS=0
SEAT_SESSION=0
EXT_REM=0
EXT_NUM=0
EXT_ACTIVE=0
EXT_GEN=3
EXT_HI=3
EXT_LO=155
EXT_START_FRAME=""
EXT_HOLD_FRAME=""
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

extend_cancel() {
    _why=${1:-abort}
    log_rc "EXTEND: cancelling extended cycle $EXT_NUM ($_why)"
    tmu_obc_wakeup 0 "$EXT_GEN"
    if [ "$EXT_GEN" = "3" ]; then
        ccan_tx "$EXT_HI" "$EXT_LO" 8 0 0 0 0 0 0 4 0
        sleep_s 1
    fi
    ccan_tx "$EXT_HI" "$EXT_LO" 8 0 0 0 0 0 0 0 0
    if [ "$ST_MEM" = "sent" ]; then
        log_rc "SEATS: extended cycle cancelled ($_why) -> neutral frame"
        seats_neutral
        ST_MEM="idle"
        ST_SENT_TS=0
        echo "idle" > "$ST"
        rm -f "$ST_TS" 2>/dev/null || true
    fi
    SEAT_SESSION=0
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
    log_rc "EXTEND: user set 1x while extended cycle active -> sending cancel & neutral"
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

process_line() {
    l=$1
    case "$l" in
        *"Remote Start URI[/evc/startFATC/stop]"*)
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
            ;;
        *"Remote Start URI[/evc/startFATC]"*)
            if [ "$EXT_ACTIVE" = "1" ]; then
                EXT_ACTIVE=0
                EXT_DEADLINE=0
                EXT_LAUNCH_TS=0
                rm -f "$EXT_ACTF" 2>/dev/null || true
            fi
            ST_MEM="start"
            echo "start" > "$ST"
            SEAT_SESSION=0
            EXT_REM=$(extend_cycles)
            EXT_NUM=0
            EXT_START_FRAME=""
            EXT_HOLD_FRAME=""
            IGN3_WAS_ON=0
            DOOR_OPEN=0
            CAR_UNLOCKED=0
            CAR_ON=0
            WANT_EXT_LAUNCH=0
            LAUNCH_ABORTED=1
            CYCLE_START_TS=$(now_s)
            ;;
        *"EVRemoteServiceSendIG3Rly() TMU11 ["*)
            if parse_tmu11_line "$l" && [ "$P_B0" -ne 0 ]; then
                EXT_HI=$P_HI
                EXT_LO=$P_LO
                [ "$P_HI" -eq 5 ] && EXT_GEN=2 || EXT_GEN=3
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
            ;;
        *"Center Receive Data :"*)
            [ "$ST_MEM" = "start" ] || return 0
            sd=$(extract_field seatdrv "$l"); sa=$(extract_field seatast "$l")
            sl=$(extract_field seatrl "$l");  sr=$(extract_field seatrr "$l")
            h=$(extract_field heating1 "$l"); df=$(extract_field defrost "$l")
            if [ "$(seat_level)" = "off" ]; then
                ST_MEM="idle"; echo "idle" > "$ST"
            elif [ "${sd:-0}${sa:-0}${sl:-0}${sr:-0}" != "0000" ]; then
                [ "$NO_TX" = "0" ] && log_rc "SEATS: Bluelink requested seats ($sd $sa $sl $sr) - leaving to car"
                ST_MEM="idle"; echo "idle" > "$ST"
            elif [ "${h:-0}" != "0" ] || [ "${df:-0}" != "0" ]; then
                [ "$NO_TX" = "0" ] && log_rc "SEATS: cold remote climate (heating1=$h defrost=$df) -> arming front seats level $(seat_level)"
                ST_MEM="want"; echo "want" > "$ST"
            else
                [ "$NO_TX" = "0" ] && log_rc "SEATS: remote climate without heating/defrost -> seats left off"
                ST_MEM="idle"; echo "idle" > "$ST"
            fi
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
            elif [ "$ST_MEM" = "want" ]; then
                [ "$NO_TX" = "0" ] && seats_on
                ST_MEM="sent"; echo "sent" > "$ST"
                ST_SENT_TS=$(now_s)
                echo "$ST_SENT_TS" > "$ST_TS" 2>/dev/null || true
                SEAT_SESSION=1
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
                WANT_EXT_LAUNCH=0
                LAUNCH_ABORTED=1
                if [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ]; then
                    extend_cancel "vehicle ACC/IGN ON"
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
                WANT_EXT_LAUNCH=0
                LAUNCH_ABORTED=1
                if [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ]; then
                    extend_cancel "vehicle ACC/IGN/READY"
                else
                    EXT_REM=0; EXT_ACTIVE=0; rm -f "$EXT_ACTF" 2>/dev/null || true
                fi
                if [ "$ST_MEM" = "sent" ] && [ "$NO_TX" = "0" ]; then
                    log_rc "SEATS: vehicle ON -> neutral frame"
                    seats_neutral
                fi
                ST_MEM="idle"; ST_SENT_TS=0; echo "idle" > "$ST"; rm -f "$ST_TS" 2>/dev/null || true
                SEAT_SESSION=0
            elif [ "$_i3" = "1" ]; then
                CAR_ON=0
                if [ "$IGN3_WAS_ON" = "0" ]; then
                    IGN3_WAS_ON=1
                    CYCLE_START_TS=$(now_s)
                    [ "$EXT_ACTIVE" = "1" ] && [ "$NO_TX" = "0" ] && log_rc "EXTEND: VCU confirmed IGN3[1] for extended cycle $EXT_NUM"
                fi
            elif [ "$_i3" = "0" ]; then
                CAR_ON=0
                if [ "$IGN3_WAS_ON" = "1" ]; then
                    IGN3_WAS_ON=0
                    _cfg_ext=$(extend_cycles)
                    [ "$_cfg_ext" = "0" ] && EXT_REM=0
                    if [ "$EXT_REM" -gt 0 ] && [ "$NO_TX" = "0" ] && [ "$IN_LAUNCH" = "0" ]; then
                        _dur=$(( $(now_s) - CYCLE_START_TS ))
                        if [ -z "$EXT_START_FRAME" ]; then
                            log_rc "EXTEND: no Cycle-1 HVAC frame captured — skipping extension"
                            EXT_REM=0
                        elif [ "$DOOR_OPEN" != "0" ] || [ "$CAR_UNLOCKED" != "0" ]; then
                            log_rc "EXTEND: car unlocked ($CAR_UNLOCKED) or door open ($DOOR_OPEN) — skipping extension"
                            EXT_REM=0
                        elif [ "$_dur" -lt "$MIN_CYCLE_S" ]; then
                            log_rc "EXTEND: cycle ended early (${_dur}s < ${MIN_CYCLE_S}s) — skipping extension"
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

extend_launch() {
    WANT_EXT_LAUNCH=0
    LAUNCH_ABORTED=0
    IN_LAUNCH=1

    # Hold Micom awake across the 3-second TmsRemoteApp teardown window
    tmu_service_ctl 1 "$EXT_GEN"
    sleep_s 3
    scan_dlt
    drain_new_lines
    if [ "$LAUNCH_ABORTED" = "1" ] || [ "$CAR_ON" = "1" ] || [ "$DOOR_OPEN" = "1" ] || [ "$CAR_UNLOCKED" = "1" ] || [ "$(extend_cycles)" = "0" ]; then
        log_rc "EXTEND: aborted during 3s pre-wakeup settle"
        tmu_service_ctl 0 "$EXT_GEN"
        EXT_REM=0
        if [ "$ST_MEM" = "sent" ]; then
            seats_neutral
            ST_MEM="idle"; ST_SENT_TS=0; echo "idle" > "$ST"; rm -f "$ST_TS" 2>/dev/null || true
        fi
        SEAT_SESSION=0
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

    if [ "$SEAT_SESSION" = "1" ] && [ "$(seat_level)" != "off" ]; then
        log_rc "SEATS: re-applying front seats level $(seat_level) for extended cycle $EXT_NUM"
        seats_on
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
    fi
}

check_ext_timers() {
    check_seat_deadline
    [ "$EXT_ACTIVE" = "1" ] || return 0
    if [ "$(extend_cycles)" = "0" ]; then
        extend_cancel "disabled in UI"
        return 0
    fi
    _now=$(now_s)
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
                        if (s !~ /aa 04 00 0b (04 a2|00 3d) 08/) next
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
        _p=$(cat "$PGF" 2>/dev/null || echo "")
        [ -n "$_p" ] && is_running && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
        rm -f "$PGF" 2>/dev/null || true
    fi
}

case "${1:-seatstate}" in
    seats)
        case "${2:-off}" in
            6|7|8)
                printf '%s\n' "$2" > "$SEAT_FLAG"
                chmod 644 "$SEAT_FLAG" 2>/dev/null || true
                smack_open "$SEAT_FLAG"
                sync 2>/dev/null || true
                start_watcher
                log_rc "==== front seat auto-heat on remote climate: ON (level $2) ===="
                echo "$2"
                ;;
            *)
                rm -f "$SEAT_FLAG" 2>/dev/null || true
                sync 2>/dev/null || true
                log_rc "==== front seat auto-heat on remote climate: OFF ===="
                should_watch || stop_watcher
                echo "off"
                ;;
        esac
        ;;
    extend)
        case "${2:-0}" in
            1|2)
                printf '%s\n' "$2" > "$EXT_FLAG"
                chmod 644 "$EXT_FLAG" 2>/dev/null || true
                smack_open "$EXT_FLAG"
                sync 2>/dev/null || true
                start_watcher
                log_rc "==== remote climate auto-extend: ON (+$2 extra cycle(s)) ===="
                echo "$2"
                ;;
            *)
                rm -f "$EXT_FLAG" 2>/dev/null || true
                sync 2>/dev/null || true
                cancel_external_active
                log_rc "==== remote climate auto-extend: OFF (1x stock) ===="
                should_watch || stop_watcher
                echo "0"
                ;;
        esac
        ;;
    log)
        case "${2:-off}" in
            on|1|true)
                printf '1\n' > "$LOG_FLAG"
                chmod 644 "$LOG_FLAG" 2>/dev/null || true
                smack_open "$LOG_FLAG"
                sync 2>/dev/null || true
                start_watcher
                log_rc "==== remote climate logging: ON ===="
                echo "on"
                ;;
            *)
                rm -f "$LOG_FLAG" 2>/dev/null || true
                sync 2>/dev/null || true
                log_rc "==== remote climate logging: OFF ===="
                should_watch || stop_watcher
                echo "off"
                ;;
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
        ST_MEM=$(cat "$ST" 2>/dev/null || echo "idle")
        [ -f "$ST_TS" ] && ST_SENT_TS=$(cat "$ST_TS" 2>/dev/null || echo 0)
        scan_dlt
        act_on_lines
        ;;
    watch)
        is_running && exit 0
        echo $$ > "$PGF"
        smack_open "$PGF"
        trap 'rm -f "$PGF"; exit 0' TERM INT
        log_rc "==== remote-climate watcher started (seats=$(seat_level), extend=+$(extend_cycles), log=$(log_enabled)) ===="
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
        echo "Usage: $0 {seats off|6|7|8|extend 0|1|2|off|log on|off|seatstate|extendstate|logstate|watcher_state|watch|restart}" >&2
        exit 2
        ;;
esac
