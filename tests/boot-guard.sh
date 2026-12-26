#!/bin/sh
# What a power cut or a short drive must not do: (1) boot_attempts: short drives do not switch the Home
# tiles off for good, a Home screen that really crashes still ends in the stock UI; (2) patched QML is
# replaced as a whole or not at all; (3) settings.conf survives a write that fails.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'chmod -R u+w "$tmp"; rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
grab() { awk -v n="$2" 'index($0, n "() {") == 1 { on = 1 } on { print } on && /^}/ { exit }' "$1"; }
for f in replace_dir boot_guard_allows boot_guard_set boot_guard_settle; do grab systemd/ioniqapp-boot.sh $f; done > "$tmp/boot.sh"
grab backend/ioniqapp-ctl.sh save_setting > "$tmp/ctl.sh"
[ "$(grep -c '() {' "$tmp/boot.sh")" = 4 ] && [ -s "$tmp/ctl.sh" ] || fail "functions not found"
LOG="$tmp/log"; : > "$LOG"
log() { echo "$*" >> "$LOG"; }
sync() { :; }
. "$tmp/boot.sh"

# 1. boots: ok = Home stays up, bad = it crashes with the tiles, cut = ignition off before 35 s
GUARD_WAIT=0; ATTEMPTS_FILE="$tmp/boot_attempts"; RETRIES_FILE="$tmp/boot_retries"
boot() {
    if boot_guard_allows; then ui=tiles; boot_guard_set "$ATTEMPTS_FILE" $((attempts + 1)); else ui=stock; fi
    case "$1$ui" in
        cut*|badtiles) ;;
        *) pidof() { :; }; boot_guard_settle $ui ;;
    esac
    seen="$seen $ui"
}
run() { rm -f "$ATTEMPTS_FILE" "$RETRIES_FILE"; seen=""; for b in "$@"; do boot "$b"; done; echo "${seen# }"; }
[ "$(run ok ok ok)" = "tiles tiles tiles" ] || fail "normal boots"
[ "$(run cut cut ok ok ok)" = "tiles tiles stock tiles tiles" ] || fail "two short drives: $(run cut cut ok ok ok)"
[ "$(run cut cut cut cut ok ok)" = "tiles tiles stock stock stock tiles" ] || fail "more short drives"
# a patched Home that crashes: at most 3 more tries, then stock until the next install
[ "$(run bad bad bad bad bad bad bad bad bad bad bad)" = "tiles tiles stock tiles stock tiles stock tiles stock stock stock" ] ||
    fail "crashing Home: $(run bad bad bad bad bad bad bad bad bad bad bad)"
# a good boot gives all tries back
run cut cut ok ok > /dev/null; rm -f "$tmp/x"; seen=""; boot cut; [ ! -e "$RETRIES_FILE" ] || fail "tries not given back"
echo junk > "$ATTEMPTS_FILE"; boot_guard_allows || fail "unreadable counter"

# 2. the QML directory
mkdir -p "$tmp/src" "$tmp/qml/eco3.0"; echo new > "$tmp/src/a.qml"; echo old > "$tmp/qml/eco3.0/a.qml"; echo gone > "$tmp/qml/eco3.0/b.qml"
replace_dir "$tmp/src" "$tmp/qml/eco3.0" || fail "replace_dir"
[ "$(cat "$tmp/qml/eco3.0/a.qml")" = new ] && [ ! -e "$tmp/qml/eco3.0/b.qml" ] && [ ! -e "$tmp/qml/eco3.0.new" ] || fail "directory not replaced"
cp() { command cp "$@"; return 1; }   # the flash is full
echo newer > "$tmp/src/a.qml"
if replace_dir "$tmp/src" "$tmp/qml/eco3.0"; then fail "a failed copy counts as done"; fi
unset -f cp
[ "$(cat "$tmp/qml/eco3.0/a.qml")" = new ] && [ ! -e "$tmp/qml/eco3.0.new" ] || fail "a failed copy touched the old files"

# 3. settings.conf
BASE="$tmp/base"; SETTINGS_FILE="$BASE/settings.conf"
. "$tmp/ctl.sh"
for kv in "LANG pl" "VEHICLE other" "LANG de"; do save_setting ${kv% *} ${kv#* } || fail "save_setting $kv"; done
[ "$(sort "$SETTINGS_FILE" | tr '\n' ' ')" = "LANG=de VEHICLE=other " ] || fail "settings: $(cat "$SETTINGS_FILE")"
mv() { return 1; }
if save_setting LANG fr; then fail "a failed save counts as done"; fi
unset -f mv
[ "$(sort "$SETTINGS_FILE" | tr '\n' ' ')" = "LANG=de VEHICLE=other " ] || fail "a failed save damaged the settings"
[ "$(ls "$BASE")" = settings.conf ] || fail "temporary file left"
grep -q 'could not save LANG' "$LOG" || fail "a failed save is not logged"
echo "boot-guard: ok"
