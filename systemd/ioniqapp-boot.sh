#!/bin/sh
# ioniqapp-boot.sh - Boot-time bind-mount + localhost daemons launcher for IONIQ Control & Terminal.
# Supports all Gen5W_L QML theme trees automatically:
#   - eco3.0  (Hyundai EVs: IONIQ 5, IONIQ 6, Inster, Kona EV)  -> -gui:3
#   - new2.0  (Kia Niro, Sportage, EV6, Ceed, Sorento & Hyundai new2.0) -> -gui:1
#   - genesis (Genesis Gen5W_L) -> -gui:2
# Safe & 100% reversible: never writes to the read-only rootfs; refuses stale QML after firmware updates.
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=/rw_data/ioniqapp
STAGE=/run/ioniqapp/qml
ALT_STAGE=/tmp/ioniqapp-qml
LOG=/tmp/ioniqapp-boot.log
PIDFILE=/run/ioniqappd.pid
TERMPID=/run/ioniqtermd.pid
THEMES="eco3.0 new2.0 genesis"
AW_COMP_DIR=/app/share/AssistantWindow/qml/components
EU_QML_DIR=/app/plugins/ElectricityUseWidget/qml
DST_RL="$AW_COMP_DIR/QHMI_RingList.qml"
DST_RL4="$AW_COMP_DIR/QHMI_RingList4G.qml"
DST_MAW="$EU_QML_DIR/main_AW.qml"
DST_SAW="$EU_QML_DIR/QHMI_PHEVWidget_ScreenMain_AW.qml"
DST_COMPASS_AW="/app/plugins/CompassWidget/qml/QHMI_CompassWidget_Main_AW.qml"
DST_CLOCK_AW="/app/plugins/ClockWidget/qml/QHMI_ClockWidget_ScreenMain_AW.qml"
DST_PHEV_AW="/app/plugins/PHEVWidget/qml/main_AW.qml"
SPLIT_QML_DIR="$BASE/qml/split"
SPLIT_META="$SPLIT_QML_DIR/qml_stock.sha256"
SETTINGS_FILE="$BASE/settings.conf"
if [ -f "$BASE/bin/ioniq-vehicle.sh" ]; then
    . "$BASE/bin/ioniq-vehicle.sh"
else
    has_ev_features() { return 0; }
fi

log() {
    printf '[%s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
}

is_mounted() {
    grep -qF " $1 " /proc/mounts 2>/dev/null
}

sha_of() {
    sha256sum "$1" 2>/dev/null | awk '{print $1}'
}

label_floor() {
    command -v chsmack >/dev/null 2>&1 || return 0
    _lf_all=1
    _lf_any=0
    for _p in "$@"; do
        if [ -e "$_p" ]; then
            _lf_any=1
        else
            _lf_all=0
        fi
    done
    [ "$_lf_any" = "1" ] || return 0
    if [ "$_lf_all" = "1" ] && chsmack -a '_' "$@" 2>/dev/null; then
        return 0
    fi
    for _p in "$@"; do
        [ -e "$_p" ] || continue
        if ! chsmack -a '_' "$_p" 2>/dev/null; then
            log "ERROR: chsmack -a '_' failed for $_p"
            return 1
        fi
    done
    return 0
}

# Add-ons (docs/ADDONS.md): one folder each in $BASE/addons with an addon.conf and an optional run.sh.
# Prints nothing when there are none, else a checksum: the Home tiles are patched again when it changes.
addons_sum() {
    for _a in "$BASE"/addons/*/addon.conf; do
        [ -f "$_a" ] && { echo "$_a"; ls "${_a%/*}"; cat "$_a"; }
    done > /tmp/ioniqapp-addons.$$ 2>/dev/null
    [ -s /tmp/ioniqapp-addons.$$ ] && sha_of /tmp/ioniqapp-addons.$$
    rm -f /tmp/ioniqapp-addons.$$
}

# In the background on start, so an add-on can never hold up the boot
run_addons() {
    for _a in "$BASE"/addons/*/run.sh; do
        [ -f "$_a" ] || continue
        if [ "$1" = "start" ]; then
            log "add-on start: $_a"
            /bin/sh "$_a" start </dev/null >> "$LOG" 2>&1 &
        else
            /bin/sh "$_a" stop </dev/null >> "$LOG" 2>&1 || true
        fi
    done
}

set_theme_paths() {
    _th=$1
    case "$_th" in
        eco3.0)
            TH_HOME_DIR=/app/share/AppHomeScreen/qml_eco3.0
            TH_STBY_DIR=/app/share/AppStandbyClock/qml_eco3.0
            TH_SBAR_DIR=/app/share/Statusbar/qml_eco3.0
            ;;
        new2.0)
            TH_HOME_DIR=/app/share/AppHomeScreen/qml_new2.0
            TH_STBY_DIR=/app/share/AppStandbyClock/new_qml
            TH_SBAR_DIR=/app/share/Statusbar/qml_new2.0
            ;;
        genesis)
            TH_HOME_DIR=/app/share/AppHomeScreen/qml_genesis
            TH_STBY_DIR=/app/share/AppStandbyClock/qml_genesis
            TH_SBAR_DIR=/app/share/Statusbar/qml_genesis
            ;;
        *)
            return 1
            ;;
    esac
    DST_MENU="$TH_HOME_DIR/component/QMenuPageNoDrag.qml"
    DST_HOME="$TH_HOME_DIR/HomeScreen/QHMI_HomeScreenMain_Advanced.qml"
    DST_CPROF="$TH_STBY_DIR/Screen_AppStandbyClock_Confirm_Profile.qml"
    DST_CSIMP="$TH_STBY_DIR/Screen_AppStandbyClock_Confirm.qml"
    DST_SBAR="$TH_SBAR_DIR/main.qml"

    TH_QML_DIR="$BASE/qml/$_th"
    SRC_MENU="$TH_QML_DIR/QMenuPageNoDrag.qml"
    SRC_HOME="$TH_QML_DIR/QHMI_HomeScreenMain_Advanced.qml"
    SRC_CPROF="$TH_QML_DIR/Screen_AppStandbyClock_Confirm_Profile.qml"
    SRC_CSIMP="$TH_QML_DIR/Screen_AppStandbyClock_Confirm.qml"
    SRC_SBAR="$TH_QML_DIR/Statusbar_main.qml"
    SRC_SBAR_NOEV="$TH_QML_DIR/Statusbar_main_noev.qml"
    META="$TH_QML_DIR/qml_stock.sha256"
    return 0
}

# Stage QML onto tmpfs (/run/ioniqapp/qml/<theme>, fallback /tmp/ioniqapp-qml/<theme>) before bind-mounting.
# /rw_data lives on /dev/mapper/rw_data_enc whose systemd .device unit is inactive (dead),
# causing systemd to immediately auto-unmount runtime bind-mounts backed by /dev/mapper/rw_data_enc.
stage_qml_file() {
    src=$1; base_name=$2; dir=$3
    _p1=$(dirname "$dir")
    _p2=$(dirname "$_p1")
    mkdir -p "$dir" 2>/dev/null || return 1
    chmod 755 "$_p2" "$_p1" "$dir" 2>/dev/null || true
    cp -f "$src" "$dir/$base_name" 2>> "$LOG" || return 1
    chmod 644 "$dir/$base_name" 2>/dev/null || true
    label_floor "$_p2" "$_p1" "$dir" "$dir/$base_name" || return 1
    return 0
}

safe_bind_qml() {
    _th=$1; src=$2; dst=$3; expected_sha=$4; name=$5
    [ -f "$src" ] && [ -f "$dst" ] || return 0
    if is_mounted "$dst"; then
        log "[$_th] $name already bound"
        return 0
    fi
    if [ "${SKIP_SHA_CHECK:-0}" != "1" ]; then
        if [ -z "$expected_sha" ]; then
            log "REFUSED [$_th] $name: missing expected stock sha in $META"
            return 1
        fi
        cur=$(sha_of "$dst")
        if [ "$cur" != "$expected_sha" ]; then
            log "REFUSED [$_th] $name: stock sha $cur != expected $expected_sha"
            return 1
        fi
    fi
    if stage_qml_file "$src" "$name" "$STAGE/$_th"; then
        if mount --bind "$STAGE/$_th/$name" "$dst" 2>> "$LOG"; then
            mount -o remount,ro,bind "$dst" 2>/dev/null || true
            log "bound [$_th] $name (via /run tmpfs, ro)"
        else
            log "ERROR [$_th] $name: mount --bind from $STAGE/$_th failed"
            return 1
        fi
    elif stage_qml_file "$src" "$name" "$ALT_STAGE/$_th"; then
        if mount --bind "$ALT_STAGE/$_th/$name" "$dst" 2>> "$LOG"; then
            mount -o remount,ro,bind "$dst" 2>/dev/null || true
            log "bound [$_th] $name (via /tmp tmpfs, ro)"
        else
            log "ERROR [$_th] $name: mount --bind from $ALT_STAGE/$_th failed"
            return 1
        fi
    else
        log "ERROR [$_th] $name: failed to stage onto tmpfs"
        return 1
    fi
}

# Put a finished directory in the place of another: complete on the flash first, so a power cut leaves the
# old one, the new one, or none (then it is generated again), never a half-copied QML file.
replace_dir() { # <source> <target>
    rm -rf "$2.new" 2>/dev/null
    if mkdir -p "$2.new" 2>> "$LOG" && cp -rf "$1"/* "$2.new/" 2>> "$LOG" && sync; then
        rm -rf "$2" && mv "$2.new" "$2" 2>> "$LOG" && return 0
    fi
    rm -rf "$2.new" 2>/dev/null
    return 1
}

# boot_attempts counts boots in which AppHomeScreen has not stayed up for 35 s. That is also every short
# drive (ignition off before that), so 2 of them must not switch the tiles off for good: a stock boot that
# stays up allows one more try, up to 3 times (boot_retries) until a boot with the tiles is good again.
boot_guard_allows() {
    attempts=$(cat "$ATTEMPTS_FILE" 2>/dev/null || echo 0)
    case "$attempts" in ''|*[!0-9]*) attempts=0 ;; esac
    retries=$(cat "$RETRIES_FILE" 2>/dev/null || echo 0)
    case "$retries" in ''|*[!0-9]*) retries=0 ;; esac
    if [ "$attempts" -eq 0 ]; then rm -f "$RETRIES_FILE" 2>/dev/null; retries=0; fi
    [ "$attempts" -lt 2 ]
}
boot_guard_set() { # <file> <number>
    printf '%s\n' "$2" > "$1.tmp" 2>/dev/null && chmod 644 "$1.tmp" 2>/dev/null
    chsmack -a "_" "$1.tmp" 2>/dev/null || true
    mv -f "$1.tmp" "$1" 2>/dev/null || log "WARN: could not write $1"
}
# In the background, 35 s after the start of the Home screen: $1 = tiles (they were bound) or stock
boot_guard_settle() {
    sleep "${GUARD_WAIT:-35}"
    pidof AppHomeScreen >/dev/null 2>&1 || return 0
    if [ "$1" = tiles ]; then
        boot_guard_set "$ATTEMPTS_FILE" 0
        rm -f "$RETRIES_FILE" 2>/dev/null
    elif [ "$retries" -lt 3 ]; then
        boot_guard_set "$RETRIES_FILE" "$((retries + 1))"
        boot_guard_set "$ATTEMPTS_FILE" 1
        log "SELF-HEAL: Home screen is up, the next boot tries the tiles again ($((retries + 1))/3)"
    fi
    sync 2>/dev/null || true
}

do_bind_confirm() {
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        [ -f "$DST_CPROF" ] || continue
        STOCK_CONFIRM_PROFILE_SHA=""
        STOCK_CONFIRM_SHA=""
        [ -f "$META" ] && . "$META"
        label_floor "$BASE/qml" "$TH_QML_DIR" "$META" "$SRC_CPROF" "$SRC_CSIMP" || true
        safe_bind_qml "$_t" "$SRC_CPROF" "$DST_CPROF" "$STOCK_CONFIRM_PROFILE_SHA" "Screen_AppStandbyClock_Confirm_Profile.qml" || true
        safe_bind_qml "$_t" "$SRC_CSIMP" "$DST_CSIMP" "$STOCK_CONFIRM_SHA" "Screen_AppStandbyClock_Confirm.qml" || true
    done
    return 0
}

do_unbind_confirm() {
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        while is_mounted "$DST_CPROF"; do umount -l "$DST_CPROF" 2>/dev/null || break; done
        while is_mounted "$DST_CSIMP"; do umount -l "$DST_CSIMP" 2>/dev/null || break; done
    done
    log "unbound Confirm QMLs (if mounted)"
    return 0
}

do_bind_statusbar() {
    _ev=1; has_ev_features || _ev=0
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        [ "$_ev" = "1" ] || SRC_SBAR="$SRC_SBAR_NOEV"
        [ -f "$DST_SBAR" ] && [ -f "$SRC_SBAR" ] || continue
        STOCK_STATUSBAR_SHA=""
        [ -f "$META" ] && . "$META"
        label_floor "$BASE/qml" "$TH_QML_DIR" "$META" "$SRC_SBAR" || true
        safe_bind_qml "$_t" "$SRC_SBAR" "$DST_SBAR" "$STOCK_STATUSBAR_SHA" "Statusbar_main.qml" || true
    done
    return 0
}

do_unbind_statusbar() {
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        while is_mounted "$DST_SBAR"; do umount -l "$DST_SBAR" 2>/dev/null || break; done
    done
    log "unbound Statusbar QMLs (if mounted)"
    return 0
}

ensure_split_qml_patched() {
    [ -f "$DST_RL" ] && [ -f "$DST_RL4" ] && [ -f "$DST_MAW" ] && [ -f "$DST_SAW" ] || return 1
    SPLITPATCH_VER=""
    STOCK_RINGLIST_SHA=""
    STOCK_RINGLIST4G_SHA=""
    STOCK_MAIN_AW_SHA=""
    STOCK_SCREENMAIN_AW_SHA=""
    [ -f "$SPLIT_META" ] && . "$SPLIT_META"

    NEED_SPLIT_PATCH=0
    if [ ! -f "$SPLIT_META" ] || [ ! -f "$SPLIT_QML_DIR/QHMI_RingList.qml" ] || \
       [ ! -f "$SPLIT_QML_DIR/QHMI_RingList4G.qml" ] || [ ! -f "$SPLIT_QML_DIR/main_AW.qml" ] || \
       [ "$SPLITPATCH_VER" != "3" ]; then
        NEED_SPLIT_PATCH=1
    elif ! is_mounted "$DST_RL" && ! is_mounted "$DST_RL4" && ! is_mounted "$DST_MAW" && ! is_mounted "$DST_SAW"; then
        [ "$(sha_of "$DST_RL")" != "$STOCK_RINGLIST_SHA" ] && NEED_SPLIT_PATCH=1
        [ "$(sha_of "$DST_RL4")" != "$STOCK_RINGLIST4G_SHA" ] && NEED_SPLIT_PATCH=1
        [ "$(sha_of "$DST_MAW")" != "$STOCK_MAIN_AW_SHA" ] && NEED_SPLIT_PATCH=1
        [ "$(sha_of "$DST_SAW")" != "$STOCK_SCREENMAIN_AW_SHA" ] && NEED_SPLIT_PATCH=1
    fi

    if [ "$NEED_SPLIT_PATCH" = "1" ] && [ -x "$BASE/bin/ioniq-qmlpatch" ]; then
        do_unbind_evpanel
        _stmp="/tmp/ioniqapp-splitpatch.$$"
        if "$BASE/bin/ioniq-qmlpatch" --split "$AW_COMP_DIR" "$EU_QML_DIR" "$_stmp" >> "$LOG" 2>&1; then
            mkdir -p "$SPLIT_QML_DIR" 2>/dev/null || true
            chmod 755 "$SPLIT_QML_DIR" 2>/dev/null || true
            cp -f "$_stmp"/* "$SPLIT_QML_DIR/" 2>> "$LOG" || true
            chmod 644 "$SPLIT_QML_DIR"/* 2>/dev/null || true
            label_floor "$BASE/qml" "$SPLIT_QML_DIR" "$SPLIT_QML_DIR"/* || true
            log "[split] on-car Split-Screen QML patch generated/refreshed cleanly"
        else
            log "WARN [split]: Split-Screen QML patch failed (incompatible firmware anchors) - keeping stock Electricity Use panel"
            rm -rf "$_stmp" 2>/dev/null || true
            return 1
        fi
        rm -rf "$_stmp" 2>/dev/null || true
    elif [ -d "$SPLIT_QML_DIR" ]; then
        chmod 755 "$SPLIT_QML_DIR" 2>/dev/null || true
        chmod 644 "$SPLIT_QML_DIR"/* 2>/dev/null || true
        label_floor "$SPLIT_QML_DIR" "$SPLIT_QML_DIR"/* || true
    fi
    return 0
}

get_evpanel_slot() {
    _sl="electricity"
    if [ -s "$BASE/evpanel_slot" ]; then
        _rd=$(tr -d '\r\n ' < "$BASE/evpanel_slot" 2>/dev/null)
        case "$_rd" in electricity|compass|clock|ev) _sl="$_rd" ;; esac
    fi
    printf '%s' "$_sl"
}

do_bind_evpanel() {
    [ -f "$BASE/ui/IoniqSplitPanel.qml" ] || return 0
    has_ev_features || return 0
    ensure_split_qml_patched || return 0
    [ -f "$SPLIT_META" ] || return 0
    STOCK_RINGLIST_SHA=""
    STOCK_RINGLIST4G_SHA=""
    STOCK_MAIN_AW_SHA=""
    STOCK_SCREENMAIN_AW_SHA=""
    . "$SPLIT_META"
    META="$SPLIT_META"
    _slot=$(get_evpanel_slot)
    for _d in "$DST_SAW" "$DST_MAW" "$DST_COMPASS_AW" "$DST_CLOCK_AW" "$DST_PHEV_AW"; do
        while is_mounted "$_d"; do umount -l "$_d" 2>/dev/null || break; done
    done
    label_floor "$BASE/qml" "$SPLIT_QML_DIR" "$SPLIT_META" "$SPLIT_QML_DIR"/* "$BASE/ui/IoniqSplitPanel.qml" || true
    safe_bind_qml "split" "$SPLIT_QML_DIR/QHMI_RingList.qml" "$DST_RL" "$STOCK_RINGLIST_SHA" "QHMI_RingList.qml" || { do_unbind_evpanel; return 1; }
    safe_bind_qml "split" "$SPLIT_QML_DIR/QHMI_RingList4G.qml" "$DST_RL4" "$STOCK_RINGLIST4G_SHA" "QHMI_RingList4G.qml" || { do_unbind_evpanel; return 1; }
    case "$_slot" in
        compass)
            SKIP_SHA_CHECK=1 safe_bind_qml "split" "$BASE/ui/IoniqSplitPanel.qml" "$DST_COMPASS_AW" "" "QHMI_CompassWidget_Main_AW.qml" || { do_unbind_evpanel; return 1; }
            ;;
        clock)
            SKIP_SHA_CHECK=1 safe_bind_qml "split" "$BASE/ui/IoniqSplitPanel.qml" "$DST_CLOCK_AW" "" "QHMI_ClockWidget_ScreenMain_AW.qml" || { do_unbind_evpanel; return 1; }
            ;;
        ev)
            SKIP_SHA_CHECK=1 safe_bind_qml "split" "$BASE/ui/IoniqSplitPanel.qml" "$DST_PHEV_AW" "" "PHEVWidget_main_AW.qml" || { do_unbind_evpanel; return 1; }
            ;;
        *)
            safe_bind_qml "split" "$SPLIT_QML_DIR/main_AW.qml" "$DST_MAW" "$STOCK_MAIN_AW_SHA" "main_AW.qml" || { do_unbind_evpanel; return 1; }
            safe_bind_qml "split" "$BASE/ui/IoniqSplitPanel.qml" "$DST_SAW" "$STOCK_SCREENMAIN_AW_SHA" "QHMI_PHEVWidget_ScreenMain_AW.qml" || { do_unbind_evpanel; return 1; }
            ;;
    esac
    return 0
}

do_unbind_evpanel() {
    for _d in "$DST_SAW" "$DST_MAW" "$DST_COMPASS_AW" "$DST_CLOCK_AW" "$DST_PHEV_AW" "$DST_RL4" "$DST_RL"; do
        while is_mounted "$_d"; do umount -l "$_d" 2>/dev/null || break; done
    done
    log "unbound Split-Screen EV panel QMLs (if mounted)"
    return 0
}

# Settings -> Vehicle Type changed: swap the status bar, Split-Screen panel and Star button to match
do_apply_vehicle() {
    if [ ! -f "$BASE/no_statusbar" ]; then
        do_unbind_statusbar
        do_bind_statusbar || true
    fi
    [ -f "$BASE/no_evpanel" ] || do_bind_evpanel || true
    has_ev_features || do_unbind_evpanel
    [ -f "$BASE/mock" ] && export IONIQAPP_MOCK=1
    [ -x "$BASE/bin/ioniq-starkey.sh" ] && /bin/sh "$BASE/bin/ioniq-starkey.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-evpanel.sh" ] && /bin/sh "$BASE/bin/ioniq-evpanel.sh" restart >/dev/null 2>&1 || true
    return 0
}

unbind_all_home() {
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        while is_mounted "$DST_HOME"; do umount -l "$DST_HOME" 2>/dev/null || break; done
        while is_mounted "$DST_MENU"; do umount -l "$DST_MENU" 2>/dev/null || break; done
    done
}

do_start() {
    if [ -f "$BASE/disabled" ]; then
        log "disabled marker present - skipping"
        return 0
    fi

    mkdir -p "$BASE/qml" "$BASE/home" "$BASE/logs" "$BASE/logs/can" /run/ioniqapp 2>/dev/null || true
    rm -rf /tmp/ioniqapp-wifi.lock 2>/dev/null || true
    # Clean up legacy pre-v2.3.0 flat /rw_data/ioniqapp/qml/*.qml files if present
    rm -f "$BASE/qml"/*.qml "$BASE/qml/qml_stock.sha256" 2>/dev/null || true

    chmod 755 "$BASE" "$BASE/ui" "$BASE/qml" "$BASE/bin" "$BASE/home" "$BASE/logs" "$BASE/logs/can" /run/ioniqapp 2>/dev/null || true
    chmod 644 "$BASE/ui"/* 2>/dev/null || true
    chmod 755 "$BASE/bin"/* 2>/dev/null || true
    label_floor "$BASE" "$BASE/ui" "$BASE/qml" "$BASE/bin" "$BASE/home" "$BASE/logs" "$BASE/logs/can" /run/ioniqapp \
        "$BASE/ui"/* "$BASE/bin"/* || true

    # Start ioniqappd (:8787) and ioniqtermd (:8788) early so the backend is already listening
    # and pre-warming its status snapshot in parallel while QML bind-mounts & AppHomeScreen start.
    if [ ! -f "$PIDFILE" ] || ! kill -0 "$(cat "$PIDFILE" 2>/dev/null)" 2>/dev/null; then
        pkill -x ioniqappd 2>/dev/null || true
        MOCK_ARG=""
        [ -f "$BASE/mock" ] && MOCK_ARG="--mock"
        if command -v setsid >/dev/null 2>&1; then
            setsid "$BASE/bin/ioniqappd" -p 8787 -c "$BASE/bin/ioniqapp-ctl.sh" $MOCK_ARG </dev/null >> "$LOG" 2>&1 &
        else
            nohup "$BASE/bin/ioniqappd" -p 8787 -c "$BASE/bin/ioniqapp-ctl.sh" $MOCK_ARG </dev/null >> "$LOG" 2>&1 &
        fi
        echo $! > "$PIDFILE"
        log "started ioniqappd pid=$! mock=[$MOCK_ARG]"
    fi
    if [ -x "$BASE/bin/ioniqtermd" ]; then
        if [ ! -f "$TERMPID" ] || ! kill -0 "$(cat "$TERMPID" 2>/dev/null)" 2>/dev/null; then
            pkill -x ioniqtermd 2>/dev/null || true
            if command -v setsid >/dev/null 2>&1; then
                setsid "$BASE/bin/ioniqtermd" -p 8788 </dev/null >> "$LOG" 2>&1 &
            else
                nohup "$BASE/bin/ioniqtermd" -p 8788 </dev/null >> "$LOG" 2>&1 &
            fi
            echo $! > "$TERMPID"
            log "started ioniqtermd pid=$!"
        fi
    fi

    has_ev_features && log "vehicle: electric features on" || log "vehicle: electric features off"

    for _a in "$BASE"/addons/*; do
        [ -d "$_a" ] || continue
        chmod 755 "$BASE/addons" "$_a" 2>/dev/null || true
        label_floor "$BASE/addons" "$_a" "$_a"/* || true
    done
    ADDONS_NOW=$(addons_sum)

    # Auto-generate or refresh on-car patched QML per theme if missing or after a compatible firmware OTA
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        [ -f "$DST_MENU" ] && [ -f "$DST_HOME" ] || continue

        QMLPATCH_VER=""
        STOCK_MENU_SHA=""
        STOCK_HOME_SHA=""
        STOCK_CONFIRM_PROFILE_SHA=""
        STOCK_CONFIRM_SHA=""
        STOCK_STATUSBAR_SHA=""
        ADDONS_SHA=""
        [ -f "$META" ] && . "$META"

        NEED_QML_PATCH=0
        if [ ! -f "$META" ] || [ ! -f "$SRC_MENU" ] || [ ! -f "$SRC_HOME" ] || [ "$QMLPATCH_VER" != "4" ] || [ "$ADDONS_SHA" != "$ADDONS_NOW" ]; then
            NEED_QML_PATCH=1
        elif ! is_mounted "$DST_MENU" && ! is_mounted "$DST_HOME"; then
            [ "$(sha_of "$DST_MENU")" != "$STOCK_MENU_SHA" ] && NEED_QML_PATCH=1
            [ "$(sha_of "$DST_HOME")" != "$STOCK_HOME_SHA" ] && NEED_QML_PATCH=1
        fi
        if [ "$NEED_QML_PATCH" = "1" ] && [ -x "$BASE/bin/ioniq-qmlpatch" ]; then
            while is_mounted "$DST_HOME"; do umount -l "$DST_HOME" 2>/dev/null || break; done
            while is_mounted "$DST_MENU"; do umount -l "$DST_MENU" 2>/dev/null || break; done
            while is_mounted "$DST_CPROF"; do umount -l "$DST_CPROF" 2>/dev/null || break; done
            while is_mounted "$DST_CSIMP"; do umount -l "$DST_CSIMP" 2>/dev/null || break; done
            while is_mounted "$DST_SBAR"; do umount -l "$DST_SBAR" 2>/dev/null || break; done
            _stby_dir=""; [ -d "$TH_STBY_DIR" ] && _stby_dir="$TH_STBY_DIR"
            _sbar_dir=""; [ -d "$TH_SBAR_DIR" ] && _sbar_dir="$TH_SBAR_DIR"
            _ptmp="/tmp/ioniqapp-qmlpatch.$_t.$$"
            if "$BASE/bin/ioniq-qmlpatch" "$TH_HOME_DIR" "$_ptmp" "$_stby_dir" "$_sbar_dir" >> "$LOG" 2>&1; then
                [ -z "$ADDONS_NOW" ] || echo "ADDONS_SHA=$ADDONS_NOW" >> "$_ptmp/${META##*/}"
                if replace_dir "$_ptmp" "$TH_QML_DIR"; then
                    chmod 755 "$TH_QML_DIR" 2>/dev/null || true
                    chmod 644 "$TH_QML_DIR"/* 2>/dev/null || true
                    label_floor "$BASE/qml" "$TH_QML_DIR" "$TH_QML_DIR"/* || true
                    log "[$_t] on-car QML patch generated/refreshed cleanly"
                else
                    log "ERROR [$_t]: could not store the patched QML (is /rw_data full?)"
                fi
            else
                log "WARN [$_t]: on-car QML patch failed (incompatible firmware anchors) - keeping stock UI for $_t"
            fi
            rm -rf "$_ptmp" 2>/dev/null || true
        elif [ -d "$TH_QML_DIR" ]; then
            chmod 755 "$TH_QML_DIR" 2>/dev/null || true
            chmod 644 "$TH_QML_DIR"/* 2>/dev/null || true
            label_floor "$TH_QML_DIR" "$TH_QML_DIR"/* || true
        fi
    done

    # Self-heal boot_attempts guard: if >= 2 consecutive boots failed to keep AppHomeScreen alive,
    # skip QML bind-mounts so the unit boots cleanly to stock UI (daemons still start for recovery).
    ATTEMPTS_FILE="$BASE/boot_attempts"; RETRIES_FILE="$BASE/boot_retries"
    if ! boot_guard_allows; then
        log "SELF-HEAL: boot_attempts=$attempts (>= 2) - skipping QML bind-mounts (stock UI preserved)"
        ( trap '' HUP; boot_guard_settle stock ) </dev/null >/dev/null 2>&1 &
    else
        boot_guard_set "$ATTEMPTS_FILE" "$((attempts + 1))"
        sync 2>/dev/null || true

        # Bind Home Grid QML across all present themes (eco3.0, new2.0, genesis)
        for _t in $THEMES; do
            set_theme_paths "$_t" || continue
            [ -f "$DST_MENU" ] && [ -f "$DST_HOME" ] && [ -f "$META" ] || continue
            STOCK_MENU_SHA=""
            STOCK_HOME_SHA=""
            . "$META"
            safe_bind_qml "$_t" "$SRC_MENU" "$DST_MENU" "$STOCK_MENU_SHA" "QMenuPageNoDrag.qml" || true
            safe_bind_qml "$_t" "$SRC_HOME" "$DST_HOME" "$STOCK_HOME_SHA" "QHMI_HomeScreenMain_Advanced.qml" || true
        done

        # Conditionally bind Auto-Confirm QML ONLY when enabled (/rw_data/ioniqapp/skip_confirm)
        if [ -f "$BASE/skip_confirm" ]; then
            do_bind_confirm
        else
            do_unbind_confirm
        fi

        # Conditionally bind Statusbar Quick-Action QML (enabled by default unless no_statusbar exists)
        if [ ! -f "$BASE/no_statusbar" ]; then
            do_bind_statusbar || true
        else
            do_unbind_statusbar
        fi

        # Conditionally bind Split-Screen EV Dashboard QML (enabled by default unless no_evpanel exists)
        if [ ! -f "$BASE/no_evpanel" ]; then
            do_bind_evpanel || true
        else
            do_unbind_evpanel
        fi

        # Apply saved Custom Boot Logo / Animation BEFORE ApplicationLauncher starts ApplicationManager
        [ -f "$BASE/mock" ] && export IONIQAPP_MOCK=1
        if [ -x "$BASE/bin/ioniq-bootlogo.sh" ]; then
            /bin/sh "$BASE/bin/ioniq-bootlogo.sh" boot_apply >> "$LOG" 2>&1 || true
        fi

        # Optional Fast Boot ("Navigation later" + temporary Home priority) BEFORE ApplicationLauncher starts
        if [ -f "$BASE/fast_boot" ] && [ -x "$BASE/bin/ioniq-fastboot.sh" ]; then
            /bin/sh "$BASE/bin/ioniq-fastboot.sh" boot >> "$LOG" 2>&1 || true
        fi

        # Feed /tmp/om_bootstat for the zero-CPU boot progress overlay when skip_confirm is active
        if [ -f "$BASE/skip_confirm" ] && [ -x "$BASE/bin/ioniq-fastboot.sh" ]; then
            if command -v setsid >/dev/null 2>&1; then
                setsid /bin/sh "$BASE/bin/ioniq-fastboot.sh" bootstat </dev/null >/dev/null 2>&1 &
            else
                nohup /bin/sh "$BASE/bin/ioniq-fastboot.sh" bootstat </dev/null >/dev/null 2>&1 &
            fi
        fi

        # Clear boot_attempts to 0 once AppHomeScreen stays alive for >35s
        ( trap '' HUP; boot_guard_settle tiles ) </dev/null >/dev/null 2>&1 &
    fi

    run_addons start

    # Start persistent Tier 1 background watchers if armed
    [ -f "$BASE/mock" ] && export IONIQAPP_MOCK=1
    [ -x "$BASE/bin/ioniq-ota.sh" ] && /bin/sh "$BASE/bin/ioniq-ota.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-starkey.sh" ] && /bin/sh "$BASE/bin/ioniq-starkey.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-rclimate.sh" ] && /bin/sh "$BASE/bin/ioniq-rclimate.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-sli.sh" ] && /bin/sh "$BASE/bin/ioniq-sli.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-autoheat.sh" ] && /bin/sh "$BASE/bin/ioniq-autoheat.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-autoproj.sh" ] && /bin/sh "$BASE/bin/ioniq-autoproj.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-evpanel.sh" ] && /bin/sh "$BASE/bin/ioniq-evpanel.sh" restart >/dev/null 2>&1 || true
    return 0
}

do_stop() {
    run_addons stop
    for pf in "$PIDFILE" "$TERMPID"; do
        if [ -f "$pf" ]; then
            kill "$(cat "$pf" 2>/dev/null)" 2>/dev/null || true
            rm -f "$pf" 2>/dev/null
        fi
    done
    pkill -x ioniqappd 2>/dev/null || true
    pkill -x ioniqtermd 2>/dev/null || true
    # Wait up to ~2s for daemons to exit so binary replacement never hits ETXTBSY
    _i=0
    while [ $_i -lt 20 ]; do
        if ! pidof ioniqappd ioniqtermd >/dev/null 2>&1; then
            break
        fi
        sleep 0.1 2>/dev/null || sleep 1
        _i=$((_i + 1))
    done
    pkill -9 -x ioniqappd 2>/dev/null || true
    pkill -9 -x ioniqtermd 2>/dev/null || true

    # Stop Tier 1/2 background watchers & active sessions cleanly
    for _pf in /run/ioniqapp/ota.pgid /run/ioniqapp/starkey.pgid /run/ioniqapp/rclimate.pgid /run/ioniqapp/sli.pgid /run/ioniqapp/autoheat.pgid /run/ioniqapp/autoproj.pgid /run/ioniqapp/evpanel.pgid /run/ioniqapp/precond.pid /run/ioniqapp/canlog.pid; do
        if [ -f "$_pf" ]; then
            _p=$(cat "$_pf" 2>/dev/null || echo "")
            [ -n "$_p" ] && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
            rm -f "$_pf" 2>/dev/null || true
        fi
    done

    [ -x "$BASE/bin/ioniq-sli.sh" ] && /bin/sh "$BASE/bin/ioniq-sli.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-autoheat.sh" ] && /bin/sh "$BASE/bin/ioniq-autoheat.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-autoproj.sh" ] && /bin/sh "$BASE/bin/ioniq-autoproj.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-evpanel.sh" ] && /bin/sh "$BASE/bin/ioniq-evpanel.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-fastboot.sh" ] && /bin/sh "$BASE/bin/ioniq-fastboot.sh" release >/dev/null 2>&1 || true
    unbind_all_home
    while is_mounted /app/bin/hyundaiENew.mp4; do umount -l /app/bin/hyundaiENew.mp4 2>/dev/null || break; done
    do_unbind_confirm
    do_unbind_statusbar
    do_unbind_evpanel
    log "stopped ioniqapp"
    return 0
}

case "${1:-start}" in
    start)            do_start ;;
    stop)             do_stop ;;
    restart)          do_stop; sleep 1; do_start ;;
    bind-confirm)     do_bind_confirm ;;
    unbind-confirm)   do_unbind_confirm ;;
    bind-statusbar)   do_bind_statusbar ;;
    unbind-statusbar) do_unbind_statusbar ;;
    bind-evpanel)     do_bind_evpanel ;;
    unbind-evpanel)   do_unbind_evpanel ;;
    apply-vehicle)    do_apply_vehicle ;;
    *)                echo "Usage: $0 {start|stop|restart|bind-confirm|unbind-confirm|bind-statusbar|unbind-statusbar|bind-evpanel|unbind-evpanel|apply-vehicle}" >&2; exit 2 ;;
esac
