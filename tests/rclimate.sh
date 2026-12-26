#!/bin/sh
# Automated simulation test for Bluelink Remote Climate v2 (ioniq-rclimate.sh)
# and Auto-open Projection (ioniq-autoproj.sh)
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
cleanup_tmp() {
    for _pf in "$TMP"/run/*.pid; do
        [ -f "$_pf" ] || continue
        _p=$(cat "$_pf" 2>/dev/null || true)
        [ -n "$_p" ] && kill "$_p" 2>/dev/null || true
    done
    rm -rf "$TMP" 2>/dev/null || { sleep 0.2; rm -rf "$TMP" 2>/dev/null || true; }
}
trap cleanup_tmp EXIT

BASE="$TMP/base"
RUNDIR="$TMP/run"
DLTDIR="$TMP/dlt"
FEED="$TMP/feed.txt"
mkdir -p "$BASE/bin" "$BASE/logs" "$RUNDIR" "$DLTDIR"

cp "$ROOT/backend/ioniq-rclimate.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniq-autoheat.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniq-autoproj.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniqapp-ctl.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniq-lang.sh" "$BASE/bin/"
cp "$ROOT/backend/ioniq-vehicle.sh" "$BASE/bin/"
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

# 2. Simulate normal Bluelink start (tempvalue=10 = 22.0 C, heating1=0, defrost=0) in Smart Vent-Only -> keeps normal A/C cooling/heating!
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[10], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 10 00 41 00 00 03 04 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=27.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
if grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log"; then
    fail "Smart Vent-Only erroneously disabled A/C on normal Bluelink start"
fi
grep -q 'HVAC: applying air-intake override (Fresh Air)' "$BASE/logs/remote-climate.log" || fail "missing Fresh Air override on normal start"
grep -q 'TX \[4 162 8\] 255 255 255 255 68 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat Vent Med (68) on normal warm start"

# 2b. Simulate Bluelink Max Heating (tempvalue=1a, defrost=1, heating1=4) in Smart Vent-Only when WARM (27.0 C >= 22 C) -> converts to Vent-Only!
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 1500 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[1], tempvalue[1a], heating1[4], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 10 1a 00 00 00 03 10 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=27.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'HVAC: Smart Vent-Only triggered on Max Heating' "$BASE/logs/remote-climate.log" || fail "Smart Vent-Only did not trigger on warm Max Heating"
grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log" || fail "Smart Vent-Only did not apply Vent-Only HVAC on warm Max Heating"
grep -q 'SetCCANMicomRecv ay 11 3 155 8 16 25 0 0 0 3 16 0' "$BASE/logs/remote-climate.log" || fail "missing C-CAN 0x039B Vent-Only start replacement (d1=25 = 26.5 C non-HI max, defrost=0) at 27.0 C"
grep -q 'SetCCANMicomRecv ay 11 3 155 8 16 25 0 0 0 0 0 0' "$BASE/logs/remote-climate.log" || fail "missing C-CAN 0x039B Vent-Only hold replacement (d1=25 = 26.5 C non-HI max, defrost=0) at 27.0 C"
grep -q 'TX \[4 159 8\] 255 255 255 47 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Front Defrost cancel -> Face+Feet (47)"
grep -q 'TX \[4 160 8\] 25 255 255 255 255 255 25 255' "$BASE/logs/remote-climate.log" || fail "missing non-HI 26.5 C setpoint override (25)"
grep -q 'TX \[4 161 8\] 255 63 255 255 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Rear Defogger OFF (0x04A1 d1=63)"
grep -q 'TX \[4 159 8\] 255 255 255 255 63 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing explicit AUTO OFF (0x049F d4=63)"
grep -q 'TX \[4 202 8\] 255 255 255 255 255 255 127 255' "$BASE/logs/remote-climate.log" || fail "missing Steering Wheel Heater cancel press (127)"
grep -q 'TX \[4 159 8\] 255 95 255 255 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing blower step 4 (95)"
grep -q 'TX \[4 159 8\] 255 255 255 255 255 63 255 255' "$BASE/logs/remote-climate.log" || fail "missing A/C OFF (63)"
grep -q 'TX \[4 160 8\] 255 255 247 255 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing PTC HEAT OFF (247)"
grep -q 'TX \[4 159 8\] 255 255 255 255 243 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Fresh Air (243)"
grep -q 'TX \[4 162 8\] 255 255 255 255 68 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat Vent Med (68) on warm Max Heating -> Vent-Only"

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
IONIQAPP_SIM_TEMP_C=27.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
if grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log"; then
    fail "Smart Vent-Only erroneously disabled A/C during Max Cooling (LO)"
fi
grep -q 'HVAC: applying air-intake override (Fresh Air)' "$BASE/logs/remote-climate.log" || fail "missing Fresh Air override on Max Cooling"
grep -q 'TX \[4 162 8\] 255 255 255 255 68 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat Vent Med on Max Cooling"

# 4. Simulate Bluelink Max Heating (tempvalue=1a, defrost=1, heating1=4) when COLD (8.0 C < 22 C) -> keeps Max Heating + Seat Heat Med (119 = 0x77)
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 3000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[1], tempvalue[1a], heating1[4], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 1a 00 45 00 10 03 04 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=8.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
if grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log"; then
    fail "Vent-Only erroneously ran on cold Max Heating"
fi
grep -q 'TX \[4 162 8\] 255 255 255 255 119 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Seat Heat Med (119) on cold Max Heating"

# 4b. Simulate Always Vent-Only (vent_only=always) on normal Bluelink start -> applies Vent-Only
/bin/sh "$BASE/bin/ioniq-rclimate.sh" set vent_only=always >/dev/null
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 3500 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[10], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 10 00 41 00 00 03 04 00
[Climate]DoorState[0]
EOF
/bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log" || fail "Always Vent-Only did not trigger on normal start"
/bin/sh "$BASE/bin/ioniq-rclimate.sh" set vent_only=smart >/dev/null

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

# 7. Test 24-hour (1440 min -> extend:"95") + seats_heat=auto + seats_vent=auto & ioniqapp-ctl.sh status fast-path JSON
IQ_ACTION=rclimate_set IQ_EXTRA="seats_heat=auto,seats_vent=auto,vent_only=off,recirc=stock,min_min=1440,max_min=1440" \
    /bin/sh "$BASE/bin/ioniqapp-ctl.sh" >/dev/null
J24=$(/bin/sh "$BASE/bin/ioniq-rclimate.sh" json)
case "$J24" in
    *'"seats_heat":"auto"'*'"seats_vent":"auto"'*'"min_min":1440'*'"max_min":1440'*'"extend":"95"'*) ;;
    *) fail "unexpected 24h rclimate json: $J24" ;;
esac

IQ_ACTION=autoheat_set IQ_EXTRA="drv=auto,pas=door,wheel=auto,t_wheel=8,drv_t1=10,drv_t2=5,drv_t3=0,pas_t1=7,pas_t2=3,pas_t3=-2,vent_ign=door,vent_t1=22,vent_t2=26,vent_t3=30" \
    /bin/sh "$BASE/bin/ioniqapp-ctl.sh" >/dev/null

ST_JSON=$(IQ_ACTION=status /bin/sh "$BASE/bin/ioniqapp-ctl.sh")
case "$ST_JSON" in
    *'"vent_ign":"door"'*'"vent_t1":22'*'"vent_t2":26'*'"vent_t3":30'*'"rclimate":{"seats":"auto","seats_heat":"auto","seats_vent":"auto"'*'"min_min":1440,"max_min":1440,"extend":"95"'*) ;;
    *) fail "unexpected ioniqapp-ctl.sh status fast-path json: $ST_JSON" ;;
esac

# 8. Temperature-dependent seats_heat=auto & seats_vent=auto with autoheat.conf thresholds:
#   (a) At 4.0 C (< drv_t2=5 -> Med 7, < pas_t1=7 -> Low 6) -> 0x76 = 118 (+ steering wheel 0x04CA 127 -> 63)
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 4000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[12], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 12 00 41 00 00 03 04 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=4.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'TX \[4 162 8\] 255 255 255 255 118 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing split Driver Med + Passenger Low (0x76 = 118) at 4.0 C"
grep -q 'TX \[4 202 8\] 255 255 255 255 255 255 127 255' "$BASE/logs/remote-climate.log" || fail "missing steering wheel press (0x04CA d6=127) at 4.0 C"
grep -q 'TX \[4 202 8\] 255 255 255 255 255 255 63 255' "$BASE/logs/remote-climate.log" || fail "missing steering wheel release (0x04CA d6=63) at 4.0 C"

#   (b) At 15.0 C (neutral deadband: >= 10 C heat & < 22 C vent) -> seats stay OFF
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 5000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[10], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 10 00 41 00 00 03 04 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=15.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
if grep -q 'TX \[4 162 8\]' "$BASE/logs/remote-climate.log"; then
    fail "seats erroneously activated in neutral 15.0 C deadband"
fi
if grep -q 'TX \[4 202 8\]' "$BASE/logs/remote-climate.log"; then
    fail "wheel erroneously activated in neutral 15.0 C deadband"
fi

#   (c) At 27.0 C (>= vent_t2=26, < vent_t3=30) -> Front Seat Vent Med (4 -> 0x44 = 68)
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 6000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[0c], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 0c 00 41 00 00 03 04 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=27.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'TX \[4 162 8\] 255 255 255 255 68 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Front Seat Vent Med (0x44 = 68) at 27.0 C"

# 9. Exact Issue #24 regression (@MMMZZZZ 2026-12-26 00:22:29 Bluelink Max-Heat test):
#   (a) Sleeping-car pre-IGN3 wakeup split: Center Receive Data arrives while IGN3=0 (CAN asleep -> no temp),
#       then IGN3=1 wakes CAN at 15.0 C (= vent_t1=15) when DoorState[0] arrives -> re-probes & converts to Vent-Only + Seat Vent Low (51 = 0x33)!
IQ_ACTION=autoheat_set IQ_EXTRA="drv=auto,pas=door,wheel=auto,t_wheel=14,drv_t1=13,drv_t2=12,drv_t3=10,pas_t1=13,pas_t2=12,pas_t3=10,vent_ign=door,vent_t1=15,vent_t2=26,vent_t3=28" \
    /bin/sh "$BASE/bin/ioniqapp-ctl.sh" >/dev/null
IQ_ACTION=rclimate_set IQ_EXTRA="seats_heat=auto,seats_vent=auto,vent_only=smart,vent_fan=4,recirc=fresh,min_min=15,max_min=360" \
    /bin/sh "$BASE/bin/ioniqapp-ctl.sh" >/dev/null
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 7000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
2026-12-26 00:22:29  [REQUEST]Remote Start URI[/evc/startFATC]
2026-12-26 00:22:29  [REQUEST]Center Receive Data : duration[0], airctrl[1], defrost[1], heating1[4], tempvalue[1a], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
2026-12-26 00:22:29  [Climate]startEVRClimateControlService() MICOM_POWER.IGN3[0]
EOF
IONIQAPP_SIM_TEMP_C=none /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'Smart Vent-Only waiting/kept Max Heating \[request\]' "$BASE/logs/remote-climate.log" || fail "missing pre-IGN3 wakeup log on sleeping car"

cat > "$FEED" <<'EOF'
2026-12-26 00:22:30  [DATA][MICOM][POWER]0x8340 ACC[0], IGN[0], IGN3[1], Moving[0], Stationary[0], IGNAfter8.5[0], TmuEnd[0], RPM[0], EvRdy[0], DTE[0]
2026-12-26 00:22:30  EVRemoteServiceSendIG3Rly() TMU11 [3 9b][8] 10 1a 00 01 00 03 10 00
2026-12-26 00:22:30  [Climate]DoorState[0], IGN[0], ACC[0]
EOF
IONIQAPP_SIM_TEMP_C=15.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 're-probing outside temperature after IGN3/MCAN wakeup' "$BASE/logs/remote-climate.log" || fail "did not re-probe outside temp on DoorState[0]"
grep -q 'Smart Vent-Only triggered on Max Heating \[doorstate_wakeup\]' "$BASE/logs/remote-climate.log" || fail "Smart Vent-Only did not trigger after DoorState[0] wakeup at 15.0 C"
grep -q 'HVAC: applying Vent-Only' "$BASE/logs/remote-climate.log" || fail "missing Vent-Only HVAC on #24 15.0 C Max Heating"
grep -q 'SetCCANMicomRecv ay 11 3 155 8 16 7 0 0 0 3 16 0' "$BASE/logs/remote-climate.log" || fail "missing C-CAN 0x039B Vent-Only start replacement (d1=7 = 17.5 C clamp, defrost=0) at 15.0 C"
grep -q 'SetCCANMicomRecv ay 11 3 155 8 16 7 0 0 0 0 0 0' "$BASE/logs/remote-climate.log" || fail "missing C-CAN 0x039B Vent-Only hold replacement (d1=7 = 17.5 C clamp, defrost=0) at 15.0 C"
grep -q 'TX \[4 159 8\] 255 255 255 47 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Front Defrost cancel (47) on #24"
grep -q 'TX \[4 160 8\] 7 255 255 255 255 255 7 255' "$BASE/logs/remote-climate.log" || fail "missing M-CAN 17.5 C setpoint (7) on #24"
grep -q 'TX \[4 161 8\] 255 63 255 255 255 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Rear Defogger OFF (63) on #24"
grep -q 'TX \[4 202 8\] 255 255 255 255 255 255 127 255' "$BASE/logs/remote-climate.log" || fail "missing Wheel Heater cancel (127) on #24"
grep -q 'TX \[4 162 8\] 255 255 255 255 51 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing Front Seat Vent Low (51 = 0x33) at 15.0 C = vent_t1=15"

#   (b) Late TmsRemoteApp TMU11 hold line after override + IGN3=0 -> extend_launch Cycle 2:
#       - Must NOT let late TmsRemoteApp 10 1a 00 01 00 00 00 00 overwrite Vent-Only EXT_START_FRAME / EXT_HOLD_FRAME!
#       - Must call SetCANFixedMicomRecv with verified ayiii signature (2 4 241 12 2 1 / 0)!
#       - Must update Cycle-2 0x039B target to current outside temp (20.0 C -> d1=12 = 0x0c, defrost=0)!
: > "$BASE/logs/remote-climate.log"
echo 7900 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
2026-12-26 00:22:38  EVRemoteServiceSendIG3Rly() TMU11 [3 9b][8] 10 1a 00 01 00 00 00 00
2026-12-26 00:37:30  [DATA][MICOM][POWER]0x8340 ACC[0], IGN[0], IGN3[0], Moving[0], Stationary[0], IGNAfter8.5[0], TmuEnd[0], RPM[0], EvRdy[0], DTE[0]
EOF
IONIQAPP_SIM_TEMP_C=20.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'SetCANFixedMicomRecv ayiii 2 4 241 12 2 1' "$BASE/logs/remote-climate.log" || fail "missing SetCANFixedMicomRecv ayiii 2 4 241 12 2 1 in extend_launch"
grep -q 'SetCANFixedMicomRecv ayiii 2 4 241 12 2 0' "$BASE/logs/remote-climate.log" || fail "missing SetCANFixedMicomRecv ayiii 2 4 241 12 2 0 in extend_launch"
grep -q 'SetCCANMicomRecv ay 11 3 155 8 16 12 0 0 0 3 16 0' "$BASE/logs/remote-climate.log" || fail "extend_launch Cycle 2 did not send Vent-Only 0x039B start (d1=12 = 20.0 C, defrost=0)"
grep -q 'SetCCANMicomRecv ay 11 3 155 8 16 12 0 0 0 0 0 0' "$BASE/logs/remote-climate.log" || fail "extend_launch Cycle 2 did not send Vent-Only 0x039B hold (d1=12 = 20.0 C, defrost=0)"
if grep -q 'SetCCANMicomRecv ay 11 3 155 8 16 26' "$BASE/logs/remote-climate.log"; then
    fail "extend_launch Cycle 2 replayed Max Heating 0x1a (26) instead of Vent-Only target!"
fi

#   (c) Vehicle ON (EvRdy=1) while ioniq-autoheat set Driver Seat Cooling (drv=1, pas=0):
#       - Must send 0xF2 (242 = driver 0xF untouched, passenger 0x2 OFF), NOT 0x22 (34) which clobbered driver seat!
: > "$BASE/logs/remote-climate.log"
printf 'pending=0\ndrv=1\npas=0\n' > "$RUNDIR/autoheat.ign_seats"
echo 8100 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
2026-12-26 01:00:55  [DATA][MICOM][POWER]0x8340 ACC[1], IGN[1], IGN3[1], Moving[0], Stationary[1], IGNAfter8.5[0], TmuEnd[0], RPM[0], EvRdy[1], DTE[0]
EOF
/bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'TX \[4 162 8\] 255 255 255 255 242 255 255 255' "$BASE/logs/remote-climate.log" || fail "missing selective 0xF2 (242) preserving driver seat on Vehicle ON"
if grep -q 'TX \[4 162 8\] 255 255 255 255 34 255 255 255' "$BASE/logs/remote-climate.log"; then
    fail "rclimate sent 0x22 (34) on Vehicle ON and clobbered driver seat set by autoheat!"
fi

#   (d) Vehicle ON when ioniq-autoheat set BOTH front seats (drv=1, pas=1) -> must skip 0x04A2 OFF completely (0xFF)!
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
printf 'pending=0\ndrv=1\npas=1\n' > "$RUNDIR/autoheat.ign_seats"
echo 9000 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[0], tempvalue[10], heating1[0], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 10 10 00 00 00 03 10 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=24.0 /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
: > "$BASE/logs/remote-climate.log"
cat > "$FEED" <<'EOF'
[DATA][MICOM][POWER]0x8340 ACC[1], IGN[1], IGN3[1], Moving[0], Stationary[1], IGNAfter8.5[0], TmuEnd[0], RPM[0], EvRdy[1], DTE[0]
EOF
/bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'keeping both front seats set by autoheat (0xFF)' "$BASE/logs/remote-climate.log" || fail "did not preserve both front seats when drv=1 pas=1"
if grep -q 'TX \[4 162 8\]' "$BASE/logs/remote-climate.log"; then
    fail "rclimate transmitted 0x04A2 OFF when autoheat owned both front seats!"
fi
rm -f "$RUNDIR/autoheat.ign_seats"

#   (e) Hot summer day (29.0 C > 26.5 C) + live DATC 0x382 readback showing A/C still ON -> triggers bounded AUTO OFF + A/C OFF + HEAT OFF retry!
: > "$BASE/logs/remote-climate.log"
rm -f "$RUNDIR/rclimate.idx" "$RUNDIR/rclimate.st"
echo 9500 > "$IONIQAPP_NOW_FILE"
cat > "$FEED" <<'EOF'
[RSC] Remote Start URI[/evc/startFATC]
[RSC] [REQUEST] Center Receive Data : airctrl[1], defrost[1], tempvalue[1a], heating1[4], seatdrv[0], seatast[0], seatrl[0], seatrr[0]
[Climate] EVRemoteServiceSendIG3Rly() TMU11 [03 9b][8] 10 1a 00 01 00 03 10 00
[Climate]DoorState[0]
EOF
IONIQAPP_SIM_TEMP_C=29.0 \
IONIQAPP_SIM_PROBE_JSON='{"ok":true,"has_temp":true,"temp_c":29.0,"seats":[1,0,0,0],"hvac":{"seen":true,"active":true,"driver_only_seen":true,"driver_only":false,"ac_seen":true,"ac":true,"auto_seen":true,"auto":true,"recirc_seen":true,"recirc":false,"blower_seen":true,"blower":1,"target_seen":true,"target_c":26.5}}' \
    /bin/sh "$BASE/bin/ioniq-rclimate.sh" sim_once
grep -q 'HVAC READBACK: {' "$BASE/logs/remote-climate.log" || fail "missing live 0x382 HVAC READBACK log"
grep -q 'HVAC RETRY: DATC 0x382 still reports A/C=ON -> escalating TMU11 hold to 26.5 C (d1=25)' "$BASE/logs/remote-climate.log" || fail "did not escalate TMU11 hold to d1=25 when 0x382 reported ac:true"
grep -q 'TX \[4 160 8\] 25 255 255 255 255 255 25 255' "$BASE/logs/remote-climate.log" || fail "missing 0x04A0 d0=25,d6=25 escalation pulse on ac:true retry"
grep -q 'SEATS READBACK' "$BASE/logs/remote-climate.log" || fail "missing SEATS READBACK log when seats array is present in probe JSON"

# 10. Test CarPlay Ultra pre-flight capability & Split-Screen warning checks (addioCable#74)
printf '0\n' > "$BASE/mock_cp_ultra_ready"
U_OLD=$(IQ_ACTION=carplay_ultra_style IQ_EXTRA=ultra /bin/sh "$BASE/bin/ioniqapp-ctl.sh")
case "$U_OLD" in
    *'"ok":false'*'"error":"outdated_addiocable"'*'v1.2.48+'*) ;;
    *) fail "expected outdated_addiocable refusal when ultra_ready=0, got: $U_OLD" ;;
esac

printf '1\n' > "$BASE/mock_cp_ultra_ready"
printf '1\n' > "$BASE/mock_cp_split"
U_SPL=$(IQ_ACTION=carplay_ultra_style IQ_EXTRA=ultra /bin/sh "$BASE/bin/ioniqapp-ctl.sh")
case "$U_SPL" in
    *'"ok":true'*'"ultra_style":"ultra"'*'"split_screen":true'*'1280x720'*) ;;
    *) fail "expected split_screen:true warning response when mock_cp_split=1, got: $U_SPL" ;;
esac
ST_SPL=$(IQ_ACTION=status /bin/sh "$BASE/bin/ioniqapp-ctl.sh")
case "$ST_SPL" in
    *'"ultra_ready":true,"split_screen":true'*) ;;
    *) fail "missing ultra_ready:true,split_screen:true in status json: $ST_SPL" ;;
esac
rm -f "$BASE/mock_cp_ultra_ready" "$BASE/mock_cp_split"

# 11. Non-mock (IONIQAPP_MOCK=0) cmd_status & CarPlay cache regression test (#20 / #29: set -u RUNDIR crash)
mkdir -p "$TMP/om_iap2" "$TMP/iap2_run"
printf 'ELF_FAKE_cpaac.split_MARKER\n' > "$TMP/om_iap2/libcpaac.so"
printf 'bplist00\n' > "$TMP/om_iap2/vspi.bplist"
python3 - "$TMP/wt.itz" <<'PY'
import sys
open(sys.argv[1], "wb").write(b"hdr" + b"/node/APP_SETTING_CONNECTIVITY_APPLE_CARPLAY_SS" + (b"\x00" * 85) + b"1" + b"\x00")
PY

LIVE_ST=$(IONIQAPP_MOCK=0 IONIQAPP_OM_IAP2_DIR="$TMP/om_iap2" IONIQAPP_WT_ITZ="$TMP/wt.itz" IONIQAPP_IAP2_RUN="$TMP/iap2_run" \
    IQ_ACTION=status /bin/sh "$BASE/bin/ioniqapp-ctl.sh") || fail "IONIQAPP_MOCK=0 cmd_status failed"
printf '%s\n' "$LIVE_ST" | python3 -m json.tool >/dev/null || fail "IONIQAPP_MOCK=0 cmd_status emitted invalid JSON: $LIVE_ST"
case "$LIVE_ST" in
    *'"ok":true,"mock":false'*'"ultra_ready":true,"split_screen":true'*) ;;
    *) fail "unexpected IONIQAPP_MOCK=0 cmd_status JSON: $LIVE_ST" ;;
esac
[ -r "$RUNDIR/cp_ultra_ready.cache" ] || fail "missing $RUNDIR/cp_ultra_ready.cache after IONIQAPP_MOCK=0 status"
[ -r "$RUNDIR/cp_wt_split.cache" ] || fail "missing $RUNDIR/cp_wt_split.cache after IONIQAPP_MOCK=0 status"

printf 'ELF_OLD_WITHOUT_MARKER\n' > "$TMP/om_iap2/libcpaac.so"
rm -f "$RUNDIR/cp_ultra_ready.cache"
LIVE_OLD=$(IONIQAPP_MOCK=0 IONIQAPP_OM_IAP2_DIR="$TMP/om_iap2" IONIQAPP_WT_ITZ="$TMP/wt.itz" IONIQAPP_IAP2_RUN="$TMP/iap2_run" \
    IQ_ACTION=carplay_ultra_style IQ_EXTRA=ultra /bin/sh "$BASE/bin/ioniqapp-ctl.sh") || fail "IONIQAPP_MOCK=0 carplay_ultra_style failed"
case "$LIVE_OLD" in
    *'"ok":false'*'"error":"outdated_addiocable"'*) ;;
    *) fail "expected non-mock outdated_addiocable refusal, got: $LIVE_OLD" ;;
esac

# 12. IONIQ 6 non-Bluelink can0 12V fallback in ioniq-evpanel.sh (#28: slotICU_BS2SoC DLT + ev-12v-soc bridge)
cp "$ROOT/backend/ioniq-evpanel.sh" "$BASE/bin/"
mkdir -p "$TMP/dlt_ev" "$TMP/ev_tmp" "$TMP/ev_box" "$TMP/ev_br"
cat > "$TMP/dlt_ev/dlt_offlinetrace.20261226_120000.dlt" <<'EOF'
[AppHome][101][void QCANControllerListener::debugCANFrame(const SQCanFrame*)][1200] CAN ID: 0x0bc2fa02, Data: 00 00 10 00 00 00 00 96
[AppHome][101][void QCANControllerListener::debugCANFrame(const SQCanFrame*)][1201] CAN ID: 0x09425502, Data: 00 00 00 23 00 00 00 00
[AppHome][101][void AppHomeModel::slotICU_BS2SoC(int)][13937] 86
EOF
EV_OUT1=$(IONIQAPP_MOCK=0 IONIQAPP_DLTDIR="$TMP/dlt_ev" IONIQAPP_BRIDGE_RUN="$TMP/ev_br" \
    IONIQ_EVSTATS_TMP="$TMP/ev_tmp" IONIQ_PANELBOX="$TMP/ev_box" \
    /bin/sh "$BASE/bin/ioniq-evpanel.sh" keeper >/dev/null 2>&1 || true; cat "$TMP/ev_tmp/line" 2>/dev/null || echo "")
case "$EV_OUT1" in
    *'soc=75'*'elw=350'*'b12=86'*) ;;
    *) fail "expected slotICU_BS2SoC b12=86 in ioniq-evpanel.sh line, got: $EV_OUT1" ;;
esac
printf '88\n' > "$TMP/ev_br/ev-12v-soc"
EV_GET=$(IONIQAPP_MOCK=0 IONIQAPP_DLTDIR="$TMP/dlt_ev" IONIQAPP_BRIDGE_RUN="$TMP/ev_br" \
    IONIQ_EVSTATS_TMP="$TMP/ev_tmp" IONIQ_PANELBOX="$TMP/ev_box" \
    /bin/sh "$BASE/bin/ioniq-evpanel.sh" get)
case "$EV_GET" in
    *'b12=88'*) ;;
    *) fail "expected bridge ev-12v-soc b12=88 in ioniq-evpanel.sh get, got: $EV_GET" ;;
esac

echo "rclimate + autoproj: ok"
