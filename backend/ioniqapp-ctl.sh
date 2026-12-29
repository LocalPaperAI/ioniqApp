#!/bin/sh
# ioniqapp-ctl.sh - Root system controller for IONIQ Control (Gen5W_L 260128).
# Invoked by ioniqappd with parameters passed ONLY via environment variables:
#   IQ_ACTION, IQ_SSID, IQ_PSK, IQ_USE_SAVED, IQ_EXTRA, IONIQAPP_MOCK
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

ACTION=${1:-${IQ_ACTION:-status}}
BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
if [ ! -d "$BASE" ]; then
    mkdir -p "$BASE" 2>/dev/null || true
fi
if [ ! -d "$BASE" ] || [ ! -w "$BASE" ]; then
    BASE=/tmp/ioniqapp-data
    [ -d "$BASE" ] || mkdir -p "$BASE" 2>/dev/null || true
fi
RUN_IQ=${IONIQAPP_RUNDIR:-/run/ioniqapp}
if [ ! -d "$RUN_IQ" ]; then
    mkdir -p "$RUN_IQ" 2>/dev/null || RUN_IQ=/tmp
fi
[ -w "$RUN_IQ" ] || RUN_IQ=/tmp
RUNDIR="$RUN_IQ"
SAVED_FILE="$BASE/wifi_saved.tsv"
SETTINGS_FILE="$BASE/settings.conf"
. "${0%/*}/ioniq-lang.sh"
. "${0%/*}/ioniq-vehicle.sh"
LOG_FILE="/tmp/ioniqapp.log"
LOCK_DIR="/tmp/ioniqapp-wifi.lock"
WPA_CTRL="/tmp/wpa_ctrl"
IAP2_RUN=${IONIQAPP_IAP2_RUN:-/run/iap2bt}
OM_DIR=${IONIQAPP_OM_DIR:-/rw_data/om}
OM_IAP2_DIR=${IONIQAPP_OM_IAP2_DIR:-/rw_data/om/iap2}
SYS_NET=${IONIQ_SYS_CLASS_NET:-/sys/class/net}
WT_ITZ_PATH=${IONIQAPP_WT_ITZ:-/Data/mnt-wt/shared/public/wt.itz}
SSH_PORT=2222
LAN_DIR=/rw_data/lan
SINON_HOME=/tmp/sinon-home

log() {
    printf '[%s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG_FILE" 2>/dev/null
}

jesc() {
    case "$1" in
        *\\*|*\"*|*[[:cntrl:]]*)
            printf '%s' "$1" | awk '
                BEGIN { RS=""; ORS="" }
                {
                    gsub(/\\/, "\\\\")
                    gsub(/"/, "\\\"")
                    gsub(/\r/, "")
                    gsub(/\t/, "\\t")
                    gsub(/\n/, "\\n")
                    printf "%s", $0
                }
            '
            ;;
        *)
            printf '%s' "$1"
            ;;
    esac
}

jesc_var() {
    eval "_jv_in=\$$1"
    case "$_jv_in" in
        *\\*|*\"*|*[[:cntrl:]]*)
            _jv_out=$(jesc "$_jv_in")
            eval "$1=\$_jv_out"
            ;;
    esac
}

wesc() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'
}

# Decode \xHH, \\, \", \t escapes emitted by iw scan / wpa_cli into raw UTF-8 bytes
unescape_ssid() {
    LC_ALL=C awk '
        function hexv(c,    p) {
            p = index("0123456789abcdef", tolower(c))
            return p > 0 ? p - 1 : -1
        }
        function decode(s,    out, i, n, c, h1, h2) {
            out = ""; i = 1; n = length(s)
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == "\\" && i < n) {
                    c2 = substr(s, i + 1, 1)
                    if (c2 == "x" && i + 3 <= n) {
                        h1 = hexv(substr(s, i + 2, 1))
                        h2 = hexv(substr(s, i + 3, 1))
                        if (h1 >= 0 && h2 >= 0) {
                            out = out sprintf("%c", h1 * 16 + h2)
                            i += 4
                            continue
                        }
                    } else if (c2 == "\\") { out = out "\\"; i += 2; continue }
                    else if (c2 == "\"") { out = out "\""; i += 2; continue }
                    else if (c2 == "t") { out = out "\t"; i += 2; continue }
                    else if (c2 == "e") { out = out sprintf("%c", 27); i += 2; continue }
                }
                out = out c
                i++
            }
            return out
        }
        BEGIN { ORS="" }
        {
            if (NR > 1) printf "\n"
            printf "%s", decode($0)
        }
    '
}

first_wl() {
    for _fwl in "$SYS_NET"/wl*; do
        [ -e "$_fwl" ] && { printf '%s\n' "${_fwl##*/}"; return 0; }
    done
    return 0
}
first_wl_into() {
    eval "$1=''"
    for _fwl in "$SYS_NET"/wl*; do
        if [ -e "$_fwl" ]; then
            _fwl_n=${_fwl##*/}
            eval "$1=\$_fwl_n"
            return 0
        fi
    done
    return 0
}
freq_to_chan_into() {
    _ftc=${1:-0}
    _ftc_out=0
    case "$_ftc" in ''|0|*[!0-9]*) _ftc_out=0 ;;
        *)
            if [ "$_ftc" -ge 2412 ] && [ "$_ftc" -le 2472 ]; then
                _ftc_out=$(( (_ftc - 2407) / 5 ))
            elif [ "$_ftc" -eq 2484 ]; then
                _ftc_out=14
            elif [ "$_ftc" -ge 5180 ] && [ "$_ftc" -le 5885 ]; then
                _ftc_out=$(( (_ftc - 5000) / 5 ))
            fi
            ;;
    esac
    eval "$2=\$_ftc_out"
}
dbm_to_bars_into() {
    _dtb=${1:-}
    _dtb_out=0
    case "$_dtb" in
        ''|0) _dtb_out=0 ;;
        -[0-9]*|[0-9]*)
            if [ "$_dtb" -ge -55 ] 2>/dev/null; then _dtb_out=4
            elif [ "$_dtb" -ge -67 ] 2>/dev/null; then _dtb_out=3
            elif [ "$_dtb" -ge -78 ] 2>/dev/null; then _dtb_out=2
            elif [ "$_dtb" -ge -88 ] 2>/dev/null; then _dtb_out=1
            fi
            ;;
    esac
    eval "$2=\$_dtb_out"
}
freq_to_chan() {
    f=$1
    if [ -z "$f" ] || [ "$f" = "0" ]; then echo 0; return; fi
    if [ "$f" -ge 2412 ] && [ "$f" -le 2472 ]; then
        echo $(( (f - 2407) / 5 ))
    elif [ "$f" -eq 2484 ]; then
        echo 14
    elif [ "$f" -ge 5180 ] && [ "$f" -le 5885 ]; then
        echo $(( (f - 5000) / 5 ))
    else
        echo 0
    fi
}

dbm_to_bars() {
    s=$1
    if [ -z "$s" ]; then echo 0; return; fi
    if [ "$s" -ge -55 ]; then echo 4
    elif [ "$s" -ge -67 ]; then echo 3
    elif [ "$s" -ge -78 ]; then echo 2
    elif [ "$s" -ge -88 ]; then echo 1
    else echo 0
    fi
}

shq() {
    printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

saved_has() {
    [ -f "$SAVED_FILE" ] || return 1
    IQ_MATCH="$1" awk -F '\t' '$1 == ENVIRON["IQ_MATCH"] { found=1; exit } END { exit !found }' "$SAVED_FILE" 2>/dev/null
}

saved_get_psk() {
    [ -f "$SAVED_FILE" ] || return 1
    IQ_MATCH="$1" awk -F '\t' '$1 == ENVIRON["IQ_MATCH"] { print $2; exit }' "$SAVED_FILE" 2>/dev/null
}

saved_get_sec() {
    [ -f "$SAVED_FILE" ] || return 1
    IQ_MATCH="$1" awk -F '\t' '$1 == ENVIRON["IQ_MATCH"] { print $3; exit }' "$SAVED_FILE" 2>/dev/null
}

saved_put() {
    s=$1; p=$2; sec=${3:-WPA2}
    # Reject tabs/newlines that would corrupt tab-delimited TSV storage
    case "$s" in *'	'*|*'
'*) return 1 ;; esac
    case "$p" in *'	'*|*'
'*) return 1 ;; esac
    mkdir -p "$BASE" 2>/dev/null
    tmp="$SAVED_FILE.tmp.$$"
    if [ -f "$SAVED_FILE" ]; then
        if ! IQ_MATCH="$s" awk -F '\t' '$1 != ENVIRON["IQ_MATCH"] { print }' "$SAVED_FILE" > "$tmp" 2>/dev/null; then
            rm -f "$tmp" 2>/dev/null
            return 1
        fi
    else
        : > "$tmp"
    fi
    printf '%s\t%s\t%s\n' "$s" "$p" "$sec" >> "$tmp" || { rm -f "$tmp" 2>/dev/null; return 1; }
    chmod 600 "$tmp" 2>/dev/null
    mv -f "$tmp" "$SAVED_FILE" 2>/dev/null
    sync 2>/dev/null || true
}

saved_del() {
    [ -f "$SAVED_FILE" ] || return 0
    tmp="$SAVED_FILE.tmp.$$"
    if IQ_MATCH="$1" awk -F '\t' '$1 != ENVIRON["IQ_MATCH"] { print }' "$SAVED_FILE" > "$tmp" 2>/dev/null; then
        chmod 600 "$tmp" 2>/dev/null
        mv -f "$tmp" "$SAVED_FILE" 2>/dev/null || { rm -f "$tmp" 2>/dev/null; return 1; }
        sync 2>/dev/null || true
    else
        rm -f "$tmp" 2>/dev/null
        return 1
    fi
}

emit_saved_json() {
    if [ ! -f "$SAVED_FILE" ]; then
        printf '{"ok":true,"networks":[]}\n'
        return
    fi
    awk -F '\t' '
        function jesc(str,    t) {
            t = str
            gsub(/\\/, "\\\\", t)
            gsub(/"/, "\\\"", t)
            gsub(/\r/, "", t)
            return t
        }
        BEGIN { printf "{\"ok\":true,\"networks\":["; first = 1 }
        $1 != "" {
            if (!first) printf ","
            first = 0
            sec = ($3 != "") ? $3 : ($2 != "" ? "WPA2" : "OPEN")
            has_psk = ($2 != "") ? "true" : "false"
            printf "{\"ssid\":\"%s\",\"security\":\"%s\",\"has_psk\":%s}", jesc($1), jesc(sec), has_psk
        }
        END { printf "]}\n" }
    ' "$SAVED_FILE" 2>/dev/null || printf '{"ok":true,"networks":[]}\n'
}

# save_setting() is provided by backend/ioniq-lang.sh (atomic sync+rename, skips unchanged writes, preserves VEHICLE=).
save_failed() { printf '{"ok":false,"error":"save_failed","message":"%s"}\n' "$(msg save_failed)"; }
# Full or read-only storage: many settings are saved deep inside a helper, which cannot tell the page about it.
can_save() {
    [ "${IONIQAPP_MOCK:-0}" != 1 ] || return 0
    [ "$BASE" = "${IONIQAPP_BASE:-/rw_data/ioniqapp}" ] || return 1     # in /tmp it is gone after the next start
    { echo 1 > "$BASE/.can_save.$$"; } 2>/dev/null && [ -s "$BASE/.can_save.$$" ]
    _cs=$?
    rm -f "$BASE/.can_save.$$" 2>/dev/null
    return $_cs
}

# A setting that is off when its file is gone. A file that is not there is fine, one that stays is not saved.
# On storage that cannot be written $BASE is in /tmp: the file that counts at the next start is still the real one.
gone() {
    rm -f "$@" 2>/dev/null
    for _gf in "$@"; do
        [ ! -e "$_gf" ] && [ ! -L "$_gf" ] || return 1
        case "$_gf" in "$BASE"/*) [ ! -e "${IONIQAPP_BASE:-/rw_data/ioniqapp}/${_gf#"$BASE"/}" ] || return 1 ;; esac
    done
}
# keep FILE [TEXT]: all or nothing
keep() {
    if { [ $# -lt 2 ] || printf '%s\n' "$2"; } 2>/dev/null > "$1.tmp.$$" && mv -f "$1.tmp.$$" "$1" 2>/dev/null; then return 0; fi
    rm -f "$1.tmp.$$" 2>/dev/null
    return 1
}

# Handle POST /api/settings/lang (IQ_LANG = "auto" or installed code; optional IQ_EXTRA QML hint).
# Runs detect_lang() ONLY when manually switching back to "auto"; preserves VEHICLE= and BRAND=.
cmd_set_lang() {
    l=${IQ_LANG:-auto}
    is_lang_mode "$l" || {
        printf '{"ok":false,"error":"invalid_lang","message":"Unsupported language."}\n'
        return
    }
    if [ "$l" = "auto" ]; then
        _dl=$(detect_lang "${IQ_EXTRA:-}")
        save_setting DETECTED_LANG "$_dl" || { save_failed; return; }
        save_setting LANG_MODE "auto" || { save_failed; return; }
        save_setting LANG "$_dl" || { save_failed; return; }
        sync_lang_mirror "$_dl"
        sync 2>/dev/null || true
        _lname=$(lang_display_name "$_dl")
        printf '{"ok":true,"lang_mode":"auto","detected_lang":"%s","lang":"%s","message":"%s"}\n' \
            "$_dl" "$_dl" "$(msg lang_set_auto "$_lname")"
    else
        _dl=$(get_detected_lang)
        save_setting LANG_MODE "$l" || { save_failed; return; }
        save_setting LANG "$l" || { save_failed; return; }
        sync_lang_mirror "$l"
        sync 2>/dev/null || true
        printf '{"ok":true,"lang_mode":"%s","detected_lang":"%s","lang":"%s","message":"%s"}\n' \
            "$l" "$_dl" "$l" "$(msg lang_set)"
    fi
}

# Handle POST /api/settings/syslang (one-shot boot language report from AppHomeScreen QML).
# Updates $BASE/sys_lang & DETECTED_LANG (only if changed); updates LANG only if LANG_MODE=auto.
cmd_sync_syslang() {
    _nl=$(normalize_lang "${IQ_EXTRA:-}") || {
        printf '{"ok":false,"error":"invalid_lang"}\n'
        return
    }
    write_if_changed "$BASE/sys_lang" "$_nl"
    save_setting DETECTED_LANG "$_nl" || { save_failed; return; }
    _lm=$(get_lang_mode)
    if [ "$_lm" = "auto" ]; then
        _eff="$_nl"
        save_setting LANG "$_eff" || { save_failed; return; }
        sync_lang_mirror "$_eff"
    else
        _eff=$(get_lang)
    fi
    sync 2>/dev/null || true
    printf '{"ok":true,"lang_mode":"%s","detected_lang":"%s","lang":"%s"}\n' "$_lm" "$_nl" "$_eff"
}

# Settings -> Vehicle Type: auto (detect), ev or other
cmd_set_vehicle() {
    _v=${IQ_EXTRA:-auto}
    case "$_v" in
        auto|ev|other) ;;
        *) printf '{"ok":false,"error":"invalid_vehicle","message":"Invalid vehicle type."}\n'; return ;;
    esac
    save_setting VEHICLE "$_v" || { save_failed; return; }
    detect_vehicle
    if [ "$VEHICLE_EV" = "false" ]; then
        _h_pc=$(helper_path ioniq-precond.sh)
        [ "$(/bin/sh "$_h_pc" state 2>/dev/null)" = "on" ] && /bin/sh "$_h_pc" stop >/dev/null 2>&1
    fi
    [ -x "$BIN_DIR/ioniqapp-boot.sh" ] && /bin/sh "$BIN_DIR/ioniqapp-boot.sh" apply-vehicle >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    # a key for battery preconditioning: back to the car, or ours again
    /bin/sh "$(helper_path ioniq-starkey.sh)" restart >/dev/null 2>&1 || true
    log "set_vehicle: setting=$VEHICLE_SETTING detected=$VEHICLE_TYPE ev=$VEHICLE_EV"
    printf '{"ok":true,"vehicle":"%s","message":"%s"}\n' "$_v" "$(msg vehicle_set)"
}

# Handle POST /api/settings/brand (IQ_EXTRA = "auto" | "hyundai" | "kia"):
# runs detect_brand() ONLY when manually switching back to "auto"; preserves VEHICLE= and LANG=.
cmd_set_brand() {
    b=${IQ_EXTRA:-auto}
    is_brand_mode "$b" || {
        printf '{"ok":false,"error":"invalid_brand","message":"%s"}\n' "$(msg brand_invalid)"
        return
    }
    if [ "$b" = "auto" ]; then
        _det=$(detect_brand)
        save_setting DETECTED_BRAND "$_det" || { save_failed; return; }
    else
        _det=$(get_detected_brand)
    fi
    save_setting BRAND "$b" || { save_failed; return; }
    case "$b" in
        kia|kia_blue|hyundai) _act="$b" ;;
        *) _act="$_det" ;;
    esac
    sync_brand_assets "$_act"
    sync 2>/dev/null || true
    case "$_act" in
        kia_blue) _act_lbl="Kia Blue" ;;
        kia)      _act_lbl="Kia Neon" ;;
        *)        _act_lbl="Hyundai" ;;
    esac
    if [ "$b" = "auto" ]; then
        _lbl="Auto ($_act_lbl)"
    else
        _lbl="$_act_lbl"
    fi
    printf '{"ok":true,"brand_mode":"%s","detected_brand":"%s","active_brand":"%s","message":"%s"}\n' \
        "$b" "$_det" "$_act" "$(msg brand_set "$_lbl")"
}

# Refuse electric-only commands on other cars: require_ev || return
require_ev() {
    has_ev_features && return 0
    printf '{"ok":false,"error":"not_electric","message":"%s"}\n' "$(msg ev_only)"
    return 1
}

# The other way round: the side panel and service reminder are for petrol, diesel and hybrid cars
require_fuel() {
    has_ev_features || return 0
    printf '{"ok":false,"error":"electric","message":"%s"}\n' "$(msg fuel_only)"
    return 1
}

confirm_skip_enabled() {
    [ -f "$BASE/skip_confirm" ]
}

confirm_is_bound() {
    mounts_has_target "/app/share/AppStandbyClock/qml_eco3.0/Screen_AppStandbyClock_Confirm_Profile.qml" || \
    mounts_has_target "/app/share/AppStandbyClock/new_qml/Screen_AppStandbyClock_Confirm_Profile.qml" || \
    mounts_has_target "/app/share/AppStandbyClock/qml_genesis/Screen_AppStandbyClock_Confirm_Profile.qml"
}

fastboot_enabled() {
    [ -f "$BASE/fast_boot" ]
}

cmd_fastboot_enable() {
    _h_fb=$(helper_path ioniq-fastboot.sh)
    if [ -x "$_h_fb" ]; then
        /bin/sh "$_h_fb" on >/dev/null 2>&1 || true
    else
        mkdir -p "$BASE" 2>/dev/null || true
        printf '1\n' > "$BASE/fast_boot"
        chmod 644 "$BASE/fast_boot" 2>/dev/null || true
        chsmack -a '_' "$BASE/fast_boot" 2>/dev/null || true
    fi
    sync 2>/dev/null || true
    log "fastboot_enable: fast_boot enabled"
    printf '{"ok":true,"enabled":true,"message":"%s"}\n' "$(msg fastboot_on)"
}

cmd_fastboot_disable() {
    gone "$BASE/fast_boot" || { save_failed; return; }
    _h_fb=$(helper_path ioniq-fastboot.sh)
    [ ! -x "$_h_fb" ] || /bin/sh "$_h_fb" off >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "fastboot_disable: fast_boot disabled"
    printf '{"ok":true,"enabled":false,"message":"%s"}\n' "$(msg fastboot_off)"
}

cmd_confirm_enable() {
    mkdir -p "$BASE" 2>/dev/null || true
    printf '1\n' > "$BASE/skip_confirm"
    chmod 644 "$BASE/skip_confirm" 2>/dev/null || true
    chsmack -a '_' "$BASE/skip_confirm" 2>/dev/null || true
    [ -x "$BASE/bin/ioniqapp-boot.sh" ] && /bin/sh "$BASE/bin/ioniqapp-boot.sh" bind-confirm >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "confirm_enable: skip_confirm enabled (bound=$(confirm_is_bound && echo 1 || echo 0))"
    printf '{"ok":true,"skip_enabled":true,"message":"%s"}\n' "$(msg confirm_on)"
}

cmd_confirm_disable() {
    gone "$BASE/skip_confirm" || { save_failed; return; }
    [ -x "$BASE/bin/ioniqapp-boot.sh" ] && /bin/sh "$BASE/bin/ioniqapp-boot.sh" unbind-confirm >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "confirm_disable: skip_confirm disabled"
    printf '{"ok":true,"skip_enabled":false,"message":"%s"}\n' "$(msg confirm_off)"
}

autoproj_enabled() {
    [ -f "$BASE/auto_projection" ]
}

cmd_autoproj_enable() {
    _h_ap=$(helper_path ioniq-autoproj.sh)
    if [ -x "$_h_ap" ]; then
        /bin/sh "$_h_ap" on >/dev/null 2>&1 || true
    else
        mkdir -p "$BASE" 2>/dev/null || true
        printf '1\n' > "$BASE/auto_projection"
        chmod 644 "$BASE/auto_projection" 2>/dev/null || true
        chsmack -a '_' "$BASE/auto_projection" 2>/dev/null || true
    fi
    sync 2>/dev/null || true
    log "autoproj_enable: auto_projection enabled"
    printf '{"ok":true,"enabled":true,"message":"%s"}\n' "$(msg autoproj_on)"
}

cmd_autoproj_disable() {
    gone "$BASE/auto_projection" || { save_failed; return; }
    _h_ap=$(helper_path ioniq-autoproj.sh)
    [ ! -x "$_h_ap" ] || /bin/sh "$_h_ap" off >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "autoproj_disable: auto_projection disabled"
    printf '{"ok":true,"enabled":false,"message":"%s"}\n' "$(msg autoproj_off)"
}

# ============================================================================
# SHARED TIER 1 + TIER 2 FEATURES (Vehicle, Status Bar, OTA, Star Key, Logs, CAN, USB)
# ============================================================================
BIN_DIR="$BASE/bin"
LOG_DIR="$BASE/logs"
if [ ! -d "$LOG_DIR/can" ]; then
    mkdir -p "$LOG_DIR" "$LOG_DIR/can" 2>/dev/null || true
fi

_IQ_CR=$(printf '\r')
PROC_MOUNTS=""
PROC_MOUNTS_LOADED=0

load_proc_mounts() {
    PROC_MOUNTS=" "
    if [ -r /proc/mounts ]; then
        while IFS=' ' read -r _pm_dev _pm_mp _pm_rest; do
            [ -n "${_pm_mp:-}" ] && PROC_MOUNTS="${PROC_MOUNTS}${_pm_mp} "
        done < /proc/mounts
    fi
    PROC_MOUNTS_LOADED=1
}

mounts_has_target() {
    [ "${PROC_MOUNTS_LOADED:-0}" = "1" ] || load_proc_mounts
    case "$PROC_MOUNTS" in
        *" $1 "*) return 0 ;;
        *) return 1 ;;
    esac
}

strip_ws_var() {
    eval "_swv=\$$1"
    _swv=${_swv%"$_IQ_CR"}
    while :; do
        case "$_swv" in ' '*|'	'*|"$_IQ_CR"*) _swv=${_swv#?} ;; *) break ;; esac
    done
    while :; do
        case "$_swv" in *' '|*'	'|*"$_IQ_CR") _swv=${_swv%?} ;; *) break ;; esac
    done
    eval "$1=\$_swv"
}

read_first_line() {
    _rfl=""
    if [ -r "$1" ]; then
        IFS= read -r _rfl < "$1" 2>/dev/null || true
        _rfl=${_rfl%"$_IQ_CR"}
    fi
    eval "$2=\$_rfl"
}

read_token() {
    _rtk=""
    if [ -r "$1" ]; then
        IFS= read -r _rtk < "$1" 2>/dev/null || true
        strip_ws_var _rtk
    fi
    eval "$2=\$_rtk"
}

lower_ascii_into() {
    _lai=$1
    case "$_lai" in
        *[A-Z]*) _lai=$(printf '%s' "$_lai" | tr 'A-Z' 'a-z') ;;
    esac
    eval "$2=\$_lai"
}

file_bytes_into() {
    _fbi=0
    if [ -f "$1" ]; then
        _fbi=$(stat -c '%s' "$1" 2>/dev/null || stat -f '%z' "$1" 2>/dev/null || { wc -c < "$1" 2>/dev/null | tr -d ' '; } || echo 0)
        case "$_fbi" in ''|*[!0-9]*) _fbi=0 ;; esac
    fi
    eval "$2=\$_fbi"
}

pidfile_running() {
    [ -r "$1" ] || return 1
    read_token "$1" _pfr_p
    case "$_pfr_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_pfr_p" 2>/dev/null || return 1
    if [ -r "/proc/$_pfr_p/cmdline" ]; then
        grep -q "$2" "/proc/$_pfr_p/cmdline" 2>/dev/null || return 1
    fi
    return 0
}

autoheat_pid_running() {
    [ -r "$1" ] || return 1
    read_token "$1" _ahp
    case "$_ahp" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_ahp" 2>/dev/null || return 1
    if [ -r "/proc/$_ahp/comm" ]; then
        read_token "/proc/$_ahp/comm" _ahc
        case "$_ahc" in TestCrypto|CANService|ioniq-autoheat) return 0 ;; esac
    fi
    if [ -r "/proc/$_ahp/cmdline" ]; then
        tr '\0' ' ' < "/proc/$_ahp/cmdline" 2>/dev/null | grep -qE '(TestCrypto|CANService|ioniq-autoheat).*watch' || return 1
    fi
    return 0
}

helper_path() {
    if [ -x "$BIN_DIR/$1" ]; then
        echo "$BIN_DIR/$1"
    else
        _self_dir=${0%/*}
        [ -x "$_self_dir/$1" ] && echo "$_self_dir/$1" || echo "$BIN_DIR/$1"
    fi
}

statusbar_enabled() {
    [ ! -f "$BASE/no_statusbar" ]
}

statusbar_is_bound() {
    mounts_has_target "/app/share/Statusbar/qml_eco3.0/main.qml" || \
    mounts_has_target "/app/share/Statusbar/qml_new2.0/main.qml" || \
    mounts_has_target "/app/share/Statusbar/qml_genesis/main.qml"
}

evpanel_enabled() {
    [ ! -f "$BASE/no_evpanel" ]
}

evpanel_slot_into() {
    _es_v="electricity"
    if [ -s "$BASE/evpanel_slot" ]; then
        read_token "$BASE/evpanel_slot" _rd_es
        case "$_rd_es" in electricity|compass|clock|ev) _es_v="$_rd_es" ;; esac
    fi
    eval "$1=\$_es_v"
}

evpanel_slot() {
    evpanel_slot_into _es_out
    printf '%s' "$_es_out"
}

evpanel_hero_into() {
    _evh_v=0
    if [ -r "$BASE/panel.conf" ]; then
        _evh_raw=$(cat "$BASE/panel.conf" 2>/dev/null || echo "")
        for _evh_t in $_evh_raw; do
            case "$_evh_t" in
                hd=0|hd=1|hd=2) _evh_v=${_evh_t#hd=} ;;
            esac
        done
    fi
    eval "$1=\$_evh_v"
}

evpanel_is_bound_for() {
    case "$1" in
        compass) mounts_has_target "/app/plugins/CompassWidget/qml/QHMI_CompassWidget_Main_AW.qml" ;;
        clock)   mounts_has_target "/app/plugins/ClockWidget/qml/QHMI_ClockWidget_ScreenMain_AW.qml" ;;
        ev)      mounts_has_target "/app/plugins/PHEVWidget/qml/main_AW.qml" ;;
        *)       mounts_has_target "/app/plugins/ElectricityUseWidget/qml/QHMI_PHEVWidget_ScreenMain_AW.qml" ;;
    esac
}

evpanel_is_bound() {
    evpanel_slot_into _eib_s
    evpanel_is_bound_for "$_eib_s"
}

fuelpanel_slot_into() {
    _fp_v="off"
    if [ -s "$BASE/fuelpanel_slot" ]; then
        read_token "$BASE/fuelpanel_slot" _rd_fp
        case "$_rd_fp" in compass|clock) _fp_v="$_rd_fp" ;; esac
    fi
    eval "$1=\$_fp_v"
}

# Whole km from "39114.8" or "-120"; empty for anything else
km_into() {
    _kmv=${1%%.*}
    case "${_kmv#-}" in
        ''|*[!0-9]*|0?*|????????*) _kmv="" ;;
    esac
    eval "$2=\$_kmv"
}

# Km to the next service (negative = overdue) from what ioniq-carinfo stored, or null (0 forks)
service_left_into() {
    _sl_odo=""; _sl_svc=""; _sl_at=""
    if [ -r "$BASE/carinfo.state" ]; then
        while read -r _sl_line || [ -n "${_sl_line:-}" ]; do
            for _sl_w in $_sl_line; do
                case "$_sl_w" in
                    odo=*)     km_into "${_sl_w#*=}" _sl_odo ;;
                    svc=*)     km_into "${_sl_w#*=}" _sl_svc ;;
                    svc_odo=*) km_into "${_sl_w#*=}" _sl_at ;;
                esac
            done
        done < "$BASE/carinfo.state"
    fi
    if [ -n "$_sl_svc" ] && [ -n "$_sl_odo" ] && [ -n "$_sl_at" ]; then
        _sl_svc=$((_sl_svc - (_sl_odo - _sl_at)))
    fi
    eval "$1=\${_sl_svc:-null}"
}

# "6.49:PLN", with one of the currencies of the page (0 forks)
fuel_price_ok() {
    case "${1#*:}" in EUR|PLN|GBP|CZK|SEK|NOK|DKK|CHF|HUF|RON|TRY|USD) ;; *) return 1 ;; esac
    case "${1%%:*}" in [0-9].[0-9][0-9]|[0-9][0-9].[0-9][0-9]|[0-9][0-9][0-9].[0-9][0-9]) return 0 ;; esac
    return 1
}

# Single-pass settings.conf + cached AppHomeScreen args reader (0 forks in steady state)
fast_read_settings_and_vehicle() {
    CUR_LANG=""
    CUR_LANG_MODE=""
    CUR_DET_LANG="en"
    VEHICLE_SETTING="auto"
    CUR_BRAND_MODE="auto"
    CUR_DET_BRAND="hyundai"
    CUR_SERVICE_KM="off"
    CUR_DRIVE_LOG="off"
    CUR_DRIVE_DATA="false"
    CUR_FUEL_PRICE=""
    if [ -r "$SETTINGS_FILE" ]; then
        while IFS='=' read -r _sk _sv || [ -n "${_sk:-}" ]; do
            strip_ws_var _sk
            strip_ws_var _sv
            case "$_sk" in
                LANG_MODE)
                    is_lang_mode "$_sv" && CUR_LANG_MODE="$_sv"
                    ;;
                DETECTED_LANG)
                    is_lang "$_sv" && CUR_DET_LANG="$_sv"
                    ;;
                LANG)
                    is_lang "$_sv" && CUR_LANG="$_sv"
                    ;;
                VEHICLE)
                    case "$_sv" in ev|other) VEHICLE_SETTING="$_sv" ;; *) VEHICLE_SETTING="auto" ;; esac
                    ;;
                SERVICE_KM)
                    case "$_sv" in 500|1000|2000) CUR_SERVICE_KM="$_sv" ;; esac
                    ;;
                DRIVE_LOG)
                    [ "$_sv" = on ] && CUR_DRIVE_LOG="on"
                    ;;
                DRIVE_DATA)
                    [ "$_sv" = on ] && CUR_DRIVE_DATA="true"
                    ;;
                FUEL_PRICE)
                    fuel_price_ok "$_sv" && CUR_FUEL_PRICE="$_sv"
                    ;;
                BRAND)
                    case "$_sv" in auto|hyundai|kia|kia_blue) CUR_BRAND_MODE="$_sv" ;; *) CUR_BRAND_MODE="auto" ;; esac
                    ;;
                DETECTED_BRAND)
                    case "$_sv" in hyundai|kia|kia_blue) CUR_DET_BRAND="$_sv" ;; *) CUR_DET_BRAND="hyundai" ;; esac
                    ;;
            esac
        done < "$SETTINGS_FILE"
    fi
    if [ -z "$CUR_LANG_MODE" ]; then
        if [ -n "$CUR_LANG" ]; then CUR_LANG_MODE="$CUR_LANG"; else CUR_LANG_MODE="auto"; fi
    fi
    if is_lang "$CUR_LANG_MODE"; then
        CUR_LANG="$CUR_LANG_MODE"
    elif [ -z "$CUR_LANG" ]; then
        CUR_LANG="$CUR_DET_LANG"
    fi
    case "$CUR_BRAND_MODE" in
        kia|kia_blue|hyundai) CUR_ACT_BRAND="$CUR_BRAND_MODE" ;;
        *) CUR_ACT_BRAND="$CUR_DET_BRAND" ;;
    esac

    VEH_PITCH=""
    _et_live=""
    _arg_cache="$RUN_IQ/home_args.cache"
    _cached_pid=""
    if [ -r "$_arg_cache" ]; then
        read_first_line "$_arg_cache" _ac_line
        set -- $_ac_line
        _cached_pid=${1:-}
        if [ -n "$_cached_pid" ] && [ -d "/proc/$_cached_pid" ]; then
            _et_live=${2:-}
            [ "$_et_live" = "-" ] && _et_live=""
            VEH_PITCH=${3:-}
            [ "$VEH_PITCH" = "-" ] && VEH_PITCH=""
        else
            _cached_pid=""
        fi
    fi
    if [ -z "$_cached_pid" ]; then
        _hp=$(pidof AppHomeScreen ApplicationManager 2>/dev/null || echo "")
        set -- $_hp
        _p1=${1:-}
        if [ -n "$_p1" ] && [ -r "/proc/$_p1/cmdline" ]; then
            for _hp_i in $_hp; do
                [ -r "/proc/$_hp_i/cmdline" ] || continue
                for _la_tok in $(tr '\0' '\n' < "/proc/$_hp_i/cmdline" 2>/dev/null); do
                    case "$_la_tok" in
                        -et:[0-9]*) [ -z "$_et_live" ] && _et_live=${_la_tok#-et:} ;;
                        -pitch:[0-9]*) [ -z "$VEH_PITCH" ] && VEH_PITCH=${_la_tok#-pitch:} ;;
                    esac
                done
                [ -n "$_et_live" ] && [ -n "$VEH_PITCH" ] && break
            done
            printf '%s %s %s\n' "$_p1" "${_et_live:--}" "${VEH_PITCH:--}" > "$_arg_cache" 2>/dev/null || true
        fi
    fi
    case "$_et_live" in *[!0-9]*) _et_live="" ;; esac
    read_token "$BASE/vehicle_et" _et_seen
    case "$_et_seen" in *[!0-9]*) _et_seen="" ;; esac
    if [ -n "$_et_live" ] && [ "$_et_live" != "$_et_seen" ]; then
        printf '%s\n' "$_et_live" > "$BASE/vehicle_et" 2>/dev/null || true
        chmod 644 "$BASE/vehicle_et" 2>/dev/null || true
        chsmack -a '_' "$BASE/vehicle_et" 2>/dev/null || true
    fi
    _et_eff=${_et_live:-$_et_seen}
    case "$_et_eff" in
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

ah_clamp_into() {
    _aci=${1:-0}
    case "$_aci" in
        -[0-9]|-[0-9][0-9]|[0-9]|[0-9][0-9]) ;;
        +[0-9]|+[0-9][0-9]) _aci=${_aci#+} ;;
        *) _aci=${2:-0} ;;
    esac
    [ "$_aci" -lt -25 ] && _aci=-25
    [ "$_aci" -gt 25 ] && _aci=25
    eval "$3=\$_aci"
}

ah_clamp_vent_into() {
    _acv=${1:-22}
    case "$_acv" in
        -[0-9]|-[0-9][0-9]|[0-9]|[0-9][0-9]|[0-9][0-9][0-9]) ;;
        +[0-9]|+[0-9][0-9]|+[0-9][0-9][0-9]) _acv=${_acv#+} ;;
        *) _acv=${2:-22} ;;
    esac
    [ "$_acv" -lt 10 ] && _acv=10
    [ "$_acv" -gt 40 ] && _acv=40
    eval "$3=\$_acv"
}

fast_build_autoheat_json() {
    _ah_drv="off"; _ah_wheel="off"; _ah_pas="off"; _ah_rl="off"; _ah_rr="off"; _ah_do="off"; _ah_vi="off"
    _ah_dt1=10; _ah_dt2=5; _ah_dt3=0
    _ah_pt1=10; _ah_pt2=5; _ah_pt3=0
    _ah_lt1=10; _ah_lt2=5; _ah_lt3=0
    _ah_rt1=10; _ah_rt2=5; _ah_rt3=0
    _ah_tw=10
    _ah_vt1=22; _ah_vt2=26; _ah_vt3=30
    _hd1=0; _hd2=0; _hd3=0
    _hp1=0; _hp2=0; _hp3=0
    _hl1=0; _hl2=0; _hl3=0
    _hr1=0; _hr2=0; _hr3=0
    if [ -r "$BASE/autoheat.conf" ]; then
        while IFS='=' read -r _ak _av || [ -n "${_ak:-}" ]; do
            strip_ws_var _ak
            strip_ws_var _av
            case "$_ak" in
                ''|'#'*) ;;
                drv)
                    lower_ascii_into "$_av" _avl
                    case "$_avl" in auto|on|1) _ah_drv="auto" ;; *) _ah_drv="off" ;; esac ;;
                wheel)
                    lower_ascii_into "$_av" _avl
                    case "$_avl" in auto|on|1) _ah_wheel="auto" ;; *) _ah_wheel="off" ;; esac ;;
                pas)
                    lower_ascii_into "$_av" _avl
                    case "$_avl" in door|occ) _ah_pas="door" ;; always|auto|1) _ah_pas="always" ;; *) _ah_pas="off" ;; esac ;;
                rl)
                    lower_ascii_into "$_av" _avl
                    case "$_avl" in door|occ) _ah_rl="door" ;; always|auto|1) _ah_rl="always" ;; *) _ah_rl="off" ;; esac ;;
                rr)
                    lower_ascii_into "$_av" _avl
                    case "$_avl" in door|occ) _ah_rr="door" ;; always|auto|1) _ah_rr="always" ;; *) _ah_rr="off" ;; esac ;;
                driver_only)
                    lower_ascii_into "$_av" _avl
                    case "$_avl" in solo|auto|door|on|1) _ah_do="solo" ;; *) _ah_do="off" ;; esac ;;
                vent_ign)
                    lower_ascii_into "$_av" _avl
                    case "$_avl" in
                        driver|drv)    _ah_vi="driver" ;;
                        door|auto|occ) _ah_vi="door" ;;
                        always|on|1)   _ah_vi="always" ;;
                        *)             _ah_vi="off" ;;
                    esac ;;
                t_lvl1)
                    ah_clamp_into "$_av" 10 _tv
                    [ "$_hd1" = 0 ] && _ah_dt1=$_tv
                    [ "$_hp1" = 0 ] && _ah_pt1=$_tv
                    [ "$_hl1" = 0 ] && _ah_lt1=$_tv
                    [ "$_hr1" = 0 ] && _ah_rt1=$_tv ;;
                t_lvl2)
                    ah_clamp_into "$_av" 5 _tv
                    [ "$_hd2" = 0 ] && _ah_dt2=$_tv
                    [ "$_hp2" = 0 ] && _ah_pt2=$_tv
                    [ "$_hl2" = 0 ] && _ah_lt2=$_tv
                    [ "$_hr2" = 0 ] && _ah_rt2=$_tv ;;
                t_lvl3)
                    ah_clamp_into "$_av" 0 _tv
                    [ "$_hd3" = 0 ] && _ah_dt3=$_tv
                    [ "$_hp3" = 0 ] && _ah_pt3=$_tv
                    [ "$_hl3" = 0 ] && _ah_lt3=$_tv
                    [ "$_hr3" = 0 ] && _ah_rt3=$_tv ;;
                drv_t1) ah_clamp_into "$_av" 10 _ah_dt1; _hd1=1 ;;
                drv_t2) ah_clamp_into "$_av" 5  _ah_dt2; _hd2=1 ;;
                drv_t3) ah_clamp_into "$_av" 0  _ah_dt3; _hd3=1 ;;
                pas_t1) ah_clamp_into "$_av" 10 _ah_pt1; _hp1=1 ;;
                pas_t2) ah_clamp_into "$_av" 5  _ah_pt2; _hp2=1 ;;
                pas_t3) ah_clamp_into "$_av" 0  _ah_pt3; _hp3=1 ;;
                rl_t1)  ah_clamp_into "$_av" 10 _ah_lt1; _hl1=1 ;;
                rl_t2)  ah_clamp_into "$_av" 5  _ah_lt2; _hl2=1 ;;
                rl_t3)  ah_clamp_into "$_av" 0  _ah_lt3; _hl3=1 ;;
                rr_t1)  ah_clamp_into "$_av" 10 _ah_rt1; _hr1=1 ;;
                rr_t2)  ah_clamp_into "$_av" 5  _ah_rt2; _hr2=1 ;;
                rr_t3)  ah_clamp_into "$_av" 0  _ah_rt3; _hr3=1 ;;
                t_wheel) ah_clamp_into "$_av" 10 _ah_tw ;;
                vent_t1) ah_clamp_vent_into "$_av" 22 _ah_vt1 ;;
                vent_t2) ah_clamp_vent_into "$_av" 26 _ah_vt2 ;;
                vent_t3) ah_clamp_vent_into "$_av" 30 _ah_vt3 ;;
            esac
        done < "$BASE/autoheat.conf"
    fi
    [ "$_ah_dt2" -gt "$_ah_dt1" ] && _ah_dt2=$_ah_dt1
    [ "$_ah_dt3" -gt "$_ah_dt2" ] && _ah_dt3=$_ah_dt2
    [ "$_ah_pt2" -gt "$_ah_pt1" ] && _ah_pt2=$_ah_pt1
    [ "$_ah_pt3" -gt "$_ah_pt2" ] && _ah_pt3=$_ah_pt2
    [ "$_ah_lt2" -gt "$_ah_lt1" ] && _ah_lt2=$_ah_lt1
    [ "$_ah_lt3" -gt "$_ah_lt2" ] && _ah_lt3=$_ah_lt2
    [ "$_ah_rt2" -gt "$_ah_rt1" ] && _ah_rt2=$_ah_rt1
    [ "$_ah_rt3" -gt "$_ah_rt2" ] && _ah_rt3=$_ah_rt2

    _ah_fmax=$_ah_dt1
    [ "$_ah_pt1" -gt "$_ah_fmax" ] && _ah_fmax=$_ah_pt1
    _ah_vmin=$((_ah_fmax + 2))
    [ "$_ah_vmin" -lt 10 ] && _ah_vmin=10
    [ "$_ah_vmin" -gt 40 ] && _ah_vmin=40
    [ "$_ah_vt1" -lt "$_ah_vmin" ] && _ah_vt1=$_ah_vmin
    [ "$_ah_vt1" -gt 40 ] && _ah_vt1=40
    [ "$_ah_vt2" -lt "$_ah_vt1" ] && _ah_vt2=$_ah_vt1
    [ "$_ah_vt2" -gt 40 ] && _ah_vt2=40
    [ "$_ah_vt3" -lt "$_ah_vt2" ] && _ah_vt3=$_ah_vt2
    [ "$_ah_vt3" -gt 40 ] && _ah_vt3=40

    _ah_en=false
    if [ "$_ah_drv" != "off" ] || [ "$_ah_wheel" != "off" ] || \
       [ "$_ah_pas" != "off" ] || [ "$_ah_rl" != "off" ] || [ "$_ah_rr" != "off" ] || \
       [ "$_ah_do" != "off" ] || [ "$_ah_vi" != "off" ]; then
        _ah_en=true
    fi
    _ah_w=false
    autoheat_pid_running "$RUN_IQ/autoheat.pgid" && _ah_w=true
    _ah_le="none"
    if [ -r "$RUN_IQ/autoheat.last" ]; then
        read_first_line "$RUN_IQ/autoheat.last" _ah_le_raw
        [ -n "$_ah_le_raw" ] && _ah_le="$_ah_le_raw"
    elif [ -r "$LOG_DIR/autoheat.last" ]; then
        read_first_line "$LOG_DIR/autoheat.last" _ah_le_raw
        [ -n "$_ah_le_raw" ] && _ah_le="$_ah_le_raw"
    fi
    jesc_var _ah_le
    AH_JSON=$(printf '{"enabled":%s,"watcher":%s,"drv":"%s","wheel":"%s","pas":"%s","rl":"%s","rr":"%s","driver_only":"%s","t_lvl1":%d,"t_lvl2":%d,"t_lvl3":%d,"drv_t1":%d,"drv_t2":%d,"drv_t3":%d,"pas_t1":%d,"pas_t2":%d,"pas_t3":%d,"rl_t1":%d,"rl_t2":%d,"rl_t3":%d,"rr_t1":%d,"rr_t2":%d,"rr_t3":%d,"t_wheel":%d,"vent_ign":"%s","vent_t1":%d,"vent_t2":%d,"vent_t3":%d,"last_event":"%s"}' \
        "$_ah_en" "$_ah_w" "$_ah_drv" "$_ah_wheel" "$_ah_pas" "$_ah_rl" "$_ah_rr" "$_ah_do" \
        "$_ah_dt1" "$_ah_dt2" "$_ah_dt3" \
        "$_ah_dt1" "$_ah_dt2" "$_ah_dt3" \
        "$_ah_pt1" "$_ah_pt2" "$_ah_pt3" \
        "$_ah_lt1" "$_ah_lt2" "$_ah_lt3" \
        "$_ah_rt1" "$_ah_rt2" "$_ah_rt3" \
        "$_ah_tw" "$_ah_vi" "$_ah_vt1" "$_ah_vt2" "$_ah_vt3" "$_ah_le")
}

fast_ota_last_check_into() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        eval "$1='2026-12-20 08:15:00'"
        return
    fi
    _dml="/log_data/AppUpgrade/fota/DMClient.log"
    if [ ! -r "$_dml" ]; then
        eval "$1='none'"
        return
    fi
    _ocache="$RUN_IQ/ota.last_cache"
    _dstat=$(stat -c '%s:%Y' "$_dml" 2>/dev/null || echo "")
    if [ -n "$_dstat" ] && [ -r "$_ocache" ]; then
        read_first_line "$_ocache" _oc_line
        case "$_oc_line" in
            "$_dstat "*)
                _oc_val=${_oc_line#"$_dstat "}
                eval "$1=\$_oc_val"
                return
                ;;
        esac
    fi
    _ot=$(grep -a 'Start Device Init' "$_dml" 2>/dev/null | tail -n 1 | \
        sed -n 's/^\[\([0-9][0-9]\)-\([0-9][0-9]\)-\([0-9][0-9]\) \([0-9:]*\):[0-9]*\].*/20\3-\2-\1 \4/p')
    _ot=${_ot:-none}
    [ -n "$_dstat" ] && printf '%s %s\n' "$_dstat" "$_ot" > "$_ocache" 2>/dev/null || true
    eval "$1=\$_ot"
}

fast_bootlogo_usb_into() {
    eval "$1=''"
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        _h_bl=$(helper_path ioniq-bootlogo.sh)
        if [ -x "$_h_bl" ]; then
            _bu=$(/bin/sh "$_h_bl" usb_find 2>/dev/null || echo "")
            eval "$1=\$_bu"
        fi
        return
    fi
    [ "${PROC_MOUNTS_LOADED:-0}" = "1" ] || load_proc_mounts
    case "$PROC_MOUNTS" in
        *" /media/usb"*|*" /run/media"*|*" /mnt/usb"*) ;;
        *) rm -f "$RUN_IQ/bootlogo.usb_cache" 2>/dev/null; return ;;    # vfat has no time for its top folder: look again
    esac
    _ucache="$RUN_IQ/bootlogo.usb_cache"
    _ukey=""
    for _um in $PROC_MOUNTS; do
        case "$_um" in
            /media/usb*|/run/media*|/mnt/usb*)
                _umt=$(stat -c '%Y' "$_um" 2>/dev/null || echo 0)
                _ukey="${_ukey}${_um}:${_umt};"
                ;;
        esac
    done
    if [ -n "$_ukey" ] && [ -r "$_ucache" ]; then
        read_first_line "$_ucache" _uc_line
        case "$_uc_line" in
            "$_ukey "*)
                _uc_val=${_uc_line#"$_ukey "}
                [ "$_uc_val" = "-" ] && _uc_val=""
                eval "$1=\$_uc_val"
                return
                ;;
        esac
    fi
    _h_bl=$(helper_path ioniq-bootlogo.sh)
    _bu=""
    [ -x "$_h_bl" ] && _bu=$(/bin/sh "$_h_bl" usb_find 2>/dev/null || echo "")
    [ -n "$_ukey" ] && printf '%s %s\n' "$_ukey" "${_bu:--}" > "$_ucache" 2>/dev/null || true
    eval "$1=\$_bu"
}

read_precond_min_soc() {
    _ps=""
    for _pf in "$BASE/auto_precond_min_soc" "$OM_DIR/aa-precond-min-soc"; do
        if [ -r "$_pf" ]; then
            read_token "$_pf" _ps
            case "$_ps" in
                ''|*[!0-9]*|0*) _ps="" ;;
                *) [ "$_ps" -ge 10 ] && [ "$_ps" -le 50 ] && { echo "$_ps"; return; } || _ps="" ;;
            esac
        fi
    done
    echo 20
}

read_precond_max_min() {
    if [ -r "$BASE/precond_max_min" ]; then
        read_token "$BASE/precond_max_min" _pmm
        case "$_pmm" in
            30|45|60) echo "$_pmm"; return ;;
        esac
    fi
    echo 30
}

build_tier12_status_json() {
    [ "${PROC_MOUNTS_LOADED:-0}" = "1" ] || load_proc_mounts
    fast_read_settings_and_vehicle

    pc_run=false; pc_el=0; pc_auto=false; pc_min_soc=$(read_precond_min_soc)
    pc_max_min=$(read_precond_max_min); pc_max_s=$((pc_max_min * 60))
    if [ "$VEHICLE_EV" = "true" ]; then
        if [ -f "$OM_DIR/aa-precond" ]; then
            pc_auto=true
        elif [ -r "$BASE/auto_precond" ]; then
            read_token "$BASE/auto_precond" _pca
            [ "$_pca" = "1" ] && pc_auto=true
        fi
    fi
    if pidfile_running "$RUN_IQ/precond.pid" "ioniq-precond"; then
        pc_run=true
        if [ -r "$RUN_IQ/precond.max_s" ]; then
            read_token "$RUN_IQ/precond.max_s" _pms
            case "$_pms" in 1800|2700|3600) pc_max_s="$_pms" ;; esac
        fi
        read_token "$RUN_IQ/precond.ts" _pc_t0
        case "$_pc_t0" in
            ''|*[!0-9]*) pc_el=0 ;;
            *)
                _pc_now=$(date +%s 2>/dev/null || echo 0)
                pc_el=$((_pc_now - _pc_t0))
                [ "$pc_el" -lt 0 ] && pc_el=0
                [ "$pc_el" -gt "$pc_max_s" ] && pc_el=$pc_max_s
                ;;
        esac
    fi

    ota_en=false; [ -f "$BASE/ota_block" ] && ota_en=true
    ota_w=false; pidfile_running "$RUN_IQ/ota.pgid" "ioniq-ota" && ota_w=true
    ota_cl="unknown"
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        [ "$ota_en" = "true" ] && ota_cl="offline" || ota_cl="online"
    elif [ -r /update/offline_status ]; then
        read_first_line /update/offline_status _ota_st
        case "$_ota_st" in
            *1*) ota_cl="offline" ;;
            *0*) ota_cl="online" ;;
        esac
    fi
    fast_ota_last_check_into ota_last

    sk_mode="off"
    if [ -r "$BASE/starkey_mode" ]; then
        read_token "$BASE/starkey_mode" _skm
        [ "$_skm" = "precond" ] && [ "$VEHICLE_EV" != "true" ] && _skm="off"
        case "$_skm" in control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script) sk_mode="$_skm" ;; esac
    fi
    sk_wheel="off"
    if [ -r "$BASE/wheelkey_mode" ]; then
        read_token "$BASE/wheelkey_mode" _skw
        [ "$_skw" = "precond" ] && [ "$VEHICLE_EV" != "true" ] && _skw="off"
        case "$_skw" in control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script) sk_wheel="$_skw" ;; esac
    fi
    sk_map="off"
    if [ -r "$BASE/mapkey_mode" ]; then
        read_token "$BASE/mapkey_mode" _skmp
        [ "$_skmp" = "precond" ] && [ "$VEHICLE_EV" != "true" ] && _skmp="off"
        case "$_skmp" in control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script) sk_map="$_skmp" ;; esac
    fi
    sk_nav="off"
    if [ -r "$BASE/navkey_mode" ]; then
        read_token "$BASE/navkey_mode" _sknv
        [ "$_sknv" = "precond" ] && [ "$VEHICLE_EV" != "true" ] && _sknv="off"
        case "$_sknv" in control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script) sk_nav="$_sknv" ;; esac
    fi
    sk_media="off"
    if [ -r "$BASE/mediakey_mode" ]; then
        read_token "$BASE/mediakey_mode" _skmd
        [ "$_skmd" = "precond" ] && [ "$VEHICLE_EV" != "true" ] && _skmd="off"
        case "$_skmd" in control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script) sk_media="$_skmd" ;; esac
    fi
    sk_modekey="off"
    if [ -r "$BASE/modekey_mode" ]; then
        read_token "$BASE/modekey_mode" _skmk
        [ "$_skmk" = "precond" ] && [ "$VEHICLE_EV" != "true" ] && _skmk="off"
        case "$_skmk" in control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script) sk_modekey="$_skmk" ;; esac
    fi
    sk_tg=false; [ -f "$BASE/star_toggle" ] && sk_tg=true
    sk_w=false; pidfile_running "$RUN_IQ/starkey.pgid" "ioniq-starkey" && sk_w=true
    sk_swap=false; if [ -f "$BASE/swrc_swap" ] || [ -f "$ADDIO_SWRC_SWAP" ]; then sk_swap=true; fi
    dual_nav=false; if [ -f "$BASE/dual_nav" ] || [ -f "$ADDIO_DUAL_NAV" ]; then dual_nav=true; fi
    tbt_onboard=false; if [ -f "$BASE/tbt_onboard" ] || [ -f "$ADDIO_TBT_ONBOARD" ]; then tbt_onboard=true; fi
    mute_pause=false; [ -f "$(mute_pause_file)" ] && mute_pause=true
    multitouch=false; [ -f "$(multitouch_file)" ] && multitouch=true
    aa_dpi=$(read_aa_dpi)
    hudshim_active=false
    _mm_pids=$(pidof micommanager_userspace 2>/dev/null || true)
    _mmp=${_mm_pids%% *}
    if [ -n "$_mmp" ] && grep -qE 'libdlt\.real\.so|libhudshim\.so' "/proc/$_mmp/maps" 2>/dev/null; then
        hudshim_active=true
    fi

    sli_mode="off"
    if [ -r "$BASE/sli_mode" ]; then
        read_token "$BASE/sli_mode" _slim
        case "$_slim" in
            oem) sli_mode="oem" ;;
            mute2s) sli_mode="mute2s" ;;
            can|can4ae) sli_mode="can4ae" ;;
        esac
    fi
    sli_w=false; pidfile_running "$RUN_IQ/sli.pgid" "ioniq-sli" && sli_w=true
    sli_last="none"
    if [ -r "$RUN_IQ/sli.last" ]; then
        read_first_line "$RUN_IQ/sli.last" _slil
        [ -n "$_slil" ] && sli_last="$_slil"
    fi
    faw_en=false
    [ -f "$BASE/faw_off" ] && faw_en=true
    faw_last="none"
    if [ -r "$RUN_IQ/faw.last" ]; then
        read_first_line "$RUN_IQ/faw.last" _fawl
        [ -n "$_fawl" ] && faw_last="$_fawl"
    fi
    lka_mode="off"
    if [ -r "$BASE/lka_mode" ]; then
        read_token "$BASE/lka_mode" _lkam
        case "$_lkam" in
            warn|disable) lka_mode="$_lkam" ;;
        esac
    fi
    lka_last="none"
    if [ -r "$RUN_IQ/lka.last" ]; then
        read_first_line "$RUN_IQ/lka.last" _lkal
        [ -n "$_lkal" ] && lka_last="$_lkal"
    fi

    hud_mode="off"
    if [ -r "$BASE/hud_mode" ]; then
        read_token "$BASE/hud_mode" _hm_v
        case "$_hm_v" in
            cluster|daynight) hud_mode="$_hm_v" ;;
        esac
    fi
    hud_offset=0
    if [ -r "$BASE/hud_offset" ]; then
        read_token "$BASE/hud_offset" _ho_v
        case "$_ho_v" in
            -5|-4|-3|-2|-1|0|1|2|3|4|5) hud_offset="$_ho_v" ;;
        esac
    fi
    hud_day=16
    if [ -r "$BASE/hud_day" ]; then
        read_token "$BASE/hud_day" _hd_v
        case "$_hd_v" in ''|*[!0-9]*) ;; *)
            [ "$_hd_v" -ge 1 ] && [ "$_hd_v" -le 20 ] && hud_day="$_hd_v"
        ;; esac
    fi
    hud_night=6
    if [ -r "$BASE/hud_night" ]; then
        read_token "$BASE/hud_night" _hn_v
        case "$_hn_v" in ''|*[!0-9]*) ;; *)
            [ "$_hn_v" -ge 1 ] && [ "$_hn_v" -le 20 ] && hud_night="$_hn_v"
        ;; esac
    fi
    hud_last="none"
    if [ -r "$RUN_IQ/hud.last" ]; then
        read_first_line "$RUN_IQ/hud.last" _hudl
        [ -n "$_hudl" ] && hud_last="$_hudl"
    fi

    fast_build_autoheat_json

    rc_seats="off"; rc_vent="off"; rc_vonly="off"; rc_vfan=4; rc_recirc="stock"
    rc_minm=15; rc_maxm=15; rc_ext="0"; rc_log=false
    if [ -r "$BASE/rclimate_seats" ]; then
        read_token "$BASE/rclimate_seats" _rcs
        lower_ascii_into "$_rcs" _rcs
        case "$_rcs" in auto|6|7|8) rc_seats="$_rcs" ;; esac
    fi
    if [ -r "$BASE/rclimate_extend" ]; then
        read_token "$BASE/rclimate_extend" _rce
        case "$_rce" in
            [1-9]|[1-9][0-9])
                rc_ext="$_rce"
                rc_minm=$(( (_rce + 1) * 15 ))
                [ "$rc_minm" -gt 1440 ] && rc_minm=1440
                rc_maxm=$rc_minm
                ;;
        esac
    fi
    [ -f "$BASE/rclimate_log" ] && rc_log=true
    if [ -r "$BASE/rclimate.conf" ]; then
        while IFS='=' read -r _rk _rv || [ -n "${_rk:-}" ]; do
            strip_ws_var _rk
            strip_ws_var _rv
            lower_ascii_into "$_rv" _rvl
            case "$_rk" in
                ''|'#'*) ;;
                seats_heat|seats) case "$_rvl" in auto|6|7|8) rc_seats="$_rvl" ;; *) rc_seats="off" ;; esac ;;
                seats_vent)       case "$_rvl" in auto|3|4|5) rc_vent="$_rvl" ;; *) rc_vent="off" ;; esac ;;
                vent_only)        case "$_rvl" in smart|always) rc_vonly="$_rvl" ;; *) rc_vonly="off" ;; esac ;;
                vent_fan)         case "$_rv" in [1-8]) rc_vfan="$_rv" ;; esac ;;
                recirc)           case "$_rvl" in fresh|recirc) rc_recirc="$_rvl" ;; *) rc_recirc="stock" ;; esac ;;
                min_min)          case "$_rv" in [0-9]|[0-9][0-9]|[0-9][0-9][0-9]|[0-9][0-9][0-9][0-9]) rc_minm="$_rv" ;; esac ;;
                max_min)          case "$_rv" in [0-9]|[0-9][0-9]|[0-9][0-9][0-9]|[0-9][0-9][0-9][0-9]) rc_maxm="$_rv" ;; esac ;;
                log)              case "$_rvl" in on|1|true) rc_log=true ;; *) rc_log=false ;; esac ;;
            esac
        done < "$BASE/rclimate.conf"
        [ "$rc_minm" -lt 5 ] && rc_minm=5; [ "$rc_minm" -gt 1440 ] && rc_minm=1440
        [ "$rc_maxm" -lt 5 ] && rc_maxm=5; [ "$rc_maxm" -gt 1440 ] && rc_maxm=1440
        [ "$rc_maxm" -lt "$rc_minm" ] && rc_maxm=$rc_minm
        if [ "$rc_maxm" -gt 15 ]; then rc_ext="$(( (rc_maxm - 1) / 15 ))"
        else rc_ext="0"; fi
    fi
    rc_w=false; pidfile_running "$RUN_IQ/rclimate.pgid" "ioniq-rclimate" && rc_w=true

    sb_en=false; statusbar_enabled && sb_en=true
    sb_bd=false; statusbar_is_bound && sb_bd=true

    ep_en=false; evpanel_enabled && ep_en=true
    evpanel_slot_into ep_sl
    evpanel_hero_into ep_hd
    ep_bd=false; evpanel_is_bound_for "$ep_sl" && ep_bd=true
    if [ "${IONIQAPP_MOCK:-0}" = "1" ] && [ "$ep_en" = "true" ]; then
        ep_bd=true
    fi

    fp_sl=off; fp_bd=false; fp_run=false; fp_svc=null
    if [ "$VEHICLE_EV" != "true" ]; then
        fuelpanel_slot_into fp_sl
        if [ "$fp_sl" != "off" ]; then
            if [ "${IONIQAPP_MOCK:-0}" = "1" ] || evpanel_is_bound_for "$fp_sl"; then fp_bd=true; fi
        fi
        pidfile_running "$RUN_IQ/carinfo.pid" "ioniq-carinfo" && fp_run=true
        service_left_into fp_svc
    fi

    dd_run=false; dd_fuel=false
    pidfile_running "$RUN_IQ/drivedata.pid" "ioniq-carinfo" && dd_run=true
    [ "$VEHICLE_EV:$VEHICLE_TYPE" = false:combustion ] && dd_fuel=true

    can_run=false; can_file=""; can_lines=0; can_size=0
    pidfile_running "$RUN_IQ/canlog.pid" "ioniq-canlog" && can_run=true
    if [ -r "$RUN_IQ/canlog.cur" ]; then
        read_first_line "$RUN_IQ/canlog.cur" _can_c
        if [ -n "$_can_c" ] && [ -f "$_can_c" ]; then
            can_file="can/${_can_c##*/}"
            file_bytes_into "$_can_c" can_size
            if [ -r "$RUN_IQ/canlog.lines" ]; then
                read_token "$RUN_IQ/canlog.lines" can_lines
            else
                can_lines=$(wc -l < "$_can_c" 2>/dev/null | tr -d ' ' || echo 0)
            fi
            case "$can_lines" in ''|*[!0-9]*) can_lines=0 ;; esac
        fi
    fi

    radio_rec=false; radio_file=""; radio_size=0
    pidfile_running "$RUN_IQ/radiolog.pid" "ioniq-radiolog" && radio_rec=true
    if [ -r "$RUN_IQ/radiolog.cur" ]; then
        read_first_line "$RUN_IQ/radiolog.cur" _rad_c
        if [ -n "$_rad_c" ] && [ -f "$_rad_c" ]; then
            radio_file="can/${_rad_c##*/}"
            file_bytes_into "$_rad_c" radio_size
        fi
    fi

    bl_preset="stock"
    if [ -r "$BASE/boot_logo" ]; then
        read_token "$BASE/boot_logo" _blv
        case "$_blv" in
            stock|hyundaiENew) bl_preset="stock" ;;
            hyundaiN|hyundaiE|hyundaiNew|genesis|genesisN|kiaN|kiaE|usb) bl_preset="$_blv" ;;
        esac
    fi
    bl_mnt=false
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        [ "$bl_preset" != "stock" ] && bl_mnt=true
    else
        mounts_has_target "/app/bin/hyundaiENew.mp4" && bl_mnt=true
    fi
    file_bytes_into "$BASE/custom_boot.mp4" bl_cache
    fast_bootlogo_usb_into bl_usb

    fb_en=false; fastboot_enabled && fb_en=true
    fb_act=false
    if [ -f /run/om_navlate.held ] || mounts_has_target "/navi/Bin/AppNavi.sign"; then
        fb_act=true
    fi
    ap_en=false; autoproj_enabled && ap_en=true
    ap_w=false; pidfile_running "$RUN_IQ/autoproj.pgid" "ioniq-autoproj" && ap_w=true

    jesc_var ota_cl
    jesc_var ota_last
    jesc_var sk_mode
    jesc_var sk_wheel
    jesc_var sk_map
    jesc_var sk_nav
    jesc_var sk_media
    jesc_var sk_modekey
    jesc_var sli_mode
    jesc_var sli_last
    jesc_var faw_last
    jesc_var lka_mode
    jesc_var lka_last
    jesc_var hud_mode
    jesc_var hud_last
    jesc_var rc_seats
    jesc_var rc_vent
    jesc_var rc_vonly
    jesc_var rc_recirc
    jesc_var rc_ext
    jesc_var ep_sl
    jesc_var can_file
    jesc_var radio_file
    jesc_var bl_preset
    jesc_var bl_usb

    T12_JSON=$(printf '"vehicle":{"setting":"%s","type":"%s","ev":%s,"pitch":"%s"},"precond":{"running":%s,"auto":%s,"min_soc":%d,"max_min":%d,"elapsed_s":%d,"max_s":%d},"fastboot":{"enabled":%s,"active":%s},"autoproj":{"enabled":%s,"watcher":%s},"ota":{"enabled":%s,"watcher":%s,"client_state":"%s","last_check":"%s"},"hudshim_active":%s,"swrc_swap":%s,"dual_nav":%s,"tbt_onboard":%s,"mute_pause":%s,"multitouch":%s,"aa_dpi":%d,"starkey":{"mode":"%s","wheel_mode":"%s","map_mode":"%s","nav_mode":"%s","media_mode":"%s","mode_mode":"%s","watcher":%s,"toggle":%s},"sli":{"mode":"%s","watcher":%s,"last_event":"%s"},"faw":{"enabled":%s,"last_event":"%s"},"lka":{"mode":"%s","last_event":"%s"},"hud":{"mode":"%s","offset":%d,"day":%d,"night":%d,"last_event":"%s"},"autoheat":%s,"rclimate":{"seats":"%s","seats_heat":"%s","seats_vent":"%s","vent_only":"%s","vent_fan":%d,"recirc":"%s","min_min":%d,"max_min":%d,"extend":"%s","log_enabled":%s,"watcher":%s},"statusbar":{"enabled":%s,"bound":%s},"evpanel":{"enabled":%s,"bound":%s,"slot":"%s","hero":%d},"fuelpanel":{"slot":"%s","bound":%s,"running":%s,"service_km":"%s","svc":%s,"drives":"%s"},"drivedata":{"on":%s,"running":%s,"fuel":%s,"price":"%s"},"canlog":{"running":%s,"file":"%s","lines":%d,"size_bytes":%d},"radiolog":{"running":%s,"file":"%s","size_bytes":%d},"bootlogo":{"preset":"%s","mounted":%s,"cached_bytes":%d,"usb_mp4":"%s"}' \
        "$VEHICLE_SETTING" "$VEHICLE_TYPE" "$VEHICLE_EV" "$VEH_PITCH" \
        "$pc_run" "$pc_auto" "$pc_min_soc" "$pc_max_min" "$pc_el" "$pc_max_s" \
        "$fb_en" "$fb_act" \
        "$ap_en" "$ap_w" \
        "$ota_en" "$ota_w" "$ota_cl" "$ota_last" \
        "$hudshim_active" "$sk_swap" "$dual_nav" "$tbt_onboard" "$mute_pause" "$multitouch" "$aa_dpi" \
        "$sk_mode" "$sk_wheel" "$sk_map" "$sk_nav" "$sk_media" "$sk_modekey" "$sk_w" "$sk_tg" \
        "$sli_mode" "$sli_w" "$sli_last" \
        "$faw_en" "$faw_last" \
        "$lka_mode" "$lka_last" \
        "$hud_mode" "$hud_offset" "$hud_day" "$hud_night" "$hud_last" \
        "$AH_JSON" \
        "$rc_seats" "$rc_seats" "$rc_vent" "$rc_vonly" "$rc_vfan" "$rc_recirc" "$rc_minm" "$rc_maxm" "$rc_ext" "$rc_log" "$rc_w" \
        "$sb_en" "$sb_bd" \
        "$ep_en" "$ep_bd" "$ep_sl" "$ep_hd" \
        "$fp_sl" "$fp_bd" "$fp_run" "$CUR_SERVICE_KM" "$fp_svc" "$CUR_DRIVE_LOG" \
        "$CUR_DRIVE_DATA" "$dd_run" "$dd_fuel" "$CUR_FUEL_PRICE" \
        "$can_run" "$can_file" "$can_lines" "$can_size" "$radio_rec" "$radio_file" "$radio_size" \
        "$bl_preset" "$bl_mnt" "$bl_cache" "$bl_usb")
}

emit_tier12_status_json() {
    build_tier12_status_json
    printf '%s' "$T12_JSON"
}

run_bg() {
    if command -v setsid >/dev/null 2>&1; then
        setsid "$@" </dev/null >/dev/null 2>&1 &
    else
        nohup "$@" </dev/null >/dev/null 2>&1 &
    fi
}

# From the Home screen (ui/IoniqOpening.qml), GET /api/carplay/wait: extra=8 or 9 is a tap on Android Auto or
# CarPlay that still shows Home after 1.5 s, extra=100 asks for the words of that page, 101 = CarPlay broke off
# while it was in front, 102 = the driver closed the page.
cmd_carplay_wait() {
    case "${IQ_EXTRA:-}" in
        100)
            printf '{"ok":true,"texts":{"phone":"%s","phone_ok":"%s","link":"%s","link_ok":"%s","picture":"%s","no_answer":"%s","lost":"%s","no_phone":"%s","slow":"%s","close":"%s"}}\n' \
                "$(jesc "$(msg opening_phone)")" \
                "$(jesc "$(msg opening_phone_ok)")" \
                "$(jesc "$(msg opening_link)")" \
                "$(jesc "$(msg opening_link_ok)")" \
                "$(jesc "$(msg opening_picture)")" \
                "$(jesc "$(msg opening_no_answer)")" \
                "$(jesc "$(msg opening_lost)")" \
                "$(jesc "$(msg opening_no_phone)")" \
                "$(jesc "$(msg opening_slow)")" \
                "$(jesc "$(msg opening_close)")"
            return
            ;;
        8) _wa=111 ;;
        9) _wa=110 ;;
        101)
            log "carplay_wait: CarPlay broke off, opening it again when the phone is back"
            rm -f "$RUNDIR/autoproj.cancel" 2>/dev/null
            [ "${IONIQAPP_MOCK:-0}" = "1" ] || run_bg /bin/sh "$(helper_path ioniq-autoproj.sh)" open_when_ready 110 lost
            printf '{"ok":true}\n'
            return
            ;;
        102)
            /bin/sh "$(helper_path ioniq-autoproj.sh)" open_cancel >/dev/null 2>&1 || true
            printf '{"ok":true}\n'
            return
            ;;
        *) printf '{"ok":true}\n'; return ;;
    esac
    log "home tap: item $IQ_EXTRA, still on Home after 1.5 s"
    # Kept over a restart. addioCable's bug report puts these lines in order with the car's own requests.
    _wt="$BASE/logs/carplay-taps.log"
    mkdir -p "$BASE/logs" 2>/dev/null
    date "+(%Y-%m-%d)%H:%M:%S tap $IQ_EXTRA" >> "$_wt" 2>/dev/null
    if [ "$(wc -l < "$_wt" 2>/dev/null || echo 0)" -gt 400 ]; then
        tail -n 200 "$_wt" > "$_wt.tmp" 2>/dev/null && mv -f "$_wt.tmp" "$_wt" 2>/dev/null
    fi
    chsmack -a '_' "$_wt" 2>/dev/null || true
    rm -f "$RUNDIR/autoproj.cancel" 2>/dev/null
    # The tap is not lost: opened once as soon as it can be, unless the driver goes to another screen
    [ "${IONIQAPP_MOCK:-0}" = "1" ] || run_bg /bin/sh "$(helper_path ioniq-autoproj.sh)" open_when_ready "$_wa"
    printf '{"ok":true}\n'
}

# The addioCable boot script has started and is not done yet. Until iap2bt listens nobody can be asked to dial.
bridge_starting() {
    [ -r "$IAP2_RUN/bootrun.pid" ] || return 1
    read_token "$IAP2_RUN/bootrun.pid" _bsp
    [ -n "$_bsp" ] && kill -0 "$_bsp" 2>/dev/null
}

cmd_carplay_front() {
    _pop=$(helper_path ioniq-popup.sh)
    if [ -f /tmp/session_appmgr.env ]; then
        . /tmp/session_appmgr.env 2>/dev/null || true
    fi
    if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -f /tmp/session_appmgr ]; then
        DBUS_SESSION_BUS_ADDRESS=$(cat /tmp/session_appmgr 2>/dev/null || echo "")
    fi
    export DBUS_SESSION_BUS_ADDRESS

    if [ "${IONIQAPP_MOCK:-0}" = "1" ] || ! command -v dbus-send >/dev/null 2>&1 || [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
        if [ -x "$_pop" ]; then
            run_bg /bin/sh "$_pop" "Apple CarPlay" "$(msg carplay_no_iphone_popup)" 5000
        fi
        printf '{"ok":true,"connected":false,"message":"%s"}\n' "$(msg carplay_no_phone)"
        return
    fi

    _en=$(dbus-send --session --print-reply --reply-timeout=3000 \
        --dest=com.lge.hyundai.avn.appmanager /Information \
        com.lge.avn.appmanager.info.ask_carplay_play_enable_status 2>&1 | tail -n 1 | tr -s ' ')
    case "$_en" in
        *"int32 1"*)
            # Not over the reversing camera (12, 25): it opens once the camera has given the screen back
            case "$(dbus-send --session --print-reply --reply-timeout=1000 --dest=com.lge.hyundai.avn.appmanager /Information \
                com.lge.avn.appmanager.info.ask_drawing_application int32:1 2>/dev/null | tail -n 1)" in
                *"int32 12"|*"int32 25")
                    log "carplay_front: a camera is in front - CarPlay opens after it"
                    rm -f "$RUNDIR/autoproj.cancel" 2>/dev/null
                    run_bg /bin/sh "$(helper_path ioniq-autoproj.sh)" open_when_ready
                    printf '{"ok":true,"connected":true,"message":"%s"}\n' "$(msg carplay_switching)"
                    return
                    ;;
            esac
            # Reason 41 (0x29 = eUSER_INPUT_TOUCH_HOME_CARPLAY) matches AppHomeScreen's OEM
            # Home Screen Apple CarPlay icon (0x7ebb8d): enters CCarPlayCtrl::showWindowFG's
            # screen-only UI_BASE path (handleEventModes(0xd) + RequestUI("")) without invoking
            # MediaGate's handleEventModes(0xc) / HUAVMode switch to APP_DAB.
            dbus-send --session --print-reply --reply-timeout=3000 \
                --dest=com.lge.hyundai.avn.appmanager /transition \
                com.lge.avn.appmanager.screentransition.request \
                int32:304 int32:110 int32:41 int32:1 int32:0 >/dev/null 2>&1 || true
            log "carplay_front: requested app 110 (CarPlay, reason 41) foreground"
            printf '{"ok":true,"connected":true,"message":"%s"}\n' "$(msg carplay_switching)"
            return
            ;;
    esac

    _aa_en=$(dbus-send --session --print-reply --reply-timeout=3000 \
        --dest=com.lge.hyundai.avn.appmanager /Information \
        com.lge.avn.appmanager.info.ask_android_auto_play_enable_status 2>&1 | tail -n 1 | tr -s ' ')
    _aa_tcp=0
    grep -qiE '^[[:space:]]*[0-9]+:[[:space:]]+[0-9A-Fa-f]+:14A8[[:space:]]+[0-9A-Fa-f:]+[[:space:]]+01[[:space:]]' /proc/net/tcp /proc/net/tcp6 2>/dev/null && _aa_tcp=1
    case "$_aa_en" in
        *"int32 1"*) _aa_ok=1 ;;
        *) [ -f /run/iap2bt/aa.active ] && [ "$_aa_tcp" = "1" ] && _aa_ok=1 || _aa_ok=0 ;;
    esac
    # Guard against a zombie wireless :5288 socket right after the phone turned off Wi-Fi/BT:
    # transitioning to APP_ANDROIDAUTO (111) while the wireless client has already left wlan0
    # stalls ApplicationManager until transition rollback (~1-2 s screen freeze).
    if [ "$_aa_ok" = "1" ] && [ -f /run/iap2bt/aa.active ]; then
        if [ "$_aa_tcp" != "1" ]; then
            _aa_ok=0
        else
            _wl=$(first_wl)
            if [ -n "$_wl" ] && ap_is_actually_running; then
                # Broadcom bcmdhd does not implement cfg80211 station dump in SoftAP mode
                # (iw exits 0 with empty stdout); query wl assoclist first and fall back to iw
                # only when wl fails (cfg80211 USB Wi-Fi adapters).
                if command -v wl >/dev/null 2>&1 && _al=$(wl -i "$_wl" assoclist 2>/dev/null); then
                    printf '%s\n' "$_al" | grep -qi 'assoclist' || _aa_ok=0
                elif command -v iw >/dev/null 2>&1; then
                    iw dev "$_wl" station dump 2>/dev/null | grep -q '^Station ' || _aa_ok=0
                fi
            fi
        fi
    fi
    if [ "$_aa_ok" = "1" ]; then
        # APP_ANDROIDAUTO is appid 111 (0x6f) with AppHomeScreen's OEM Home Screen reason 42
        # (0x2a = eUSER_INPUT_TOUCH_HOME_ANDROIDAUTO, 0x7eb86a).
        dbus-send --session --print-reply --reply-timeout=3000 \
            --dest=com.lge.hyundai.avn.appmanager /transition \
            com.lge.avn.appmanager.screentransition.request \
            int32:304 int32:111 int32:42 int32:1 int32:0 >/dev/null 2>&1 || true
        log "carplay_front: requested app 111 (Android Auto, reason 42) foreground"
        printf '{"ok":true,"connected":true,"message":"%s"}\n' "$(msg androidauto_switching)"
    else
        _WGET=""
        if [ -x "$BASE/bin/busybox" ]; then _WGET="$BASE/bin/busybox wget"
        elif command -v wget >/dev/null 2>&1; then _WGET="wget"; fi
        _dial_res=""
        if [ -n "$_WGET" ]; then
            _dial_res=$($_WGET -qO- -T 2 "http://127.0.0.1:7099/connect" 2>/dev/null || echo "")
        fi
        # iap2bt dials by itself when it is up: keep this press, as a tap on the Home tile is kept
        [ -n "$_dial_res" ] || ! bridge_starting || _dial_res="CONNECTING (wireless is still starting)"
        case "$_dial_res" in
            CONNECTING*|BUSY*)      # BUSY: enough presses are waiting there already
                log "carplay_front: no active session - triggered wireless connect via iap2bt :7099 ($_dial_res)"
                rm -f "$RUNDIR/autoproj.cancel" 2>/dev/null
                run_bg /bin/sh "$(helper_path ioniq-autoproj.sh)" open_when_ready
                if [ -x "$_pop" ]; then
                    run_bg /bin/sh "$_pop" "$(msg projection_connecting_title)" "$(msg projection_connecting_open)" 3500
                fi
                printf '{"ok":true,"connected":false,"connecting":true,"message":"%s"}\n' "$(msg projection_connecting_open)"
                ;;
            *)
                log "carplay_front: no active CarPlay or Android Auto session (cp=$_en aa=$_aa_en dial=$_dial_res)"
                if [ -x "$_pop" ]; then
                    run_bg /bin/sh "$_pop" "$(msg projection_none_title)" "$(msg projection_none_body)" 2500
                fi
                printf '{"ok":true,"connected":false,"message":"%s"}\n' "$(msg projection_no_phone)"
                ;;
        esac
    fi
}

get_carplay_mode() {
    _m=""
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        [ -f "$BASE/mock_cp_mode" ] && _m=$(tr -d '\r\n ' < "$BASE/mock_cp_mode" 2>/dev/null)
    else
        if [ -f /rw_data/om/iap2/mode.conf ]; then
            _m=$(sed -n 's/^[[:space:]]*mode=//p' /rw_data/om/iap2/mode.conf 2>/dev/null | tr -d '\r\n ' | sed -n '1p')
        fi
        if [ -z "$_m" ] && [ -f "$IAP2_RUN/mode" ]; then
            _m=$(tr -d '\r\n ' < "$IAP2_RUN/mode" 2>/dev/null | sed -n '1p')
        fi
    fi
    case "$(printf '%s' "$_m" | tr 'A-Z' 'a-z')" in
        aa|android*) printf '%s' "aa" ;;
        carplay|cp)  printf '%s' "carplay" ;;
        *)           printf '%s' "both" ;;
    esac
}

reset_trial_if_untripped() {
    _tf=$1
    [ -f "$_tf" ] || return 0
    _tv=$(tr -d '\r\n ' < "$_tf" 2>/dev/null || echo 0)
    case "$_tv" in ''|*[!0-9]*) _tv=0 ;; esac
    _tm=3
    case "$_tf" in */boot.trial) _tm=4; [ ! -f "$_tf.failed" ] || _tm=2 ;; esac     # as trial_limit in iap2_bridge.sh
    if [ "$_tv" -lt "$_tm" ]; then
        printf '0\n' > "$_tf" 2>/dev/null || true
        chsmack -a '_' "$_tf" 2>/dev/null || true
    else
        log "fuse tripped ($_tf=$_tv >= $_tm): preserving trip state (use iap2_bridge.sh reset-fuse to clear)"
    fi
}

# addioCable starts without wireless after 2 starts that failed, or 4 that were only cut short (trial_limit in
# iap2_bridge.sh). Nothing on the screen says so, and it stays like that until someone starts it by hand.
start_is_stopped() {
    [ -f /rw_data/om/iap2/autostart ] && [ -f /rw_data/om/iap2/boot.trial ] || return 1
    read_token /rw_data/om/iap2/boot.trial _st_n
    case "$_st_n" in ''|*[!0-9]*) _st_n=3 ;; esac
    _st_max=4; [ -f /rw_data/om/iap2/boot.trial.failed ] && _st_max=2
    [ "$_st_n" -ge "$_st_max" ] && ! bridge_starting
}

# The file is replaced whole, so a power cut cannot leave it empty. Each change is noted in a file that
# outlives a reboot (addioCable writes the same one and puts it in its report).
save_wireless_mode() {
    _wm_old=$(sed -n 's/^mode=//p' "$2/iap2/mode.conf" 2>/dev/null | head -n 1)
    printf 'mode=%s\n' "$1" > "$2/iap2/mode.conf.new" && mv -f "$2/iap2/mode.conf.new" "$2/iap2/mode.conf" || return 1
    chmod 666 "$2/iap2/mode.conf" 2>/dev/null || true
    chsmack -a '*' "$2/iap2/mode.conf" 2>/dev/null || true
    [ "$_wm_old" = "$1" ] && return 0
    {
        tail -n 49 "$2/mode-changes.log" 2>/dev/null
        echo "$(date '+%Y-%m-%d %H:%M:%S') up $(cut -d. -f1 /proc/uptime 2>/dev/null)s ${_wm_old:-none} -> $1 by IONIQ Tools"
    } > "$2/mode-changes.log.new" && mv -f "$2/mode-changes.log.new" "$2/mode-changes.log"
    chmod 666 "$2/mode-changes.log" 2>/dev/null || true
    chsmack -a '*' "$2/mode-changes.log" 2>/dev/null || true
}

cmd_carplay_mode() {
    _raw=$(printf '%s' "${IQ_EXTRA:-both}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_raw" in
        both|carplay|aa) m="$_raw" ;;
        *)
            printf '{"ok":false,"error":"invalid_mode","message":"%s"}\n' "$(msg mode_invalid)"
            return
            ;;
    esac
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$m" > "$BASE/mock_cp_mode" 2>/dev/null || true
        printf '{"ok":true,"wireless_mode":"%s","reboot_required":false,"message":"%s"}\n' "$m" "$(msg mode_set_mock "$m")"
        return
    fi
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    save_wireless_mode "$m" /rw_data/om 2>/dev/null || { save_failed; return; }
    printf '%s\n' "$m" > "$IAP2_RUN/mode"
    chmod 644 "$IAP2_RUN/mode" 2>/dev/null || true
    chsmack -a '*' "$IAP2_RUN/mode" 2>/dev/null || true
    reset_trial_if_untripped /rw_data/om/iap2/boot.trial
    sync 2>/dev/null || true
    log "carplay_mode: saved mode=$m"
    if ap_is_actually_running || pidof iap2bt >/dev/null 2>&1; then
        printf '{"ok":true,"wireless_mode":"%s","reboot_required":true,"message":"%s"}\n' "$m" "$(msg mode_saved_toggle "$m")"
    else
        printf '{"ok":true,"wireless_mode":"%s","reboot_required":true,"message":"%s"}\n' "$m" "$(msg mode_saved_next "$m")"
    fi
}

normalize_ev_pack() {
    case "$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -d '\r\n ')" in
        ''|auto|default) printf '%s' "auto" ;;
        off|0|false|no)  printf '%s' "off" ;;
        42|42.0)         printf '%s' "42.0" ;;
        49|49.0)         printf '%s' "49.0" ;;
        53|53.0)         printf '%s' "53.0" ;;
        58|58.0)         printf '%s' "58.0" ;;
        64|64.0)         printf '%s' "64.0" ;;
        72.6)            printf '%s' "72.6" ;;
        77.4)            printf '%s' "77.4" ;;
        84|84.0)         printf '%s' "84.0" ;;
        *)               printf '%s' "" ;;
    esac
}

normalize_ev_plug() {
    case "$(printf '%s' "$1" | tr 'A-Z' 'a-z' | tr -d '\r\n ')" in
        ''|auto|default)           printf '%s' "auto" ;;
        *teslasupercharger*|*nacs*) printf '%s' "nacs" ;;
        *combo1*|*ccs1*)           printf '%s' "ccs1" ;;
        *chademo*)                 printf '%s' "chademo" ;;
        *combo2*|*ccs2*)           printf '%s' "ccs2" ;;
        *)                         printf '%s' "" ;;
    esac
}

get_carplay_ev_pack() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        if [ -f "$BASE/mock_ev_pack" ]; then
            _mp=$(normalize_ev_pack "$(cat "$BASE/mock_ev_pack" 2>/dev/null)")
            [ -n "$_mp" ] && { printf '%s' "$_mp"; return; }
        fi
        printf '%s' "auto"
        return
    fi
    if [ -f /rw_data/om/iap2/extra.conf ]; then
        _ev=$(sed -n 's/^[[:space:]]*ev=[[:space:]]*//p' /rw_data/om/iap2/extra.conf 2>/dev/null | tr 'A-Z' 'a-z' | tr -d '\r\n ' | tail -n 1)
        case "$_ev" in
            0|false|off|no) printf '%s' "off"; return ;;
        esac
        _bk=$(sed -n 's/^[[:space:]]*ev_battery_kwh=[[:space:]]*//p' /rw_data/om/iap2/extra.conf 2>/dev/null | tr -d '\r\n ' | tail -n 1)
        if [ -n "$_bk" ]; then
            _np=$(normalize_ev_pack "$_bk")
            [ -n "$_np" ] && { printf '%s' "$_np"; return; }
            printf '%s' "$_bk"
            return
        fi
    fi
    if [ -f /rw_data/om/iap2/no_aa_ev ]; then
        printf '%s' "off"
        return
    fi
    printf '%s' "auto"
}

get_carplay_ultra_mode() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        if [ -f "$BASE/mock_cp_ultra" ]; then
            _mu=$(tr -d '\r\n ' < "$BASE/mock_cp_ultra" 2>/dev/null)
            case "$_mu" in off|read|temp|all) printf '%s' "$_mu"; return ;; esac
        fi
        printf '%s' "off"
        return
    fi
    if [ ! -f /rw_data/om/iap2/vs_listen ]; then
        printf '%s' "off"
        return
    fi
    _vc=$(tr -d '\r\n ' < /rw_data/om/iap2/vs_cmd 2>/dev/null)
    case "$_vc" in
        all)  printf '%s' "all" ;;
        temp) printf '%s' "temp" ;;
        *)    printf '%s' "read" ;;
    esac
}

cmd_carplay_ultra() {
    _um=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_um" in
        off|read|temp|all) ;;
        *)
            printf '{"ok":false,"error":"invalid_ultra","message":"%s"}\n' "$(msg cp_ultra_invalid)"
            return
            ;;
    esac
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_um" > "$BASE/mock_cp_ultra" 2>/dev/null || true
        case "$_um" in
            off)  _m=$(msg cp_ultra_off) ;;
            read) _m=$(msg cp_ultra_read) ;;
            temp) _m=$(msg cp_ultra_temp) ;;
            all)  _m=$(msg cp_ultra_all) ;;
        esac
        printf '{"ok":true,"ultra_mode":"%s","message":"%s"}\n' "$_um" "$_m"
        return
    fi
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    _vsb="/rw_data/om/iap2/iap2_bridge.sh"
    [ -f "$_vsb" ] || _vsb="/rw_data/om/b/iap2_bridge.sh"
    if [ "$_um" = "off" ]; then
        rm -f "$IAP2_RUN/vs-cmd" 2>/dev/null      # in any case nothing goes to the car from now on
        gone /rw_data/om/iap2/vs_cmd /rw_data/om/iap2/vs_listen || { save_failed; return; }
        rm -f "$IAP2_RUN/cpaac.vspi" "$IAP2_RUN/cpaac.ultra" "$IAP2_RUN/cpaac.apps" /tmp/CANService 2>/dev/null || true
        if [ ! -f /rw_data/om/iap2/dock.conf ] || [ "$(tr -d '\r\n ' < /rw_data/om/iap2/dock.conf 2>/dev/null)" = "stock" ]; then
            rm -f "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
        fi
        if [ -f "$IAP2_RUN/cpaac.ids" ]; then
            sed -i -e 's/,vehicleStateProtocol//g' -e 's/,altScreen//g' -e 's/,uiSync//g' "$IAP2_RUN/cpaac.ids" 2>/dev/null || true
        fi
        [ -f "$_vsb" ] && /bin/sh "$_vsb" vs-stop >/dev/null 2>&1 || true
        sync 2>/dev/null || true
        log "carplay_ultra: set to off"
        printf '{"ok":true,"ultra_mode":"off","message":"%s"}\n' "$(msg cp_ultra_off)"
        return
    fi
    if [ ! -s /rw_data/om/iap2/vspi.bplist ] && [ ! -x /rw_data/om/iap2/iap2vs ]; then
        printf '{"ok":false,"error":"missing_vspi","message":"%s"}\n' "$(msg cp_ultra_missing)"
        return
    fi
    if [ "$_um" = "read" ]; then
        rm -f "$IAP2_RUN/vs-cmd" 2>/dev/null      # as with off
        gone /rw_data/om/iap2/vs_cmd || { save_failed; return; }
    else
        keep /rw_data/om/iap2/vs_cmd "$_um" || { save_failed; return; }
        chmod 644 /rw_data/om/iap2/vs_cmd 2>/dev/null || true
        chsmack -a '*' /rw_data/om/iap2/vs_cmd 2>/dev/null || true
    fi
    keep /rw_data/om/iap2/vs_listen || { save_failed; return; }
    chmod 644 /rw_data/om/iap2/vs_listen 2>/dev/null || true
    chsmack -a '*' /rw_data/om/iap2/vs_listen 2>/dev/null || true
    if [ -d "$IAP2_RUN" ]; then
        if [ -f /rw_data/om/iap2/vs_ultra ] && [ ! -f /rw_data/om/iap2/vs_classic ] && [ ! -f /rw_data/om/iap2/vs_apps ]; then
            rm -f "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            : > "$IAP2_RUN/cpaac.ultra" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.ultra" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.ultra" 2>/dev/null || true
        elif [ -f /rw_data/om/iap2/vs_apps ] && [ ! -f /rw_data/om/iap2/vs_classic ]; then
            rm -f "$IAP2_RUN/cpaac.ultra" 2>/dev/null || true
            : > "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            if [ -f "$IAP2_RUN/cpaac.ids" ]; then
                sed -i -e 's/,altScreen//g' -e 's/,uiSync//g' "$IAP2_RUN/cpaac.ids" 2>/dev/null || true
            fi
        else
            rm -f "$IAP2_RUN/cpaac.ultra" "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            if [ -f "$IAP2_RUN/cpaac.ids" ]; then
                sed -i -e 's/,altScreen//g' -e 's/,uiSync//g' "$IAP2_RUN/cpaac.ids" 2>/dev/null || true
            fi
        fi
        rm -f "$IAP2_RUN/cpaac.ultra.backoff" 2>/dev/null || true
        if [ ! -f "$IAP2_RUN/cpaac.ultra" ] && [ -s /rw_data/om/iap2/vspi.classic.bplist ]; then
            cp /rw_data/om/iap2/vspi.classic.bplist "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
        elif [ -s /rw_data/om/iap2/vspi.bplist ]; then
            cp /rw_data/om/iap2/vspi.bplist "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
        fi
        [ -f "$IAP2_RUN/cpaac.vspi.tmp" ] && {
            chmod 644 "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
            mv -f "$IAP2_RUN/cpaac.vspi.tmp" "$IAP2_RUN/cpaac.vspi" 2>/dev/null || true
        }
        _dc_cur=$(tr -d '\r\n ' < /rw_data/om/iap2/dock.conf 2>/dev/null || echo "")
        if [ -z "$_dc_cur" ] || [ "$_dc_cur" = "0" ] || [ "$_dc_cur" = "auto" ]; then
            printf '0\n' > "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
        elif [ "$_dc_cur" = "1" ] || [ "$_dc_cur" = "bottom" ]; then
            printf '1\n' > "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
        elif [ "$_dc_cur" = "stock" ] || [ "$_dc_cur" = "2" ] || [ "$_dc_cur" = "side" ]; then
            printf '2\n' > "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
        fi
        if [ -f "$IAP2_RUN/cpaac.ids" ] && grep -q '^enabledFeatures=..*' "$IAP2_RUN/cpaac.ids" 2>/dev/null && \
           ! grep -q 'vehicleStateProtocol' "$IAP2_RUN/cpaac.ids" 2>/dev/null; then
            sed -i 's/^\(enabledFeatures=..*\)$/\1,vehicleStateProtocol/' "$IAP2_RUN/cpaac.ids" 2>/dev/null || true
        fi
    fi
    [ -f "$_vsb" ] && /bin/sh "$_vsb" vs-start >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "carplay_ultra: set to $_um"
    case "$_um" in
        read) _m=$(msg cp_ultra_read) ;;
        temp) _m=$(msg cp_ultra_temp) ;;
        all)  _m=$(msg cp_ultra_all) ;;
    esac
    printf '{"ok":true,"ultra_mode":"%s","message":"%s"}\n' "$_um" "$_m"
}

# The car's FM radio in CarPlay's Radio app (addioCable#147): needs an iap2vs that knows the file vs_radio
radio_ready_into() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        _mrr="1"
        [ -r "$BASE/mock_cp_radio_ready" ] && read_token "$BASE/mock_cp_radio_ready" _mrr
        [ "$_mrr" = "0" ] && eval "$1=false" || eval "$1=true"
        return 0
    fi
    _rvs="$OM_IAP2_DIR/iap2vs"
    if [ ! -s "$_rvs" ]; then
        eval "$1=false"
        return 0
    fi
    _rrc="$RUN_IQ/cp_radio_ready.cache"
    if [ ! -r "$_rrc" ] || [ "$_rvs" -nt "$_rrc" ]; then
        if tr -c 'a-z0-9/_' '\n' < "$_rvs" 2>/dev/null | grep -q 'om/iap2/vs_radio'; then
            printf '1\n' > "$_rrc" 2>/dev/null || true
        else
            printf '0\n' > "$_rrc" 2>/dev/null || true
        fi
    fi
    _rrv="0"
    [ -r "$_rrc" ] && read_token "$_rrc" _rrv
    [ "$_rrv" = "1" ] && eval "$1=true" || eval "$1=false"
}

cmd_carplay_radio() {
    _rm=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_rm" in
        off)  _m=$(msg cp_radio_off) ;;
        read) _m=$(msg cp_radio_read) ;;
        all)  _m=$(msg cp_radio_all) ;;
        *)
            printf '{"ok":false,"error":"invalid_radio","message":"%s"}\n' "$(msg cp_radio_invalid)"
            return
            ;;
    esac
    radio_ready_into _r_rdy
    if [ "$_rm" != "off" ] && [ "$_r_rdy" != "true" ]; then
        printf '{"ok":false,"error":"outdated_addiocable","message":"%s"}\n' "$(msg cp_radio_missing)"
        return
    fi
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        printf '%s\n' "$_rm" > "$BASE/mock_cp_radio" 2>/dev/null || true
        printf '{"ok":true,"radio_mode":"%s","message":"%s"}\n' "$_rm" "$_m"
        return
    fi
    _rf="$OM_IAP2_DIR/vs_radio"
    if [ "$_rm" = "off" ]; then
        gone "$_rf" || { save_failed; return; }
    else
        keep "$_rf" "$_rm" || { save_failed; return; }
        chmod 644 "$_rf" 2>/dev/null || true
        chsmack -a '*' "$_rf" 2>/dev/null || true
    fi
    # vs-start starts iap2vs again only when the radio came or went, not between read and all
    if [ -f "$OM_IAP2_DIR/vs_listen" ] && [ -f "$OM_IAP2_DIR/iap2_bridge.sh" ]; then
        /bin/sh "$OM_IAP2_DIR/iap2_bridge.sh" vs-start >/dev/null 2>&1 || true
    fi
    sync 2>/dev/null || true
    log "carplay_radio: set to $_rm"
    printf '{"ok":true,"radio_mode":"%s","message":"%s"}\n' "$_rm" "$_m"
}

get_carplay_ultra_style() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        if [ -f "$BASE/mock_cp_ultra_style" ]; then
            _ms=$(tr -d '\r\n ' < "$BASE/mock_cp_ultra_style" 2>/dev/null)
            case "$_ms" in classic|apps|ultra) printf '%s' "$_ms"; return ;; esac
        fi
        printf '%s' "classic"
        return
    fi
    if [ -f /rw_data/om/iap2/vs_apps ] && [ ! -f /rw_data/om/iap2/vs_classic ]; then
        printf '%s' "apps"
        return
    fi
    if [ -f /rw_data/om/iap2/vs_ultra ] && [ ! -f /rw_data/om/iap2/vs_classic ]; then
        printf '%s' "ultra"
        return
    fi
    printf '%s' "classic"
}

# Check whether installed addioCable includes v1.2.48+ CarPlay Ultra Split-Screen & D-Bus hardening
# (cached in tmpfs and invalidated automatically whenever libcpaac.so is updated).
check_carplay_ultra_ready_into() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        _mur="1"
        [ -r "$BASE/mock_cp_ultra_ready" ] && read_token "$BASE/mock_cp_ultra_ready" _mur
        case "$_mur" in 0|false|no|off) eval "$1=false" ;; *) eval "$1=true" ;; esac
        return 0
    fi
    _cso="$OM_IAP2_DIR/libcpaac.so"
    if [ ! -s "$_cso" ] || { [ ! -s "$OM_IAP2_DIR/vspi.bplist" ] && [ ! -x "$OM_IAP2_DIR/iap2vs" ]; }; then
        eval "$1=false"
        return 0
    fi
    _urc="$RUN_IQ/cp_ultra_ready.cache"
    if [ ! -r "$_urc" ] || [ "$_cso" -nt "$_urc" ]; then
        if grep -a -q 'cpaac\.split' "$_cso" 2>/dev/null; then
            printf '1\n' > "$_urc" 2>/dev/null || true
        else
            printf '0\n' > "$_urc" 2>/dev/null || true
        fi
    fi
    _urv="0"
    [ -r "$_urc" ] && read_token "$_urc" _urv
    if [ "$_urv" = "1" ]; then
        eval "$1=true"
    else
        eval "$1=false"
    fi
}

# Detect whether Hyundai's "Use Split Screen" (1280x720 CarPlay) is currently enabled
check_carplay_split_screen_into() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        _msp="0"
        [ -r "$BASE/mock_cp_split" ] && read_token "$BASE/mock_cp_split" _msp
        case "$_msp" in 1|true|yes|on) eval "$1=true" ;; *) eval "$1=false" ;; esac
        return 0
    fi
    if [ -f "$IAP2_RUN/cpaac.ultra.split_force" ] || [ -f "$OM_IAP2_DIR/ultra_split_force" ]; then
        eval "$1=false"
        return 0
    fi
    for _spf in "$IAP2_RUN/cpaac.split" "$OM_IAP2_DIR/vs_split"; do
        [ -r "$_spf" ] || continue
        read_token "$_spf" _spv
        case "$_spv" in
            1|true|yes|on)  eval "$1=true";  return 0 ;;
            0|false|no|off) eval "$1=false"; return 0 ;;
        esac
    done
    _wt="$WT_ITZ_PATH"
    if [ -r "$_wt" ]; then
        _wtc="$RUN_IQ/cp_wt_split.cache"
        if [ ! -r "$_wtc" ] || [ "$_wt" -nt "$_wtc" ]; then
            _wtv=$(LC_ALL=C tr '\000' '.' < "$_wt" 2>/dev/null | LC_ALL=C awk 'BEGIN{RS="/node/APP_SETTING_CONNECTIVITY_APPLE_CARPLAY_SS"} NR==2{c=substr($0,86,1); if(c=="0"||c=="1") print c; exit}' 2>/dev/null || echo "")
            printf '%s\n' "${_wtv:-0}" > "$_wtc" 2>/dev/null || true
        fi
        _spv="0"
        [ -r "$_wtc" ] && read_token "$_wtc" _spv
        if [ "$_spv" = "1" ]; then
            eval "$1=true"
            return 0
        fi
    fi
    eval "$1=false"
}

# keep_style NEW OLD OLD: the choice of before stays when the new one cannot be saved
keep_style() {
    _ks_had=0; [ ! -e "/rw_data/om/iap2/vs_$1" ] || _ks_had=1
    keep "/rw_data/om/iap2/vs_$1" || return 1
    gone "/rw_data/om/iap2/vs_$2" "/rw_data/om/iap2/vs_$3" && return 0
    [ "$_ks_had" = 1 ] || rm -f "/rw_data/om/iap2/vs_$1" 2>/dev/null
    return 1
}

cmd_carplay_ultra_style() {
    _us=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_us" in
        classic|apps|ultra) ;;
        *)
            printf '{"ok":false,"error":"invalid_ultra_style","message":"%s"}\n' "$(msg cp_style_invalid)"
            return
            ;;
    esac
    check_carplay_ultra_ready_into _u_rdy
    check_carplay_split_screen_into _u_spl
    if [ "$_us" = "ultra" ] && [ "$_u_rdy" != "true" ]; then
        printf '{"ok":false,"error":"outdated_addiocable","message":"%s"}\n' "$(msg cp_style_ultra_outdated)"
        return
    fi
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_us" > "$BASE/mock_cp_ultra_style" 2>/dev/null || true
        case "$_us" in
            classic) _m=$(msg cp_style_classic) ;;
            apps)    _m=$(msg cp_style_apps) ;;
            ultra)
                if [ "$_u_spl" = "true" ]; then
                    _m=$(msg cp_style_ultra_split)
                else
                    _m=$(msg cp_style_ultra)
                fi
                ;;
        esac
        printf '{"ok":true,"ultra_style":"%s","split_screen":%s,"message":"%s"}\n' "$_us" "$_u_spl" "$_m"
        return
    fi
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    _vsb="/rw_data/om/iap2/iap2_bridge.sh"
    [ -f "$_vsb" ] || _vsb="/rw_data/om/b/iap2_bridge.sh"
    if [ "$_us" = "ultra" ]; then
        keep_style ultra classic apps || { save_failed; return; }
        rm -f "$IAP2_RUN/cpaac.apps" "$IAP2_RUN/cpaac.ultra.backoff" 2>/dev/null || true
        chmod 644 /rw_data/om/iap2/vs_ultra 2>/dev/null || true
        chsmack -a '*' /rw_data/om/iap2/vs_ultra 2>/dev/null || true
        if [ -f /rw_data/om/iap2/vs_listen ]; then
            : > "$IAP2_RUN/cpaac.ultra" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.ultra" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.ultra" 2>/dev/null || true
            [ -s /rw_data/om/iap2/vspi.bplist ] && {
                cp /rw_data/om/iap2/vspi.bplist "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
                chmod 644 "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
                chsmack -a '*' "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
                mv -f "$IAP2_RUN/cpaac.vspi.tmp" "$IAP2_RUN/cpaac.vspi" 2>/dev/null || true
            }
            [ -f "$_vsb" ] && /bin/sh "$_vsb" vs-start >/dev/null 2>&1 || true
        fi
        if [ "$_u_spl" = "true" ]; then
            _m=$(msg cp_style_ultra_split)
        else
            _m=$(msg cp_style_ultra)
        fi
    elif [ "$_us" = "apps" ]; then
        keep_style apps classic ultra || { save_failed; return; }
        rm -f "$IAP2_RUN/cpaac.ultra" "$IAP2_RUN/cpaac.ultra.backoff" 2>/dev/null || true
        chmod 644 /rw_data/om/iap2/vs_apps 2>/dev/null || true
        chsmack -a '*' /rw_data/om/iap2/vs_apps 2>/dev/null || true
        if [ -f "$IAP2_RUN/cpaac.ids" ]; then
            sed -i -e 's/,altScreen//g' -e 's/,uiSync//g' "$IAP2_RUN/cpaac.ids" 2>/dev/null || true
        fi
        if [ -f /rw_data/om/iap2/vs_listen ]; then
            : > "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.apps" 2>/dev/null || true
            if [ -s /rw_data/om/iap2/vspi.classic.bplist ]; then
                cp /rw_data/om/iap2/vspi.classic.bplist "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
            elif [ -s /rw_data/om/iap2/vspi.bplist ]; then
                cp /rw_data/om/iap2/vspi.bplist "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
            fi
            [ -f "$IAP2_RUN/cpaac.vspi.tmp" ] && {
                chmod 644 "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
                chsmack -a '*' "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
                mv -f "$IAP2_RUN/cpaac.vspi.tmp" "$IAP2_RUN/cpaac.vspi" 2>/dev/null || true
            }
            [ -f "$_vsb" ] && /bin/sh "$_vsb" vs-start >/dev/null 2>&1 || true
        fi
        _m=$(msg cp_style_apps)
    else
        keep_style classic ultra apps || { save_failed; return; }
        rm -f "$IAP2_RUN/cpaac.ultra" "$IAP2_RUN/cpaac.apps" "$IAP2_RUN/cpaac.ultra.backoff" 2>/dev/null || true
        chmod 644 /rw_data/om/iap2/vs_classic 2>/dev/null || true
        chsmack -a '*' /rw_data/om/iap2/vs_classic 2>/dev/null || true
        if [ -f "$IAP2_RUN/cpaac.ids" ]; then
            sed -i -e 's/,altScreen//g' -e 's/,uiSync//g' "$IAP2_RUN/cpaac.ids" 2>/dev/null || true
        fi
        if [ -f /rw_data/om/iap2/vs_listen ]; then
            if [ -s /rw_data/om/iap2/vspi.classic.bplist ]; then
                cp /rw_data/om/iap2/vspi.classic.bplist "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
            elif [ -s /rw_data/om/iap2/vspi.bplist ]; then
                cp /rw_data/om/iap2/vspi.bplist "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
            fi
            [ -f "$IAP2_RUN/cpaac.vspi.tmp" ] && {
                chmod 644 "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
                chsmack -a '*' "$IAP2_RUN/cpaac.vspi.tmp" 2>/dev/null || true
                mv -f "$IAP2_RUN/cpaac.vspi.tmp" "$IAP2_RUN/cpaac.vspi" 2>/dev/null || true
            }
            [ -f "$_vsb" ] && /bin/sh "$_vsb" vs-start >/dev/null 2>&1 || true
        fi
        _m=$(msg cp_style_classic)
    fi
    sync 2>/dev/null || true
    log "carplay_ultra_style: set to $_us (split_screen=$_u_spl)"
    printf '{"ok":true,"ultra_style":"%s","split_screen":%s,"message":"%s"}\n' "$_us" "$_u_spl" "$_m"
}

get_carplay_dock_mode() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        if [ -f "$BASE/mock_cp_dock" ]; then
            _md=$(tr -d '\r\n ' < "$BASE/mock_cp_dock" 2>/dev/null)
            case "$_md" in auto|bottom|side) printf '%s' "$_md"; return ;; esac
        fi
        printf '%s' "auto"
        return
    fi
    if [ -s /rw_data/om/iap2/dock.conf ]; then
        _dv=$(tr -d '\r\n ' < /rw_data/om/iap2/dock.conf 2>/dev/null)
        case "$_dv" in
            1)       printf '%s' "bottom"; return ;;
            stock|2) printf '%s' "side"; return ;;
            0)       printf '%s' "auto"; return ;;
        esac
    fi
    printf '%s' "auto"
}

cmd_carplay_dock() {
    _dm=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_dm" in
        auto|bottom|side) ;;
        *)
            printf '{"ok":false,"error":"invalid_dock","message":"%s"}\n' "$(msg cp_dock_invalid)"
            return
            ;;
    esac
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_dm" > "$BASE/mock_cp_dock" 2>/dev/null || true
        case "$_dm" in
            auto)   _m=$(msg cp_dock_auto) ;;
            bottom) _m=$(msg cp_dock_bottom) ;;
            side)   _m=$(msg cp_dock_side) ;;
        esac
        printf '{"ok":true,"dock_mode":"%s","message":"%s"}\n' "$_dm" "$_m"
        return
    fi
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    case "$_dm" in
        auto)
            gone /rw_data/om/iap2/dock.conf || { save_failed; return; }
            if [ -f /rw_data/om/iap2/vs_listen ]; then
                printf '0\n' > "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
                chmod 644 "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
                chsmack -a '*' "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            else
                rm -f "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            fi
            _m=$(msg cp_dock_auto)
            ;;
        bottom)
            keep /rw_data/om/iap2/dock.conf 1 || { save_failed; return; }
            chmod 644 /rw_data/om/iap2/dock.conf 2>/dev/null || true
            chsmack -a '*' /rw_data/om/iap2/dock.conf 2>/dev/null || true
            printf '1\n' > "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            _m=$(msg cp_dock_bottom)
            ;;
        side)
            keep /rw_data/om/iap2/dock.conf stock || { save_failed; return; }
            chmod 644 /rw_data/om/iap2/dock.conf 2>/dev/null || true
            chsmack -a '*' /rw_data/om/iap2/dock.conf 2>/dev/null || true
            if [ -d "$IAP2_RUN" ] && [ -f /rw_data/om/iap2/vs_listen ]; then
                printf '2\n' > "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
                chmod 644 "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
                chsmack -a '*' "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            else
                rm -f "$IAP2_RUN/cpaac.dock" 2>/dev/null || true
            fi
            _m=$(msg cp_dock_side)
            ;;
    esac
    sync 2>/dev/null || true
    log "carplay_dock: set to $_dm"
    printf '{"ok":true,"dock_mode":"%s","message":"%s"}\n' "$_dm" "$_m"
}

get_carplay_corners_mode() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        if [ -f "$BASE/mock_cp_corners" ]; then
            _mc=$(tr -d '\r\n ' < "$BASE/mock_cp_corners" 2>/dev/null)
            case "$_mc" in rounded|square) printf '%s' "$_mc"; return ;; esac
        fi
        printf '%s' "rounded"
        return
    fi
    for _cf in /rw_data/om/iap2/corners.conf "$IAP2_RUN/cpaac.corners"; do
        if [ -s "$_cf" ] && grep -Eq '(^|[[:space:]])masks=1([[:space:]]|$)' "$_cf" 2>/dev/null; then
            printf '%s' "square"
            return
        fi
    done
    printf '%s' "rounded"
}

cmd_carplay_corners() {
    _cm=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_cm" in
        off|rounded|stock) _cm="rounded" ;;
        on|square)         _cm="square" ;;
        *)
            printf '{"ok":false,"error":"invalid_corners","message":"%s"}\n' "$(msg cp_corners_invalid)"
            return
            ;;
    esac
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_cm" > "$BASE/mock_cp_corners" 2>/dev/null || true
        case "$_cm" in
            square)  _m=$(msg cp_corners_square) ;;
            *)       _m=$(msg cp_corners_rounded) ;;
        esac
        printf '{"ok":true,"corners_mode":"%s","message":"%s"}\n' "$_cm" "$_m"
        return
    fi
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    case "$_cm" in
        rounded)
            gone /rw_data/om/iap2/corners.conf "$IAP2_RUN/cpaac.corners" || { save_failed; return; }
            _m=$(msg cp_corners_rounded)
            ;;
        square)
            keep /rw_data/om/iap2/corners.conf 'masks=1
viewarea=1' || { save_failed; return; }
            chmod 644 /rw_data/om/iap2/corners.conf 2>/dev/null || true
            chsmack -a '*' /rw_data/om/iap2/corners.conf 2>/dev/null || true
            printf 'masks=1\nviewarea=1\n' > "$IAP2_RUN/cpaac.corners" 2>/dev/null || true
            chmod 644 "$IAP2_RUN/cpaac.corners" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.corners" 2>/dev/null || true
            rm -f "$IAP2_RUN/cpaac.ultra.backoff" 2>/dev/null || true
            _m=$(msg cp_corners_square)
            ;;
    esac
    sync 2>/dev/null || true
    log "carplay_corners: set to $_cm"
    printf '{"ok":true,"corners_mode":"%s","message":"%s"}\n' "$_cm" "$_m"
}

# Pause what CarPlay plays while the car is muted (#58). Read by iap2bt at every mute, and by the CarPlay receiver
# when the phone connects: only then does the phone learn of the Pause key.
mute_pause_file() {
    if [ "${IONIQAPP_MOCK:-0}" = 1 ]; then echo "$BASE/mock_mute_pause"; else echo /rw_data/om/iap2/mute_pause; fi
}
cmd_mute_pause() {
    _mp=$(mute_pause_file)
    case "${IQ_EXTRA:-}" in
        on)
            mkdir -p "${_mp%/*}" 2>/dev/null || true
            keep "$_mp" 1 || { save_failed; return; }
            chmod 644 "$_mp" 2>/dev/null || true
            chsmack -a '*' "$_mp" 2>/dev/null || true
            _mpv=true ;;
        off)
            gone "$_mp" || { save_failed; return; }
            _mpv=false ;;
        *)
            printf '{"ok":false,"error":"invalid_mode"}\n'
            return ;;
    esac
    sync 2>/dev/null || true
    log "mute_pause: $IQ_EXTRA"
    if [ "$_mpv" = true ]; then _mpm=$(msg mute_pause_on); else _mpm=$(msg mute_pause_off); fi
    printf '{"ok":true,"mute_pause":%s,"message":"%s"}\n' "$_mpv" "$_mpm"
}

# Two fingers in CarPlay (#131). Read by the CarPlay receiver when the phone connects.
multitouch_file() {
    if [ "${IONIQAPP_MOCK:-0}" = 1 ]; then echo "$BASE/mock_multitouch"; else echo /rw_data/om/iap2/multitouch; fi
}
cmd_multitouch() {
    _mp=$(multitouch_file)
    case "${IQ_EXTRA:-}" in
        on)
            mkdir -p "${_mp%/*}" 2>/dev/null || true
            keep "$_mp" 1 || { save_failed; return; }
            chmod 644 "$_mp" 2>/dev/null || true
            chsmack -a '*' "$_mp" 2>/dev/null || true
            _mpv=true ;;
        off)
            gone "$_mp" || { save_failed; return; }
            _mpv=false ;;
        *)
            printf '{"ok":false,"error":"invalid_mode"}\n'
            return ;;
    esac
    sync 2>/dev/null || true
    log "multitouch: $IQ_EXTRA"
    if [ "$_mpv" = true ]; then _mpm=$(msg multitouch_on); else _mpm=$(msg multitouch_off); fi
    printf '{"ok":true,"multitouch":%s,"message":"%s"}\n' "$_mpv" "$_mpm"
}

cmd_carplay_theme() {
    _tm=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_tm" in
        vehicle|gui|auto) _tm="vehicle" ;;
        sensor|stock)     _tm="sensor" ;;
        either|both)      _tm="either" ;;
        dark|night)       _tm="dark" ;;
        light|day)        _tm="light" ;;
        *)
            printf '{"ok":false,"error":"invalid_theme","message":"%s"}\n' "$(msg cp_theme_invalid)"
            return
            ;;
    esac
    case "$_tm" in
        sensor) _m=$(msg cp_theme_sensor) ;;
        either) _m=$(msg cp_theme_either) ;;
        dark)   _m=$(msg cp_theme_dark) ;;
        light)  _m=$(msg cp_theme_light) ;;
        *)      _m=$(msg cp_theme_vehicle) ;;
    esac
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_tm" > "$BASE/mock_cp_theme" 2>/dev/null || true
        printf '{"ok":true,"theme_mode":"%s","message":"%s"}\n' "$_tm" "$_m"
        return
    fi
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    case "$_tm" in
        vehicle)
            gone /rw_data/om/iap2/theme.conf "$IAP2_RUN/cpaac.theme" || { save_failed; return; }
            ;;
        sensor|either|dark|light)
            keep /rw_data/om/iap2/theme.conf "theme=$_tm" || { save_failed; return; }
            chmod 644 /rw_data/om/iap2/theme.conf 2>/dev/null || true
            chsmack -a '*' /rw_data/om/iap2/theme.conf 2>/dev/null || true
            keep "$IAP2_RUN/cpaac.theme" "theme=$_tm" || true
            chmod 644 "$IAP2_RUN/cpaac.theme" 2>/dev/null || true
            chsmack -a '*' "$IAP2_RUN/cpaac.theme" 2>/dev/null || true
            ;;
    esac
    sync 2>/dev/null || true
    log "carplay_theme: set to $_tm"
    printf '{"ok":true,"theme_mode":"%s","message":"%s"}\n' "$_tm" "$_m"
}

# The hotspot of addioCable: 24 = 2.4 GHz, 20 = 5 GHz with a 20 MHz channel, 40/80 = pinned with a USB marker,
# auto = its own choice. The files are the ones of the markers no-vht, band-24, ht40-on and vht80-on; it reads them
# when it starts the hotspot.
hotspot_mode_into() {
    _hm=auto
    if [ -f "$OM_IAP2_DIR/band_24" ]; then _hm=24
    elif [ -f "$OM_IAP2_DIR/no_vht" ]; then _hm=20
    elif [ -f "$OM_IAP2_DIR/vht80" ]; then _hm=80
    elif [ -f "$OM_IAP2_DIR/ht40" ]; then _hm=40
    fi
    eval "$1=\$_hm"
}

cmd_carplay_hotspot() {
    _hw=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_hw" in
        auto) _m=$(msg cp_hotspot_auto) ;;
        20)   _m=$(msg cp_hotspot_20) ;;
        24)   _m=$(msg cp_hotspot_24) ;;
        *)
            printf '{"ok":false,"error":"invalid_hotspot","message":"%s"}\n' "$(msg cp_hotspot_invalid)"
            return
            ;;
    esac
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        printf '%s\n' "$_hw" > "$BASE/mock_cp_hotspot" 2>/dev/null || true
        printf '{"ok":true,"hotspot_mode":"%s","message":"%s"}\n' "$_hw" "$_m"
        return
    fi
    if [ ! -f "$OM_IAP2_DIR/iap2_bridge.sh" ]; then
        printf '{"ok":false,"error":"not_installed","message":"%s"}\n' "$(msg cp_not_installed)"
        return
    fi
    hotspot_mode_into _ho
    # what the running hotspot was started with, for the restart hint
    [ -s "$RUNDIR/hotspot.boot" ] || printf '%s\n' "$_ho" > "$RUNDIR/hotspot.boot" 2>/dev/null || true
    _hd=$OM_IAP2_DIR
    # The saved hotspot of the last start would bring the other band back, as with the markers. A saved 5 GHz one stays.
    if [ "$_hw" = 24 ] || ! grep -q '^[[:space:]]*frequency=5' "$_hd/boot-ap.conf" 2>/dev/null; then
        gone "$_hd/boot-ap.conf" "$_hd/boot-ap.conf.fell24" || { save_failed; return; }
    fi
    case "$_hw" in
        auto) gone "$_hd/band_24" "$_hd/no_vht" "$_hd/ht40" "$_hd/vht80" || { save_failed; return; } ;;
        20)
            [ -f "$_hd/no_vht" ] || keep "$_hd/no_vht" || { save_failed; return; }
            gone "$_hd/band_24" "$_hd/ht40" "$_hd/vht80" || { [ "$_ho" = 20 ] || rm -f "$_hd/no_vht" 2>/dev/null; save_failed; return; }
            ;;
        24) [ -f "$_hd/band_24" ] || keep "$_hd/band_24" || { save_failed; return; } ;;
    esac
    [ "$_hw" = auto ] || { chmod 666 "$_hd/no_vht" "$_hd/band_24"; chsmack -a '*' "$_hd/no_vht" "$_hd/band_24"; } 2>/dev/null || true
    sync 2>/dev/null || true
    log "carplay_hotspot: $_ho -> $_hw, from the next start"
    _rb=""
    read_token "$RUNDIR/hotspot.boot" _hb
    [ -z "$_hb" ] || [ "$_hb" = "$_hw" ] || _rb=',"reboot":true'
    printf '{"ok":true,"hotspot_mode":"%s"%s,"message":"%s"}\n' "$_hw" "$_rb" "$_m"
}

# The display scale of CarPlay: how large the text and buttons are, in percent. The only place with the values.
SCALES="small=80 default=100 medium=120 large=150"
# addioCable reads classic=N and ultra=N (a full-screen Ultra session) from scale.conf at every connection.
# scale_pct FILE KEY: into _sp, 100 without a valid value
scale_pct() {
    _sp=""
    [ ! -r "$1" ] || while IFS='=' read -r _sk _sv || [ -n "${_sk:-}" ]; do
        [ "$_sk" != "$2" ] || _sp=$(printf '%s' "$_sv" | tr -d '\r ')
    done < "$1"
    case "$_sp" in [6-9][0-9]|1[0-9][0-9]|200) ;; *) _sp=100 ;; esac
}
# The owner's own size (a file, or a display.conf on the stick) comes first in addioCable
scale_custom() {
    [ -f "$OM_IAP2_DIR/display_stock" ] ||
        grep -q '^[[:space:]]*n[3-6][[:space:]]*=' "$OM_IAP2_DIR/display.conf" 2>/dev/null ||
        grep '^[[:space:]]*n[3-6][[:space:]]*=' "$IAP2_RUN/cpaac.display" 2>/dev/null | grep -qvE '^(n5=292|n6=110)$'
}
scale_name() { # scale_name PERCENT: into _sn, the percentage itself when it is none of ours
    _sn=$1
    for _se in $SCALES; do [ "${_se#*=}" != "$1" ] || _sn=${_se%%=*}; done
}
# Into CP_SCALE and CP_SCALE_ULTRA: a name, a percentage, custom, or nothing with an addioCable that cannot do it
scale_status() {
    CP_SCALE=""; CP_SCALE_ULTRA=""
    grep -q 'cpaac\.scale' "$OM_IAP2_DIR/iap2_bridge.sh" 2>/dev/null || return 0
    if scale_custom; then CP_SCALE=custom; CP_SCALE_ULTRA=custom; return 0; fi
    scale_pct "$OM_IAP2_DIR/scale.conf" classic; scale_name "$_sp"; CP_SCALE=$_sn
    scale_pct "$OM_IAP2_DIR/scale.conf" ultra; scale_name "$_sp"; CP_SCALE_ULTRA=$_sn
}

# IQ_EXTRA: classic=NAME or ultra=NAME
cmd_carplay_scale() {
    _cs=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    _ck=${_cs%%=*}; _cn=${_cs#*=}; _cp=""
    for _se in $SCALES; do [ "${_se%%=*}" != "$_cn" ] || _cp=${_se#*=}; done
    case "$_ck" in classic|ultra) ;; *) _cp="" ;; esac
    if [ -z "$_cp" ]; then
        printf '{"ok":false,"error":"invalid_scale","message":"%s"}\n' "$(msg cp_scale_invalid)"
        return
    fi
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        printf '%s\n' "$_cn" > "$BASE/mock_cp_scale_$_ck" 2>/dev/null || true
        printf '{"ok":true,"scale":"%s","message":"%s"}\n' "$_cs" "$(msg cp_scale_set)"
        return
    fi
    scale_status
    case "$CP_SCALE" in
        "")     printf '{"ok":false,"error":"not_installed","message":"%s"}\n' "$(msg cp_scale_old)"; return ;;
        custom) printf '{"ok":false,"error":"custom_scale","message":"%s"}\n' "$(msg cp_scale_custom)"; return ;;
    esac
    _cf=$OM_IAP2_DIR/scale.conf
    scale_pct "$_cf" classic; _c1=$_sp
    scale_pct "$_cf" ultra; _c2=$_sp
    if [ "$_ck" = classic ]; then _c1=$_cp; else _c2=$_cp; fi
    if [ "$_c1$_c2" = 100100 ]; then
        gone "$_cf" "$IAP2_RUN/cpaac.scale" || { save_failed; return; }
    else
        _ct="classic=$_c1
ultra=$_c2"
        keep "$_cf" "$_ct" || { save_failed; return; }
        # for the next connection; without it the setting counts from the next start
        mkdir -p "$IAP2_RUN" 2>/dev/null || true
        keep "$IAP2_RUN/cpaac.scale" "$_ct" || true
        { chmod 644 "$_cf" "$IAP2_RUN/cpaac.scale"; chsmack -a '*' "$_cf" "$IAP2_RUN/cpaac.scale"; } 2>/dev/null || true
    fi
    sync 2>/dev/null || true
    log "carplay_scale: classic $_c1 %, ultra $_c2 %"
    printf '{"ok":true,"scale":"%s","message":"%s"}\n' "$_cs" "$(msg cp_scale_set)"
}

get_carplay_ev_plug() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        if [ -f "$BASE/mock_ev_plug" ]; then
            _ml=$(normalize_ev_plug "$(cat "$BASE/mock_ev_plug" 2>/dev/null)")
            [ -n "$_ml" ] && { printf '%s' "$_ml"; return; }
        fi
        printf '%s' "auto"
        return
    fi
    if [ -f /rw_data/om/iap2/extra.conf ]; then
        _pl=$(sed -n 's/^[[:space:]]*ev_plugs=[[:space:]]*//p' /rw_data/om/iap2/extra.conf 2>/dev/null | tr -d '\r\n ' | tail -n 1)
        if [ -n "$_pl" ]; then
            _nl=$(normalize_ev_plug "$_pl")
            [ -n "$_nl" ] && { printf '%s' "$_nl"; return; }
        fi
    fi
    printf '%s' "auto"
}

cmd_carplay_ev() {
    _cur_pack=$(get_carplay_ev_pack)
    case "$_cur_pack" in auto|off|42.0|49.0|53.0|58.0|64.0|72.6|77.4|84.0) ;; *) _cur_pack="auto" ;; esac
    _cur_plug=$(get_carplay_ev_plug)
    case "$_cur_plug" in auto|ccs2|ccs1|nacs|chademo) ;; *) _cur_plug="auto" ;; esac

    _new_pack="$_cur_pack"
    _new_plug="$_cur_plug"
    _changed=0

    OIFS=$IFS; IFS=',;'
    for _tok in ${IQ_EXTRA:-}; do
        IFS=$OIFS
        case "$_tok" in
            pack:*|pack=*)
                _v=${_tok#pack?}
                _nv=$(normalize_ev_pack "$_v")
                if [ -z "$_nv" ]; then
                    printf '{"ok":false,"error":"invalid_ev_pack","message":"%s"}\n' "$(msg ev_profile_invalid)"
                    return
                fi
                _new_pack="$_nv"
                _changed=1
                ;;
            plug:*|plug=*)
                _v=${_tok#plug?}
                _nv=$(normalize_ev_plug "$_v")
                if [ -z "$_nv" ]; then
                    printf '{"ok":false,"error":"invalid_ev_plug","message":"%s"}\n' "$(msg ev_profile_invalid)"
                    return
                fi
                _new_plug="$_nv"
                _changed=1
                ;;
        esac
    done
    IFS=$OIFS

    if [ "$_changed" = "0" ]; then
        printf '{"ok":false,"error":"invalid_ev","message":"%s"}\n' "$(msg ev_profile_invalid)"
        return
    fi

    _pack_lbl="$_new_pack"
    case "$_new_pack" in
        auto) _pack_lbl="Auto" ;;
        off)  _pack_lbl="Off" ;;
        *)    _pack_lbl="${_new_pack} kWh" ;;
    esac
    _plug_lbl="$_new_plug"
    case "$_new_plug" in
        auto)    _plug_lbl="Auto (CCS2)" ;;
        ccs2)    _plug_lbl="CCS2" ;;
        ccs1)    _plug_lbl="CCS1" ;;
        nacs)    _plug_lbl="NACS" ;;
        chademo) _plug_lbl="CHAdeMO" ;;
    esac

    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_new_pack" > "$BASE/mock_ev_pack" 2>/dev/null || true
        printf '%s\n' "$_new_plug" > "$BASE/mock_ev_plug" 2>/dev/null || true
        printf '{"ok":true,"ev_pack":"%s","ev_plug":"%s","reloaded":true,"message":"%s"}\n' \
            "$_new_pack" "$_new_plug" "$(msg ev_profile_mock "$_pack_lbl" "$_plug_lbl")"
        return
    fi

    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    _ex="/rw_data/om/iap2/extra.conf"
    _tmp="$_ex.tmp.$$"
    if [ -f "$_ex" ]; then
        awk '
            /^[[:space:]]*#[[:space:]]*IONIQ Control EV/ { next }
            /^[[:space:]]*(ev|ev_battery_kwh|ev_plugs)[[:space:]]*=/ { next }
            { print }
        ' "$_ex" 2>/dev/null > "$_tmp" || { rm -f "$_tmp" 2>/dev/null; save_failed; return; }
    else
        keep "$_tmp" || { save_failed; return; }
    fi

    case "$_new_pack" in
        42.0|49.0) _dcw=85000 ;;
        53.0|58.0) _dcw=180000 ;;
        64.0)      _dcw=100000 ;;
        *)         _dcw=235000 ;;
    esac

    _full=0
    if [ "$_new_pack" = "off" ]; then
        printf 'ev=0\n' >> "$_tmp" || _full=1
    elif [ "$_new_pack" != "auto" ]; then
        printf 'ev_battery_kwh=%s\n' "$_new_pack" >> "$_tmp" || _full=1
    fi

    case "$_new_plug" in
        ccs2)    printf 'ev_plugs=Combo2:%s,Mennekes:10900\n' "$_dcw" >> "$_tmp" || _full=1 ;;
        ccs1)    printf 'ev_plugs=Combo1:%s,J1772:10900\n' "$_dcw" >> "$_tmp" || _full=1 ;;
        nacs)    printf 'ev_plugs=TeslaSupercharger:%s,J1772:10900\n' "$_dcw" >> "$_tmp" || _full=1 ;;
        chademo) printf 'ev_plugs=Chademo:62500,J1772:7400\n' >> "$_tmp" || _full=1 ;;
    esac
    [ "$_full" = 0 ] || { rm -f "$_tmp" 2>/dev/null; save_failed; return; }

    if grep -q '[^[:space:]]' "$_tmp" 2>/dev/null; then
        chmod 644 "$_tmp" 2>/dev/null || true
        chsmack -a '_' "$_tmp" 2>/dev/null || true
        mv -f "$_tmp" "$_ex" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null; save_failed; return; }
    else
        rm -f "$_tmp" 2>/dev/null
        gone "$_ex" || { save_failed; return; }
    fi
    if [ "$_new_pack" = "off" ]; then
        keep /rw_data/om/iap2/no_aa_ev || { save_failed; return; }
        chmod 644 /rw_data/om/iap2/no_aa_ev 2>/dev/null || true
        chsmack -a '*' /rw_data/om/iap2/no_aa_ev 2>/dev/null || true
        keep "$IAP2_RUN/aa.no_ev" || true
        chmod 644 "$IAP2_RUN/aa.no_ev" 2>/dev/null || true
        chsmack -a '*' "$IAP2_RUN/aa.no_ev" 2>/dev/null || true
        rm -f "$IAP2_RUN/aa_ev.bin" 2>/dev/null || true
    else
        gone /rw_data/om/iap2/no_aa_ev || { save_failed; return; }
        rm -f "$IAP2_RUN/aa.no_ev" 2>/dev/null || true
    fi

    # Refresh runtime iap2bt.conf extra.conf tail
    _bconf="/rw_data/om/b/iap2bt.conf"
    if [ -f "$_bconf" ]; then
        _btmp="$_bconf.tmp.$$"
        if awk '/^# --- iap2 extra\.conf/ || /^# Copy as iap2_extra\.conf/{exit} {print}' "$_bconf" > "$_btmp" 2>/dev/null; then
            if [ -f "$_ex" ] && [ -s "$_ex" ]; then
                printf '# --- iap2 extra.conf (runtime, not cached in boot.conf) ---\n' >> "$_btmp"
                cat "$_ex" >> "$_btmp"
            fi
            chmod 600 "$_btmp" 2>/dev/null || true
            chsmack -a '_' "$_btmp" 2>/dev/null || true
            mv -f "$_btmp" "$_bconf" 2>/dev/null || rm -f "$_btmp" 2>/dev/null
        else
            rm -f "$_btmp" 2>/dev/null || true
        fi
    fi
    sync 2>/dev/null || true

    # Hot-restart iap2bt immediately if running and no active CarPlay TCP :7000 (:1B58) session is established
    _reloaded=false
    if pidof iap2bt >/dev/null 2>&1 && [ -x /rw_data/om/b/iap2bt ] && [ -f "$_bconf" ]; then
        _cp_est=0
        if awk 'NR>1 && $4=="01" && substr($2,length($2)-4)==":1B58"{f=1} END{exit !f}' /proc/net/tcp /proc/net/tcp6 2>/dev/null; then
            _cp_est=1
        fi
        if [ "$_cp_est" = "0" ]; then
            for _p in $(pidof iap2bt 2>/dev/null); do kill "$_p" 2>/dev/null || true; done
            sleep 0.2 2>/dev/null || sleep 1
            for _p in $(pidof iap2bt 2>/dev/null); do kill -9 "$_p" 2>/dev/null || true; done
            : > "$IAP2_RUN/state" 2>/dev/null || true
            setsid /rw_data/om/b/iap2bt run "$_bconf" > /rw_data/om/iap2bt.log 2>&1 < /dev/null &
            echo $! > "$IAP2_RUN/pid" 2>/dev/null || true
            _reloaded=true
        fi
    fi

    log "carplay_ev: saved pack=$_new_pack plug=$_new_plug reloaded=$_reloaded"
    if [ "$_reloaded" = "true" ]; then
        printf '{"ok":true,"ev_pack":"%s","ev_plug":"%s","reloaded":true,"message":"%s"}\n' \
            "$_new_pack" "$_new_plug" "$(msg ev_profile_applied "$_pack_lbl" "$_plug_lbl")"
    else
        printf '{"ok":true,"ev_pack":"%s","ev_plug":"%s","reloaded":false,"message":"%s"}\n' \
            "$_new_pack" "$_new_plug" "$(msg ev_profile_saved "$_pack_lbl" "$_plug_lbl")"
    fi
}

cmd_precond_start() {
    require_ev || return
    _h=$(helper_path ioniq-precond.sh)
    res=$(/bin/sh "$_h" start 2>/dev/null) || {
        log "precond start failed: $res"
        printf '{"ok":false,"error":"precond_failed","state":"%s"}\n' "$(jesc "$res")"
        return
    }
    printf '{"ok":true,"running":true,"state":"%s","message":"%s"}\n' "$(jesc "$res")" "$(msg precond_requested_eta)"
}

cmd_precond_stop() {
    _h=$(helper_path ioniq-precond.sh)
    /bin/sh "$_h" stop >/dev/null 2>&1 || true
    printf '{"ok":true,"running":false,"message":"%s"}\n' "$(msg precond_stopped)"
}

cmd_precond_toggle() {
    _h=$(helper_path ioniq-precond.sh)
    _src=${IQ_EXTRA:-bar}
    case "$_src" in bar|star|ui) ;; *) _src="bar" ;; esac
    [ "$(/bin/sh "$_h" state 2>/dev/null)" = "on" ] || require_ev || return
    # Run toggle detached if called from statusbar so popup never stalls HTTP worker
    if [ "$_src" = "bar" ]; then
        if [ "$(/bin/sh "$_h" state 2>/dev/null)" = "on" ]; then
            _next=false
        else
            _next=true
        fi
        run_bg /bin/sh "$_h" toggle bar
        printf '{"ok":true,"running":%s,"message":"Pre-conditioning toggled."}\n' "$_next"
        return
    fi
    res=$(/bin/sh "$_h" toggle "$_src" 2>/dev/null || echo "stopped")
    if [ "$res" = "started" ]; then
        printf '{"ok":true,"running":true,"message":"%s"}\n' "$(msg precond_requested)"
    else
        printf '{"ok":true,"running":false,"message":"%s"}\n' "$(msg precond_stopped)"
    fi
}

cmd_precond_auto() {
    require_ev || return
    _v=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_v" in
        1|on|true)
            mkdir -p "$BASE" "$OM_DIR" 2>/dev/null || true
            printf '1\n' > "$BASE/auto_precond.tmp"
            chmod 644 "$BASE/auto_precond.tmp" 2>/dev/null || true
            chsmack -a '_' "$BASE/auto_precond.tmp" 2>/dev/null || true
            mv -f "$BASE/auto_precond.tmp" "$BASE/auto_precond"
            : > "$OM_DIR/aa-precond.tmp" 2>/dev/null && \
                chmod 644 "$OM_DIR/aa-precond.tmp" 2>/dev/null && \
                { chsmack -a '*' "$OM_DIR/aa-precond.tmp" 2>/dev/null || true; } && \
                mv -f "$OM_DIR/aa-precond.tmp" "$OM_DIR/aa-precond" 2>/dev/null || true
            sync 2>/dev/null || true
            printf '{"ok":true,"auto":true,"message":"%s"}\n' "$(msg precond_auto_on)"
            ;;
        0|off|false)
            gone "$OM_DIR/aa-precond" "$BASE/auto_precond" || { save_failed; return; }
            sync 2>/dev/null || true
            printf '{"ok":true,"auto":false,"message":"%s"}\n' "$(msg precond_auto_off)"
            ;;
        *)
            printf '{"ok":false,"error":"invalid_mode"}\n'
            ;;
    esac
}

cmd_precond_min_soc() {
    require_ev || return
    _v=$(printf '%s' "${IQ_EXTRA:-}" | tr -d '\r\n ')
    case "$_v" in
        ''|*[!0-9]*|0*)
            printf '{"ok":false,"error":"invalid_soc"}\n'
            return
            ;;
    esac
    if [ "$_v" -lt 10 ] || [ "$_v" -gt 50 ]; then
        printf '{"ok":false,"error":"invalid_soc"}\n'
        return
    fi
    mkdir -p "$BASE" "$OM_DIR" 2>/dev/null || true
    printf '%s\n' "$_v" > "$BASE/auto_precond_min_soc.tmp"
    chmod 644 "$BASE/auto_precond_min_soc.tmp" 2>/dev/null || true
    chsmack -a '_' "$BASE/auto_precond_min_soc.tmp" 2>/dev/null || true
    mv -f "$BASE/auto_precond_min_soc.tmp" "$BASE/auto_precond_min_soc"
    printf '%s\n' "$_v" > "$OM_DIR/aa-precond-min-soc.tmp" 2>/dev/null && \
        chmod 644 "$OM_DIR/aa-precond-min-soc.tmp" 2>/dev/null && \
        { chsmack -a '*' "$OM_DIR/aa-precond-min-soc.tmp" 2>/dev/null || true; } && \
        mv -f "$OM_DIR/aa-precond-min-soc.tmp" "$OM_DIR/aa-precond-min-soc" 2>/dev/null || true
    sync 2>/dev/null || true
    printf '{"ok":true,"min_soc":%d,"message":"%s"}\n' "$_v" "$(msg precond_min_soc_set "$_v")"
}

cmd_precond_max_min() {
    require_ev || return
    _v=$(printf '%s' "${IQ_EXTRA:-}" | tr -d '\r\n ')
    case "$_v" in
        30|45|60) ;;
        *)
            printf '{"ok":false,"error":"invalid_max_min"}\n'
            return
            ;;
    esac
    keep "$BASE/precond_max_min" "$_v" || { save_failed; return; }
    chmod 644 "$BASE/precond_max_min" 2>/dev/null || true
    chsmack -a '_' "$BASE/precond_max_min" 2>/dev/null || true
    sync 2>/dev/null || true
    printf '{"ok":true,"max_min":%d,"max_s":%d,"message":"%s"}\n' "$_v" "$((_v * 60))" "$(msg precond_max_min_set "$_v")"
}

cmd_ota_enable() {
    _h=$(helper_path ioniq-ota.sh)
    res=$(/bin/sh "$_h" on 2>/dev/null || echo "armed")
    _t=$(msg ota_blocked)
    [ "$res" = "blocked" ] || _t=$(msg ota_armed)
    printf '{"ok":true,"enabled":true,"state":"%s","message":"%s"}\n' "$(jesc "$res")" "$_t"
}

cmd_ota_disable() {
    _h=$(helper_path ioniq-ota.sh)
    gone "$BASE/ota_block" || { save_failed; return; }
    /bin/sh "$_h" off >/dev/null 2>&1 || true
    printf '{"ok":true,"enabled":false,"message":"%s"}\n' "$(msg ota_unblocked)"
}

cmd_starkey_mode() {
    _h=$(helper_path ioniq-starkey.sh)
    _m=${IQ_EXTRA:-off}
    case "$_m" in
        control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script|off) ;;
        *) printf '{"ok":false,"error":"invalid_mode","message":"Invalid Star button mode."}\n'; return ;;
    esac
    [ "$_m" != "precond" ] || require_ev || return
    [ "$_m" != off ] || gone "$BASE/starkey_mode" || { save_failed; return; }
    /bin/sh "$_h" "$_m" >/dev/null 2>&1 || true
    case "$_m" in
        control)            printf '{"ok":true,"mode":"control","message":"%s"}\n' "$(msg star_control)" ;;
        carplay)            printf '{"ok":true,"mode":"carplay","message":"%s"}\n' "$(msg star_carplay)" ;;
        carplay_home)       printf '{"ok":true,"mode":"carplay_home","message":"%s"}\n' "$(msg star_carplay_home)" ;;
        carplay_maps)       printf '{"ok":true,"mode":"carplay_maps","message":"%s"}\n' "$(msg star_carplay_maps)" ;;
        carplay_music)      printf '{"ok":true,"mode":"carplay_music","message":"%s"}\n' "$(msg star_carplay_music)" ;;
        carplay_nowplaying) printf '{"ok":true,"mode":"carplay_nowplaying","message":"%s"}\n' "$(msg star_carplay_nowplaying)" ;;
        carplay_next)       printf '{"ok":true,"mode":"carplay_next","message":"%s"}\n' "$(msg star_carplay_next)" ;;
        climate)            printf '{"ok":true,"mode":"climate","message":"%s"}\n' "$(msg star_climate)" ;;
        precond)            printf '{"ok":true,"mode":"precond","message":"%s"}\n' "$(msg star_precond)" ;;
        sli)                printf '{"ok":true,"mode":"sli","message":"%s"}\n' "$(msg star_sli)" ;;
        script)             printf '{"ok":true,"mode":"script","message":"%s"}\n' "$(msg star_script)" ;;
        *)                  printf '{"ok":true,"mode":"off","message":"%s"}\n' "$(msg star_off)" ;;
    esac
}

cmd_starkey_toggle() {
    _h=$(helper_path ioniq-starkey.sh)
    case "${IQ_EXTRA:-}" in
        on)  /bin/sh "$_h" toggle on >/dev/null 2>&1; printf '{"ok":true,"toggle":true,"message":"%s"}\n' "$(msg star_toggle_on)" ;;
        off) gone "$BASE/star_toggle" || { save_failed; return; }; /bin/sh "$_h" toggle off >/dev/null 2>&1; printf '{"ok":true,"toggle":false,"message":"%s"}\n' "$(msg star_toggle_off)" ;;
        *)   printf '{"ok":false,"error":"invalid_mode"}\n' ;;
    esac
}

cmd_wheelkey_mode() {
    _h=$(helper_path ioniq-starkey.sh)
    _m=${IQ_EXTRA:-off}
    case "$_m" in
        control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script|off) ;;
        *) printf '{"ok":false,"error":"invalid_mode","message":"Invalid steering-wheel Star mode."}\n'; return ;;
    esac
    [ "$_m" != "precond" ] || require_ev || return
    [ "$_m" != off ] || gone "$BASE/wheelkey_mode" || { save_failed; return; }
    /bin/sh "$_h" wheel "$_m" >/dev/null 2>&1 || true
    case "$_m" in
        control)            printf '{"ok":true,"wheel_mode":"control","message":"%s"}\n' "$(msg wheel_control)" ;;
        carplay)            printf '{"ok":true,"wheel_mode":"carplay","message":"%s"}\n' "$(msg wheel_carplay)" ;;
        carplay_home)       printf '{"ok":true,"wheel_mode":"carplay_home","message":"%s"}\n' "$(msg wheel_carplay_home)" ;;
        carplay_maps)       printf '{"ok":true,"wheel_mode":"carplay_maps","message":"%s"}\n' "$(msg wheel_carplay_maps)" ;;
        carplay_music)      printf '{"ok":true,"wheel_mode":"carplay_music","message":"%s"}\n' "$(msg wheel_carplay_music)" ;;
        carplay_nowplaying) printf '{"ok":true,"wheel_mode":"carplay_nowplaying","message":"%s"}\n' "$(msg wheel_carplay_nowplaying)" ;;
        carplay_next)       printf '{"ok":true,"wheel_mode":"carplay_next","message":"%s"}\n' "$(msg wheel_carplay_next)" ;;
        climate)            printf '{"ok":true,"wheel_mode":"climate","message":"%s"}\n' "$(msg wheel_climate)" ;;
        precond)            printf '{"ok":true,"wheel_mode":"precond","message":"%s"}\n' "$(msg wheel_precond)" ;;
        sli)                printf '{"ok":true,"wheel_mode":"sli","message":"%s"}\n' "$(msg wheel_sli)" ;;
        script)             printf '{"ok":true,"wheel_mode":"script","message":"%s"}\n' "$(msg wheel_script)" ;;
        *)                  printf '{"ok":true,"wheel_mode":"off","message":"%s"}\n' "$(msg wheel_off)" ;;
    esac
}

cmd_mapkey_mode() {
    _h=$(helper_path ioniq-starkey.sh)
    _m=${IQ_EXTRA:-off}
    case "$_m" in
        control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script|off) ;;
        *) printf '{"ok":false,"error":"invalid_mode","message":"Invalid MAP button mode."}\n'; return ;;
    esac
    [ "$_m" != "precond" ] || require_ev || return
    [ "$_m" != off ] || gone "$BASE/mapkey_mode" || { save_failed; return; }
    /bin/sh "$_h" map "$_m" >/dev/null 2>&1 || true
    case "$_m" in
        control)            printf '{"ok":true,"map_mode":"control","message":"%s"}\n' "$(msg mapkey_control)" ;;
        carplay)            printf '{"ok":true,"map_mode":"carplay","message":"%s"}\n' "$(msg mapkey_carplay)" ;;
        carplay_home)       printf '{"ok":true,"map_mode":"carplay_home","message":"%s"}\n' "$(msg mapkey_carplay_home)" ;;
        carplay_maps)       printf '{"ok":true,"map_mode":"carplay_maps","message":"%s"}\n' "$(msg mapkey_carplay_maps)" ;;
        carplay_music)      printf '{"ok":true,"map_mode":"carplay_music","message":"%s"}\n' "$(msg mapkey_carplay_music)" ;;
        carplay_nowplaying) printf '{"ok":true,"map_mode":"carplay_nowplaying","message":"%s"}\n' "$(msg mapkey_carplay_nowplaying)" ;;
        carplay_next)       printf '{"ok":true,"map_mode":"carplay_next","message":"%s"}\n' "$(msg mapkey_carplay_next)" ;;
        climate)            printf '{"ok":true,"map_mode":"climate","message":"%s"}\n' "$(msg mapkey_climate)" ;;
        precond)            printf '{"ok":true,"map_mode":"precond","message":"%s"}\n' "$(msg mapkey_precond)" ;;
        sli)                printf '{"ok":true,"map_mode":"sli","message":"%s"}\n' "$(msg mapkey_sli)" ;;
        script)             printf '{"ok":true,"map_mode":"script","message":"%s"}\n' "$(msg mapkey_script)" ;;
        *)                  printf '{"ok":true,"map_mode":"off","message":"%s"}\n' "$(msg mapkey_off)" ;;
    esac
}

cmd_navkey_mode() {
    _h=$(helper_path ioniq-starkey.sh)
    _m=${IQ_EXTRA:-off}
    case "$_m" in
        control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script|off) ;;
        *) printf '{"ok":false,"error":"invalid_mode","message":"Invalid NAV button mode."}\n'; return ;;
    esac
    [ "$_m" != "precond" ] || require_ev || return
    [ "$_m" != off ] || gone "$BASE/navkey_mode" || { save_failed; return; }
    /bin/sh "$_h" nav "$_m" >/dev/null 2>&1 || true
    case "$_m" in
        control)            printf '{"ok":true,"nav_mode":"control","message":"%s"}\n' "$(msg navkey_control)" ;;
        carplay)            printf '{"ok":true,"nav_mode":"carplay","message":"%s"}\n' "$(msg navkey_carplay)" ;;
        carplay_home)       printf '{"ok":true,"nav_mode":"carplay_home","message":"%s"}\n' "$(msg navkey_carplay_home)" ;;
        carplay_maps)       printf '{"ok":true,"nav_mode":"carplay_maps","message":"%s"}\n' "$(msg navkey_carplay_maps)" ;;
        carplay_music)      printf '{"ok":true,"nav_mode":"carplay_music","message":"%s"}\n' "$(msg navkey_carplay_music)" ;;
        carplay_nowplaying) printf '{"ok":true,"nav_mode":"carplay_nowplaying","message":"%s"}\n' "$(msg navkey_carplay_nowplaying)" ;;
        carplay_next)       printf '{"ok":true,"nav_mode":"carplay_next","message":"%s"}\n' "$(msg navkey_carplay_next)" ;;
        climate)            printf '{"ok":true,"nav_mode":"climate","message":"%s"}\n' "$(msg navkey_climate)" ;;
        precond)            printf '{"ok":true,"nav_mode":"precond","message":"%s"}\n' "$(msg navkey_precond)" ;;
        sli)                printf '{"ok":true,"nav_mode":"sli","message":"%s"}\n' "$(msg navkey_sli)" ;;
        script)             printf '{"ok":true,"nav_mode":"script","message":"%s"}\n' "$(msg navkey_script)" ;;
        *)                  printf '{"ok":true,"nav_mode":"off","message":"%s"}\n' "$(msg navkey_off)" ;;
    esac
}

cmd_mediakey_mode() {
    _h=$(helper_path ioniq-starkey.sh)
    _m=${IQ_EXTRA:-off}
    case "$_m" in
        control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script|off) ;;
        *) printf '{"ok":false,"error":"invalid_mode","message":"Invalid MEDIA button mode."}\n'; return ;;
    esac
    [ "$_m" != "precond" ] || require_ev || return
    [ "$_m" != off ] || gone "$BASE/mediakey_mode" || { save_failed; return; }
    /bin/sh "$_h" media "$_m" >/dev/null 2>&1 || true
    case "$_m" in
        control)            printf '{"ok":true,"media_mode":"control","message":"%s"}\n' "$(msg mediakey_control)" ;;
        carplay)            printf '{"ok":true,"media_mode":"carplay","message":"%s"}\n' "$(msg mediakey_carplay)" ;;
        carplay_home)       printf '{"ok":true,"media_mode":"carplay_home","message":"%s"}\n' "$(msg mediakey_carplay_home)" ;;
        carplay_maps)       printf '{"ok":true,"media_mode":"carplay_maps","message":"%s"}\n' "$(msg mediakey_carplay_maps)" ;;
        carplay_music)      printf '{"ok":true,"media_mode":"carplay_music","message":"%s"}\n' "$(msg mediakey_carplay_music)" ;;
        carplay_nowplaying) printf '{"ok":true,"media_mode":"carplay_nowplaying","message":"%s"}\n' "$(msg mediakey_carplay_nowplaying)" ;;
        carplay_next)       printf '{"ok":true,"media_mode":"carplay_next","message":"%s"}\n' "$(msg mediakey_carplay_next)" ;;
        climate)            printf '{"ok":true,"media_mode":"climate","message":"%s"}\n' "$(msg mediakey_climate)" ;;
        precond)            printf '{"ok":true,"media_mode":"precond","message":"%s"}\n' "$(msg mediakey_precond)" ;;
        sli)                printf '{"ok":true,"media_mode":"sli","message":"%s"}\n' "$(msg mediakey_sli)" ;;
        script)             printf '{"ok":true,"media_mode":"script","message":"%s"}\n' "$(msg mediakey_script)" ;;
        *)                  printf '{"ok":true,"media_mode":"off","message":"%s"}\n' "$(msg mediakey_off)" ;;
    esac
}

cmd_modekey_mode() {
    _h=$(helper_path ioniq-starkey.sh)
    _m=${IQ_EXTRA:-off}
    case "$_m" in
        control|carplay|carplay_home|carplay_maps|carplay_music|carplay_nowplaying|carplay_next|climate|precond|sli|script|off) ;;
        *) printf '{"ok":false,"error":"invalid_mode","message":"Invalid steering-wheel MODE button mode."}\n'; return ;;
    esac
    [ "$_m" != "precond" ] || require_ev || return
    [ "$_m" != off ] || gone "$BASE/modekey_mode" || { save_failed; return; }
    /bin/sh "$_h" mode "$_m" >/dev/null 2>&1 || true
    case "$_m" in
        control)            printf '{"ok":true,"mode_mode":"control","message":"%s"}\n' "$(msg modekey_control)" ;;
        carplay)            printf '{"ok":true,"mode_mode":"carplay","message":"%s"}\n' "$(msg modekey_carplay)" ;;
        carplay_home)       printf '{"ok":true,"mode_mode":"carplay_home","message":"%s"}\n' "$(msg modekey_carplay_home)" ;;
        carplay_maps)       printf '{"ok":true,"mode_mode":"carplay_maps","message":"%s"}\n' "$(msg modekey_carplay_maps)" ;;
        carplay_music)      printf '{"ok":true,"mode_mode":"carplay_music","message":"%s"}\n' "$(msg modekey_carplay_music)" ;;
        carplay_nowplaying) printf '{"ok":true,"mode_mode":"carplay_nowplaying","message":"%s"}\n' "$(msg modekey_carplay_nowplaying)" ;;
        carplay_next)       printf '{"ok":true,"mode_mode":"carplay_next","message":"%s"}\n' "$(msg modekey_carplay_next)" ;;
        climate)            printf '{"ok":true,"mode_mode":"climate","message":"%s"}\n' "$(msg modekey_climate)" ;;
        precond)            printf '{"ok":true,"mode_mode":"precond","message":"%s"}\n' "$(msg modekey_precond)" ;;
        sli)                printf '{"ok":true,"mode_mode":"sli","message":"%s"}\n' "$(msg modekey_sli)" ;;
        script)             printf '{"ok":true,"mode_mode":"script","message":"%s"}\n' "$(msg modekey_script)" ;;
        *)                  printf '{"ok":true,"mode_mode":"off","message":"%s"}\n' "$(msg modekey_off)" ;;
    esac
}

cmd_swrc_swap() {
    _h=$(helper_path ioniq-starkey.sh)
    case "${IQ_EXTRA:-}" in
        on)  /bin/sh "$_h" swrc_swap on >/dev/null 2>&1; printf '{"ok":true,"swrc_swap":true,"message":"%s"}\n' "$(msg swrc_swap_on)" ;;
        # addioCable has switches of its own on the stick for this and for tbt_onboard, and either one is enough
        off) gone "$BASE/swrc_swap" && gone "$ADDIO_SWRC_SWAP" || { save_failed; return; }; /bin/sh "$_h" swrc_swap off >/dev/null 2>&1; printf '{"ok":true,"swrc_swap":false,"message":"%s"}\n' "$(msg swrc_swap_off)" ;;
        *)   printf '{"ok":false,"error":"invalid_mode"}\n' ;;
    esac
}

ADDIO_DUAL_NAV=${IONIQAPP_ADDIO_DUAL_NAV:-/rw_data/om/iap2/dual_nav}
ADDIO_SWRC_SWAP=${IONIQAPP_ADDIO_SWRC_SWAP:-/rw_data/om/iap2/swrc_swap}
ADDIO_TBT_ONBOARD=${IONIQAPP_ADDIO_TBT_ONBOARD:-/rw_data/om/iap2/tbt_onboard}
sync_nav_flags() {
    _ir=${IONIQAPP_IAP2_RUN:-/run/iap2bt}
    mkdir -p "$_ir" 2>/dev/null || true
    chmod 777 "$_ir" 2>/dev/null || true
    chsmack -a '*' "$_ir" 2>/dev/null || true
    if [ -f "$BASE/dual_nav" ] || [ -f "$ADDIO_DUAL_NAV" ]; then
        if printf '1\n' > "$_ir/cpaac.dual_nav.tmp" 2>/dev/null; then
            chmod 644 "$_ir/cpaac.dual_nav.tmp" 2>/dev/null || true
            chsmack -a '*' "$_ir/cpaac.dual_nav.tmp" 2>/dev/null || true
            mv -f "$_ir/cpaac.dual_nav.tmp" "$_ir/cpaac.dual_nav" 2>/dev/null || true
        fi
    else
        rm -f "$_ir/cpaac.dual_nav" 2>/dev/null || true
    fi
    if [ -f "$BASE/tbt_onboard" ] || [ -f "$ADDIO_TBT_ONBOARD" ]; then
        if printf '1\n' > "$_ir/tbt_onboard.tmp" 2>/dev/null; then
            chmod 644 "$_ir/tbt_onboard.tmp" 2>/dev/null || true
            chsmack -a '*' "$_ir/tbt_onboard.tmp" 2>/dev/null || true
            mv -f "$_ir/tbt_onboard.tmp" "$_ir/tbt_onboard" 2>/dev/null || true
        fi
    else
        rm -f "$_ir/tbt_onboard" 2>/dev/null || true
    fi
}

cmd_dual_nav() {
    case "${IQ_EXTRA:-}" in
        on)
            mkdir -p "$BASE" 2>/dev/null || true
            printf '1\n' > "$BASE/dual_nav.tmp"
            chmod 644 "$BASE/dual_nav.tmp" 2>/dev/null || true
            chsmack -a '_' "$BASE/dual_nav.tmp" 2>/dev/null || true
            mv -f "$BASE/dual_nav.tmp" "$BASE/dual_nav"
            sync_nav_flags
            sync 2>/dev/null || true
            printf '{"ok":true,"dual_nav":true,"message":"%s"}\n' "$(msg dual_nav_on)"
            ;;
        off)
            # addioCable has a switch of its own (dual-nav-on on the stick), and either one is enough
            gone "$BASE/dual_nav" && gone "$ADDIO_DUAL_NAV" || { save_failed; return; }
            sync_nav_flags
            sync 2>/dev/null || true
            printf '{"ok":true,"dual_nav":false,"message":"%s"}\n' "$(msg dual_nav_off)"
            ;;
        *)
            printf '{"ok":false,"error":"invalid_mode"}\n'
            ;;
    esac
}

cmd_tbt_source() {
    case "${IQ_EXTRA:-}" in
        onboard|on)
            mkdir -p "$BASE" 2>/dev/null || true
            printf '1\n' > "$BASE/tbt_onboard.tmp"
            chmod 644 "$BASE/tbt_onboard.tmp" 2>/dev/null || true
            chsmack -a '_' "$BASE/tbt_onboard.tmp" 2>/dev/null || true
            mv -f "$BASE/tbt_onboard.tmp" "$BASE/tbt_onboard"
            sync_nav_flags
            sync 2>/dev/null || true
            printf '{"ok":true,"tbt_onboard":true,"message":"%s"}\n' "$(msg tbt_source_onboard)"
            ;;
        phone|off)
            gone "$BASE/tbt_onboard" && gone "$ADDIO_TBT_ONBOARD" || { save_failed; return; }
            sync_nav_flags
            sync 2>/dev/null || true
            printf '{"ok":true,"tbt_onboard":false,"message":"%s"}\n' "$(msg tbt_source_phone)"
            ;;
        *)
            printf '{"ok":false,"error":"invalid_mode"}\n'
            ;;
    esac
}

parse_aa_dpi_val() {
    _v=$(printf '%s' "${1:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_v" in
        0|stock) echo 0; return 0 ;;
        ''|*[!0-9]*|0*) return 1 ;;
    esac
    if [ "$_v" -ge 80 ] && [ "$_v" -le 400 ]; then
        echo "$_v"
        return 0
    fi
    return 1
}

read_aa_dpi() {
    _d=""
    if [ -r "$BASE/aa_dpi" ]; then
        read_token "$BASE/aa_dpi" _raw
        if _d=$(parse_aa_dpi_val "$_raw"); then
            echo "$_d"
            return 0
        fi
    fi
    if [ -r "$IAP2_RUN/aa.dpi" ]; then
        read_token "$IAP2_RUN/aa.dpi" _raw
        if _d=$(parse_aa_dpi_val "$_raw"); then
            echo "$_d"
            return 0
        fi
    fi
    if [ -r "$OM_IAP2_DIR/aa_dpi" ]; then
        read_token "$OM_IAP2_DIR/aa_dpi" _raw
        if _d=$(parse_aa_dpi_val "$_raw"); then
            echo "$_d"
            return 0
        fi
    fi
    if [ -r "$OM_IAP2_DIR/display.conf" ]; then
        _raw=$(sed -n 's/^[[:space:]]*aa_dpi=[[:space:]]*//p' "$OM_IAP2_DIR/display.conf" 2>/dev/null | tr -d '\r\n ' | tail -n 1)
        if _d=$(parse_aa_dpi_val "$_raw"); then
            echo "$_d"
            return 0
        fi
    fi
    echo 0
}

cmd_aa_dpi() {
    if ! _dpi=$(parse_aa_dpi_val "${IQ_EXTRA:-}"); then
        printf '{"ok":false,"error":"invalid_dpi","message":"Invalid Android Auto DPI (use 0 or 80..400)."}\n'
        return
    fi
    _prev=$(read_aa_dpi)
    _has_dc=0
    if [ -r "$OM_IAP2_DIR/display.conf" ] && grep -q '^[[:space:]]*aa_dpi=' "$OM_IAP2_DIR/display.conf" 2>/dev/null; then
        _has_dc=1
    fi
    if [ "$_dpi" = "0" ]; then
        if [ "$_has_dc" = "1" ]; then
            mkdir -p "$BASE" 2>/dev/null || true
            printf '0\n' > "$BASE/aa_dpi.tmp"
            chmod 644 "$BASE/aa_dpi.tmp" 2>/dev/null || true
            chsmack -a '_' "$BASE/aa_dpi.tmp" 2>/dev/null || true
            mv -f "$BASE/aa_dpi.tmp" "$BASE/aa_dpi"
            rm -f "$OM_IAP2_DIR/aa_dpi" 2>/dev/null || true
            if [ -d "$IAP2_RUN" ]; then
                printf '0\n' > "$IAP2_RUN/aa.dpi.tmp" 2>/dev/null && \
                    chmod 644 "$IAP2_RUN/aa.dpi.tmp" 2>/dev/null && \
                    { chsmack -a '*' "$IAP2_RUN/aa.dpi.tmp" 2>/dev/null || true; } && \
                    mv -f "$IAP2_RUN/aa.dpi.tmp" "$IAP2_RUN/aa.dpi" 2>/dev/null || true
            fi
        else
            gone "$OM_IAP2_DIR/aa_dpi" "$BASE/aa_dpi" "$IAP2_RUN/aa.dpi" || { save_failed; return; }
        fi
    else
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_dpi" > "$BASE/aa_dpi.tmp"
        chmod 644 "$BASE/aa_dpi.tmp" 2>/dev/null || true
        chsmack -a '_' "$BASE/aa_dpi.tmp" 2>/dev/null || true
        mv -f "$BASE/aa_dpi.tmp" "$BASE/aa_dpi"
        if [ -d "$OM_IAP2_DIR" ]; then
            printf '%s\n' "$_dpi" > "$OM_IAP2_DIR/aa_dpi.tmp" 2>/dev/null && \
                chmod 644 "$OM_IAP2_DIR/aa_dpi.tmp" 2>/dev/null && \
                { chsmack -a '*' "$OM_IAP2_DIR/aa_dpi.tmp" 2>/dev/null || true; } && \
                mv -f "$OM_IAP2_DIR/aa_dpi.tmp" "$OM_IAP2_DIR/aa_dpi" 2>/dev/null || true
        fi
        if [ -d "$IAP2_RUN" ]; then
            printf '%s\n' "$_dpi" > "$IAP2_RUN/aa.dpi.tmp" 2>/dev/null && \
                chmod 644 "$IAP2_RUN/aa.dpi.tmp" 2>/dev/null && \
                { chsmack -a '*' "$IAP2_RUN/aa.dpi.tmp" 2>/dev/null || true; } && \
                mv -f "$IAP2_RUN/aa.dpi.tmp" "$IAP2_RUN/aa.dpi" 2>/dev/null || true
        fi
    fi
    if [ "$_dpi" != "$_prev" ] && [ -d "$IAP2_RUN" ]; then
        : > "$IAP2_RUN/aa.reconn" 2>/dev/null || true
        chmod 644 "$IAP2_RUN/aa.reconn" 2>/dev/null || true
        chsmack -a '*' "$IAP2_RUN/aa.reconn" 2>/dev/null || true
    fi
    sync 2>/dev/null || true
    if [ "$_dpi" = "0" ]; then
        printf '{"ok":true,"aa_dpi":0,"message":"%s"}\n' "$(msg aa_dpi_stock)"
    else
        printf '{"ok":true,"aa_dpi":%d,"message":"%s"}\n' "$_dpi" "$(msg aa_dpi_set "$_dpi")"
    fi
}

# Into _rb: what an answer adds when the change only works after a restart of the screen, so that the page can ask
reboot_hint() { # reboot_hint FLAG
    _rb=""
    [ ! -f "$RUNDIR/$1" ] || _rb=',"reboot":true'
}

cmd_sli_mode() {
    _h=$(helper_path ioniq-sli.sh)
    _m=${IQ_EXTRA:-off}
    case "$_m" in
        can) _m="can4ae" ;;
    esac
    case "$_m" in
        off|oem|mute2s|can4ae) ;;
        *) printf '{"ok":false,"error":"invalid_mode","message":"Invalid SLI mode."}\n'; return ;;
    esac
    [ "$_m" != off ] || gone "$BASE/sli_mode" || { save_failed; return; }
    /bin/sh "$_h" "$_m" >/dev/null 2>&1 || true
    reboot_hint sli.boot
    case "$_m" in
        oem)    printf '{"ok":true,"mode":"oem"%s,"message":"%s"}\n' "$_rb" "$(msg sli_oem)" ;;
        mute2s) printf '{"ok":true,"mode":"mute2s","message":"%s"}\n' "$(msg sli_mute2s)" ;;
        can4ae) printf '{"ok":true,"mode":"can4ae"%s,"message":"%s"}\n' "$_rb" "$(msg sli_can4ae)" ;;
        *)      printf '{"ok":true,"mode":"off","message":"%s"}\n' "$(msg sli_off)" ;;
    esac
}

trigger_result() {  # what the helper said, message when it was sent, message when it is switched off
    case "$1" in
        ok:needs_reboot) printf '{"ok":true,"result":"%s","message":"%s"}\n' "$1" "$(msg trigger_needs_reboot)" ;;
        ok*) printf '{"ok":true,"result":"%s","message":"%s"}\n' "$(jesc "$1")" "$2" ;;
        off) printf '{"ok":false,"error":"off","result":"off","message":"%s"}\n' "$3" ;;
        *)   printf '{"ok":false,"error":"not_sent","result":"%s","message":"%s"}\n' "$(jesc "${1:-err}")" "$(msg trigger_not_sent)" ;;
    esac
}

cmd_sli_trigger() {
    _h=$(helper_path ioniq-sli.sh)
    trigger_result "$(/bin/sh "$_h" trigger 2>/dev/null || true)" "$(msg sli_sent)" "$(msg sli_trigger_off)"
}

cmd_faw_set() {
    _h=$(helper_path ioniq-sli.sh)
    _v=${IQ_EXTRA:-off}
    case "$_v" in
        on|1|true)
            /bin/sh "$_h" faw_on >/dev/null 2>&1 || true
            printf '{"ok":true,"enabled":true,"message":"%s"}\n' "$(msg faw_on)"
            ;;
        off|0|false)
            gone "$BASE/faw_off" || { save_failed; return; }
            /bin/sh "$_h" faw_off >/dev/null 2>&1 || true
            printf '{"ok":true,"enabled":false,"message":"%s"}\n' "$(msg faw_off)"
            ;;
        *)
            printf '{"ok":false,"error":"invalid_faw","message":"%s"}\n' "$(msg faw_invalid)"
            ;;
    esac
}

cmd_faw_trigger() {
    _h=$(helper_path ioniq-sli.sh)
    trigger_result "$(/bin/sh "$_h" faw_trigger --force 2>/dev/null || true)" "$(msg faw_sent)" "$(msg faw_off)"
}

cmd_lka_set() {
    _h=$(helper_path ioniq-sli.sh)
    _m=$(printf '%s' "${IQ_EXTRA:-off}" | tr -d '\r\n ' | tr 'A-Z' 'a-z')
    case "$_m" in
        off|warn|disable) ;;
        *) printf '{"ok":false,"error":"invalid_lka","message":"%s"}\n' "$(msg lka_invalid)"; return ;;
    esac

    _prev="off"
    if [ -r "$BASE/lka_mode" ]; then
        read_token "$BASE/lka_mode" _prev
    fi
    case "$_prev" in warn|disable) ;; *) _prev="off" ;; esac
    _lnew=""
    [ "$_prev" != "off" ] || _lnew="new"

    if [ "$_m" = "off" ]; then
        gone "$BASE/lka_mode" || { save_failed; return; }
    else
        keep "$BASE/lka_mode" "$_m" || { save_failed; return; }
    fi
    /bin/sh "$_h" lka_config "$_m" $_lnew >/dev/null 2>&1 || true
    reboot_hint lka.boot
    case "$_m" in
        warn)    _msg=$(msg lka_warn) ;;
        disable) _msg=$(msg lka_disable) ;;
        *)       _msg=$(msg lka_off) ;;
    esac
    log "lka_set: mode=$_m"
    printf '{"ok":true,"mode":"%s"%s,"message":"%s"}\n' "$_m" "$_rb" "$_msg"
}

cmd_lka_trigger() {
    _h=$(helper_path ioniq-sli.sh)
    trigger_result "$(/bin/sh "$_h" lka_trigger 2>/dev/null || true)" "$(msg lka_sent)" "$(msg lka_trigger_off)"
}

cmd_hud_set() {
    _h=$(helper_path ioniq-sli.sh)
    _raw=$(printf '%s' "${IQ_EXTRA:-}" | tr -d '\r\n ')
    if [ -z "$_raw" ]; then
        printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"
        return
    fi

    _hm=""
    if [ -r "$BASE/hud_mode" ]; then
        read_token "$BASE/hud_mode" _hm
    fi
    case "$_hm" in cluster|daynight) ;; *) _hm="off" ;; esac
    _hnew=""
    [ "$_hm" != "off" ] || _hnew="new"

    _ho=0
    if [ -r "$BASE/hud_offset" ]; then
        read_token "$BASE/hud_offset" _ho
    fi
    case "$_ho" in -5|-4|-3|-2|-1|0|1|2|3|4|5) ;; *) _ho=0 ;; esac

    _hd=16
    if [ -r "$BASE/hud_day" ]; then
        read_token "$BASE/hud_day" _hd
    fi
    case "$_hd" in ''|*[!0-9]*) _hd=16 ;; *) [ "$_hd" -ge 1 ] && [ "$_hd" -le 20 ] || _hd=16 ;; esac

    _hn=6
    if [ -r "$BASE/hud_night" ]; then
        read_token "$BASE/hud_night" _hn
    fi
    case "$_hn" in ''|*[!0-9]*) _hn=6 ;; *) [ "$_hn" -ge 1 ] && [ "$_hn" -le 20 ] || _hn=6 ;; esac

    _has_off=0; _has_day=0; _has_night=0; _has_mode=0
    _oifs=$IFS
    IFS=','
    for _tok in $_raw; do
        [ -n "$_tok" ] || continue
        case "$_tok" in
            off|cluster|daynight)
                _hm="$_tok"; _has_mode=1 ;;
            mode:*|mode=*)
                _v=${_tok#mode?}; _v=$(printf '%s' "$_v" | tr 'A-Z' 'a-z')
                case "$_v" in
                    off|cluster|daynight) _hm="$_v"; _has_mode=1 ;;
                    *) IFS=$_oifs; printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"; return ;;
                esac ;;
            offset:*|offset=*)
                _v=${_tok#offset?}; _v=$(printf '%s' "$_v" | tr -d '+')
                case "$_v" in
                    -5|-4|-3|-2|-1|0|1|2|3|4|5) _ho="$_v"; _has_off=1 ;;
                    *) IFS=$_oifs; printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"; return ;;
                esac ;;
            day:*|day=*)
                _v=${_tok#day?}
                case "$_v" in
                    ''|*[!0-9]*) IFS=$_oifs; printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"; return ;;
                    *)
                        if [ "$_v" -lt 1 ] || [ "$_v" -gt 20 ]; then
                            IFS=$_oifs; printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"; return
                        fi
                        _hd="$_v"; _has_day=1 ;;
                esac ;;
            night:*|night=*)
                _v=${_tok#night?}
                case "$_v" in
                    ''|*[!0-9]*) IFS=$_oifs; printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"; return ;;
                    *)
                        if [ "$_v" -lt 1 ] || [ "$_v" -gt 20 ]; then
                            IFS=$_oifs; printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"; return
                        fi
                        _hn="$_v"; _has_night=1 ;;
                esac ;;
            *)
                IFS=$_oifs
                printf '{"ok":false,"error":"invalid_hud","message":"%s"}\n' "$(msg hud_invalid)"
                return ;;
        esac
    done
    IFS=$_oifs

    if [ "$_has_mode" = "1" ]; then
        if [ "$_hm" = "off" ]; then
            gone "$BASE/hud_mode" || { save_failed; return; }
        else
            keep "$BASE/hud_mode" "$_hm" || { save_failed; return; }
        fi
    fi
    if [ "$_has_off" = "1" ]; then
        keep "$BASE/hud_offset" "$_ho" || { save_failed; return; }
    fi
    if [ "$_has_day" = "1" ]; then
        keep "$BASE/hud_day" "$_hd" || { save_failed; return; }
    fi
    if [ "$_has_night" = "1" ]; then
        keep "$BASE/hud_night" "$_hn" || { save_failed; return; }
    fi

    /bin/sh "$_h" hud_apply $_hnew >/dev/null 2>&1 || true
    reboot_hint hud.boot
    case "$_hm" in
        cluster)  _m=$(msg hud_cluster) ;;
        daynight) _m=$(msg hud_daynight) ;;
        *)        _m=$(msg hud_off) ;;
    esac
    log "hud_set: mode=$_hm offset=$_ho day=$_hd night=$_hn"
    printf '{"ok":true,"mode":"%s","offset":%d,"day":%d,"night":%d%s,"message":"%s"}\n' \
        "$_hm" "$_ho" "$_hd" "$_hn" "$_rb" "$_m"
}

cmd_hud_trigger() {
    _h=$(helper_path ioniq-sli.sh)
    trigger_result "$(/bin/sh "$_h" hud_trigger 2>/dev/null || true)" "$(msg hud_sent)" "$(msg hud_off)"
}

cmd_autoheat_set() {
    _h=$(helper_path ioniq-autoheat.sh)
    _raw=${IQ_EXTRA:-}
    if [ -z "$_raw" ]; then
        printf '{"ok":false,"error":"invalid_autoheat","message":"%s"}\n' "$(msg autoheat_invalid)"
        return
    fi
    _res=$(/bin/sh "$_h" set "$_raw" 2>/dev/null || echo "err:invalid")
    case "$_res" in
        '{'*'}')
            log "autoheat_set: $_raw -> $_res"
            case "$_res" in
                *'"enabled":true'*)
                    printf '{"ok":true,"autoheat":%s,"message":"%s"}\n' "$_res" "$(msg autoheat_saved)" ;;
                *)
                    printf '{"ok":true,"autoheat":%s,"message":"%s"}\n' "$_res" "$(msg autoheat_off)" ;;
            esac
            ;;
        *)
            printf '{"ok":false,"error":"invalid_autoheat","message":"%s"}\n' "$(msg autoheat_invalid)"
            ;;
    esac
}

cmd_autoheat_trigger() {
    _h=$(helper_path ioniq-autoheat.sh)
    _res=$(/bin/sh "$_h" trigger 2>/dev/null | head -n 1 | tr -d '\r\n')
    [ -n "$_res" ] || _res="err"
    log "autoheat_trigger: $_res"
    case "$_res" in
        err*)
            printf '{"ok":false,"error":"autoheat_failed","result":"%s","message":"%s"}\n' "$(jesc "$_res")" "$(msg autoheat_test_failed "$(jesc "$_res")")"
            ;;
        *)
            printf '{"ok":true,"result":"%s","message":"%s"}\n' "$(jesc "$_res")" "$(msg autoheat_tested "$(jesc "$_res")")"
            ;;
    esac
}

cmd_rclimate_set() {
    _h=$(helper_path ioniq-rclimate.sh)
    _raw=${IQ_EXTRA:-}
    if [ -z "$_raw" ]; then
        printf '{"ok":false,"error":"invalid_rclimate","message":"%s"}\n' "$(msg rclimate_invalid)"
        return
    fi
    case "$_raw" in
        *min_min=*|*max_min=*|*extend=1*|*extend=2*)
            require_ev || return
            ;;
    esac
    _res=$(/bin/sh "$_h" set "$_raw" 2>/dev/null || echo "err:invalid")
    case "$_res" in
        '{'*'}')
            log "rclimate_set: $_raw -> $_res"
            printf '{"ok":true,"rclimate":%s,"message":"%s"}\n' "$_res" "$(msg rclimate_saved)"
            ;;
        *)
            printf '{"ok":false,"error":"invalid_rclimate","message":"%s"}\n' "$(msg rclimate_invalid)"
            ;;
    esac
}

cmd_rclimate_seats() {
    _h=$(helper_path ioniq-rclimate.sh)
    _lvl=$(printf '%s' "${IQ_EXTRA:-off}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_lvl" in
        off|auto|6|7|8) ;;
        *) printf '{"ok":false,"error":"invalid_level","message":"Invalid seat level."}\n'; return ;;
    esac
    /bin/sh "$_h" seats "$_lvl" >/dev/null 2>&1 || true
    case "$_lvl" in
        auto) printf '{"ok":true,"seats":"auto","seats_heat":"auto","message":"%s"}\n' "$(msg rclimate_saved)" ;;
        6) printf '{"ok":true,"seats":"6","seats_heat":"6","message":"%s"}\n' "$(msg seats_low)" ;;
        7) printf '{"ok":true,"seats":"7","seats_heat":"7","message":"%s"}\n' "$(msg seats_medium)" ;;
        8) printf '{"ok":true,"seats":"8","seats_heat":"8","message":"%s"}\n' "$(msg seats_high)" ;;
        *) printf '{"ok":true,"seats":"off","seats_heat":"off","message":"%s"}\n' "$(msg seats_off)" ;;
    esac
}

cmd_rclimate_extend() {
    _h=$(helper_path ioniq-rclimate.sh)
    _ext=${IQ_EXTRA:-0}
    case "$_ext" in
        off|0) _ext="0" ;;
        1|2)   require_ev || return ;;
        *)     printf '{"ok":false,"error":"invalid_extend","message":"Invalid remote climate cycle count."}\n'; return ;;
    esac
    /bin/sh "$_h" extend "$_ext" >/dev/null 2>&1 || true
    case "$_ext" in
        1) printf '{"ok":true,"extend":"1","message":"%s"}\n' "$(msg rclimate_ext_1)" ;;
        2) printf '{"ok":true,"extend":"2","message":"%s"}\n' "$(msg rclimate_ext_2)" ;;
        *) printf '{"ok":true,"extend":"0","message":"%s"}\n' "$(msg rclimate_ext_0)" ;;
    esac
}

cmd_rclimate_log() {
    _h=$(helper_path ioniq-rclimate.sh)
    _v=${IQ_EXTRA:-off}
    case "$_v" in
        on|1|true) _v="on" ;;
        *)         _v="off" ;;
    esac
    /bin/sh "$_h" log "$_v" >/dev/null 2>&1 || true
    [ "$_v" = "on" ] && printf '{"ok":true,"log_enabled":true,"message":"%s"}\n' "$(msg rclimate_log_on)" \
                     || printf '{"ok":true,"log_enabled":false,"message":"%s"}\n' "$(msg rclimate_log_off)"
}

cmd_statusbar_enable() {
    gone "$BASE/no_statusbar" || { save_failed; return; }
    [ -x "$BIN_DIR/ioniqapp-boot.sh" ] && /bin/sh "$BIN_DIR/ioniqapp-boot.sh" bind-statusbar >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    printf '{"ok":true,"enabled":true,"message":"%s"}\n' "$(msg statusbar_on)"
}

cmd_statusbar_disable() {
    printf '1\n' > "$BASE/no_statusbar"
    chmod 644 "$BASE/no_statusbar" 2>/dev/null || true
    chsmack -a '_' "$BASE/no_statusbar" 2>/dev/null || true
    [ -x "$BIN_DIR/ioniqapp-boot.sh" ] && /bin/sh "$BIN_DIR/ioniqapp-boot.sh" unbind-statusbar >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    printf '{"ok":true,"enabled":false,"message":"%s"}\n' "$(msg statusbar_off)"
}

cmd_evpanel_slot() {
    _sl=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_sl" in
        off)
            cmd_evpanel_disable
            return
            ;;
        electricity|compass|clock|ev) ;;
        *)
            printf '{"ok":false,"error":"invalid_slot","message":"%s"}\n' "$(msg evpanel_slot_invalid)"
            return
            ;;
    esac
    require_ev || return
    mkdir -p "$BASE" 2>/dev/null || true
    printf '%s\n' "$_sl" > "$BASE/evpanel_slot"
    chmod 644 "$BASE/evpanel_slot" 2>/dev/null || true
    chsmack -a '_' "$BASE/evpanel_slot" 2>/dev/null || true
    gone "$BASE/no_evpanel" || { save_failed; return; }
    _h_ep=$(helper_path ioniq-evpanel.sh)
    [ -x "$BIN_DIR/ioniqapp-boot.sh" ] && /bin/sh "$BIN_DIR/ioniqapp-boot.sh" bind-evpanel >/dev/null 2>&1 || true
    [ -x "$_h_ep" ] && /bin/sh "$_h_ep" start >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    case "$_sl" in
        compass) _m=$(msg evpanel_slot_compass) ;;
        clock)   _m=$(msg evpanel_slot_clock) ;;
        ev)      _m=$(msg evpanel_slot_ev) ;;
        *)       _m=$(msg evpanel_slot_electricity) ;;
    esac
    log "evpanel_slot: set to $_sl (bound=$(evpanel_is_bound && echo 1 || echo 0))"
    printf '{"ok":true,"enabled":true,"slot":"%s","message":"%s"}\n' "$_sl" "$_m"
}

cmd_evpanel_hero() {
    require_ev || return 0
    _hd="${IQ_EXTRA:-}"
    case "$_hd" in
        0|1|2) ;;
        *)
            printf '{"ok":false,"error":"invalid_hero","message":"%s"}\n' "$(msg evpanel_hero_invalid)"
            return 0
            ;;
    esac
    _h_ep=$(helper_path ioniq-evpanel.sh)
    if [ -n "$_h_ep" ] && [ -f "$_h_ep" ]; then
        /bin/sh "$_h_ep" set "hd:$_hd" >/dev/null 2>&1 || true
    else
        mkdir -p "$BASE" 2>/dev/null || true
        { [ -f "$BASE/panel.conf" ] && tr ' ' '\n' < "$BASE/panel.conf" 2>/dev/null | grep -v '^hd='; echo "hd=$_hd"; } | grep . | tr '\n' ' ' > "$BASE/panel.conf.n"
        chmod 644 "$BASE/panel.conf.n" 2>/dev/null || true
        chsmack -a '_' "$BASE/panel.conf.n" 2>/dev/null || true
        mv -f "$BASE/panel.conf.n" "$BASE/panel.conf"
    fi
    case "$_hd" in
        1) _m=$(msg evpanel_hero_consumption) ;;
        2) _m=$(msg evpanel_hero_nextstop) ;;
        *) _m=$(msg evpanel_hero_power) ;;
    esac
    log "evpanel_hero: set to $_hd"
    printf '{"ok":true,"hero":%d,"message":"%s"}\n' "$_hd" "$_m"
}

cmd_evpanel_enable() {
    require_ev || return
    gone "$BASE/no_evpanel" || { save_failed; return; }
    _h_ep=$(helper_path ioniq-evpanel.sh)
    [ -x "$BIN_DIR/ioniqapp-boot.sh" ] && /bin/sh "$BIN_DIR/ioniqapp-boot.sh" bind-evpanel >/dev/null 2>&1 || true
    [ -x "$_h_ep" ] && /bin/sh "$_h_ep" start >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "evpanel_enable: Split-Screen EV Dashboard enabled (slot=$(evpanel_slot) bound=$(evpanel_is_bound && echo 1 || echo 0))"
    printf '{"ok":true,"enabled":true,"slot":"%s","message":"%s"}\n' "$(evpanel_slot)" "$(msg evpanel_on)"
}

cmd_evpanel_disable() {
    printf '1\n' > "$BASE/no_evpanel"
    chmod 644 "$BASE/no_evpanel" 2>/dev/null || true
    chsmack -a '_' "$BASE/no_evpanel" 2>/dev/null || true
    _h_ep=$(helper_path ioniq-evpanel.sh)
    [ -x "$BIN_DIR/ioniqapp-boot.sh" ] && /bin/sh "$BIN_DIR/ioniqapp-boot.sh" unbind-evpanel >/dev/null 2>&1 || true
    [ -x "$_h_ep" ] && /bin/sh "$_h_ep" stop >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "evpanel_disable: Split-Screen EV Dashboard disabled"
    printf '{"ok":true,"enabled":false,"message":"%s"}\n' "$(msg evpanel_off)"
}

fuelpanel_boot() {
    [ -x "$BIN_DIR/ioniqapp-boot.sh" ] && /bin/sh "$BIN_DIR/ioniqapp-boot.sh" "$1" >/dev/null 2>&1 || true
}

# Starts ioniq-carinfo when the panel or the reminder needs it, stops it when neither does
carinfo_update() {
    _h_ci=$(helper_path ioniq-carinfo.sh)
    [ -x "$_h_ci" ] && /bin/sh "$_h_ci" start >/dev/null 2>&1 || true
    sync 2>/dev/null || true
}

cmd_fuelpanel_slot() {
    _sl=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_sl" in
        off)
            gone "$BASE/fuelpanel_slot" || { save_failed; return; }
            fuelpanel_boot unbind-fuelpanel
            carinfo_update
            log "fuelpanel_slot: off"
            printf '{"ok":true,"enabled":false,"slot":"off","message":"%s"}\n' "$(msg fuelpanel_off)"
            return
            ;;
        compass|clock) ;;
        *)
            printf '{"ok":false,"error":"invalid_slot","message":"%s"}\n' "$(msg evpanel_slot_invalid)"
            return
            ;;
    esac
    require_fuel || return
    mkdir -p "$BASE" 2>/dev/null || true
    printf '%s\n' "$_sl" 2>/dev/null > "$BASE/fuelpanel_slot" || { save_failed; return; }
    chmod 644 "$BASE/fuelpanel_slot" 2>/dev/null || true
    chsmack -a '_' "$BASE/fuelpanel_slot" 2>/dev/null || true
    fuelpanel_boot bind-fuelpanel
    carinfo_update
    case "$_sl" in
        compass) _m=$(msg fuelpanel_slot_compass) ;;
        *)       _m=$(msg fuelpanel_slot_clock) ;;
    esac
    log "fuelpanel_slot: set to $_sl (bound=$(evpanel_is_bound_for "$_sl" && echo 1 || echo 0))"
    printf '{"ok":true,"enabled":true,"slot":"%s","message":"%s"}\n' "$_sl" "$_m"
}

cmd_service_remind() {
    _km=$(printf '%s' "${IQ_EXTRA:-}" | tr 'A-Z' 'a-z' | tr -d '\r\n ')
    case "$_km" in
        off) ;;
        500|1000|2000) require_fuel || return ;;
        *)
            printf '{"ok":false,"error":"invalid_km","message":"%s"}\n' "$(msg service_remind_invalid)"
            return
            ;;
    esac
    save_setting SERVICE_KM "$_km" || { save_failed; return; }
    carinfo_update
    log "service_remind: $_km"
    if [ "$_km" = "off" ]; then
        printf '{"ok":true,"enabled":false,"service_km":"off","message":"%s"}\n' "$(msg service_remind_off)"
    else
        printf '{"ok":true,"enabled":true,"service_km":"%s","message":"%s"}\n' "$_km" "$(msg service_remind_on "$_km")"
    fi
}

# Drive history: ioniq-carinfo writes one line per drive to drives.csv, newest last. The last column (end) is only
# for its own use and stays out of the list and the export.
DRIVES_FILE="$BASE/drives.csv"

# The switch for new drives. Off keeps the ones already stored.
cmd_drives_record() {
    case "${IQ_EXTRA:-}" in
        on) require_fuel || return; _m=$(msg drives_record_on) ;;
        off) _m=$(msg drives_record_off) ;;
        *)
            printf '{"ok":false,"error":"invalid_mode","message":"%s"}\n' "$(msg drives_record_invalid)"
            return
            ;;
    esac
    save_setting DRIVE_LOG "$IQ_EXTRA" || { save_failed; return; }
    carinfo_update
    log "drives_record: $IQ_EXTRA"
    printf '{"ok":true,"drives":"%s","message":"%s"}\n' "$IQ_EXTRA" "$_m"
}

cmd_drives_list() {
    printf '{"ok":true,"drives":['
    [ ! -f "$DRIVES_FILE" ] || tail -n 200 "$DRIVES_FILE" 2>/dev/null | LC_ALL=C awk -F, '
        function num(v) { return v == "" ? "null" : v + 0 }
        NF == 9 && $1 ~ /^[-0-9: ]*$/ && $2 != "" && $3 != "" && ($2 $3 $4 $5 $6 $7 $8) ~ /^[-.0-9]+$/ {
            row[++n] = sprintf("{\"start\":\"%s\",\"min\":%s,\"km\":%s,\"avg_kmh\":%s,\"clt_max\":%s,\"rpm_max\":%s,\"car_avg\":%s,\"odo\":%s}",
                $1, num($2), num($3), num($4), num($5), num($6), num($7), num($8))
        }
        END { for (i = n; i > 0; i--) printf "%s%s", row[i], (i > 1 ? "," : "") }'
    printf ']}\n'
}

cmd_drives_export() {
    if [ -z "$(sed -n '2p' "$DRIVES_FILE" 2>/dev/null)" ]; then
        printf '{"ok":false,"error":"no_drives","message":"%s"}\n' "$(msg drives_none)"
        return
    fi
    _usb=$(find_writable_usb 2>/dev/null || echo "")
    if [ -z "$_usb" ]; then
        printf '{"ok":false,"error":"no_usb","message":"%s"}\n' "$(msg export_no_usb)"
        return
    fi
    _dn="ioniq-drives-$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo 0)"
    _df="$_dn.csv"; _i=1
    while [ -e "$_usb/$_df" ]; do _i=$((_i + 1)); _df="$_dn-$_i.csv"; done
    if {
        echo "Start,Minutes,Distance (km),Average speed (km/h),Highest coolant temperature (C),Highest engine speed (rpm),Car's own average use (L/100 km),Odometer at the end (km)" &&
        sed -e '1d' -e 's/,[^,]*$//' "$DRIVES_FILE"
    } > "$_usb/.$_df.tmp" 2>/dev/null && mv -f "$_usb/.$_df.tmp" "$_usb/$_df" 2>/dev/null; then
        sync 2>/dev/null || true
        log "drives_export: $_usb/$_df"
        printf '{"ok":true,"file":"%s","message":"%s"}\n' "$_df" "$(msg drives_exported "$_df")"
    else
        rm -f "$_usb/.$_df.tmp" 2>/dev/null || true
        log "drives_export: could not write to $_usb"
        printf '{"ok":false,"error":"export_failed","message":"%s"}\n' "$(msg drives_export_failed)"
    fi
}

cmd_drives_clear() {
    gone "$DRIVES_FILE" || { save_failed; return; }
    sync 2>/dev/null || true
    log "drives_clear"
    printf '{"ok":true,"message":"%s"}\n' "$(msg drives_cleared)"
}

# Drive data (beta): "ioniq-carinfo drive" runs only while this is on, on every kind of car
cmd_drivedata_set() {
    case "${IQ_EXTRA:-}" in
        on) _m=$(msg drivedata_on) ;;
        off) _m=$(msg drivedata_off) ;;
        *)
            printf '{"ok":false,"error":"invalid_mode","message":"%s"}\n' "$(msg drivedata_invalid)"
            return
            ;;
    esac
    save_setting DRIVE_DATA "$IQ_EXTRA" || { save_failed; return; }
    _h_dd=$(helper_path ioniq-drivedata.sh)
    [ -f "$_h_dd" ] && /bin/sh "$_h_dd" start >/dev/null 2>&1 || true
    sync 2>/dev/null || true
    log "drivedata: $IQ_EXTRA"
    printf '{"ok":true,"drivedata":"%s","message":"%s"}\n' "$IQ_EXTRA" "$_m"
}

# Price of a litre with its currency, "6.49:PLN"; 0.00 = no cost shown. The reader looks at settings.conf by itself.
cmd_drivedata_price() {
    if ! fuel_price_ok "${IQ_EXTRA:-}"; then
        printf '{"ok":false,"error":"invalid_price","message":"%s"}\n' "$(msg drivedata_price_invalid)"
        return
    fi
    save_setting FUEL_PRICE "$IQ_EXTRA" || { save_failed; return; }
    log "drivedata_price: $IQ_EXTRA"
    printf '{"ok":true,"price":"%s","message":"%s"}\n' "$IQ_EXTRA" "$(msg drivedata_price_saved)"
}

cmd_popup_test() {
    _pop=$(helper_path ioniq-popup.sh)
    run_bg /bin/sh "$_pop" "IONIQ Control" "$(msg popup_test_body)" 5000
    printf '{"ok":true,"message":"%s"}\n' "$(msg popup_test_sent)"
}

cmd_canlog_start() {
    _h=$(helper_path ioniq-canlog.sh)
    res=$(/bin/sh "$_h" on 2>/dev/null) || res=${res:-err:failed}     # it says why and fails
    case "$res" in
        err:no_dlt_convert)
            printf '{"ok":false,"error":"no_dlt","message":"%s"}\n' "$(msg canlog_no_converter)"
            return ;;
        err:no_dlt_files)
            printf '{"ok":false,"error":"no_dlt","message":"%s"}\n' "$(msg canlog_no_files)"
            return ;;
        err:*)
            printf '{"ok":false,"error":"canlog_failed","message":"%s"}\n' "$(msg canlog_failed)"
            return ;;
    esac
    printf '{"ok":true,"running":true,"message":"%s"}\n' "$(msg canlog_started)"
}

cmd_canlog_stop() {
    _h=$(helper_path ioniq-canlog.sh)
    /bin/sh "$_h" off >/dev/null 2>&1 || true
    printf '{"ok":true,"running":false,"message":"%s"}\n' "$(msg canlog_stopped)"
}

cmd_radiolog_start() {
    _h=$(helper_path ioniq-radiolog.sh)
    res=$(/bin/sh "$_h" on 2>/dev/null) || res=${res:-err:failed}
    case "$res" in
        err:*)
            printf '{"ok":false,"error":"radiolog_failed","message":"%s"}\n' "$(msg radiolog_failed)"
            return ;;
    esac
    printf '{"ok":true,"running":true,"message":"%s"}\n' "$(msg radiolog_started)"
}

cmd_radiolog_stop() {
    _h=$(helper_path ioniq-radiolog.sh)
    /bin/sh "$_h" off >/dev/null 2>&1 || true
    printf '{"ok":true,"running":false,"message":"%s"}\n' "$(msg radiolog_stopped)"
}

cmd_canlog_mark() {
    _h=$(helper_path ioniq-canlog.sh)
    _txt=$(printf '%s' "${IQ_EXTRA:-marker}" | tr -cd 'A-Za-z0-9 _.:+-' | cut -c1-80)
    [ -n "$_txt" ] || _txt="marker"
    res=$(/bin/sh "$_h" mark "$_txt" 2>/dev/null || echo "not_running")
    if [ "$res" = "not_running" ]; then
        printf '{"ok":false,"error":"not_running","message":"%s"}\n' "$(msg canlog_not_running)"
        return
    fi
    printf '{"ok":true,"message":"%s"}\n' "$(msg canlog_marker_saved "$(jesc "$_txt")")"
}

# Resolve a safe log key ("app/<name>", "can/<name>", "tmp/<name>", "carplay/<name>") -> real file path
resolve_log_path() {
    _key=$1
    case "$_key" in
        *..*|*/*/*) return 1 ;;
    esac
    case "$_key" in
        app/*)
            _fn=${_key#app/}
            printf '%s' "$_fn" | grep -qE '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 1
            echo "$LOG_DIR/$_fn"
            ;;
        can/*)
            _fn=${_key#can/}
            printf '%s' "$_fn" | grep -qE '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 1
            echo "$LOG_DIR/can/$_fn"
            ;;
        tmp/*)
            _fn=${_key#tmp/}
            case "$_fn" in
                ioniqapp.log|ioniqapp-boot.log) echo "/tmp/$_fn" ;;
                *) return 1 ;;
            esac
            ;;
        carplay/*)
            _fn=${_key#carplay/}
            printf '%s' "$_fn" | grep -qE '^[A-Za-z0-9][A-Za-z0-9._-]*$' || return 1
            echo "/rw_data/om/$_fn"
            ;;
        *)
            return 1
            ;;
    esac
}

cmd_logs_list() {
    printf '{"ok":true,"files":['
    first=1
    emit_log_entry() {
        _k=$1; _p=$2; _g=$3
        [ -f "$_p" ] || return 0
        _sz=$(wc -c < "$_p" 2>/dev/null | tr -d ' ' || echo 0)
        case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
        if [ "$first" = "0" ]; then printf ','; fi
        first=0
        printf '{"key":"%s","name":"%s","group":"%s","size":%s}' \
            "$(jesc "$_k")" "$(jesc "${_k#*/}")" "$(jesc "$_g")" "$_sz"
    }
    for _tf in /tmp/ioniqapp.log /tmp/ioniqapp-boot.log; do
        [ -f "$_tf" ] && emit_log_entry "tmp/${_tf##*/}" "$_tf" "system"
    done
    for _af in "$LOG_DIR"/*.log "$LOG_DIR"/*.txt; do
        [ -f "$_af" ] && emit_log_entry "app/${_af##*/}" "$_af" "app"
    done
    for _cf in "$LOG_DIR"/can/*.txt; do
        [ -f "$_cf" ] && emit_log_entry "can/${_cf##*/}" "$_cf" "can"
    done
    if [ -d /rw_data/om ]; then
        for _of in /rw_data/om/*.log /rw_data/om/*.txt /rw_data/om/*.status; do
            [ -f "$_of" ] && emit_log_entry "carplay/${_of##*/}" "$_of" "carplay"
        done
    fi
    printf ']}\n'
}

cmd_logs_read() {
    _key=${IQ_EXTRA:-}
    _p=$(resolve_log_path "$_key" 2>/dev/null || echo "")
    if [ -z "$_p" ] || [ ! -f "$_p" ]; then
        printf '{"ok":false,"error":"not_found","message":"Log file not found."}\n'
        return
    fi
    _sz=$(wc -c < "$_p" 2>/dev/null | tr -d ' ' || echo 0)
    case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
    # Read last 24 KB so JSON-escaped output fits comfortably within MAX_RESP (128 KB)
    _trunc=false
    if [ "$_sz" -gt 24576 ]; then
        _trunc=true
        _body=$(tail -c 24576 "$_p" 2>/dev/null | tr -cd '\11\12\15\40-\176' | jesc_stdin)
    else
        _body=$(tr -cd '\11\12\15\40-\176' < "$_p" 2>/dev/null | jesc_stdin)
    fi
    printf '{"ok":true,"key":"%s","size":%s,"truncated":%s,"content":"%s"}\n' \
        "$(jesc "$_key")" "$_sz" "$_trunc" "$_body"
}

jesc_stdin() {
    awk '
        BEGIN { ORS=""; first=1 }
        {
            gsub(/\\/, "\\\\")
            gsub(/"/, "\\\"")
            gsub(/\r/, "")
            gsub(/\t/, "\\t")
            if (!first) printf "\\n"
            first=0
            printf "%s", $0
        }
    '
}

find_writable_usb() {
    for m in $(awk '$2 ~ "^/media/usb" || $2 ~ "^/run/media" || $2 ~ "^/mnt/usb" {print $2}' /proc/mounts 2>/dev/null); do
        mount -o remount,rw "$m" 2>/dev/null || true
        if ( : > "$m/.iq_wtest" ) 2>/dev/null; then
            rm -f "$m/.iq_wtest" 2>/dev/null || true
            echo "$m"
            return 0
        fi
    done
    # Mock fallback for VM testing
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p /tmp/mock-usb 2>/dev/null || true
        echo "/tmp/mock-usb"
        return 0
    fi
    return 1
}

cmd_logs_export() {
    _sel=${IQ_EXTRA:-}
    _usb=$(find_writable_usb 2>/dev/null || echo "")
    if [ -z "$_usb" ]; then
        printf '{"ok":false,"error":"no_usb","message":"%s"}\n' "$(msg export_no_usb)"
        return
    fi

    # Shared POSIX USB export lock (same path as deploy/payload.sh & addioCable payload.sh)
    # so USB-insert log collection and IONIQ Control UI export never write concurrently or
    # pop up "Safe to unplug" while an active UI export is still flushing to USB.
    _elock=${IONIQ_USB_EXPORT_LOCK:-/tmp/ioniq-usb-export.lock}
    _elock_held=0
    _elock_release() {
        if [ "${_elock_held:-0}" = "1" ]; then
            _cpid=$(cat "$_elock/pid" 2>/dev/null || echo "")
            if [ -z "$_cpid" ] || [ "$_cpid" = "$$" ]; then
                rm -rf "$_elock" 2>/dev/null || true
            fi
            _elock_held=0
        fi
    }
    _usb_fsync() {
        _fsb=""
        if [ -n "${BIN_DIR:-}" ] && [ -x "$BIN_DIR/ioniq-qmlpatch" ]; then
            _fsb="$BIN_DIR/ioniq-qmlpatch"
        else
            _cand=$(helper_path ioniq-qmlpatch 2>/dev/null || echo "")
            [ -n "$_cand" ] && [ -x "$_cand" ] && _fsb="$_cand"
        fi
        if [ -n "$_fsb" ]; then
            "$_fsb" --fsync "$@" 2>/dev/null || true
        fi
        sync 2>/dev/null || true
    }
    _elock_wait=0
    _elock_max=${IONIQ_USB_EXPORT_LOCK_WAIT:-90}
    while [ "$_elock_wait" -lt "$_elock_max" ]; do
        if mkdir "$_elock" 2>/dev/null; then
            printf '%s\n' "$$" > "$_elock/pid" 2>/dev/null || true
            _elock_held=1
            break
        fi
        _lpid=$(cat "$_elock/pid" 2>/dev/null || echo "")
        case "$_lpid" in
            ''|*[!0-9]*)
                if [ "$_elock_wait" -ge 2 ] && [ ! -s "$_elock/pid" ]; then
                    rm -rf "$_elock" 2>/dev/null || true
                    continue
                fi
                ;;
            *)
                if ! kill -0 "$_lpid" 2>/dev/null; then
                    rm -rf "$_elock" 2>/dev/null || true
                    continue
                fi
                ;;
        esac
        sleep 1
        _elock_wait=$((_elock_wait + 1))
    done
    [ "$_elock_held" = "1" ] && trap '_elock_release' EXIT INT TERM

    _h_can=$(helper_path ioniq-canlog.sh)
    if [ -x "$_h_can" ]; then
        /bin/sh "$_h_can" flush >/dev/null 2>&1 || true
    fi
    _col=$(helper_path collect_logs.sh)
    if [ -z "$_sel" ] && [ -f "$_col" ]; then
        # Export any full CAN capture .txt files FIRST and atomically (.tmp -> mv) so an active or
        # multi-file CAN session is written immediately and can never leave a 0-byte file on USB.
        _cdest=""
        if ls "$LOG_DIR"/can/*.txt >/dev/null 2>&1; then
            _cdest="$_usb/ioniq-can-$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo 0)"
            mkdir -p "$_cdest" 2>/dev/null || true
            for _cf in "$LOG_DIR"/can/*.txt; do
                [ -f "$_cf" ] || continue
                _cbn=${_cf##*/}
                _ctmp="$_cdest/.${_cbn}.tmp.$$"
                if /bin/sh "$_col" --redact-stdin < "$_cf" > "$_ctmp" 2>/dev/null && { [ -s "$_ctmp" ] || [ ! -s "$_cf" ]; }; then
                    mv -f "$_ctmp" "$_cdest/$_cbn" 2>/dev/null || rm -f "$_ctmp" 2>/dev/null || true
                else
                    rm -f "$_ctmp" 2>/dev/null || true
                fi
            done
            # Tuxera texfat.ko requires per-file + dir fsync(2) to commit ValidDataLength & SCSI barrier
            _usb_fsync "$_cdest"/* "$_cdest" "$_usb"
        fi
        # Generate full privacy-redacted ioniqApp-bugreport.txt + ioniqApp-logs.tar.gz + IONIQAPP-LOGS-READY.txt
        if ! COLLECT_NO_POPUP=1 /bin/sh "$_col" "$_usb" >/dev/null 2>&1; then
            log "logs_export: collect_logs.sh failed - no new report on $_usb"
            _elock_release
            trap - EXIT INT TERM 2>/dev/null || true
            printf '{"ok":false,"error":"export_failed","message":"%s"}\n' "$(msg export_failed)"
            return
        fi
        [ -n "$_cdest" ] && _usb_fsync "$_cdest"/* "$_cdest" "$_usb" || sync 2>/dev/null || true
        _kb=$(( ($(wc -c < "$_usb/ioniqApp-bugreport.txt" 2>/dev/null | tr -d ' ' || echo 0) + 1023) / 1024 ))
        log "logs_export: wrote privacy-redacted ioniqApp-bugreport.txt (${_kb} KB) + ioniqApp-logs.tar.gz to $_usb"
        _elock_release
        trap - EXIT INT TERM 2>/dev/null || true
        printf '{"ok":true,"count":2,"kb":%d,"folder":"ioniqApp-bugreport.txt","message":"%s"}\n' "$_kb" "$(msg export_report_saved "$_kb")"
        return
    fi

    _dest="$_usb/ioniq-logs-$(date '+%Y%m%d-%H%M%S' 2>/dev/null || echo 0)"
    mkdir -p "$_dest" 2>/dev/null || true
    _n=0; _kb=0
    copy_one() {
        _k=$1; _src=$2
        [ -f "$_src" ] || return 0
        _sub=${_k%%/*}
        _bn=${_k#*/}
        mkdir -p "$_dest/$_sub" 2>/dev/null || true
        _tmp="$_dest/$_sub/.${_bn}.tmp.$$"
        if [ -f "$_col" ]; then
            if /bin/sh "$_col" --redact-stdin < "$_src" > "$_tmp" 2>/dev/null && { [ -s "$_tmp" ] || [ ! -s "$_src" ]; }; then
                mv -f "$_tmp" "$_dest/$_sub/$_bn" 2>/dev/null || { rm -f "$_tmp" 2>/dev/null; return 0; }
            else
                rm -f "$_tmp" 2>/dev/null || true
                cp -f "$_src" "$_dest/$_sub/$_bn" 2>/dev/null || return 0
            fi
        else
            cp -f "$_src" "$_dest/$_sub/$_bn" 2>/dev/null || return 0
        fi
        _n=$((_n + 1))
        _s=$(wc -c < "$_dest/$_sub/$_bn" 2>/dev/null | tr -d ' ' || echo 0)
        _kb=$((_kb + _s / 1024))
    }
    if [ -n "$_sel" ]; then
        _p=$(resolve_log_path "$_sel" 2>/dev/null || echo "")
        [ -n "$_p" ] && copy_one "$_sel" "$_p"
    else
        for _tf in /tmp/ioniqapp.log /tmp/ioniqapp-boot.log; do
            [ -f "$_tf" ] && copy_one "tmp/${_tf##*/}" "$_tf"
        done
        for _af in "$LOG_DIR"/*.log "$LOG_DIR"/*.txt; do
            [ -f "$_af" ] && copy_one "app/${_af##*/}" "$_af"
        done
        for _cf in "$LOG_DIR"/can/*.txt; do
            [ -f "$_cf" ] && copy_one "can/${_cf##*/}" "$_cf"
        done
        if [ -d /rw_data/om ]; then
            for _of in /rw_data/om/*.log /rw_data/om/*.txt /rw_data/om/*.status; do
                [ -f "$_of" ] && copy_one "carplay/${_of##*/}" "$_of"
            done
        fi
    fi
    _usb_fsync "$_dest"/*/* "$_dest"/* "$_dest" "$_usb"
    _dir_short=${_dest#"$_usb"/}
    log "logs_export: copied $_n files (${_kb} KB) to $_dest"
    _elock_release
    trap - EXIT INT TERM 2>/dev/null || true
    printf '{"ok":true,"count":%d,"kb":%d,"folder":"%s","message":"%s"}\n' "$_n" "$_kb" "$(jesc "$_dir_short")" "$(msg export_files_saved "$_n" "$_kb" "$(jesc "$_dir_short")")"
}

cmd_logs_delete() {
    _key=${IQ_EXTRA:-}
    _p=$(resolve_log_path "$_key" 2>/dev/null || echo "")
    if [ -z "$_p" ] || [ ! -f "$_p" ]; then
        printf '{"ok":false,"error":"not_found","message":"%s"}\n' "$(msg file_not_found)"
        return
    fi
    # Refuse deleting active CAN capture
    _h_can=$(helper_path ioniq-canlog.sh)
    if [ -x "$_h_can" ] && [ "$(/bin/sh "$_h_can" state 2>/dev/null)" = "on" ]; then
        _cur_can=$(cat /run/ioniqapp/canlog.cur 2>/dev/null || echo "")
        if [ "$_p" = "$_cur_can" ] || [ "$_p" = "${_cur_can%.txt}-can1.txt" ]; then
            printf '{"ok":false,"error":"in_use","message":"%s"}\n' "$(msg canlog_in_use)"
            return
        fi
    fi
    if [ -r "$RUN_IQ/radiolog.cur" ] && pidfile_running "$RUN_IQ/radiolog.pid" "ioniq-radiolog"; then
        read_first_line "$RUN_IQ/radiolog.cur" _cur_rad
        if [ "$_p" = "$_cur_rad" ]; then
            printf '{"ok":false,"error":"in_use","message":"%s"}\n' "$(msg canlog_in_use)"
            return
        fi
    fi
    case "$_key" in
        tmp/*) : > "$_p" 2>/dev/null || true ;;
        *)     rm -f "$_p" 2>/dev/null || true ;;
    esac
    sync 2>/dev/null || true
    printf '{"ok":true,"message":"%s"}\n' "$(msg file_deleted "$(jesc "${_key#*/}")")"
}

# Every log that IONIQ Tools and addioCable keep on flash. Drives, settings and the car's own logs (/log_data) are not
# touched. The logs of the running CarPlay session are in /run: they go with the ignition, and cpaac.log is also read
# as a state (is the CarPlay part loaded?), so they stay.
cmd_logs_clear() {
    _lc_lock=${IONIQ_USB_EXPORT_LOCK:-/tmp/ioniq-usb-export.lock}
    _lc_p=$(cat "$_lc_lock/pid" 2>/dev/null || echo "")
    if [ -d "$_lc_lock" ] && { [ -z "$_lc_p" ] || kill -0 "$_lc_p" 2>/dev/null; }; then
        printf '{"ok":false,"error":"busy","message":"%s"}\n' "$(msg logs_clear_busy)"
        return
    fi
    # Recordings that are running stay
    _lc_keep="|"
    if [ "$(/bin/sh "$(helper_path ioniq-canlog.sh)" state 2>/dev/null)" = "on" ]; then
        read_first_line "$RUN_IQ/canlog.cur" _lc_c
        [ -n "$_lc_c" ] && _lc_keep="|$_lc_c|${_lc_c%.txt}-can1.txt|$LOG_DIR/can-log.log|"
    fi
    if [ -r "$RUN_IQ/radiolog.cur" ] && pidfile_running "$RUN_IQ/radiolog.pid" "ioniq-radiolog"; then
        read_first_line "$RUN_IQ/radiolog.cur" _lc_c
        [ -n "$_lc_c" ] && _lc_keep="$_lc_keep$_lc_c|"
    fi
    # A program that has its log open would go on writing into the deleted file: such a log is emptied instead
    _lc_open=$(ls -l /proc/[0-9]*/fd 2>/dev/null | sed -n 's/.* -> \(\/.*\)/\1/p' | grep -E '/(logs|om|tmp)/' | sort -u)
    _lc_n=0; _lc_b=0; _lc_bad=0; _lc_kept=0
    for _lc_f in "$LOG_DIR"/*.log "$LOG_DIR"/*.log.* "$LOG_DIR"/*.txt "$LOG_DIR"/can/*.txt \
        /tmp/ioniqapp.log /tmp/ioniqapp-boot.log \
        /rw_data/om/*.log /rw_data/om/iap2-on.out /rw_data/om/iap2-udp.pcap /rw_data/om/audio/cpaac-*.wav \
        /rw_data/om/history/prev-*/* /rw_data/om/history/prev-*/last-session/* /rw_data/om/flight-last-session/*; do
        [ -f "$_lc_f" ] || continue
        case "$_lc_keep" in *"|$_lc_f|"*) _lc_kept=1; continue ;; esac
        _lc_s=$(wc -c < "$_lc_f" 2>/dev/null | tr -d ' ')
        case "$_lc_s" in ''|*[!0-9]*) _lc_s=0 ;; esac
        case "$_lc_f" in /tmp/*.log) _lc_o=1 ;; *) _lc_o=0 ;; esac
        printf '%s\n' "$_lc_open" | grep -qxF "$_lc_f" && _lc_o=1
        if [ "$_lc_o" = 1 ]; then
            [ "$_lc_s" -gt 0 ] || continue
            { : > "$_lc_f"; } 2>/dev/null || { _lc_bad=1; continue; }
        else
            rm -f "$_lc_f" 2>/dev/null
            [ ! -e "$_lc_f" ] || { _lc_bad=1; continue; }
        fi
        _lc_n=$((_lc_n + 1)); _lc_b=$((_lc_b + (_lc_s + 1023) / 1024))
    done
    rmdir /rw_data/om/history/prev-*/last-session /rw_data/om/history/prev-* /rw_data/om/flight-last-session 2>/dev/null || true
    sync 2>/dev/null || true
    log "logs_clear: $_lc_n files, $_lc_b KB, recording kept: $_lc_kept, failed: $_lc_bad"
    if [ "$_lc_bad" = 1 ]; then
        printf '{"ok":false,"error":"not_all_deleted","count":%d,"kb":%d,"message":"%s"}\n' "$_lc_n" "$_lc_b" "$(msg logs_clear_failed)"
        return
    fi
    _lc_m=$(msg logs_cleared "$_lc_n" "$(((_lc_b + 1023) / 1024))")
    [ "$_lc_kept" = 1 ] && _lc_m="$_lc_m $(msg logs_clear_kept)"
    printf '{"ok":true,"count":%d,"kb":%d,"message":"%s"}\n' "$_lc_n" "$_lc_b" "$_lc_m"
}

cmd_usb_list() {
    printf '{"ok":true,"files":['
    first=1
    _mounts=$(awk '$2 ~ "^/media/usb" || $2 ~ "^/run/media" || $2 ~ "^/mnt/usb" {print $2}' /proc/mounts 2>/dev/null)
    if [ -z "$_mounts" ] && [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p /tmp/mock-usb 2>/dev/null || true
        if [ ! -f /tmp/mock-usb/demo_info.sh ]; then
            printf '#!/bin/sh\necho "Hello from USB stick! Uptime: $(uptime)"\necho "RESULT: Demo USB script completed OK"\n' > /tmp/mock-usb/demo_info.sh
        fi
        _mounts="/tmp/mock-usb"
    fi
    for m in $_mounts; do
        [ -d "$m" ] || continue
        for f in "$m"/*.sh "$m"/*/*.sh; do
            [ -f "$f" ] || continue
            _bn=${f##*/}
            case "$_bn" in ._*) continue ;; esac
            _sz=$(wc -c < "$f" 2>/dev/null | tr -d ' ' || echo 0)
            case "$_sz" in ''|*[!0-9]*) _sz=0 ;; esac
            if [ "$first" = "0" ]; then printf ','; fi
            first=0
            printf '{"path":"%s","name":"%s","mount":"%s","size":%s}' \
                "$(jesc "$f")" "$(jesc "$_bn")" "$(jesc "$m")" "$_sz"
        done
    done
    printf ']}\n'
}

cmd_usb_run() {
    _path=${IQ_EXTRA:-}
    case "$_path" in
        *..*)
            printf '{"ok":false,"error":"invalid_path","message":"Invalid file path."}\n'
            return ;;
        /media/usb/*|/run/media/*|/mnt/usb/*|/tmp/mock-usb/*) ;;
        *)
            printf '{"ok":false,"error":"invalid_path","message":"%s"}\n' "$(msg usb_invalid_path)"
            return ;;
    esac
    if [ ! -f "$_path" ]; then
        printf '{"ok":false,"error":"not_found","message":"%s"}\n' "$(msg usb_not_found)"
        return
    fi
    _bn=${_path##*/}
    _rundir="$BASE/run"
    _log="$LOG_DIR/usb-run.log"
    _pop=$(helper_path ioniq-popup.sh)
    mkdir -p "$_rundir" "$LOG_DIR" 2>/dev/null || true
    cp -f "$_path" "$_rundir/$_bn" 2>/dev/null || {
        printf '{"ok":false,"error":"copy_failed","message":"Failed to stage USB file."}\n'
        return
    }
    chmod 755 "$_rundir/$_bn" 2>/dev/null || true
    chsmack -a '_' "$_rundir/$_bn" 2>/dev/null || true

    # Launch detached so long scripts never hit HTTP timeout; writes usb-run.log + native popup on exit
    run_bg /bin/sh -c '
        F=$1; BN=$2; L=$3; POP=$4; T_OK=$5; B_OK=$6; T_FAIL=$7; B_FAIL=$8; SEE=$9
        {
            echo "[$(date "+%Y-%m-%d %H:%M:%S" 2>/dev/null || echo 0)] RUN $BN (uid $(id -u))"
            "$F"; rc=$?
            if [ "$rc" -eq 126 ] || [ "$rc" -eq 127 ]; then
                /bin/sh "$F"; rc=$?
            fi
            echo "[exit $rc]"
        } > "$L" 2>&1
        chsmack -a "_" "$L" 2>/dev/null || true
        sync 2>/dev/null || true
        res=$(grep -a "RESULT:" "$L" 2>/dev/null | tail -n 1 | sed "s/.*RESULT: *//")
        [ -n "$res" ] || res=$(grep -a -v "^\[exit " "$L" 2>/dev/null | grep -a "[^[:space:]]" | tail -n 1)
        if [ -x "$POP" ]; then
            if [ "$rc" = "0" ]; then
                /bin/sh "$POP" "$T_OK" "${res:-$B_OK} $SEE" 9000
            else
                /bin/sh "$POP" "$T_FAIL (exit $rc)" "${res:-$B_FAIL} $SEE" 10000
            fi
        fi
    ' _ "$_rundir/$_bn" "$_bn" "$_log" "$_pop" \
        "$(msg usb_done_title "$_bn")" "$(msg usb_done_body)" \
        "$(msg usb_failed_title "$_bn")" "$(msg usb_failed_body)" "$(msg usb_see_log)"

    log "usb_run: started $_path -> $_log"
    printf '{"ok":true,"message":"%s"}\n' "$(msg usb_started "$(jesc "$_bn")")"
}

cmd_bootlogo_set() {
    _h=$(helper_path ioniq-bootlogo.sh)
    _p=${IQ_EXTRA:-stock}
    res=$(/bin/sh "$_h" apply "$_p" 2>/dev/null) || res=${res:-err:failed}
    case "$res" in
        ok:*)
            _ap=${res#ok:}
            [ "$_ap" = "stock" ] && printf '{"ok":true,"preset":"stock","message":"%s"}\n' "$(msg bootlogo_stock)" \
                                 || printf '{"ok":true,"preset":"%s","message":"%s"}\n' "$(jesc "$_ap")" "$(msg bootlogo_set "$(jesc "$_ap")")"
            ;;
        err:no_usb_mp4)
            printf '{"ok":false,"error":"no_usb_mp4","message":"%s"}\n' "$(msg bootlogo_no_usb_mp4)"
            ;;
        err:missing_preset)
            printf '{"ok":false,"error":"missing_preset","message":"%s"}\n' "$(msg bootlogo_missing_preset "$(jesc "$_p")")"
            ;;
        *)
            printf '{"ok":false,"error":"apply_failed","message":"%s"}\n' "$(msg bootlogo_failed "$(jesc "$res")")"
            ;;
    esac
}

cmd_bootlogo_restore() {
    _h=$(helper_path ioniq-bootlogo.sh)
    /bin/sh "$_h" restore >/dev/null 2>&1 || true
    printf '{"ok":true,"preset":"stock","message":"%s"}\n' "$(msg bootlogo_restored)"
}

cmd_avatar_list() {
    /bin/sh "$(helper_path ioniq-avatar.sh)" list 2>/dev/null | {
        _av=false; _rows=""
        while read -r _s _kept _used _usb; do
            if [ "$_s" = "available" ]; then
                [ "$_kept" = "1" ] && _av=true
                continue
            fi
            [ "$_kept" = "1" ] && _kept=true || _kept=false
            [ "$_used" = "1" ] && _used=true || _used=false
            _rows="$_rows${_rows:+,}{\"id\":$_s,\"kept\":$_kept,\"active\":$_used,\"usb\":\"$(jesc "$_usb")\"}"
        done
        printf '{"ok":true,"available":%s,"dir":"%s","slots":[%s]}\n' "$_av" "$(jesc "$BASE/profiles")" "$_rows"
    }
}

avatar_result() {
    case "$1" in
        ok:*)          printf '{"ok":true,"message":"%s"}\n' "$2" ;;
        err:no_photo)  printf '{"ok":false,"error":"no_photo","message":"%s"}\n' "$(msg avatar_no_photo "$(jesc "$IQ_EXTRA")")" ;;
        err:bad_photo) printf '{"ok":false,"error":"bad_photo","message":"%s"}\n' "$(msg avatar_bad_photo)" ;;
        err:no_stock)  printf '{"ok":false,"error":"no_stock","message":"%s"}\n' "$(msg avatar_no_stock)" ;;
        *)             printf '{"ok":false,"error":"failed","message":"%s"}\n' "$(msg avatar_failed "$(jesc "${1#err:}")")" ;;
    esac
}

cmd_avatar_set() {
    avatar_result "$(/bin/sh "$(helper_path ioniq-avatar.sh)" apply "${IQ_EXTRA:-}" 2>/dev/null || true)" "$(msg avatar_set)"
}

cmd_avatar_restore() {
    avatar_result "$(/bin/sh "$(helper_path ioniq-avatar.sh)" restore "${IQ_EXTRA:-}" 2>/dev/null || true)" "$(msg avatar_restored)"
}

# ============================================================================
# MOCK MODE (for VM visual/touch testing where no physical BCM4359 radio exists)
# ============================================================================
MOCK_STATE=/tmp/ioniqapp-mock.env

mock_init() {
    if [ ! -f "$MOCK_STATE" ]; then
        cat > "$MOCK_STATE" <<'EOF'
M_CP_AUTO=1
M_CP_AP=1
M_CP_SHIM=1
M_SSH=1
M_WIFI_MODE=ap
M_WIFI_SSID="IONIQ6-CarPlay"
M_WIFI_BSSID="00:92:a5:5d:5b:5e"
M_WIFI_IP="192.168.68.150"
M_WIFI_GW="192.168.68.1"
M_WIFI_FREQ=5745
M_WIFI_SIG=-44
M_WIFI_SEC="WPA2-PSK"
EOF
    fi
    . "$MOCK_STATE"
}

mock_save() {
    {
        printf 'M_CP_AUTO=%s\n' "${M_CP_AUTO:-0}"
        printf 'M_CP_AP=%s\n' "${M_CP_AP:-0}"
        printf 'M_CP_SHIM=%s\n' "${M_CP_SHIM:-1}"
        printf 'M_SSH=%s\n' "${M_SSH:-0}"
        printf 'M_WIFI_MODE=%s\n' "$(shq "${M_WIFI_MODE:-disconnected}")"
        printf 'M_WIFI_SSID=%s\n' "$(shq "${M_WIFI_SSID:-}")"
        printf 'M_WIFI_BSSID=%s\n' "$(shq "${M_WIFI_BSSID:-}")"
        printf 'M_WIFI_IP=%s\n' "$(shq "${M_WIFI_IP:-}")"
        printf 'M_WIFI_GW=%s\n' "$(shq "${M_WIFI_GW:-}")"
        printf 'M_WIFI_FREQ=%s\n' "${M_WIFI_FREQ:-0}"
        printf 'M_WIFI_SIG=%s\n' "${M_WIFI_SIG:-0}"
        printf 'M_WIFI_SEC=%s\n' "$(shq "${M_WIFI_SEC:-}")"
    } > "$MOCK_STATE"
}

# Zero-fork reader for all CarPlay config options (sets CP_WMODE, CP_EVPACK, CP_EVPLUG, CP_ULTRA, CP_USTYLE, CP_DOCK, CP_CORNERS)
fast_read_carplay_settings() {
    CP_WMODE="both"
    CP_EVPACK="auto"
    CP_EVPLUG="auto"
    CP_ULTRA="off"
    CP_USTYLE="classic"
    CP_RADIO="off"
    CP_RADIO_READY="false"
    radio_ready_into CP_RADIO_READY
    CP_DOCK="auto"
    CP_CORNERS="rounded"
    CP_THEME="vehicle"
    CP_HOTSPOT="auto"
    CP_SCALE="default"; CP_SCALE_ULTRA="default"
    CP_ULTRA_READY="false"
    CP_SPLIT="false"
    check_carplay_ultra_ready_into CP_ULTRA_READY
    check_carplay_split_screen_into CP_SPLIT

    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        if [ -r "$BASE/mock_cp_mode" ]; then
            read_token "$BASE/mock_cp_mode" _mcm
            lower_ascii_into "$_mcm" _mcm
            case "$_mcm" in aa|android*) CP_WMODE="aa" ;; carplay|cp) CP_WMODE="carplay" ;; esac
        fi
        if [ -r "$BASE/mock_ev_pack" ]; then
            read_token "$BASE/mock_ev_pack" _mep
            lower_ascii_into "$_mep" _mep
            case "$_mep" in
                off|0|false|no) CP_EVPACK="off" ;;
                42|42.0) CP_EVPACK="42.0" ;; 49|49.0) CP_EVPACK="49.0" ;;
                53|53.0) CP_EVPACK="53.0" ;; 58|58.0) CP_EVPACK="58.0" ;;
                64|64.0) CP_EVPACK="64.0" ;; 72.6) CP_EVPACK="72.6" ;;
                77.4) CP_EVPACK="77.4" ;; 84|84.0) CP_EVPACK="84.0" ;;
            esac
        fi
        if [ -r "$BASE/mock_ev_plug" ]; then
            read_token "$BASE/mock_ev_plug" _mel
            lower_ascii_into "$_mel" _mel
            case "$_mel" in
                *teslasupercharger*|*nacs*) CP_EVPLUG="nacs" ;;
                *combo1*|*ccs1*) CP_EVPLUG="ccs1" ;;
                *chademo*) CP_EVPLUG="chademo" ;;
                *combo2*|*ccs2*) CP_EVPLUG="ccs2" ;;
            esac
        fi
        if [ -r "$BASE/mock_cp_ultra" ]; then
            read_token "$BASE/mock_cp_ultra" _mcu
            case "$_mcu" in off|read|temp|all) CP_ULTRA="$_mcu" ;; esac
        fi
        if [ -r "$BASE/mock_cp_ultra_style" ]; then
            read_token "$BASE/mock_cp_ultra_style" _mcs
            case "$_mcs" in classic|apps|ultra) CP_USTYLE="$_mcs" ;; esac
        fi
        if [ -r "$BASE/mock_cp_radio" ]; then
            read_token "$BASE/mock_cp_radio" _mcrd
            case "$_mcrd" in off|read|all) CP_RADIO="$_mcrd" ;; esac
        fi
        if [ -r "$BASE/mock_cp_dock" ]; then
            read_token "$BASE/mock_cp_dock" _mcd
            case "$_mcd" in auto|bottom|side) CP_DOCK="$_mcd" ;; esac
        fi
        if [ -r "$BASE/mock_cp_corners" ]; then
            read_token "$BASE/mock_cp_corners" _mcc
            case "$_mcc" in rounded|square) CP_CORNERS="$_mcc" ;; esac
        fi
        if [ -r "$BASE/mock_cp_theme" ]; then
            read_token "$BASE/mock_cp_theme" _mct
            case "$_mct" in vehicle|sensor|either|dark|light) CP_THEME="$_mct" ;; esac
        fi
        if [ -r "$BASE/mock_cp_hotspot" ]; then
            read_token "$BASE/mock_cp_hotspot" _mch
            case "$_mch" in auto|20|24|40|80) CP_HOTSPOT="$_mch" ;; esac
        fi
        [ ! -r "$BASE/mock_cp_scale_classic" ] || read_token "$BASE/mock_cp_scale_classic" CP_SCALE
        [ ! -r "$BASE/mock_cp_scale_ultra" ] || read_token "$BASE/mock_cp_scale_ultra" CP_SCALE_ULTRA
        return
    fi

    _m_val=""
    if [ -r /rw_data/om/iap2/mode.conf ]; then
        while IFS='=' read -r _mk _mv || [ -n "${_mk:-}" ]; do
            strip_ws_var _mk
            if [ "$_mk" = "mode" ]; then
                strip_ws_var _mv
                _m_val="$_mv"
                break
            fi
        done < /rw_data/om/iap2/mode.conf
    fi
    if [ -z "$_m_val" ] && [ -r "$IAP2_RUN/mode" ]; then
        read_token "$IAP2_RUN/mode" _m_val
    fi
    lower_ascii_into "$_m_val" _m_val
    case "$_m_val" in
        aa|android*) CP_WMODE="aa" ;;
        carplay|cp)  CP_WMODE="carplay" ;;
        *)           CP_WMODE="both" ;;
    esac

    _ev_flag=""
    _ev_bk=""
    _ev_pl=""
    if [ -r /rw_data/om/iap2/extra.conf ]; then
        while IFS='=' read -r _ek _evv || [ -n "${_ek:-}" ]; do
            strip_ws_var _ek
            case "$_ek" in
                ev)             strip_ws_var _evv; _ev_flag="$_evv" ;;
                ev_battery_kwh) strip_ws_var _evv; _ev_bk="$_evv" ;;
                ev_plugs)       strip_ws_var _evv; _ev_pl="$_evv" ;;
            esac
        done < /rw_data/om/iap2/extra.conf
    fi
    lower_ascii_into "$_ev_flag" _ev_flag
    case "$_ev_flag" in
        0|false|off|no) CP_EVPACK="off" ;;
        *)
            if [ -n "$_ev_bk" ]; then
                lower_ascii_into "$_ev_bk" _ev_bkl
                case "$_ev_bkl" in
                    ''|auto|default) CP_EVPACK="auto" ;;
                    off|0|false|no)  CP_EVPACK="off" ;;
                    42|42.0)         CP_EVPACK="42.0" ;;
                    49|49.0)         CP_EVPACK="49.0" ;;
                    53|53.0)         CP_EVPACK="53.0" ;;
                    58|58.0)         CP_EVPACK="58.0" ;;
                    64|64.0)         CP_EVPACK="64.0" ;;
                    72.6)            CP_EVPACK="72.6" ;;
                    77.4)            CP_EVPACK="77.4" ;;
                    84|84.0)         CP_EVPACK="84.0" ;;
                    *)               CP_EVPACK="$_ev_bk" ;;
                esac
            elif [ -f /rw_data/om/iap2/no_aa_ev ]; then
                CP_EVPACK="off"
            fi
            ;;
    esac
    if [ -n "$_ev_pl" ]; then
        lower_ascii_into "$_ev_pl" _ev_pll
        case "$_ev_pll" in
            *teslasupercharger*|*nacs*) CP_EVPLUG="nacs" ;;
            *combo1*|*ccs1*)            CP_EVPLUG="ccs1" ;;
            *chademo*)                  CP_EVPLUG="chademo" ;;
            *combo2*|*ccs2*)            CP_EVPLUG="ccs2" ;;
        esac
    fi

    if [ -f /rw_data/om/iap2/vs_listen ]; then
        read_token /rw_data/om/iap2/vs_cmd _vc_v
        case "$_vc_v" in
            all)  CP_ULTRA="all" ;;
            temp) CP_ULTRA="temp" ;;
            *)    CP_ULTRA="read" ;;
        esac
    fi
    if [ -f /rw_data/om/iap2/vs_apps ] && [ ! -f /rw_data/om/iap2/vs_classic ]; then
        CP_USTYLE="apps"
    elif [ -f /rw_data/om/iap2/vs_ultra ] && [ ! -f /rw_data/om/iap2/vs_classic ]; then
        CP_USTYLE="ultra"
    fi
    hotspot_mode_into CP_HOTSPOT
    scale_status
    if [ -f "$OM_IAP2_DIR/vs_radio" ]; then
        _vr_v=""
        read_token "$OM_IAP2_DIR/vs_radio" _vr_v
        [ "$_vr_v" = "read" ] && CP_RADIO="read" || CP_RADIO="all"
    fi
    if [ -s /rw_data/om/iap2/dock.conf ]; then
        read_token /rw_data/om/iap2/dock.conf _dv_v
        case "$_dv_v" in
            1)       CP_DOCK="bottom" ;;
            stock|2) CP_DOCK="side" ;;
            0)       CP_DOCK="auto" ;;
        esac
    fi
    for _cf_c in /rw_data/om/iap2/corners.conf "$IAP2_RUN/cpaac.corners"; do
        [ -r "$_cf_c" ] || continue
        while IFS= read -r _cln || [ -n "${_cln:-}" ]; do
            case " $_cln " in
                *" masks=1 "*|*"	masks=1 "*|*" masks=1	"*|*" masks=1$_IQ_CR "*)
                    CP_CORNERS="square"
                    break 2
                    ;;
            esac
        done < "$_cf_c"
    done
    for _tf_c in /rw_data/om/iap2/theme.conf "$IAP2_RUN/cpaac.theme"; do
        [ -r "$_tf_c" ] || continue
        while IFS= read -r _tln || [ -n "${_tln:-}" ]; do
            _tln=${_tln%%#*}
            strip_ws_var _tln
            [ -n "$_tln" ] || continue
            case "$_tln" in
                theme=*) _tv=${_tln#theme=} ;;
                *)       _tv="$_tln" ;;
            esac
            strip_ws_var _tv
            lower_ascii_into "$_tv" _tv
            case "$_tv" in
                sensor|stock)     CP_THEME="sensor"; break 2 ;;
                either|both)      CP_THEME="either"; break 2 ;;
                dark|night)       CP_THEME="dark"; break 2 ;;
                light|day)        CP_THEME="light"; break 2 ;;
                vehicle|gui|auto) CP_THEME="vehicle"; break 2 ;;
            esac
        done < "$_tf_c"
    done
}

run_mock() {
    mock_init
    case "$ACTION" in
        status)
            load_proc_mounts
            build_tier12_status_json
            fast_read_carplay_settings
            freq_to_chan_into "$M_WIFI_FREQ" ch
            dbm_to_bars_into "$M_WIFI_SIG" bars
            if [ -r /proc/uptime ]; then
                read_first_line /proc/uptime _mup
                up=${_mup%%.*}
                up=${up%% *}
            else
                up=120
            fi
            if [ -r /proc/sys/kernel/hostname ]; then
                read_token /proc/sys/kernel/hostname hn
                [ -n "$hn" ] || hn="Gen5W-VM"
            else
                hn=$(hostname 2>/dev/null || echo Gen5W-VM)
            fi
            conn=false
            [ "$M_WIFI_MODE" = "ap" ] || [ "$M_WIFI_MODE" = "client" ] && conn=true
            cp_auto_b=false; [ "$M_CP_AUTO" = "1" ] && cp_auto_b=true
            cp_ap_b=false; [ "$M_CP_AP" = "1" ] && cp_ap_b=true
            cp_shim_b=false; [ "$M_CP_SHIM" = "1" ] && cp_shim_b=true
            cp_rb_b=false; [ "$M_CP_AUTO" = "1" ] && [ "$M_CP_SHIM" = "0" ] && cp_rb_b=true
            { [ -f "$RUNDIR/sli.boot" ] || [ -f "$RUNDIR/lka.boot" ] || [ -f "$RUNDIR/hud.boot" ]; } && cp_rb_b=true
            ssh_b=false; [ "$M_SSH" = "1" ] && ssh_b=true
            cf_en=false; confirm_skip_enabled && cf_en=true
            cf_bd=false; confirm_is_bound && cf_bd=true
            ssh_cmd_m=""
            [ -n "$M_WIFI_IP" ] && ssh_cmd_m="ssh -p $SSH_PORT sinon@$M_WIFI_IP"
            [ "$conn" = "true" ] && _m_wst="COMPLETED" || _m_wst="DISCONNECTED"
            [ "$M_WIFI_MODE" = "ap" ] && _m_apc=1 || _m_apc=0
            _m_ip="$M_WIFI_IP"; _m_mode="$M_WIFI_MODE"; _m_ssid="$M_WIFI_SSID"; _m_bssid="$M_WIFI_BSSID"
            _m_sec="$M_WIFI_SEC"; _m_gw="$M_WIFI_GW"
            jesc_var CP_WMODE; jesc_var CP_EVPACK; jesc_var CP_EVPLUG
            jesc_var CP_ULTRA; jesc_var CP_USTYLE; jesc_var CP_DOCK; jesc_var CP_CORNERS; jesc_var CP_THEME
            jesc_var _m_ip; jesc_var ssh_cmd_m; jesc_var _m_mode; jesc_var _m_ssid
            jesc_var _m_bssid; jesc_var _m_sec; jesc_var _m_gw; jesc_var hn
            printf '{"ok":true,"mock":true,"settings":{"lang":"%s","lang_mode":"%s","detected_lang":"%s","brand_mode":"%s","detected_brand":"%s","active_brand":"%s"},"confirm":{"skip_enabled":%s,"bound":%s},%s,"carplay":{"installed":true,"autostart":%s,"service_enabled":true,"shim_loaded":%s,"iap2bt_running":%s,"ap_active":%s,"starting":false,"start_stopped":false,"wiredboot":false,"hudshim_loaded":true,"hudshim_active":%s,"hudshim_enabled":true,"ap_ssid":"IONIQ6-CarPlay","reboot_pending":%s,"waiting_adapter":false,"ev_soc":"","wireless_mode":"%s","ev_pack":"%s","ev_plug":"%s","ultra_mode":"%s","ultra_style":"%s","ultra_ready":%s,"split_screen":%s,"dock_mode":"%s","corners_mode":"%s","theme_mode":"%s","hotspot_mode":"%s","scale":"%s","scale_ultra":"%s","radio_mode":"%s","radio_ready":%s},"ssh":{"running":%s,"port":%d,"binary_present":true,"ip":"%s","cmd":"%s"},"wifi":{"has_radio":true,"has_hw":true,"iface":"wlan0","mode":"%s","connected":%s,"ssid":"%s","bssid":"%s","ipv4":"%s","ipv6_ll":"fe80::292:a5ff:fe5d:5b5e","mac":"00:92:a5:5d:5b:5e","freq_mhz":%d,"channel":%d,"signal_dbm":%d,"signal_bars":%d,"wpa_state":"%s","security":"%s","gateway":"%s","ap_clients":%d,"rx_bytes":1843200,"tx_bytes":4920110},"system":{"uptime_s":%s,"hostname":"%s","fw_version":"CE_E.EUR.S5W_L.001.001.260128","car_type":"55","lcd_type":"4","app_version":"v2.8"}}\n' \
                "$CUR_LANG" "$CUR_LANG_MODE" "$CUR_DET_LANG" "$CUR_BRAND_MODE" "$CUR_DET_BRAND" "$CUR_ACT_BRAND" "$cf_en" "$cf_bd" "$T12_JSON" \
                "$cp_auto_b" "$cp_shim_b" "$cp_ap_b" "$cp_ap_b" "$cp_ap_b" "$cp_rb_b" "$CP_WMODE" "$CP_EVPACK" "$CP_EVPLUG" "$CP_ULTRA" "$CP_USTYLE" "$CP_ULTRA_READY" "$CP_SPLIT" "$CP_DOCK" "$CP_CORNERS" "$CP_THEME" "$CP_HOTSPOT" "$CP_SCALE" "$CP_SCALE_ULTRA" "$CP_RADIO" "$CP_RADIO_READY" \
                "$ssh_b" "$SSH_PORT" "$_m_ip" "$ssh_cmd_m" \
                "$_m_mode" "$conn" "$_m_ssid" "$_m_bssid" \
                "$_m_ip" "$M_WIFI_FREQ" "$ch" "$M_WIFI_SIG" "$bars" \
                "$_m_wst" "$_m_sec" "$_m_gw" "$_m_apc" \
                "$up" "$hn"
            ;;
        carplay_enable|carplay_live_on)
            M_CP_AUTO=1
            M_CP_AP=1
            M_WIFI_MODE=ap
            M_WIFI_SSID="IONIQ6-CarPlay"
            M_WIFI_BSSID="00:92:a5:5d:5b:5e"
            M_WIFI_IP="192.168.68.150"
            M_WIFI_GW="192.168.68.1"
            M_WIFI_FREQ=5745
            M_WIFI_SIG=-42
            M_WIFI_SEC="WPA2-PSK"
            mock_save
            printf '{"ok":true,"reboot_required":false,"message":"%s"}\n' "$(msg cp_live_on)"
            ;;
        carplay_disable|carplay_live_off)
            M_CP_AP=0
            if [ "$M_WIFI_MODE" = "ap" ]; then
                M_WIFI_MODE=disconnected
                M_WIFI_SSID=""
                M_WIFI_IP=""
                M_WIFI_GW=""
                M_WIFI_FREQ=0
                M_WIFI_SIG=0
                M_WIFI_SEC=""
            fi
            mock_save
            printf '{"ok":true,"reboot_required":false,"message":"%s"}\n' "$(msg cp_live_off)"
            ;;
        carplay_autostart_on)
            M_CP_AUTO=1
            mock_save
            printf '{"ok":true,"message":"%s"}\n' "$(msg cp_autostart_on)"
            ;;
        carplay_autostart_off)
            M_CP_AUTO=0
            mock_save
            printf '{"ok":true,"message":"%s"}\n' "$(msg cp_autostart_off)"
            ;;
        carplay_hudshim_on)
            printf '{"ok":true,"hudshim_enabled":true,"message":"%s"}\n' "$(msg cp_hudshim_on)"
            ;;
        carplay_hudshim_off)
            printf '{"ok":true,"hudshim_enabled":false,"message":"%s"}\n' "$(msg cp_hudshim_off)"
            ;;
        carplay_switch)
            printf '{"ok":true,"message":"%s"}\n' "$(jesc "$(msg cp_switch_sent "${IQ_EXTRA:-}")")"
            ;;
        carplay_mode)
            cmd_carplay_mode
            ;;
        carplay_ev)
            cmd_carplay_ev
            ;;
        ssh_enable)
            M_SSH=1
            mock_save
            printf '{"ok":true,"running":true,"port":%d,"ip":"%s","message":"%s"}\n' \
                "$SSH_PORT" "$(jesc "$M_WIFI_IP")" "$(msg ssh_enabled "$SSH_PORT")"
            ;;
        ssh_disable)
            M_SSH=0
            mock_save
            printf '{"ok":true,"running":false,"port":%d,"message":"%s"}\n' "$SSH_PORT" "$(msg ssh_disabled)"
            ;;
        wifi_scan)
            if [ "$M_WIFI_MODE" = "ap" ]; then
                printf '{"ok":true,"ap_active":true,"message":"%s","networks":[]}\n' "$(msg wifi_ap_busy)"
                return
            fi
            s1=false; saved_has "Casa_5G" && s1=true
            s2=false; saved_has "iPhone di Ian" && s2=true
            s3=false; saved_has "Garage_WiFi" && s3=true
            printf '{"ok":true,"ap_active":false,"networks":['
            printf '{"ssid":"Casa_5G","bssid":"aa:bb:cc:11:22:33","freq_mhz":5180,"channel":36,"signal_dbm":-48,"signal_bars":4,"security":"WPA2","bands":"2.4 + 5 GHz","saved":%s},' "$s1"
            printf '{"ssid":"iPhone di Ian","bssid":"aa:bb:cc:44:55:66","freq_mhz":5220,"channel":44,"signal_dbm":-56,"signal_bars":3,"security":"WPA2/WPA3","bands":"5 GHz","saved":%s},' "$s2"
            printf '{"ssid":"Garage_WiFi","bssid":"aa:bb:cc:77:88:99","freq_mhz":2437,"channel":6,"signal_dbm":-68,"signal_bars":2,"security":"WPA2","bands":"2.4 GHz","saved":%s},' "$s3"
            printf '{"ssid":"Guest_Open","bssid":"aa:bb:cc:aa:bb:cc","freq_mhz":2412,"channel":1,"signal_dbm":-81,"signal_bars":1,"security":"OPEN","bands":"2.4 GHz","saved":false}'
            printf ']}\n'
            ;;
        wifi_saved)
            emit_saved_json
            ;;
        wifi_connect)
            ssid=${IQ_SSID:-}
            psk=${IQ_PSK:-}
            if [ -z "$ssid" ]; then
                printf '{"ok":false,"error":"empty_ssid","message":"%s"}\n' "$(msg wifi_empty_ssid)"
                return
            fi
            M_CP_AP=0
            M_WIFI_MODE=client
            M_WIFI_SSID="$ssid"
            M_WIFI_BSSID="aa:bb:cc:11:22:33"
            M_WIFI_IP="192.168.1.142"
            M_WIFI_GW="192.168.1.1"
            M_WIFI_FREQ=5180
            M_WIFI_SIG=-49
            M_WIFI_SEC="$( [ -n "$psk" ] && echo WPA2-PSK || echo OPEN )"
            saved_put "$ssid" "$psk" "$M_WIFI_SEC"
            mock_save
            printf '{"ok":true,"ssid":"%s","ipv4":"%s","message":"%s"}\n' \
                "$(jesc "$ssid")" "$M_WIFI_IP" "$(jesc "$(msg wifi_connected "$ssid" "$M_WIFI_IP")")"
            ;;
        wifi_disconnect)
            M_WIFI_MODE=disconnected
            M_WIFI_SSID=""
            M_WIFI_IP=""
            M_WIFI_GW=""
            M_WIFI_FREQ=0
            M_WIFI_SIG=0
            M_WIFI_SEC=""
            mock_save
            printf '{"ok":true,"message":"%s"}\n' "$(msg wifi_disconnected)"
            ;;
        wifi_forget)
            saved_del "${IQ_SSID:-}"
            printf '{"ok":true,"message":"%s"}\n' "$(msg wifi_forgot_saved)"
            ;;
        system_reboot)
            printf '{"ok":true,"message":"%s"}\n' "$(msg reboot_mock)"
            ;;
        set_lang)
            cmd_set_lang
            ;;
        set_vehicle)
            cmd_set_vehicle
            ;;
        set_brand)
            cmd_set_brand
            ;;
        sync_syslang)
            cmd_sync_syslang
            ;;
        confirm_enable)
            cmd_confirm_enable
            ;;
        confirm_disable)
            cmd_confirm_disable
            ;;
        fastboot_enable)   cmd_fastboot_enable ;;
        fastboot_disable)  cmd_fastboot_disable ;;
        autoproj_enable)   cmd_autoproj_enable ;;
        autoproj_disable)  cmd_autoproj_disable ;;
        carplay_ultra)       cmd_carplay_ultra ;;
        carplay_ultra_style) cmd_carplay_ultra_style ;;
        carplay_radio)       cmd_carplay_radio ;;
        carplay_dock)        cmd_carplay_dock ;;
        carplay_corners)   cmd_carplay_corners ;;
        carplay_theme)     cmd_carplay_theme ;;
        carplay_hotspot)   cmd_carplay_hotspot ;;
        mute_pause)        cmd_mute_pause ;;
        multitouch)        cmd_multitouch ;;
        carplay_scale)     cmd_carplay_scale ;;
        carplay_front)     cmd_carplay_front ;;
        carplay_wait)      cmd_carplay_wait ;;
        precond_start)     cmd_precond_start ;;
        precond_stop)      cmd_precond_stop ;;
        precond_toggle)    cmd_precond_toggle ;;
        precond_auto)      cmd_precond_auto ;;
        precond_min_soc)   cmd_precond_min_soc ;;
        precond_max_min)   cmd_precond_max_min ;;
        ota_enable)        cmd_ota_enable ;;
        ota_disable)       cmd_ota_disable ;;
        starkey_mode)      cmd_starkey_mode ;;
        starkey_toggle)    cmd_starkey_toggle ;;
        wheelkey_mode)     cmd_wheelkey_mode ;;
        mapkey_mode)       cmd_mapkey_mode ;;
        navkey_mode)       cmd_navkey_mode ;;
        mediakey_mode)     cmd_mediakey_mode ;;
        modekey_mode)      cmd_modekey_mode ;;
        swrc_swap)         cmd_swrc_swap ;;
        dual_nav)          cmd_dual_nav ;;
        tbt_source)        cmd_tbt_source ;;
        aa_dpi)            cmd_aa_dpi ;;
        sli_mode)          cmd_sli_mode ;;
        sli_trigger)       cmd_sli_trigger ;;
        faw_set)           cmd_faw_set ;;
        faw_trigger)       cmd_faw_trigger ;;
        lka_set)           cmd_lka_set ;;
        lka_trigger)       cmd_lka_trigger ;;
        hud_set)           cmd_hud_set ;;
        hud_trigger)       cmd_hud_trigger ;;
        autoheat_set)      cmd_autoheat_set ;;
        autoheat_trigger)  cmd_autoheat_trigger ;;
        rclimate_set)      cmd_rclimate_set ;;
        rclimate_seats)    cmd_rclimate_seats ;;
        rclimate_extend)   cmd_rclimate_extend ;;
        rclimate_log)      cmd_rclimate_log ;;
        statusbar_enable)  cmd_statusbar_enable ;;
        statusbar_disable) cmd_statusbar_disable ;;
        evpanel_enable)    cmd_evpanel_enable ;;
        evpanel_disable)   cmd_evpanel_disable ;;
        evpanel_slot)      cmd_evpanel_slot ;;
        evpanel_hero)      cmd_evpanel_hero ;;
        fuelpanel_slot)    cmd_fuelpanel_slot ;;
        service_remind)    cmd_service_remind ;;
        drives_record)     cmd_drives_record ;;
        drives_list)       cmd_drives_list ;;
        drives_export)     cmd_drives_export ;;
        drives_clear)      cmd_drives_clear ;;
        drivedata_set)     cmd_drivedata_set ;;
        drivedata_price)   cmd_drivedata_price ;;
        popup_test)        cmd_popup_test ;;
        canlog_start)      cmd_canlog_start ;;
        canlog_stop)       cmd_canlog_stop ;;
        canlog_mark)       cmd_canlog_mark ;;
        radiolog_start)    cmd_radiolog_start ;;
        radiolog_stop)     cmd_radiolog_stop ;;
        logs_list)         cmd_logs_list ;;
        logs_read)         cmd_logs_read ;;
        logs_export)       cmd_logs_export ;;
        logs_delete)       cmd_logs_delete ;;
        logs_clear)        cmd_logs_clear ;;
        usb_list)          cmd_usb_list ;;
        usb_run)           cmd_usb_run ;;
        bootlogo_set)      cmd_bootlogo_set ;;
        bootlogo_restore)  cmd_bootlogo_restore ;;
        avatar_list)       cmd_avatar_list ;;
        avatar_set)        cmd_avatar_set ;;
        avatar_restore)    cmd_avatar_restore ;;
        *)
            printf '{"ok":false,"error":"unknown_action"}\n'
            ;;
    esac
}

if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
    run_mock
    exit 0
fi

# ============================================================================
# REAL HEAD UNIT IMPLEMENTATION (Gen5W_L 260128)
# ============================================================================

find_dropbear() {
    for p in "$LAN_DIR/dropbearmulti" "$BASE/bin/dropbearmulti" /usr/sbin/dropbearmulti /usr/sbin/dropbear; do
        [ -x "$p" ] && { echo "$p"; return 0; }
    done
    return 1
}

has_dropbear() {
    for _dbp in "$LAN_DIR/dropbearmulti" "$BASE/bin/dropbearmulti" /usr/sbin/dropbearmulti /usr/sbin/dropbear; do
        [ -x "$_dbp" ] && return 0
    done
    return 1
}

ssh_is_running() {
    for _tcpf in /proc/net/tcp /proc/net/tcp6; do
        [ -r "$_tcpf" ] || continue
        while IFS=' ' read -r _tsl _tloc _trem _tst _trest; do
            case "${_tloc:-}:${_tst:-}" in
                *:08AE:0A|*:08ae:0A) return 0 ;;
            esac
        done < "$_tcpf"
    done
    if [ -r "$LAN_DIR/db.pid" ]; then
        read_token "$LAN_DIR/db.pid" _dp
        [ -n "$_dp" ] && kill -0 "$_dp" 2>/dev/null && return 0
    fi
    return 1
}

shim_is_loaded() {
    [ ! -f "$IAP2_RUN/cpaac.off" ] || return 1
    if mounts_has_target "/app/lib/libCarPlayAppFramework.so"; then
        return 0
    fi
    _app_ps=$(pidof AppProjection 2>/dev/null || echo "")
    set -- $_app_ps
    _app_p=${1:-}
    [ -n "$_app_p" ] && [ -r "$IAP2_RUN/cpaac.log" ] && grep -q "loaded into pid $_app_p " "$IAP2_RUN/cpaac.log" 2>/dev/null
}

hudshim_is_loaded() {
    _mmps=$(pidof micommanager_userspace 2>/dev/null || echo "")
    set -- $_mmps
    _mmp=${1:-}
    [ -n "$_mmp" ] && [ -r "/proc/$_mmp/maps" ] || return 1
    while IFS= read -r _mmln; do
        case "$_mmln" in
            *"/rw_data/om/mm/libdlt.real.so"*) return 0 ;;
        esac
    done < "/proc/$_mmp/maps"
    return 1
}

hudshim_is_active() {
    hudshim_is_loaded && [ ! -f "$IAP2_RUN/hudshim.off" ]
}

resolve_carplay_ssid_into() {
    for _cf in /rw_data/om/b/iap2bt.conf /rw_data/om/iap2/boot.conf /rw_data/om/iap2/AP.txt; do
        [ -r "$_cf" ] || continue
        while IFS= read -r _sln || [ -n "${_sln:-}" ]; do
            case "$_sln" in
                ssid=*)
                    _sv=${_sln#ssid=}
                    _sv=${_sv%"$_IQ_CR"}
                    if [ -n "$_sv" ]; then
                        eval "$1=\$_sv"
                        return 0
                    fi
                    ;;
            esac
        done < "$_cf"
    done
    for _af in /rw_data/om/iap2/boot-ap.conf /etc/wpa_supplicant/wpa_ap.conf; do
        [ -r "$_af" ] || continue
        while IFS= read -r _aln || [ -n "${_aln:-}" ]; do
            case "$_aln" in
                *ssid=\"*\"*)
                    _av=${_aln#*ssid=\"}
                    _av=${_av%%\"*}
                    if [ -n "$_av" ]; then
                        eval "$1=\$_av"
                        return 0
                    fi
                    ;;
            esac
        done < "$_af"
    done
    _vcache="$RUN_IQ/vbt_ssid.cache"
    if [ -r "$_vcache" ]; then
        read_first_line "$_vcache" _vcs
        if [ -n "$_vcs" ]; then
            eval "$1=\$_vcs"
            return 0
        fi
    fi
    _vbt=""
    if [ -r /app/data/vbt/VBTConfig.json ]; then
        _vbt=$(tr -d '\r\n' < /app/data/vbt/VBTConfig.json 2>/dev/null | sed -n 's/.*"Default Device Name"[^"]*"\([^"]*\)".*/\1/p')
    fi
    case "$_vbt" in
        *[Ii]nster*)                _def_s="Inster-CarPlay" ;;
        *[Ii][Oo][Nn][Ii][Qq]*5*)   _def_s="IONIQ5-CarPlay" ;;
        *[Ii][Oo][Nn][Ii][Qq]*6*)   _def_s="IONIQ6-CarPlay" ;;
        *[Ee][Vv]6*)                _def_s="EV6-CarPlay" ;;
        *[Nn]iro*)                  _def_s="Niro-CarPlay" ;;
        *[Ss]portage*)              _def_s="Sportage-CarPlay" ;;
        *[Cc]eed*|*[Xx][Cc]eed*)    _def_s="Ceed-CarPlay" ;;
        *[Ss]orento*)               _def_s="Sorento-CarPlay" ;;
        *[Kk]ia*)                   _def_s="Kia-CarPlay" ;;
        *[Ii]30*)                   _def_s="i30-CarPlay" ;;
        *[Ee]lantra*|*[Aa]vante*)   _def_s="Elantra-CarPlay" ;;
        *)                          _def_s="Hyundai-CarPlay" ;;
    esac
    # "Soul" is LG's placeholder early in a boot: use it for now, but read the name again next time
    case "$_vbt" in
        ''|[Ss][Oo][Uu][Ll]) [ "$(get_model)" != "elantra" ] || _def_s="Elantra-CarPlay" ;;
        *) printf '%s\n' "$_def_s" > "$_vcache" 2>/dev/null || true ;;
    esac
    eval "$1=\$_def_s"
}

resolve_carplay_ssid() {
    resolve_carplay_ssid_into _rcs_out
    printf '%s' "$_rcs_out"
}

# Return 0 if internal Broadcom PCIe (0x14e4) or SDIO Wi-Fi hardware exists on this Gen5W_L PCB.
# Many Kia EV6 PCBs omit the internal Broadcom module completely (#36); probing bcmdhd.ko there
# fails with -EPERM ("Operation not permitted") and would otherwise block Wi-Fi scans for 10 s.
has_internal_brcm_wifi() {
    for _pv in /sys/bus/pci/devices/*/vendor; do
        [ -r "$_pv" ] || continue
        read_token "$_pv" _pvid
        case "$_pvid" in
            0x14e4|0X14E4) return 0 ;;
        esac
    done
    for _sd in /sys/bus/sdio/devices/*; do
        [ -e "$_sd" ] && return 0
    done
    return 1
}

ensure_wifi_driver() {
    W=$(first_wl)
    if [ -n "$W" ]; then
        printf '%s' "$W"
        return 0
    fi
    if ! has_internal_brcm_wifi; then
        if [ -s "$OM_IAP2_DIR/usb-wifi/usb-wifi.sh" ]; then
            /bin/sh "$OM_IAP2_DIR/usb-wifi/usb-wifi.sh" load >> "$LOG_FILE" 2>&1 || true
            W=$(first_wl)
            if [ -n "$W" ]; then
                printf '%s' "$W"
                return 0
            fi
        fi
        log "wifi: no internal Broadcom radio and no supported USB Wi-Fi interface present"
        return 1
    fi
    log "loading bcmdhd driver with Gen5W_L firmware/nvram args"
    modprobe cfg80211 2>> "$LOG_FILE" || true
    modprobe bcmdhd firmware_path=/lib/firmware/bcmdhd/rtecdc.bin nvram_path=/lib/firmware/bcmdhd/nvram.txt iface_name=wlan0 2>> "$LOG_FILE" || \
        insmod "/lib/modules/$(uname -r)/kernel/drivers/net/wireless/bcmdhd/bcmdhd.ko" firmware_path=/lib/firmware/bcmdhd/rtecdc.bin nvram_path=/lib/firmware/bcmdhd/nvram.txt iface_name=wlan0 2>> "$LOG_FILE" || \
        modprobe bcmdhd 2>> "$LOG_FILE" || true
    _wi=0
    while [ "$_wi" -lt 40 ]; do
        W=$(first_wl)
        [ -n "$W" ] && { printf '%s' "$W"; return 0; }
        sleep 0.25 2>/dev/null || sleep 1
        _wi=$((_wi + 1))
    done
    return 1
}

stop_udhcpc() {
    _if=$1
    if [ -n "$_if" ] && [ -f "/run/udhcpc.$_if.pid" ]; then
        _up=$(cat "/run/udhcpc.$_if.pid" 2>/dev/null || echo "")
        [ -n "$_up" ] && kill "$_up" 2>/dev/null || true
        rm -f "/run/udhcpc.$_if.pid" 2>/dev/null || true
    fi
    [ -n "$_if" ] && pkill -f "udhcpc.*$_if" 2>/dev/null || true
}
ap_wpa_pids() {
    for p in $(pidof wpa_supplicant 2>/dev/null); do
        _cmd=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null || echo "")
        [ -n "$_cmd" ] || continue
        case " $_cmd " in
            *" -u "*|*" -e /rw_data/wifi"*|*"/tmp/wpa.conf"*|*"/tmp/wpa_scan.conf"*) ;;
            *) echo "$p" ;;
        esac
    done
}

sta_wpa_pids() {
    for p in $(pidof wpa_supplicant 2>/dev/null); do
        _cmd=$(tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null || echo "")
        [ -n "$_cmd" ] || continue
        case " $_cmd " in
            *" -u "*|*" -e /rw_data/wifi"*|*"/tmp/wpa.conf"*|*"/tmp/wpa_scan.conf"*) echo "$p" ;;
        esac
    done
}

# True ONLY when an AP wpa_supplicant is actually running (bcmdhd leaves stale 'type AP' after kill!)
ap_is_actually_running() {
    [ -n "$(ap_wpa_pids)" ]
}
# On air, or on its way: addioCable is starting it, or bringing it back after the last failed connection (10-20 s).
ap_is_up_or_coming() {
    ap_is_actually_running || pgrep -f 'iap2_bridge\.sh ap-restore' >/dev/null 2>&1 || pgrep -f 'iap2_bridge\.sh bootrun' >/dev/null 2>&1
}

# Switch bcmdhd wlan0 cleanly from stale AP mode back to managed (station) mode so scan & connect work!
ensure_managed_mode() {
    W=$1
    [ -n "$W" ] || return 1
    cur_type=$(iw dev "$W" info 2>/dev/null | awk '/type/{print $2; exit}')
    if [ -n "$cur_type" ] && [ "$cur_type" != "managed" ]; then
        log "switching $W from $cur_type to managed mode"
        ip link set "$W" down 2>/dev/null || true
        iw dev "$W" set type managed 2>> "$LOG_FILE" || true
        ip link set "$W" up 2>/dev/null || true
        sleep 1
    else
        ip link set "$W" up 2>/dev/null || true
    fi
    # addioCable sets scansuppress 1 for its hotspot and the chip keeps it after the AP stops: every scan then
    # fails with BCME_EPERM (-26), seen here as -EAGAIN (-11). The next hotspot start sets it to 1 again.
    if has_internal_brcm_wifi && command -v wl >/dev/null 2>&1; then
        wl -i "$W" scansuppress 0 >/dev/null 2>&1 || true
        log "client mode on $W: scansuppress=$(wl -i "$W" scansuppress 2>&1 | tr '\n' ' ')"
    fi
}

# Stop live CarPlay AP + ap_keeper + iap2bt + dhcpd + dltkeeper + sniff + flight_watch WITHOUT touching libcpaac.so or /tmp/vbtd!
stop_carplay_ap_live() {
    log "stopping live CarPlay AP, ap_keeper, dhcpd, iap2bt, flight_watch"
    # Prevent owner-access.service 10s watchdog from respawning a rogue AP over client Wi-Fi
    systemctl stop owner-access.service 2>/dev/null || true
    for pf in "$IAP2_RUN/apkeeper.pid" "$IAP2_RUN/bootrun.pid" "$IAP2_RUN/dhcpd.pid" "$IAP2_RUN/pid" "$IAP2_RUN/wpa5.pid" "$IAP2_RUN/chanmon.pid" "$IAP2_RUN/dltkeeper.pid" "$IAP2_RUN/sniff.pid" "$IAP2_RUN/flightwatch.pid" "$IAP2_RUN/flightwatch-dbus.pid"; do
        if [ -f "$pf" ]; then
            p=$(cat "$pf" 2>/dev/null)
            [ -n "$p" ] && kill "$p" 2>/dev/null || true
            rm -f "$pf" 2>/dev/null
        fi
    done
    pkill -f 'iap2_bridge\.sh apkeeper' 2>/dev/null || true
    pkill -f 'iap2_bridge\.sh bootrun' 2>/dev/null || true
    pkill -f 'iap2_bridge\.sh ap-restore' 2>/dev/null || true      # it would take the radio back in the middle of the next attempt
    pkill -f 'iap2_bridge\.sh chanmon' 2>/dev/null || true
    pkill -f 'iap2_bridge\.sh dltkeeper' 2>/dev/null || true
    pkill -f 'flight_watch\.sh' 2>/dev/null || true
    pkill -x iap2bt 2>/dev/null || killall iap2bt 2>/dev/null || true
    killall udhcpd dnsmasq 2>/dev/null || true
    _ap_p=$(ap_wpa_pids)
    if [ -n "$_ap_p" ]; then
        for p in $_ap_p; do kill "$p" 2>/dev/null || true; done
        sleep 1
        for p in $(ap_wpa_pids); do kill -9 "$p" 2>/dev/null || true; done
    fi
    rm -f /var/run/wpa_supplicant/wlan0 /tmp/wpa_ap_ctrl/wlan0 2>/dev/null || true
    # Release cluster TBT filter while CarPlay is paused so stock AppNavi compass works cleanly
    mkdir -p "$IAP2_RUN" 2>/dev/null || true
    : > "$IAP2_RUN/hudshim.off" 2>/dev/null || true
    chmod 644 "$IAP2_RUN/hudshim.off" 2>/dev/null || true
    chsmack -a '*' "$IAP2_RUN/hudshim.off" 2>/dev/null || true
    rm -f /run/om_hud_own 2>/dev/null || true
    W=$(first_wl)
    if [ -n "$W" ]; then
        stop_udhcpc "$W"
        ip -4 addr flush dev "$W" 2>/dev/null || true
        ensure_managed_mode "$W"
    fi
}

# Race-free Wi-Fi operation lock (atomic mkdir + uptime-based stale reap; no BusyBox find -mmin)
acquire_wifi_lock() {
    _now=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        printf '%s %s\n' "$$" "$_now" > "$LOCK_DIR/pid" 2>/dev/null || true
        return 0
    fi
    sleep 1
    _now=$(cut -d. -f1 /proc/uptime 2>/dev/null || echo 0)
    _info=$(cat "$LOCK_DIR/pid" 2>/dev/null || echo "")
    lpid=$(printf '%s' "$_info" | awk '{print $1}')
    lts=$(printf '%s' "$_info" | awk '{print $2}')
    if [ -n "$lpid" ] && kill -0 "$lpid" 2>/dev/null && grep -q 'ioniqapp-ctl' "/proc/$lpid/cmdline" 2>/dev/null; then
        case "$lts" in
            ''|*[!0-9]*) return 1 ;;
            *)
                if [ "$((_now - lts))" -lt 60 ]; then
                    return 1
                fi
                ;;
        esac
    fi
    rm -rf "$LOCK_DIR" 2>/dev/null || true
    if mkdir "$LOCK_DIR" 2>/dev/null; then
        printf '%s %s\n' "$$" "$_now" > "$LOCK_DIR/pid" 2>/dev/null || true
        return 0
    fi
    return 1
}

release_wifi_lock() {
    _cur=$(awk '{print $1}' "$LOCK_DIR/pid" 2>/dev/null || echo "")
    [ "$_cur" = "$$" ] && rm -rf "$LOCK_DIR" 2>/dev/null || true
}
ensure_ssh_fw_open() {
    W=${1:-}
    if command -v iptables >/dev/null 2>&1; then
        if [ -n "$W" ]; then
            while iptables -D INPUT -i "$W" -p tcp --dport "$SSH_PORT" -j DROP 2>/dev/null; do :; done
        fi
        iptables -C INPUT -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null || iptables -I INPUT 1 -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null || true
        iptables -C OUTPUT -p tcp --sport "$SSH_PORT" -j ACCEPT 2>/dev/null || iptables -I OUTPUT 1 -p tcp --sport "$SSH_PORT" -j ACCEPT 2>/dev/null || true
    fi
    if command -v ip6tables >/dev/null 2>&1; then
        if [ -n "$W" ]; then
            while ip6tables -D INPUT -i "$W" -p tcp --dport "$SSH_PORT" -j DROP 2>/dev/null; do :; done
        fi
        ip6tables -C INPUT -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null || ip6tables -I INPUT 1 -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null || true
        ip6tables -C OUTPUT -p tcp --sport "$SSH_PORT" -j ACCEPT 2>/dev/null || ip6tables -I OUTPUT 1 -p tcp --sport "$SSH_PORT" -j ACCEPT 2>/dev/null || true
    fi
}

close_ssh_fw() {
    if command -v iptables >/dev/null 2>&1; then
        while iptables -D INPUT -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null; do :; done
        while iptables -D OUTPUT -p tcp --sport "$SSH_PORT" -j ACCEPT 2>/dev/null; do :; done
    fi
    if command -v ip6tables >/dev/null 2>&1; then
        while ip6tables -D INPUT -p tcp --dport "$SSH_PORT" -j ACCEPT 2>/dev/null; do :; done
        while ip6tables -D OUTPUT -p tcp --sport "$SSH_PORT" -j ACCEPT 2>/dev/null; do :; done
    fi
}

ensure_firewall_wlan() {
    W=$1
    if command -v iptables >/dev/null 2>&1; then
        if iptables -C INPUT -i "$W" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || \
           iptables -I INPUT 1 -i "$W" -m state --state ESTABLISHED,RELATED -j ACCEPT 2>/dev/null; then
            :
        else
            iptables -C INPUT -i "$W" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || \
            iptables -I INPUT 1 -i "$W" -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT 2>/dev/null || true
        fi
        iptables -C OUTPUT -o "$W" -j ACCEPT 2>/dev/null || iptables -I OUTPUT 1 -o "$W" -j ACCEPT 2>/dev/null || true
    fi
}

cmd_status() {
    load_proc_mounts
    first_wl_into W
    has_radio=false
    [ -n "$W" ] && has_radio=true
    has_wifi_hw="$has_radio"
    if [ "$has_wifi_hw" = "false" ] && has_internal_brcm_wifi; then
        has_wifi_hw=true
    fi

    cp_installed=false; [ -x "$OM_IAP2_DIR/iap2_bridge.sh" ] && cp_installed=true
    cp_autostart=false; [ -f "$OM_IAP2_DIR/autostart" ] && cp_autostart=true
    cp_svc=false
    if [ -e /etc/systemd/system/multi-user.target.wants/om-iap2-boot.service ] || \
       [ -L /etc/systemd/system/multi-user.target.wants/om-iap2-boot.service ] || \
       [ -e /lib/systemd/system/multi-user.target.wants/om-iap2-boot.service ]; then
        cp_svc=true
    fi
    cp_shim=false; shim_is_loaded && cp_shim=true
    cp_iap2bt=false; pidof iap2bt >/dev/null 2>&1 && cp_iap2bt=true
    cp_wiredboot=false; [ -f /rw_data/om/iap2/wiredboot ] && cp_wiredboot=true
    cp_starting=false; bridge_starting && cp_starting=true
    cp_stopped=false; start_is_stopped && cp_stopped=true
    cp_hud_loaded=false; hudshim_is_loaded && cp_hud_loaded=true
    cp_hud_active=false; [ "$cp_hud_loaded" = "true" ] && [ ! -f "$IAP2_RUN/hudshim.off" ] && cp_hud_active=true
    cp_hud_enabled=true; [ -f /rw_data/om/iap2/nohudshim ] && cp_hud_enabled=false
    ev_soc=""
    [ -r /rw_data/om/ev-soc ] && read_token /rw_data/om/ev-soc ev_soc

    resolve_carplay_ssid_into ap_ssid
    wifi_mode="no_radio"
    wifi_conn=false
    wifi_ssid=""
    wifi_bssid=""
    wifi_ip=""
    wifi_ip6=""
    wifi_mac=""
    wifi_freq=0
    wifi_chan=0
    wifi_sig=0
    wifi_bars=0
    wifi_state="UNAVAILABLE"
    wifi_sec=""
    wifi_gw=""
    wifi_rx=0
    wifi_tx=0
    ap_clients=0
    ap_active=false

    if [ "$has_radio" = "true" ]; then
        wifi_mode="disconnected"
        wifi_state="DISCONNECTED"
        read_token "/sys/class/net/$W/address" wifi_mac
        read_token "/sys/class/net/$W/statistics/rx_bytes" wifi_rx
        read_token "/sys/class/net/$W/statistics/tx_bytes" wifi_tx
        [ -n "$wifi_rx" ] || wifi_rx=0
        [ -n "$wifi_tx" ] || wifi_tx=0

        _ip_out=$(ip -o addr show dev "$W" 2>/dev/null || echo "")
        if [ -n "$_ip_out" ]; then
            OIFS=$IFS; IFS='
'
            for _ipl in $_ip_out; do
                IFS=$OIFS
                case "$_ipl" in
                    *" inet "*)
                        if [ -z "$wifi_ip" ]; then
                            _t=${_ipl#* inet }
                            wifi_ip=${_t%%/*}
                        fi
                        ;;
                    *" inet6 "*" scope link"*)
                        if [ -z "$wifi_ip6" ]; then
                            _t=${_ipl#* inet6 }
                            wifi_ip6=${_t%%/*}
                        fi
                        ;;
                esac
            done
            IFS=$OIFS
        fi
        if [ -r /proc/net/route ]; then
            while IFS='	 ' read -r _rif _rdst _rgw _rfl _rrest; do
                if [ "${_rif:-}" = "$W" ] && [ "${_rdst:-}" = "00000000" ] && [ "${_rgw:-00000000}" != "00000000" ]; then
                    _gh=${_rgw}
                    if [ "${#_gh}" -eq 8 ]; then
                        _g1=$((0x${_gh#??????}))
                        _t2=${_gh%??}; _g2=$((0x${_t2#????}))
                        _t3=${_gh%????}; _g3=$((0x${_t3#??}))
                        _g4=$((0x${_gh%??????}))
                        wifi_gw="$_g1.$_g2.$_g3.$_g4"
                        break
                    fi
                fi
            done < /proc/net/route
        else
            wifi_gw=$(ip route show dev "$W" 2>/dev/null | awk '$1=="default"{print $3; exit}')
        fi

        _ap_running=0
        ap_is_actually_running && _ap_running=1

        # Only query control sockets belonging to live wpa_supplicant processes
        wstat=""
        for cdir in "$WPA_CTRL" /var/run/wpa_supplicant /tmp/wpa_ap_ctrl; do
            if [ -e "$cdir/$W" ]; then
                wstat=$(wpa_cli -p "$cdir" -i "$W" status 2>/dev/null || echo "")
                [ -n "$wstat" ] && break
            fi
        done

        if [ -n "$wstat" ]; then
            ws=""; wm=""; wd=""; wb=""; wf=""; wk=""
            OIFS=$IFS; IFS='
'
            for _wl in $wstat; do
                IFS=$OIFS
                case "$_wl" in
                    wpa_state=*) [ -z "$ws" ] && ws=${_wl#wpa_state=} ;;
                    mode=*)      [ -z "$wm" ] && wm=${_wl#mode=} ;;
                    ssid=*)      [ -z "$wd" ] && wd=${_wl#ssid=} ;;
                    bssid=*)     [ -z "$wb" ] && wb=${_wl#bssid=} ;;
                    freq=*)      [ -z "$wf" ] && wf=${_wl#freq=} ;;
                    key_mgmt=*)  [ -z "$wk" ] && wk=${_wl#key_mgmt=} ;;
                esac
            done
            IFS=$OIFS
            [ -n "$ws" ] && wifi_state="$ws"
            if [ -n "$wd" ]; then
                case "$wd" in
                    *\\*) wifi_ssid=$(printf '%s' "$wd" | unescape_ssid) ;;
                    *)    wifi_ssid="$wd" ;;
                esac
            fi
            [ -n "$wb" ] && wifi_bssid="$wb"
            [ -n "$wf" ] && wifi_freq="$wf"
            [ -n "$wk" ] && wifi_sec="$wk"
            if [ "$wm" = "AP" ] || [ "$wm" = "P2P GO" ]; then
                if [ "$_ap_running" = "1" ]; then
                    wifi_mode="ap"
                    ap_active=true
                    wifi_conn=true
                    [ -n "$wifi_ssid" ] && ap_ssid="$wifi_ssid"
                fi
            elif [ "$ws" = "COMPLETED" ]; then
                wifi_mode="client"
                wifi_conn=true
            fi
        fi

        # Enrich with iw dev link / station dump (skip `iw link` when SoftAP is active!)
        if [ -x /usr/sbin/iw ] || [ -x /sbin/iw ] || command -v iw >/dev/null 2>&1; then
            if [ "$_ap_running" = "1" ]; then
                wifi_mode="ap"
                ap_active=true
                wifi_conn=true
                [ -z "$wifi_ssid" ] && wifi_ssid="$ap_ssid"
                ap_clients=$(iw dev "$W" station dump 2>/dev/null | awk '/^Station /{c++} END{print c+0}')
            else
                iwlink=$(iw dev "$W" link 2>/dev/null || echo "")
                case "$iwlink" in
                    "Connected to "*)
                        wifi_mode="client"
                        ap_active=false
                        wifi_conn=true
                        OIFS=$IFS; IFS='
'
                        for _il in $iwlink; do
                            IFS=$OIFS
                            case "$_il" in
                                "Connected to "*)
                                    if [ -z "$wifi_bssid" ]; then
                                        _tb=${_il#Connected to }
                                        wifi_bssid=${_tb%% *}
                                    fi
                                    ;;
                                *"SSID: "*)
                                    if [ -z "$wifi_ssid" ]; then
                                        _raw_s=${_il#*SSID: }
                                        case "$_raw_s" in
                                            *\\*) wifi_ssid=$(printf '%s' "$_raw_s" | unescape_ssid) ;;
                                            *)    wifi_ssid="$_raw_s" ;;
                                        esac
                                    fi
                                    ;;
                                *"freq: "*)
                                    _tf=${_il#*freq: }
                                    _tf=${_tf%% *}
                                    case "$_tf" in ''|*[!0-9]*) ;; *) wifi_freq="$_tf" ;; esac
                                    ;;
                                *"signal: -"*)
                                    _tsg=${_il#*signal: }
                                    _tsg=${_tsg%% *}
                                    case "$_tsg" in -[0-9]*) wifi_sig="$_tsg" ;; esac
                                    ;;
                            esac
                        done
                        IFS=$OIFS
                        ;;
                esac
            fi
        fi

        freq_to_chan_into "${wifi_freq:-0}" wifi_chan
        if [ "$wifi_sig" != "0" ] && [ -n "$wifi_sig" ]; then
            dbm_to_bars_into "$wifi_sig" wifi_bars
        elif [ "$wifi_conn" = "true" ]; then
            wifi_bars=4
        fi
    fi

    # On no-built-in-Wi-Fi units (e.g. EV6 with usb-wifi), addioCable intentionally keeps AppProjection
    # stock until a 5 GHz USB Wi-Fi adapter is plugged in (usb_start() loads the shim automatically).
    # Do NOT ask for a futile reboot when no Wi-Fi radio is present!
    cp_waiting_adapter=false
    if [ "$cp_installed" = "true" ] && [ "$has_radio" = "false" ] && { [ "$has_wifi_hw" = "false" ] || [ -d "$OM_IAP2_DIR/usb-wifi" ]; }; then
        cp_waiting_adapter=true
    fi

    # Reboot is ONLY needed if user wants CarPlay Wireless ON, a Wi-Fi radio is present (or expected),
    # and libcpaac.so shim wasn't loaded at boot
    cp_reboot_pending=false
    # (with the start stopped after failed ones a restart changes nothing: the page offers to resume it)
    if [ "$cp_autostart" = "true" ] && [ "$cp_shim" = "false" ] && [ "$cp_waiting_adapter" = "false" ] && [ "$cp_stopped" = "false" ]; then
        cp_reboot_pending=true
    fi
    if [ -s "$RUNDIR/hotspot.boot" ]; then
        read_token "$RUNDIR/hotspot.boot" _hb
        hotspot_mode_into _hn
        [ "$_hb" = "$_hn" ] || cp_reboot_pending=true
    fi
    { [ -f "$RUNDIR/sli.boot" ] || [ -f "$RUNDIR/lka.boot" ] || [ -f "$RUNDIR/hud.boot" ]; } && cp_reboot_pending=true

    ssh_run=false; ssh_is_running && ssh_run=true
    ssh_bin=false; has_dropbear && ssh_bin=true
    ssh_ip="$wifi_ip"
    ssh_cmd=""
    [ -n "$ssh_ip" ] && ssh_cmd="ssh -p $SSH_PORT sinon@$ssh_ip"

    up=0
    if [ -r /proc/uptime ]; then
        read_first_line /proc/uptime _up_raw
        up=${_up_raw%%.*}
        up=${up%% *}
        case "$up" in ''|*[!0-9]*) up=0 ;; esac
    fi
    if [ -r /proc/sys/kernel/hostname ]; then
        read_token /proc/sys/kernel/hostname hn
        [ -n "$hn" ] || hn="Gen5W"
    else
        hn=$(hostname 2>/dev/null || echo Gen5W)
    fi
    fw_ver=""
    [ -r /etc/version.txt ] && read_first_line /etc/version.txt fw_ver
    read_token "$BIN_DIR/version.txt" app_ver
    car_type=""
    [ -r /sys/module/micom/parameters/car_type ] && read_token /sys/module/micom/parameters/car_type car_type
    lcd_type=""
    [ -r /sys/module/micom/parameters/lcd_type ] && read_token /sys/module/micom/parameters/lcd_type lcd_type
    cf_en=false; confirm_skip_enabled && cf_en=true
    cf_bd=false; confirm_is_bound && cf_bd=true
    fast_read_carplay_settings
    build_tier12_status_json

    _w_if=${W:-wlan0}
    jesc_var ap_ssid; jesc_var ev_soc; jesc_var CP_WMODE; jesc_var CP_EVPACK; jesc_var CP_EVPLUG
    jesc_var CP_ULTRA; jesc_var CP_USTYLE; jesc_var CP_DOCK; jesc_var CP_CORNERS; jesc_var CP_THEME
    jesc_var ssh_ip; jesc_var ssh_cmd; jesc_var _w_if; jesc_var wifi_mode
    jesc_var wifi_ssid; jesc_var wifi_bssid; jesc_var wifi_ip; jesc_var wifi_ip6; jesc_var wifi_mac
    jesc_var wifi_state; jesc_var wifi_sec; jesc_var wifi_gw
    jesc_var hn; jesc_var fw_ver; jesc_var app_ver; jesc_var car_type; jesc_var lcd_type

    printf '{"ok":true,"mock":false,"settings":{"lang":"%s","lang_mode":"%s","detected_lang":"%s","brand_mode":"%s","detected_brand":"%s","active_brand":"%s"},"confirm":{"skip_enabled":%s,"bound":%s},%s,"carplay":{"installed":%s,"autostart":%s,"service_enabled":%s,"shim_loaded":%s,"iap2bt_running":%s,"ap_active":%s,"starting":%s,"start_stopped":%s,"wiredboot":%s,"hudshim_loaded":%s,"hudshim_active":%s,"hudshim_enabled":%s,"ap_ssid":"%s","reboot_pending":%s,"waiting_adapter":%s,"ev_soc":"%s","wireless_mode":"%s","ev_pack":"%s","ev_plug":"%s","ultra_mode":"%s","ultra_style":"%s","ultra_ready":%s,"split_screen":%s,"dock_mode":"%s","corners_mode":"%s","theme_mode":"%s","hotspot_mode":"%s","scale":"%s","scale_ultra":"%s","radio_mode":"%s","radio_ready":%s},"ssh":{"running":%s,"port":%d,"binary_present":%s,"ip":"%s","cmd":"%s"},"wifi":{"has_radio":%s,"has_hw":%s,"iface":"%s","mode":"%s","connected":%s,"ssid":"%s","bssid":"%s","ipv4":"%s","ipv6_ll":"%s","mac":"%s","freq_mhz":%d,"channel":%d,"signal_dbm":%d,"signal_bars":%d,"wpa_state":"%s","security":"%s","gateway":"%s","ap_clients":%d,"rx_bytes":%s,"tx_bytes":%s},"system":{"uptime_s":%s,"hostname":"%s","fw_version":"%s","car_type":"%s","lcd_type":"%s","app_version":"%s"}}\n' \
        "$CUR_LANG" "$CUR_LANG_MODE" "$CUR_DET_LANG" "$CUR_BRAND_MODE" "$CUR_DET_BRAND" "$CUR_ACT_BRAND" "$cf_en" "$cf_bd" "$T12_JSON" \
        "$cp_installed" "$cp_autostart" "$cp_svc" "$cp_shim" "$cp_iap2bt" "$ap_active" "$cp_starting" "$cp_stopped" "$cp_wiredboot" \
        "$cp_hud_loaded" "$cp_hud_active" "$cp_hud_enabled" "$ap_ssid" "$cp_reboot_pending" "$cp_waiting_adapter" "$ev_soc" "$CP_WMODE" "$CP_EVPACK" "$CP_EVPLUG" "$CP_ULTRA" "$CP_USTYLE" "$CP_ULTRA_READY" "$CP_SPLIT" "$CP_DOCK" "$CP_CORNERS" "$CP_THEME" "$CP_HOTSPOT" "$CP_SCALE" "$CP_SCALE_ULTRA" "$CP_RADIO" "$CP_RADIO_READY" \
        "$ssh_run" "$SSH_PORT" "$ssh_bin" "$ssh_ip" "$ssh_cmd" \
        "$has_radio" "$has_wifi_hw" "$_w_if" "$wifi_mode" "$wifi_conn" \
        "$wifi_ssid" "$wifi_bssid" "$wifi_ip" "$wifi_ip6" "$wifi_mac" \
        "${wifi_freq:-0}" "${wifi_chan:-0}" "${wifi_sig:-0}" "${wifi_bars:-0}" \
        "$wifi_state" "$wifi_sec" "$wifi_gw" "${ap_clients:-0}" \
        "${wifi_rx:-0}" "${wifi_tx:-0}" "${up:-0}" "$hn" "$fw_ver" "$car_type" "$lcd_type" "$app_ver"
}

ensure_carplay_service_enabled() {
    if ! systemctl is-enabled om-iap2-boot.service >/dev/null 2>&1; then
        mount -o remount,rw / 2>/dev/null || true
        systemctl enable om-iap2-boot.service >/dev/null 2>&1 || true
        sync 2>/dev/null || true
        mount -o remount,ro / 2>/dev/null || true
    fi
}

ensure_iap2_fifos() {
    mkdir -p "$IAP2_RUN" 2>/dev/null || true
    chmod 777 "$IAP2_RUN" 2>/dev/null || true
    chsmack -a '*' "$IAP2_RUN" 2>/dev/null || true
    for f in rx tx cpnp.down cptun.up cptun.down; do
        [ -p "$IAP2_RUN/$f" ] || mkfifo "$IAP2_RUN/$f" 2>/dev/null || true
        chmod 666 "$IAP2_RUN/$f" 2>/dev/null || true
        chsmack -a '*' "$IAP2_RUN/$f" 2>/dev/null || true
    done
}

# Start CarPlay Wireless LIVE (zero reboot if libcpaac.so shim is already bound at boot!)
cmd_carplay_live_on() {
    if [ ! -x /rw_data/om/iap2/iap2_bridge.sh ]; then
        printf '{"ok":false,"error":"not_installed","message":"%s"}\n' "$(msg cp_not_installed)"
        return
    fi

    # Keep autostart armed so next boot also loads libcpaac.so cleanly; clear wiredboot/cpaac.off
    mkdir -p /rw_data/om/iap2 2>/dev/null
    rm -f /rw_data/om/iap2/wiredboot "$IAP2_RUN/cpaac.off" 2>/dev/null || true
    printf '1\n' > /rw_data/om/iap2/autostart
    chsmack -a '_' /rw_data/om/iap2/autostart 2>/dev/null || true
    reset_trial_if_untripped /rw_data/om/iap2/boot.trial
    reset_trial_if_untripped /rw_data/om/iap2/hudshim.trial
    ensure_carplay_service_enabled

    # Stop any existing CarPlay stack + client Wi-Fi so we never spawn duplicate racing stacks
    stop_carplay_ap_live
    W=$(first_wl)
    _sta_p=$(sta_wpa_pids)
    if [ -n "$_sta_p" ]; then
        for p in $_sta_p; do kill "$p" 2>/dev/null || true; done
        sleep 1
        for p in $(sta_wpa_pids); do kill -9 "$p" 2>/dev/null || true; done
    fi
    [ -n "$W" ] && rm -f "$WPA_CTRL/$W" /var/run/wpa_supplicant/"$W" 2>/dev/null || true
    [ -n "$W" ] && ip -4 addr flush dev "$W" 2>/dev/null || true

    # Re-enable HUD shim unless user explicitly disabled it via nohudshim
    [ -f /rw_data/om/iap2/nohudshim ] || rm -f "$IAP2_RUN/hudshim.off" 2>/dev/null || true

    # Ensure /run/iap2bt + FIFOs exist even if unit booted with CarPlay autostart OFF
    ensure_iap2_fifos

    log "carplay_live_on: launching iap2_bridge.sh bootrun (shim_loaded=$(shim_is_loaded && echo 1 || echo 0))"
    if command -v setsid >/dev/null 2>&1; then
        setsid /bin/sh /rw_data/om/iap2/iap2_bridge.sh bootrun </dev/null >> "$LOG_FILE" 2>&1 &
    else
        nohup /bin/sh /rw_data/om/iap2/iap2_bridge.sh bootrun </dev/null >> "$LOG_FILE" 2>&1 &
    fi
    br_pid=$!
    echo "$br_pid" > "$IAP2_RUN/bootrun.pid" 2>/dev/null || true

    # Wait up to 22s for AP to come up (wl COUNTRY + saved/5GHz AP probing can take 10-20s)
    i=0
    ap_up=0
    while [ $i -lt 22 ]; do
        if ap_is_actually_running; then ap_up=1; break; fi
        kill -0 "$br_pid" 2>/dev/null || break
        sleep 1
        i=$((i + 1))
    done

    if [ "$ap_up" != "1" ] && ! kill -0 "$br_pid" 2>/dev/null; then
        log "carplay_live_on: AP failed to start"
        printf '{"ok":false,"error":"ap_start_failed","message":"%s"}\n' "$(msg cp_ap_start_failed)"
        return
    fi

    if [ "$ap_up" != "1" ]; then
        # a slow start (driver, free channel): not "started" before the hotspot is there
        log "carplay_live_on: no AP after ${i}s, bootrun still works on it"
        printf '{"ok":true,"starting":true,"message":"%s"}\n' "$(msg cp_live_starting)"
    elif shim_is_loaded; then
        printf '{"ok":true,"reboot_required":false,"message":"%s"}\n' "$(msg cp_live_on)"
    else
        printf '{"ok":true,"reboot_required":true,"message":"%s"}\n' "$(msg cp_live_on_reboot)"
    fi
}

cmd_carplay_live_off() {
    stop_carplay_ap_live
    log "carplay_live_off: AP paused, wlan0 ready for Wi-Fi client"
    printf '{"ok":true,"reboot_required":false,"message":"%s"}\n' "$(msg cp_live_off)"
}

cmd_carplay_autostart_on() {
    if [ ! -x /rw_data/om/iap2/iap2_bridge.sh ]; then
        printf '{"ok":false,"error":"not_installed","message":"%s"}\n' "$(msg cp_not_installed)"
        return
    fi
    mkdir -p /rw_data/om/iap2 2>/dev/null
    keep /rw_data/om/iap2/autostart 1 && gone /rw_data/om/iap2/wiredboot || { save_failed; return; }
    rm -f "$IAP2_RUN/cpaac.off" 2>/dev/null || true
    chsmack -a '_' /rw_data/om/iap2/autostart 2>/dev/null || true
    # The driver asks for it: two more tries, also after a stop
    for _tf in /rw_data/om/iap2/boot.trial /rw_data/om/iap2/hudshim.trial; do
        [ ! -f "$_tf" ] || printf '0\n' > "$_tf" 2>/dev/null || true
    done
    ensure_carplay_service_enabled
    sync 2>/dev/null || true
    printf '{"ok":true,"message":"%s"}\n' "$(msg cp_autostart_on)"
}

cmd_carplay_autostart_off() {
    gone /rw_data/om/iap2/autostart || { save_failed; return; }
    sync 2>/dev/null || true
    printf '{"ok":true,"message":"%s"}\n' "$(msg cp_autostart_off)"
}

cmd_carplay_hudshim_on() {
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    gone /rw_data/om/iap2/nohudshim || { save_failed; return; }
    rm -f "$IAP2_RUN/hudshim.off" 2>/dev/null || true
    reset_trial_if_untripped /rw_data/om/iap2/hudshim.trial
    sync 2>/dev/null || true
    log "carplay_hudshim_on: enabled (loaded=$(hudshim_is_loaded && echo 1 || echo 0))"
    printf '{"ok":true,"hudshim_enabled":true,"message":"%s"}\n' "$(msg cp_hudshim_on)"
}

cmd_carplay_hudshim_off() {
    mkdir -p /rw_data/om/iap2 "$IAP2_RUN" 2>/dev/null || true
    keep "$IAP2_RUN/hudshim.off"      # works at once, also when it cannot be saved
    chmod 644 "$IAP2_RUN/hudshim.off" 2>/dev/null || true
    chsmack -a '*' "$IAP2_RUN/hudshim.off" 2>/dev/null || true
    keep /rw_data/om/iap2/nohudshim 1 || { save_failed; return; }
    chmod 644 /rw_data/om/iap2/nohudshim 2>/dev/null || true
    chsmack -a '_' /rw_data/om/iap2/nohudshim 2>/dev/null || true
    rm -f /run/om_hud_own 2>/dev/null || true
    sync 2>/dev/null || true
    log "carplay_hudshim_off: live pass-through active + nohudshim set"
    printf '{"ok":true,"hudshim_enabled":false,"message":"%s"}\n' "$(msg cp_hudshim_off)"
}

cmd_carplay_switch() {
    addr=${IQ_EXTRA:-}
    if [ -z "$addr" ]; then
        printf '{"ok":false,"error":"empty_addr","message":"%s"}\n' "$(msg cp_switch_no_addr)"
        return
    fi
    enc_addr=$(printf '%s' "$addr" | sed 's/:/%3A/g')
    WGET=""
    if [ -x "$BASE/bin/busybox" ]; then WGET="$BASE/bin/busybox wget"
    elif command -v wget >/dev/null 2>&1; then WGET="wget"; fi
    if [ -z "$WGET" ]; then
        printf '{"ok":false,"error":"no_wget","message":"%s"}\n' "$(msg cp_switch_no_wget)"
        return
    fi
    res=$($WGET -qO- -T 3 "http://127.0.0.1:7099/switch?addr=$enc_addr" 2>/dev/null || echo "")
    if [ -n "$res" ]; then
        log "carplay_switch: addr=$addr res=$res"
        printf '{"ok":true,"message":"%s"}\n' "$(jesc "$(msg cp_switch_sent "$addr")")"
    else
        printf '{"ok":false,"error":"switch_failed","message":"%s"}\n' "$(msg cp_switch_failed)"
    fi
}
cmd_ssh_enable() {
    DB=$(find_dropbear)
    if [ -z "$DB" ]; then
        printf '{"ok":false,"error":"no_dropbear","message":"%s"}\n' "$(msg ssh_no_dropbear)"
        return
    fi

    mkdir -p "$LAN_DIR" "$SINON_HOME/.ssh" 2>/dev/null
    for ak in "$LAN_DIR/authorized_keys" "$BASE/authorized_keys" /etc/dropbear/authorized_keys; do
        if [ -s "$ak" ] && [ ! -s "$SINON_HOME/.ssh/authorized_keys" ]; then
            cp "$ak" "$SINON_HOME/.ssh/authorized_keys" 2>/dev/null
            break
        fi
    done
    chmod 700 "$SINON_HOME" "$SINON_HOME/.ssh" 2>/dev/null || true
    [ -f "$SINON_HOME/.ssh/authorized_keys" ] && chmod 600 "$SINON_HOME/.ssh/authorized_keys" 2>/dev/null || true

    if [ -L /tmp/shadow ]; then
        t=$(readlink /tmp/shadow 2>/dev/null)
        [ -n "$t" ] && [ -f "$t" ] && cp "$t" /tmp/.sh 2>/dev/null && chmod 600 /tmp/.sh && mv -f /tmp/.sh /tmp/shadow
    fi
    [ -f /tmp/passwd ] || : > /tmp/passwd
    [ -f /tmp/shadow ] || : > /tmp/shadow
    [ -f /tmp/shells ] || : > /tmp/shells
    grep -qx /bin/sh /tmp/shells 2>/dev/null || echo /bin/sh >> /tmp/shells
    grep -q '^sinon:' /tmp/passwd 2>/dev/null || echo 'sinon:x:0:0:SINON:/tmp/sinon-home:/bin/sh' >> /tmp/passwd
    grep -q '^sinon:' /tmp/shadow 2>/dev/null || echo 'sinon:!:19000:0:99999:7:::' >> /tmp/shadow

    HK="$LAN_DIR/host_key"
    if [ ! -s "$HK" ]; then
        rm -f "$HK" 2>/dev/null || true
        case "$DB" in
            *dropbearmulti)
                "$DB" dropbearkey -t ed25519 -f "$HK" >> "$LOG_FILE" 2>&1 || \
                { rm -f "$HK" 2>/dev/null || true; "$DB" dropbearkey -t rsa -f "$HK" >> "$LOG_FILE" 2>&1 || true; }
                ;;
            *)
                dropbearkey -t ed25519 -f "$HK" >> "$LOG_FILE" 2>&1 || \
                { rm -f "$HK" 2>/dev/null || true; dropbearkey -t rsa -f "$HK" >> "$LOG_FILE" 2>&1 || true; }
                ;;
        esac
    fi

    W=$(first_wl)
    ensure_ssh_fw_open "$W"

    # Stop only previous listener (preserve active SSH sessions if possible)
    if [ -f "$LAN_DIR/db.pid" ]; then
        _old_db=$(cat "$LAN_DIR/db.pid" 2>/dev/null || echo "")
        [ -n "$_old_db" ] && kill "$_old_db" 2>/dev/null || true
        rm -f "$LAN_DIR/db.pid" 2>/dev/null
        sleep 1
    elif ssh_is_running; then
        pkill -f "dropbear.*:$SSH_PORT" 2>/dev/null || true
        sleep 1
    fi

    case "$DB" in
        *dropbearmulti)
            if command -v setsid >/dev/null 2>&1; then
                setsid "$DB" dropbear -s -e -m -r "$HK" -p "0.0.0.0:$SSH_PORT" -P "$LAN_DIR/db.pid" </dev/null >> "$LOG_FILE" 2>&1 &
            else
                nohup "$DB" dropbear -s -e -m -r "$HK" -p "0.0.0.0:$SSH_PORT" -P "$LAN_DIR/db.pid" </dev/null >> "$LOG_FILE" 2>&1 &
            fi
            ;;
        *)
            if command -v setsid >/dev/null 2>&1; then
                setsid "$DB" -s -e -m -r "$HK" -p "0.0.0.0:$SSH_PORT" -P "$LAN_DIR/db.pid" </dev/null >> "$LOG_FILE" 2>&1 &
            else
                nohup "$DB" -s -e -m -r "$HK" -p "0.0.0.0:$SSH_PORT" -P "$LAN_DIR/db.pid" </dev/null >> "$LOG_FILE" 2>&1 &
            fi
            ;;
    esac

    sleep 1
    ip4=""
    [ -n "$W" ] && ip4=$(ip -o -4 addr show dev "$W" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | sed -n '1p')
    if ssh_is_running; then
        mkdir -p "$BASE" 2>/dev/null || true
        : > "$BASE/ssh_enabled" 2>/dev/null || true
        chmod 644 "$BASE/ssh_enabled" 2>/dev/null || true
        chsmack -a '_' "$BASE/ssh_enabled" 2>/dev/null || true
        log "ssh_enable: listening on 0.0.0.0:$SSH_PORT (key-only -s, ip=$ip4)"
        printf '{"ok":true,"running":true,"port":%d,"ip":"%s","message":"%s"}\n' \
            "$SSH_PORT" "$(jesc "$ip4")" "$(msg ssh_enabled "$SSH_PORT")"
    else
        log "ssh_enable: failed to start dropbear"
        printf '{"ok":false,"running":false,"error":"start_failed","message":"%s"}\n' "$(msg ssh_start_failed)"
    fi
}

cmd_ssh_disable() {
    _kept=0
    gone "$BASE/ssh_enabled" /rw_data/ioniqapp/ssh_enabled || _kept=1    # stopped now in any case, but it comes back with the next start
    if [ -f "$LAN_DIR/db.pid" ]; then
        kill "$(cat "$LAN_DIR/db.pid" 2>/dev/null)" 2>/dev/null || true
        rm -f "$LAN_DIR/db.pid" 2>/dev/null
    fi
    pkill -f 'dropbearmulti dropbear' 2>/dev/null || true
    pkill -x dropbear 2>/dev/null || true
    close_ssh_fw
    sleep 1
    log "ssh_disable: stopped (still set for the next start: $_kept)"
    [ "$_kept" = 0 ] || { save_failed; return; }
    printf '{"ok":true,"running":false,"port":%d,"message":"%s"}\n' "$SSH_PORT" "$(msg ssh_disabled)"
}

parse_iw_scan() {
    # Note: BusyBox 1.24 awk crashes with SIGABRT on `getline < var` (frees argv stack ptr).
    # Feed saved SSIDs inline as __IQ_SAVED__\t<ssid> lines so awk opens ZERO files!
    LC_ALL=C awk '
        function hexv(c,    p) {
            p = index("0123456789abcdef", tolower(c))
            return p > 0 ? p - 1 : -1
        }
        function unesc(s,    out, i, n, c, c2, h1, h2) {
            out = ""; i = 1; n = length(s)
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == "\\" && i < n) {
                    c2 = substr(s, i + 1, 1)
                    if (c2 == "x" && i + 3 <= n) {
                        h1 = hexv(substr(s, i + 2, 1))
                        h2 = hexv(substr(s, i + 3, 1))
                        if (h1 >= 0 && h2 >= 0) {
                            out = out sprintf("%c", h1 * 16 + h2)
                            i += 4
                            continue
                        }
                    } else if (c2 == "\\") { out = out "\\"; i += 2; continue }
                    else if (c2 == "\"") { out = out "\""; i += 2; continue }
                    else if (c2 == "t") { out = out "\t"; i += 2; continue }
                }
                out = out c
                i++
            }
            return out
        }
        BEGIN {
            bssid=""; ssid=""; freq=0; sig=-99; has_rsn=0; has_wpa=0; has_psk=0; has_sae=0; has_priv=0
        }
        /^__IQ_SAVED__\t/ {
            s = $0; sub(/^__IQ_SAVED__\t/, "", s)
            if (s != "") saved[s] = 1
            next
        }
        function calc_sec() {
            if (has_sae && (has_psk || has_wpa)) return "WPA2/WPA3"
            if (has_sae) return "WPA3-SAE"
            if (has_rsn) return "WPA2"
            if (has_wpa) return "WPA"
            if (has_priv) return "WEP"
            return "OPEN"
        }
        function flush_bss(    sec, is5, cur5, pick) {
            if (ssid != "" && ssid !~ /^\\x00/) {
                ds = unesc(ssid)
                sec = calc_sec()
                if (freq >= 5000) seen5[ds] = 1
                else if (freq >= 2400) seen24[ds] = 1
                if (!(ds in best_sig)) {
                    pick = 1
                } else {
                    is5 = (freq >= 5000) ? 1 : 0
                    cur5 = (best_freq[ds] >= 5000) ? 1 : 0
                    if (is5 && !cur5 && sig >= -72) pick = 1
                    else if (!is5 && cur5 && best_sig[ds] >= -72) pick = 0
                    else pick = (sig > best_sig[ds]) ? 1 : 0
                }
                if (pick) {
                    best_sig[ds] = sig
                    best_bssid[ds] = bssid
                    best_freq[ds] = freq
                    best_sec[ds] = sec
                }
            }
        }
        /^BSS / {
            flush_bss()
            bssid = $2; sub(/\(.*/, "", bssid)
            ssid=""; freq=0; sig=-99; has_rsn=0; has_wpa=0; has_psk=0; has_sae=0; has_priv=0
            next
        }
        /^[[:space:]]*freq:/ { freq = int($2); next }
        /^[[:space:]]*signal:/ { sig = int($2); next }
        /^[[:space:]]*SSID:/ {
            s = $0; sub(/^[[:space:]]*SSID: ?/, "", s)
            ssid = s
            next
        }
        /RSN:/ { has_rsn = 1; next }
        /WPA:/ { has_wpa = 1; next }
        /Authentication suites:/ {
            if ($0 ~ /PSK/) has_psk = 1
            if ($0 ~ /SAE/) has_sae = 1
            next
        }
        /SAE/ { has_sae = 1; next }
        /Privacy/ { has_priv = 1; next }
        END {
            flush_bss()
            n = 0
            for (s in best_sig) { n++; idx[n] = s }
            for (i = 2; i <= n; i++) {
                k = idx[i]; j = i - 1
                while (j >= 1 && best_sig[idx[j]] < best_sig[k]) {
                    idx[j+1] = idx[j]; j--
                }
                idx[j+1] = k
            }
            printf "{\"ok\":true,\"ap_active\":false,\"networks\":["
            for (i = 1; i <= n; i++) {
                s = idx[i]; sig = best_sig[s]; freq = best_freq[s]
                chan = (freq >= 2412 && freq <= 2472) ? int((freq - 2407)/5) : (freq == 2484 ? 14 : (freq >= 5180 ? int((freq - 5000)/5) : 0))
                bars = (sig >= -55) ? 4 : (sig >= -67 ? 3 : (sig >= -78 ? 2 : (sig >= -88 ? 1 : 0)))
                bands = (seen24[s] && seen5[s]) ? "2.4 + 5 GHz" : (seen5[s] ? "5 GHz" : "2.4 GHz")
                es = s; gsub(/\\/, "\\\\", es); gsub(/"/, "\\\"", es); gsub(/\t/, "\\t", es)
                if (i > 1) printf ","
                printf "{\"ssid\":\"%s\",\"bssid\":\"%s\",\"freq_mhz\":%d,\"channel\":%d,\"signal_dbm\":%d,\"signal_bars\":%d,\"security\":\"%s\",\"bands\":\"%s\",\"saved\":%s}",
                    es, best_bssid[s], freq, chan, sig, bars, best_sec[s], bands, (s in saved ? "true" : "false")
            }
            printf "]}\n"
        }
    '
}

parse_wpa_scan() {
    LC_ALL=C awk -F '\t' '
        function hexv(c,    p) {
            p = index("0123456789abcdef", tolower(c))
            return p > 0 ? p - 1 : -1
        }
        function unesc(s,    out, i, n, c, c2, h1, h2) {
            out = ""; i = 1; n = length(s)
            while (i <= n) {
                c = substr(s, i, 1)
                if (c == "\\" && i < n) {
                    c2 = substr(s, i + 1, 1)
                    if (c2 == "x" && i + 3 <= n) {
                        h1 = hexv(substr(s, i + 2, 1))
                        h2 = hexv(substr(s, i + 3, 1))
                        if (h1 >= 0 && h2 >= 0) {
                            out = out sprintf("%c", h1 * 16 + h2)
                            i += 4
                            continue
                        }
                    } else if (c2 == "\\") { out = out "\\"; i += 2; continue }
                    else if (c2 == "\"") { out = out "\""; i += 2; continue }
                    else if (c2 == "t") { out = out "\t"; i += 2; continue }
                }
                out = out c
                i++
            }
            return out
        }
        /^__IQ_SAVED__\t/ {
            s = $0; sub(/^__IQ_SAVED__\t/, "", s)
            if (s != "") saved[s] = 1
            next
        }
        /^bssid \/ / { next }
        {
            bssid=$1; freq=int($2); sig=int($3); flags=$4
            raw_ssid = $0; sub(/^([^\t]*\t){4}/, "", raw_ssid)
            if (raw_ssid == "" || raw_ssid ~ /^\\x00/) next
            ds = unesc(raw_ssid)
            sec = "OPEN"
            if (flags ~ /SAE/ && flags ~ /PSK/) sec = "WPA2/WPA3"
            else if (flags ~ /SAE/) sec = "WPA3-SAE"
            else if (flags ~ /WPA2|RSN/) sec = "WPA2"
            else if (flags ~ /WPA/) sec = "WPA"
            else if (flags ~ /WEP/) sec = "WEP"
            if (freq >= 5000) seen5[ds] = 1
            else if (freq >= 2400) seen24[ds] = 1
            if (!(ds in best_sig)) {
                pick = 1
            } else {
                is5 = (freq >= 5000) ? 1 : 0
                cur5 = (best_freq[ds] >= 5000) ? 1 : 0
                if (is5 && !cur5 && sig >= -72) pick = 1
                else if (!is5 && cur5 && best_sig[ds] >= -72) pick = 0
                else pick = (sig > best_sig[ds]) ? 1 : 0
            }
            if (pick) {
                best_sig[ds] = sig
                best_bssid[ds] = bssid
                best_freq[ds] = freq
                best_sec[ds] = sec
            }
        }
        END {
            n = 0
            for (s in best_sig) { n++; idx[n] = s }
            for (i = 2; i <= n; i++) {
                k = idx[i]; j = i - 1
                while (j >= 1 && best_sig[idx[j]] < best_sig[k]) {
                    idx[j+1] = idx[j]; j--
                }
                idx[j+1] = k
            }
            printf "{\"ok\":true,\"ap_active\":false,\"networks\":["
            for (i = 1; i <= n; i++) {
                s = idx[i]; sig = best_sig[s]; freq = best_freq[s]
                chan = (freq >= 2412 && freq <= 2472) ? int((freq - 2407)/5) : (freq == 2484 ? 14 : (freq >= 5180 ? int((freq - 5000)/5) : 0))
                bars = (sig >= -55) ? 4 : (sig >= -67 ? 3 : (sig >= -78 ? 2 : (sig >= -88 ? 1 : 0)))
                bands = (seen24[s] && seen5[s]) ? "2.4 + 5 GHz" : (seen5[s] ? "5 GHz" : "2.4 GHz")
                es = s; gsub(/\\/, "\\\\", es); gsub(/"/, "\\\"", es); gsub(/\t/, "\\t", es)
                if (i > 1) printf ","
                printf "{\"ssid\":\"%s\",\"bssid\":\"%s\",\"freq_mhz\":%d,\"channel\":%d,\"signal_dbm\":%d,\"signal_bars\":%d,\"security\":\"%s\",\"bands\":\"%s\",\"saved\":%s}",
                    es, best_bssid[s], freq, chan, sig, bars, best_sec[s], bands, (s in saved ? "true" : "false")
            }
            printf "]}\n"
        }
    '
}

emit_saved_prefix() {
    if [ -f "$SAVED_FILE" ]; then
        awk -F '\t' '$1 != "" { printf "__IQ_SAVED__\t%s\n", $1 }' "$SAVED_FILE" 2>/dev/null || true
    fi
}

cmd_wifi_scan() {
    W=$(ensure_wifi_driver || echo "")
    if [ -z "$W" ]; then
        printf '{"ok":false,"error":"no_radio","ap_active":false,"message":"%s","networks":[]}\n' "$(msg wifi_no_radio)"
        return
    fi
    # Only report AP-blocked if an AP wpa_supplicant is ACTUALLY running (ignore stale bcmdhd type AP)
    if ap_is_actually_running; then
        printf '{"ok":true,"ap_active":true,"message":"%s","networks":[]}\n' "$(msg wifi_ap_busy)"
        return
    fi

    if ! acquire_wifi_lock; then
        printf '{"ok":false,"error":"busy","ap_active":false,"message":"%s","networks":[]}\n' "$(msg wifi_op_busy)"
        return
    fi
    started_tmp=0
    trap 'if [ "$started_tmp" = "1" ]; then pkill -f "/tmp/wpa_scan.conf" 2>/dev/null || true; rm -f "$WPA_CTRL/$W" 2>/dev/null || true; fi; release_wifi_lock' EXIT INT TERM

    # Keep OEM supplicantmanager out of the way and force bcmdhd into managed mode
    systemctl mask --runtime supplicantmanager.path supplicantmanager.service >/dev/null 2>&1 || true
    ensure_managed_mode "$W"

    # Attempt 1: iw dev wlan0 scan (with one retry on -EBUSY)
    raw=$(iw dev "$W" scan 2>> "$LOG_FILE")
    if [ -z "$raw" ] || ! printf '%s\n' "$raw" | grep -q '^BSS '; then
        sleep 1
        raw=$(iw dev "$W" scan 2>> "$LOG_FILE")
    fi

    if printf '%s\n' "$raw" | grep -q '^BSS '; then
        log "wifi_scan: iw scan succeeded ($(printf '%s\n' "$raw" | grep -c '^BSS ') BSS)"
        { emit_saved_prefix; printf '%s\n' "$raw"; } | parse_iw_scan
        return
    fi

    # Attempt 2: wpa_cli scan (NEVER kill an already-connected station supplicant!)
    cdir="$WPA_CTRL"
    _sta_now=$(sta_wpa_pids)
    if [ -n "$_sta_now" ] && [ -e "$WPA_CTRL/$W" ]; then
        cdir="$WPA_CTRL"
    elif [ -n "$_sta_now" ] && [ -e "/var/run/wpa_supplicant/$W" ]; then
        cdir="/var/run/wpa_supplicant"
    elif [ -z "$_sta_now" ]; then
        mkdir -p "$WPA_CTRL" 2>/dev/null
        rm -f "$WPA_CTRL/$W" 2>/dev/null || true
        printf 'ctrl_interface=%s\nupdate_config=1\n' "$WPA_CTRL" > /tmp/wpa_scan.conf
        wpa_supplicant -B -i "$W" -c /tmp/wpa_scan.conf -D nl80211 >> "$LOG_FILE" 2>&1 || \
        wpa_supplicant -B -i "$W" -c /tmp/wpa_scan.conf -D wext >> "$LOG_FILE" 2>&1 || true
        started_tmp=1
        sleep 1
    fi
    wres=""
    if [ -e "$cdir/$W" ]; then
        wpa_cli -p "$cdir" -i "$W" scan >/dev/null 2>&1 || true
        sleep 3
        wres=$(wpa_cli -p "$cdir" -i "$W" scan_results 2>/dev/null)
    fi

    if [ "$started_tmp" = "1" ]; then
        pkill -f '/tmp/wpa_scan.conf' 2>/dev/null || true
        sleep 1
        pkill -9 -f '/tmp/wpa_scan.conf' 2>/dev/null || true
        rm -f "$WPA_CTRL/$W" 2>/dev/null || true
        started_tmp=0
    fi

    lines=$(printf '%s\n' "$wres" | wc -l)
    if [ "$lines" -gt 1 ]; then
        log "wifi_scan: wpa_cli scan succeeded ($((lines - 1)) entries)"
        { emit_saved_prefix; printf '%s\n' "$wres"; } | parse_wpa_scan
        return
    fi

    log "wifi_scan: no networks found (iw + wpa_cli empty, type=$(iw dev "$W" info 2>/dev/null | awk '/type/{print $2}'))"
    printf '{"ok":true,"ap_active":false,"message":"%s","networks":[]}\n' "$(msg wifi_no_networks)"
}

cmd_wifi_saved() {
    emit_saved_json
}

cmd_wifi_connect() {
    ssid=${IQ_SSID:-}
    psk=${IQ_PSK:-}
    use_saved=${IQ_USE_SAVED:-0}

    if [ -z "$ssid" ]; then
        printf '{"ok":false,"error":"empty_ssid","message":"%s"}\n' "$(msg wifi_empty_ssid)"
        return
    fi
    ssid_bytes=$(printf '%s' "$ssid" | wc -c | tr -d ' ')
    if [ "$ssid_bytes" -gt 32 ]; then
        printf '{"ok":false,"error":"invalid_ssid","message":"%s"}\n' "$(msg wifi_ssid_too_long)"
        return
    fi

    if [ "$use_saved" = "1" ] && [ -z "$psk" ]; then
        if ! saved_has "$ssid"; then
            printf '{"ok":false,"error":"missing_psk","message":"%s"}\n' "$(msg wifi_not_saved_psk)"
            return
        fi
        psk=$(saved_get_psk "$ssid" || echo "")
        ssec=$(saved_get_sec "$ssid" || echo "")
        if [ -z "$psk" ] && [ "$ssec" != "OPEN" ]; then
            printf '{"ok":false,"error":"missing_psk","message":"%s"}\n' "$(msg wifi_saved_psk_missing)"
            return
        fi
    fi

    # Validate PSK length BEFORE touching CarPlay AP!
    if [ -n "$psk" ]; then
        psk_len=${#psk}
        if [ "$psk_len" -lt 8 ] || [ "$psk_len" -gt 64 ]; then
            printf '{"ok":false,"error":"invalid_psk","message":"%s"}\n' "$(msg wifi_psk_len_invalid)"
            return
        fi
        if [ "$psk_len" -eq 64 ] && ! printf '%s' "$psk" | grep -qE '^[0-9a-fA-F]{64}$'; then
            printf '{"ok":false,"error":"invalid_psk","message":"%s"}\n' "$(msg wifi_psk_hex_invalid)"
            return
        fi
    fi

    W=$(ensure_wifi_driver || echo "")
    if [ -z "$W" ]; then
        printf '{"ok":false,"error":"no_radio","message":"%s"}\n' "$(msg wifi_no_radio)"
        return
    fi

    if ! acquire_wifi_lock; then
        printf '{"ok":false,"error":"busy","message":"%s"}\n' "$(msg wifi_op_busy)"
        return
    fi
    trap 'release_wifi_lock' EXIT INT TERM

    ap_was_running=false
    ap_is_up_or_coming && ap_was_running=true
    log "wifi_connect: ssid=[$ssid] psk_len=${#psk} ap_was_running=$ap_was_running"

    # Free wlan0 cleanly from CarPlay AP, ap_keeper, owner-access, and OEM supplicantmanager (zero reboot!)
    stop_carplay_ap_live
    stop_udhcpc "$W"
    systemctl mask --runtime supplicantmanager.path supplicantmanager.service >/dev/null 2>&1 || true
    if pidof wpa_supplicant >/dev/null 2>&1; then
        pkill -f wpa_supplicant 2>/dev/null || true
        sleep 1
        pkill -9 -f wpa_supplicant 2>/dev/null || true
    fi
    rm -f "$WPA_CTRL/$W" /var/run/wpa_supplicant/"$W" /tmp/wpa_ap_ctrl/"$W" 2>/dev/null || true
    ensure_managed_mode "$W"

    ensure_firewall_wlan "$W"
    ip -4 addr flush dev "$W" 2>/dev/null || true
    ip link set "$W" up 2>/dev/null || true
    mkdir -p "$WPA_CTRL" 2>/dev/null

    # Encode SSID as hex (immune to \, ", spaces, UTF-8 / iPhone smart apostrophe in wpa_supplicant v2.5)
    ssid_hex=""
    if command -v od >/dev/null 2>&1; then
        ssid_hex=$(printf '%s' "$ssid" | od -An -tx1 2>/dev/null | tr -d ' \t\r\n')
    fi
    if [ -n "$ssid_hex" ]; then
        ssid_line="ssid=$ssid_hex"
    else
        ssid_line="ssid=P\"$(wesc "$ssid")\""
    fi

    if [ -n "$psk" ]; then
        psk_line=""
        # 64-hex raw PSK -> unquoted; 8..63 char passphrase -> wpa_passphrase 64-hex (immune to \, ")
        if [ "${#psk}" -eq 64 ] && printf '%s' "$psk" | grep -qE '^[0-9a-fA-F]{64}$'; then
            psk_line="psk=$psk"
        elif command -v wpa_passphrase >/dev/null 2>&1 && [ "${#psk}" -ge 8 ] && [ "${#psk}" -le 63 ]; then
            psk_hex=$(wpa_passphrase "$ssid" "$psk" 2>/dev/null | sed -n 's/^[[:space:]]*psk=\([0-9a-fA-F]\{64\}\)$/\1/p' | sed -n '1p')
            [ -n "$psk_hex" ] && psk_line="psk=$psk_hex"
        fi
        [ -n "$psk_line" ] || psk_line="psk=\"$(wesc "$psk")\""
        cat > /tmp/wpa.conf <<EOF
ctrl_interface=$WPA_CTRL
update_config=1
network={
    $ssid_line
    $psk_line
    key_mgmt=WPA-PSK
    proto=RSN WPA
    scan_ssid=1
}
EOF
        sec="WPA2"
    else
        cat > /tmp/wpa.conf <<EOF
ctrl_interface=$WPA_CTRL
update_config=1
network={
    $ssid_line
    key_mgmt=NONE
    scan_ssid=1
}
EOF
        sec="OPEN"
    fi
    chmod 600 /tmp/wpa.conf 2>/dev/null

    ok=0
    nl_started=0
    hs_fail=0
    for drv in nl80211 wext; do
        # Only try legacy wext if nl80211 failed to open its control socket
        if [ "$drv" = "wext" ] && [ "$nl_started" = "1" ]; then
            break
        fi
        rm -f "$WPA_CTRL/$W" 2>/dev/null || true
        wpa_supplicant -B -i "$W" -c /tmp/wpa.conf -D "$drv" >> "$LOG_FILE" 2>&1 || true
        sleep 1
        if [ ! -e "$WPA_CTRL/$W" ]; then
            log "wifi_connect: wpa_supplicant -D $drv did not create $WPA_CTRL/$W"
            pkill -f "wpa_supplicant.*$W" 2>/dev/null || true
            continue
        fi
        [ "$drv" = "nl80211" ] && nl_started=1
        max_wait=12
        [ "$drv" = "wext" ] && max_wait=8
        i=0
        saw_hs=0
        hs_drops=0
        while [ $i -lt $max_wait ]; do
            st=$(wpa_cli -p "$WPA_CTRL" -i "$W" status 2>/dev/null | sed -n 's/^wpa_state=//p')
            if [ "$st" = "COMPLETED" ]; then
                ok=1
                break
            elif [ "$st" = "4WAY_HANDSHAKE" ] || [ "$st" = "GROUP_HANDSHAKE" ]; then
                saw_hs=1
            elif [ "$saw_hs" = "1" ] && [ "$st" = "DISCONNECTED" ]; then
                hs_drops=$((hs_drops + 1))
                saw_hs=0
                if [ "$hs_drops" -ge 2 ]; then
                    hs_fail=1
                    log "wifi_connect: 4-way handshake failed twice for [$ssid] (wrong PSK)"
                    break
                fi
            fi
            i=$((i + 1))
            sleep 1
        done
        [ $ok -eq 1 ] && break
        pkill -f "wpa_supplicant.*$W" 2>/dev/null || true
        sleep 1
        rm -f "$WPA_CTRL/$W" 2>/dev/null || true
        [ $hs_fail -eq 1 ] && break
    done

    if [ $ok -ne 1 ]; then
        log "wifi_connect: association failed for [$ssid] (hs_fail=$hs_fail)"
        if [ "$ap_was_running" = "true" ]; then
            _apb=""
            for _cand in /rw_data/om/iap2/iap2_bridge.sh /rw_data/om/iap2_bridge.sh /rw_data/om/b/iap2_bridge.sh; do
                [ -x "$_cand" ] && { _apb="$_cand"; break; }
            done
            if [ -n "$_apb" ]; then
                log "wifi_connect: restoring addioCable SoftAP via $_apb"
                if grep -q 'ap-restore)' "$_apb" 2>/dev/null; then
                    if command -v setsid >/dev/null 2>&1; then
                        setsid /bin/sh "$_apb" ap-restore </dev/null >> "$LOG_FILE" 2>&1 &
                    else
                        nohup /bin/sh "$_apb" ap-restore </dev/null >> "$LOG_FILE" 2>&1 &
                    fi
                else
                    ensure_iap2_fifos
                    if command -v setsid >/dev/null 2>&1; then
                        setsid /bin/sh "$_apb" bootrun </dev/null >> "$LOG_FILE" 2>&1 &
                    else
                        nohup /bin/sh "$_apb" bootrun </dev/null >> "$LOG_FILE" 2>&1 &
                    fi
                    echo "$!" > "$IAP2_RUN/bootrun.pid" 2>/dev/null || true
                fi
            fi
        fi
        if [ "$hs_fail" = "1" ]; then
            printf '{"ok":false,"error":"assoc_failed","ap_was_running":%s,"message":"%s"}\n' "$ap_was_running" "$(jesc "$(msg wifi_wrong_psk "$ssid")")"
        else
            printf '{"ok":false,"error":"assoc_failed","ap_was_running":%s,"message":"%s"}\n' "$ap_was_running" "$(jesc "$(msg wifi_assoc_failed "$ssid")")"
        fi
        return
    fi

    ip4=""
    DHCP_SCRIPT="$BASE/bin/udhcpc.script"
    DHCP_PID="/run/udhcpc.$W.pid"
    # Use background renewal (-b -R -p) so DHCP leases stay alive across long sessions
    if [ -x "$BASE/bin/busybox" ] && [ -x "$DHCP_SCRIPT" ]; then
        "$BASE/bin/busybox" udhcpc -i "$W" -s "$DHCP_SCRIPT" -b -R -p "$DHCP_PID" -t 5 -T 2 >> "$LOG_FILE" 2>&1 || true
        ip4=$(ip -o -4 addr show dev "$W" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | sed -n '1p')
    elif command -v udhcpc >/dev/null 2>&1; then
        if [ -x "$DHCP_SCRIPT" ]; then
            udhcpc -i "$W" -s "$DHCP_SCRIPT" -b -R -p "$DHCP_PID" -t 5 -T 2 >> "$LOG_FILE" 2>&1 || true
        else
            udhcpc -i "$W" -b -R -p "$DHCP_PID" -t 5 -T 2 >> "$LOG_FILE" 2>&1 || true
        fi
        ip4=$(ip -o -4 addr show dev "$W" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | sed -n '1p')
    fi
    # Safe static fallback for home LAN if DHCP did not respond (reads ip=/gw= from wifi.txt if set)
    if [ -z "$ip4" ] && [ -f "$LAN_DIR/wifi.txt" ]; then
        lan_ssid=$(sed -n 's/^ssid=//p' "$LAN_DIR/wifi.txt" 2>/dev/null | tr -d '\r' | sed -n '1p')
        if [ -n "$lan_ssid" ] && [ "$ssid" = "$lan_ssid" ]; then
            lan_ip=$(sed -n 's/^ip=//p' "$LAN_DIR/wifi.txt" 2>/dev/null | tr -d '\r' | sed -n '1p')
            lan_gw=$(sed -n 's/^gw=//p' "$LAN_DIR/wifi.txt" 2>/dev/null | tr -d '\r' | sed -n '1p')
            [ -n "$lan_ip" ] || lan_ip="192.168.68.150/24"
            case "$lan_ip" in */*) ;; *) lan_ip="$lan_ip/24" ;; esac
            ip -4 addr flush dev "$W" 2>/dev/null || true
            ip addr add "$lan_ip" brd + dev "$W" 2>/dev/null || true
            [ -n "$lan_gw" ] && ip route replace default via "$lan_gw" dev "$W" metric 20 2>/dev/null || true
            ip link set "$W" up 2>/dev/null || true
            ip4=$(ip -o -4 addr show dev "$W" 2>/dev/null | sed -n 's/.*inet \([0-9.]*\)\/.*/\1/p' | sed -n '1p')
            log "wifi_connect: static fallback for [$ssid] -> ip=[$ip4]"
        fi
    fi

    saved_put "$ssid" "$psk" "$sec"
    log "wifi_connect: connected to [$ssid] ip=[$ip4]"

    if [ -n "$ip4" ]; then
        printf '{"ok":true,"ssid":"%s","ipv4":"%s","message":"%s"}\n' \
            "$(jesc "$ssid")" "$(jesc "$ip4")" "$(jesc "$(msg wifi_connected "$ssid" "$ip4")")"
    else
        printf '{"ok":true,"ssid":"%s","ipv4":"","message":"%s"}\n' \
            "$(jesc "$ssid")" "$(jesc "$(msg wifi_no_dhcp "$ssid")")"
    fi
}

cmd_wifi_disconnect() {
    if ap_is_actually_running; then
        printf '{"ok":false,"error":"ap_active","message":"%s"}\n' "$(msg wifi_disconnect_ap_active)"
        return
    fi
    W=$(first_wl)
    [ -n "$W" ] && stop_udhcpc "$W"
    _sta_p=$(sta_wpa_pids)
    if [ -n "$_sta_p" ]; then
        for p in $_sta_p; do kill "$p" 2>/dev/null || true; done
        sleep 1
        for p in $(sta_wpa_pids); do kill -9 "$p" 2>/dev/null || true; done
    fi
    [ -n "$W" ] && rm -f "$WPA_CTRL/$W" 2>/dev/null || true
    [ -n "$W" ] && ip route del default dev "$W" 2>/dev/null || true
    [ -n "$W" ] && ip -4 addr flush dev "$W" 2>/dev/null || true
    log "wifi_disconnect: done"
    printf '{"ok":true,"message":"%s"}\n' "$(msg wifi_disconnected)"
}

cmd_wifi_forget() {
    ssid=${IQ_SSID:-}
    saved_del "$ssid" || { log "wifi_forget: cannot write $SAVED_FILE"; save_failed; return; }
    printf '{"ok":true,"message":"%s"}\n' "$(jesc "$(msg wifi_forgot_name "$ssid")")"
}

cmd_system_reboot() {
    log "system_reboot requested from UI"
    _rb_cmd='cd /tmp 2>/dev/null || true; sync; sleep 1; /bin/systemctl --no-block reboot 2>/dev/null || systemctl --no-block reboot 2>/dev/null || /sbin/reboot 2>/dev/null || true; sleep 3; sync; /bin/systemctl --force reboot 2>/dev/null || /sbin/reboot -f 2>/dev/null || reboot -f 2>/dev/null'
    if command -v setsid >/dev/null 2>&1; then
        setsid /bin/sh -c "$_rb_cmd" </dev/null >/dev/null 2>&1 &
    else
        ( eval "$_rb_cmd" ) </dev/null >/dev/null 2>&1 &
    fi
    printf '{"ok":true,"message":"%s"}\n' "$(msg reboot_starting)"
}

# Off switches that only remove a file still work on a full disk, and so does starting CarPlay now.
case "$ACTION" in
    set_lang|set_brand|set_vehicle|wifi_forget|carplay_autostart_on|carplay_switch|carplay_mode|carplay_ev|carplay_ultra|carplay_ultra_style|carplay_radio|carplay_dock|carplay_corners|carplay_theme|carplay_hotspot|carplay_scale|\
    confirm_enable|fastboot_enable|autoproj_enable|precond_auto|precond_min_soc|precond_max_min|starkey_*|wheelkey_mode|mapkey_mode|navkey_mode|mediakey_mode|\
    modekey_mode|swrc_swap|dual_nav|tbt_source|aa_dpi|sli_mode|faw_set|lka_set|ota_enable|avatar_set|autoheat_set|rclimate_*|statusbar_disable|evpanel_disable|evpanel_slot|evpanel_hero|drivedata_*)
        can_save || { log "$ACTION: cannot write to $BASE"; save_failed; exit 0; } ;;
esac

case "$ACTION" in
    status)                cmd_status ;;
    carplay_enable)        cmd_carplay_live_on ;;
    carplay_disable)       cmd_carplay_live_off ;;
    carplay_live_on)       cmd_carplay_live_on ;;
    carplay_live_off)      cmd_carplay_live_off ;;
    carplay_autostart_on)  cmd_carplay_autostart_on ;;
    carplay_autostart_off) cmd_carplay_autostart_off ;;
    carplay_hudshim_on)    cmd_carplay_hudshim_on ;;
    carplay_hudshim_off)   cmd_carplay_hudshim_off ;;
    carplay_switch)        cmd_carplay_switch ;;
    carplay_mode)          cmd_carplay_mode ;;
    carplay_ev)            cmd_carplay_ev ;;
    carplay_ultra)         cmd_carplay_ultra ;;
    carplay_ultra_style)   cmd_carplay_ultra_style ;;
    carplay_radio)         cmd_carplay_radio ;;
    carplay_dock)          cmd_carplay_dock ;;
    carplay_corners)       cmd_carplay_corners ;;
    carplay_theme)         cmd_carplay_theme ;;
    carplay_hotspot)       cmd_carplay_hotspot ;;
    mute_pause)            cmd_mute_pause ;;
    multitouch)            cmd_multitouch ;;
    carplay_scale)         cmd_carplay_scale ;;
    ssh_enable)            cmd_ssh_enable ;;
    ssh_disable)           cmd_ssh_disable ;;
    wifi_scan)             cmd_wifi_scan ;;
    wifi_saved)            cmd_wifi_saved ;;
    wifi_connect)          cmd_wifi_connect ;;
    wifi_disconnect)       cmd_wifi_disconnect ;;
    wifi_forget)           cmd_wifi_forget ;;
    system_reboot)         cmd_system_reboot ;;
    set_lang)              cmd_set_lang ;;
    set_vehicle)           cmd_set_vehicle ;;
    set_brand)             cmd_set_brand ;;
    sync_syslang)          cmd_sync_syslang ;;
    confirm_enable)        cmd_confirm_enable ;;
    confirm_disable)       cmd_confirm_disable ;;
    fastboot_enable)       cmd_fastboot_enable ;;
    fastboot_disable)      cmd_fastboot_disable ;;
    autoproj_enable)       cmd_autoproj_enable ;;
    autoproj_disable)      cmd_autoproj_disable ;;
    carplay_front)         cmd_carplay_front ;;
    carplay_wait)          cmd_carplay_wait ;;
    precond_start)         cmd_precond_start ;;
    precond_stop)          cmd_precond_stop ;;
    precond_toggle)        cmd_precond_toggle ;;
    precond_auto)          cmd_precond_auto ;;
    precond_min_soc)       cmd_precond_min_soc ;;
    precond_max_min)       cmd_precond_max_min ;;
    ota_enable)            cmd_ota_enable ;;
    ota_disable)           cmd_ota_disable ;;
    starkey_mode)          cmd_starkey_mode ;;
    starkey_toggle)        cmd_starkey_toggle ;;
    wheelkey_mode)         cmd_wheelkey_mode ;;
    mapkey_mode)           cmd_mapkey_mode ;;
    navkey_mode)           cmd_navkey_mode ;;
    mediakey_mode)         cmd_mediakey_mode ;;
    modekey_mode)          cmd_modekey_mode ;;
    swrc_swap)             cmd_swrc_swap ;;
    dual_nav)              cmd_dual_nav ;;
    tbt_source)            cmd_tbt_source ;;
    aa_dpi)                cmd_aa_dpi ;;
    sli_mode)              cmd_sli_mode ;;
    sli_trigger)           cmd_sli_trigger ;;
    faw_set)               cmd_faw_set ;;
    faw_trigger)           cmd_faw_trigger ;;
    lka_set)               cmd_lka_set ;;
    lka_trigger)           cmd_lka_trigger ;;
    hud_set)               cmd_hud_set ;;
    hud_trigger)           cmd_hud_trigger ;;
    autoheat_set)          cmd_autoheat_set ;;
    autoheat_trigger)      cmd_autoheat_trigger ;;
    rclimate_set)          cmd_rclimate_set ;;
    rclimate_seats)        cmd_rclimate_seats ;;
    rclimate_extend)       cmd_rclimate_extend ;;
    rclimate_log)          cmd_rclimate_log ;;
    statusbar_enable)      cmd_statusbar_enable ;;
    statusbar_disable)     cmd_statusbar_disable ;;
    evpanel_enable)        cmd_evpanel_enable ;;
    evpanel_disable)       cmd_evpanel_disable ;;
    evpanel_slot)          cmd_evpanel_slot ;;
    evpanel_hero)          cmd_evpanel_hero ;;
    fuelpanel_slot)        cmd_fuelpanel_slot ;;
    service_remind)        cmd_service_remind ;;
    drives_record)         cmd_drives_record ;;
    drives_list)           cmd_drives_list ;;
    drives_export)         cmd_drives_export ;;
    drives_clear)          cmd_drives_clear ;;
    drivedata_set)         cmd_drivedata_set ;;
    drivedata_price)       cmd_drivedata_price ;;
    popup_test)            cmd_popup_test ;;
    canlog_start)          cmd_canlog_start ;;
    canlog_stop)           cmd_canlog_stop ;;
    canlog_mark)           cmd_canlog_mark ;;
    radiolog_start)        cmd_radiolog_start ;;
    radiolog_stop)         cmd_radiolog_stop ;;
    logs_list)             cmd_logs_list ;;
    logs_read)             cmd_logs_read ;;
    logs_export)           cmd_logs_export ;;
    logs_delete)           cmd_logs_delete ;;
    logs_clear)            cmd_logs_clear ;;
    usb_list)              cmd_usb_list ;;
    usb_run)               cmd_usb_run ;;
    bootlogo_set)          cmd_bootlogo_set ;;
    bootlogo_restore)      cmd_bootlogo_restore ;;
    avatar_list)           cmd_avatar_list ;;
    avatar_set)            cmd_avatar_set ;;
    avatar_restore)        cmd_avatar_restore ;;
    *)                     printf '{"ok":false,"error":"unknown_action"}\n' ;;
esac
