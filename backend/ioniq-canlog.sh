#!/bin/sh
# ioniq-canlog.sh - One-tap CAN/MCU logger from rotating DLT offline trace (/log_data/dltlog).
# Captures TX (micommanager writes), RX (QCANControllerListener), SIG (onCAN_data_received),
# raw MCU< / MCU>, and MARK timestamps into /rw_data/ioniqapp/logs/can/can-<ts>.txt (40 MB cap).
# Usage: ioniq-canlog.sh {on|off|flush|state|mark <text>|file|lines|size|keeper}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
LOGDIR="$BASE/logs"
CANDIR="$LOGDIR/can"
RUNDIR=/run/ioniqapp
DLT=${IONIQAPP_DLTDIR:-/log_data/dltlog}
mkdir -p "$CANDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; CANDIR=/tmp; RUNDIR=/tmp; }
chsmack -a '_' "$LOGDIR" "$CANDIR" 2>/dev/null || true

VIEW="$LOGDIR/can-log.log"
PIDF="$RUNDIR/canlog.pid"
CUR="$RUNDIR/canlog.cur"
IDX="$RUNDIR/canlog.idx"
MAXF="$RUNDIR/canlog.max"
SUMF="$RUNDIR/canlog.sum"
LINESF="$RUNDIR/canlog.lines"
LOCKDIR="$RUNDIR/canlog.lock"
CAP_BYTES=41943040

acquire_pass_lock() {
    _tries=0
    while ! mkdir "$LOCKDIR" 2>/dev/null; do
        _lp=$(cat "$LOCKDIR/pid" 2>/dev/null || echo "")
        if [ -n "$_lp" ] && ! kill -0 "$_lp" 2>/dev/null; then
            rm -rf "$LOCKDIR" 2>/dev/null || true
            continue
        fi
        _tries=$((_tries + 1))
        [ "$_tries" -ge 40 ] && return 1
        usleep 100000 2>/dev/null || sleep 1
    done
    printf '%s\n' "$$" > "$LOCKDIR/pid" 2>/dev/null || true
    return 0
}

release_pass_lock() {
    rm -rf "$LOCKDIR" 2>/dev/null || true
}

is_running() {
    [ -f "$PIDF" ] || return 1
    _p=$(cat "$PIDF" 2>/dev/null || echo "")
    [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null && grep -q 'ioniq-canlog' "/proc/$_p/cmdline" 2>/dev/null
}

file_size() {
    stat -c '%s' "$1" 2>/dev/null || { wc -c < "$1" 2>/dev/null | tr -d ' '; } || echo 0
}

do_pass() {
    acquire_pass_lock || return 0
    if [ "${IONIQAPP_MOCK:-0}" = "1" ] || ! command -v dlt-convert >/dev/null 2>&1 || ! ls "$DLT"/*.dlt >/dev/null 2>&1; then
        if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
            _ts=$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)
            printf '%s  RX   0x2FC  00 00 00 00 00 00 00 94\n' "$_ts" >> "$CAP" 2>/dev/null || true
            printf '%s  RX   0x036  00 00 00 00 00 00 00 00\n' "$_ts" >> "$CAP" 2>/dev/null || true
            printf '%s  SIG  BMS_SoC=74.0%% Gear=P\n' "$_ts" >> "$CAP" 2>/dev/null || true
        fi
        release_pass_lock
        return 0
    fi
    _cur=$(cat "$IDX" 2>/dev/null || echo "")
    set -- $_cur
    lf=${1:-}; li=${2:--1}
    files=""
    if [ -n "$lf" ]; then
        files=$(ls "$DLT"/*.dlt 2>/dev/null | IQ_L="$lf" awk '{n=$0; sub(/.*\//,"",n); if (n >= ENVIRON["IQ_L"]) print}')
    fi
    [ -n "$files" ] || files=$(ls "$DLT"/*.dlt 2>/dev/null | tail -n 2)
    for f in $files; do
        k=${f##*/}
        last=-1
        [ "$k" = "$lf" ] && last=$li
        dlt-convert -a "$f" 2>/dev/null | IQ_LAST="$last" IQ_MAXF="$MAXF" awk '
            function nz(h) { sub(/^0+/, "", h); return (h == "") ? "0" : h }
            function after(s, key,    i) { i = index(s, key); return i ? substr(s, i + length(key)) : "" }
            BEGIN { l = ENVIRON["IQ_LAST"] + 0; m = l }
            $1 ~ /^[0-9]+$/ && $2 ~ /^20[0-9][0-9]\// {
                if ($1 + 0 <= l) next
                if ($1 + 0 > m) m = $1 + 0
                t = $3
                if (index($0, "WRITE Data(")) {
                    s = after(after($0, "WRITE Data("), ") "); sub(/\].*/, "", s); n = split(s, b, " ")
                    if (n >= 15 && b[1] == "aa" && b[2] == "04" && b[4] == "0b") {
                        d = b[8]; for (j = 9; j <= 15; j++) d = d " " b[j]
                        print t "  TX   0x" nz(b[5] b[6]) "  " d
                    } else print t "  MCU> " s
                } else if (index($0, "READ Data(")) {
                    s = after(after($0, "READ Data("), ") "); sub(/\].*/, "", s); print t "  MCU< " s
                } else if (index($0, "debugCANFrame")) {
                    s = after($0, "CAN ID: "); sub(/"\].*/, "", s)
                    id = s; sub(/,.*/, "", id); dd = after(s, "Data: "); sub(/ +$/, "", dd)
                    print t "  RX   " id "  " dd
                } else if (index($0, "onCAN_data_received")) {
                    s = after(after(after($0, "onCAN_data_received"), "]["), "] "); sub(/\]$/, "", s)
                    print t "  SIG  " s
                } else if (index($0, "slotICU_BS2SoC(int)")) {
                    s = after($0, "slotICU_BS2SoC(int)"); sub(/.*\] */, "", s); sub(/[\]"\r\n]+$/, "", s)
                    print t "  SIG  ICU_BS2SoC=" s "%"
                }
            }
            END { print m > ENVIRON["IQ_MAXF"] }
        ' >> "$CAP" 2>/dev/null || true
        printf '%s %s\n' "$k" "$(cat "$MAXF" 2>/dev/null || echo -1)" > "$IDX"
    done
    release_pass_lock
}

write_view() {
    _state=$1
    _sum=${2:-}
    _lines=$(wc -l < "$CAP" 2>/dev/null | tr -d ' ' || echo 0)
    printf '%s\n' "${_lines:-0}" > "$LINESF" 2>/dev/null || true
    {
        echo "==== CAN Bus Logger: $_state ===="
        echo "Capture: can/${CAP##*/} ($_lines lines)"
        echo "Legend: TX=HU sent, RX=received, SIG=decoded, MARK=manual/app marker"
        [ -n "$_sum" ] && [ -f "$_sum" ] && cat "$_sum"
        echo "---- Latest 50 TX / RX / SIG / MARK lines ----"
        grep -v -e ' MCU< ' -e ' MCU> ' "$CAP" 2>/dev/null | grep -v '^#' | tail -n 50
    } > "$VIEW.n" 2>/dev/null && mv -f "$VIEW.n" "$VIEW" 2>/dev/null || true
    chsmack -a '_' "$VIEW" "$CAP" 2>/dev/null || true
}

build_summary() {
    awk '
        $1 !~ /^[0-9][0-9]:/ { next }
        $2 == "TX" || $2 == "RX" { c[$2 "_" $3]++ }
        { n[$2]++ }
        END {
            for (k in n) printf "  %-6s %d\n", k, n[k]
            for (k in c) printf "  %-14s %d\n", k, c[k]
        }
    ' "$CAP" 2>/dev/null | sort -k2 -n -r | head -n 30 > "$SUMF.raw" 2>/dev/null || true
    {
        echo "---- Message counts (type & top IDs) ----"
        cat "$SUMF.raw" 2>/dev/null || true
    } > "$SUMF"
    rm -f "$SUMF.raw" 2>/dev/null || true
}

run_keeper() {
    CAP=$(cat "$CUR" 2>/dev/null || echo "")
    [ -n "$CAP" ] || exit 1
    [ -f "$IDX" ] || : > "$IDX"
    trap 'release_pass_lock; exit 0' TERM INT
    while :; do
        if [ "$(file_size "$CAP")" -gt "$CAP_BYTES" ]; then
            printf '%s  MARK 40 MB cap reached - stopped\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" >> "$CAP"
            build_summary
            write_view "stopped (40 MB cap)" "$SUMF"
            rm -f "$PIDF" 2>/dev/null || true
            exit 0
        fi
        do_pass
        _started=$(sed -n '1s/^# started //p' "$CAP" 2>/dev/null || echo "")
        write_view "ON since ${_started:-now}"
        sleep 5
    done
}

case "${1:-state}" in
    on)
        if is_running; then
            echo "already_on"
            exit 0
        fi
        if [ "${IONIQAPP_MOCK:-0}" != "1" ]; then
            if ! command -v dlt-convert >/dev/null 2>&1; then
                echo "err:no_dlt_convert"
                exit 1
            fi
            if ! ls "$DLT"/*.dlt >/dev/null 2>&1; then
                echo "err:no_dlt_files"
                exit 1
            fi
        fi
        CAP="$CANDIR/can-$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo 0).txt"
        {
            echo "# started $(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 0)"
            echo "# columns: time type id data"
        } > "$CAP"
        printf '%s\n' "$CAP" > "$CUR"
        printf '0\n' > "$LINESF" 2>/dev/null || true
        : > "$IDX"
        chsmack -a '_' "$CAP" "$CUR" "$IDX" "$LINESF" 2>/dev/null || true
        if command -v setsid >/dev/null 2>&1; then
            setsid /bin/sh "$0" keeper </dev/null >/dev/null 2>&1 &
        else
            nohup /bin/sh "$0" keeper </dev/null >/dev/null 2>&1 &
        fi
        echo $! > "$PIDF"
        chsmack -a '_' "$PIDF" 2>/dev/null || true
        echo "started:${CAP##*/}"
        ;;
    off)
        if ! is_running; then
            echo "already_off"
            exit 0
        fi
        _p=$(cat "$PIDF" 2>/dev/null || echo "")
        [ -n "$_p" ] && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
        rm -f "$PIDF" 2>/dev/null || true
        CAP=$(cat "$CUR" 2>/dev/null || echo "")
        if [ -n "$CAP" ] && [ -f "$CAP" ]; then
            do_pass
            if [ -x "${0%/*}/ioniq-autoheat" ] && [ "${IONIQAPP_MOCK:-0}" != "1" ]; then
                "${0%/*}/ioniq-autoheat" candump 3 >> "$CAP" 2>/dev/null || true
            fi
            printf '%s  MARK logging stopped\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" >> "$CAP"
            build_summary
            write_view "stopped $(date '+%H:%M:%S' 2>/dev/null || echo 0)" "$SUMF"
            echo "stopped:${CAP##*/}:$(wc -l < "$CAP" 2>/dev/null | tr -d ' ')"
        else
            echo "stopped::0"
        fi
        ;;
    mark)
        is_running || { echo "not_running"; exit 0; }
        shift
        _txt=$(printf '%s' "$*" | tr -d '\r\n' | cut -c1-120)
        [ -n "$_txt" ] || _txt="marker"
        CAP=$(cat "$CUR" 2>/dev/null || echo "")
        if [ -n "$CAP" ] && [ -f "$CAP" ]; then
            acquire_pass_lock || true
            printf '%s  MARK %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$_txt" >> "$CAP"
            sync 2>/dev/null || true
            write_view "ON (marked)"
            release_pass_lock
        fi
        echo "marked:$_txt"
        ;;
    flush)
        if is_running; then
            CAP=$(cat "$CUR" 2>/dev/null || echo "")
            if [ -n "$CAP" ] && [ -f "$CAP" ]; then
                do_pass
                _started=$(sed -n '1s/^# started //p' "$CAP" 2>/dev/null || echo "")
                write_view "ON since ${_started:-now}"
                echo "flushed:${CAP##*/}:$(wc -l < "$CAP" 2>/dev/null | tr -d ' ')"
                exit 0
            fi
        fi
        echo "idle"
        ;;
    keeper)
        run_keeper
        ;;
    state)
        is_running && echo "on" || echo "off"
        ;;
    file)
        if [ -f "$CUR" ]; then
            _c=$(cat "$CUR" 2>/dev/null || echo "")
            [ -f "$_c" ] && echo "can/${_c##*/}" || echo ""
        else
            echo ""
        fi
        ;;
    lines)
        _c=$(cat "$CUR" 2>/dev/null || echo "")
        if [ -n "$_c" ] && [ -f "$_c" ]; then
            if [ -s "$LINESF" ]; then
                tr -d '\r\n ' < "$LINESF" 2>/dev/null || echo 0
            else
                wc -l < "$_c" 2>/dev/null | tr -d ' ' || echo 0
            fi
        else
            echo 0
        fi
        ;;
    size)
        _c=$(cat "$CUR" 2>/dev/null || echo "")
        [ -n "$_c" ] && [ -f "$_c" ] && file_size "$_c" || echo 0
        ;;
    *)
        echo "Usage: $0 {on|off|flush|state|mark <text>|file|lines|size|keeper}" >&2
        exit 2
        ;;
esac
