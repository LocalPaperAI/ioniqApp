#!/bin/sh
# tests/beta19-features.sh - Regression tests for v2.9.0-beta19 fixes:
#   #201: ioniq-evpanel.sh cold-boot deferral (<75s), 3-file cap, watermark persistence, export lock
#   #206: Remote Climate HV battery preconditioning toggle API + >30 min duration sync
#   #211: AppOSDManager 12V battery-discharge mute v2 (QMLPATCH_VER=15, getMode===120 across all 3 handlers, baked /run copy)
#   #216: Wi-Fi Info AP active state requires wpa_state=COMPLETED + AP/P2P GO + freq > 0
#   #248: deploy/payload.sh fail-closed post-uninstall verification
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# ---- 1. #201: evpanel deferral (<75s), 3-file cold cap, watermark persistence ----
EV_TMP="$TMP/ev201"
mkdir -p "$EV_TMP/base" "$EV_TMP/dlt" "$EV_TMP/evstats" "$EV_TMP/box" "$EV_TMP/bridge"
# Create 6 historical DLT files: files 1..3 have soc=40 (0x50), files 4..6 have soc=80 (0xa0)
for i in 1 2 3; do
    printf 'debugCANFrame CAN ID: 0x2fc, Data: 00 00 18 00 00 00 00 50\n' \
        > "$EV_TMP/dlt/dlt_offlinetrace.20270101_10000${i}.dlt"
done
for i in 4 5 6; do
    printf 'debugCANFrame CAN ID: 0x2fc, Data: 00 00 18 00 00 00 00 a0\n' \
        > "$EV_TMP/dlt/dlt_offlinetrace.20270101_10000${i}.dlt"
done
# Put a unique marker frame ONLY in file 1 (should be skipped by 3-file cold cap!)
printf 'debugCANFrame CAN ID: 0x19f, Data: 00 4d 00 00 00 00 00 00\n' \
    >> "$EV_TMP/dlt/dlt_offlinetrace.20270101_100001.dlt"

echo "10.0 0.0" > "$EV_TMP/uptime"
IONIQAPP_BASE="$EV_TMP/base" IONIQAPP_DLTDIR="$EV_TMP/dlt" \
IONIQ_EVSTATS_TMP="$EV_TMP/evstats" IONIQ_PANELBOX="$EV_TMP/box" \
IONIQAPP_BRIDGE_RUN="$EV_TMP/bridge" IONIQ_UPTIME_FILE="$EV_TMP/uptime" \
IONIQ_USB_EXPORT_LOCK="$EV_TMP/export.lock" \
    /bin/sh "$REPO/backend/ioniq-evpanel.sh" get >/dev/null
sleep 1
# Must still be deferred (no evstats_state written yet while uptime=10 < 75 and no want_now)
[ ! -s "$EV_TMP/base/evstats_state" ] || fail "#201: keeper scanned before 75s uptime without want_now"
# Trigger want_now -> keeper proceeds immediately, caps to 3 newest files (file 1 skipped -> no b12=77)
: > "$EV_TMP/evstats/want_now"
_w=0
while [ ! -s "$EV_TMP/base/evstats_state" ] && [ "$_w" -lt 60 ]; do
    sleep 0.1
    _w=$((_w + 1))
done
[ -s "$EV_TMP/base/evstats_state" ] || fail "#201: keeper did not persist evstats_state after want_now"
grep -q 'soc=80' "$EV_TMP/evstats/line" || fail "#201: expected soc=80 from newest 3 files"
if grep -q 'b12=77' "$EV_TMP/evstats/line"; then
    fail "#201: cold cap failed (read oldest file #1 outside 3-file cap)"
fi
IONIQAPP_BASE="$EV_TMP/base" IONIQAPP_DLTDIR="$EV_TMP/dlt" \
IONIQ_EVSTATS_TMP="$EV_TMP/evstats" IONIQ_PANELBOX="$EV_TMP/box" \
IONIQAPP_BRIDGE_RUN="$EV_TMP/bridge" /bin/sh "$REPO/backend/ioniq-evpanel.sh" stop

# ---- 2. #206: Remote Climate precond API + >30 min duration sync ----
RC="$TMP/rc206"
mkdir -p "$RC/base/bin" "$RC/base/logs" "$RC/run" "$RC/om/iap2"
for f in ioniqapp-ctl.sh ioniq-rclimate.sh ioniq-precond.sh ioniq-lang.sh ioniq-vehicle.sh lang_en.txt; do
    cp "$REPO/backend/$f" "$RC/base/bin/"
done
chmod +x "$RC/base/bin/"*.sh
printf '8\n' > "$RC/base/vehicle_et"
res=$(IONIQAPP_BASE="$RC/base" IONIQAPP_RUNDIR="$RC/run" IONIQAPP_OM_DIR="$RC/om" IONIQAPP_OM_IAP2_DIR="$RC/om/iap2" \
      IONIQAPP_MOCK=1 IQ_EXTRA="on" /bin/sh "$RC/base/bin/ioniqapp-ctl.sh" rclimate_precond)
printf '%s' "$res" | grep -q '"ok":true,"precond":true' || fail "#206: rclimate_precond on failed: $res"
st=$(IONIQAPP_BASE="$RC/base" IONIQAPP_RUNDIR="$RC/run" IONIQAPP_OM_DIR="$RC/om" IONIQAPP_OM_IAP2_DIR="$RC/om/iap2" \
     IONIQAPP_MOCK=1 /bin/sh "$RC/base/bin/ioniqapp-ctl.sh" status)
printf '%s' "$st" | grep -q '"precond":true' || fail "#206: status missing rclimate.precond=true"
# Duration sync: when rclimate max_min=60 (or 90), ioniq-precond.sh start rclimate honours IONIQAPP_PRECOND_MAX_MIN
_got_mm=$(IONIQAPP_BASE="$RC/base" IONIQAPP_RUNDIR="$RC/run" PRECOND_SOURCE=rclimate IONIQAPP_PRECOND_MAX_MIN=90 \
    sh -c '
        MAX_MIN_FILE="'"$RC/base/precond_max_min"'"
        '"$(sed -n '/^read_precond_max_min()/,/^}/p' "$REPO/backend/ioniq-precond.sh")"'
        '"$(sed -n '/^session_max_min()/,/^}/p' "$REPO/backend/ioniq-precond.sh")"'
        session_max_min
    ')
[ "$_got_mm" = "90" ] || fail "#206: session_max_min for rclimate expected 90, got '$_got_mm'"

# ---- 3. #211: patch_osd_main v2 (QMLPATCH_VER=15, getMode===120 across all 3 handlers, baked boolean) ----
OSD="$TMP/osd211"
mkdir -p "$OSD/src" "$OSD/out" "$OSD/base" "$OSD/run/qml/new2.0"
cat > "$OSD/src/mainOSD.qml" <<'QML'
import QtQuick 2.4
Image {
    id : main
    x: 0; y: 0; width: DEVICE_WIDTH; height: ConstantModel.STATUSBAR_HEIGHT
    Connections {
        target: AppOSDEngine
        onOsdData:{
            console.log("data");
            osdLoader.source = ""
        }
        onOsdUpdate:{
            if(updateId !== AppOSDEngine.getId() || specification !== AppOSDEngine.getSpec())
                return

            osdLoader.source = ""
        }
        onOsdBaseData:{
            osdBaseLoader.source = ""

            osdLoader.source = ""
        }
    }
}
QML
python3 - "$REPO/patch/patch_qml.py" "$OSD/src/mainOSD.qml" "$OSD/out/mainOSD.qml" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("pq", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
out = mod.patch_osd_main(open(sys.argv[2], "r", encoding="utf-8").read())
open(sys.argv[3], "w", encoding="utf-8").write(out)
assert "AppOSDEngine.getMode() === 120" in out, "missing getMode() === 120"
assert out.count("if (ioniqIsBattOsd())") == 3, f"expected 3 handler guards, got {out.count('if (ioniqIsBattOsd())')}"
assert "file:///rw_data/ioniqapp/mute_batt_osd" not in out, "unexpected XHR dependency on mute_batt_osd"
PY
grep -q 'QMLPATCH_VER=16' "$REPO/backend/ioniq-qmlpatch.c" || fail "#211: C patcher missing QMLPATCH_VER=16"
grep -q 'QMLPATCH_VER=16' "$REPO/patch/patch_qml.py" || fail "#211: Python patcher missing QMLPATCH_VER=16"
grep -q '"$QMLPATCH_VER" != "16"' "$REPO/systemd/ioniqapp-boot.sh" || fail "#211: boot script missing QMLPATCH_VER=16"

# Verify bake_osd_flags writes true/false directly into staged /run mainOSD.qml in-place
cp "$OSD/out/mainOSD.qml" "$OSD/run/qml/new2.0/mainOSD.qml"
printf '1\n' > "$OSD/base/mute_batt_osd"
BASE="$OSD/base" STAGE="$OSD/run/qml" ALT_STAGE="$OSD/none" THEMES="new2.0" \
sh -c '
    label_floor() { return 0; }
    '"$(sed -n '/^bake_osd_flags()/,/^}/p' "$REPO/systemd/ioniqapp-boot.sh")"'
    '"$(sed -n '/^do_sync_osd()/,/^}/p' "$REPO/systemd/ioniqapp-boot.sh")"'
    do_sync_osd
'
grep -q 'property bool ioniqMuteBattOsd: true' "$OSD/run/qml/new2.0/mainOSD.qml" || fail "#211: bake_osd_flags did not bake true"
rm -f "$OSD/base/mute_batt_osd"
BASE="$OSD/base" STAGE="$OSD/run/qml" ALT_STAGE="$OSD/none" THEMES="new2.0" \
sh -c '
    label_floor() { return 0; }
    '"$(sed -n '/^bake_osd_flags()/,/^}/p' "$REPO/systemd/ioniqapp-boot.sh")"'
    '"$(sed -n '/^do_sync_osd()/,/^}/p' "$REPO/systemd/ioniqapp-boot.sh")"'
    do_sync_osd
'
grep -q 'property bool ioniqMuteBattOsd: false' "$OSD/run/qml/new2.0/mainOSD.qml" || fail "#211: bake_osd_flags did not bake false"

# ---- 4. #216: Wi-Fi Info AP active requires wpa_state=COMPLETED + AP/P2P GO + freq > 0 ----
W216="$TMP/wifi216"
mkdir -p "$W216/bin" "$W216/base/bin" "$W216/run" "$W216/om/iap2" "$W216/ctrl" "$W216/net/wlan0/statistics"
cp "$REPO/backend/"*.sh "$REPO/backend/"lang_*.txt "$W216/base/bin/"
printf '00:11:22:33:44:55\n' > "$W216/net/wlan0/address"
printf '100\n' > "$W216/net/wlan0/statistics/rx_bytes"
printf '200\n' > "$W216/net/wlan0/statistics/tx_bytes"
: > "$W216/ctrl/wlan0"
: > "$W216/mounts"
# Mock wpa_cli returning SCANNING / freq=0 first, then COMPLETED / AP / freq=5180
cat > "$W216/bin/wpa_cli" <<'EOF'
#!/bin/sh
cat "$MOCK_WSTAT"
EOF
cat > "$W216/bin/iw" <<'EOF'
#!/bin/sh
if [ "$3" = "station" ]; then exit 0; fi
echo "Interface wlan0"
echo "  type AP"
EOF
chmod +x "$W216/bin/wpa_cli" "$W216/bin/iw"
sed -e "s|/proc/mounts|$W216/mounts|g" \
    -e "s|/sys/class/net|$W216/net|g" \
    -e "s|/rw_data/om|$W216/om|g" \
    -e "s|/tmp/wpa_ctrl|$W216/ctrl|g" \
    -e 's|^ap_is_actually_running() {|ap_is_actually_running() { return 0;|' \
    "$REPO/backend/ioniqapp-ctl.sh" > "$W216/base/bin/ioniqapp-ctl.sh"

cat > "$W216/wstat.init" <<'EOF'
wpa_state=SCANNING
mode=AP
ssid=IONIQ6-CarPlay
freq=0
EOF
out_init=$(PATH="$W216/bin:$PATH" MOCK_WSTAT="$W216/wstat.init" \
    IONIQAPP_BASE="$W216/base" IONIQAPP_RUNDIR="$W216/run" IONIQAPP_IAP2_RUN="$W216/run" \
    IONIQAPP_OM_DIR="$W216/om" IONIQAPP_OM_IAP2_DIR="$W216/om/iap2" \
    WPA_CTRL="$W216/ctrl" IONIQ_SYS_CLASS_NET="$W216/net" \
    IQ_ACTION=status /bin/sh "$W216/base/bin/ioniqapp-ctl.sh" </dev/null 2>/dev/null)
case "$out_init" in
    *'"ap_active":false'*'"mode":"disconnected"'*) ;;
    *) fail "#216: SCANNING/freq=0 reported AP active: $out_init" ;;
esac

cat > "$W216/wstat.up" <<'EOF'
wpa_state=COMPLETED
mode=AP
ssid=IONIQ6-CarPlay
freq=5180
EOF
out_up=$(PATH="$W216/bin:$PATH" MOCK_WSTAT="$W216/wstat.up" \
    IONIQAPP_BASE="$W216/base" IONIQAPP_RUNDIR="$W216/run" IONIQAPP_IAP2_RUN="$W216/run" \
    IONIQAPP_OM_DIR="$W216/om" IONIQAPP_OM_IAP2_DIR="$W216/om/iap2" \
    WPA_CTRL="$W216/ctrl" IONIQ_SYS_CLASS_NET="$W216/net" \
    IQ_ACTION=status /bin/sh "$W216/base/bin/ioniqapp-ctl.sh" </dev/null 2>/dev/null)
case "$out_up" in
    *'"ap_active":true'*'"mode":"ap"'*) ;;
    *) fail "#216: COMPLETED/AP/freq=5180 did not report AP active: $out_up" ;;
esac

# ---- 5. #248: deploy/payload.sh fail-closed post-uninstall check ----
U248="$TMP/uninst248"
mkdir -p "$U248/usb" "$U248/base" "$U248/systemd/multi-user.target.wants"
: > "$U248/usb/uninstall-ioniqapp"
: > "$U248/systemd/ioniqapp.service"
ln -s "$U248/systemd/ioniqapp.service" "$U248/systemd/multi-user.target.wants/ioniqapp.service"
# Make systemd dir read-only so rm -f fails (simulating ro rootfs failure)
chmod 555 "$U248/systemd" "$U248/systemd/multi-user.target.wants"
if [ "$(id -u)" != "0" ]; then
    if IONIQAPP_BASE="$U248/base" IONIQAPP_SYSTEMD_DIR="$U248/systemd" IONIQAIO_NO_CHAIN=1 \
       /bin/sh "$REPO/deploy/payload.sh" "$U248/usb" >/dev/null 2>&1; then
        fail "#248: payload.sh uninstall must fail closed when ioniqapp.service persists"
    fi
    [ ! -e "$U248/usb/IONIQAPP-UNINSTALLED.txt" ] || fail "#248: wrote IONIQAPP-UNINSTALLED.txt despite persisted unit"
    grep -q 'FAIL: uninstall incomplete' "$U248/usb/IONIQAPP-INSTALL.log" || fail "#248: missing FAIL log line"
fi
# Now make writable -> clean uninstall succeeds and writes IONIQAPP-UNINSTALLED.txt
chmod 755 "$U248/systemd" "$U248/systemd/multi-user.target.wants"
mkdir -p "$U248/base"
: > "$U248/usb/uninstall-ioniqapp"
IONIQAPP_BASE="$U248/base" IONIQAPP_SYSTEMD_DIR="$U248/systemd" IONIQAIO_NO_CHAIN=1 \
    /bin/sh "$REPO/deploy/payload.sh" "$U248/usb" >/dev/null 2>&1 || fail "#248: clean uninstall failed"
[ -f "$U248/usb/IONIQAPP-UNINSTALLED.txt" ] || fail "#248: missing IONIQAPP-UNINSTALLED.txt on clean uninstall"
[ ! -e "$U248/systemd/ioniqapp.service" ] || fail "#248: unit still exists after clean uninstall"
[ ! -L "$U248/systemd/multi-user.target.wants/ioniqapp.service" ] || fail "#248: symlink still exists"

echo "tests/beta19-features.sh: PASS"
