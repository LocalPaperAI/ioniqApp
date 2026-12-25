#!/bin/sh
# Automated simulation test for Bluelink Remote Climate v2 (ioniq-rclimate.sh)
# and Auto-open Projection (ioniq-autoproj.sh)
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

BASE="$TMP/base"
RUNDIR="$TMP/run"
DLTDIR="$TMP/dlt"
FEED="$TMP/feed.txt"
mkdir -p "$BASE/bin" "$BASE/logs" "$RUNDIR" "$DLTDIR"

cp "$ROOT/backend/ioniq-rclimate.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniq-autoproj.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniqapp-ctl.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniq-lang.sh" "$BASE/bin/"
cp "$ROOT/backend/lang_"*.txt "$BASE/bin/"
chmod 755 "$BASE/bin/"*.sh

export IONIQAPP_BASE="$BASE"
export IONIQAPP_RUNDIR="$RUNDIR"
export IONIQAPP_DLTDIR="$DLTDIR"
export IONIQAPP_SIM_FEED="$FEED"
export IONIQAPP_MOCK=1
export IONIQAPP_FAST_SIM=1
export IONIQAPP_NOW_FILE="$TMP/now"
echo 1000 > "$IONIQAPP_NOW_FILE"

fail() {
    echo "FAIL: $*" >&2
    cat "$BASE/logs/remote-climate.log" >&2 2>/dev/null || true
    exit 1
}

# 1. Test configuration & API JSON round-trip
/bin/sh "$BASE/bin/ioniq-rclimate.sh" set seats_heat=7 seats_vent=4 vent_only=smart recirc=fresh min_min=10 max_min=25 >/dev/null
J=$(/bin/sh "$BASE/bin/ioniq-rclimate.sh" json)
case "$J" in
    *'"seats_heat":"7"'*'"seats_vent":"4"'*'"vent_only":"smart"'*'"recirc":"fresh"'*'"min_min":10'*'"max_min":25'*) ;;
    *) fail "unexpected rclimate json: $J" ;;
esac

# 2. Simulate normal summer Bluelink start (tempvalue=10 = 22.0 C, heating1=0, defrost=0) in Smart Vent-Only
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[10], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 10 00 41 00 00 03 04 00
[Climate]DoorState[0]
EOF
/bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log" || fail "Smart Vent-Only did not trigger on mild start"
grep -q 'TX \[4 159 8\] 255 95 255 255 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing blower step 4 (95)"
grep -q 'TX \[4 159 8\] 255 255 255 255 255 63 255 255' "$BASE/logs/remote-climate.log" || fail "missing A/C OFF (63)"
grep -q 'TX \[4 160 8\] 255 255 247 255 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing PTC HEAT OFF (247)"
grep -q 'TX \[4 159 8\] 255 255 255 255 243 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Fresh Air (243)"
grep -q 'TX \[4 162 8\] 255 255 255 255 68 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat Vent Med (68)"

# 3. Simulate Bluelink Max Cooling (tempvalue=06 = LO) in Smart Vent-Only -> keeps A/C, applies Fresh Air + Seat Vent
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 2000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[06], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 06 00 41 00 00 03 04 00
[Climate]DoorState[0]
EOF
/bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
if grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log"; then
    fail "Smart Vent-Only erroneously disabled A/C during Max Cooling (LO)"
fi
grep -q 'HVAC: applying air-intake override (Fresh Air)' "$BASE/logs/remote-climate.log" || fail "missing Fresh Air override on Max Cooling"
grep -q 'TX \[4 162 8\] 255 255 255 255 68 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat Vent Med on Max Cooling"

# 4. Simulate Bluelink Max Heating (tempvalue=1a, defrost=1, heating1=4) -> no Vent-Only, Seat Heat Med (119 = 0x77)
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 3000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[1], tempvalue[1a], heating1[4], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 1a 00 45 00 10 03 04 00
[Climate]DoorState[0]
EOF
/bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
if grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log"; then
    fail "Vent-Only erroneously ran on Max Heating"
fi
grep -q 'TX \[4 162 8\] 255 255 255 255 119 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat Heat Med (119) on Max Heating"

# 5. Simulate Bluelink Stop -> neutral 0x22 -> 0xFF seat off frame
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC/stop]
EOF
/bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'TX \[4 162 8\] 255 255 255 255 34 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat OFF (34) on stop"

# 6. Test ioniq-autoproj.sh enable/disable/json
J_OFF=$(/bin/sh "$BASE/bin/ioniq-autoproj.sh" json)
[ "$J_OFF" = '{"enabled":false,"watcher":false}' ] || fail "unexpected autoproj off json: $J_OFF"
/bin/sh "$BASE/bin/ioniq-autoproj.sh" enable >/dev/null
J_ON=$(/bin/sh "$BASE/bin/ioniq-autoproj.sh" json)
case "$J_ON" in
    '{"enabled":true,'*) ;;
    *) fail "unexpected autoproj on json: $J_ON" ;;
esac
/bin/sh "$BASE/bin/ioniq-autoproj.sh" disable >/dev/null

echo "rclimate + autoproj: ok"
