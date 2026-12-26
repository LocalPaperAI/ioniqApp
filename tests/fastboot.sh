#!/bin/sh
# Regression test for ioniq-fastboot.sh A/B navigation slot detection (/navi & /navi2 via /update/activeNaviPath, issue #27)
set -eu

REPO_DIR=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
FB="$REPO_DIR/backend/ioniq-fastboot.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/navi/Bin" "$TMP/navi2/Bin" "$TMP/update" "$TMP/base" "$TMP/bin"
printf 'bin1' > "$TMP/navi/Bin/AppNavi"
printf 'sig1' > "$TMP/navi/Bin/AppNavi.sign"
printf 'bin2' > "$TMP/navi2/Bin/AppNavi"
printf 'sig2' > "$TMP/navi2/Bin/AppNavi.sign"
chmod 755 "$TMP/navi/Bin/AppNavi" "$TMP/navi2/Bin/AppNavi"

# Source helper functions without executing the CLI case statement by extracting up to `case "${1:-state}" in`
sed '/^case "\${1:-state}" in$/,$d' "$FB" > "$TMP/fb_funcs.sh"

# 1. Default without /update/activeNaviPath selects first existing slot (/navi/Bin/AppNavi)
OUT1=$(IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; active_navi_bin')
[ "$OUT1" = "$TMP/navi/Bin/AppNavi" ] || { echo "FAIL 1: got $OUT1" >&2; exit 1; }

# 2. /update/activeNaviPath pointing to /navi2/Bin/AppNavi selects slot B even when /navi/Bin/AppNavi also exists
printf '%s\r\n' "$TMP/navi2/Bin/AppNavi" > "$TMP/update/activeNaviPath"
OUT2=$(IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; active_navi_bin')
[ "$OUT2" = "$TMP/navi2/Bin/AppNavi" ] || { echo "FAIL 2: got $OUT2" >&2; exit 1; }

# 3. Before /navi2 mounts at t=2..5s, configured /update/activeNaviPath still holds target on /navi2/Bin/AppNavi
#    so hide_navi does not falsely declare success after only binding inactive /navi/Bin/AppNavi.sign
rm -f "$TMP/navi2/Bin/AppNavi" "$TMP/navi2/Bin/AppNavi.sign"
OUT3=$(IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; active_navi_bin')
[ "$OUT3" = "$TMP/navi2/Bin/AppNavi" ] || { echo "FAIL 3: got $OUT3" >&2; exit 1; }

# 4. release_navi_and_launch passes the active /navi2/Bin/AppNavi path to com.lge.avn.applauncher.request.launch
printf 'bin2' > "$TMP/navi2/Bin/AppNavi"
chmod 755 "$TMP/navi2/Bin/AppNavi"
cat > "$TMP/bin/dbus-send" <<EOF
#!/bin/sh
echo "\$*" >> "$TMP/dbus.calls"
if [ ! -f "$TMP/navi.started" ]; then
    : > "$TMP/navi.started"
fi
echo "method return"
EOF
cat > "$TMP/bin/pidof" <<EOF
#!/bin/sh
if [ "\$1" = "AppNavi" ] && [ -f "$TMP/navi.started" ]; then
    echo 6390
    exit 0
fi
exit 1
EOF
chmod 755 "$TMP/bin/dbus-send" "$TMP/bin/pidof"

DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake" \
    IONIQAPP_BASE="$TMP/base" IONIQAPP_ACTIVE_NAVI_FILE="$TMP/update/activeNaviPath" \
    IONIQAPP_NAVI_SLOTS="$TMP/navi/Bin/AppNavi $TMP/navi2/Bin/AppNavi" \
    sh -c '. "'"$TMP/fb_funcs.sh"'"; PATH="'"$TMP/bin"':$PATH"; export PATH; HELD="'"$TMP/held"'"; : > "$HELD"; release_navi_and_launch'

grep -qF "com.lge.avn.applauncher.request.launch int32:30 string:AppNavi string:$TMP/navi2/Bin/AppNavi" "$TMP/dbus.calls" || {
    echo "FAIL 4: unexpected dbus calls:" >&2
    cat "$TMP/dbus.calls" >&2
    exit 1
}
[ ! -e "$TMP/held" ] || { echo "FAIL 4: HELD marker not cleaned up" >&2; exit 1; }

echo "fastboot A/B navigation slot tests passed"
