#!/bin/sh
# ioniq-vehicle.sh - Tells electric cars from petrol, diesel and hybrid ones; sourced by the other scripts, not run directly.
# Hyundai starts its own apps with the car's powertrain ("-et:8" = electric, 0 = petrol / diesel, 16 / 24 = hybrid),
# the same signal addioCable uses. The caller sets BASE and SETTINGS_FILE.

# launch_arg NAME: value of "-NAME:value" in the command line of Hyundai's apps, empty when they are not running
launch_arg() {
    for _p in $(pidof AppHomeScreen 2>/dev/null) $(pidof ApplicationManager 2>/dev/null) $(pidof AppNavi 2>/dev/null); do
        _la=$(tr '\0' '\n' 2>/dev/null < "/proc/$_p/cmdline" | sed -n "s/^-$1:\([0-9][0-9.x]*\)$/\1/p" | sed -n '1p')
        [ -n "$_la" ] && { echo "$_la"; return; }
    done
}

# Powertrain code. The last one seen is kept in $BASE/vehicle_et for boot, when Hyundai's apps are not running yet.
vehicle_et() {
    _et=$(launch_arg et)
    case "$_et" in *[!0-9]*) _et="" ;; esac
    _seen=$(sed -n 's/^\([0-9][0-9]*\)$/\1/p' "$BASE/vehicle_et" 2>/dev/null | sed -n '1p')
    if [ -n "$_et" ] && [ "$_et" != "$_seen" ]; then
        printf '%s\n' "$_et" > "$BASE/vehicle_et" 2>/dev/null || true
        chmod 644 "$BASE/vehicle_et" 2>/dev/null || true
        chsmack -a '_' "$BASE/vehicle_et" 2>/dev/null || true
    fi
    echo "${_et:-$_seen}"
}

# Vehicle variant code ("-vv:85" = Hyundai Inster AX_E). Cached in $BASE/vehicle_vv for boot/headless helpers.
vehicle_vv() {
    _vv=$(launch_arg vv)
    case "$_vv" in *[!0-9]*) _vv="" ;; esac
    _seen=$(sed -n 's/^\([0-9][0-9]*\)$/\1/p' "$BASE/vehicle_vv" 2>/dev/null | sed -n '1p')
    if [ -n "$_vv" ] && [ "$_vv" != "$_seen" ]; then
        printf '%s\n' "$_vv" > "$BASE/vehicle_vv" 2>/dev/null || true
        chmod 644 "$BASE/vehicle_vv" 2>/dev/null || true
        chsmack -a '_' "$BASE/vehicle_vv" 2>/dev/null || true
    fi
    echo "${_vv:-$_seen}"
}

# Theme of Hyundai's apps ("-gui:1" = new2.0, 2 = genesis, 3 = eco3.0), as a folder name. Kept in $BASE/vehicle_gui
# for boot. Prints nothing until the car has told it.
vehicle_theme() {
    _gui=$(launch_arg gui)
    case "$_gui" in *[!0-9]*) _gui="" ;; esac
    _seen=$(sed -n 's/^\([0-9][0-9]*\)$/\1/p' "$BASE/vehicle_gui" 2>/dev/null | sed -n '1p')
    if [ -n "$_gui" ] && [ "$_gui" != "$_seen" ]; then
        printf '%s\n' "$_gui" > "$BASE/vehicle_gui" 2>/dev/null || true
        chmod 644 "$BASE/vehicle_gui" 2>/dev/null || true
        chsmack -a '_' "$BASE/vehicle_gui" 2>/dev/null || true
    fi
    case "${_gui:-$_seen}" in 1) echo new2.0 ;; 2) echo genesis ;; 3) echo eco3.0 ;; esac
}

# Strict gate for Hyundai Inster / Casper Electric (car_type=85 / AX_E), which uses 0x558 + 0x227
# for navigation-to-charger preconditioning instead of E-GMP's 0x4ED + 0x0C7.
# Note: VBTConfig.json "Model Code": "SWN05LGH" is shared across Hyundai Gen5W_L head units
# (including IONIQ 5 and IONIQ 6) and must never be used to identify Inster (#118).
is_inster() {
    _vv=$(vehicle_vv)
    if [ -n "$_vv" ]; then
        [ "$_vv" = "85" ] && return 0
        return 1
    fi
    _vbt="${IONIQ_VBT_JSON:-/app/data/vbt/VBTConfig.json}"
    if [ -r "$_vbt" ] && grep -qiE '"Default Device Name"[[:space:]]*:[[:space:]]*"[^"]*(Inster|Casper)[^"]*"' "$_vbt" 2>/dev/null; then
        return 0
    fi
    _ver="${IONIQAPP_ETC_VER:-/etc/version.txt}"
    if [ -r "$_ver" ]; then
        case "$(head -n 1 "$_ver" 2>/dev/null | tr -d '\r\n ')" in
            AX_E.*|AX.*) return 0 ;;
        esac
    fi
    return 1
}

# Sets VEHICLE_SETTING (auto | ev | other), VEHICLE_TYPE (what was detected) and VEHICLE_EV (true | false).
# An unknown car counts as electric, so nothing disappears unless the car says it is not.
detect_vehicle() {
    VEHICLE_SETTING=$(sed -n 's/^VEHICLE=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    case "$VEHICLE_SETTING" in ev|other) ;; *) VEHICLE_SETTING=auto ;; esac
    case "$(vehicle_et)" in
        '')    VEHICLE_TYPE=unknown ;;
        8)     VEHICLE_TYPE=ev ;;
        0)     VEHICLE_TYPE=combustion ;;
        16|24) VEHICLE_TYPE=hybrid ;;
        *)     VEHICLE_TYPE=other ;;
    esac
    case "$VEHICLE_SETTING:$VEHICLE_TYPE" in
        ev:*|auto:ev|auto:unknown) VEHICLE_EV=true ;;
        *)                         VEHICLE_EV=false ;;
    esac
}

has_ev_features() {
    detect_vehicle
    [ "$VEHICLE_EV" = "true" ]
}
