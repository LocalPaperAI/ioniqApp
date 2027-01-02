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
PIDFILE=${IONIQAPP_PIDFILE:-/run/ioniqappd.pid}
KEEPF=${IONIQAPP_KEEPF:-/run/ioniqapp-keep.pid}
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
    vehicle_theme() { :; }
fi
# A car uses one theme. Only that one is laid over, all three until it is known (first start after installing).
# Taking them away again always goes through all.
BIND_THEMES=$(vehicle_theme)
[ -n "$BIND_THEMES" ] && [ -d "/app/share/AppHomeScreen/qml_$BIND_THEMES" ] || BIND_THEMES=$THEMES

# With the uptime, as in the logs of addioCable: at boot the clock is not set yet, and has whole seconds only.
UPTIME_FILE=${UPTIME_FILE:-/proc/uptime}
uptime_s() {	# sets _up to "12.34", without a process
    _up=""
    read -r _up _up_rest 2>/dev/null < "$UPTIME_FILE" || true
}
log() {
    uptime_s
    printf '[%s%s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "${_up:+ up $_up}" "$*" >> "$LOG" 2>/dev/null || true
}
# How long a step held up the boot: log_took <uptime at its start> <text>
log_took() {
    uptime_s
    case "$1$_up" in ''|*[!0-9.]*) return 0 ;; esac
    [ -n "$1" ] && [ -n "$_up" ] || return 0
    log "$2 after $(T0="$1" T1="$_up" LC_ALL=C awk 'BEGIN { printf "%.1f", ENVIRON["T1"] - ENVIRON["T0"] }') s"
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
            TH_OSD_DIR=/app/share/AppOSDManager/qml_eco3.0
            ;;
        new2.0)
            TH_HOME_DIR=/app/share/AppHomeScreen/qml_new2.0
            TH_STBY_DIR=/app/share/AppStandbyClock/new_qml
            TH_SBAR_DIR=/app/share/Statusbar/qml_new2.0
            TH_OSD_DIR=/app/share/AppOSDManager/qml_new2.0
            ;;
        genesis)
            TH_HOME_DIR=/app/share/AppHomeScreen/qml_genesis
            TH_STBY_DIR=/app/share/AppStandbyClock/qml_genesis
            TH_SBAR_DIR=/app/share/Statusbar/qml_genesis
            TH_OSD_DIR=/app/share/AppOSDManager/qml_genesis
            ;;
        *)
            return 1
            ;;
    esac
    DST_MENU="$TH_HOME_DIR/component/QMenuPageNoDrag.qml"
    DST_HOME="$TH_HOME_DIR/HomeScreen/QHMI_HomeScreenMain_Advanced.qml"
    DST_EVBAT="$TH_HOME_DIR/component/QButtonBatteryHomeItemEco3.qml"
    DST_CPROF="$TH_STBY_DIR/Screen_AppStandbyClock_Confirm_Profile.qml"
    DST_CSIMP="$TH_STBY_DIR/Screen_AppStandbyClock_Confirm.qml"
    DST_SBAR="$TH_SBAR_DIR/main.qml"
    DST_OSD="$TH_OSD_DIR/mainOSD.qml"

    TH_QML_DIR="$BASE/qml/$_th"
    SRC_MENU="$TH_QML_DIR/QMenuPageNoDrag.qml"
    SRC_HOME="$TH_QML_DIR/QHMI_HomeScreenMain_Advanced.qml"
    SRC_EVBAT="$TH_QML_DIR/QButtonBatteryHomeItemEco3.qml"
    SRC_CPROF="$TH_QML_DIR/Screen_AppStandbyClock_Confirm_Profile.qml"
    SRC_CSIMP="$TH_QML_DIR/Screen_AppStandbyClock_Confirm.qml"
    SRC_SBAR="$TH_QML_DIR/Statusbar_main.qml"
    SRC_SBAR_NOEV="$TH_QML_DIR/Statusbar_main_noev.qml"
    SRC_OSD="$TH_QML_DIR/mainOSD.qml"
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

# --- the backend and who looks after it
start_backend() {
    _dp=$(cat "$PIDFILE" 2>/dev/null || true)
    if [ -z "$_dp" ] || ! kill -0 "$_dp" 2>/dev/null; then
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
}

# Nothing else looks after ioniqappd and the watchers of the Star button and the automatic opening: when one of them
# dies, the tiles, the settings or the button stay dead until the next start of the car. A look every 20 s; after 5
# restarts of ioniqappd without 10 quiet minutes only every 10 minutes.
keep_running() {
    _kn=0; _kq=0
    while :; do
        if [ "$_kn" -ge 5 ]; then sleep "${KEEP_SLOW:-600}"; else sleep "${KEEP_WAIT:-20}"; fi
        [ "$(cat "$KEEPF" 2>/dev/null)" = "$$" ] || return 0        # stopped, or another one has taken over
        _dp=$(cat "$PIDFILE" 2>/dev/null || true)
        if [ -z "$_dp" ] || ! kill -0 "$_dp" 2>/dev/null; then
            _kn=$((_kn + 1)); _kq=0
            log "ioniqappd is gone - starting it again (#$_kn)"
            start_backend
        else
            _kq=$((_kq + 1))
            if [ "$_kq" -ge 30 ]; then _kn=0; _kq=0; fi
        fi
        for _kw in ioniq-starkey.sh ioniq-autoproj.sh; do
            [ ! -x "$BASE/bin/$_kw" ] || /bin/sh "$BASE/bin/$_kw" ensure >/dev/null 2>&1 || true
        done
    done
}
stop_keeper() {
    _kp=$(cat "$KEEPF" 2>/dev/null)
    rm -f "$KEEPF"
    case "$_kp" in ''|*[!0-9]*) return 0 ;; esac
    if tr '\0' ' ' < "/proc/$_kp/cmdline" 2>/dev/null | grep -q 'ioniqapp-boot.sh keep'; then kill "$_kp" 2>/dev/null || true; fi
}
start_keeper() {
    stop_keeper
    if command -v setsid >/dev/null 2>&1; then
        setsid /bin/sh "$BASE/bin/ioniqapp-boot.sh" keep </dev/null >/dev/null 2>&1 &
    else
        nohup /bin/sh "$BASE/bin/ioniqapp-boot.sh" keep </dev/null >/dev/null 2>&1 &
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
    for _t in $BIND_THEMES; do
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

# Own profile photos (ioniq-avatar.sh) lie on top of the status bar file: off before that one changes, on after
photo_layer() {
    [ -d "$BASE/profiles" ] && [ -x "$BASE/bin/ioniq-avatar.sh" ] || return 0
    /bin/sh "$BASE/bin/ioniq-avatar.sh" "$1" >> "$LOG" 2>&1 || true
}

do_bind_statusbar() {
    _ev=1; has_ev_features || _ev=0
    for _t in $BIND_THEMES; do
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

bake_osd_flags() {
    _f=$1
    [ -f "$_f" ] || return 0
    _ims=false
    if [ -r "$BASE/mute_ims_osd" ] && [ "$(tr -d '\r\n ' < "$BASE/mute_ims_osd" 2>/dev/null || true)" = "1" ]; then
        _ims=true
    fi
    _batt=false
    if [ -r "$BASE/mute_batt_osd" ] && [ "$(tr -d '\r\n ' < "$BASE/mute_batt_osd" 2>/dev/null || true)" = "1" ]; then
        _batt=true
    fi
    sed -e "s/property bool ioniqMuteImsOsd: [a-z]*/property bool ioniqMuteImsOsd: $_ims/" \
        -e "s/property bool ioniqMuteBattOsd: [a-z]*/property bool ioniqMuteBattOsd: $_batt/" \
        "$_f" > "$_f.tmp" 2>/dev/null || { rm -f "$_f.tmp" 2>/dev/null || true; return 1; }
    chmod 644 "$_f.tmp" 2>/dev/null || true
    label_floor "$_f.tmp" || true
    cat "$_f.tmp" > "$_f" 2>/dev/null || mv -f "$_f.tmp" "$_f" 2>/dev/null || true
    rm -f "$_f.tmp" 2>/dev/null || true
    return 0
}

do_sync_osd() {
    for _t in $THEMES; do
        for _d in "$STAGE/$_t" "$ALT_STAGE/$_t"; do
            [ -f "$_d/mainOSD.qml" ] && bake_osd_flags "$_d/mainOSD.qml" || true
        done
    done
    return 0
}

do_bind_osd() {
    for _t in $BIND_THEMES; do
        set_theme_paths "$_t" || continue
        [ -f "$DST_OSD" ] && [ -f "$SRC_OSD" ] || continue
        STOCK_OSD_SHA=""
        [ -f "$META" ] && . "$META"
        label_floor "$BASE/qml" "$TH_QML_DIR" "$META" "$SRC_OSD" || true
        _osd_tmp="/tmp/ioniq-osd-bake.$_t.$$"
        if cp -f "$SRC_OSD" "$_osd_tmp" 2>/dev/null && bake_osd_flags "$_osd_tmp"; then
            safe_bind_qml "$_t" "$_osd_tmp" "$DST_OSD" "$STOCK_OSD_SHA" "mainOSD.qml" || true
            rm -f "$_osd_tmp" 2>/dev/null || true
        else
            rm -f "$_osd_tmp" 2>/dev/null || true
            safe_bind_qml "$_t" "$SRC_OSD" "$DST_OSD" "$STOCK_OSD_SHA" "mainOSD.qml" || true
            [ -f "$STAGE/$_t/mainOSD.qml" ] && bake_osd_flags "$STAGE/$_t/mainOSD.qml" || true
            [ -f "$ALT_STAGE/$_t/mainOSD.qml" ] && bake_osd_flags "$ALT_STAGE/$_t/mainOSD.qml" || true
        fi
    done
    return 0
}

do_unbind_osd() {
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        while is_mounted "$DST_OSD"; do umount -l "$DST_OSD" 2>/dev/null || break; done
    done
    log "unbound OSD QMLs (if mounted)"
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
       [ "$SPLITPATCH_VER" != "4" ]; then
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

get_fuelpanel_slot() {
    _fsl=off
    if [ -s "$BASE/fuelpanel_slot" ]; then
        _rd=$(tr -d '\r\n ' < "$BASE/fuelpanel_slot" 2>/dev/null)
        case "$_rd" in compass|clock) _fsl="$_rd" ;; esac
    fi
    printf '%s' "$_fsl"
}

# Side panel for petrol, diesel and hybrid cars (off unless $BASE/fuelpanel_slot names a card). It uses the same
# cards and host patch as the EV panel, so on an electric car both functions must leave the mounts alone.
do_bind_fuelpanel() {
    has_ev_features && return 0
    _slot=$(get_fuelpanel_slot)
    case "$_slot" in
        compass) _dst="$DST_COMPASS_AW" ;;
        clock)   _dst="$DST_CLOCK_AW" ;;
        *)       return 0 ;;
    esac
    if [ ! -f "$BASE/ui/IoniqFuelPanel.qml" ] || [ ! -f "$_dst" ]; then
        log "side panel: IoniqFuelPanel.qml or the $_slot card is missing - keeping stock cards"
        return 0
    fi
    ensure_split_qml_patched || { log "side panel: Split-Screen patch not possible - keeping stock cards"; return 0; }
    [ -f "$SPLIT_META" ] || return 0
    STOCK_RINGLIST_SHA=""
    STOCK_RINGLIST4G_SHA=""
    . "$SPLIT_META"
    META="$SPLIT_META"
    for _d in "$DST_SAW" "$DST_MAW" "$DST_COMPASS_AW" "$DST_CLOCK_AW" "$DST_PHEV_AW"; do
        while is_mounted "$_d"; do umount -l "$_d" 2>/dev/null || break; done
    done
    label_floor "$BASE/qml" "$SPLIT_QML_DIR" "$SPLIT_META" "$SPLIT_QML_DIR"/* "$BASE/ui/IoniqFuelPanel.qml" || true
    safe_bind_qml "split" "$SPLIT_QML_DIR/QHMI_RingList.qml" "$DST_RL" "$STOCK_RINGLIST_SHA" "QHMI_RingList.qml" || { do_unbind_fuelpanel; return 1; }
    safe_bind_qml "split" "$SPLIT_QML_DIR/QHMI_RingList4G.qml" "$DST_RL4" "$STOCK_RINGLIST4G_SHA" "QHMI_RingList4G.qml" || { do_unbind_fuelpanel; return 1; }
    SKIP_SHA_CHECK=1 safe_bind_qml "split" "$BASE/ui/IoniqFuelPanel.qml" "$_dst" "" "${_dst##*/}" || { do_unbind_fuelpanel; return 1; }
    return 0
}

do_unbind_fuelpanel() {
    has_ev_features && return 0
    do_unbind_evpanel
}

# Settings -> Vehicle Type changed: swap the status bar, Split-Screen panel and Star button to match
do_apply_vehicle() {
    if [ ! -f "$BASE/no_statusbar" ]; then
        photo_layer unhook
        do_unbind_statusbar
        do_bind_statusbar || true
        photo_layer boot_apply
    fi
    # The petrol panel may be on one of the shared cards; the EV step does not clear it when no_evpanel is set
    [ ! -f "$BASE/fuelpanel_slot" ] || do_unbind_evpanel
    [ -f "$BASE/no_evpanel" ] || do_bind_evpanel || true
    has_ev_features || do_unbind_evpanel
    do_bind_fuelpanel || true
    [ -f "$BASE/mock" ] && export IONIQAPP_MOCK=1
    [ -x "$BASE/bin/ioniq-starkey.sh" ] && /bin/sh "$BASE/bin/ioniq-starkey.sh" restart >/dev/null 2>&1 || true
    # Both feeders use /tmp/ioniq_panel: the old one goes first, and carinfo starts last
    [ -x "$BASE/bin/ioniq-carinfo.sh" ] && /bin/sh "$BASE/bin/ioniq-carinfo.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-evpanel.sh" ] && /bin/sh "$BASE/bin/ioniq-evpanel.sh" restart >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-carinfo.sh" ] && /bin/sh "$BASE/bin/ioniq-carinfo.sh" start >/dev/null 2>&1 || true
    # Fuel is only read on petrol cars, so it has to look at the type again
    [ -x "$BASE/bin/ioniq-drivedata.sh" ] && /bin/sh "$BASE/bin/ioniq-drivedata.sh" restart >/dev/null 2>&1 || true
    return 0
}

unbind_all_home() {
    for _t in $THEMES; do
        set_theme_paths "$_t" || continue
        # Another service may have mounted its own grid above ours.
        if grep -q '^// EcoHomeTiles v2 ' "$DST_HOME" 2>/dev/null && ! grep -q '^// EcoHomeTiles v2 ioniqapp$' "$DST_HOME" 2>/dev/null; then
            log "[$_t] Home is in use by another tile provider"
            continue
        fi
        # Always clean up any EcoHomeTiles mounts before unmounting the base Home overlays
        # (even if QHMI_HomeScreenMain_Advanced.qml was already unmounted externally during an upgrade).
        if [ -f "$BASE/ui/HomeTiles.sh" ]; then
            sh "$BASE/ui/HomeTiles.sh" stop "$TH_HOME_DIR" || log "[$_t] tile cleanup failed"
        fi
        for _rel in \
            component/QMenuItemNoDragComp.qml \
            component/QMenuItemAllowEmpty.qml \
            component/QMenuItemAllowEmptyComp.qml \
            component/QCustomizedMenuListAllowEmpty.qml \
            HomeScreen/Screen_HomeScreen_AllMenus_Rearrange_Adv.qml; do
            _hf="$TH_HOME_DIR/$_rel"
            if [ -f "$_hf" ] && [ "$(head -n 1 "$_hf" 2>/dev/null || true)" = "// EcoHomeTiles v2 ioniqapp" ]; then
                while is_mounted "$_hf"; do umount -l "$_hf" 2>/dev/null || break; done
            fi
        done
        while is_mounted "$DST_HOME"; do umount -l "$DST_HOME" 2>/dev/null || break; done
        while is_mounted "$DST_MENU"; do umount -l "$DST_MENU" 2>/dev/null || break; done
        while is_mounted "$DST_EVBAT"; do umount -l "$DST_EVBAT" 2>/dev/null || break; done
    done
}

# The launcher waits for this unit, and each of these scripts takes some 10 processes only to find that its feature is
# off. So one is run only when something says that it has work: a file with its settings, or something left of an
# earlier start (its pid file, a panel box). The scripts themselves still decide whether it is on.
restart_watcher() {	# <script> <files, one of them is enough>
    _rw=$BASE/bin/$1; shift
    [ -x "$_rw" ] || return 0
    for _rf in "$@"; do
        [ -e "$_rf" ] || continue
        /bin/sh "$_rw" restart >/dev/null 2>&1 || true
        return 0
    done
    return 0
}
start_watchers() {
    _rd=${IONIQAPP_RUNDIR:-/run/ioniqapp}
    _reader=/nonexistent; _drive=/nonexistent; _ev=/nonexistent
    [ ! -r "$SETTINGS_FILE" ] || while IFS= read -r _sl || [ -n "$_sl" ]; do
        case "$_sl" in
            SERVICE_KM=|SERVICE_KM=0|SERVICE_KM=off|DRIVE_LOG=|DRIVE_LOG=off|DRIVE_DATA=|DRIVE_DATA=off) ;;
            SERVICE_KM=*|DRIVE_LOG=*) _reader=$SETTINGS_FILE ;;
            DRIVE_DATA=*) _drive=$SETTINGS_FILE ;;
        esac
    done < "$SETTINGS_FILE"
    ! has_ev_features || _ev=$BASE
    restart_watcher ioniq-ota.sh "$BASE/ota_block" "$_rd/ota.pgid"
    # .ev = put aside on a car without electric features, see park_precond
    restart_watcher ioniq-starkey.sh "$BASE"/starkey_mode* "$BASE"/wheelkey_mode* "$BASE"/mapkey_mode* \
        "$BASE"/navkey_mode* "$BASE"/mediakey_mode* "$BASE"/modekey_mode* "$_rd/starkey.pgid"
    restart_watcher ioniq-rclimate.sh "$BASE/rclimate.conf" "$BASE/rclimate_log" "$BASE/rclimate_seats" \
        "$BASE/rclimate_extend" "$_rd/rclimate.pgid"
    restart_watcher ioniq-sli.sh "$BASE/sli_mode" "$BASE/faw_off" "$BASE/lka_mode" "$BASE/hud_mode" \
        "$_rd/sli.pgid" "$_rd/sli.topbar_live"
    restart_watcher ioniq-autoheat.sh "$BASE/autoheat.conf" "$_rd/autoheat.pgid"
    restart_watcher ioniq-autoproj.sh "$BASE/auto_projection" "$_rd/autoproj.pgid"
    restart_watcher ioniq-evpanel.sh "$_ev" "$_rd/evpanel.pgid" "${IONIQ_EVSTATS_TMP:-/tmp/ioniq_evstats}" \
        "${IONIQ_PANELBOX:-/tmp/ioniq_panel}"
    # After ioniq-evpanel.sh, whose restart clears /tmp/ioniq_panel
    restart_watcher ioniq-carinfo.sh "$BASE/fuelpanel_slot" "$_reader" "$_rd/carinfo.pid"
    restart_watcher ioniq-drivedata.sh "$_drive" "$_rd/drivedata.pid"
}

do_start() {
    if [ -f "$BASE/disabled" ]; then
        log "disabled marker present - skipping"
        return 0
    fi
    uptime_s; _start_up=$_up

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
    start_backend
    if [ -x "$BASE/bin/ioniqtermd" ]; then
        _tp=$(cat "$TERMPID" 2>/dev/null || true)
        if [ -z "$_tp" ] || ! kill -0 "$_tp" 2>/dev/null; then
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

    # Detect Hyundai vs Kia and vehicle language ONCE on boot (preserves VEHICLE= & manual overrides;
    # atomic write skipped when nothing changed). Beside the bind-mounts below, which do not need it: the launcher
    # waits for this unit, and at boot the detection takes about 2 s. Done before the unit ends.
    _detect_bg=""
    if [ -f "$BASE/bin/ioniq-lang.sh" ]; then
        LANG_DIR="$BASE/bin"
        . "$BASE/bin/ioniq-lang.sh"
        {
            run_detect_and_sync
            log "boot detect: brand=$(get_brand) (det=$(get_detected_brand) mode=$(get_brand_mode)) lang=$(get_lang) (det=$(get_detected_lang) mode=$(get_lang_mode))"
        } </dev/null >> "$LOG" 2>&1 &
        _detect_bg=$!
    fi

    has_ev_features && log "vehicle: electric features on" || log "vehicle: electric features off"

    for _a in "$BASE"/addons/*; do
        [ -d "$_a" ] || continue
        chmod 755 "$BASE/addons" "$_a" 2>/dev/null || true
        label_floor "$BASE/addons" "$_a" "$_a"/* || true
    done
    ADDONS_NOW=$(addons_sum)

    # Auto-generate or refresh on-car patched QML per theme if missing or after a compatible firmware OTA
    for _t in $BIND_THEMES; do
        set_theme_paths "$_t" || continue
        [ -f "$DST_MENU" ] && [ -f "$DST_HOME" ] || continue

        QMLPATCH_VER=""
        STOCK_MENU_SHA=""
        STOCK_HOME_SHA=""
        STOCK_EVBAT_SHA=""
        STOCK_OSD_SHA=""
        STOCK_CONFIRM_PROFILE_SHA=""
        STOCK_CONFIRM_SHA=""
        STOCK_STATUSBAR_SHA=""
        ADDONS_SHA=""
        [ -f "$META" ] && . "$META"

        NEED_QML_PATCH=0
        if [ ! -f "$META" ] || [ ! -f "$SRC_MENU" ] || [ ! -f "$SRC_HOME" ] || [ "$QMLPATCH_VER" != "16" ] || [ "$ADDONS_SHA" != "$ADDONS_NOW" ]; then
            NEED_QML_PATCH=1
        elif ! is_mounted "$DST_MENU" && ! is_mounted "$DST_HOME"; then
            [ "$(sha_of "$DST_MENU")" != "$STOCK_MENU_SHA" ] && NEED_QML_PATCH=1
            [ "$(sha_of "$DST_HOME")" != "$STOCK_HOME_SHA" ] && NEED_QML_PATCH=1
        fi
        if [ "$NEED_QML_PATCH" = "1" ] && [ -x "$BASE/bin/ioniq-qmlpatch" ]; then
            while is_mounted "$DST_HOME"; do umount -l "$DST_HOME" 2>/dev/null || break; done
            while is_mounted "$DST_MENU"; do umount -l "$DST_MENU" 2>/dev/null || break; done
            while is_mounted "$DST_EVBAT"; do umount -l "$DST_EVBAT" 2>/dev/null || break; done
            while is_mounted "$DST_CPROF"; do umount -l "$DST_CPROF" 2>/dev/null || break; done
            while is_mounted "$DST_CSIMP"; do umount -l "$DST_CSIMP" 2>/dev/null || break; done
            while is_mounted "$DST_SBAR"; do umount -l "$DST_SBAR" 2>/dev/null || break; done
            while is_mounted "$DST_OSD"; do umount -l "$DST_OSD" 2>/dev/null || break; done
            _stby_dir=""; [ -d "$TH_STBY_DIR" ] && _stby_dir="$TH_STBY_DIR"
            _sbar_dir=""; [ -d "$TH_SBAR_DIR" ] && _sbar_dir="$TH_SBAR_DIR"
            _osd_dir=""; [ -d "$TH_OSD_DIR" ] && _osd_dir="$TH_OSD_DIR"
            _ptmp="/tmp/ioniqapp-qmlpatch.$_t.$$"
            if "$BASE/bin/ioniq-qmlpatch" "$TH_HOME_DIR" "$_ptmp" "$_stby_dir" "$_sbar_dir" "" "" "$_osd_dir" >> "$LOG" 2>&1; then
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

        # Bind Home Grid QML
        for _t in $BIND_THEMES; do
            set_theme_paths "$_t" || continue
            [ -f "$DST_MENU" ] && [ -f "$DST_HOME" ] && [ -f "$META" ] || continue
            STOCK_MENU_SHA=""
            STOCK_HOME_SHA=""
            STOCK_EVBAT_SHA=""
            . "$META"
            safe_bind_qml "$_t" "$SRC_MENU" "$DST_MENU" "$STOCK_MENU_SHA" "QMenuPageNoDrag.qml" || true
            safe_bind_qml "$_t" "$SRC_HOME" "$DST_HOME" "$STOCK_HOME_SHA" "QHMI_HomeScreenMain_Advanced.qml" || true
            if [ -f "$SRC_EVBAT" ] && [ -f "$DST_EVBAT" ] && [ -n "$STOCK_EVBAT_SHA" ]; then
                safe_bind_qml "$_t" "$SRC_EVBAT" "$DST_EVBAT" "$STOCK_EVBAT_SHA" "QButtonBatteryHomeItemEco3.qml" || true
            fi
            if [ -f "$BASE/ui/HomeTiles.sh" ] && is_mounted "$DST_HOME" && is_mounted "$DST_MENU"; then
                sh "$BASE/ui/HomeTiles.sh" start "$TH_HOME_DIR" >> "$LOG" 2>&1 ||
                    log "[$_t] editor unavailable, retaining original tiles"
            fi
        done

        # AppOSDManager's mainOSD.qml only with the option on: the launcher waits for this, and the changed file looks for
        # the option every 5 s. Switched on later, it works from the next start of the screen (ioniqapp-ctl.sh says so).
        { [ ! -f "$BASE/mute_ims_osd" ] && [ ! -f "$BASE/mute_batt_osd" ]; } || do_bind_osd || true

        # Conditionally bind Auto-Confirm QML ONLY when enabled (/rw_data/ioniqapp/skip_confirm)
        if [ -f "$BASE/skip_confirm" ]; then
            do_bind_confirm
        else
            do_unbind_confirm
        fi

        photo_layer unhook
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
        do_bind_fuelpanel || true

        # Apply saved Custom Boot Logo / Animation BEFORE ApplicationLauncher starts ApplicationManager
        [ -f "$BASE/mock" ] && export IONIQAPP_MOCK=1
        if [ -x "$BASE/bin/ioniq-bootlogo.sh" ]; then
            /bin/sh "$BASE/bin/ioniq-bootlogo.sh" boot_apply >> "$LOG" 2>&1 || true
        fi

        # Own photos in place of built-in profile pictures, before the home screen and the clock load them
        photo_layer boot_apply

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
        ( trap '' HUP; boot_guard_settle tiles; vehicle_theme; [ -x "$BASE/bin/ioniq-bootlogo.sh" ] && /bin/sh "$BASE/bin/ioniq-bootlogo.sh" target >/dev/null 2>&1 || true ) </dev/null >/dev/null 2>&1 &
    fi

    [ -z "$_detect_bg" ] || wait "$_detect_bg" 2>/dev/null || true

    # Mirror Dual Navigation, Cluster/HUD TBT source & Android Auto DPI flags to /run/iap2bt for addioCable
    sync_nav_flags() {
        _ir=${IONIQAPP_IAP2_RUN:-/run/iap2bt}
        if [ -f "$BASE/dual_nav" ] || [ -f "$BASE/tbt_onboard" ] || [ -f "$BASE/aa_dpi" ] || [ -d "$_ir" ]; then
            mkdir -p "$_ir" 2>/dev/null || true
            chmod 777 "$_ir" 2>/dev/null || true
            chsmack -a '*' "$_ir" 2>/dev/null || true
            if [ -f "$BASE/dual_nav" ] || [ -f "${IONIQAPP_ADDIO_DUAL_NAV:-/rw_data/om/iap2/dual_nav}" ]; then
                printf '1\n' > "$_ir/cpaac.dual_nav.tmp" 2>/dev/null && \
                    chmod 644 "$_ir/cpaac.dual_nav.tmp" 2>/dev/null && \
                    { chsmack -a '*' "$_ir/cpaac.dual_nav.tmp" 2>/dev/null || true; } && \
                    mv -f "$_ir/cpaac.dual_nav.tmp" "$_ir/cpaac.dual_nav" 2>/dev/null || true
            else
                rm -f "$_ir/cpaac.dual_nav" 2>/dev/null || true
            fi
            if [ -f "$BASE/tbt_onboard" ] || [ -f "${IONIQAPP_ADDIO_TBT_ONBOARD:-/rw_data/om/iap2/tbt_onboard}" ]; then
                printf '1\n' > "$_ir/tbt_onboard.tmp" 2>/dev/null && \
                    chmod 644 "$_ir/tbt_onboard.tmp" 2>/dev/null && \
                    { chsmack -a '*' "$_ir/tbt_onboard.tmp" 2>/dev/null || true; } && \
                    mv -f "$_ir/tbt_onboard.tmp" "$_ir/tbt_onboard" 2>/dev/null || true
            else
                rm -f "$_ir/tbt_onboard" 2>/dev/null || true
            fi
            if [ -r "$BASE/aa_dpi" ]; then
                _ad=$(tr -d '\r\n ' < "$BASE/aa_dpi" 2>/dev/null || echo "")
                case "$_ad" in
                    0)
                        printf '0\n' > "$_ir/aa.dpi.tmp" 2>/dev/null && \
                            chmod 644 "$_ir/aa.dpi.tmp" 2>/dev/null && \
                            { chsmack -a '*' "$_ir/aa.dpi.tmp" 2>/dev/null || true; } && \
                            mv -f "$_ir/aa.dpi.tmp" "$_ir/aa.dpi" 2>/dev/null || true
                        ;;
                    ''|*[!0-9]*|0*) ;;
                    *)
                        if [ "$_ad" -ge 80 ] && [ "$_ad" -le 400 ]; then
                            printf '%s\n' "$_ad" > "$_ir/aa.dpi.tmp" 2>/dev/null && \
                                chmod 644 "$_ir/aa.dpi.tmp" 2>/dev/null && \
                                { chsmack -a '*' "$_ir/aa.dpi.tmp" 2>/dev/null || true; } && \
                                mv -f "$_ir/aa.dpi.tmp" "$_ir/aa.dpi" 2>/dev/null || true
                        fi
                        ;;
                esac
            fi
        fi
        _om=${IONIQAPP_OM_DIR:-/rw_data/om}
        if has_ev_features; then
            if [ -r "$BASE/auto_precond" ] && [ "$(tr -d '\r\n ' < "$BASE/auto_precond" 2>/dev/null || echo "")" = "1" ]; then
                mkdir -p "$_om" 2>/dev/null || true
                if [ ! -f "$_om/aa-precond" ]; then
                    : > "$_om/aa-precond.tmp" 2>/dev/null && \
                        chmod 644 "$_om/aa-precond.tmp" 2>/dev/null && \
                        { chsmack -a '*' "$_om/aa-precond.tmp" 2>/dev/null || true; } && \
                        mv -f "$_om/aa-precond.tmp" "$_om/aa-precond" 2>/dev/null || true
                fi
            fi
            if [ -r "$BASE/auto_precond_min_soc" ]; then
                _ms=$(tr -d '\r\n ' < "$BASE/auto_precond_min_soc" 2>/dev/null || echo "")
                case "$_ms" in
                    ''|*[!0-9]*|0*) ;;
                    *)
                        if [ "$_ms" -ge 10 ] && [ "$_ms" -le 50 ]; then
                            mkdir -p "$_om" 2>/dev/null || true
                            printf '%s\n' "$_ms" > "$_om/aa-precond-min-soc.tmp" 2>/dev/null && \
                                chmod 644 "$_om/aa-precond-min-soc.tmp" 2>/dev/null && \
                                { chsmack -a '*' "$_om/aa-precond-min-soc.tmp" 2>/dev/null || true; } && \
                                mv -f "$_om/aa-precond-min-soc.tmp" "$_om/aa-precond-min-soc" 2>/dev/null || true
                        fi
                        ;;
                esac
            fi
        fi
    }
    sync_nav_flags

    run_addons start

    # Start persistent Tier 1 background watchers if armed
    [ -f "$BASE/mock" ] && export IONIQAPP_MOCK=1
    start_watchers
    start_keeper
    log_took "$_start_up" "start done, the launcher can go on"
    return 0
}

do_stop() {
    stop_keeper         # first, or it starts again what is stopped here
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
    for _pf in /run/ioniqapp/ota.pgid /run/ioniqapp/starkey.pgid /run/ioniqapp/rclimate.pgid /run/ioniqapp/sli.pgid /run/ioniqapp/autoheat.pgid /run/ioniqapp/autoproj.pgid /run/ioniqapp/evpanel.pgid /run/ioniqapp/precond.pid /run/ioniqapp/radiolog.pid /run/ioniqapp/canlog.pid; do
        if [ -f "$_pf" ]; then
            _p=$(cat "$_pf" 2>/dev/null || echo "")
            [ -n "$_p" ] && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
            rm -f "$_pf" 2>/dev/null || true
        fi
    done

    [ -x "$BASE/bin/ioniq-sli.sh" ] && /bin/sh "$BASE/bin/ioniq-sli.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-autoheat.sh" ] && /bin/sh "$BASE/bin/ioniq-autoheat.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-autoproj.sh" ] && /bin/sh "$BASE/bin/ioniq-autoproj.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-carinfo.sh" ] && /bin/sh "$BASE/bin/ioniq-carinfo.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-evpanel.sh" ] && /bin/sh "$BASE/bin/ioniq-evpanel.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-drivedata.sh" ] && /bin/sh "$BASE/bin/ioniq-drivedata.sh" stop >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-fastboot.sh" ] && /bin/sh "$BASE/bin/ioniq-fastboot.sh" release >/dev/null 2>&1 || true
    unbind_all_home
    photo_layer unhook
    for _blm in $(awk 'index($2, "/app/bin/") == 1 && substr($2, length($2) - 3) == ".mp4" { print $2 }' /proc/mounts 2>/dev/null); do
        while is_mounted "$_blm"; do umount -l "$_blm" 2>/dev/null || break; done
    done
    do_unbind_confirm
    do_unbind_statusbar
    do_unbind_osd
    do_unbind_evpanel
    log "stopped ioniqapp"
    return 0
}

case "${1:-start}" in
    start)            do_start ;;
    stop)             do_stop ;;
    restart)          do_stop; sleep 1; do_start ;;
    keep)             echo $$ > "$KEEPF"; keep_running ;;
    bind-confirm)     do_bind_confirm ;;
    unbind-confirm)   do_unbind_confirm ;;
    bind-statusbar)   photo_layer unhook; do_bind_statusbar; photo_layer boot_apply ;;
    unbind-statusbar) photo_layer unhook; do_unbind_statusbar; photo_layer boot_apply ;;
    bind-evpanel)     do_bind_evpanel ;;
    unbind-evpanel)   do_unbind_evpanel ;;
    bind-fuelpanel)   do_bind_fuelpanel ;;
    unbind-fuelpanel) do_unbind_fuelpanel ;;
    sync-osd)         do_sync_osd ;;
    apply-vehicle)    do_apply_vehicle ;;
    *)                echo "Usage: $0 {start|stop|restart|bind-confirm|unbind-confirm|bind-statusbar|unbind-statusbar|bind-evpanel|unbind-evpanel|bind-fuelpanel|unbind-fuelpanel|sync-osd|apply-vehicle}" >&2; exit 2 ;;
esac
