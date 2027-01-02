#!/bin/sh
# tests/brand-lang.sh - Regression tests for Hyundai/Kia brand & language detection
# across real Gen5W_L firmware layouts (unified 5W.XXX + -by:1/-by:0, hyphenated .qm
# names like translation_fr-eu.qm / translation_en-gb.qm, LG "Soul" VBT placeholder,
# and atomic save_setting VEHICLE= preservation).
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

LANG_DIR="$REPO/backend"
SETTINGS_FILE="$TMP/settings.conf"
export LANG_DIR SETTINGS_FILE

# shellcheck disable=SC1091
. "$REPO/backend/ioniq-lang.sh"

assert_eq() {
    if [ "$1" != "$2" ]; then
        echo "FAIL ($3): expected '$2', got '$1'" >&2
        exit 1
    fi
}

# 1. Kia EV6 via regional /etc/version.txt chassis prefix (no literal "kia" in string) -> Kia Eco Blue (kia_blue)
printf 'CV_E.EUR.S5W_L.001.001.260128\n' > "$TMP/ver_ev6.txt"
printf '{}' > "$TMP/empty_vbt.json"
res=$(IONIQ_VERSION_FILE="$TMP/ver_ev6.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/empty_vbt.json" IONIQ_HOMESCREEN_CMDLINE="" IONIQ_APP_SHARE_DIR="$TMP/no_share" detect_brand)
assert_eq "$res" "kia_blue" "CV_E regional version prefix -> kia_blue"

# 2. Unified 5W.XXX firmware + LG "Soul" early-boot placeholder must NOT misdetect Hyundai (-by:0) as Kia
printf '5W.XXX.S5W_L.001.001.260128\n' > "$TMP/ver_5w.txt"
printf '{"VBT":{"GAP":{"Default Device Name":"Soul"}}}\n' > "$TMP/vbt_soul.json"
res=$(IONIQ_VERSION_FILE="$TMP/ver_5w.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/vbt_soul.json" \
    IONIQ_HOMESCREEN_CMDLINE="/app/bin/AppHomeScreen -l:3 -by:0 -gui:3" detect_brand)
assert_eq "$res" "hyundai" "LG Soul placeholder ignored on Hyundai -by:0"

# 3. Unified 5W.XXX firmware without Default Device Name on Kia:
#    -by:1 -gui:3 (qml_eco3.0) -> kia_blue; -by:1 -gui:1 (qml_new2.0) -> kia (Neon Purple)
res=$(IONIQ_VERSION_FILE="$TMP/ver_5w.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/empty_vbt.json" \
    IONIQ_HOMESCREEN_CMDLINE="/app/bin/AppHomeScreen -l:3 -by:1 -gui:3" detect_brand)
assert_eq "$res" "kia_blue" "Unified 5W.XXX with AppHomeScreen -by:1 -gui:3 -> kia_blue"
res=$(IONIQ_VERSION_FILE="$TMP/ver_5w.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/empty_vbt.json" \
    IONIQ_HOMESCREEN_CMDLINE="/app/bin/AppHomeScreen -l:3 -by:1 -gui:1" detect_brand)
assert_eq "$res" "kia" "Unified 5W.XXX with AppHomeScreen -by:1 -gui:1 -> kia (Neon)"

# 3b. Kia + qml_eco3.0-only share dir -> kia_blue; Kia + qml_new2.0 present -> kia
mkdir -p "$TMP/share_eco/qml_eco3.0" "$TMP/share_new/qml_eco3.0" "$TMP/share_new/qml_new2.0"
printf 'SG2.EUR.S5W_L.001.001.260820\n' > "$TMP/ver_sg2.txt"
res=$(IONIQ_VERSION_FILE="$TMP/ver_sg2.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/empty_vbt.json" \
    IONIQ_HOMESCREEN_CMDLINE="" IONIQ_APP_SHARE_DIR="$TMP/share_eco" detect_brand)
assert_eq "$res" "kia_blue" "Kia + qml_eco3.0-only -> kia_blue"
res=$(IONIQ_VERSION_FILE="$TMP/ver_sg2.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/empty_vbt.json" \
    IONIQ_HOMESCREEN_CMDLINE="" IONIQ_APP_SHARE_DIR="$TMP/share_new" detect_brand)
assert_eq "$res" "kia" "Kia + qml_new2.0 -> kia (Neon)"

# 4. Real Kia Soul EV ("Kia Soul" / "Soul EV") in VBTConfig.json still detects "kia"
printf '{"VBT":{"GAP":{"Default Device Name":"Soul EV"}}}\n' > "$TMP/vbt_soulev.json"
res=$(IONIQ_VERSION_FILE="$TMP/ver_5w.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/vbt_soulev.json" \
    IONIQ_HOMESCREEN_CMDLINE="" IONIQ_APP_SHARE_DIR="$TMP/no_share" detect_brand)
assert_eq "$res" "kia" "Real Soul EV VBT device name"

# 5. Hyphenated AppHomeScreen .qm filenames (translation_fr-eu.qm, translation_en-gb.qm)
#    must win even when an earlier widget fallback maps translation_en_GB.qm!
cat > "$TMP/maps_fr.txt" <<'EOF'
7fc104001000-7fc104002000 r--p 00000000 fd:03 132550 /app/plugins/WeatherWidget/localization/qm/translation_en_GB.qm
7fc107697000-7fc1076ca000 r--p 00000000 fd:03 136688 /app/share/AppHomeScreen/localization/qm/translation_fr-eu.qm
EOF
rm -f "$TMP/sys_lang"
res=$(IONIQ_MAPS_FILE="$TMP/maps_fr.txt" detect_lang)
assert_eq "$res" "fr" "Hyphenated translation_fr-eu.qm prioritized over widget en_GB fallback"

cat > "$TMP/maps_engb.txt" <<'EOF'
7fc107697000-7fc1076ca000 r--p 00000000 fd:03 136688 /app/share/AppHomeScreen/localization/qm/translation_en-gb.qm
EOF
res=$(IONIQ_MAPS_FILE="$TMP/maps_engb.txt" detect_lang)
assert_eq "$res" "en" "Hyphenated translation_en-gb.qm"

# Slovak: from the .qm file, from names and locales, and not mixed up with Slovenian
printf '%s\n' '7fc107697000-7fc1076ca000 r--p 00000000 fd:03 136688 /app/share/AppHomeScreen/localization/qm/translation_sk.qm' > "$TMP/maps_sk.txt"
assert_eq "$(IONIQ_MAPS_FILE="$TMP/maps_sk.txt" detect_lang)" "sk" "translation_sk.qm"
for l in sk sk_SK.UTF-8 SK-sk SVK Slovak slovenčina Slovenčina; do
    assert_eq "$(normalize_lang "$l")" "sk" "normalize_lang $l"
done
assert_eq "$(normalize_lang slovenian || echo none)" "none" "Slovenian is not Slovak"
assert_eq "$(lang_display_name sk)" "Slovenčina" "lang_display_name sk"

# Traditional Chinese: from the .qm file, from names and locales
printf '%s\n' '7fc107697000-7fc1076ca000 r--p 00000000 fd:03 136688 /app/share/AppHomeScreen/localization/qm/translation_zh-tw.qm' > "$TMP/maps_zh.txt"
assert_eq "$(IONIQ_MAPS_FILE="$TMP/maps_zh.txt" detect_lang)" "zh" "translation_zh-tw.qm"
for l in zh zh_TW.UTF-8 ZH-tw Chinese 繁體中文; do
    assert_eq "$(normalize_lang "$l")" "zh" "normalize_lang $l"
done
assert_eq "$(lang_display_name zh)" "繁體中文" "lang_display_name zh"

# 6. run_detect_and_sync preserves existing VEHICLE= and expands @BRAND@ / @TOOLS@ / @CONNECT@ tokens
printf 'VEHICLE=ev\n' > "$SETTINGS_FILE"
IONIQ_VERSION_FILE="$TMP/ver_5w.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/empty_vbt.json" \
    IONIQ_HOMESCREEN_CMDLINE="/app/bin/AppHomeScreen -by:1 -gui:3" IONIQ_MAPS_FILE="$TMP/maps_fr.txt" \
    run_detect_and_sync
assert_eq "$(sed -n 's/^VEHICLE=//p' "$SETTINGS_FILE")" "ev" "VEHICLE= preserved across run_detect_and_sync"
assert_eq "$(get_brand)" "kia_blue" "get_brand cached kia_blue"
assert_eq "$(get_lang)" "fr" "get_lang cached fr"
assert_eq "$(brand_name)" "Kia" "brand_name Kia on kia_blue"
assert_eq "$(brand_app_name)" "Contrôle Kia" "brand_app_name localized in French on kia_blue"
assert_eq "$(brand_tools_name)" "Kia Tools" "brand_tools_name Kia Tools on kia_blue"
assert_eq "$(brand_connect_name)" "Kia Connect" "brand_connect_name Kia Connect on kia_blue"
save_setting BRAND kia_blue
assert_eq "$(brand_app_name)" "Contrôle Kia" "manual kia_blue keeps Contrôle Kia in French"
assert_eq "$(brand_connect_name)" "Kia Connect" "manual kia_blue keeps Kia Connect"
save_setting BRAND auto


# 7. Elantra: from the CN7 firmware prefix, or from the Bluetooth name on unified 5W.XXX firmware
model() { IONIQ_VERSION_FILE="$1" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$2" detect_model; }
printf 'CN7_PE.EUR.S5W_L.001.001.260820\n' > "$TMP/ver_cn7.txt"
printf '{"VBT":{"GAP":{"Default Device Name":"Elantra"}}}\n' > "$TMP/vbt_elantra.json"
printf '{"VBT":{"GAP":{"Default Device Name":"i30","Device Name":"my elantra"}}}\n' > "$TMP/vbt_i30.json"
assert_eq "$(model "$TMP/ver_cn7.txt" "$TMP/none")" "elantra" "CN7 firmware prefix"
assert_eq "$(model "$TMP/ver_5w.txt" "$TMP/vbt_elantra.json")" "elantra" "Elantra by Bluetooth name"
printf 'Device Name = x\nDefault Device Name = Elantra\n' > "$TMP/vbt_kv.conf"
assert_eq "$(model "$TMP/ver_5w.txt" "$TMP/vbt_kv.conf")" "elantra" "key = value file"
assert_eq "$(model "$TMP/ver_5w.txt" "$TMP/vbt_i30.json")" "" "i30 is not an Elantra"
assert_eq "$(model "$TMP/ver_5w.txt" "$TMP/vbt_soul.json")" "" "placeholder name"
IONIQ_VERSION_FILE="$TMP/ver_5w.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/vbt_elantra.json" \
    IONIQ_HOMESCREEN_CMDLINE="/app/bin/AppHomeScreen -by:0 -gui:1" IONIQ_MAPS_FILE="$TMP/maps_fr.txt" run_detect_and_sync
assert_eq "$(get_model)" "elantra" "Elantra model kept for silhouette icon"
assert_eq "$(brand_app_name)" "Contrôle Hyundai" "brand app name in an Elantra (fr)"
assert_eq "$(IONIQ_HOMESCREEN_CMDLINE="AppHomeScreen -gui:1" model "$TMP/ver_5w.txt" "$TMP/vbt_soul.json")" "elantra" "Elantra kept while the name is the placeholder"
assert_eq "$(IONIQ_HOMESCREEN_CMDLINE="AppHomeScreen -gui:1" model "$TMP/ver_5w.txt" "$TMP/none")" "elantra" "Elantra kept while the name is missing"
detect_i30() { IONIQ_VERSION_FILE="$TMP/ver_5w.txt" IONIQ_VBT_CONF="$TMP/none" IONIQ_VBT_JSON="$TMP/vbt_i30.json" \
    IONIQ_HOMESCREEN_CMDLINE="$1" IONIQ_MAPS_FILE="$TMP/maps_fr.txt" run_detect_and_sync; }
detect_i30 "/app/bin/AppHomeScreen -by:0 -gui:1 -sc:1"
assert_eq "$(brand_app_name)" "Contrôle Hyundai" "another Hyundai with the blue theme (fr)"
detect_i30 "AppHomeScreen"
assert_eq "$(brand_app_name)" "Contrôle Hyundai" "name kept while Home is not running (fr)"
detect_i30 "/app/bin/AppHomeScreen -by:0 -gui:3 -sc:1"
assert_eq "$(brand_app_name)" "Contrôle IONIQ" "eco3.0 keeps the IONIQ prefix (fr)"
save_setting BRAND kia
assert_eq "$(brand_app_name)" "Contrôle Kia" "brand chosen by hand wins (fr)"

# 8. Localized brand_app_name across all 11 languages (#178)
save_setting BRAND hyundai
save_setting LANG_MODE en; save_setting LANG en
assert_eq "$(brand_app_name)" "IONIQ Control" "brand_app_name en"
save_setting LANG_MODE da; save_setting LANG da
assert_eq "$(brand_app_name)" "IONIQ Kontrol" "brand_app_name da"
save_setting LANG_MODE de; save_setting LANG de
assert_eq "$(brand_app_name)" "IONIQ Steuerung" "brand_app_name de"
save_setting LANG_MODE es; save_setting LANG es
assert_eq "$(brand_app_name)" "Control IONIQ" "brand_app_name es"
save_setting LANG_MODE it; save_setting LANG it
assert_eq "$(brand_app_name)" "Controllo IONIQ" "brand_app_name it"
save_setting LANG_MODE pl; save_setting LANG pl
assert_eq "$(brand_app_name)" "Sterowanie IONIQ" "brand_app_name pl"
save_setting LANG_MODE sk; save_setting LANG sk
assert_eq "$(brand_app_name)" "Ovládanie IONIQ" "brand_app_name sk"
save_setting LANG_MODE sv; save_setting LANG sv
assert_eq "$(brand_app_name)" "IONIQ Kontroll" "brand_app_name sv"
save_setting LANG_MODE tr; save_setting LANG tr
assert_eq "$(brand_app_name)" "IONIQ Kontrol" "brand_app_name tr"
save_setting LANG_MODE zh; save_setting LANG zh
assert_eq "$(brand_app_name)" "IONIQ 控制" "brand_app_name zh"
save_setting BRAND genesis
save_setting LANG_MODE de; save_setting LANG de
assert_eq "$(brand_app_name)" "Genesis Steuerung" "brand_app_name genesis de"
save_setting BRAND kia
save_setting LANG_MODE da; save_setting LANG da
assert_eq "$(brand_app_name)" "Kia Kontrol" "brand_app_name kia da"

echo "brand-lang.sh: ALL PASS"
