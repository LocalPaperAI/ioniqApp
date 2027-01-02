#!/bin/sh
# ioniq-lang.sh - Translated backend messages, atomic settings writer, and cached
# Hyundai/Kia brand detection. Sourced by other scripts (not executed directly).
# Callers set SETTINGS_FILE (usually /rw_data/ioniqapp/settings.conf) and optionally LANG_DIR.
#
# Detection policy:
#   - detect_brand() and detect_lang() run ONLY on USB install, on boot, and when the
#     user manually switches Brand or Language back to "auto".
#   - Resolved results are cached via save_setting() (atomic rename, preserves VEHICLE=
#     and all other keys, skips disk writes when the value is unchanged).
#
# Message templates in lang_<code>.txt may contain brand tokens expanded by msg():
#   @BRAND@    -> "Hyundai" or "Kia"
#   @BRAND_S@  -> "Hyundais" or "Kias"   (Swedish possessive form)
#   @CONNECT@  -> "Bluelink" or "Kia Connect"
#   @APP@      -> "IONIQ Control", "Hyundai Control" or "Kia Control"
#   @TOOLS@    -> "IONIQ Tools" or "Kia Tools"
LANG_DIR=${LANG_DIR:-${0%/*}}

# A language exists when it has a lang_<code>.txt file
is_lang() {
    case "$1" in ''|*[!a-z]*) return 1 ;; esac
    [ -f "$LANG_DIR/lang_$1.txt" ]
}

# List all installed language codes dynamically from $LANG_DIR/lang_*.txt
# (automatically covers da, de, en, es, fr, it, pl, sk, sv, tr, zh and any future language pack).
available_langs() {
    for _lf in "$LANG_DIR"/lang_*.txt; do
        [ -f "$_lf" ] || continue
        _lc=${_lf##*/lang_}
        _lc=${_lc%.txt}
        case "$_lc" in ''|*[!a-z]*) continue ;; esac
        printf '%s\n' "$_lc"
    done
}

# Valid LANG_MODE= values: "auto" (match vehicle language) or any installed language code
is_lang_mode() {
    [ "$1" = "auto" ] && return 0
    is_lang "$1"
}

# Map locale/language strings (e.g. "EN_UK", "pl_PL.UTF-8", "Polski", "POL", "tr-TR", "Español")
# to an installed code. Any future language with lang_<code>.txt is accepted automatically via its ISO prefix.
normalize_lang() {
    _nl=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    _out=""
    case "$_nl" in
        sv|sv[-_.]*|swe|swedish|svenska)                  _out="sv" ;;
        de|de[-_.]*|deu|ger|german|deutsch)               _out="de" ;;
        fr|fr[-_.]*|fra|fre|french|fran*)                 _out="fr" ;;
        it|it[-_.]*|ita|italian|italiano)                 _out="it" ;;
        pl|pl[-_.]*|pol|polish|polski)                    _out="pl" ;;
        tr|tr[-_.]*|tur|turkish|turkce|türkçe|tuerkisch)  _out="tr" ;;
        es|es[-_.]*|esp|spa|spanish|espanol|español|castell*) _out="es" ;;
        sk|sk[-_.]*|slk|slo|svk|slovak|slovencina|slovenčina|slovenČina) _out="sk" ;;
        da|da[-_.]*|dan|dnk|danish|dansk)                 _out="da" ;;
        zh|zh[-_.]*|zho|chi|cht|twn|chinese|繁體中文|中文)  _out="zh" ;;
        en|en[-_.]*|eng|enu|english|inglese)              _out="en" ;;
        *)
            _pfx=${_nl%%[-_.]*}
            is_lang "$_pfx" && _out="$_pfx"
            ;;
    esac
    if [ -n "$_out" ] && is_lang "$_out"; then
        echo "$_out"
        return 0
    fi
    return 1
}

# Human-readable native name for backend toast messages
lang_display_name() {
    case "$1" in
        sv) echo "Svenska" ;;
        de) echo "Deutsch" ;;
        fr) echo "Français" ;;
        it) echo "Italiano" ;;
        pl) echo "Polski" ;;
        tr) echo "Türkçe" ;;
        es) echo "Español" ;;
        sk) echo "Slovenčina" ;;
        da) echo "Dansk" ;;
        zh) echo "繁體中文" ;;
        en) echo "English" ;;
        *)  printf '%s' "$1" | tr '[:lower:]' '[:upper:]' ;;
    esac
}

# Detect vehicle display language (called ONLY on install, boot, or manual switch to "auto").
# Priority: optional QML hint -> $_base/sys_lang cache -> loaded Qt .qm files in AppHomeScreen
#           (dynamic regex from lang_*.txt, including hyphenated regions like translation_fr-eu.qm
#           and translation_en-gb.qm) -> non-Korean AppHomeScreen/AppSetup env or /etc/locale.conf -> "en".
# Note: LG's AppLauncher exports LANG=ko_KR.UTF-8 globally on European Gen5W_L units, so process
# environment variables come AFTER loaded .qm files and ignore ko/ko_*.
detect_lang() {
    if [ -n "${1:-}" ]; then
        _h=$(normalize_lang "$1") && { echo "$_h"; return 0; }
    fi

    _base=${SETTINGS_FILE%/*}
    if [ -f "$_base/sys_lang" ]; then
        _sl=$(sed -n '1p' "$_base/sys_lang" 2>/dev/null | tr -d '\r\n')
        _h=$(normalize_lang "$_sl") && { echo "$_h"; return 0; }
    fi

    # 3. Loaded Qt .qm files (prefer AppHomeScreen's own .qm over widget fallback .qm;
    #    handles translation_fr-eu.qm, translation_en-gb.qm, AppHomeScreen_EN_UK.qm, AppHomeScreen_PL.qm)
    _maps=${IONIQ_MAPS_FILE:-}
    if [ -z "$_maps" ]; then
        _hp=$(pidof AppHomeScreen 2>/dev/null | awk '{print $1}')
        [ -n "$_hp" ] && _maps="/proc/$_hp/maps"
    fi
    if [ -n "$_maps" ] && [ -r "$_maps" ]; then
        _alt=$(available_langs | tr '\n' '|' | sed 's/|$//')
        if [ -n "$_alt" ]; then
            _qm=$({ grep -i 'AppHomeScreen.*\.qm' "$_maps" 2>/dev/null || true; cat "$_maps" 2>/dev/null || true; } \
                | grep -oiE "_(${_alt})([-_][a-z]+)?\.qm" | head -n 1 || true)
            if [ -n "$_qm" ]; then
                _qc=$(printf '%s' "$_qm" | sed 's/^_//; s/[-_].*//; s/\.qm$//' | tr '[:upper:]' '[:lower:]')
                if is_lang "$_qc"; then echo "$_qc"; return 0; fi
            fi
        fi
    fi

    for _proc in AppHomeScreen AppSetup; do
        _pid=$(pidof "$_proc" 2>/dev/null | awk '{print $1}')
        if [ -n "$_pid" ] && [ -r "/proc/$_pid/environ" ]; then
            _env=$(tr '\0' '\n' < "/proc/$_pid/environ" 2>/dev/null || true)
            for _var in LC_ALL LC_MESSAGES LANGUAGE LANG; do
                _val=$(printf '%s\n' "$_env" | sed -n "s/^${_var}=//p" | sed -n '1p')
                case "$_val" in ''|ko|ko[-_.]*|KO|KO[-_.]*) continue ;; esac
                _h=$(normalize_lang "$_val") && { echo "$_h"; return 0; }
            done
        fi
    done
    if [ -f /etc/locale.conf ]; then
        for _var in LC_ALL LC_MESSAGES LANG; do
            _val=$(sed -n "s/^${_var}=//p" /etc/locale.conf 2>/dev/null | tr -d '\r"' | sed -n '1p')
            case "$_val" in ''|ko|ko[-_.]*|KO|KO[-_.]*) continue ;; esac
            _h=$(normalize_lang "$_val") && { echo "$_h"; return 0; }
        done
    fi

    echo "en"
}

# Read persisted LANG_MODE= ("auto" or explicit language code).
# Backwards-compatible: if LANG_MODE= is absent but LANG= is set, treat that as manual.
get_lang_mode() {
    _m=$(sed -n 's/^LANG_MODE=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    if is_lang_mode "$_m"; then echo "$_m"; return 0; fi
    _v=$(sed -n 's/^LANG=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    if is_lang "$_v"; then echo "$_v"; return 0; fi
    echo "auto"
}

# Read cached DETECTED_LANG= from settings.conf (never probes the system)
get_detected_lang() {
    _dl=$(sed -n 's/^DETECTED_LANG=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    if is_lang "$_dl"; then echo "$_dl"; else echo "en"; fi
}

# Effective active language (cached lookup only; NEVER calls detect_lang())
get_lang() {
    _m=$(get_lang_mode)
    if is_lang "$_m"; then echo "$_m"; return 0; fi
    _v=$(sed -n 's/^LANG=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    if is_lang "$_v"; then echo "$_v"; return 0; fi
    get_detected_lang
}

# Mirror effective language to /rw_data/om/iap2/lang.conf atomically only when changed.
sync_lang_mirror() {
    [ -d /rw_data/om/iap2 ] || return 0
    write_if_changed /rw_data/om/iap2/lang.conf "$1"
}

# Atomically update one KEY=VALUE in $SETTINGS_FILE while preserving all other keys
# (including VEHICLE=). Skips writing completely when the key already holds that value.
save_setting() {
    _sk=$1
    _sv=$2
    _base=${SETTINGS_FILE%/*}
    if [ -f "$SETTINGS_FILE" ]; then
        if grep -q "^${_sk}=" "$SETTINGS_FILE" 2>/dev/null; then
            _cur=$(sed -n "s/^${_sk}=//p" "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
            [ "$_cur" = "$_sv" ] && return 0
        fi
    fi
    mkdir -p "$_base" 2>/dev/null || true
    _tmp="${SETTINGS_FILE}.tmp.$$"
    if [ -f "$SETTINGS_FILE" ]; then
        _others=$(grep -v "^${_sk}=" "$SETTINGS_FILE" 2>/dev/null || true)
        _ok=0
        { printf '%s=%s\n' "$_sk" "$_sv" && { [ -z "$_others" ] || printf '%s\n' "$_others"; }; } > "$_tmp" 2>/dev/null && _ok=1
    else
        _ok=0
        printf '%s=%s\n' "$_sk" "$_sv" > "$_tmp" 2>/dev/null && _ok=1
    fi
    if [ "$_ok" = "1" ]; then
        chmod 644 "$_tmp" 2>/dev/null || true
        command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$_tmp" 2>/dev/null || true
        sync 2>/dev/null || true
        mv -f "$_tmp" "$SETTINGS_FILE" 2>/dev/null && return 0
    fi
    rm -f "$_tmp" 2>/dev/null || true
    command -v log >/dev/null 2>&1 && log "ERROR: could not save $_sk in $SETTINGS_FILE (is /rw_data full?)"
    return 1
}

# Write a single-line file atomically only when its content differs (or file is missing).
write_if_changed() {
    _wf=$1
    _wv=$2
    if [ -f "$_wf" ]; then
        _wc=$(sed -n '1p' "$_wf" 2>/dev/null | tr -d '\r\n')
        [ "$_wc" = "$_wv" ] && return 0
    fi
    mkdir -p "${_wf%/*}" 2>/dev/null || true
    _wt="${_wf}.tmp.$$"
    printf '%s\n' "$_wv" > "$_wt" 2>/dev/null || { rm -f "$_wt" 2>/dev/null || true; return 1; }
    chmod 644 "$_wt" 2>/dev/null || true
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$_wt" 2>/dev/null || true
    mv -f "$_wt" "$_wf" 2>/dev/null || { rm -f "$_wt" 2>/dev/null || true; return 1; }
}

# Valid BRAND= values: "auto" (use cached detection) or manual override ("hyundai" / "kia" / "kia_blue" / "genesis")
is_brand_mode() {
    case "$1" in auto|hyundai|kia|kia_blue|genesis) return 0 ;; *) return 1 ;; esac
}

is_kia_brand() {
    case "$1" in kia|kia_blue) return 0 ;; *) return 1 ;; esac
}

is_genesis_brand() {
    [ "$1" = "genesis" ]
}

# Distinguish Kia Eco Blue (qml_eco3.0, e.g. EV6 CV_E / -gui:3) from Kia Neon Purple (qml_new2.0 / -gui:1).
detect_kia_variant() {
    _kv_ver=${1:-}
    _kv_hsc=${2:-}
    case " $_kv_hsc " in
        *" -gui:1 "*) echo "kia"; return 0 ;;
        *" -gui:3 "*) echo "kia_blue"; return 0 ;;
    esac
    _kv_share=${IONIQ_APP_SHARE_DIR:-/app/share/AppHomeScreen}
    if [ -d "$_kv_share/qml_eco3.0" ] && [ ! -d "$_kv_share/qml_new2.0" ]; then
        echo "kia_blue"; return 0
    fi
    case "$_kv_ver" in
        CV_E*|CV.*|CV*|MV*) echo "kia_blue"; return 0 ;;
    esac
    echo "kia"
}

# Best-effort vehicle brand detection using read-only firmware metadata (POSIX /bin/sh).
# Called ONLY on install, on boot, or when the user manually switches Brand to "auto".
# Priority:
#   1. Firmware platform prefixes in /etc/version.txt (then /app/share/version/*):
#      real Kia EV6 units report CV_E.EUR.S5W_L... / CV.EUR.S5W_L... (no literal "kia"!).
#   2. Default Device Name in /Data/bluetooth/vbt.conf and /app/data/vbt/VBTConfig.json
#      (JSON or key=value format).
#   3. Unified 5W.XXX firmware AppHomeScreen buyer flag (-by:1 = Kia, -by:0/-by:2 = Hyundai/Genesis).
#   4. Safe fallback to "hyundai".
detect_brand() {
    _hsc=${IONIQ_HOMESCREEN_CMDLINE:-}
    if [ -z "$_hsc" ]; then
        _hp=$(pidof AppHomeScreen 2>/dev/null | awk '{print $1}')
        if [ -n "$_hp" ] && [ -r "/proc/$_hp/cmdline" ]; then
            _hsc=$(tr '\0' ' ' < "/proc/$_hp/cmdline" 2>/dev/null || true)
        fi
    fi

    # 1. Firmware chassis prefixes (uppercased; e.g. CV_E/CV=EV6, SG2=Niro, CE=IONIQ 6, NE=IONIQ 5, JW/JX/JK/RG3/IK=Genesis)
    _ver=""
    for _vf in ${IONIQ_VERSION_FILE:-/etc/version.txt /app/share/version/*}; do
        [ -f "$_vf" ] || continue
        _ver=$(sed -n '1p' "$_vf" 2>/dev/null | tr -d '\r\n' | tr '[:lower:]' '[:upper:]')
        case "$_ver" in
            JW*|JX*|JK*|RG3*|IK*)
                echo "genesis"; return 0 ;;
            CV_E*|CV.*|CV*|SG2*|MV*|NQ5*|DL3*|DE*|QL*|CD*|MQ4*|SK3*|KA4*|JA*|YB*|SP2*|CK*|SV*|SW*)
                detect_kia_variant "$_ver" "$_hsc"; return 0 ;;
            CE*|NE*|AX*|OS*|SX2*|NX4*|TM*|MX5*|CN7*|PD*|BC3*|AC3*|DN8*|US4*|AE*)
                echo "hyundai"; return 0 ;;
        esac
    done

    # 2. Bluetooth Default Device Name in /Data/bluetooth/vbt.conf and /app/data/vbt/VBTConfig.json
    #    (LG firmware writes bare "Soul" as an early-boot uninitialized placeholder on Hyundai units; skip it)
    for _cf in "${IONIQ_VBT_CONF:-/Data/bluetooth/vbt.conf}" "${IONIQ_VBT_JSON:-/app/data/vbt/VBTConfig.json}"; do
        [ -f "$_cf" ] || continue
        _vbt=$(tr -d '\r' < "$_cf" 2>/dev/null | tr '\n' ' ' | sed -n 's/.*"Default Device Name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
        if [ -z "$_vbt" ]; then
            _vbt=$(sed -n 's/^[[:space:]]*Default Device Name[[:space:]]*=[[:space:]]*//p' "$_cf" 2>/dev/null | tr -d '\r"' | sed -n '1p')
        fi
        _vbt_lc=$(printf '%s' "$_vbt" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        case "$_vbt_lc" in ''|soul) continue ;; esac
        case "$_vbt_lc" in
            *genesis*|*gv60*|*gv70*|*gv80*|*g70*|*g80*|*g90*)
                echo "genesis"; return 0 ;;
            *kia*|*ev6*|*ev9*|*ev3*|*ev4*|*ev5*|*niro*|*sportage*|*xceed*|*proceed*|*ceed*|*sorento*|*soul*|*seltos*|*stinger*|*carnival*|*picanto*|*stonic*|*rio*|*k5*|*k8*|*optima*|*forte*|*telluride*)
                detect_kia_variant "$_ver" "$_hsc"; return 0 ;;
            *hyundai*|*ioniq*|*inster*|*kona*|*tucson*|*santa*|*elantra*|*avante*|*sonata*|*i10*|*i20*|*i30*|*bayon*|*staria*|*palisade*|*venue*|*nexo*|*veloster*|*casper*)
                echo "hyundai"; return 0 ;;
        esac
    done

    # 3. Unified 5W.XXX firmware AppHomeScreen buyer/GUI flag (-by:1 = Kia, -by:2/-gui:2 = Genesis, -by:0 = Hyundai)
    case " $_hsc " in
        *" -by:2 "*|*" -gui:2 "*) echo "genesis"; return 0 ;;
        *" -by:1 "*) detect_kia_variant "$_ver" "$_hsc"; return 0 ;;
        *" -by:0 "*) echo "hyundai"; return 0 ;;
    esac

    # 4. Default fallback when no signature matches
    echo "hyundai"
}

# Model/theme hint for a Hyundai: "elantra" (CN7 / Elantra silhouette on new2.0, -gui:1),
# "hyundai" (other cars with the blue theme new2.0, -gui:1), or nothing (IONIQ and other eco3.0 cars).
detect_model() {
    for _vf in ${IONIQ_VERSION_FILE:-/etc/version.txt /app/share/version/*}; do
        [ -f "$_vf" ] || continue
        case "$(sed -n '1p' "$_vf" 2>/dev/null)" in CN7*) echo "elantra"; return 0 ;; esac
    done
    # unified 5W.XXX firmware: only the Bluetooth name tells the car. Early in some boots it is still
    # LG's placeholder "Soul", or missing: then the Elantra seen before is still an Elantra.
    _named=""
    for _cf in "${IONIQ_VBT_CONF:-/Data/bluetooth/vbt.conf}" "${IONIQ_VBT_JSON:-/app/data/vbt/VBTConfig.json}"; do
        [ -f "$_cf" ] || continue
        case "$(sed -n 's/.*Default Device Name"\{0,1\}[[:space:]]*[:=][[:space:]]*"\{0,1\}\([^",]*\).*/\1/p' "$_cf" 2>/dev/null)" in
            *[Ee]lantra*|*ELANTRA*|*[Aa]vante*|*AVANTE*) echo "elantra"; return 0 ;;
            ''|[Ss][Oo][Uu][Ll]) ;;
            *) _named=1 ;;
        esac
    done
    [ -n "$_named" ] || [ "$(get_model)" != "elantra" ] || { echo "elantra"; return 0; }
    _hsc=${IONIQ_HOMESCREEN_CMDLINE:-}
    if [ -z "$_hsc" ]; then
        _hp=$(pidof AppHomeScreen 2>/dev/null | awk '{print $1}')
        [ -z "$_hp" ] || _hsc=$(tr '\0' ' ' < "/proc/$_hp/cmdline" 2>/dev/null || true)
    fi
    case " $_hsc " in
        *" -gui:1 "*) echo "hyundai" ;;
        *" -gui:"*) ;;
        *) [ "$(get_model)" != "hyundai" ] || echo "hyundai" ;;   # Home is not running yet: as last time
    esac
    return 0
}

get_model() { sed -n '1p' "${SETTINGS_FILE%/*}/model" 2>/dev/null | tr -d '\r'; }

get_brand_mode() {
    _b=$(sed -n 's/^BRAND=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    if is_brand_mode "$_b"; then echo "$_b"; else echo "auto"; fi
}

get_detected_brand() {
    _db=$(sed -n 's/^DETECTED_BRAND=//p' "$SETTINGS_FILE" 2>/dev/null | tr -d '\r' | sed -n '1p')
    case "$_db" in
        kia|kia_blue|genesis|hyundai) echo "$_db" ;;
        *) echo "hyundai" ;;
    esac
}

# Effective active brand (cached lookup only; NEVER calls detect_brand())
get_brand() {
    _bm=$(get_brand_mode)
    case "$_bm" in
        kia|kia_blue|genesis|hyundai) echo "$_bm" ;;
        *) get_detected_brand ;;
    esac
}

brand_name()         { _b=$(get_brand); if is_kia_brand "$_b"; then echo "Kia"; elif is_genesis_brand "$_b"; then echo "Genesis"; else echo "Hyundai"; fi; }
brand_name_s()       { _b=$(get_brand); if is_kia_brand "$_b"; then echo "Kias"; elif is_genesis_brand "$_b"; then echo "Genesis vehicles"; else echo "Hyundais"; fi; }
brand_connect_name() { _b=$(get_brand); if is_kia_brand "$_b"; then echo "Kia Connect"; elif is_genesis_brand "$_b"; then echo "Genesis Connected Services"; else echo "Bluelink"; fi; }
brand_app_name() {
    _b=$(get_brand)
    if is_kia_brand "$_b"; then _pfx="Kia"
    elif is_genesis_brand "$_b"; then _pfx="Genesis"
    elif [ "$(get_model)" = "elantra" ] || [ "$(get_model)" = "hyundai" ]; then _pfx="Hyundai"
    else _pfx="IONIQ"; fi
    case "$(get_lang)" in
        da) printf '%s Kontrol\n' "$_pfx" ;;
        de) printf '%s Steuerung\n' "$_pfx" ;;
        es) printf 'Control %s\n' "$_pfx" ;;
        fr) printf 'Contrôle %s\n' "$_pfx" ;;
        it) printf 'Controllo %s\n' "$_pfx" ;;
        pl) printf 'Sterowanie %s\n' "$_pfx" ;;
        sk) printf 'Ovládanie %s\n' "$_pfx" ;;
        sv) printf '%s Kontroll\n' "$_pfx" ;;
        tr) printf '%s Kontrol\n' "$_pfx" ;;
        zh) printf '%s 控制\n' "$_pfx" ;;
        *)  printf '%s Control\n' "$_pfx" ;;
    esac
}
brand_tools_name()   { _b=$(get_brand); if is_kia_brand "$_b"; then echo "Kia Tools"; elif is_genesis_brand "$_b"; then echo "Genesis Tools"; else echo "IONIQ Tools"; fi; }

# Update $_base/brand and fallback icon PNGs only when the active brand changed (or files missing).
sync_brand_assets() {
    _ab=$1
    _base=${SETTINGS_FILE%/*}
    _prev=""
    [ -f "$_base/brand" ] && _prev=$(sed -n '1p' "$_base/brand" 2>/dev/null | tr -d '\r\n')
    write_if_changed "$_base/brand" "$_ab"
    _isuf="$_ab"
    [ "$_ab" = "kia_blue" ] && _isuf="kia_night"
    for _icon in control terminal; do
        _src="$_base/ui/icon_ioniq_${_icon}_${_isuf}.png"
        [ -f "$_src" ] || _src="$_base/ui/icon_ioniq_${_icon}_kia.png"
        _dst="$_base/ui/icon_ioniq_${_icon}.png"
        if [ -f "$_src" ] && { [ "$_prev" != "$_ab" ] || [ ! -f "$_dst" ]; }; then
            cp -f "$_src" "$_dst.tmp.$$" 2>/dev/null && \
            chmod 644 "$_dst.tmp.$$" 2>/dev/null && \
            { command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$_dst.tmp.$$" 2>/dev/null || true; } && \
            mv -f "$_dst.tmp.$$" "$_dst" 2>/dev/null || rm -f "$_dst.tmp.$$" 2>/dev/null || true
        fi
    done
}

# Run brand & language detection once (install/boot), preserving VEHICLE= and manual
# BRAND=/LANG_MODE= overrides. Each key/file is written atomically only if changed.
run_detect_and_sync() {
    _db=$(detect_brand)
    _dl=$(detect_lang)
    _bm=$(get_brand_mode)
    _lm=$(get_lang_mode)
    if is_lang "$_lm"; then _al="$_lm"; else _al="$_dl"; fi
    save_setting DETECTED_BRAND "$_db"
    save_setting BRAND "$_bm"
    save_setting DETECTED_LANG "$_dl"
    save_setting LANG_MODE "$_lm"
    save_setting LANG "$_al"
    case "$_bm" in
        kia|kia_blue|genesis|hyundai) _ab="$_bm" ;;
        *) _ab="$_db" ;;
    esac
    write_if_changed "${SETTINGS_FILE%/*}/model" "$(detect_model)"
    sync_brand_assets "$_ab"
    sync_lang_mirror "$_al"
}

# msgs_json <prefix> <key...>: "key":"text",... of the messages <prefix><key>, in one go. Fails when one of them is not in
# the current language or needs more than copying (a brand token, a format, an escape): then msg has to do it.
msgs_json() {
    MP=$1; shift
    MP="$MP" MK="$*" awk '
        BEGIN { p = ENVIRON["MP"]; n = split(ENVIRON["MK"], k, " "); for (i = 1; i <= n; i++) want[p k[i]] = 1 }
        { e = index($0, "="); key = substr($0, 1, e - 1) }
        e && (key in want) && !(key in text) { text[key] = substr($0, e + 1) }
        END {
            for (i = 1; i <= n; i++) {
                v = text[p k[i]]
                if (v == "" || v ~ /[@%\\"\t\r]/) exit 1
                out = out sep "\"" k[i] "\":\"" v "\""; sep = ","
            }
            printf "%s", out
        }' "$LANG_DIR/lang_$(get_lang).txt" 2>/dev/null
}

# msg <key> [printf args...]: look up message in current language (fallback: English),
# expand brand tokens (@BRAND_S@, @BRAND@, @CONNECT@, @APP@, @TOOLS@) using cached get_brand(),
# then printf the format arguments.
msg() {
    _k=$1; shift
    _t=$(sed -n "s/^$_k=//p" "$LANG_DIR/lang_$(get_lang).txt" 2>/dev/null)
    [ -n "$_t" ] || _t=$(sed -n "s/^$_k=//p" "$LANG_DIR/lang_en.txt" 2>/dev/null)
    case "$_t" in *@*)     # brand and app name take some 30 processes, and few texts have them
        _ab=$(get_brand)
        if is_kia_brand "$_ab"; then
            _bn="Kia"; _bs="Kias"; _cn="Kia Connect"; _tn="Kia Tools"
        elif is_genesis_brand "$_ab"; then
            _bn="Genesis"; _bs="Genesis vehicles"; _cn="Genesis Connected Services"; _tn="Genesis Tools"
        else
            _bn="Hyundai"; _bs="Hyundais"; _cn="Bluelink"; _tn="IONIQ Tools"
        fi
        _an=$(brand_app_name)
        _t=$(printf '%s' "$_t" | sed \
            -e "s/@BRAND_S@/$_bs/g" \
            -e "s/@BRAND@/$_bn/g" \
            -e "s/@CONNECT@/$_cn/g" \
            -e "s/@APP@/$_an/g" \
            -e "s/@TOOLS@/$_tn/g")
    ;; esac
    # shellcheck disable=SC2059
    printf "${_t:-$_k}" "$@"
}
