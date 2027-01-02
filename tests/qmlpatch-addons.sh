#!/bin/sh
# tests/qmlpatch-addons.sh - Regression test for QML patcher C/Python byte-for-byte parity
# both without add-ons and with add-ons (catching add_addons_menu() anchor mismatches),
# and verifying brand-based tile naming + Elantra silhouette icon selection.
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

# Build a minimal stock AppHomeScreen fixture containing every anchor used by patch_menu_page/patch_home_main
mkdir -p "$TMP/stock/component" "$TMP/stock/HomeScreen" "$TMP/empty_addons" "$TMP/addons/sample"

cat > "$TMP/stock/component/QMenuPageNoDrag.qml" <<'EOF'
import QtQuick 2.0

Item {
    id: root
    property var pageModel
    property string imageP: ""
    signal itemClicked(int _itemID, bool _isLong)

    Component {
        id: itemContent
        property bool atPressState: true
    }
}
EOF

cat > "$TMP/stock/HomeScreen/QHMI_HomeScreenMain_Advanced.qml" <<'EOF'
import QtQuick 2.0

QRootScreen {
    id: mainScreen
    property int totalPagesNormalMode: 2
    function updateDisplayList(index) {
        // Checking condition to prevent reload list.
        return index
    }
    Connections {
        target: homeModel
        onMenuListUpdated: {
        }
        onRequestUpdatePageIndexChanged: {
        }
    }
    Loader {
        sourceComponent: Component {
            Item {
                property int allMenuIndex: 0
                Item {
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
                Item {
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
                Item {
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
            }
        }
    }
}
EOF

cat > "$TMP/addons/sample/addon.conf" <<'EOF'
NAME=Sample App
PAGE=Main.qml
ICON=icon.png
EOF
printf 'import QtQuick 2.0\nItem {}\n' > "$TMP/addons/sample/Main.qml"
printf 'PNG' > "$TMP/addons/sample/icon.png"

# Resolve host C compiler to test backend/ioniq-qmlpatch.c directly on macOS and Linux CI
CC_BIN=""
for _c in cc gcc clang; do
    if command -v "$_c" >/dev/null 2>&1; then
        CC_BIN="$_c"
        break
    fi
done
if [ -z "$CC_BIN" ] && command -v zig >/dev/null 2>&1; then
    CC_BIN="zig cc"
fi
[ -n "$CC_BIN" ] || fail "no host C compiler found to build ioniq-qmlpatch"

# shellcheck disable=SC2086
$CC_BIN -O2 -Wall -Wextra "$REPO/backend/ioniq-qmlpatch.c" -o "$TMP/ioniq-qmlpatch"

UI_BASE="file:///rw_data/ioniqapp/ui"

# Mode A: Without add-ons (Python + C must succeed and match byte-for-byte)
python3 "$REPO/patch/patch_qml.py" "$TMP/stock" "$TMP/out_py_plain" "" "" "" "$TMP/empty_addons" >/dev/null
"$TMP/ioniq-qmlpatch" "$TMP/stock" "$TMP/out_c_plain" "" "" "" "$TMP/empty_addons" >/dev/null

for f in QMenuPageNoDrag.qml QHMI_HomeScreenMain_Advanced.qml qml_stock.sha256; do
    cmp -s "$TMP/out_py_plain/$f" "$TMP/out_c_plain/$f" || {
        diff -u "$TMP/out_py_plain/$f" "$TMP/out_c_plain/$f" >&2 || true
        fail "plain mode C/Python mismatch in $f"
    }
done

# Brand naming & Elantra silhouette icon checks
grep -q 'skin = "new2_elantra"' "$TMP/out_c_plain/QMenuPageNoDrag.qml" || fail "missing Elantra silhouette icon rule"
grep -q 'var pfx = (ioniqGenesis || ioniqBrand === "genesis") ? "Genesis" : (ioniqBrand === "kia" || ioniqBrand === "kia_blue") ? "Kia" : ioniqNew2 ? "Hyundai" : "IONIQ"' "$TMP/out_c_plain/QMenuPageNoDrag.qml" || fail "missing brand prefix logic in ioniqTileName"
grep -q 'ioniqBrand === "kia_blue" ? "kia_night"' "$TMP/out_c_plain/QMenuPageNoDrag.qml" || fail "missing kia_blue icon rule"
grep -q '(tpls\[ioniqLang\] || "%1 Control")\.replace("%1", pfx)' "$TMP/out_c_plain/QMenuPageNoDrag.qml" || fail "missing localized ioniqTileName template logic"
if grep -q 'Elantra Control' "$TMP/out_c_plain/QMenuPageNoDrag.qml"; then
    fail "unexpected Elantra Control rename in QMenuPageNoDrag.qml"
fi
if grep -q 'ioniqAddons' "$TMP/out_c_plain/QMenuPageNoDrag.qml"; then
    fail "add-on code injected when no add-ons are present"
fi
# Issue #54: leaving HomeScreen (AppHomeModel.isAtOtherApp) must close overlays cleanly
grep -q 'if (AppHomeModel.isAtOtherApp)' "$TMP/out_c_plain/QHMI_HomeScreenMain_Advanced.qml" || fail "missing isAtOtherApp close guard in HomeScreen"

# A tap on a stock icon starts the check for the waiting notice, gated to Android Auto (8) & CarPlay/Projection (9)
[ "$(grep -c 'ioniqWait.tapped(_itemID)' "$TMP/out_c_plain/QHMI_HomeScreenMain_Advanced.qml")" -eq 3 ] || fail "expected 3 tap hooks for the waiting notice"
grep -q 'id: ioniqWait$' "$TMP/out_c_plain/QHMI_HomeScreenMain_Advanced.qml" || fail "missing waiting notice in HomeScreen"
grep -q 'IoniqOpening.qml' "$TMP/out_c_plain/QHMI_HomeScreenMain_Advanced.qml" || fail "the connecting page is not loaded"
grep -q 'if (id !== 8 && id !== 9) return' "$REPO/ui/IoniqOpening.qml" || fail "missing itemID 8/9 projection gate in tapped()"

# Mode B: With add-on present (Python + C must succeed and match byte-for-byte)
python3 "$REPO/patch/patch_qml.py" "$TMP/stock" "$TMP/out_py_addon" "" "" "$UI_BASE" "$TMP/addons" >/dev/null
"$TMP/ioniq-qmlpatch" "$TMP/stock" "$TMP/out_c_addon" "" "" "$UI_BASE" "$TMP/addons" >/dev/null

for f in QMenuPageNoDrag.qml QHMI_HomeScreenMain_Advanced.qml qml_stock.sha256; do
    cmp -s "$TMP/out_py_addon/$f" "$TMP/out_c_addon/$f" || {
        diff -u "$TMP/out_py_addon/$f" "$TMP/out_c_addon/$f" >&2 || true
        fail "add-on mode C/Python mismatch in $f"
    }
done

grep -q 'source: itemContent.addon ? itemContent.addon.icon : "file:///rw_data/ioniqapp/ui/" + root.ioniqIconFile(itemContent.isTermTile)' "$TMP/out_c_addon/QMenuPageNoDrag.qml" || fail "missing add-on tile icon expression"
grep -q 'text: itemContent.addon ? itemContent.addon.name : root.ioniqTileName(itemContent.isTermTile)' "$TMP/out_c_addon/QMenuPageNoDrag.qml" || fail "missing add-on tile text expression"
grep -q 'root.itemClicked(itemContent.addon ? 99010 + itemContent.addonIndex : itemContent.isTermTile ? 99002 : 99001, false)' "$TMP/out_c_addon/QMenuPageNoDrag.qml" || fail "missing add-on tile click handler"
grep -q 'id: ioniqAddonLoader' "$TMP/out_c_addon/QHMI_HomeScreenMain_Advanced.qml" || fail "missing ioniqAddonLoader in HomeScreen"
# Issue #54 + add-ons: all 7 terminal-close sites (including isAtOtherApp) must also reset ioniqAddonOpen
ADDON_CLOSE_CNT=$(grep -c 'ioniqTerminalOpen = false; ioniqAddonOpen = -1' "$TMP/out_c_addon/QHMI_HomeScreenMain_Advanced.qml")
[ "$ADDON_CLOSE_CNT" -eq 7 ] || fail "expected 7 add-on close sites, got $ADDON_CLOSE_CNT"

# Star toggle (#57): the poll goes on while Control is open, and a second press closes it
grep -q 'ioniqControlOpen = !(ioniqStarToggle && ioniqControlOpen)' "$TMP/out_c_plain/QHMI_HomeScreenMain_Advanced.qml" || fail "missing Star toggle"
grep -q 'running: ioniqStarArmed && (ioniqStarToggle || !ioniqControlOpen) && ' "$TMP/out_c_plain/QHMI_HomeScreenMain_Advanced.qml" || fail "Star poll stops while Control is open"

# Mode C: Statusbar C/Python byte-for-byte parity + standalone bridgeInstalled backoff
mkdir -p "$TMP/sbar"
cat > "$TMP/sbar/main.qml" <<'EOF'
import QtQuick 2.0
Item {
    id: root
    property color stock: SttBar_ConstantModel.TextColorEco3DayNormal
    Text {
        id:                     date
        x: 1200; text: "27 Dec"
    }
    Item { id: voiceBTN; visible: false; width: 80; height: 72
        anchors.left: parent.left
        anchors.leftMargin:         ST_DEVICE_WIDTH !== 1920 ? 788 : 1116
    }
    Item { id: rightList; x: 1600; width: 300; height: 72 }
}
EOF
python3 "$REPO/patch/patch_qml.py" "$TMP/stock" "$TMP/out_py_bar" "" "$TMP/sbar" "$UI_BASE" "$TMP/empty_addons" >/dev/null
"$TMP/ioniq-qmlpatch" "$TMP/stock" "$TMP/out_c_bar" "" "$TMP/sbar" "$UI_BASE" "$TMP/empty_addons" >/dev/null
for f in Statusbar_main.qml Statusbar_main_noev.qml; do
    cmp -s "$TMP/out_py_bar/$f" "$TMP/out_c_bar/$f" || {
        diff -u "$TMP/out_py_bar/$f" "$TMP/out_c_bar/$f" >&2 || true
        fail "statusbar C/Python mismatch in $f"
    }
    grep -q 'property bool bridgeInstalled: true' "$TMP/out_c_bar/$f" || fail "missing bridgeInstalled backoff in $f"
    grep -q 'property bool iqBarSafeHost:' "$TMP/out_c_bar/$f" || fail "missing AppNavi iqBarSafeHost guard in $f"
    grep -q 'visible: iqBarSafeHost && ST_DEVICE_WIDTH === 1920' "$TMP/out_c_bar/$f" || fail "missing iqBarSafeHost visible gate in $f"
    grep -q 'running: iqBarSafeHost && iqBarCarplay.visible && bridgeInstalled' "$TMP/out_c_bar/$f" || fail "missing iqBarSafeHost timer gate in $f"
    grep -q 'if (!iqBarSafeHost) return' "$TMP/out_c_bar/$f" || fail "missing iqBarSafeHost onTriggered guard in $f"
done
grep -q '^QMLPATCH_VER=16$' "$TMP/out_c_bar/qml_stock.sha256" || fail "expected QMLPATCH_VER=16 in qml_stock.sha256"
grep -q 'd\.brand === "kia_blue"' "$TMP/out_c_bar/QHMI_HomeScreenMain_Advanced.qml" || fail "expected kia_blue in ioniqCheckStarKey()"
grep -q 'ioniqHomeLang = d\.lang' "$TMP/out_c_bar/QHMI_HomeScreenMain_Advanced.qml" || fail "expected ioniqHomeLang update in ioniqCheckStarKey()"
grep -q 'ioniqLang: ioniqHomeLang' "$TMP/out_c_bar/QHMI_HomeScreenMain_Advanced.qml" || fail "expected ioniqLang binding to QMenuPageNoDrag"
grep -q 'property string ioniqLang: "en"' "$TMP/out_c_bar/QMenuPageNoDrag.qml" || fail "expected ioniqLang property in QMenuPageNoDrag.qml"
grep -q 'Controllo %1' "$TMP/out_c_bar/QMenuPageNoDrag.qml" || fail "expected localized control templates in QMenuPageNoDrag.qml"
grep -q 'indstillinger' "$TMP/out_c_bar/QHMI_HomeScreenMain_Advanced.qml" || fail "expected Danish indstillinger in ioniqDetectCarLang()"
grep -q 'ioniqStarArmed = true' "$TMP/out_c_bar/QHMI_HomeScreenMain_Advanced.qml" || fail "expected ioniqStarArmed re-arm on returning to Home"

# AppOSDManager mainOSD.qml (#175) & QButtonBatteryHomeItemEco3.qml (EV6 Home) C/Python parity
mkdir -p "$TMP/osd" "$TMP/out_py_ext" "$TMP/out_c_ext"
cat > "$TMP/stock/component/QButtonBatteryHomeItemEco3.qml" <<'EOF'
import QtQuick 2.0
Item {
    id: root
    property bool checkDayGui: AppHomeModel.dayLightSuffix === "#GUI_DAY"
     Q_ThemeImage {
        id: img_battery_bg_nor_war
        themeSource: isNor ? defineModel.home_ic_battery_bg_nor.replace("@", getImgType()) : defineModel.home_ic_battery_bg_war.replace("@", getImgType())
        height: sourceSize.height
        width: sourceSize.width
    }
     Q_ThemeImage {
        id: img_battery_cover
        themeSource: defineModel.home_ic_battery_cover.replace("@", getImgType())
        height: sourceSize.height
        width: sourceSize.width
    }
}
EOF
cat > "$TMP/osd/mainOSD.qml" <<'EOF'
import QtQuick 2.0
Image {
    id : main
    x: 0; y: 0; width: DEVICE_WIDTH; height: ConstantModel.STATUSBAR_HEIGHT
    Connections {
        target: AppOSDEngine
        onOsdData: {
            console.log("data");
            osdLoader.source = ""
        }
        onOsdUpdate: {
            if(updateId !== AppOSDEngine.getId() || specification !== AppOSDEngine.getSpec())
                return

            osdLoader.source = ""
        }
        onOsdBaseData: {
            osdBaseLoader.source = ""

            osdLoader.source = ""
        }
    }
}
EOF
python3 "$REPO/patch/patch_qml.py" "$TMP/stock" "$TMP/out_py_ext" "" "" "$UI_BASE" "$TMP/empty_addons" "$TMP/osd" >/dev/null
"$TMP/ioniq-qmlpatch" "$TMP/stock" "$TMP/out_c_ext" "" "" "$UI_BASE" "$TMP/empty_addons" "$TMP/osd" >/dev/null
for f in QButtonBatteryHomeItemEco3.qml mainOSD.qml qml_stock.sha256; do
    cmp -s "$TMP/out_py_ext/$f" "$TMP/out_c_ext/$f" || {
        diff -u "$TMP/out_py_ext/$f" "$TMP/out_c_ext/$f" >&2 || true
        fail "OSD/EVBat C/Python mismatch in $f"
    }
done
grep -q 'STOCK_EVBAT_SHA=' "$TMP/out_c_ext/qml_stock.sha256" || fail "missing STOCK_EVBAT_SHA"
grep -q 'ioniqMuteBattOsd' "$TMP/out_c_ext/mainOSD.qml" || fail "missing ioniqMuteBattOsd in mainOSD.qml"
grep -q 'STR_HOME_BATTERY_DISCHARG_WARNING' "$TMP/out_c_ext/mainOSD.qml" || fail "missing STR_HOME_BATTERY_DISCHARG_WARNING guard in mainOSD.qml"
grep -q 'disChargeOSDStop()' "$TMP/out_c_ext/mainOSD.qml" || fail "missing disChargeOSDStop() in mainOSD.qml"
grep -q 'priorityOsdTimeOut()' "$TMP/out_c_ext/mainOSD.qml" || fail "missing priorityOsdTimeOut() in mainOSD.qml"
grep -q 'STOCK_OSD_SHA=' "$TMP/out_c_ext/qml_stock.sha256" || fail "missing STOCK_OSD_SHA"
grep -q 'AppOSDEngine.getId() === 61 && AppOSDEngine.getInfo() === 24 && AppOSDEngine.getEvent() === 50' "$TMP/out_c_ext/mainOSD.qml" || fail "missing IMS OSD guard"
grep -q 'ev6_home_nor.png' "$TMP/out_c_ext/QButtonBatteryHomeItemEco3.qml" || fail "missing EV6 bg image"
grep -q 'ev6_home_cover.png' "$TMP/out_c_ext/QButtonBatteryHomeItemEco3.qml" || fail "missing EV6 cover image"

# Confirm_Profile fastconfirm v12 parity (C vs Python) & Home 3rd-paint gate (#129)
mkdir -p "$TMP/stby" "$TMP/out_py_stby" "$TMP/out_c_stby"
cat > "$TMP/stby/Screen_AppStandbyClock_Confirm_Profile.qml" <<'EOF'
import QtQuick 2.0
Item {
    id: root
    visible: true
    Item { id: idStandbyBackground; width: 1920; height: 720 }
    Text { id: txtDriveSafely; color: "#ffffff" }
}
EOF
cat > "$TMP/stby/Screen_AppStandbyClock_Confirm.qml" <<'EOF'
import QtQuick 2.0
Item {
    id: root
    property bool isWideScreen: AppStandbyClockModel.wideScreen
    Item {
        id: bg
    }
    Item {
        id: group1
    }
    Item {
        id:     group2
    }
}
EOF
python3 "$REPO/patch/patch_qml.py" "$TMP/stock" "$TMP/out_py_stby" "$TMP/stby" "" "$UI_BASE" "$TMP/empty_addons" >/dev/null
"$TMP/ioniq-qmlpatch" "$TMP/stock" "$TMP/out_c_stby" "$TMP/stby" "" "$UI_BASE" "$TMP/empty_addons" >/dev/null
cmp -s "$TMP/out_py_stby/Screen_AppStandbyClock_Confirm_Profile.qml" "$TMP/out_c_stby/Screen_AppStandbyClock_Confirm_Profile.qml" || {
    diff -u "$TMP/out_py_stby/Screen_AppStandbyClock_Confirm_Profile.qml" "$TMP/out_c_stby/Screen_AppStandbyClock_Confirm_Profile.qml" >&2 || true
    fail "Confirm_Profile C/Python mismatch"
}
grep -q 'MOD ioniqFastConfirmV12' "$TMP/out_c_stby/Screen_AppStandbyClock_Confirm_Profile.qml" || fail "missing fastconfirm v12 marker"
grep -q 'property bool homeReady: up.indexOf(" home3 ") >= 0' "$TMP/out_c_stby/Screen_AppStandbyClock_Confirm_Profile.qml" || fail "missing home3 readiness binding"
grep -q 'fastconfirm waiting for Home 3rd paint' "$TMP/out_c_stby/Screen_AppStandbyClock_Confirm_Profile.qml" || fail "missing Home 3rd-paint wait log"

# Bottom pill sanity (non-blocking, no full-screen black cover)
grep -q 'objectName: "openingPill"' "$REPO/ui/IoniqOpening.qml" || fail "missing openingPill in IoniqOpening.qml"
if grep -q 'color: "#000000"' "$REPO/ui/IoniqOpening.qml"; then
    fail "unexpected full-screen black background in IoniqOpening.qml"
fi

echo "qmlpatch-addons.sh: ALL PASS"
