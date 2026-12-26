#!/bin/sh
# tests/autoproj.sh - Regression tests for ioniq-autoproj.sh (#76).
# Enforces exact OEM ApplicationManager QtDBus method signatures (verified against
# /app/bin/ApplicationManager com.lge.avn.appmanager.info XML introspection):
#   - ask_drawing_application(in int32 plane) -> out int32 appid
#   - ask_appmanager_application(in int32 plane) -> out int32 appid
#   - ask_ign_status() -> out int32 status
#   - ask_carplay_play_enable_status() -> out int32 status
#   - ask_android_auto_play_enable_status() -> out int32 status
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SCRIPT="$ROOT/backend/ioniq-autoproj.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

MOCKBIN="$TMP/bin"
mkdir -p "$MOCKBIN"

cat > "$MOCKBIN/dbus-send" <<'EOF'
#!/bin/sh
set -u
STATE_DIR="${MOCK_DBUS_DIR:?}"
CALLS="$STATE_DIR/calls.log"
printf '%s\n' "$*" >> "$CALLS"

member=""
args=""
for tok in "$@"; do
    case "$tok" in
        com.lge.avn.appmanager.info.*|com.lge.avn.appmanager.screentransition.*)
            member="$tok"
            ;;
        int32:*|string:*|boolean:*)
            if [ -z "$args" ]; then args="$tok"; else args="$args $tok"; fi
            ;;
    esac
done

read_val() {
    if [ -f "$STATE_DIR/$1" ]; then
        cat "$STATE_DIR/$1"
    else
        echo "$2"
    fi
}

case "$member" in
    com.lge.avn.appmanager.info.ask_drawing_application)
        # Real QtDBus rejects 0-arg calls with UnknownMethod!
        if [ "$args" != "int32:1" ]; then
            echo "Error org.freedesktop.DBus.Error.UnknownMethod: No such method 'ask_drawing_application' in interface 'com.lge.avn.appmanager.info'" >&2
            exit 1
        fi
        if [ -f "$STATE_DIR/draw_seq" ]; then
            first=$(head -n 1 "$STATE_DIR/draw_seq")
            tail -n +2 "$STATE_DIR/draw_seq" > "$STATE_DIR/draw_seq.tmp" || true
            if [ -s "$STATE_DIR/draw_seq.tmp" ]; then
                mv "$STATE_DIR/draw_seq.tmp" "$STATE_DIR/draw_seq"
            else
                rm -f "$STATE_DIR/draw_seq" "$STATE_DIR/draw_seq.tmp"
                printf '%s\n' "$first" > "$STATE_DIR/draw"
            fi
            val="$first"
        else
            val=$(read_val draw 11)
        fi
        if [ "$val" = "ERR" ]; then
            exit 1
        fi
        printf 'method return time=1.0 sender=:1.1 -> destination=:1.99 serial=2 reply_serial=1\n   int32 %s\n' "$val"
        exit 0
        ;;
    com.lge.avn.appmanager.info.ask_appmanager_application)
        if [ "$args" != "int32:1" ]; then
            echo "Error org.freedesktop.DBus.Error.UnknownMethod: No such method 'ask_appmanager_application'" >&2
            exit 1
        fi
        val=$(read_val appmgr_app 11)
        printf 'method return time=1.0 sender=:1.1 -> destination=:1.99 serial=2 reply_serial=1\n   int32 %s\n' "$val"
        exit 0
        ;;
    com.lge.avn.appmanager.info.ask_ign_status)
        [ -z "$args" ] || exit 1
        val=$(read_val ign 1)
        printf 'method return time=1.0 sender=:1.1 -> destination=:1.99 serial=2 reply_serial=1\n   int32 %s\n' "$val"
        exit 0
        ;;
    com.lge.avn.appmanager.info.ask_carplay_play_enable_status)
        [ -z "$args" ] || exit 1
        if [ -f "$STATE_DIR/iap2_state_seq" ] && [ -n "${MOCK_IAP2_STATE:-}" ]; then
            st_first=$(head -n 1 "$STATE_DIR/iap2_state_seq")
            tail -n +2 "$STATE_DIR/iap2_state_seq" > "$STATE_DIR/iap2_state_seq.tmp" || true
            if [ -s "$STATE_DIR/iap2_state_seq.tmp" ]; then
                mv "$STATE_DIR/iap2_state_seq.tmp" "$STATE_DIR/iap2_state_seq"
            else
                rm -f "$STATE_DIR/iap2_state_seq" "$STATE_DIR/iap2_state_seq.tmp"
            fi
            printf '%s\n' "$st_first" > "$MOCK_IAP2_STATE"
        fi
        val=$(read_val cp_en 0)
        printf 'method return time=1.0 sender=:1.1 -> destination=:1.99 serial=2 reply_serial=1\n   int32 %s\n' "$val"
        exit 0
        ;;
    com.lge.avn.appmanager.info.ask_android_auto_play_enable_status)
        [ -z "$args" ] || exit 1
        val=$(read_val aa_en 0)
        printf 'method return time=1.0 sender=:1.1 -> destination=:1.99 serial=2 reply_serial=1\n   int32 %s\n' "$val"
        exit 0
        ;;
    com.lge.avn.appmanager.screentransition.request)
        printf '%s\n' "$args" >> "$STATE_DIR/transitions.log"
        printf 'method return time=1.0 sender=:1.1 -> destination=:1.99 serial=2 reply_serial=1\n   int32 1\n'
        exit 0
        ;;
esac
exit 1
EOF
chmod +x "$MOCKBIN/dbus-send"

run_case() {
    CASE_DIR="$TMP/$1"
    mkdir -p "$CASE_DIR/base" "$CASE_DIR/run" "$CASE_DIR/dbus"
    printf '1\n' > "$CASE_DIR/base/auto_projection"
}

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# ---- Case 1: APP_STANDBY (10) -> APP_HOME (11), waits past mid-SETUP, opens CarPlay (110, reason 41) ----
run_case case1
printf '10\n10\n11\n11\n11\n' > "$CASE_DIR/dbus/draw_seq"
printf '1\n' > "$CASE_DIR/dbus/cp_en"
printf 'carplay_start_sent\nsetup_teardown\ntunnel_start\n' > "$CASE_DIR/dbus/iap2_state_seq"
printf 'carplay_start_sent\n' > "$CASE_DIR/iap2.state"

PATH="$MOCKBIN:$PATH" \
DBUS_SESSION_BUS_ADDRESS="unix:abstract=/tmp/dbus-mock" \
MOCK_DBUS_DIR="$CASE_DIR/dbus" \
MOCK_IAP2_STATE="$CASE_DIR/iap2.state" \
IONIQAPP_BASE="$CASE_DIR/base" \
IONIQAPP_RUNDIR="$CASE_DIR/run" \
IONIQAPP_IAP2_STATE="$CASE_DIR/iap2.state" \
IONIQAPP_AA_ACTIVE="$CASE_DIR/aa.active" \
IONIQAPP_TCP_PROC="$CASE_DIR/tcp" \
IONIQ_AUTOPROJ_POLL_SLEEP=0.01 \
IONIQ_AUTOPROJ_SETTLE_SLEEP=0.01 \
IONIQ_AUTOPROJ_MAX_STEPS=10 \
sh "$SCRIPT" trip_once boot

[ -f "$CASE_DIR/dbus/transitions.log" ] || fail "case1: expected CarPlay transition request"
[ "$(wc -l < "$CASE_DIR/dbus/transitions.log" | tr -d ' ')" = "1" ] || fail "case1: expected exactly 1 transition"
grep -q '^int32:304 int32:110 int32:41 int32:1 int32:0$' "$CASE_DIR/dbus/transitions.log" || fail "case1: unexpected CarPlay transition args"
[ "$(cat "$CASE_DIR/iap2.state")" = "tunnel_start" ] || fail "case1: switched before tunnel_start!"
grep -q 'auto-opened Apple CarPlay (app 110, reason 41)' "$CASE_DIR/base/logs/autoproj.log" || fail "case1: missing autoproj.log entry"

# ---- Case 2: Fallback to ask_appmanager_application int32:1 when ask_drawing_application fails ----
run_case case2
printf 'ERR\n' > "$CASE_DIR/dbus/draw"
printf '11\n' > "$CASE_DIR/dbus/appmgr_app"
printf '1\n' > "$CASE_DIR/dbus/cp_en"
printf 'waiting_for_phone\n' > "$CASE_DIR/iap2.state"

PATH="$MOCKBIN:$PATH" \
DBUS_SESSION_BUS_ADDRESS="unix:abstract=/tmp/dbus-mock" \
MOCK_DBUS_DIR="$CASE_DIR/dbus" \
IONIQAPP_BASE="$CASE_DIR/base" \
IONIQAPP_RUNDIR="$CASE_DIR/run" \
IONIQAPP_IAP2_STATE="$CASE_DIR/iap2.state" \
IONIQAPP_AA_ACTIVE="$CASE_DIR/aa.active" \
IONIQAPP_TCP_PROC="$CASE_DIR/tcp" \
IONIQ_AUTOPROJ_POLL_SLEEP=0.01 \
IONIQ_AUTOPROJ_SETTLE_SLEEP=0.01 \
IONIQ_AUTOPROJ_MAX_STEPS=6 \
sh "$SCRIPT" trip_once boot

[ -f "$CASE_DIR/dbus/transitions.log" ] || fail "case2: fallback ask_appmanager_application int32:1 did not trigger CarPlay switch"

# ---- Case 3: Safety invariant - driver already navigated away from APP_HOME (e.g. Radio/Setup 20) ----
run_case case3
printf '11\n20\n' > "$CASE_DIR/dbus/draw_seq"
printf '0\n' > "$CASE_DIR/dbus/cp_en"

PATH="$MOCKBIN:$PATH" \
DBUS_SESSION_BUS_ADDRESS="unix:abstract=/tmp/dbus-mock" \
MOCK_DBUS_DIR="$CASE_DIR/dbus" \
IONIQAPP_BASE="$CASE_DIR/base" \
IONIQAPP_RUNDIR="$CASE_DIR/run" \
IONIQAPP_IAP2_STATE="$CASE_DIR/iap2.state" \
IONIQAPP_AA_ACTIVE="$CASE_DIR/aa.active" \
IONIQAPP_TCP_PROC="$CASE_DIR/tcp" \
IONIQ_AUTOPROJ_POLL_SLEEP=0.01 \
IONIQ_AUTOPROJ_SETTLE_SLEEP=0.01 \
IONIQ_AUTOPROJ_MAX_STEPS=8 \
sh "$SCRIPT" trip_once boot

[ ! -f "$CASE_DIR/dbus/transitions.log" ] || fail "case3: must stand down when driver left APP_HOME"
grep -q 'standing down for this trip' "$CASE_DIR/base/logs/autoproj.log" || fail "case3: expected stand-down log"

# ---- Case 4: Wireless Android Auto requires established :14A8 (5288) TCP socket ----
run_case case4
printf '11\n' > "$CASE_DIR/dbus/draw"
printf '1\n' > "$CASE_DIR/dbus/aa_en"
printf '1\n' > "$CASE_DIR/aa.active"
printf '  sl  local_address rem_address   st tx_queue rx_queue\n' > "$CASE_DIR/tcp"

PATH="$MOCKBIN:$PATH" \
DBUS_SESSION_BUS_ADDRESS="unix:abstract=/tmp/dbus-mock" \
MOCK_DBUS_DIR="$CASE_DIR/dbus" \
IONIQAPP_BASE="$CASE_DIR/base" \
IONIQAPP_RUNDIR="$CASE_DIR/run" \
IONIQAPP_IAP2_STATE="$CASE_DIR/iap2.state" \
IONIQAPP_AA_ACTIVE="$CASE_DIR/aa.active" \
IONIQAPP_TCP_PROC="$CASE_DIR/tcp" \
IONIQ_AUTOPROJ_POLL_SLEEP=0.01 \
IONIQ_AUTOPROJ_SETTLE_SLEEP=0.01 \
IONIQ_AUTOPROJ_MAX_STEPS=3 \
sh "$SCRIPT" trip_once boot

[ ! -f "$CASE_DIR/dbus/transitions.log" ] || fail "case4: zombie aa.active without :14A8 TCP must not switch"

printf '   0: 01002A0A:14A8 14002A0A:C350 01 00000000:00000000 00:00000000 00000000     0        0 12345 1\n' >> "$CASE_DIR/tcp"

PATH="$MOCKBIN:$PATH" \
DBUS_SESSION_BUS_ADDRESS="unix:abstract=/tmp/dbus-mock" \
MOCK_DBUS_DIR="$CASE_DIR/dbus" \
IONIQAPP_BASE="$CASE_DIR/base" \
IONIQAPP_RUNDIR="$CASE_DIR/run" \
IONIQAPP_IAP2_STATE="$CASE_DIR/iap2.state" \
IONIQAPP_AA_ACTIVE="$CASE_DIR/aa.active" \
IONIQAPP_TCP_PROC="$CASE_DIR/tcp" \
IONIQ_AUTOPROJ_POLL_SLEEP=0.01 \
IONIQ_AUTOPROJ_SETTLE_SLEEP=0.01 \
IONIQ_AUTOPROJ_MAX_STEPS=4 \
sh "$SCRIPT" trip_once boot

[ -f "$CASE_DIR/dbus/transitions.log" ] || fail "case4b: live Wireless AA (:14A8 ESTABLISHED) did not switch"
grep -q '^int32:304 int32:111 int32:42 int32:1 int32:0$' "$CASE_DIR/dbus/transitions.log" || fail "case4b: unexpected AA transition args"

echo "autoproj.sh tests: ALL PASSED"
