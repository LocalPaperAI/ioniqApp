#!/bin/sh
# Only the QML theme the car uses is laid over at boot; all three until the car has told which one that is, and
# taking the pages away again always goes through all three.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
grab() { awk -v n="$2" 'index($0, n "() {") == 1 { on = 1 } on { print } on && /^}/ { exit }' "$1"; }
grab backend/ioniq-vehicle.sh vehicle_theme > "$tmp/theme.sh"
grep -E '^THEMES=|^BIND_THEMES=|\|\| BIND_THEMES=' systemd/ioniqapp-boot.sh | sed "s#/app/share#$tmp/share#" > "$tmp/pick.sh"
[ -s "$tmp/theme.sh" ] && [ "$(grep -c . "$tmp/pick.sh")" = 3 ] || fail "vehicle_theme or BIND_THEMES not found"
. "$tmp/theme.sh"
BASE="$tmp/base"; mkdir -p "$BASE" "$tmp/share/AppHomeScreen/qml_eco3.0" "$tmp/share/AppHomeScreen/qml_new2.0"
gui=""                                          # what Hyundai's apps were started with, empty = not running
launch_arg() { [ "$1" != gui ] || echo "$gui"; }
picked() { . "$tmp/pick.sh"; echo "$BIND_THEMES"; }
all="eco3.0 new2.0 genesis"

# 1. not known yet: all three
[ -z "$(vehicle_theme)" ] && [ ! -e "$BASE/vehicle_gui" ] || fail "a theme out of nothing"
[ "$(picked)" = "$all" ] || fail "first boot: $(picked)"

# 2. told once, remembered for the next boot, when Hyundai's apps are not running yet
gui=1; [ "$(vehicle_theme)" = new2.0 ] || fail "-gui:1: $(vehicle_theme)"
gui=""; [ "$(vehicle_theme)" = new2.0 ] && [ "$(picked)" = new2.0 ] || fail "not remembered: $(picked)"

# 3. the car says something else: that counts from then on
gui=3; vehicle_theme > /dev/null; gui=""; [ "$(picked)" = eco3.0 ] || fail "not corrected: $(picked)"

# 4. a theme this firmware does not have, a number nobody knows, a damaged file: all three
gui=2; [ "$(vehicle_theme)" = genesis ] || fail "-gui:2"; [ "$(picked)" = "$all" ] || fail "no such folder: $(picked)"
gui=7; [ -z "$(vehicle_theme)" ] && [ "$(picked)" = "$all" ] || fail "unknown number: $(picked)"
gui=""; for junk in "" "1 2" "new2.0" "../1"; do printf '%s\n' "$junk" > "$BASE/vehicle_gui"; [ "$(picked)" = "$all" ] || fail "damaged file '$junk': $(picked)"; done

# 5. laying over goes through BIND_THEMES, taking away through all of them
for f in do_start do_bind_confirm do_bind_statusbar; do
    grab systemd/ioniqapp-boot.sh $f > "$tmp/f"; grep -q 'in $BIND_THEMES; do' "$tmp/f" || fail "$f does not use BIND_THEMES"
    ! grep -q 'in $THEMES; do' "$tmp/f" || fail "$f still goes through all themes"
done
for f in unbind_all_home do_unbind_confirm do_unbind_statusbar; do
    grab systemd/ioniqapp-boot.sh $f > "$tmp/f"
    grep -q 'in $THEMES; do' "$tmp/f" && ! grep -q BIND_THEMES "$tmp/f" || fail "$f does not go through all themes"
done
echo "one-theme: ok"
