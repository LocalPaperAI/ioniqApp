#!/bin/sh
# addioCable's hotspot sets scansuppress 1 on the Broadcom chip, which keeps it after the hotspot stops: every scan
# then fails. Going to client mode must allow scans again, and a scan after "Stop AP" must list the networks.
set -eu
cd "$(dirname "$0")/.."
SRC=${1:-backend/ioniqapp-ctl.sh}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
for f in ensure_managed_mode cmd_wifi_scan; do
    FN="$f" awk 'f && /^[a-z_]+\(\) \{/ {exit} index($0, ENVIRON["FN"] "() {") == 1 {f=1} f {print}' "$SRC"
done | sed "s#/tmp/wpa#$tmp/wpa#g" > "$tmp/fn.sh"
grep -q '^cmd_wifi_scan' "$tmp/fn.sh"
LOG_FILE=$tmp/log; WPA_CTRL=$tmp/ctrl; BRCM=1; TYPE=managed

# the chip: refuses to scan while scansuppress is 1
wl() {
    [ "$1 $2 $3" = "-i wlan0 scansuppress" ] || fail "unexpected: wl $*"
    echo "wl $*" >> "$tmp/wl"
    if [ $# -gt 3 ]; then echo "$4" > "$tmp/suppress"; else cat "$tmp/suppress"; fi
}
iw() {
    case "$*" in
        "dev wlan0 info") echo "	type $TYPE" ;;
        "dev wlan0 set type managed") TYPE=managed ;;
        "dev wlan0 scan")
            [ "$(cat "$tmp/suppress")" = 0 ] || { echo "command failed: Resource temporarily unavailable (-11)" >&2; return 1; }
            echo "BSS 02:00:00:00:00:01(on wlan0)" ;;
    esac
}
has_internal_brcm_wifi() { [ "$BRCM" = 1 ]; }
ip() { :; }; sleep() { :; }; systemctl() { :; }; pkill() { :; }; wpa_supplicant() { :; }; wpa_cli() { :; }
ensure_wifi_driver() { echo wlan0; }; ap_is_actually_running() { return 1; }; sta_wpa_pids() { :; }
acquire_wifi_lock() { :; }; release_wifi_lock() { :; }; emit_saved_prefix() { :; }
parse_iw_scan() { grep -c '^BSS '; }; parse_wpa_scan() { echo wpa; }
log() { echo "$*" >> "$LOG_FILE"; }; msg() { echo "$1"; }
. "$tmp/fn.sh"

for TYPE in managed AP; do      # bcmdhd can still say AP after the hotspot is gone
    echo 1 > "$tmp/suppress"
    ensure_managed_mode wlan0
    [ "$(cat "$tmp/suppress")" = 0 ] || fail "scans still suppressed in client mode (was $TYPE)"
done

echo 1 > "$tmp/suppress"
out=$( (cmd_wifi_scan) )
[ "$out" = 1 ] || fail "scan after the hotspot: $out"

# another radio (USB adapter): no Broadcom commands
BRCM=0; TYPE=managed; : > "$tmp/wl"
ensure_managed_mode wlan0
[ ! -s "$tmp/wl" ] || fail "wl used without the built-in Broadcom radio"
echo "wifi scan suppress: ok"
