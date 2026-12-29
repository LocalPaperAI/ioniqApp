#!/bin/sh
# tests/sli-3mode.sh - Regression tests for the 3-mode ISLA 0x04AE fallback toggle (Tucson NX4 & friends)
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)

cleanup() {
    for _pf in "$TMP/run/sli.pgid" "$TMP/run/camnav.pgid"; do
        if [ -f "$_pf" ]; then
            _p=$(cat "$_pf" 2>/dev/null || true)
            [ -n "$_p" ] && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
        fi
    done
    rm -rf "$TMP"
}
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export IONIQAPP_BASE="$TMP/base"
export IONIQAPP_RUNDIR="$TMP/run"
export IONIQAPP_APPSETUP_SHARE="$TMP/appsetup"
export IONIQAPP_VER_DIR="$TMP/ver"
export IONIQAPP_ETC_VER="$TMP/etc-version.txt"
export IONIQAPP_MOUNTS_FILE="$TMP/mounts"
export IONIQAPP_MOCK=1
export IONIQAPP_ALLOW_MOCK_MOUNT=1
mkdir -p "$IONIQAPP_BASE" "$IONIQAPP_RUNDIR" "$IONIQAPP_VER_DIR" \
         "$IONIQAPP_APPSETUP_SHARE/qml_eco3.0/components/mainComponents"
: > "$IONIQAPP_MOUNTS_FILE"

# Unknown-car version stamp (Tucson NX4 is not in the family table)
printf 'NX4_E.001.002.260820\n' > "$IONIQAPP_VER_DIR/NX4_E.001.002.260820"

SLI="$REPO/backend/ioniq-sli.sh"

# Source the helper with a harmless command so its functions become callable
. "$SLI" state >/dev/null

# 1. Unknown car without the marker: family detection refuses (unknown), no 0x04AE
_fam=$(detect_usm_can_family)
case "$_fam" in
    unknown:*) ;;
    *) fail "expected unknown family for NX4 without marker, got: $_fam" ;;
esac

# 2. 3mode_on writes the marker and flips detection to the Elantra-confirmed 0x04AE family
OUT=$(sh "$SLI" 3mode_on)
[ "$OUT" = "on" ] || fail "3mode_on returned: $OUT"
[ -f "$IONIQAPP_BASE/sli_3mode" ] || fail "3mode_on did not create $IONIQAPP_BASE/sli_3mode"
_fam=$(detect_usm_can_family)
[ "$_fam" = "04ae:sli_3mode" ] || fail "expected 04ae:sli_3mode after 3mode_on, got: $_fam"

# 3. With a mode active, 3mode_on re-arms the watcher (mock: apply runs without error)
sh "$SLI" oem >/dev/null
grep -q '"mode":"oem"' "$IONIQAPP_RUNDIR/sli.json" || fail "sli.json should carry the active mode"

# 4. 3mode_off removes the marker; detection returns to refusing unknown
OUT=$(sh "$SLI" 3mode_off)
[ "$OUT" = "off" ] || fail "3mode_off returned: $OUT"
[ ! -e "$IONIQAPP_BASE/sli_3mode" ] || fail "3mode_off did not remove the marker"
_fam=$(detect_usm_can_family)
case "$_fam" in
    unknown:*) ;;
    *) fail "expected unknown family again after 3mode_off, got: $_fam" ;;
esac

# 5. ctl JSON wiring: IQ_ACTION=sli_3mode reflects the marker in /api/status
CTL="$REPO/backend/ioniqapp-ctl.sh"
export IQ_EXTRA=on
OUT=$(sh "$CTL" sli_3mode)
case "$OUT" in
    *'"enabled":true'*) ;;
    *) fail "ctl sli_3mode on returned: $OUT" ;;
esac
[ -f "$IONIQAPP_BASE/sli_3mode" ] || fail "ctl did not create the marker"

export IQ_EXTRA=off
OUT=$(sh "$CTL" sli_3mode)
case "$OUT" in
    *'"enabled":false'*) ;;
    *) fail "ctl sli_3mode off returned: $OUT" ;;
esac
[ ! -e "$IONIQAPP_BASE/sli_3mode" ] || fail "ctl did not remove the marker"

# 6. Status JSON exposes sli.three_mode and the camnav object
sh "$SLI" off >/dev/null
export IQ_EXTRA=on
sh "$CTL" camnav_set >/dev/null
OUT=$(sh "$CTL" status)
case "$OUT" in
    *'"three_mode":false}'*) ;;
    *) fail "status sli object missing three_mode: $(printf '%s' "$OUT" | grep -o '"sli":{[^}]*}' | head -n 1)" ;;
esac
case "$OUT" in
    *'"camnav":{"enabled":true,'*) ;;
    *) fail "status camnav object wrong: $(printf '%s' "$OUT" | grep -o '"camnav":{[^}]*}' | head -n 1)" ;;
esac
[ -f "$IONIQAPP_BASE/cam_nav" ] || fail "camnav_set on did not create the marker"

export IQ_EXTRA=off
sh "$CTL" camnav_set >/dev/null
OUT=$(sh "$CTL" status)
case "$OUT" in
    *'"camnav":{"enabled":false,'*) ;;
    *) fail "camnav_set off not reflected in status" ;;
esac

echo "sli-3mode: OK"
