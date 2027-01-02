#!/usr/bin/env python3
"""Anchor-verified patcher for Gen5W_L QML files:
  AppHomeScreen (qml_eco3.0):
    - component/QMenuPageNoDrag.qml
    - HomeScreen/QHMI_HomeScreenMain_Advanced.qml
  AppStandbyClock (qml_eco3.0, optional when standby_qml_dir is provided):
    - Screen_AppStandbyClock_Confirm_Profile.qml
    - Screen_AppStandbyClock_Confirm.qml

Never modifies firmware files in-place; writes patched copies to <out_dir>.
Fails closed if any anchor does not match the exact expected occurrence count.
"""
import hashlib
import os
import re
import sys


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def replace_exact(src, old, new, expected_count, label):
    cnt = src.count(old)
    if cnt != expected_count:
        raise RuntimeError(
            f"Anchor mismatch for {label}: expected {expected_count} occurrence(s), found {cnt}"
        )
    return src.replace(old, new)


MAX_ADDONS = 4


def load_addons(addons_dir):
    """Extra Home tiles from <addons_dir>/<id>/addon.conf (docs/ADDONS.md); returns the QML list and its length.
    A folder that is not right is skipped with a warning."""
    entries = []
    for name in sorted(os.listdir(addons_dir)) if os.path.isdir(addons_dir) else []:
        folder = os.path.join(addons_dir, name)
        path = os.path.join(folder, "addon.conf")
        plain = re.compile(r"(?!\.)[A-Za-z0-9._-]+")
        if not plain.fullmatch(name) or len(name) > 63 or not os.path.isfile(path):
            continue
        conf = {}
        with open(path, "r", encoding="utf-8", newline="") as f:
            for line in re.split(r"\r?\n", f.read()):
                key, eq, value = line.partition("=")
                if eq:
                    conf.setdefault(key, value)
        label, page, icon = (conf.get(k, "") for k in ("NAME", "PAGE", "ICON"))
        ok = (
            all(0 < len(v.encode("utf-8")) < 49 for v in (label, page, icon))
            and not re.search(r'[\x00-\x1f\x7f"\\<>&]', label)
            and all(plain.fullmatch(v) and os.path.isfile(os.path.join(folder, v)) for v in (page, icon))
        )
        if not ok or len(entries) == MAX_ADDONS:
            print(f"WARN: add-on {name} skipped", file=sys.stderr)
            continue
        entries.append(f'{{ name: "{label}", icon: "file://{folder}/{icon}", page: "file://{folder}/{page}" }}')
        print("  add-on:", name)
    return "[" + ", ".join(entries) + "]", len(entries)


def add_addons_menu(src, addons, ui_base="file:///rw_data/ioniqapp/ui"):
    """Works on the output of patch_menu_page()."""
    src = replace_exact(
        src,
        "    property int ioniqTermSlot: -1\n",
        """    property int ioniqTermSlot: -1
    property var ioniqAddons: %s
    property var ioniqFree: []
    function ioniqSetFree(i, free) {
        var l = ioniqFree.filter(function(n) { return n !== i; });
        if (free) l.push(i);
        ioniqFree = l.sort(function(a, b) { return a - b; });
    }
    function ioniqAddonAt(i) {
        var k = ioniqFree.filter(function(n) { return n !== ioniqControlSlot && n !== ioniqTermSlot; }).indexOf(i);
        return k < ioniqAddons.length ? k : -1;
    }
""" % addons,
        1, "add-ons: menu properties",
    )
    src = replace_exact(
        src,
        "        Component.onCompleted: {\n            if (root.enableIoniqControlTile && ",
        """        property bool isFree: root.enableIoniqControlTile && !(model.visible === true)
        property int addonIndex: isFree ? root.ioniqAddonAt(index) : -1
        property var addon: addonIndex >= 0 ? root.ioniqAddons[addonIndex] : null
        onIsFreeChanged: root.ioniqSetFree(index, isFree)
        Component.onCompleted: {
            root.ioniqSetFree(index, isFree)
            if (root.enableIoniqControlTile && """,
        1, "add-ons: menu delegate",
    )
    src = replace_exact(
        src, "itemContent.isCustomTile || itemContent.isTermTile\n",
        "itemContent.isCustomTile || itemContent.isTermTile || itemContent.addon !== null\n", 2, "add-ons: tile visible",
    )
    src = replace_exact(
        src, f'source: "{ui_base}/" + root.ioniqIconFile(itemContent.isTermTile)\n',
        f'source: itemContent.addon ? itemContent.addon.icon : "{ui_base}/" + root.ioniqIconFile(itemContent.isTermTile)\n', 1, "add-ons: tile icon",
    )
    src = replace_exact(
        src, "text: root.ioniqTileName(itemContent.isTermTile)\n",
        "text: itemContent.addon ? itemContent.addon.name : root.ioniqTileName(itemContent.isTermTile)\n", 1, "add-ons: tile text",
    )
    return replace_exact(
        src, "root.itemClicked(itemContent.isTermTile ? ",
        "root.itemClicked(itemContent.addon ? 99010 + itemContent.addonIndex : itemContent.isTermTile ? ", 1, "add-ons: tile click",
    )


def add_addons_home(src, addons, count):
    """Works on the output of patch_home_main()."""
    src = replace_exact(
        src,
        "    property bool ioniqTerminalOpen: false\n",
        "    property bool ioniqTerminalOpen: false\n"
        "    property int ioniqAddonOpen: -1\n"
        "    property var ioniqAddons: %s\n" % addons,
        1, "add-ons: home properties",
    )
    src = replace_exact(src, "  ioniqTerminalOpen = false\n", "  ioniqTerminalOpen = false; ioniqAddonOpen = -1\n", 7, "add-ons: close")
    src = replace_exact(src, "  ioniqTerminalOpen = true\n", "  ioniqTerminalOpen = true; ioniqAddonOpen = -1\n", 3, "add-ons: terminal")
    src = replace_exact(
        src,
        "                        } else if (_itemID === 99002) {\n",
        """                        } else if (_itemID >= 99010 && _itemID < 99010 + ioniqAddons.length) {
                            ioniqControlOpen = false
                            ioniqTerminalOpen = false
                            ioniqAddonOpen = _itemID - 99010
                        } else if (_itemID === 99002) {
""",
        3, "add-ons: open",
    )
    src = replace_exact(
        src, "ioniqCountEmptySlots(index - 1) < 2 && ioniqCountEmptySlots(index) >= 2",
        "ioniqCountEmptySlots(index - 1) < %d && ioniqCountEmptySlots(index) >= %d" % (2 + count, 2 + count),
        1, "add-ons: room for the tiles",
    )
    src = replace_exact(src, "!ioniqTerminalOpen && ", "!ioniqTerminalOpen && ioniqAddonOpen < 0 && ", 1, "add-ons: star key timer")
    return replace_exact(
        src,
        "    Loader {\n        id: ioniqTerminalLoader\n",
        """    Loader {
        id: ioniqAddonLoader
        anchors.fill: parent
        z: 9999
        active: ioniqAddonOpen >= 0
        visible: ioniqAddonOpen >= 0
        source: ioniqAddonOpen >= 0 ? ioniqAddons[ioniqAddonOpen].page : ""
    }

    Connections {
        target: ioniqAddonLoader.item
        ignoreUnknownSignals: true
        onCloseRequested: ioniqAddonOpen = -1
    }

    Loader {
        id: ioniqTerminalLoader
""",
        1, "add-ons: loader",
    )


def patch_menu_page(src, ui_base="file:///rw_data/ioniqapp/ui"):
    src = replace_exact(
        src,
        "    property var pageModel\n",
        (
            "    property var pageModel\n"
            "    property bool enableIoniqControlTile: false\n"
            "    property string ioniqBrand: \"hyundai\"\n"
            "    // Icons and name of the two tiles. Hyundai's blue 3D theme (new2.0, started with -gui:1) has its own set.\n"
            "    property string ioniqModel: \"\"\n"
            "    property string ioniqLang: \"en\"\n"
            "    property bool ioniqGenesis: Qt.application.arguments.indexOf(\"-gui:2\") >= 0\n"
            "    property bool ioniqNew2: Qt.application.arguments.indexOf(\"-gui:1\") >= 0\n"
            "    function ioniqIconFile(isTerm) {\n"
            "        var skin = ioniqBrand === \"genesis\" ? \"genesis\" : ioniqBrand === \"kia_blue\" ? \"kia_night\" : ioniqBrand === \"kia\" ? \"kia\" : ioniqNew2 ? \"new2\" : \"hyundai\"\n"
            "        if (ioniqGenesis) skin = \"genesis\"\n"
            "        if (skin === \"new2\" && !isTerm && ioniqModel === \"elantra\") skin = \"new2_elantra\"\n"
            "        return \"icon_ioniq_\" + (isTerm ? \"terminal_\" : \"control_\") + skin + \".png\"\n"
            "    }\n"
            "    function ioniqTileName(isTerm) {\n"
            "        if (isTerm) return \"Terminal\"\n"
            "        var pfx = (ioniqGenesis || ioniqBrand === \"genesis\") ? \"Genesis\" : (ioniqBrand === \"kia\" || ioniqBrand === \"kia_blue\") ? \"Kia\" : ioniqNew2 ? \"Hyundai\" : \"IONIQ\"\n"
            "        var tpls = { da: \"%1 Kontrol\", de: \"%1 Steuerung\", es: \"Control %1\", fr: \"Contrôle %1\", it: \"Controllo %1\", pl: \"Sterowanie %1\", sk: \"Ovládanie %1\", sv: \"%1 Kontroll\", tr: \"%1 Kontrol\", zh: \"%1 控制\" }\n"
            "        return (tpls[ioniqLang] || \"%1 Control\").replace(\"%1\", pfx)\n"
            "    }\n"
            "    property int ioniqControlSlot: -1\n"
            "    property int ioniqTermSlot: -1\n"
            "    function recomputeIoniqSlots() {\n"
            "        ioniqControlSlot = -1;\n"
            "        ioniqTermSlot = -1;\n"
            "        if (!enableIoniqControlTile || !pageModel) return;\n"
            "        var cnt = 0;\n"
            "        if (typeof pageModel.count === \"number\") cnt = pageModel.count;\n"
            "        else if (typeof pageModel.length === \"number\") cnt = pageModel.length;\n"
            "        for (var i = 0; i < cnt; i++) {\n"
            "            var it = (typeof pageModel.get === \"function\") ? pageModel.get(i) : pageModel[i];\n"
            "            var vis = (it && it.visible === true);\n"
            "            if (!vis) {\n"
            "                if (ioniqControlSlot === -1) ioniqControlSlot = i;\n"
            "                else if (ioniqTermSlot === -1) { ioniqTermSlot = i; break; }\n"
            "            }\n"
            "        }\n"
            "    }\n"
            "    onPageModelChanged: recomputeIoniqSlots()\n"
            "    onEnableIoniqControlTileChanged: recomputeIoniqSlots()\n"
        ),
        1,
        "QMenuPageNoDrag.pageModel",
    )

    custom_tile_qml = f"""        property bool isCustomTile: root.enableIoniqControlTile && !(model.visible === true) && (root.ioniqControlSlot === index)
        property bool isTermTile: root.enableIoniqControlTile && !(model.visible === true) && (root.ioniqTermSlot === index)
        Component.onCompleted: {{
            if (root.enableIoniqControlTile && !(model.visible === true)) {{
                if (root.ioniqControlSlot === -1 || index < root.ioniqControlSlot) {{
                    if (root.ioniqControlSlot !== -1 && (root.ioniqTermSlot === -1 || root.ioniqControlSlot < root.ioniqTermSlot)) {{
                        root.ioniqTermSlot = root.ioniqControlSlot;
                    }}
                    root.ioniqControlSlot = index;
                }} else if (index !== root.ioniqControlSlot && (root.ioniqTermSlot === -1 || index < root.ioniqTermSlot)) {{
                    root.ioniqTermSlot = index;
                }}
            }}
        }}

        Item {{
            id: ioniqControlTile
            anchors.fill: parent
            visible: itemContent.isCustomTile || itemContent.isTermTile
            z: 20

            Q_ThemeImage {{
                anchors.centerIn: parent
                visible: typeof defineModel !== "undefined" && !!defineModel.home_bg_icon_n
                themeSource: (typeof defineModel !== "undefined" && defineModel.home_bg_icon_n) ? defineModel.home_bg_icon_n : ""
            }}

            Q_ThemeImage {{
                anchors.fill: parent
                themeSource: root.imageP
                fillMode: Image.TileHorizontally
                visible: customTileMa.pressed && customTileMa.containsMouse
            }}

            Image {{
                id: customTileIcon
                anchors.top: parent.top
                anchors.topMargin: 51
                anchors.horizontalCenter: parent.horizontalCenter
                width: 99
                height: 99
                smooth: true
                source: "{ui_base}/" + root.ioniqIconFile(itemContent.isTermTile)
            }}

            QText {{
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.verticalCenter: customTileIcon.bottom
                anchors.verticalCenterOffset: 38
                width: parent.width - 10
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                color: HomeThemeHelper.normalTextColor
                font.pixelSize: 39
                lineHeightMode: Text.FixedHeight
                lineHeight: 39
                text: root.ioniqTileName(itemContent.isTermTile)
            }}

            MouseArea {{
                id: customTileMa
                anchors.fill: parent
                enabled: itemContent.isCustomTile || itemContent.isTermTile
                onClicked: {{
                    QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_HOME_SOUND_BEEP_PLAY)
                    root.itemClicked(itemContent.isTermTile ? 99002 : 99001, false)
                }}
            }}
        }}
"""

    src = replace_exact(
        src,
        "        property bool atPressState: true\n",
        "        property bool atPressState: true\n" + custom_tile_qml,
        1,
        "QMenuPageNoDrag.delegate",
    )
    return src


def patch_home_main(src, ui_base="file:///rw_data/ioniqapp/ui"):
    src = replace_exact(
        src,
        "QRootScreen {\n",
        (
            "QRootScreen {\n"
            "    property bool ioniqControlOpen: false\n"
            "    property bool ioniqTerminalOpen: false\n"
            "    property string ioniqHomeBrand: \"hyundai\"\n"
            "    property string ioniqHomeModel: \"\"\n"
            "    property string ioniqHomeLang: \"en\"\n"
            "    function ioniqRefreshModel() {\n"
            "        var xhr = new XMLHttpRequest()\n"
            "        xhr.onreadystatechange = function() {\n"
            "            if (xhr.readyState === XMLHttpRequest.DONE) ioniqHomeModel = (\"\" + xhr.responseText).replace(/\\s+/g, \"\")\n"
            "        }\n"
            "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/model\", true); xhr.send(null) } catch (e) {}\n"
            "    }\n"
            "    function ioniqRefreshLang() {\n"
            "        var xhr = new XMLHttpRequest()\n"
            "        xhr.onreadystatechange = function() {\n"
            "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
            "            var m = (\"\" + xhr.responseText).match(/^LANG=([a-z]{2})\\s*$/m)\n"
            "            var l = m ? m[1] : (ioniqDetectCarLang() || \"en\")\n"
            "            if (/^[a-z]{2}$/.test(l)) ioniqHomeLang = l\n"
            "        }\n"
            "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/settings.conf\", true); xhr.send(null) } catch (e) {}\n"
            "    }\n"
            "    property bool ioniqStarArmed: true\n"
            "    property int ioniqStarLastCount: -1\n"
            "    property bool ioniqStarOld: false\n"
            "    property var ioniqStarXhr: null\n"
            "    property int ioniqStarAge: 0\n"
            "    property bool ioniqStarToggle: false\n"
            "    property double ioniqBgTransitionTs: 0\n"
            "    function ioniqRefreshBrand() {\n"
            "        ioniqRefreshModel()\n"
            "        ioniqRefreshLang()\n"
            "        var xhr = new XMLHttpRequest()\n"
            "        xhr.onreadystatechange = function() {\n"
            "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
            "            var b = (\"\" + xhr.responseText).replace(/\\s+/g, \"\").toLowerCase()\n"
            "            if (b === \"kia\" || b === \"kia_blue\" || b === \"genesis\" || b === \"hyundai\") ioniqHomeBrand = b\n"
            "        }\n"
            "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/brand\", true); xhr.send(null) } catch (e) {}\n"
            "    }\n"
            "    property bool ioniqLangSynced: false\n"
            "    property bool ioniqLangSyncBusy: false\n"
            "    property bool ioniqLangAgain: false\n"
            "    function ioniqDetectCarLang() {\n"
            "        var tSetup = \"\"\n"
            "        if (typeof TranslationsModel !== \"undefined\" && TranslationsModel) {\n"
            "            if (TranslationsModel.STR_HOME_SETUP) tSetup += \" \" + TranslationsModel.STR_HOME_SETUP\n"
            "            if (typeof TranslationsModel.getDefineLocalize === \"function\") {\n"
            "                try { tSetup += \" \" + TranslationsModel.getDefineLocalize(\"STR_HOME_SETUP\") } catch (e) {}\n"
            "            }\n"
            "        }\n"
            "        tSetup = tSetup.toLowerCase()\n"
            "        if (/inställningar/.test(tSetup)) return \"sv\"\n"
            "        if (/indstillinger/.test(tSetup)) return \"da\"\n"
            "        if (/einstellungen/.test(tSetup)) return \"de\"\n"
            "        if (/paramètres/.test(tSetup)) return \"fr\"\n"
            "        if (/impostazioni/.test(tSetup)) return \"it\"\n"
            "        if (/ustawienia/.test(tSetup)) return \"pl\"\n"
            "        if (/nastavenia/.test(tSetup)) return \"sk\"\n"
            "        if (/ayarlar/.test(tSetup)) return \"tr\"\n"
            "        if (/ajustes|configuración/.test(tSetup)) return \"es\"\n"
            "        if (/設定/.test(tSetup)) return \"zh\"\n"
            "        if (/settings/.test(tSetup)) return \"en\"\n"
            "        if (typeof AppHomeModel !== \"undefined\" && typeof AppHomeModel.language === \"string\") {\n"
            "            var hl = AppHomeModel.language.replace(/^\\s+|\\s+$/g, \"\")\n"
            "            if (/^[a-zA-Z]{2}/.test(hl)) return hl.toLowerCase()\n"
            "        }\n"
            "        var loc = (typeof Qt !== \"undefined\" && Qt.locale) ? (\"\" + Qt.locale().name).toLowerCase() : \"\"\n"
            "        var lp = loc.slice(0, 2)\n"
            "        if (/^[a-z]{2}$/.test(lp) && lp !== \"en\" && lp !== \"ko\") return lp\n"
            "        var blob = \"\"\n"
            "        for (var p = 0; p < 2; p++) {\n"
            "            var m = null\n"
            "            try { m = getPageDisplayListModel(p) } catch (e) {}\n"
            "            if (!m) continue\n"
            "            var cnt = (typeof m.count === \"number\") ? m.count : ((typeof m.length === \"number\") ? m.length : 0)\n"
            "            for (var i = 0; i < cnt; i++) {\n"
            "                var it = (typeof m.get === \"function\") ? m.get(i) : m[i]\n"
            "                if (!it) continue\n"
            "                if (it.name) blob += \" \" + (\"\" + it.name).toLowerCase()\n"
            "                if (it.title) blob += \" \" + (\"\" + it.title).toLowerCase()\n"
            "                if (it.text) blob += \" \" + (\"\" + it.text).toLowerCase()\n"
            "                if (it.label) blob += \" \" + (\"\" + it.label).toLowerCase()\n"
            "            }\n"
            "        }\n"
            "        if (/inställningar/.test(blob)) return \"sv\"\n"
            "        if (/indstillinger/.test(blob)) return \"da\"\n"
            "        if (/einstellungen/.test(blob)) return \"de\"\n"
            "        if (/paramètres/.test(blob)) return \"fr\"\n"
            "        if (/impostazioni/.test(blob)) return \"it\"\n"
            "        if (/ustawienia/.test(blob)) return \"pl\"\n"
            "        if (/nastavenia/.test(blob)) return \"sk\"\n"
            "        if (/ayarlar/.test(blob)) return \"tr\"\n"
            "        if (/ajustes|configuración/.test(blob)) return \"es\"\n"
            "        if (/設定/.test(blob)) return \"zh\"\n"
            "        if (/settings/.test(blob)) return \"en\"\n"
            "        if (lp === \"en\") return \"en\"\n"
            "        return \"\"\n"
            "    }\n"
            "    function ioniqSyncCarLangOnce() {\n"
            "        if (ioniqLangSynced || ioniqLangSyncBusy) return\n"
            "        ioniqLangAgain = false\n"
            "        var det = ioniqDetectCarLang()\n"
            "        if (!det.length) return\n"
            "        ioniqLangSyncBusy = true\n"
            "        var xhr = new XMLHttpRequest()\n"
            "        xhr.onreadystatechange = function() {\n"
            "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
            "            ioniqLangSyncBusy = false\n"
            "            if (xhr.status === 200) { ioniqLangSynced = true; ioniqRefreshLang() }\n"
            "            if (ioniqLangAgain) { ioniqLangSynced = false; ioniqSyncCarLangOnce() }    // the car changed its texts meanwhile\n"
            "        }\n"
            "        try {\n"
            "            xhr.open(\"POST\", \"http://127.0.0.1:8787/api/settings/syslang\", true)\n"
            "            xhr.setRequestHeader(\"Content-Type\", \"application/x-www-form-urlencoded\")\n"
            "            xhr.send(\"extra=\" + encodeURIComponent(det))\n"
            "        } catch (e) { ioniqLangSyncBusy = false }\n"
            "    }\n"
            "    onIoniqControlOpenChanged: { if (!ioniqControlOpen) { ioniqRefreshBrand(); ioniqStarArmed = true; if (!ioniqStarToggle) ioniqPageClosed() } }\n"
            "    onIoniqTerminalOpenChanged: { if (!ioniqControlOpen && !ioniqTerminalOpen) ioniqPageClosed() }\n"
            "    // Nobody asks for the key while one of our pages is open. What was pressed there is over when the driver closes it.\n"
            "    function ioniqPageClosed() {\n"
            "        if (!(typeof AppHomeModel !== \"undefined\" && AppHomeModel.isAtOtherApp)) ioniqStarOld = true\n"
            "    }\n"
            "    function ioniqCountEmptySlots(p) {\n"
            "        var m = getPageDisplayListModel(p);\n"
            "        if (!m) return 0;\n"
            "        var cnt = 0;\n"
            "        if (typeof m.count === \"number\") cnt = m.count;\n"
            "        else if (typeof m.length === \"number\") cnt = m.length;\n"
            "        var empty = 0;\n"
            "        for (var i = 0; i < cnt; i++) {\n"
            "            var it = (typeof m.get === \"function\") ? m.get(i) : m[i];\n"
            "            if (!(it && it.visible === true)) empty += 1;\n"
            "        }\n"
            "        return empty;\n"
            "    }\n"
        ),
        1,
        "QHMI_HomeScreenMain_Advanced.QRootScreen",
    )

    src = replace_exact(
        src,
        "                    pageIndex: allMenuIndex\n",
        (
            "                    pageIndex: allMenuIndex\n"
            "                    enableIoniqControlTile: (allMenuIndex === totalPagesNormalMode - 1)\n"
            "                    ioniqBrand: ioniqHomeBrand\n"
            "                    ioniqModel: ioniqHomeModel\n"
            "                    ioniqLang: ioniqHomeLang\n"
        ),
        3,
        "QHMI_HomeScreenMain_Advanced.pageIndex",
    )

    src = replace_exact(
        src,
        "                    onItemClicked: {\n"
        "                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)\n"
        "                    }\n",
        (
            "                    onItemClicked: {\n"
            "                        if (_itemID === 99001) {\n"
            "                            ioniqTerminalOpen = false\n"
            "                            ioniqControlOpen = true\n"
            "                        } else if (_itemID === 99002) {\n"
            "                            ioniqControlOpen = false\n"
            "                            ioniqTerminalOpen = true\n"
            "                        } else {\n"
            "                            QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)\n"
            "                            ioniqWait.tapped(_itemID)\n"
            "                        }\n"
            "                    }\n"
        ),
        3,
        "QHMI_HomeScreenMain_Advanced.onItemClicked",
    )

    src = replace_exact(
        src,
        "        // Checking condition to prevent reload list.\n",
        (
            "        if (index >= 1 && index < 3 && ioniqCountEmptySlots(index - 1) < 2 && ioniqCountEmptySlots(index) >= 2)\n"
            "        {\n"
            "            index = index + 1\n"
            "        }\n"
            "        // Checking condition to prevent reload list.\n"
        ),
        1,
        "QHMI_HomeScreenMain_Advanced.updateDisplayList",
    )

    src = replace_exact(
        src,
        "        onMenuListUpdated: {\n",
        "        onMenuListUpdated: {\n            ioniqBgTransitionTs = Date.now()\n",
        1,
        "QHMI_HomeScreenMain_Advanced.onMenuListUpdated",
    )

    src = replace_exact(
        src,
        "        onRequestUpdatePageIndexChanged: {\n",
        "        onRequestUpdatePageIndexChanged: {\n            if (Date.now() - ioniqBgTransitionTs > 2500 && !(typeof AppHomeModel !== \"undefined\" && AppHomeModel.isAtOtherApp)) {\n                ioniqControlOpen = false\n                ioniqTerminalOpen = false\n            }\n",
        1,
        "QHMI_HomeScreenMain_Advanced.onRequestUpdatePageIndexChanged",
    )

    idx = src.rfind("}")
    if idx == -1:
        raise RuntimeError("No closing brace in QHMI_HomeScreenMain_Advanced.qml")

    loader_block = f"""
    Loader {{
        id: ioniqControlLoader
        anchors.fill: parent
        z: 9999
        active: ioniqControlOpen
        visible: ioniqControlOpen
        source: ioniqControlOpen ? "{ui_base}/IoniqControlApp.qml" : ""
        onLoaded: {{ if (item && typeof item.initialBrand !== "undefined") item.initialBrand = ioniqHomeBrand }}
    }}

    Connections {{
        target: ioniqControlLoader.item
        ignoreUnknownSignals: true
        onCloseRequested: ioniqControlOpen = false
    }}

    Loader {{
        id: ioniqTerminalLoader
        anchors.fill: parent
        z: 9999
        active: ioniqTerminalOpen
        visible: ioniqTerminalOpen
        source: ioniqTerminalOpen ? "{ui_base}/IoniqTerminalApp.qml" : ""
        onLoaded: {{ if (item && typeof item.initialBrand !== "undefined") item.initialBrand = ioniqHomeBrand }}
    }}

    Connections {{
        target: typeof AppHomeModel !== "undefined" ? AppHomeModel : null
        ignoreUnknownSignals: true
        onIsAtOtherAppChanged: {{
            ioniqBgTransitionTs = Date.now()
            if (AppHomeModel.isAtOtherApp) {{
                ioniqControlOpen = false
                ioniqTerminalOpen = false
            }} else {{
                ioniqStarArmed = true
            }}
        }}
        onLanguageChanged: {{ ioniqLangSynced = false; ioniqLangAgain = true; ioniqSyncCarLangOnce() }}
        onTextUpdateChanged: {{ ioniqLangSynced = false; ioniqLangAgain = true; ioniqSyncCarLangOnce() }}
    }}

    Connections {{
        target: ioniqTerminalLoader.item
        ignoreUnknownSignals: true
        onCloseRequested: ioniqTerminalOpen = false
    }}

    function ioniqCheckStarKey() {{
        if (ioniqStarXhr) {{    // one at a time: with a backend that hangs they would pile up; given up after 4.5 s
            ioniqStarAge = ioniqStarAge + 1
            if (ioniqStarAge < 7) return
            var gone = ioniqStarXhr
            ioniqStarXhr = null
            try {{ gone.abort() }} catch (e) {{}}
        }}
        ioniqStarAge = 0
        var xhr = new XMLHttpRequest()
        ioniqStarXhr = xhr
        xhr.open("GET", "http://127.0.0.1:8787/api/starkey/poll", true)
        xhr.onreadystatechange = function() {{
            if (xhr.readyState !== XMLHttpRequest.DONE || ioniqStarXhr !== xhr) return
            ioniqStarXhr = null
            if (xhr.status !== 200) return
            try {{
                var d = JSON.parse(xhr.responseText)
                if (!d || !d.ok) return
                if (d.brand === "kia" || d.brand === "kia_blue" || d.brand === "genesis" || d.brand === "hyundai") ioniqHomeBrand = d.brand
                if (typeof d.lang === "string" && /^[a-z]{{2}}$/.test(d.lang)) ioniqHomeLang = d.lang
                ioniqStarToggle = d.toggle === true
                if (d.armed === false) {{ ioniqStarArmed = false; return }}
                var cnt = parseInt(d.count, 10)
                var ts = parseInt(d.ts, 10)
                if (isNaN(cnt)) return
                var nowS = Math.floor(Date.now() / 1000)
                var old = ioniqStarOld || Math.abs(nowS - ts) > 10
                ioniqStarOld = false
                if (ioniqStarLastCount === -1) {{
                    ioniqStarLastCount = cnt
                    if (cnt > 0 && ts > 0 && Math.abs(nowS - ts) <= 4) {{
                        ioniqTerminalOpen = false
                        ioniqControlOpen = true
                    }}
                }} else if (cnt !== ioniqStarLastCount) {{
                    ioniqStarLastCount = cnt
                    if (cnt > 0 && !old) {{
                        ioniqTerminalOpen = false
                        ioniqControlOpen = !(ioniqStarToggle && ioniqControlOpen)
                    }}
                }}
            }} catch (e) {{}}
        }}
        try {{ xhr.send(null) }} catch (e) {{ ioniqStarXhr = null }}
    }}

    Timer {{
        id: ioniqStarTimer
        interval: 650
        repeat: true
        triggeredOnStart: true
        running: ioniqStarArmed && (ioniqStarToggle || !ioniqControlOpen) && !ioniqTerminalOpen && !(typeof AppHomeModel !== "undefined" && AppHomeModel.isAtOtherApp)
        onTriggered: {{ if (!ioniqLangSynced) ioniqSyncCarLangOnce(); ioniqCheckStarKey() }}
        Component.onCompleted: {{ ioniqRefreshBrand(); ioniqSyncCarLangOnce() }}
    }}

    Canvas {{
        id: ioniqHomeDrawn; width: 2; height: 2; contextType: "2d"
        property int n: 0
        property int tries: 0
        property bool heard: false
        function tell(k) {{
            var xhr = new XMLHttpRequest()
            xhr.onreadystatechange = function() {{
                if (xhr.readyState === XMLHttpRequest.DONE && k === 3 && ("" + xhr.responseText).indexOf("ok") >= 0) ioniqHomeDrawn.heard = true
            }}
            try {{ xhr.open("GET", "http://127.0.0.1:8787/api/homeup?n=" + k, true); xhr.send(null) }} catch (e) {{}}
        }}
        onPaint: {{ if (context) context.clearRect(0, 0, 2, 2) }}
        onPainted: {{ if (n >= 3) return; n = n + 1; tell(n); if (n < 3) requestPaint() }}
        Timer {{
            interval: 1500; repeat: true
            running: ioniqHomeDrawn.n >= 3 && !ioniqHomeDrawn.heard && ioniqHomeDrawn.tries < 20
            onTriggered: {{ ioniqHomeDrawn.tries = ioniqHomeDrawn.tries + 1; ioniqHomeDrawn.tell(3) }}
        }}
    }}

    Loader {{
        id: ioniqWait
        anchors.fill: parent
        z: 9998
        source: "{ui_base}/IoniqOpening.qml"
        function tapped(id) {{ if (item) item.tapped(id) }}
    }}

    Binding {{
        target: ioniqWait.item
        property: "homeGone"
        value: ioniqControlOpen || ioniqTerminalOpen || (typeof AppHomeModel !== "undefined" && !!AppHomeModel.isAtOtherApp)
    }}
}}
"""
    src = src[:idx] + loader_block
    return src


def patch_confirm_profile(src):
    for req in ("    id: root\n    visible: true\n", "id: idStandbyBackground", "id: txtDriveSafely"):
        if src.count(req) < 1:
            raise RuntimeError(f"Confirm_Profile anchor missing: {req!r}")

    fc_v12_block = """    id: root
    visible: true
    // MOD ioniqFastConfirmV12: hides both preloaded (isComingAppID 0) and active (isComingAppID 10)
    // frames under idStandbyBackground (z=1000, root.enabled=false), draws a zero-animation 5%-stepped
    // boot progress bar fed from /tmp/om_bootstat, waits for Home's 3rd paint (home3) before pressing
    // Confirm (bounded fail-safe), and reveals stock UI on manual profile change, call, popup, or timeout.
    property bool omAgree: AppStandbyClockModel.isComingAppID === 10
    property bool omEarly: AppStandbyClockModel.isComingAppID === 0
    property bool omFront: AppStandbyClockModel.appIDFromAppMainFront === 10
    property bool omHide: (omAgree || omEarly) && !omShow
    property int omPresses: 0
    property int omTicks: 0
    property int omWait: 0
    property int omHomeWait: 0
    property bool omGone: false
    property bool omShow: false
    property string omSaid: ""
    onOmAgreeChanged: { if (omAgree) omLoad.ask() }
    onOmFrontChanged: { if (omFront && omGone) omShow = true }
    Binding { target: idStandbyBackground; property: "z"; value: root.omHide ? 1000 : 0 }
    enabled: !omHide
    Item {
        id: omLoad; z: 1001; visible: root.omHide
        x: 0; y: 90; width: idStandbyBackground.width; height: idStandbyBackground.height - 90
        property string up: ""
        property int pct: 0
        property int ticks: 0
        property bool asked: false
        property bool homeReady: up.indexOf(" home3 ") >= 0
        property real part: (root.omAgree && (homeReady || !asked || up.length === 0)) ? 1.0 : Math.floor((pct > 0 ? pct : Math.min(90, 28 + ticks * 2.5)) / 5) * 0.05
        function ask() {
            var x = new XMLHttpRequest()
            x.onreadystatechange = function() {
                if (x.readyState !== XMLHttpRequest.DONE) return
                omLoad.asked = true
                var m = /pct=([0-9]+) up=(.*)/.exec(x.responseText)
                if (m) { omLoad.pct = parseInt(m[1], 10); omLoad.up = m[2] }
            }
            try { x.open("GET", "file:///tmp/om_bootstat"); x.send() } catch (e) {}
        }
        Timer { interval: 1000; repeat: true; running: omLoad.visible && (root.omEarly || (root.omAgree && root.omPresses === 0 && !omLoad.homeReady)); onTriggered: { if (root.omEarly) omLoad.ticks = omLoad.ticks + 1; omLoad.ask() } }
        Component.onCompleted: ask()
        Row {
            anchors.horizontalCenter: parent.horizontalCenter; y: 240; spacing: 64
            Repeater {
                model: [["Home", "home"], ["Media", "media"], ["Radio", "radio"], ["Bluetooth", "bt"], ["Settings", "setup"], ["Navigation", "-"]]
                Text {
                    property bool lit: (root.omAgree && (modelData[1] !== "-" || (omLoad.asked && omLoad.up.indexOf(" nonav ") < 0))) || omLoad.up.indexOf(" " + modelData[1] + " ") >= 0
                    text: modelData[0]; font.pixelSize: 34; font.family: txtDriveSafely.font.family; color: txtDriveSafely.color
                    opacity: lit ? 1.0 : 0.28
                }
            }
        }
        Rectangle { id: omTrack; anchors.horizontalCenter: parent.horizontalCenter; y: 325; width: 900; height: 6; radius: 3; color: txtDriveSafely.color; opacity: 0.18 }
        Rectangle {
            x: omTrack.x; y: omTrack.y; height: 6; radius: 3; color: txtDriveSafely.color
            width: omTrack.width * omLoad.part
        }
        Text {
            anchors.horizontalCenter: parent.horizontalCenter; y: 353
            text: (root.omAgree && (omLoad.homeReady || !omLoad.asked || omLoad.up.length === 0)) ? "Ready" : "Starting up"; font.pixelSize: 28; font.family: txtDriveSafely.font.family; color: txtDriveSafely.color; opacity: 0.6
        }
    }
    Timer {
        interval: 5000; repeat: true; running: root.omEarly && !root.omShow
        onTriggered: {
            root.omWait = root.omWait + 1
            if (root.omWait === 1) console.log("[3] [IONIQAPP] fastconfirm v12 hidden before agree request")
            if (root.omWait >= 24) { console.log("[3] [IONIQAPP] fastconfirm no agree request in 2 min - shown"); root.omShow = true }
        }
    }
    Timer {
        interval: 600; repeat: true; running: root.omAgree && !root.omShow && !root.omGone
        onTriggered: {
            root.omTicks = root.omTicks + 1
            if (AppStandbyClockModel.isCalling || AppStandbyClockModel.isSysPopupOn || AppStandbyClockModel.currentPopupID > 0) {
                console.log("[3] [IONIQAPP] fastconfirm call/popup active - shown")
                root.omShow = true
                return
            }
            var s = "front " + AppStandbyClockModel.appIDFromAppMainFront + ", btn " + AppStandbyClockModel.enableBtn + ", drv " + root.isDriving + ", call " + root.isCalling
            if (s !== root.omSaid) { root.omSaid = s; console.log("[3] [IONIQAPP] fastconfirm sees " + s + " (tick " + root.omTicks + ", presses " + root.omPresses + ")") }
            if (root.omPresses > 0) {
                if (!root.omFront) { console.log("[3] [IONIQAPP] fastconfirm taken, front app " + AppStandbyClockModel.appIDFromAppMainFront); root.omGone = true; root.isPressedConfirm = false }
                else if (root.omTicks >= 17) { console.log("[3] [IONIQAPP] fastconfirm not taken in 10s - shown"); root.omShow = true }
                return
            }
            if (!root.omFront || !AppStandbyClockModel.enableBtn) {
                if (root.omTicks >= 20) { console.log("[3] [IONIQAPP] fastconfirm not ready in 12s (" + s + ") - shown"); root.omShow = true }
                return
            }
            var mp = AppStandbyClockModel.modelProfile
            if (mp && mp.crtDriver !== -1 && mp.firstDriverID !== -1 && mp.crtDriver !== mp.firstDriverID) {
                console.log("[3] [IONIQAPP] fastconfirm secondary driver profile - shown")
                root.omShow = true
                return
            }
            if (!omLoad.homeReady) {
                if (omLoad.asked && omLoad.up.length > 0) {
                    if (root.omHomeWait < 30) {
                        root.omHomeWait = root.omHomeWait + 1
                        root.omTicks = 0
                        if (root.omHomeWait === 1) console.log("[3] [IONIQAPP] fastconfirm waiting for Home 3rd paint")
                        return
                    }
                    console.log("[3] [IONIQAPP] fastconfirm Home paint wait cap (18s) - pressing")
                } else if (root.omHomeWait < 3) {
                    root.omHomeWait = root.omHomeWait + 1
                    omLoad.ask()
                    return
                }
            }
            root.omPresses = 1; root.omTicks = 0
            console.log("[3] [IONIQAPP] fastconfirm single press 1")
            root.isPressedConfirm = true
            QML_Handler.qmlSendEvtKey(HMIEVENTS.KEY_EVT_CONFIRMSCREEN_BUTTON_CONFIRM_CLICKED)
        }
    }
    Connections {
        target: AppStandbyClockModel
        onAccStatusChanged: {
            if (!AppStandbyClockModel.accStatus) {
                root.omPresses = 0; root.omTicks = 0; root.omWait = 0; root.omHomeWait = 0; root.omGone = false; root.omShow = false; root.isPressedConfirm = false
            }
        }
        onIsPowerOffChanged: {
            if (AppStandbyClockModel.isPowerOff) {
                root.omPresses = 0; root.omTicks = 0; root.omWait = 0; root.omHomeWait = 0; root.omGone = false; root.omShow = false; root.isPressedConfirm = false
            }
        }
    }
"""
    return replace_exact(
        src,
        "    id: root\n    visible: true\n",
        fc_v12_block,
        1,
        "Confirm_Profile.root_visible",
    )


def patch_confirm_simple(src):
    src = replace_exact(
        src,
        "    property bool isWideScreen: AppStandbyClockModel.wideScreen\n",
        (
            "    property bool isWideScreen: AppStandbyClockModel.wideScreen\n"
            "    property bool ioniqAutoConfirmSent: false\n"
            "    property bool ioniqShowFallbackUi: false\n"
            "    property bool ioniqArmed: true\n"
        ),
        1,
        "Confirm_Simple.isWideScreen",
    )

    src = replace_exact(
        src,
        "    Item {\n        id: bg\n",
        "    Item {\n        id: bg\n        opacity: root.ioniqShowFallbackUi ? 1.0 : 0.0\n",
        1,
        "Confirm_Simple.bg",
    )
    src = replace_exact(
        src,
        "    Item {\n        id: group1\n",
        "    Item {\n        id: group1\n        opacity: root.ioniqShowFallbackUi ? 1.0 : 0.0\n",
        1,
        "Confirm_Simple.group1",
    )
    src = replace_exact(
        src,
        "    Item {\n        id:     group2\n",
        "    Item {\n        id:     group2\n        opacity: root.ioniqShowFallbackUi ? 1.0 : 0.0\n",
        1,
        "Confirm_Simple.group2",
    )

    idx = src.rfind("}")
    if idx == -1:
        raise RuntimeError("No closing brace in Screen_AppStandbyClock_Confirm.qml")

    auto_block = """
    function ioniqTryAutoConfirm(isRetry) {
        if (!ioniqArmed) {
            ioniqShowFallbackUi = true;
            return;
        }
        if (AppStandbyClockModel.isCalling || AppStandbyClockModel.isSysPopupOn || AppStandbyClockModel.currentPopupID > 0) {
            ioniqShowFallbackUi = true;
            ioniqAutoConfirmSent = true;
            ioniqArmed = false;
            ioniqAutoConfirmPoll.stop();
            ioniqAutoConfirmFallback.stop();
            return;
        }
        if (!AppStandbyClockModel.enableBtn) return;
        if (ioniqAutoConfirmSent && !isRetry) return;
        ioniqAutoConfirmSent = true;
        console.log("[3] [IONIQAPP] auto-confirm simple disclaimer (retry=" + (isRetry ? 1 : 0) + ")");
        QML_Handler.qmlSendEvtKey(HMIEVENTS.KEY_EVT_CONFIRMSCREEN_BUTTON_CONFIRM_CLICKED);
    }

    Timer {
        id: ioniqAutoConfirmPoll
        interval: 150
        repeat: true
        running: true
        property int ticks: 0
        onTriggered: {
            ticks += 1;
            if (!ioniqArmed) {
                stop();
                ioniqAutoConfirmFallback.stop();
                ioniqShowFallbackUi = true;
                return;
            }
            if (AppStandbyClockModel.appIDFromAppMainFront > 0 &&
                AppStandbyClockModel.appIDFromAppMainFront !== 10) {
                stop();
                ioniqAutoConfirmFallback.stop();
                ioniqShowFallbackUi = true;
                ioniqArmed = false;
                return;
            }
            if (AppStandbyClockModel.isCalling || AppStandbyClockModel.isSysPopupOn || AppStandbyClockModel.currentPopupID > 0) {
                stop();
                ioniqAutoConfirmFallback.stop();
                ioniqShowFallbackUi = true;
                ioniqAutoConfirmSent = true;
                ioniqArmed = false;
                return;
            }
            if (ticks >= 5 && !ioniqAutoConfirmSent && AppStandbyClockModel.enableBtn) {
                ioniqTryAutoConfirm(false);
            } else if (ioniqAutoConfirmSent && (ticks === 10 || ticks === 16 || ticks === 22 || ticks === 30)) {
                ioniqTryAutoConfirm(true);
            }
            if (ticks >= 34) {
                stop();
                ioniqShowFallbackUi = true;
            }
        }
    }

    Timer {
        id: ioniqAutoConfirmFallback
        interval: 5500
        repeat: false
        running: true
        onTriggered: {
            if (!ioniqShowFallbackUi) {
                ioniqShowFallbackUi = true;
            }
        }
    }

    Connections {
        target: AppStandbyClockModel
        onEnableBtnChanged: {
            if (ioniqArmed && AppStandbyClockModel.enableBtn && !ioniqAutoConfirmSent && ioniqAutoConfirmPoll.ticks >= 5) {
                ioniqTryAutoConfirm(false);
            }
        }
        onConfirmIsStartChanged: {
            ioniqAutoConfirmPoll.stop();
        }
        onAccStatusChanged: {
            if (!AppStandbyClockModel.accStatus) ioniqArmed = true;
        }
        onIsPowerOffChanged: {
            if (AppStandbyClockModel.isPowerOff) ioniqArmed = true;
        }
        onAppIDFromAppMainFrontChanged: {
            if (AppStandbyClockModel.appIDFromAppMainFront > 0 &&
                AppStandbyClockModel.appIDFromAppMainFront !== 10) {
                ioniqAutoConfirmPoll.stop();
                ioniqAutoConfirmFallback.stop();
                ioniqShowFallbackUi = true;
                ioniqArmed = false;
            } else if (AppStandbyClockModel.appIDFromAppMainFront === 10) {
                if (ioniqArmed) {
                    ioniqAutoConfirmSent = false;
                    ioniqShowFallbackUi = false;
                    ioniqAutoConfirmPoll.ticks = 0;
                    ioniqAutoConfirmPoll.restart();
                    ioniqAutoConfirmFallback.restart();
                } else {
                    ioniqShowFallbackUi = true;
                    ioniqAutoConfirmSent = true;
                }
            }
        }
    }
}
"""
    return src[:idx] + auto_block


def patch_statusbar(src, ui_base="file:///rw_data/ioniqapp/ui", with_precond=True):
    """Inject native Day/Night ColorOverlay quick-action buttons into Statusbar/qml_eco3.0/main.qml:
      - Battery Pre-conditioning toggle (right of date); left out on cars that are not electric
      - Apple CarPlay quick-switch (left of clock, or beside battery when voice button is shown)
    """
    for anchor in (
        "id: rightList",
        "id:                     date",
        "id: voiceBTN",
        "leftMargin:         ST_DEVICE_WIDTH !== 1920 ? 788 : 1116",
    ):
        if src.count(anchor) != 1:
            raise RuntimeError(f"Statusbar anchor mismatch: {anchor!r} found {src.count(anchor)}x")

    idx = src.rstrip().rfind("}")
    if idx == -1:
        raise RuntimeError("No closing brace in Statusbar/qml_eco3.0/main.qml")

    is_eco3 = "TextColorEco3DayNormal" in src
    is_new2 = (not is_eco3) and ("TextColorNewDayNormal" in src)

    def bar_btn(name, x_expr, img_name, path, body):
        if is_eco3:
            color_expr = (
                f"iqBar{name}Area.pressed"
                f" ? (AppStatusbarModel.dayNightMode ? SttBar_ConstantModel.TextColorEco3DayPress : SttBar_ConstantModel.TextColorEco3NightPress)"
                f" : (AppStatusbarModel.dayNightMode ? SttBar_ConstantModel.TextColorEco3DayNormal : SttBar_ConstantModel.TextColorEco3NightNormal)"
            )
        elif is_new2:
            color_expr = (
                f"AppStatusbarModel.getBuyer === 0"
                f" ? (iqBar{name}Area.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewNightNormal)"
                f" : (AppStatusbarModel.dayNightMode ? (iqBar{name}Area.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewDayNormal) : (iqBar{name}Area.pressed ? SttBar_ConstantModel.TextColorNewGui4ThPress : SttBar_ConstantModel.TextColorNewNightNormal))"
            )
        else:
            color_expr = "SttBar_ConstantModel.TextColorGenesisNormal"
        return f"""
    // MOD ioniqapp statusbar button: {name}
    Item {{
        id: iqBar{name}
        visible: iqBarSafeHost && ST_DEVICE_WIDTH === 1920
        width: 84
        height: SttBar_ConstantModel.STATUS_BAR_HEIGHT
        x: {x_expr}
        y: 0
        z: 50
        property bool busy: false

        Image {{
            id: iqBar{name}Icon
            anchors.centerIn: parent
            source: "{ui_base}/{img_name}"
            visible: false
        }}

        ColorOverlay {{
            anchors.fill: iqBar{name}Icon
            source: iqBar{name}Icon
            opacity: iqBar{name}.busy ? 0.45 : 1.0
            color: {color_expr}
        }}

        MouseArea {{
            id: iqBar{name}Area
            anchors.fill: parent
            onClicked: {{
                if (!iqBarSafeHost || iqBar{name}.busy) return
                iqBar{name}.busy = true
                iqBar{name}Busy.restart()
                var xhr = new XMLHttpRequest()
                try {{
                    xhr.open("POST", "http://127.0.0.1:8787{path}", true)
                    xhr.setRequestHeader("Content-Type", "application/x-www-form-urlencoded")
                    xhr.send("{body}")
                }} catch (e) {{}}
            }}
        }}

        Timer {{
            id: iqBar{name}Busy
            interval: 2500
            repeat: false
            onTriggered: iqBar{name}.busy = false
        }}
    }}
"""

    first_x = "Math.min(date.x + date.paintedWidth + 100 - width / 2, rightList.x - width - 8)"
    second_x = "Math.min(iqBarPrecond.x + width, rightList.x - width - 8)"
    bar_qml = """
    // MOD ioniqapp: AppNavi statically links OpenSSL 1.1.x while Qt5Network links libssl.so.1.0.2;
    // any XMLHttpRequest inside AppNavi SIGSEGVs in SSL_CTX_new -> never instantiate XHR there.
    property bool iqBarSafeHost: ((typeof ImageProviderID === "undefined") || (("" + ImageProviderID).toLowerCase().indexOf("navi") < 0)) && ((typeof Qt === "undefined") || !Qt.application || !Qt.application.name || (("" + Qt.application.name).toLowerCase().indexOf("navi") < 0))
"""
    if with_precond:
        bar_qml += bar_btn("Precond", first_x, "bar_precond.png", "/api/precond/toggle", "extra=bar")
    bar_qml += bar_btn(
        "Carplay",
        f"voiceBTN.visible ? {second_x if with_precond else first_x} : 660 - width / 2",
        "bar_carplay.png",
        "/api/carplay/front",
        "",
    )
    bar_qml += """
    // MOD ioniqapp statusbar: the CarPlay button blinks while CarPlay is being opened, also over other apps
    SequentialAnimation {
        id: iqBarOpening
        property int phase: 0
        property bool on: phase > 0 && iqBarCarplay.visible
        running: on
        loops: Animation.Infinite
        onOnChanged: if (!on) iqBarCarplay.opacity = 1
        NumberAnimation { target: iqBarCarplay; property: "opacity"; to: 0.25; duration: 450 }
        NumberAnimation { target: iqBarCarplay; property: "opacity"; to: 1; duration: 450 }
    }
    Timer {
        id: iqBarOpeningTimer
        interval: iqBarOpening.phase > 0 ? 1000 : 2000
        repeat: true
        property bool bridgeInstalled: true
        running: iqBarSafeHost && iqBarCarplay.visible && bridgeInstalled
        property var asked: null
        property int age: 0
        onTriggered: {
            if (!iqBarSafeHost) return
            if (asked) {    // one at a time, given up after 5 rounds
                age = age + 1
                if (age < 5) return
                var old = asked
                asked = null
                iqBarOpening.phase = 0
                try { old.abort() } catch (e) {}
            }
            age = 0
            var xhr = new XMLHttpRequest()
            asked = xhr
            xhr.onreadystatechange = function() {
                if (xhr.readyState !== XMLHttpRequest.DONE || iqBarOpeningTimer.asked !== xhr) return
                iqBarOpeningTimer.asked = null
                var p = 0
                try {
                    var d = JSON.parse(xhr.responseText)
                    if (d && d.installed === false) {
                        iqBarOpeningTimer.bridgeInstalled = false
                        iqBarOpening.phase = 0
                        return
                    }
                    p = (d && d.opening) ? d.opening : 0
                } catch (e) {}
                iqBarOpening.phase = p
            }
            try { xhr.open("GET", "http://127.0.0.1:8787/api/carplay/opening", true); xhr.send(null) } catch (e) { asked = null; iqBarOpening.phase = 0 }
        }
    }
"""
    return src[:idx] + bar_qml + src[idx:]


def patch_ringlist(src, label="QHMI_RingList.qml"):
    src = replace_exact(
        src,
        "            Loader {\n                id: load\n",
        (
            "            // MOD ioniqapp: Split-Screen EV Dashboard visibility & theme hook (any slot)\n"
            "            Binding {\n"
            "                target: (load.item && load.item.omPanel) ? load.item : null; property: \"omShown\"\n"
            "                value: AWModel.parentVisible && delegateItem.y > -300 && delegateItem.y < 300\n"
            "            }\n"
            "            Binding {\n"
            "                target: (load.item && load.item.omPanel) ? load.item : null; property: \"omDay\"\n"
            "                value: AWModel.dayNightSuffix === \"#GUI_DAY\"\n"
            "            }\n"
            "            Loader {\n"
            "                id: load\n"
        ),
        1,
        label,
    )
    src = replace_exact(
        src,
        "                    onClicked: {\n"
        "                        console.debug(\"[3] onClicked\")\n"
        "                        currentPluginCliched()\n"
        "                    }\n",
        (
            "                    onClicked: {\n"
            "                        console.debug(\"[3] onClicked\")\n"
            "                        if(load.item && load.item.omPanel) return\n"
            "                        currentPluginCliched()\n"
            "                    }\n"
        ),
        1,
        label,
    )
    src = replace_exact(
        src,
        "                        if(!myList.moving  && (delegateItem.y < 1)&&(delegateItem.y > -1)){\n"
        "                            currentPluginPosPressed(0, mouseX, mouseY, pluginID, pluginName)\n",
        (
            "                        if(!myList.moving  && (delegateItem.y < 1)&&(delegateItem.y > -1) && !(load.item && load.item.omPanel)){\n"
            "                            currentPluginPosPressed(0, mouseX, mouseY, pluginID, pluginName)\n"
        ),
        1,
        label,
    )
    src = replace_exact(
        src,
        "                        if(!myList.moving){\n"
        "                            currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
        "                            if((mouseX > 0) && (mouseY > 0)) {\n"
        "                                AWQML_Controller.qmlSendEvent(CARD_HMIEVENTS_AW.KEY_EVT_WIDGET_RELEASED)\n"
        "                            }\n"
        "                        }\n",
        (
            "                        if(!myList.moving){\n"
            "                            if(load.item && load.item.omPanel) {\n"
            "                                if((mouseX > 0) && (mouseY > 0) && load.item.omTap) load.item.omTap(mouseX, mouseY)\n"
            "                            } else {\n"
            "                                currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
            "                                if((mouseX > 0) && (mouseY > 0)) {\n"
            "                                    AWQML_Controller.qmlSendEvent(CARD_HMIEVENTS_AW.KEY_EVT_WIDGET_RELEASED)\n"
            "                                }\n"
            "                            }\n"
            "                        }\n"
        ),
        1,
        label,
    )
    src = replace_exact(
        src,
        "                        if(!myList.moving && AWModel.isPressButton){\n"
        "                            currentPluginPosChanged(0, mouseX, mouseY)\n"
        "                        }\n",
        (
            "                        if(!myList.moving && AWModel.isPressButton && !(load.item && load.item.omPanel)){\n"
            "                            currentPluginPosChanged(0, mouseX, mouseY)\n"
            "                        }\n"
        ),
        1,
        label,
    )
    src = replace_exact(
        src,
        "                            if(!myList.moving){\n"
        "                                currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
        "                            }\n",
        (
            "                            if(!myList.moving && !(load.item && load.item.omPanel)){\n"
            "                                currentPluginPosReleased(0, mouseX, mouseY, pluginID, pluginName)\n"
            "                            }\n"
        ),
        1,
        label,
    )
    return replace_exact(
        src,
        "                        if(!myList.moving){\n"
        "                            currentPluginPosChanged(0, 0, 0)\n"
        "                            currentPluginPosReleased(0, 0, 0, pluginID, pluginName)\n"
        "                        }\n",
        (
            "                        if(!myList.moving && !(load.item && load.item.omPanel)){\n"
            "                            currentPluginPosChanged(0, 0, 0)\n"
            "                            currentPluginPosReleased(0, 0, 0, pluginID, pluginName)\n"
            "                        }\n"
        ),
        1,
        label,
    )


def patch_ringlist4g(src, label):
    src = patch_ringlist(src, label)
    src = replace_exact(
        src,
        "                if(myList.currentIndex != AWModel.awListCurrentIndex && isAnimationStarted){\n"
        "                    AWModel.awListCurrentIndex = myList.currentIndex\n"
        "                }\n"
        "                isAnimationStarted = false\n",
        (
            "                if(myList.currentIndex != AWModel.awListCurrentIndex && isAnimationStarted){\n"
            "                    AWModel.awListCurrentIndex = myList.currentIndex\n"
            "                }\n"
            "                if(isAnimationStarted) myList.omChosen()\n"
            "                isAnimationStarted = false\n"
            "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
        ),
        1,
        label,
    )
    src = replace_exact(
        src,
        "        onModelChanged: {\n"
        "            if(myList.count <= 1 && interactive){\n"
        "                interactive = false\n"
        "            }\n"
        "\n"
        "        }\n",
        (
            "        onModelChanged: {\n"
            "            if(myList.count <= 1 && interactive){\n"
            "                interactive = false\n"
            "            }\n"
            "            if(AWModel.isListReady && myList.count > 0){\n"
            "                var _omIdx = (AWModel.awListCurrentIndex >= 0 && AWModel.awListCurrentIndex < myList.count) ? AWModel.awListCurrentIndex : 0\n"
            "                myList.positionViewAtIndex(_omIdx, PathView.Center)\n"
            "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
            "            }\n"
            "        }\n"
            "\n"
            "        // MOD ioniqapp: the driver's card is remembered by name. The car hides and shows cards (Map, Media), so the\n"
            "        // same row can be another card a moment later. Without names (omCardAt gives \"\") nothing here acts.\n"
            "        property string omWanted: \"\"\n"
            "        property bool omRowsMoved: false\n"
            "        property bool omJumped: false\n"
            "        property int omTries: 0\n"
            "        function omCardAt(row) {\n"
            "            var it = (row >= 0 && row < omCards.count) ? omCards.itemAt(row) : null\n"
            "            return it ? it.card : \"\"\n"
            "        }\n"
            "        function omRowOf(card) {\n"
            "            if(omCardAt(AWModel.awListCurrentIndex) === card) return AWModel.awListCurrentIndex\n"
            "            for(var i = 0; i < omCards.count; i++) if(omCardAt(i) === card) return i\n"
            "            return -1\n"
            "        }\n"
            "        function omChosen() {\n"
            "            var card = omCardAt(myList.currentIndex)\n"
            "            if(card !== \"\") omWanted = card\n"
            "        }\n"
            "        function omRowsChanged() {\n"
            "            omRowsMoved = true\n"
            "            omJumped = false\n"
            "            omTries = 0\n"
            "            omFix.restart()\n"
            "            omQuiet.restart()\n"
            "        }\n"
            "        // Together with a change of the rows it only follows the rows. Alone it is the car's own wish and counts.\n"
            "        function omIndexMoved() {\n"
            "            if(omRowsMoved){\n"
            "                omFix.restart()\n"
            "            } else {\n"
            "                omJumped = true\n"
            "                omQuiet.restart()\n"
            "            }\n"
            "        }\n"
            "        function omRestore() {\n"
            "            if(omWanted === \"\" || myList.moving || !AWModel.isListReady || omTries >= 3) return\n"
            "            var row = omRowOf(omWanted)\n"
            "            if(row < 0 || row >= myList.count) return    // hidden now: it comes back together with its row\n"
            "            if(AWModel.awListCurrentIndex !== row){\n"
            "                omTries = omTries + 1\n"
            "                AWModel.awListCurrentIndex = row\n"
            "            }\n"
            "            myList.positionViewAtIndex(row, PathView.Center)\n"
            "            myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
            "        }\n"
            "        Item {\n"
            "            visible: false\n"
            "            Repeater {\n"
            "                id: omCards\n"
            "                model: String(myList.model).indexOf(\"DelegateModel\") >= 0 ? null : myList.model\n"
            "                delegate: Item { property string card: (typeof pluginName === \"string\") ? pluginName : \"\" }\n"
            "                onItemAdded: myList.omRowsChanged()\n"
            "                onItemRemoved: myList.omRowsChanged()\n"
            "            }\n"
            "        }\n"
            "        Timer {\n"
            "            id: omFix\n"
            "            interval: 1\n"
            "            onTriggered: myList.omRestore()\n"
            "        }\n"
            "        Timer {\n"
            "            id: omQuiet\n"
            "            interval: myList.omWanted === \"\" ? 2000 : 300    // after a start the cards arrive one by one\n"
            "            onTriggered: {\n"
            "                if(myList.moving) return    // again when the finger is gone\n"
            "                myList.omRowsMoved = false\n"
            "                if(!AWModel.isListReady || myList.count === 0) return\n"
            "                var card = myList.omCardAt(AWModel.awListCurrentIndex)\n"
            "                if(card !== \"\" && (myList.omWanted === \"\" || myList.omJumped)) myList.omWanted = card\n"
            "                myList.omJumped = false\n"
            "            }\n"
            "        }\n"
            "        Connections {\n"
            "            target: myList\n"
            "            onMovingChanged: {\n"
            "                if(!myList.moving && myList.omRowsMoved){\n"
            "                    omFix.restart()\n"
            "                    omQuiet.restart()\n"
            "                }\n"
            "            }\n"
            "        }\n"
        ),
        1,
        label,
    )
    return replace_exact(
        src,
        "            onJumpDirectToIndex:\n"
        "            {\n"
        "                myList.positionViewAtIndex(AWModel.awListCurrentIndex, PathView.Center)\n"
        "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
        "            }\n",
        (
            "            onJumpDirectToIndex:\n"
            "            {\n"
            "                myList.positionViewAtIndex(AWModel.awListCurrentIndex, PathView.Center)\n"
            "                myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
            "                myList.omIndexMoved()\n"
            "            }\n"
            "\n"
            "            onCurrentAWListIndexChanged:\n"
            "            {\n"
            "                myList.omIndexMoved()\n"
            "                if(!myList.moving && !myList.isAnimationStarted && AWModel.isListReady && myList.count > 0 && AWModel.awListCurrentIndex >= 0 && AWModel.awListCurrentIndex < myList.count){\n"
            "                    if(myList.currentIndex !== AWModel.awListCurrentIndex){\n"
            "                        myList.positionViewAtIndex(AWModel.awListCurrentIndex, PathView.Center)\n"
            "                    }\n"
            "                    myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})\n"
            "                }\n"
            "            }\n"
        ),
        1,
        label,
    )


def patch_electricity_main_aw(src):
    src = replace_exact(
        src,
        "        anchors.centerIn: parent\n",
        "        anchors.fill: parent\n",
        1,
        "ElectricityUseWidget/main_AW.centerIn",
    )
    return replace_exact(
        src,
        "    Loader {\n        id: idLoader\n",
        (
            "    // MOD ioniqapp: forward visibility, theme & taps from QHMI_RingList to IoniqSplitPanel\n"
            "    property bool omPanel: true\n"
            "    property bool omShown: false\n"
            "    property bool omDay: true\n"
            "    function omTap(x, y) { if (idLoader.item && idLoader.item.omTap) idLoader.item.omTap(x, y) }\n"
            "    Binding { target: idLoader.item; property: \"shown\"; value: root.omShown }\n"
            "    Binding { target: idLoader.item; property: \"omDay\"; value: root.omDay }\n\n"
            "    Loader {\n"
            "        id: idLoader\n"
        ),
        1,
        "ElectricityUseWidget/main_AW.idLoader",
    )


def run_split(aw_dir, eu_dir, out_dir):
    f_rl = os.path.join(aw_dir, "QHMI_RingList.qml")
    f_rl4 = os.path.join(aw_dir, "QHMI_RingList4G.qml")
    f_maw = os.path.join(eu_dir, "main_AW.qml")
    f_saw = os.path.join(eu_dir, "QHMI_PHEVWidget_ScreenMain_AW.qml")
    for p in (f_rl, f_rl4, f_maw, f_saw):
        if not os.path.isfile(p):
            raise FileNotFoundError(f"Missing firmware Split-Screen QML file: {p}")
    rl_sha = sha256_file(f_rl)
    rl4_sha = sha256_file(f_rl4)
    maw_sha = sha256_file(f_maw)
    saw_sha = sha256_file(f_saw)
    with open(f_rl, "r", encoding="utf-8") as f:
        rl_p = patch_ringlist(f.read(), "QHMI_RingList.qml")
    with open(f_rl4, "r", encoding="utf-8") as f:
        rl4_p = patch_ringlist4g(f.read(), "QHMI_RingList4G.qml")
    with open(f_maw, "r", encoding="utf-8") as f:
        maw_p = patch_electricity_main_aw(f.read())
    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "QHMI_RingList.qml"), "w", encoding="utf-8") as f:
        f.write(rl_p)
    with open(os.path.join(out_dir, "QHMI_RingList4G.qml"), "w", encoding="utf-8") as f:
        f.write(rl4_p)
    with open(os.path.join(out_dir, "main_AW.qml"), "w", encoding="utf-8") as f:
        f.write(maw_p)
    meta = [
        "SPLITPATCH_VER=4",
        f"STOCK_RINGLIST_SHA={rl_sha}",
        f"STOCK_RINGLIST4G_SHA={rl4_sha}",
        f"STOCK_MAIN_AW_SHA={maw_sha}",
        f"STOCK_SCREENMAIN_AW_SHA={saw_sha}",
    ]
    with open(os.path.join(out_dir, "qml_stock.sha256"), "w", encoding="utf-8") as f:
        f.write("\n".join(meta) + "\n")
    print("Patched Split-Screen QML written to", out_dir)


def patch_osd_main(src: str) -> str:
    """Patch AppOSDManager mainOSD.qml for opt-in seat-memory (#175) and battery discharge (#211) OSD suppression."""
    hdr_anchor = (
        "Image {\n"
        "    id : main\n"
        "    x: 0; y: 0; width: DEVICE_WIDTH; height: ConstantModel.STATUSBAR_HEIGHT\n"
    )
    hdr_inject = (
        hdr_anchor
        + "    property bool ioniqMuteImsOsd: false\n"
        + "    property bool ioniqMuteBattOsd: false\n"
        + "    function ioniqRefreshMuteIms() {\n"
        + "        var xhr = new XMLHttpRequest()\n"
        + "        xhr.onreadystatechange = function() {\n"
        + "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
        + "            if (xhr.responseText && xhr.responseText.length > 0) {\n"
        + "                ioniqMuteImsOsd = (\"\" + xhr.responseText).replace(/\\s+/g, \"\") === \"1\"\n"
        + "            }\n"
        + "        }\n"
        + "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/mute_ims_osd\", true); xhr.send(null) } catch (e) {}\n"
        + "    }\n"
        + "    function ioniqIsBattOsd() {\n"
        + "        if (!ioniqMuteBattOsd) return false\n"
        + "        try { if (AppOSDEngine.getMode() === 120) return true } catch (e) {}\n"
        + "        try {\n"
        + "            var sb = \"\" + AppOSDEngine.getStringB()\n"
        + "            if (sb === \"STR_HOME_BATTERY_DISCHARG_WARNING\" || sb.indexOf(\"BATTERY_DISCHARG\") >= 0) return true\n"
        + "        } catch (e) {}\n"
        + "        try {\n"
        + "            var sa = \"\" + AppOSDEngine.getStringA()\n"
        + "            if (sa === \"STR_HOME_BATTERY_DISCHARG_WARNING\" || sa.indexOf(\"BATTERY_DISCHARG\") >= 0) return true\n"
        + "        } catch (e) {}\n"
        + "        return false\n"
        + "    }\n"
        + "    function ioniqDropBattOsd(isBase) {\n"
        + "        try { AppOSDEngine.disChargeOSDStop() } catch (e) {}\n"
        + "        try { AppOSDEngine.osdTimeOut(DISPLAY, isBase ? 0 : 1, AppOSDEngine.getId(), 0) } catch (e) {}\n"
        + "        try { AppOSDEngine.priorityOsdTimeOut() } catch (e) {}\n"
        + "    }\n"
        + "    Component.onCompleted: ioniqRefreshMuteIms()\n"
        + "    Timer {\n"
        + "        id: ioniqMuteImsTimer\n"
        + "        interval: 5000\n"
        + "        repeat: true\n"
        + "        running: true\n"
        + "        onTriggered: ioniqRefreshMuteIms()\n"
        + "    }\n"
    )
    src = replace_exact(src, hdr_anchor, hdr_inject, 1, "mainOSD root header")

    data_anchor = (
        "            console.log(\"data\");\n"
        "            osdLoader.source = \"\"\n"
    )
    data_inject = (
        "            console.log(\"data\");\n"
        "            if (ioniqMuteImsOsd && AppOSDEngine.getId() === 61 && AppOSDEngine.getInfo() === 24 && AppOSDEngine.getEvent() === 50) {\n"
        "                AppOSDEngine.osdTimeOut(DISPLAY, 1, 61, 0)\n"
        "                return\n"
        "            }\n"
        "            if (ioniqIsBattOsd()) {\n"
        "                osdLoader.source = \"\"\n"
        "                osdLoader.visible = false\n"
        "                ioniqDropBattOsd(false)\n"
        "                return\n"
        "            }\n"
        "            osdLoader.source = \"\"\n"
    )
    src = replace_exact(src, data_anchor, data_inject, 1, "mainOSD onOsdData guard")

    upd_anchor = (
        "            if(updateId !== AppOSDEngine.getId() || specification !== AppOSDEngine.getSpec())\n"
        "                return\n"
        "\n"
        "            osdLoader.source = \"\"\n"
    )
    upd_inject = (
        "            if(updateId !== AppOSDEngine.getId() || specification !== AppOSDEngine.getSpec())\n"
        "                return\n"
        "\n"
        "            if (ioniqIsBattOsd()) {\n"
        "                osdLoader.source = \"\"\n"
        "                osdLoader.visible = false\n"
        "                ioniqDropBattOsd(false)\n"
        "                return\n"
        "            }\n"
        "            osdLoader.source = \"\"\n"
    )
    src = replace_exact(src, upd_anchor, upd_inject, 1, "mainOSD onOsdUpdate guard")

    base_anchor = (
        "            osdBaseLoader.source = \"\"\n"
        "\n"
        "            osdLoader.source = \"\"\n"
    )
    base_inject = (
        "            if (ioniqIsBattOsd()) {\n"
        "                osdBaseLoader.source = \"\"\n"
        "                osdBaseLoader.visible = false\n"
        "                ioniqDropBattOsd(true)\n"
        "                return\n"
        "            }\n"
        "            osdBaseLoader.source = \"\"\n"
        "\n"
        "            osdLoader.source = \"\"\n"
    )
    src = replace_exact(src, base_anchor, base_inject, 1, "mainOSD onOsdBaseData guard")
    return src


def patch_ev_battery(src: str, ui_base: str = "file:///rw_data/ioniqapp/ui") -> str:
    """Patch QButtonBatteryHomeItemEco3.qml for optional Kia EV6 Home silhouette (addioCable#217)."""
    prop_anchor = "    property bool checkDayGui: AppHomeModel.dayLightSuffix === \"#GUI_DAY\"\n"
    prop_inject = (
        prop_anchor
        + "    property bool ioniqEv6Home: false\n"
        + "    function ioniqRefreshEv6Home() {\n"
        + "        var xhr = new XMLHttpRequest()\n"
        + "        xhr.onreadystatechange = function() {\n"
        + "            if (xhr.readyState !== XMLHttpRequest.DONE) return\n"
        + "            ioniqEv6Home = (\"\" + xhr.responseText).replace(/\\s+/g, \"\") === \"1\"\n"
        + "        }\n"
        + "        try { xhr.open(\"GET\", \"file:///rw_data/ioniqapp/ev6_home\", true); xhr.send(null) } catch (e) {}\n"
        + "    }\n"
        + "    Component.onCompleted: ioniqRefreshEv6Home()\n"
        + "    onVisibleChanged: if (visible) ioniqRefreshEv6Home()\n"
        + "    Timer {\n"
        + "        id: ioniqEv6HomeTimer\n"
        + "        interval: 5000\n"
        + "        repeat: true\n"
        + "        running: root.visible && !(typeof AppHomeModel !== \"undefined\" && AppHomeModel.isAtOtherApp)\n"
        + "        onTriggered: ioniqRefreshEv6Home()\n"
        + "    }\n"
    )
    src = replace_exact(src, prop_anchor, prop_inject, 1, "QButtonBatteryHomeItemEco3 properties")

    bg_anchor = (
        "     Q_ThemeImage {\n"
        "        id: img_battery_bg_nor_war\n"
        "        themeSource: isNor ? defineModel.home_ic_battery_bg_nor.replace(\"@\", getImgType()) : defineModel.home_ic_battery_bg_war.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "    }\n"
    )
    bg_inject = (
        "     Q_ThemeImage {\n"
        "        id: img_battery_bg_nor_war\n"
        "        themeSource: isNor ? defineModel.home_ic_battery_bg_nor.replace(\"@\", getImgType()) : defineModel.home_ic_battery_bg_war.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "        opacity: root.ioniqEv6Home ? 0 : 1\n"
        "    }\n"
        "\n"
        "     Image {\n"
        "        id: img_battery_bg_ev6\n"
        "        visible: root.ioniqEv6Home\n"
        f"        source: root.ioniqEv6Home ? (isNor ? \"{ui_base}/ev6_home_nor.png\" : \"{ui_base}/ev6_home_war.png\") : \"\"\n"
        "        width: img_battery_bg_nor_war.width\n"
        "        height: img_battery_bg_nor_war.height\n"
        "        asynchronous: true\n"
        "        cache: true\n"
        "    }\n"
    )
    src = replace_exact(src, bg_anchor, bg_inject, 1, "QButtonBatteryHomeItemEco3 bg")

    cov_anchor = (
        "     Q_ThemeImage {\n"
        "        id: img_battery_cover\n"
        "        themeSource: defineModel.home_ic_battery_cover.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "    }\n"
    )
    cov_inject = (
        "     Q_ThemeImage {\n"
        "        id: img_battery_cover\n"
        "        themeSource: defineModel.home_ic_battery_cover.replace(\"@\", getImgType())\n"
        "        height: sourceSize.height\n"
        "        width: sourceSize.width\n"
        "        opacity: root.ioniqEv6Home ? 0 : 1\n"
        "    }\n"
        "\n"
        "     Image {\n"
        "        id: img_battery_cover_ev6\n"
        "        visible: root.ioniqEv6Home\n"
        f"        source: root.ioniqEv6Home ? \"{ui_base}/ev6_home_cover.png\" : \"\"\n"
        "        width: img_battery_cover.width\n"
        "        height: img_battery_cover.height\n"
        "        asynchronous: true\n"
        "        cache: true\n"
        "    }\n"
    )
    src = replace_exact(src, cov_anchor, cov_inject, 1, "QButtonBatteryHomeItemEco3 cover")
    return src


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--osd":
        if len(sys.argv) != 4:
            print(f"Usage: {sys.argv[0]} --osd <in_mainOSD.qml> <out_mainOSD.qml>", file=sys.stderr)
            sys.exit(2)
        in_p, out_p = sys.argv[2], sys.argv[3]
        osd_sha = sha256_file(in_p)
        with open(in_p, "r", encoding="utf-8") as f:
            patched = patch_osd_main(f.read())
        os.makedirs(os.path.dirname(out_p) or ".", exist_ok=True)
        with open(out_p, "w", encoding="utf-8") as f:
            f.write(patched)
        print("  mainOSD.qml stock sha:", osd_sha[:16])
        return

    if len(sys.argv) >= 2 and sys.argv[1] == "--split":
        if len(sys.argv) != 5:
            print(
                f"Usage: {sys.argv[0]} --split <AssistantWindow_components_dir> <ElectricityUseWidget_qml_dir> <out_dir>",
                file=sys.stderr,
            )
            sys.exit(2)
        run_split(sys.argv[2], sys.argv[3], sys.argv[4])
        return

    if len(sys.argv) < 3:
        print(
            f"Usage: {sys.argv[0]} <AppHomeScreen_qml_eco3.0_dir> <out_dir> [AppStandbyClock_qml_eco3.0_dir] [Statusbar_qml_eco3.0_dir] [ui_base_url] [addons_dir]",
            file=sys.stderr,
        )
        sys.exit(2)

    qml_dir = sys.argv[1]
    out_dir = sys.argv[2]
    standby_dir = sys.argv[3] if len(sys.argv) >= 4 and sys.argv[3] else ""
    statusbar_dir = sys.argv[4] if len(sys.argv) >= 5 and sys.argv[4] else ""
    ui_base = sys.argv[5] if len(sys.argv) >= 6 and sys.argv[5] else "file:///rw_data/ioniqapp/ui"
    addons, addon_count = load_addons(sys.argv[6] if len(sys.argv) >= 7 and sys.argv[6] else "/rw_data/ioniqapp/addons")
    osd_dir = sys.argv[7] if len(sys.argv) >= 8 and sys.argv[7] else ""

    f_menu = os.path.join(qml_dir, "component", "QMenuPageNoDrag.qml")
    f_home = os.path.join(qml_dir, "HomeScreen", "QHMI_HomeScreenMain_Advanced.qml")

    for p in (f_menu, f_home):
        if not os.path.isfile(p):
            raise FileNotFoundError(f"Missing firmware QML file: {p}")

    menu_sha = sha256_file(f_menu)
    home_sha = sha256_file(f_home)

    with open(f_menu, "r", encoding="utf-8") as f:
        menu_patched = patch_menu_page(f.read(), ui_base=ui_base)
    with open(f_home, "r", encoding="utf-8") as f:
        home_patched = patch_home_main(f.read(), ui_base=ui_base)
    if addon_count:
        menu_patched = add_addons_menu(menu_patched, addons, ui_base=ui_base)
        home_patched = add_addons_home(home_patched, addons, addon_count)

    os.makedirs(out_dir, exist_ok=True)
    with open(os.path.join(out_dir, "QMenuPageNoDrag.qml"), "w", encoding="utf-8") as f:
        f.write(menu_patched)
    with open(os.path.join(out_dir, "QHMI_HomeScreenMain_Advanced.qml"), "w", encoding="utf-8") as f:
        f.write(home_patched)

    meta_lines = [
        "QMLPATCH_VER=16",
        f"STOCK_MENU_SHA={menu_sha}",
        f"STOCK_HOME_SHA={home_sha}",
    ]

    f_evbat = os.path.join(qml_dir, "component", "QButtonBatteryHomeItemEco3.qml")
    if os.path.isfile(f_evbat):
        try:
            evbat_sha = sha256_file(f_evbat)
            with open(f_evbat, "r", encoding="utf-8") as f:
                evbat_patched = patch_ev_battery(f.read(), ui_base=ui_base)
            with open(os.path.join(out_dir, "QButtonBatteryHomeItemEco3.qml"), "w", encoding="utf-8") as f:
                f.write(evbat_patched)
            meta_lines.append(f"STOCK_EVBAT_SHA={evbat_sha}")
            print("  QButtonBatteryHomeItemEco3.qml stock sha:", evbat_sha[:16])
        except Exception as exc:
            print(f"WARN: skipping optional QButtonBatteryHomeItemEco3.qml: {exc}", file=sys.stderr)

    if osd_dir:
        f_osd = os.path.join(osd_dir, "mainOSD.qml")
        if os.path.isfile(f_osd):
            try:
                osd_sha = sha256_file(f_osd)
                with open(f_osd, "r", encoding="utf-8") as f:
                    osd_patched = patch_osd_main(f.read())
                with open(os.path.join(out_dir, "mainOSD.qml"), "w", encoding="utf-8") as f:
                    f.write(osd_patched)
                meta_lines.append(f"STOCK_OSD_SHA={osd_sha}")
                print("  mainOSD.qml stock sha:", osd_sha[:16])
            except Exception as exc:
                print(f"WARN: skipping optional mainOSD.qml: {exc}", file=sys.stderr)

    if standby_dir:
        f_cp = os.path.join(standby_dir, "Screen_AppStandbyClock_Confirm_Profile.qml")
        f_cs = os.path.join(standby_dir, "Screen_AppStandbyClock_Confirm.qml")
        for p in (f_cp, f_cs):
            if not os.path.isfile(p):
                raise FileNotFoundError(f"Missing firmware QML file: {p}")
        cp_sha = sha256_file(f_cp)
        cs_sha = sha256_file(f_cs)
        with open(f_cp, "r", encoding="utf-8") as f:
            cp_patched = patch_confirm_profile(f.read())
        with open(f_cs, "r", encoding="utf-8") as f:
            cs_patched = patch_confirm_simple(f.read())
        with open(os.path.join(out_dir, "Screen_AppStandbyClock_Confirm_Profile.qml"), "w", encoding="utf-8") as f:
            f.write(cp_patched)
        with open(os.path.join(out_dir, "Screen_AppStandbyClock_Confirm.qml"), "w", encoding="utf-8") as f:
            f.write(cs_patched)
        meta_lines.append(f"STOCK_CONFIRM_PROFILE_SHA={cp_sha}")
        meta_lines.append(f"STOCK_CONFIRM_SHA={cs_sha}")
        print("  Screen_AppStandbyClock_Confirm_Profile.qml stock sha:", cp_sha[:16])
        print("  Screen_AppStandbyClock_Confirm.qml stock sha:", cs_sha[:16])

    if statusbar_dir:
        f_sb = os.path.join(statusbar_dir, "main.qml")
        if not os.path.isfile(f_sb):
            raise FileNotFoundError(f"Missing firmware Statusbar QML file: {f_sb}")
        sb_sha = sha256_file(f_sb)
        with open(f_sb, "r", encoding="utf-8") as f:
            sb_stock = f.read()
        sb_patched = patch_statusbar(sb_stock, ui_base=ui_base)
        sb_noev = patch_statusbar(sb_stock, ui_base=ui_base, with_precond=False)
        with open(os.path.join(out_dir, "Statusbar_main.qml"), "w", encoding="utf-8") as f:
            f.write(sb_patched)
        with open(os.path.join(out_dir, "Statusbar_main_noev.qml"), "w", encoding="utf-8") as f:
            f.write(sb_noev)
        meta_lines.append(f"STOCK_STATUSBAR_SHA={sb_sha}")
        print("  Statusbar/main.qml stock sha:", sb_sha[:16])

    with open(os.path.join(out_dir, "qml_stock.sha256"), "w", encoding="utf-8") as f:
        f.write("\n".join(meta_lines) + "\n")

    print("Patched QML written to", out_dir)
    print("  QMenuPageNoDrag.qml stock sha:", menu_sha[:16])
    print("  QHMI_HomeScreenMain_Advanced.qml stock sha:", home_sha[:16])


if __name__ == "__main__":
    main()
