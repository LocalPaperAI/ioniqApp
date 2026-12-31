#!/bin/sh
# tests/qml-load.sh - really load the patched Home screen and our pages in Qt, tap on the tiles and look for
# QML errors. A patch that Qt refuses (a reserved name, for example) leaves the car without a Home screen, and
# qmllint does not see it.
# The stock files are not in this repo: small stand-ins hold the lines that the patcher looks for.
# Needs qmlscene or qml (Qt 5 or 6). Without one the test is skipped, unless QML_LOAD_REQUIRED=1.
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
QML=""
for q in ${QML_RUNNER:-} /usr/lib/qt5/bin/qmlscene qmlscene qml; do
    if command -v "$q" >/dev/null 2>&1; then QML=$q; break; fi
done
if [ -z "$QML" ] || ! command -v cc >/dev/null 2>&1; then
    [ "${QML_LOAD_REQUIRED:-0}" = 0 ] || { echo "FAIL: qmlscene or cc is missing" >&2; exit 1; }
    echo "qml-load.sh: skipped (no qmlscene or cc)"; exit 0
fi
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; cat "$TMP/log" >&2 2>/dev/null || true; exit 1; }

# ---- what the stock files import ----
M="$TMP/import/Stock"; mkdir -p "$M" "$TMP/stock/component" "$TMP/stock/HomeScreen" "$TMP/out"
cat > "$M/qmldir" <<'EOF2'
module Stock
QRootScreen 1.0 QRootScreen.qml
Q_ThemeImage 1.0 Q_ThemeImage.qml
QText 1.0 QText.qml
HMIEVENTS 1.0 hmievents.js
singleton QML_Handler 1.0 QML_Handler.qml
singleton HomeThemeHelper 1.0 HomeThemeHelper.qml
singleton AppHomeModel 1.0 AppHomeModel.qml
singleton AppSettingModel 1.0 AppSettingModel.qml
EOF2
printf 'import QtQuick 2.0\nItem { width: 1920; height: 720 }\n' > "$M/QRootScreen.qml"
printf 'import QtQuick 2.0\nImage { property string themeSource: "" }\n' > "$M/Q_ThemeImage.qml"
printf 'import QtQuick 2.0\nText { }\n' > "$M/QText.qml"
printf '.pragma library\nvar EVT_MAIN_LIST_ITEMCLICKED = 1\nvar EVT_HOME_SOUND_BEEP_PLAY = 2\n' > "$M/hmievents.js"
printf 'pragma Singleton\nimport QtQuick 2.0\nQtObject { property color normalTextColor: "white" }\n' > "$M/HomeThemeHelper.qml"
printf 'pragma Singleton\nimport QtQuick 2.0\nQtObject { property int last: -1; function qmlSendEvtKey(e, v) { if (e === 1) last = v } }\n' > "$M/QML_Handler.qml"
printf 'pragma Singleton\nimport QtQuick 2.0\nQtObject { property bool isAtOtherApp: false; property string language: "en_GB"; property int textUpdate: 0 }\n' > "$M/AppHomeModel.qml"
cat > "$M/AppSettingModel.qml" <<'EOF2'
pragma Singleton
import QtQuick 2.0
QtObject {
    property int dayNightMode: 1
    property QtObject modelDisplay: QtObject {
        property int clusterIlluminationLv: 12
        property int lightSensordayNightMode: 1
        // the two-way light sensor with the dimmer 1-100, off here as on cars without it (#104)
        property int isSupportLightSensorMode: 0
        property int isAutoBightnessSensorMode: 0
        property int brightnessSensorModeAutoValue: 100
        property int brightnessSensorModeManualValue: 100
    }
}
EOF2

mkdir -p "$TMP/import/HMIEVENTS"; cp "$M/hmievents.js" "$TMP/import/HMIEVENTS/"
printf 'module HMIEVENTS\nHMIEVENTS 1.0 hmievents.js\n' > "$TMP/import/HMIEVENTS/qmldir"
# Our files, with the paths of the car: the panels stand four folders deep and import /rw_data/ioniqapp/ui
UI="$TMP/rw_data/ioniqapp/ui"; mkdir -p "$UI" "$TMP/app/share/AW/qml"; cp "$ROOT"/ui/*.qml "$ROOT"/ui/*.js "$ROOT"/ui/stage_*.jpg "$UI/"
cp "$ROOT"/ui/Ioniq*Panel.qml "$TMP/app/share/AW/qml/"

cat > "$TMP/stock/component/QMenuPageNoDrag.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
Item {
    id: root
    width: 1920; height: 600
    property int pageIndex: 0
    property var pageModel
    property string imageP: ""
    signal itemClicked(int _itemID, bool _isLong)
    Repeater {
        model: root.pageModel
        delegate: Item {
        id: itemContent
        width: 240; height: 260; x: index * 240
        property bool atPressState: true
        }
    }
}
EOF2
cat > "$TMP/stock/HomeScreen/QHMI_HomeScreenMain_Advanced.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
import "../component"
QRootScreen {
    id: mainScreen
    property int totalPagesNormalMode: 1
    property int allMenuIndex: 0
    property alias page: page1
    ListModel {
        id: tiles
        ListElement { itemID: 5; name: "Radio"; visible: true }
        ListElement { itemID: 0; name: ""; visible: false }
        ListElement { itemID: 0; name: ""; visible: false }
        ListElement { itemID: 0; name: ""; visible: false }
    }
    function getPageDisplayListModel(p) { return p === 0 ? tiles : null }
    function updateDisplayList(index) {
        // Checking condition to prevent reload list.
        return index
    }
    signal menuListUpdated()
    signal requestUpdatePageIndexChanged()
    Connections {
        target: mainScreen
        ignoreUnknownSignals: true
        onMenuListUpdated: {
        }
        onRequestUpdatePageIndexChanged: {
        }
    }
                QMenuPageNoDrag {
                    id: page1
                    pageModel: tiles
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
                QMenuPageNoDrag {
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
                QMenuPageNoDrag {
                    pageIndex: allMenuIndex
                    onItemClicked: {
                        QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_MAIN_LIST_ITEMCLICKED, _itemID)
                    }
                }
}
EOF2

# ---- the driver: taps like a finger would, then reports ----
cat > "$TMP/main.qml" <<EOF2
import QtQuick 2.0
import Stock 1.0
Item {
    id: top
    width: 1920; height: 720
    property var home: loader.item
    property int step: 0
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function pageReady(name) {	// the Loader that the patch added
        for (var i = 0; i < home.children.length; i++) {
            var c = home.children[i]
            if (c.source !== undefined && ("" + c.source).indexOf(name) >= 0) return c.status === Loader.Ready && c.visible
        }
        return false
    }
    Loader { id: loader; source: "HomeScreen/QHMI_HomeScreenMain_Advanced.qml" }
    Loader { id: fuel; visible: false; source: "share/AW/qml/IoniqFuelPanel.qml" }
    Loader { id: split; visible: false; source: "share/AW/qml/IoniqSplitPanel.qml" }
    Timer {
        interval: 700; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) {
                check(loader.status === Loader.Ready, "Home loads")
                check(fuel.status === Loader.Ready, "fuel panel loads")
                check(split.status === Loader.Ready, "EV panel loads")
                if (!home) { Qt.quit(); return }
                check(home.page.ioniqControlSlot === 1 && home.page.ioniqTermSlot === 2, "both tiles have a place")
                home.page.itemClicked(5, false)
                check(QML_Handler.last === 5, "a stock tile still works")
                home.page.itemClicked(99001, false)
                check(home.ioniqControlOpen && QML_Handler.last === 5, "Control opens")
            } else if (step === 3) {
                check(pageReady("IoniqControlApp.qml"), "Control loads")
                AppHomeModel.isAtOtherApp = true
                check(!home.ioniqControlOpen, "Control closes for another app")
                AppHomeModel.isAtOtherApp = false
                home.page.itemClicked(99002, false)
                check(home.ioniqTerminalOpen, "Terminal opens")
            } else if (step === 5) {
                check(pageReady("IoniqTerminalApp.qml"), "Terminal loads")
                Qt.quit()
            }
        }
    }
}
EOF2

cc -O1 "$ROOT/backend/ioniq-qmlpatch.c" -o "$TMP/patcher"
show() {  # label, number of checks, seconds: runs $TMP/app/main.qml
    QT_QPA_PLATFORM=offscreen QT_QUICK_BACKEND=software QT_LOGGING_TO_CONSOLE=1 QT_FORCE_STDERR_LOGGING=1 QML_XHR_ALLOW_FILE_READ=1 LC_ALL=C.UTF-8 \
        "$QML" -I "$TMP/import" "$TMP/app/main.qml" > "$TMP/log" 2>&1 &
    pid=$!; n=0
    while kill -0 "$pid" 2>/dev/null && [ "$n" -lt "${3:-40}" ]; do sleep 1; n=$((n + 1)); done
    if [ "$n" = "${3:-40}" ]; then kill "$pid" 2>/dev/null || true; fail "$1: did not end"; fi
    wait "$pid" || fail "$1: exit code"
    ! grep -q 'CHECK bad' "$TMP/log" || fail "$1"
    [ "$(grep -c 'CHECK ok' "$TMP/log")" = "$2" ] || fail "$1: not every check ran"
    if grep -E 'ReferenceError|TypeError|SyntaxError|Binding loop|is not a type|FINAL|Cannot assign|non-existent|is not installed|Unable to assign|is overridden|Duplicate' "$TMP/log" > "$TMP/errors"; then
        fail "$1: QML errors"
    fi
}
run() {  # label, folder with add-ons
    "$TMP/patcher" "$TMP/stock" "$TMP/out" "" "" "file://$UI" "$2" > "$TMP/log" 2>&1 || fail "$1: patcher"
    rm -rf "$TMP/app/component" "$TMP/app/HomeScreen"; mkdir -p "$TMP/app/component" "$TMP/app/HomeScreen"
    cp "$TMP/out/QMenuPageNoDrag.qml" "$TMP/app/component/"; cp "$TMP/out/QHMI_HomeScreenMain_Advanced.qml" "$TMP/app/HomeScreen/"
    cp "$TMP/main.qml" "$TMP/app/"
    show "$1" 10
}
mkdir -p "$TMP/none" "$TMP/addons/sample"
run "plain" "$TMP/none"
printf 'NAME=Sample App\nPAGE=Main.qml\nICON=icon.png\n' > "$TMP/addons/sample/addon.conf"
printf 'import QtQuick 2.0\nItem {}\n' > "$TMP/addons/sample/Main.qml"; printf 'PNG' > "$TMP/addons/sample/icon.png"
run "with an add-on" "$TMP/addons"

# ---- the key set to IONIQ Control, and the language of the car, with a backend that takes its time ----
cat > "$TMP/home.py" <<'EOF2'
import json, os, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
key = {"count": 3, "ts": 1, "toggle": False}
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, d):
        b = json.dumps(d).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if "/press" in self.path: key.update(count=key["count"] + 1, ts=int(time.time()))
        self.answer(dict(ok=True, armed=True, **key))
    def do_POST(self):
        b = urllib.parse.unquote_plus(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode())
        with open(sys.argv[2], "a") as f: f.write(b + "\n")
        time.sleep(0.5); self.answer({"ok": True})
s = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1] + ".new", "w") as f: f.write(str(s.server_port))
os.rename(sys.argv[1] + ".new", sys.argv[1])
threading.Timer(60, lambda: os._exit(0)).start()
s.serve_forever()
EOF2
python3 "$TMP/home.py" "$TMP/home.port" "$TMP/langs" & home=$!
trap 'kill "$home" 2>/dev/null || true; rm -rf "$TMP"' EXIT
n=0; while [ ! -s "$TMP/home.port" ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
printf 'pragma Singleton\nimport QtQuick 2.0\nQtObject { property string setup: "Ustawienia"; function getDefineLocalize(s) { return setup } }\n' > "$M/TranslationsModel.qml"
cp "$M/qmldir" "$TMP/qmldir"; echo 'singleton TranslationsModel 1.0 TranslationsModel.qml' >> "$M/qmldir"
"$TMP/patcher" "$TMP/stock" "$TMP/out" "" "" "file://$UI" "$TMP/none" > "$TMP/log" 2>&1 || fail "patcher"
cp "$TMP/out/QMenuPageNoDrag.qml" "$TMP/app/component/"
sed "s/127\.0\.0\.1:8787/127.0.0.1:$(cat "$TMP/home.port")/g" "$TMP/out/QHMI_HomeScreenMain_Advanced.qml" > "$TMP/app/HomeScreen/QHMI_HomeScreenMain_Advanced.qml"
cat > "$TMP/app/main.qml" <<EOF2
import QtQuick 2.0
import Stock 1.0
Item {
    width: 1920; height: 720
    property int step: 0
    property var home: loader.item
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function press() { var x = new XMLHttpRequest(); x.open("GET", "http://127.0.0.1:$(cat "$TMP/home.port")/press"); x.send() }
    Loader { id: loader; source: "HomeScreen/QHMI_HomeScreenMain_Advanced.qml" }
    Timer {
        interval: 1500; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) { check(!home.ioniqControlOpen, "an old press does nothing"); press() }
            else if (step === 2) { check(home.ioniqControlOpen, "the key opens Control"); press() }
            else if (step === 3) home.ioniqControlOpen = false      // "< Home"
            else if (step === 4) { check(!home.ioniqControlOpen, "Control stays closed"); press() }
            else if (step === 5) { check(home.ioniqControlOpen, "the next press opens it"); home.ioniqControlOpen = false; home.ioniqTerminalOpen = true; press() }
            else if (step === 6) home.ioniqTerminalOpen = false
            else if (step === 7) { check(!home.ioniqControlOpen, "closing Terminal does not open Control"); AppHomeModel.isAtOtherApp = true; press() }
            else if (step === 8) AppHomeModel.isAtOtherApp = false  // the key brings Home first
            else if (step === 9) {
                check(home.ioniqControlOpen, "a press that brings Home to the front")
                home.ioniqControlOpen = false
                AppHomeModel.language = "de_DE"                     // first the signal, then the texts
                TranslationsModel.setup = "Einstellungen"; AppHomeModel.textUpdate++
            } else if (step === 10) { check(home.ioniqLangSynced, "the language is settled"); Qt.quit() }
        }
    }
}
EOF2
show "key and language" 7
[ "$(tail -n 1 "$TMP/langs")" = "extra=de" ] || fail "the new language of the car did not arrive: $(cat "$TMP/langs")"
[ "$(wc -l < "$TMP/langs")" -le 4 ] || fail "the language is sent again and again: $(cat "$TMP/langs")"
cp "$TMP/qmldir" "$M/qmldir"; kill "$home" 2>/dev/null || true
trap 'rm -rf "$TMP"' EXIT

# ---- the "connecting" bottom pill: when it is there, when it stays hidden, and standalone backoff ----
cat > "$TMP/app/main.qml" <<EOF2
import QtQuick 2.0
Item {
    width: 1920; height: 720
    property int step: 0
    property var p: loader.item
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function pill() {
        for (var i = 0; i < p.children.length; i++) if (p.children[i].objectName === "openingPill") return p.children[i]
        return null
    }
    Loader { id: loader; anchors.fill: parent; source: "file://$UI/IoniqOpening.qml" }
    Timer {
        interval: 900; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) {
                check(loader.status === Loader.Ready && !p.shown, "loads, and stays hidden")
                check(pill() !== null && pill().height < 180 && pill().y > 400, "compact non-blocking bottom pill")
                p.tapped(5); check(p.tapId === 0, "another tile")
                p.tapped(9); check(!p.shown, "not at once, CarPlay may just open")
            } else if (step === 2) {
                check(p.shown, "a tap that still shows Home")
                p.took({ opening: 1, stage: 3 }); p.took({ opening: 0, stage: 3 })
                check(p.shown, "lingers briefly before CarPlay is drawn")
                p.homeGone = true; check(!p.shown, "CarPlay came in front")
                p.homeGone = false; check(!p.shown, "back on Home later")
                p.took({ opening: 1, stage: 3 }); check(!p.shown && p.stage === 3, "untapped cold boot stays hidden on Home")
                p.took({ opening: 2, stage: 3 }); check(!p.shown, "untapped phase 2 stays hidden on Home")
                p.took({ opening: 0, stage: 3 }); check(!p.shown, "untapped finish does not flash pill")
                p.took({ opening: 3, stage: 0 }); check(p.shown && p.seconds === 0, "CarPlay broke off mid-drive")
                p.seconds = 59
            } else if (step === 4) {
                check(!p.shown, "closes after a minute")
                p.homeGone = true; p.settled({ opening: 3 }); check(p.closed, "another app while CarPlay is still away")
                p.settled(null); check(p.closed, "no answer")
                p.settled({ opening: 0 }); p.homeGone = false; check(!p.shown, "CarPlay was back, Home later")
                p.took({ opening: 3, stage: 0 }); check(p.shown && p.seconds === 0, "CarPlay broke off again")
                p.closeByDriver(); p.took({ opening: 3, stage: 1 }); check(!p.shown, "the driver closed it")
                p.homeGone = true; p.homeGone = false; p.took({ opening: 3, stage: 1 }); check(!p.shown, "still closed after IONIQ Tools")
                var stuck = { n: 0, abort: function() { stuck.n++ } }
                p.pollXhr = stuck; p.pollAge = 0
                for (var i = 0; i < 6; i++) p.poll()
                check(p.pollXhr === stuck && stuck.n === 0, "no second question while one is open")
                p.poll(); check(p.pollXhr !== stuck && stuck.n === 1, "a question without an answer is given up")
                p.took({ opening: 0, stage: 0 }); p.tapped(8)
            } else if (step === 5) {
                check(p.shown, "a tap after that")
                p.took({ installed: false, opening: 0, stage: 0 })
                check(!p.bridgeInstalled && !p.shown, "standalone unit stops polling")
                Qt.quit()
            }
        }
    }
}
EOF2
show "connecting pill" 23

# ---- Control before the first answer of the backend: covered, and in the language of the last time ----
mkdir -p "$TMP/rw_data/ioniqapp"; printf 'DETECTED_LANG=de\nLANG=pl\nLANG_MODE=auto\n' > "$TMP/rw_data/ioniqapp/settings.conf"
rm -rf "$TMP/app"; mkdir -p "$TMP/app"; cp "$UI"/*.qml "$UI"/*.js "$UI"/stage_*.jpg "$TMP/app/"
# port 9: nobody answers there, also when an IONIQ Tools backend runs on this computer
sed -e "s|file:///rw_data|file://$TMP/rw_data|g" -e 's|127\.0\.0\.1:8787|127.0.0.1:9|g' "$UI/IoniqControlApp.qml" > "$TMP/app/IoniqControlApp.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    id: top
    width: 1920; height: 720
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function cover() {
        for (var i = 0; i < app.item.children.length; i++) if (app.item.children[i].objectName === "firstLoadCover") return app.item.children[i]
        return null
    }
    Loader {
        id: app; source: "IoniqControlApp.qml"
        onLoaded: { check(cover() !== null && cover().visible && cover().y === 180, "covered before the first answer") }
    }
    Timer {
        interval: 1500; running: true
        onTriggered: {
            check(cover().visible, "still covered when the backend does not listen yet")
            app.item.readLangFallback(); app.item.refreshByDriver("fresh")
            after.start()
        }
    }
    Timer {
        id: after; interval: 200
        onTriggered: {
            check(app.item.appLang === "pl", "the language of the last time")
            check(app.item.toastIsError && app.item.toastText !== "fresh", "nothing was refreshed, and it says so")
            app.item.initialLoadPending = false
            check(!cover().visible, "free after the answer")
            Qt.quit()
        }
    }
}
EOF2
show "Control, first frame" 5

# ---- the side panels before their first data: the language in use, not the one of the car ----
mkdir -p "$TMP/app/share/AW/qml"
for p in IoniqFuelPanel IoniqSplitPanel; do
    sed "s|file:///rw_data|file://$TMP/rw_data|g" "$ROOT/ui/$p.qml" > "$TMP/app/share/AW/qml/$p.qml"
done
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    width: 1920; height: 720
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    Loader { id: fuel; source: "share/AW/qml/IoniqFuelPanel.qml" }
    Loader { id: split; source: "share/AW/qml/IoniqSplitPanel.qml" }
    Timer {
        interval: 700; running: true
        onTriggered: {
            check(fuel.item.appLang === "pl", "fuel panel: " + fuel.item.appLang)
            check(split.item.appLang === "pl", "EV panel: " + split.item.appLang)
            Qt.quit()
        }
    }
}
EOF2
show "language of the panels" 2

# ---- Control with a slow backend: what it shows is what the backend has, also when an old answer comes late ----
cat > "$TMP/server.py" <<'EOF2'
import json, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
car = {"type": "auto", "t1": 10}
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, d):
        b = json.dumps(d).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        q = urllib.parse.unquote(self.path)
        d = {"ok": True}
        if "/api/status" in q:      # what was true when the question came, a good while later
            d.update(vehicle={"setting": car["type"]}, autoheat={"drv_t1": car["t1"]}); time.sleep(0.8)
        elif "/api/logs/read" in q:
            d["content"] = "text of " + q.split("=")[1]; time.sleep(0.8 if "big" in q else 0.1)
        self.answer(d)
    def do_POST(self):
        b = urllib.parse.unquote_plus(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode())
        with open(sys.argv[2], "a") as f: f.write(self.path + " " + b + "\n")
        d = {"ok": True, "message": "saved"}
        if "vehicle" in self.path: car["type"] = b.split("=")[1]
        if "autoheat" in self.path: car["t1"] = int(b.split("drv_t1=")[1].split(",")[0])
        if "wifi" in self.path: d.update(ipv4="", message="no address")
        time.sleep(0.1); self.answer(d)
s = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1] + ".new", "w") as f: f.write(str(s.server_port))
import os; os.rename(sys.argv[1] + ".new", sys.argv[1])
threading.Timer(60, lambda: os._exit(0)).start()
s.serve_forever()
EOF2
python3 "$TMP/server.py" "$TMP/port" "$TMP/posts" & server=$!
trap 'kill "$server" 2>/dev/null || true; rm -rf "$TMP"' EXIT
n=0; while [ ! -s "$TMP/port" ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
sed -e "s|file:///rw_data|file://$TMP/rw_data|g" -e "s|127\.0\.0\.1:8787|127.0.0.1:$(cat "$TMP/port")|g" "$UI/IoniqControlApp.qml" > "$TMP/app/IoniqControlApp.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    width: 1920; height: 720
    property int step: 0
    property var a: app.item
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    Loader { id: app; source: "IoniqControlApp.qml" }
    Timer {
        interval: 1200; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) {
                check(a.backendOnline && a.vehicleSetting === "auto" && a.ahDrvT1 === 10, "the first answer")
                a.currentTab = 6                // no polling there
                a.fetchStatus(false); a.runAction("", "/api/vehicle/set", "extra=other")
            } else if (step === 3) {
                check(a.vehicleSetting === "other", "a change while a status is on its way")
                a.fetchStatus(false); a.ahDrvT1 = 15; a.ahThreshDirty = true; a.flushAhThresholds(null)
            } else if (step === 4) {
                check(a.ahDrvT1 === 15, "the old answer does not bring the old value back")
            } else if (step === 5) {
                check(a.ahDrvT1 === 15 && !a.ahThreshDirty, "the new answer")
                a.readLogFile("big", "big"); a.readLogFile("small", "small")
            } else if (step === 6) {
                check(a.selectedLogName === "small" && a.selectedLogContent === "text of small", "the log that was tapped last")
                a.connectToNetwork("Home", "12345678", false)
            } else if (step === 7) {
                check(a.toastIsError && a.toastText === "no address", "a network without an address")
            } else if (step === 8) {
                a.refreshByDriver("fresh")
                check(a.toastText !== "fresh", "not refreshed before there is an answer")
            } else if (step === 9) {
                check(a.toastText === "fresh" && !a.toastIsError, "refreshed")
                a.ahDrvT1 = 12; a.ahThreshDirty = true; a.rcMinMin = 7; a.rcDurDirty = true
                app.active = false              // another app comes in front
            } else if (step === 10) {
                Qt.quit()
            }
        }
    }
}
EOF2
show "Control, slow backend" 8

# ---- Control: an action that disconnects or deletes waits for a yes; one that a second tap sets back does not ----
mv "$TMP/posts" "$TMP/posts.before"; : > "$TMP/posts"    # the end of this test looks at those
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    width: 1920; height: 720
    property int step: 0
    property var a: app.item
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    Loader { id: app; source: "IoniqControlApp.qml" }
    Timer {
        interval: 1200; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) {
                a.currentTab = 6
                a.runAction("", "/api/carplay/live-off", "")
                check(a.confirmAsk !== null && !a.busy && a.confirmAsk.yes.length > 0, "asks")
                a.answerConfirm(false)
                check(a.confirmAsk === null && !a.busy, "no: nothing starts")
                a.wifiMode = "client"; a.cpApActive = false
                check(a.confirmFor("/api/wifi/connect") === null, "another network, no CarPlay to lose")
                a.wifiMode = "ap"
                check(a.confirmFor("/api/wifi/connect") !== null, "another network while the hotspot is on")
                a.runAction("", "/api/wifi/forget", "ssid=Home"); a.answerConfirm(true)
                check(a.confirmAsk === null && a.busy, "yes: it runs")
            } else if (step === 2) {
                a.runAction("", "/api/mute_pause", "extra=on")
                check(a.confirmAsk === null && a.busy, "a plain switch does not ask")
            } else if (step === 3) {
                Qt.quit()
            }
        }
    }
}
EOF2
show "Control, are you sure" 6
[ "$(grep -c . "$TMP/posts")" = 2 ] && grep -q '^/api/wifi/forget ssid=Home$' "$TMP/posts" && ! grep -q live-off "$TMP/posts" || fail "sent: $(cat "$TMP/posts")"
mv "$TMP/posts.before" "$TMP/posts"

# ---- IONIQ Control: the car's hotspot, also a width set with a USB marker, and a backend that does not know it ----
sed "s|127\.0\.0\.1:8787|127.0.0.1:1|g" "$UI/IoniqControlApp.qml" > "$TMP/app/IoniqControlApp.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    id: main
    width: 1920; height: 720
    property var a: app.item
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function find(it, text) {   // the shown item with this text
        for (var i = 0; i < it.children.length; i++) {
            var c = it.children[i]
            if (c.visible === false) continue
            var r = c.text === text ? c : find(c, text)
            if (r) return r
        }
        return null
    }
    function chosen(label) { var t = find(a, label); return t ? t.parent.sel : null }
    Loader { id: app; source: "IoniqControlApp.qml" }
    Timer {
        interval: 1000; running: true
        onTriggered: {
            a.appLang = "en"
            for (var t = 0; t < 8 && !find(a, "Day / Night Mode"); t++) { a.cpInstalled = true; a.currentTab = t }
            check(find(a, "Day / Night Mode") && !find(a, "Car Hotspot Wi-Fi"), "an older backend: not shown")
            a.cpHotspotMode = "auto"
            check(find(a, "5 GHz - recommended") && chosen("Automatic") && !chosen("5 GHz, narrow"), "automatic")
            a.cpHotspotMode = "20"
            check(chosen("5 GHz, narrow") && !chosen("Automatic"), "narrow")
            a.cpHotspotMode = "40"
            check(find(a, "5 GHz, 40 MHz channel - only as a test") && chosen("5 GHz, 40 MHz") && !chosen("Automatic"), "40 MHz")
            a.cpHotspotMode = "80"
            check(find(a, "5 GHz, 80 MHz - set with a USB marker") && chosen("5 GHz, 40 MHz") === false && chosen("Automatic") === false && chosen("2.4 GHz") === false, "set with a marker")
            a.cpInstalled = false
            check(!find(a, "Car Hotspot Wi-Fi"), "without addioCable: not shown")
            Qt.quit()
        }
    }
}
EOF2
show "Control, hotspot" 6

# ---- IONIQ Control: the display scale of CarPlay and of Ultra, also set by hand ----
sed "s|127\.0\.0\.1:8787|127.0.0.1:1|g" "$UI/IoniqControlApp.qml" > "$TMP/app/IoniqControlApp.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    id: main
    width: 1920; height: 720
    property var a: app.item
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function find(it, text) {   // the shown item with this text
        for (var i = 0; i < it.children.length; i++) {
            var c = it.children[i]
            if (c.visible === false) continue
            var r = c.text === text ? c : find(c, text)
            if (r) return r
        }
        return null
    }
    function chosen(label) { var t = find(a, label); return t ? t.parent.sel : null }
    Loader { id: app; source: "IoniqControlApp.qml" }
    Timer {
        interval: 1000; running: true
        onTriggered: {
            a.appLang = "en"
            for (var t = 0; t < 8 && !find(a, "Day / Night Mode"); t++) { a.cpInstalled = true; a.currentTab = t }
            check(find(a, "Day / Night Mode") && !find(a, "CarPlay Display Scale"), "an older backend or addioCable: not shown")
            a.cpScale = "large"; a.cpScaleUltra = "small"
            check(chosen("Large") && !chosen("Default") && !find(a, "CarPlay Ultra Display Scale"), "normal CarPlay only")
            a.cpUltraMode = "all"; a.cpUltraStyle = "apps"
            check(!find(a, "CarPlay Ultra Display Scale"), "the Apps style uses the normal one")
            a.cpUltraStyle = "ultra"; a.cpScale = "default"
            var u = find(a, "CarPlay Ultra Display Scale")
            check(u && find(u.parent, "Smaller text and buttons, more fits on the screen") && chosen("Default"), "both, each with its own value")
            a.cpScale = "110"; a.cpScaleUltra = "custom"
            check(find(a, "110 % - set by hand") && find(a, "Set with a display.conf file, which is kept") && !chosen("Default") && !chosen("Small"), "set by hand")
            a.selectHelp("cp_scale_ultra")
            check(a.helpTopic === "cp_scale_ultra" && find(a, "CarPlay Ultra Display Scale"), "help")
            Qt.quit()
        }
    }
}
EOF2
show "Control, display scale" 6

# ---- IONIQ Control, drive data (beta): off, on, what a car does not send, and a price that is saved or not ----
cat > "$TMP/drive.py" <<'EOF2'
import json, os, sys, threading, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
dd = {"on": False, "running": False, "fuel": True, "price": "6.49:PLN"}; car = {"asked": 0, "full": False}
FULL = {"ax": 4.9, "ay": -2.45, "axmax": 5.89, "axmin": -8.83, "aymax": 4.91, "t100": 5.6, "lh": 7.2, "l100": 6.4, "trip_l": 0.77, "trip_cost": 5, "cur": "PLN", "brakes": 1, "accels": 2}
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, d):
        b = json.dumps(d).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if "/live" in self.path: car["asked"] += 1; return self.answer({"ok": True, "age": 0.4, "data": FULL if car["full"] else {}})
        if "/asked" in self.path: return self.answer(car)
        if "/full" in self.path: car["full"] = True
        self.answer({"ok": True, "settings": {"lang": "en"}, "vehicle": {"ev": False}, "drivedata": dd})
    def do_POST(self):
        b = urllib.parse.unquote_plus(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode())[6:]
        if "/set" in self.path: dd["on"] = b == "on"
        elif b.startswith("7"): return self.answer({"ok": False, "message": "disk full"})
        else: dd["price"] = b
        self.answer({"ok": True, "message": "saved"})
s = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1] + ".new", "w") as f: f.write(str(s.server_port))
os.rename(sys.argv[1] + ".new", sys.argv[1])
threading.Timer(60, lambda: os._exit(0)).start()
s.serve_forever()
EOF2
python3 "$TMP/drive.py" "$TMP/drive.port" & drive=$!
trap 'kill "$server" "$drive" 2>/dev/null || true; rm -rf "$TMP"' EXIT
n=0; while [ ! -s "$TMP/drive.port" ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
sed "s|127\.0\.0\.1:8787|127.0.0.1:$(cat "$TMP/drive.port")|g" "$UI/IoniqControlApp.qml" > "$TMP/app/IoniqControlApp.qml"
sed "s|PORT|$(cat "$TMP/drive.port")|" > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    width: 1920; height: 720
    property var a: app.item
    property int step: 0
    property int asked: -1
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function count(it, text) {  // shown items with this text
        var n = 0
        for (var i = 0; i < it.children.length; i++) {
            var c = it.children[i]
            if (c.visible) n += (c.text === text ? 1 : 0) + count(c, text)
        }
        return n
    }
    function get(path) {
        var x = new XMLHttpRequest(); x.open("GET", "http://127.0.0.1:PORT" + path)
        x.onreadystatechange = function() { if (x.readyState === 4) asked = JSON.parse(x.responseText).asked === undefined ? asked : JSON.parse(x.responseText).asked }
        x.send()
    }
    Loader { id: app; source: "IoniqControlApp.qml" }
    Timer {
        interval: 1300; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) {
                a.currentTab = 2
                check(count(a, "Off — acceleration, 0–100 km/h and fuel use") === 1, "the row, off")
                a.openDriveData()
            } else if (step === 2) {
                check(count(a, "Nothing is read or calculated.") === 1 && count(a, "0–100 km/h") === 1 && !count(a, "Drive history"), "the page, off")
                get("/asked")
            } else if (step === 3) {
                check(asked === 0, "nothing is asked while it is off: " + asked)
                a.runAction("", "/api/drive-data/set", "extra=on")
            } else if (step === 5) {
                check(a.ddOn && a.ddFresh && count(a, "--") === 8 && count(a, "The car is sending data.") === 1, "on, no values yet")
                a.ddCount = 20
                check(count(a, "Not available in this car") === 8, "a car that sends none of it")
                get("/full")
            } else if (step === 7) {
                check(!count(a, "Not available in this car") && count(a, "5.6") === 1 && count(a, "0.60") === 1 && count(a, "0.90") === 1 && count(a, "6.4") === 1 && count(a, "5.00") === 1 && count(a, "PLN") === 2, "the values")
                check(count(a, "Hard: 2") === 1 && count(a, "Hard: 1") === 1 && count(a, "--") === 1, "counts, and no 80-120 yet")
                a.ddFuel = false
                check(count(a, "Not available in this car") === 3 && !count(a, "Save") && !count(a, "Fuel price per litre: tap a digit to change it"), "an electric car: no fuel")
                a.ddFuel = true
                check(a.ddDigits.join("") === "00649" && !count(a, "Save"), "the stored price")
                a.ddTapDigit(2); check(count(a, "Save") === 1, "changed"); a.ddSavePrice()
            } else if (step === 8) {
                check(a.toastIsError && a.ddPriceEdited && a.ddDigits.join("") === "00749", "not saved: it stays and says so")
                a.ddTapDigit(2); a.ddSavePrice()
            } else if (step === 9) {
                check(!a.toastIsError && !a.ddPriceEdited && a.ddDigits.join("") === "00849", "saved")
                a.currentTab = 3; check(!a.ddOpen, "another tab closes it")
                Qt.quit()
            }
        }
    }
}
EOF2
show "Control, drive data" 13
kill "$drive" 2>/dev/null || true
trap 'kill "$server" 2>/dev/null || true; rm -rf "$TMP"' EXIT

# ---- IONIQ Control, a setting that needs a restart: the page asks, later, undo, restart ----
cat > "$TMP/restart.py" <<'EOF2'
import json, os, sys, threading, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
car = {"hud": "off", "sli": "off", "fail": False}; posts = []
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, d):
        b = json.dumps(d).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        if self.path == "/posts": return self.answer(posts)
        if self.path == "/fail": car["fail"] = not car["fail"]
        self.answer({"ok": True, "settings": {"lang": "en"}, "hud": {"mode": car["hud"]}, "sli": {"mode": car["sli"]}, "carplay": {"reboot_pending": car["hud"] != "off" or car["sli"] != "off"}})
    def do_POST(self):
        b = urllib.parse.unquote_plus(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode())
        posts.append(self.path + " " + b)
        if car["fail"]: return self.answer({"ok": False, "message": "disk full"})
        k = "hud" if "/hud/" in self.path else "sli" if "/sli/" in self.path else ""
        if k: car[k] = b.split("=", 1)[1].replace("mode:", "")
        self.answer({"ok": True, "message": "saved", "reboot": bool(k) and car[k] != "off"})
s = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1] + ".new", "w") as f: f.write(str(s.server_port))
os.rename(sys.argv[1] + ".new", sys.argv[1])
threading.Timer(60, lambda: os._exit(0)).start()
s.serve_forever()
EOF2
python3 "$TMP/restart.py" "$TMP/restart.port" & restart=$!
trap 'kill "$server" "$restart" 2>/dev/null || true; rm -rf "$TMP"' EXIT
n=0; while [ ! -s "$TMP/restart.port" ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
sed "s|127\.0\.0\.1:8787|127.0.0.1:$(cat "$TMP/restart.port")|g" "$UI/IoniqControlApp.qml" > "$TMP/app/IoniqControlApp.qml"
sed "s|PORT|$(cat "$TMP/restart.port")|" > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    width: 1920; height: 720
    property var a: app.item
    property int step: 0
    property var posts: []
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function count(it, text) {  // shown items with this text
        var n = 0
        for (var i = 0; i < it.children.length; i++) {
            var c = it.children[i]
            if (c.visible) n += (c.text === text ? 1 : 0) + count(c, text)
        }
        return n
    }
    function get(path, then) {
        var x = new XMLHttpRequest(); x.open("GET", "http://127.0.0.1:PORT" + path)
        x.onreadystatechange = function() {
            if (x.readyState === 4) {
                if (path === "/posts") posts = JSON.parse(x.responseText)
                if (then) then()
            }
        }
        x.send()
    }
    function hud(m) { a.runRebootAction("HUD", "", "/api/hud/set", "extra=mode:" + m, "extra=mode:" + a.hudMode) }
    function sli(m) { a.runRebootAction("SLI", "", "/api/sli/mode", "extra=" + m, "extra=" + a.sliMode) }
    Loader { id: app; source: "IoniqControlApp.qml" }
    Timer {
        interval: 1300; repeat: true; running: true
        onTriggered: {
            step = step + 1
            if (step === 1) {
                a.rebootModalVisible = true
                check(count(a, "Reboot head unit?") === 1 && count(a, "Cancel") === 1 && !count(a, "Undo change") && !count(a, "Later"), "nothing waits: as before")
                a.rebootModalVisible = false
                hud("cluster")
            } else if (step === 2) {
                check(a.rebootModalVisible && count(a, "Restart needed") === 1 && count(a, "HUD") === 1, "it asks by itself")
                check(count(a, "Undo change") === 1 && count(a, "Later") === 1 && count(a, "Reboot now") === 1 && !count(a, "Cancel"), "three answers")
                a.rebootModalVisible = false
                check(count(a, "Reboot (required)") === 1, "later: the button on top still says so")
                hud("daynight")
            } else if (step === 3) {
                check(a.rebootUndo.length === 1 && a.rebootUndo[0].body === "extra=mode:off", "changed twice: back to what runs now")
                a.rebootModalVisible = false; sli("oem")
            } else if (step === 4) {
                check(count(a, "HUD, SLI") === 1, "two settings wait")
                get("/fail", function() { a.undoRebootChange() })
            } else if (step === 5) {
                check(a.toastIsError && a.rebootUndo.length === 2 && a.sliMode === "oem", "not undone: still offered")
                get("/fail")
            } else if (step === 6) {
                a.undoRebootChange()
            } else if (step === 7) {
                check(a.sliMode === "off" && a.hudMode === "daynight" && a.rebootUndo.length === 1 && count(a, "Reboot (required)") === 1, "the newest is undone, the other one waits")
                a.undoRebootChange()
            } else if (step === 8) {
                check(a.hudMode === "off" && !a.rebootUndo.length && !a.rebootModalVisible && !count(a, "Reboot (required)"), "all undone: no restart needed")
                a.currentTab = 6
                check(count(a, "Reboot") === 1, "manual Reboot remains available in Settings")
                a.currentTab = 0
                hud("cluster")
            } else if (step === 9) {
                a.rebootUndo = []; a.rebootModalVisible = false; hud("cluster")   // the page was opened again in the meantime
            } else if (step === 10) {
                check(a.rebootModalVisible && !count(a, "Undo change") && count(a, "Later") === 1, "nothing to go back to: no undo")
                get("/posts")
            } else if (step === 11) {
                check(posts.join("|").indexOf("/api/system/reboot") < 0, "no restart without a tap")
                Qt.quit()
            }
        }
    }
}
EOF2
show "Control, restart needed" 12
kill "$restart" 2>/dev/null || true
trap 'kill "$server" 2>/dev/null || true; rm -rf "$TMP"' EXIT
grep -q '^/api/autoheat/set extra=drv_t1=12,' "$TMP/posts" || fail "a temperature changed just before the page closed is lost"
grep -q '^/api/rclimate/set extra=min_min=7,' "$TMP/posts" || fail "a time changed just before the page closed is lost"
[ "$(grep -c autoheat "$TMP/posts")" = 2 ] || fail "temperatures saved more than once"

# ---- Control, auto-heat: temperatures that could not be saved. The backend answers as each step says ----
kill "$server" 2>/dev/null || true
cat > "$TMP/server2.py" <<'EOF2'
import json, os, sys, threading, time, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
car = {"drv_t1": 10, "drv": "off", "min_min": 20}; plan = []; posts = []; now = 0; most = 0; lock = threading.Lock()
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, b, code=200):
        try: self.send_response(code); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
        except OSError: pass        # the page did not wait
    def do_GET(self):
        if self.path == "/posts": return self.answer(json.dumps({"posts": posts, "most": most}).encode())
        if plan and plan[0] == "off": return self.answer(b"", 503)
        self.answer(json.dumps({"ok": True, "settings": {"lang": "en"}, "autoheat": {"drv": car["drv"], "drv_t1": car["drv_t1"]}, "rclimate": {"min_min": car["min_min"], "max_min": 60}}).encode())
    def do_POST(self):
        global plan, posts, now, most
        b = urllib.parse.unquote_plus(self.rfile.read(int(self.headers.get("Content-Length", 0))).decode())
        if self.path == "/plan": plan = b.split(); posts = []; most = 0; return self.answer(b"{}")
        v = dict(x.split("=") for x in b[6:].split(",") if "=" in x)
        with lock:
            how = plan.pop(0) if plan else "ok"; n = how not in ("hang", "late"); now += n; most = max(most, now)   # the page gives up on those two
            posts.append("t%s" % v["drv_t1"] if "drv_t1" in v else b[6:] or self.path)
        if how in ("ok", "slow", "late"): car.update((k, int(x) if x.isdigit() else x) for k, x in v.items())
        time.sleep({"slow": 1.2, "late": 4, "hang": 4, "slowfail": 1.2}.get(how, 0.1))
        with lock: now -= n
        if how == "500": return self.answer(b"", 500)
        if how == "bad": return self.answer(b"{\"ok\":tr")
        if how in ("fail", "slowfail"): return self.answer(b'{"ok":false,"message":"disk full"}')
        self.answer(json.dumps({"ok": True, "message": "saved " + posts[-1]}).encode())
s = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1] + ".new", "w") as f: f.write(str(s.server_port))
os.rename(sys.argv[1] + ".new", sys.argv[1])
threading.Timer(120, lambda: os._exit(0)).start()
s.serve_forever()
EOF2
rm -f "$TMP/port"; python3 "$TMP/server2.py" "$TMP/port" & server=$!
n=0; while [ ! -s "$TMP/port" ] && [ "$n" -lt 20 ]; do sleep 1; n=$((n + 1)); done
port=$(cat "$TMP/port")
# the same page with shorter waits: 2 s instead of 35 s for an answer, 0.6 s instead of 5 s before saving
sed -e "s|file:///rw_data|file://$TMP/rw_data|g" -e "s|127\.0\.0\.1:8787|127.0.0.1:$port|g" -e 's/|| 35000/|| 2000/' -e 's/(xhr, 35000,/(xhr, 2000,/' \
    -e '/id: ahSaveTimer/,/}/s/5000/600/' "$UI/IoniqControlApp.qml" > "$TMP/app/IoniqControlApp.qml"
sed "s|PORT|$port|" > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    id: top
    width: 1920; height: 720
    property var a: app.item
    property int n: 0
    property int waited: 0
    property bool ready: true
    property int closed: 0
    property int most: 0
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    Loader { id: app; source: "IoniqControlApp.qml" }
    Connections { target: app.item; onCloseRequested: closed += 1 }
    function http(method, path, body, cb) {
        var x = new XMLHttpRequest(); x.open(method, "http://127.0.0.1:PORT" + path)
        x.onreadystatechange = function() { if (x.readyState === 4) cb(x.responseText) }
        x.send(body)
    }
    // a finger on the button with this text
    function tap(o, text) {
        for (var i = 0; i < o.children.length; i++) {
            var c = o.children[i]
            if (!c.visible) continue
            if (c.text === text) for (var k = 0; k < o.children.length; k++)
                if (typeof o.children[k].containsMouse === "boolean") { o.children[k].clicked(null); return true }
            if (tap(c, text)) return true
        }
        return false
    }
    function warm(t) { a.adjustAhThreshold("drv_t1", t) }
    function idle() { return !a.busy && !a.ahThreshSaving && !a.rcDurSaving && !a.hudStepSaving && !a.statusInFlight }
    function failed(what, text) {
        return { plan: what, go: function() { warm(15); tap(a, "All Doors") }, end: idle, posts: "t15", name: what + ": no preset", see: function() {
            return a.toastIsError && a.toastText.indexOf(text) >= 0 && a.ahThreshDirty && a.ahDrvT1 === 15 && a.ahDrv === "off" } }
    }
    function again(what) {
        return { plan: "", go: function() { tap(a, "All Doors") }, end: idle, posts: "t15 preset=all_doors", name: "again after " + what, see: function() {
            return !a.toastIsError && !a.ahThreshDirty && a.ahDrvT1 === 15 } }
    }
    function late(ms) { return function() { return waited >= ms && idle() } }
    property var steps: [
        { plan: "", go: function() { a.currentTab = 1; warm(12); tap(a, "All Doors") }, end: idle, posts: "t12 preset=all_doors", name: "saved, then the preset",
          see: function() { return !a.toastIsError && a.toastText === "saved preset=all_doors" && !a.ahThreshDirty } },
        failed("fail", "disk full"), again("fail"), failed("500", "HTTP 500"), again("500"),
        failed("bad", "JSON"), again("bad"), failed("hang", "timed out"), again("hang"),
        { plan: "", go: function() { warm(11); warm(12); warm(13); warm(14) }, end: late(1200), posts: "t14", name: "quick changes are one save", see: function() { return !a.ahThreshDirty && a.ahDrvT1 === 14 } },
        { plan: "slow", go: function() { warm(15); a.flushAhThresholds(null); warm(16) }, end: late(2800), posts: "t15 t16", name: "a change during a save", see: function() { return !a.ahThreshDirty && a.ahDrvT1 === 16 } },
        { plan: "slow", go: function() { warm(15); a.flushAhThresholds(null); warm(17); tap(a, "All Doors") }, end: late(1500), posts: "t15 t17 preset=all_doors", name: "a preset waits for the newest value", see: function() { return !a.ahThreshDirty && a.ahDrvT1 === 17 } },
        { plan: "slowfail", go: function() { warm(15); a.flushAhThresholds(null); tap(a, "All Doors") }, end: late(1500), posts: "t15", name: "a preset during a save that fails", see: function() { return a.toastIsError && a.ahThreshDirty } },
        { plan: "slow", go: function() { tap(a, "All Doors"); tap(a, "All Doors"); tap(a, "Auto") }, end: late(1500), posts: "t15 preset=all_doors", name: "taps during a save", see: function() { return !a.ahThreshDirty } },
        { plan: "", go: function() { warm(12); tap(a, "Auto") }, end: idle, posts: "t12 drv=auto", name: "a zone", see: function() { return a.ahDrv === "auto" } },
        { plan: "fail", go: function() { warm(13); tap(a, "Off") }, end: idle, posts: "t13", name: "a zone, not saved", see: function() { return a.ahDrv === "auto" && a.toastIsError && a.ahDrvT1 === 13 } },
        { plan: "late slow", go: function() { warm(14); a.flushAhThresholds(null) }, end: late(3500), then: function() { warm(18); a.flushAhThresholds(null) }, posts: "t14", name: "no answer in time", see: function() { return a.toastIsError && a.ahThreshDirty } },
        { keep: true, end: function() { return waited >= 800 }, name: "the answer to the old save comes now", see: function() { return a.ahThreshDirty && a.ahThreshSaving && a.ahDrvT1 === 18 } },
        { keep: true, end: idle, posts: "t14 t18", name: "the new save", see: function() { return !a.ahThreshDirty && a.ahDrvT1 === 18 } },
        { plan: "fail", go: function() { warm(16); tap(a, "<  Home") }, end: idle, posts: "t16", name: "Home, not saved", see: function() { return closed === 0 && a.toastIsError && a.ahThreshDirty } },
        { plan: "", go: function() { tap(a, "<  Home") }, end: idle, posts: "", name: "Home again", see: function() { return closed === 1 } },
        { plan: "", go: function() { warm(17); tap(a, "<  Home") }, end: idle, posts: "t17", name: "Home, saved", see: function() { return closed === 2 } },
        { plan: "fail", go: function() { a.adjustRcDuration("min", 1); a.flushRcDuration(null) }, end: idle, posts: "*", name: "time of remote climate, not saved", see: function() { return a.toastIsError && a.rcDurDirty && a.rcMinMin !== 20 } },
        { plan: "", go: function() { a.flushRcDuration(null) }, end: idle, posts: "*", name: "time of remote climate, again", see: function() { return !a.toastIsError && !a.rcDurDirty && a.rcMinMin !== 20 } },
        { plan: "slow", go: function() { warm(14); a.flushAhThresholds(null) }, end: function() { return waited >= 300 }, then: function() { app.active = false }, name: "closing during a save", see: function() { return a.ahThreshSaving } },
        { keep: true, end: function() { return waited >= 1500 }, then: function() { app.active = true }, posts: "t14", name: "saved once", see: function() { return true } },
        { plan: "slow", end: function() { return waited >= 600 && a.backendOnline && idle() }, then: function() { warm(12); a.flushAhThresholds(null) }, name: "open again", see: function() { return a.ahDrvT1 === 14 } },
        // the older value has arrived before the newer one leaves: two requests sent at once may arrive in any order
        { keep: true, end: function() { return waited >= 300 }, then: function() { warm(13); app.active = false }, posts: "t12", name: "a save on its way", see: function() { return a.ahThreshSaving } },
        { keep: true, end: function() { return waited >= 1500 }, posts: "t12 t13", name: "closing with a newer value", overlap: true, see: function() { return true } },
        { plan: "off", go: function() { app.active = true }, end: function() { return waited >= 600 }, then: function() { warm(20); a.adjustRcDuration("min", 1); a.currentTab = 1; a.currentTab = 2 }, posts: "", name: "no backend yet", see: function() { return !a.ahThreshKnown } },
        { plan: "", go: function() { a.refreshStatus() }, end: function() { return waited >= 600 && idle() }, posts: "", name: "defaults are not saved over the values of the car", see: function() { return a.ahThreshKnown && a.rcDurKnown && !a.ahThreshDirty && !a.rcDurDirty && a.ahDrvT1 === 13 } },
        { plan: "fail fail", go: function() { a.currentTab = 1; a.adjustRcDuration("min", 1); a.flushRcDuration(null) }, end: idle, then: function() { closed = 0; warm(14); tap(a, "<  Home") }, posts: "*", name: "two kinds of values", see: function() { return a.rcDurFailed } },
        { keep: true, end: idle, posts: "*", name: "Home tries the newer one too", see: function() { return closed === 0 && a.ahThreshFailed } },
        { plan: "", go: function() { tap(a, "<  Home") }, end: idle, posts: "", name: "Home again, two kinds", see: function() { return closed === 1 } },
        { plan: "ok fail", go: function() { a.applyVentIgnMode("door") }, end: idle, posts: "t14 vent_ign=door", name: "ventilation mode, not saved", see: function() { return a.toastIsError && a.ahVentIgn === "off" } }
    ]
    Timer {
        interval: 50; repeat: true; running: true
        onTriggered: {
            if (!ready) return
            if (n === steps.length) { Qt.quit(); return }
            var s = steps[n]
            if (waited === 0 && n === 0 && !(a && a.backendOnline)) return
            if (waited === 0 && !s.started) {
                s.started = true
                if (!s.keep) { ready = false; http("POST", "/plan", s.plan, function() { if (s.go) s.go(); ready = true }) }
                waited = 1; return
            }
            waited += 50
            if (waited < 200 || (!s.end() && waited < 8000)) return
            ready = false
            http("GET", "/posts", null, function(t) {
                var r = JSON.parse(t), p = r.posts.join(" ")
                check((s.posts === undefined || s.posts === "*" || p === s.posts) && (s.overlap || r.most <= 1) && s.see(),
                      s.name + " [" + p + "] " + (a ? a.toastText + " dirty=" + a.ahThreshDirty + " t=" + a.ahDrvT1 : ""))
                if (s.then) s.then()
                waited = 0; n += 1; ready = true
            })
        }
    }
}
EOF2
show "Control, temperatures not saved" 35 85

# ---- the status bar: both buttons, in the colours of each theme, on electric and other cars ----
cat > "$M/ColorOverlay.qml" <<'EOF2'
import QtQuick 2.0
Item { property variant source; property color color: "black" }
EOF2
cat > "$M/AppStatusbarModel.qml" <<'EOF2'
pragma Singleton
import QtQuick 2.0
QtObject { property bool dayNightMode: true; property int getBuyer: 0 }
EOF2
# the car's own names start with capitals, which only a script may have here
{ printf '.pragma library\nvar STATUS_BAR_HEIGHT = 72\n'; n=10
  for c in Eco3DayNormal Eco3DayPress Eco3NightNormal Eco3NightPress NewDayNormal NewNightNormal NewGui4ThPress GenesisNormal; do
      echo "var TextColor$c = \"#1234$n\""; n=$((n + 1))
  done; } > "$M/sttbar.js"
printf 'ColorOverlay 1.0 ColorOverlay.qml\nsingleton AppStatusbarModel 1.0 AppStatusbarModel.qml\nSttBar_ConstantModel 1.0 sttbar.js\n' >> "$M/qmldir"
mkdir -p "$TMP/sbar"
python3 "$ROOT/ui/gen_bar_icons.py" "$UI/bar_precond.png" "$UI/bar_carplay.png" > "$TMP/log" 2>&1 || fail "pictures of the buttons"
cat > "$TMP/bar.qml" <<EOF2
import QtQuick 2.0
import Stock 1.0
Item {
    id: top
    width: 1920; height: 72
    property int step: 0
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function buttons() {	// what the patch added, from left to right
        var r = []
        for (var i = 0; i < bar.item.children.length; i++) if (bar.item.children[i].busy !== undefined) r.push(bar.item.children[i])
        return r.sort(function(a, b) { return a.x - b.x })
    }
    function apart(b) {	// none on top of another, of the date or of the icons on the right
        for (var i = 0; i < b.length; i++) if (b[i].x + b[i].width > (i + 1 < b.length ? b[i + 1].x : bar.item.rightX) || (i && b[i].x < bar.item.dateEnd)) return false
        return true
    }
    Loader { id: bar; source: "Bar.qml" }
    Timer {
        interval: 300; repeat: true; running: true
        onTriggered: {
            step = step + 1
            var want = WANT
            if (step === 1) {
                check(bar.status === Loader.Ready, "status bar loads")
                if (!bar.item) { Qt.quit(); return }
                var b = buttons()
                check(b.length === want && b[0].visible && b[0].height === 72, "all buttons are there")
                check(("" + b[0].children[0].source).indexOf("bar_") > 0 && b[0].children[0].status === Image.Ready, "the picture loads")
                check(("" + b[0].children[1].color).indexOf("#1234") === 0, "the colour is one of the theme")
                bar.item.voice = true
            } else if (step === 2) {
                var v = buttons()
                check(v.length === want && v[0].x >= bar.item.dateEnd && apart(v), "with the voice button they stand beside each other")
                v[0].children[2].clicked(null)
                check(v[0].busy, "a tap is taken")
                AppStatusbarModel.dayNightMode = false; AppStatusbarModel.getBuyer = 1
                check(("" + v[0].children[1].color).indexOf("#1234") === 0, "the colour at night")
                bar.item.blink.phase = 1
            } else if (step === 3) {
                check(bar.item.blink.running && buttons()[want - 1].opacity < 1, "the CarPlay button blinks while it opens")
                bar.item.blink.phase = 0
                check(!bar.item.blink.running && buttons()[want - 1].opacity === 1, "and stands still afterwards")
                Qt.quit()
            }
        }
    }
}
EOF2
for theme in Eco3Day NewDay Genesis; do
    # "date", "voiceBTN" and "rightList" with the spacing of the stock file: the patch counts these lines
    cat > "$TMP/sbar/main.qml" <<EOF2
import QtQuick 2.0
import Stock 1.0
Item {
    id: root
    width: 1920; height: 72
    property bool voice: false
    property real dateEnd: date.x + date.paintedWidth
    property real rightX: rightList.x
    property color stock: SttBar_ConstantModel.TextColor${theme}Normal
    Text {
        id:                     date
        x: 1200; text: "27 Dec"
    }
    Item { id: voiceBTN; visible: root.voice; width: 80; height: 72
        anchors.left: parent.left
        anchors.leftMargin:         ST_DEVICE_WIDTH !== 1920 ? 788 : 1116
    }
    Item { id: rightList; x: 1600; width: 300; height: 72 }
}
EOF2
    "$TMP/patcher" "$TMP/stock" "$TMP/out" "" "$TMP/sbar" "file://$UI" "$TMP/none" > "$TMP/log" 2>&1 || fail "$theme status bar: patcher"
    for bar in "Statusbar_main.qml 2" "Statusbar_main_noev.qml 1"; do
        rm -rf "$TMP/app"; mkdir -p "$TMP/app"; sed -e 's/ST_DEVICE_WIDTH/1920/g' -e 's/127\.0\.0\.1:8787/127.0.0.1:9/g' -e 's/^    property bool voice: false$/&; property var blink: iqBarOpening/' "$TMP/out/${bar% *}" > "$TMP/app/Bar.qml"
        sed "s/WANT/${bar#* }/" "$TMP/bar.qml" > "$TMP/app/main.qml"
        show "$theme ${bar% *}" 9
    done
done

# ---- AppNavi OpenSSL 1.1.x vs libssl.so.1.0.2 safety (addioCable#146): zero XHR inside AppNavi ----
rm -rf "$TMP/app"; mkdir -p "$TMP/app"
# On the car, ImageProviderID is an uppercase C++ QQmlContext property; QML property names must start lowercase,
# so map ImageProviderID -> testHostId in the test copies to exercise the exact iqBarSafeHost expression.
sed -e 's/ST_DEVICE_WIDTH/1920/g' -e 's/127\.0\.0\.1:8787/127.0.0.1:9/g' -e 's/ImageProviderID/testHostId/g' \
    -e 's/^    property bool voice: false$/&; property string testHostId: "appnavi"; property var pollTimer: iqBarOpeningTimer/' \
    "$TMP/out/Statusbar_main.qml" > "$TMP/app/BarNavi.qml"
sed -e 's/ST_DEVICE_WIDTH/1920/g' -e 's/127\.0\.0\.1:8787/127.0.0.1:9/g' -e 's/ImageProviderID/testHostId/g' \
    -e 's/^    property bool voice: false$/&; property string testHostId: "AppHomeScreen"; property var pollTimer: iqBarOpeningTimer/' \
    "$TMP/out/Statusbar_main.qml" > "$TMP/app/BarHome.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
Item {
    width: 1920; height: 72
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    function btns(root) {
        var r = []
        for (var i = 0; i < root.children.length; i++) if (root.children[i].busy !== undefined) r.push(root.children[i])
        return r
    }
    Loader { id: naviBar; source: "BarNavi.qml" }
    Loader { id: homeBar; source: "BarHome.qml" }
    Timer {
        interval: 300; repeat: false; running: true
        onTriggered: {
            check(naviBar.status === Loader.Ready && homeBar.status === Loader.Ready, "both host statusbars load")
            var nb = btns(naviBar.item)
            check(!naviBar.item.iqBarSafeHost, "AppNavi host marked unsafe for XHR")
            check(nb.length === 2 && !nb[0].visible && !nb[1].visible, "buttons hidden inside AppNavi")
            check(!naviBar.item.pollTimer.running, "opening poll timer stopped inside AppNavi")
            nb[0].children[2].clicked(null); nb[1].children[2].clicked(null)
            naviBar.item.pollTimer.triggered()
            check(!nb[0].busy && !nb[1].busy && naviBar.item.pollTimer.asked === null, "zero XHR inside AppNavi even if triggered")
            var hb = btns(homeBar.item)
            check(homeBar.item.iqBarSafeHost && hb[0].visible && hb[1].visible && homeBar.item.pollTimer.running, "AppHomeScreen host stays active")
            Qt.quit()
        }
    }
}
EOF2
show "Statusbar AppNavi XHR safety" 6

# ---- IoniqSplitPanel.qml hd=2 Next Stop & Just-in-Time Preconditioning Advisor (#59) ----
rm -rf "$TMP/app"; mkdir -p "$TMP/app/share/AW/qml"
cp "$ROOT"/ui/IoniqSplitPanel.qml "$TMP/app/share/AW/qml/"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
Item {
    width: 640; height: 720
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    Loader { id: split; source: "share/AW/qml/IoniqSplitPanel.qml" }
    Timer {
        interval: 300; repeat: false; running: true
        onTriggered: {
            check(split.status === Loader.Ready, "IoniqSplitPanel loads")
            var p = split.item
            // 1. @tacjazo's 60-min arrival with 17% BMS cutoff at ~45 min (9°C -> 30 min warm-up) -> "Start in 15 min" + "17% cutoff"
            var a1 = p.precondAdvice({ ns: 3600, nd: 90000, nchg: 1, nkw: 350, temp: 9, soc: 38.5, e: 28490, msoc: 17, tsoc: 80 }, false)
            check(a1.state === "wait" && a1.tStart === 15 && a1.title === "Start in 15 min" && a1.sub.indexOf("17% cutoff") === 0 && a1.saveMin >= 5, "60m / 17% cutoff -> Start in 15 min")
            // 2. 40-min arrival, 11°C (25 min warm-up), plenty of SoC -> "Start in 15 min" (no cutoff prefix)
            var a2 = p.precondAdvice({ ns: 2400, nd: 60000, nchg: 1, nkw: 250, temp: 11, soc: 65, e: 48100, msoc: 20, tsoc: 80 }, false)
            check(a2.state === "wait" && a2.tStart === 15 && a2.title === "Start in 15 min" && a2.sub.indexOf("cutoff") < 0, "40m / 11C -> Start in 15 min")
            // 3. 40-min arrival, 15°C (15 min warm-up), plenty of SoC -> "Start in 25 min"
            var a3 = p.precondAdvice({ ns: 2400, nd: 60000, nchg: 1, nkw: 250, temp: 15, soc: 65, e: 48100, msoc: 20, tsoc: 80 }, false)
            check(a3.state === "wait" && a3.tStart === 25 && a3.title === "Start in 25 min", "40m / 15C -> Start in 25 min")
            // 4. Warm battery >= 21°C -> "No preconditioning needed (22 °C)"
            var a4 = p.precondAdvice({ ns: 1800, temp: 22, soc: 50, msoc: 20 }, false)
            check(a4.state === "warm" && a4.title === "No preconditioning needed (22 °C)", "22C -> No preconditioning needed")
            // 5. Below BMS limit -> "Below 17% BMS limit"
            var a5 = p.precondAdvice({ ns: 1800, temp: 10, soc: 16, msoc: 17 }, false)
            check(a5.state === "lowsoc" && a5.title === "Below 17% BMS limit", "soc <= msoc -> Below 17% BMS limit")
            // 6. Active preconditioning -> countdown left
            var a6 = p.precondAdvice({ ns: 1200, temp: 14, soc: 45, msoc: 20, pcon: 1, pcel: 600 }, true)
            check(a6.state === "active" && a6.title === "Preconditioning active · 20 min left", "active -> 20 min left")
            // 7. ETA formatting >= 1h and < 1h
            check(p.etaText(4680) === "1h 18" && p.etaText(900) === "15" && p.etaText(undefined) === "--", "etaText formats >=1h, <1h, empty")
            // 8. Tap cycling hd 0 -> 1 -> 2 -> 0 + 1-tap togglePrecond button in hd=2
            p.hd = 0
            p.omTap(200, 200)
            var h1 = p.hd
            p.omTap(200, 220)
            var h2 = p.hd
            p.omTap(200, 300) // button area (y=300, area.y=45 -> y_rel=255 in [232, 302])
            var optOn = p.pcActive
            p.omTap(200, 100) // header area (y_rel=55 < 232) -> back to 0
            check(h1 === 1 && h2 === 2 && optOn === true && p.hd === 0, "omTap cycles 0->1->2->0 and toggles precond")
            Qt.quit()
        }
    }
}
EOF2
show "IoniqSplitPanel hd=2 advisor" 9

# ---- AppSetup Q_Appsetting_TopBar_New.qml shared SLI + FAW + HUD bridge (#96, #104) ----
rm -rf "$TMP/app"; mkdir -p "$TMP/app" "$TMP/sli_share/qml_eco3.0/components/mainComponents" "$TMP/sli_run" "$TMP/sli_base"
cat > "$TMP/app/AppSetting_Enum.js" <<'EOF2'
.pragma library
var E_DA_SPEED_LIMIT_ASSIST = 100;
var E_DA_DAW_GAZE_ON_THE_ROAD_WARING = 2;
var E_USM_SIG_CF_Hud_Brightness = 261;
var ENUM_2WAY_SENSOR_SUPPORT_ON = 7;
var ENUM_BRIGHTNESS_AUTO_MODE = 5;
EOF2
cat > "$TMP/sli_share/qml_eco3.0/components/mainComponents/Q_Appsetting_TopBar_New.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
import AppSetting_Enum 1.0
Item {
    id: rootTopBar
    width: 1920; height: 90
    property var fawBridge: ioniqFawBridge
    property var hudBridge: ioniqHudBridge
}
EOF2
cat > "$TMP/mock-mount" <<'EOF2'
#!/bin/sh
cp -f "$2" "$3"
EOF2
chmod 755 "$TMP/mock-mount"
IONIQAPP_BASE="$TMP/sli_base" IONIQAPP_RUNDIR="$TMP/sli_run" IONIQAPP_APPSETUP_SHARE="$TMP/sli_share" \
    IONIQAPP_MOUNT_CMD="$TMP/mock-mount" IONIQAPP_UMOUNT_CMD=true IONIQAPP_MOUNTS_FILE="$TMP/sli_mounts" \
    IONIQAPP_MOCK=1 IONIQAPP_ALLOW_MOCK_MOUNT=1 sh "$ROOT/backend/ioniq-sli.sh" faw_on >/dev/null 2>&1
IONIQAPP_BASE="$TMP/sli_base" IONIQAPP_RUNDIR="$TMP/sli_run" IONIQAPP_APPSETUP_SHARE="$TMP/sli_share" \
    IONIQAPP_MOUNT_CMD="$TMP/mock-mount" IONIQAPP_UMOUNT_CMD=true IONIQAPP_MOUNTS_FILE="$TMP/sli_mounts" \
    IONIQAPP_MOCK=1 sh "$ROOT/backend/ioniq-sli.sh" stop >/dev/null 2>&1 || true
printf '{"target":"disabled","mode":"off","fallback_off_on_3mode":true,"settle_ms":200,"max_retries":3,"retry_interval_ms":1500,"seq":0,"faw_off":true,"faw_seq":0,"hud_mode":"cluster","hud_offset":2,"hud_day":16,"hud_night":5,"hud_seq":0}\n' > "$TMP/sli_cfg.json"
sed -e "s|file:///run/ioniqapp/sli.json|file://$TMP/sli_cfg.json|g" \
    -e 's|import AppSetting_Enum 1\.0|import "AppSetting_Enum.js" as AppSetting_Enum|' \
    "$TMP/sli_share/qml_eco3.0/components/mainComponents/Q_Appsetting_TopBar_New.qml" > "$TMP/app/TopBar.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
Item {
    id: host
    width: 1920; height: 90
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    property int writes: 0
    property int hudWrites: 0
    property int step: 0
    property QtObject modelUsm: QtObject {
        property int usmSpeedLimit: -1
        property bool usmDASpeedLimitWarningSound: false
        property var listModelUsmDriveAssistSpeedLimit: []
        // Real AppSetup starts with bool false and hidden item BEFORE CAN 0x02E7 arrives!
        property bool usmGazeOnTheRoadWarning: false
        property var listModelUsmDriveAssistDAW: [{ idx: 2, itemVisible: false, itemEnabled: false }]
        property int usmDispCtrlBrightness: 10
        property bool hudEquipped: true
        property bool ignOn: true
        function _RUNTIME_MENU_VISIBLE(idx) { return idx === 261 ? hudEquipped : false }
        function isSettingTimerRunning() { return false }
        onUsmGazeOnTheRoadWarningChanged: {
            if (usmGazeOnTheRoadWarning === false) host.writes = host.writes + 1
        }
        onUsmDispCtrlBrightnessChanged: {
            host.hudWrites = host.hudWrites + 1
        }
    }
    Loader { id: bar1; source: "TopBar.qml" }
    Loader { id: bar2; active: false; source: "TopBar.qml" }
    Timer {
        interval: 450; repeat: true; running: true
        onTriggered: {
            host.step = host.step + 1
            if (host.step === 1) {
                check(bar1.status === Loader.Ready && bar1.item.fawBridge.fsmState === "WAIT_FEEDBACK", "Patched TopBar loads and waits for real CAN feedback on init")
                // CAN 0x02E7 arrives: FAW visible + enabled + ON -> bridge settles & writes false
                modelUsm.listModelUsmDriveAssistDAW = [{ idx: 2, itemVisible: true, itemEnabled: true }]
                modelUsm.usmGazeOnTheRoadWarning = true
            } else if (host.step === 3) {
                check(modelUsm.usmGazeOnTheRoadWarning === false && host.writes === 1 && bar1.item.fawBridge.fsmState === "DONE_CONFIRMED", "FAW auto-disabled and confirmed once")
                check(modelUsm.usmDispCtrlBrightness === 14, "HUD cluster mode applies lv(12)+offset(2)=14 on init")
                // Driver turns cluster dimmer to 19 -> clamp(19+2)=20
                AppSettingModel.modelDisplay.clusterIlluminationLv = 19
                // Driver manually turns FAW back ON mid-drive -> bridge MUST NOT override
                modelUsm.usmGazeOnTheRoadWarning = true
            } else if (host.step === 5) {
                check(modelUsm.usmGazeOnTheRoadWarning === true && host.writes === 1, "Manual mid-drive re-enable is respected")
                check(modelUsm.usmDispCtrlBrightness === 20, "HUD cluster mode clamps lv(19)+offset(2) to 20")
                // the car's own levels at night, from the table in #104: 1, 8, 12, 16 and 20
                var d = AppSettingModel.modelDisplay, b = bar1.item.hudBridge
                b.cfgHudOffset = 0
                d.lightSensordayNightMode = 2
                check([1, 8, 12, 16, 20].map(function(l) { d.clusterIlluminationLv = l; return b.computeTarget() }).join() === "1,4,7,13,20", "HUD cluster mode is gentler at night")
                d.lightSensordayNightMode = 1
                check([1, 8, 12, 16, 20].map(function(l) { d.clusterIlluminationLv = l; return b.computeTarget() }).join() === "1,8,12,16,20", "HUD cluster mode by day: the car's level")
                d.clusterIlluminationLv = 12
            } else if (host.step === 7) {
                check(modelUsm.usmDispCtrlBrightness === 14, "HUD by day: lv(12)+offset(2)")
                // with the dimmer 1-100: even steps at night, in manual and automatic mode; by day the level as before
                var e = AppSettingModel.modelDisplay, h = bar1.item.hudBridge
                e.isSupportLightSensorMode = 7
                e.lightSensordayNightMode = 2
                h.cfgHudOffset = 0
                e.clusterIlluminationLv = 20
                check([1, 10, 20, 47, 100].map(function(v) { e.brightnessSensorModeManualValue = v; return h.computeTarget() }).join() === "1,3,5,10,20", "HUD at night follows the dimmer 1-100 (manual)")
                e.isAutoBightnessSensorMode = 5
                e.brightnessSensorModeAutoValue = 47
                check(h.computeTarget() === 10, "HUD at night follows the dimmer 1-100 (automatic)")
                e.brightnessSensorModeAutoValue = 0
                check(h.computeTarget() === 20, "no valid dimmer value: the level")
                e.lightSensordayNightMode = 1
                e.brightnessSensorModeAutoValue = 47
                check(h.computeTarget() === 20, "by day the level, also with the dimmer 1-100")
                e.isSupportLightSensorMode = 0
                e.clusterIlluminationLv = 12
                e.lightSensordayNightMode = 2
            } else if (host.step === 9) {
                check(modelUsm.usmDispCtrlBrightness === 9, "HUD follows when it gets dark, without a touch of the dimmer: 7+offset(2)")
                AppSettingModel.modelDisplay.isSupportLightSensorMode = 7
                AppSettingModel.modelDisplay.brightnessSensorModeAutoValue = 58   // the level stays at 12: only the dimmer says so
            } else if (host.step === 11) {
                check(modelUsm.usmDispCtrlBrightness === 14, "HUD follows when only the dimmer 1-100 moves: 12+offset(2)")
                AppSettingModel.modelDisplay.isSupportLightSensorMode = 0
                AppSettingModel.modelDisplay.lightSensordayNightMode = 1
                // Switch HUD config to daynight and trigger night mode (lightSensordayNightMode = 2 -> Night)
                var x1 = new XMLHttpRequest(); x1.open("PUT", cfgFile, false); x1.send(cfgDayNight)
                AppSettingModel.modelDisplay.lightSensordayNightMode = 2
                // Ignition cycle 1 -> 0 -> 1 -> rearms and disables FAW again!
                modelUsm.ignOn = false
                modelUsm.ignOn = true
            } else if (host.step === 13) {
                check(modelUsm.usmGazeOnTheRoadWarning === false && host.writes === 2 && bar1.item.fawBridge.fsmState === "DONE_CONFIRMED", "Ignition cycle rearms and disables FAW again")
                check(modelUsm.usmDispCtrlBrightness === 5, "HUD daynight mode sets night level 5 when lightSensordayNightMode=2")
                // Unequipped car check (starts hidden on init -> stays WAIT_FEEDBACK; CAN feedback arrives hidden -> DONE_SKIPPED with zero extra writes)
                modelUsm.listModelUsmDriveAssistDAW = [{ idx: 2, itemVisible: false, itemEnabled: false }]
                modelUsm.usmGazeOnTheRoadWarning = true
                modelUsm.hudEquipped = false
                AppSettingModel.modelDisplay.lightSensordayNightMode = 1
                bar2.active = true
            } else if (host.step === 14) {
                modelUsm.listModelUsmDriveAssistDAW = [{ idx: 2, itemVisible: false, itemEnabled: false }]
            } else if (host.step === 16) {
                check(bar2.status === Loader.Ready && bar2.item.fawBridge.fsmState === "DONE_SKIPPED" && host.writes === 2, "Unequipped car skips with zero writes")
                check(modelUsm.usmDispCtrlBrightness === 5, "HUD unequipped car skips brightness write")
                modelUsm.listModelUsmDriveAssistDAW = [{ idx: 2, itemVisible: true, itemEnabled: true }]
            } else if (host.step === 18) {
                // switched off in IONIQ Tools while the bridge waits to write
                var x = new XMLHttpRequest(); x.open("PUT", cfgFile, false); x.send(cfgOff)
                bar1.item.fawBridge.fsmState = "WAIT_FEEDBACK"
                bar1.item.fawBridge.evaluate("test")
                check(bar1.item.fawBridge.fsmState === "SETTLING", "The bridge waits to write")
            } else if (host.step === 20) {
                check(modelUsm.usmGazeOnTheRoadWarning === true && host.writes === 2, "Switched off meanwhile: nothing is written")
                Qt.quit()
            }
        }
    }
}
EOF2
sed -i.bak "s|cfgFile|\"file://$TMP/sli_cfg.json\"|g; s|cfgOff|'{\"target\":\"disabled\",\"faw_off\":false,\"hud_mode\":\"off\",\"settle_ms\":200}'|; s|cfgDayNight|'{\"target\":\"disabled\",\"faw_off\":true,\"hud_mode\":\"daynight\",\"hud_offset\":0,\"hud_day\":16,\"hud_night\":5,\"hud_seq\":1,\"settle_ms\":200}'|" "$TMP/app/main.qml"
QML_XHR_ALLOW_FILE_WRITE=1; export QML_XHR_ALLOW_FILE_WRITE
show "TopBar FAW + HUD USM bridge" 20

# ---- AppSetup TopBar SLI bridge: staggered cold-boot population + no usmDASpeedLimitWarningSound write ----
rm -rf "$TMP/app"; mkdir -p "$TMP/app" "$TMP/sli_share2/qml_eco3.0/components/mainComponents" "$TMP/sli_run2" "$TMP/sli_base2"
cat > "$TMP/app/AppSetting_Enum.js" <<'EOF2'
.pragma library
var E_DA_SPEED_LIMIT_ASSIST = 100;
var E_DA_DAW_GAZE_ON_THE_ROAD_WARING = 2;
var E_USM_SIG_CF_Hud_Brightness = 261;
EOF2
cat > "$TMP/sli_share2/qml_eco3.0/components/mainComponents/Q_Appsetting_TopBar_New.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
import AppSetting_Enum 1.0
Item {
    id: rootTopBar
    width: 1920; height: 90
    property var sliBridge: ioniqSliBridge
}
EOF2
IONIQAPP_BASE="$TMP/sli_base2" IONIQAPP_RUNDIR="$TMP/sli_run2" IONIQAPP_APPSETUP_SHARE="$TMP/sli_share2" \
    IONIQAPP_MOUNT_CMD="$TMP/mock-mount" IONIQAPP_UMOUNT_CMD=true IONIQAPP_MOUNTS_FILE="$TMP/sli_mounts2" \
    IONIQAPP_MOCK=1 IONIQAPP_ALLOW_MOCK_MOUNT=1 sh "$ROOT/backend/ioniq-sli.sh" oem >/dev/null 2>&1
IONIQAPP_BASE="$TMP/sli_base2" IONIQAPP_RUNDIR="$TMP/sli_run2" IONIQAPP_APPSETUP_SHARE="$TMP/sli_share2" \
    IONIQAPP_MOUNT_CMD="$TMP/mock-mount" IONIQAPP_UMOUNT_CMD=true IONIQAPP_MOUNTS_FILE="$TMP/sli_mounts2" \
    IONIQAPP_MOCK=1 sh "$ROOT/backend/ioniq-sli.sh" stop >/dev/null 2>&1 || true
printf '{"target":"auto","mode":"oem","fallback_off_on_3mode":true,"settle_ms":200,"max_retries":3,"retry_interval_ms":1500,"seq":0,"faw_off":false,"faw_seq":0,"hud_mode":"off","hud_offset":0,"hud_day":16,"hud_night":6,"hud_seq":0}\n' > "$TMP/sli_cfg2.json"
sed -e "s|file:///run/ioniqapp/sli.json|file://$TMP/sli_cfg2.json|g" \
    -e 's|import AppSetting_Enum 1\.0|import "AppSetting_Enum.js" as AppSetting_Enum|' \
    "$TMP/sli_share2/qml_eco3.0/components/mainComponents/Q_Appsetting_TopBar_New.qml" > "$TMP/app/TopBar.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
Item {
    id: host
    width: 1920; height: 90
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    property int sliWrites: 0
    property int sndWrites: 0
    property int step: 0
    property QtObject modelUsm: QtObject {
        property int usmSpeedLimit: 1
        property bool usmDASpeedLimitWarningSound: true
        property var listModelUsmDriveAssistSpeedLimit: [
            { idx: 101, itemVisible: true, itemEnabled: true },
            { idx: 102, itemVisible: false, itemEnabled: false },
            { idx: 103, itemVisible: false, itemEnabled: false },
            { idx: 105, itemVisible: true, itemEnabled: true }
        ]
        property bool usmGazeOnTheRoadWarning: false
        property var listModelUsmDriveAssistDAW: []
        property int usmDispCtrlBrightness: 10
        property bool ignOn: true
        function _RUNTIME_MENU_VISIBLE(idx) { return false }
        function isSettingTimerRunning() { return false }
        onUsmSpeedLimitChanged: {
            if (usmSpeedLimit === 2 || usmSpeedLimit === 3) host.sliWrites = host.sliWrites + 1
        }
        onUsmDASpeedLimitWarningSoundChanged: { host.sndWrites = host.sndWrites + 1 }
    }
    Loader { id: bar; source: "TopBar.qml" }
    Timer {
        interval: 250; repeat: true; running: true
        onTriggered: {
            host.step = host.step + 1
            if (host.step === 1) {
                check(bar.status === Loader.Ready && bar.item.sliBridge.fsmState === "WAIT_FEEDBACK", "Staggered cold boot stays WAIT_FEEDBACK when only Warning(1) is ready")
                // 250 ms later, Info(2) arrives from CAN -> transitions synchronously to SETTLING
                modelUsm.listModelUsmDriveAssistSpeedLimit = [
                    { idx: 101, itemVisible: true, itemEnabled: true },
                    { idx: 102, itemVisible: true, itemEnabled: true },
                    { idx: 103, itemVisible: true, itemEnabled: true },
                    { idx: 105, itemVisible: true, itemEnabled: true }
                ]
                check(bar.item.sliBridge.fsmState === "SETTLING", "SLI transitions to SETTLING once Info(2) becomes ready")
            } else if (host.step === 3) {
                check(modelUsm.usmSpeedLimit === 2 && host.sliWrites === 1 && bar.item.sliBridge.fsmState === "DONE_CONFIRMED", "SLI writes Info(2) and confirms")
                check(modelUsm.usmDASpeedLimitWarningSound === true && host.sndWrites === 0, "Never writes broken usmDASpeedLimitWarningSound / idx+5")
                // Manual driver override later in drive must NOT be fought
                modelUsm.usmSpeedLimit = 1
            } else if (host.step === 5) {
                check(modelUsm.usmSpeedLimit === 1 && host.sliWrites === 1 && bar.item.sliBridge.fsmState === "DONE_CONFIRMED", "Manual override after DONE_CONFIRMED is respected")
                // Simulate prior DONE_SKIPPED(target_option_unavailable) recovering when 3-option Off(3) arrives
                bar.item.sliBridge.fsmState = "DONE_SKIPPED"
                bar.item.sliBridge.skipReason = "target_option_unavailable"
                modelUsm.listModelUsmDriveAssistSpeedLimit = [
                    { idx: 101, itemVisible: true, itemEnabled: true },
                    { idx: 103, itemVisible: true, itemEnabled: true }
                ]
            } else if (host.step === 7) {
                check(modelUsm.usmSpeedLimit === 3 && host.sliWrites === 2 && bar.item.sliBridge.fsmState === "DONE_CONFIRMED", "DONE_SKIPPED(target_option_unavailable) recovers and writes Off(3)")
                Qt.quit()
            }
        }
    }
}
EOF2
show "TopBar SLI staggered cold-boot bridge" 6

# ---- AppSetup TopBar LKA bridge (#116): Layout A (staggered + m_settingTimer contention) & Layout B (GSR2 bool + inhibit guard) ----
rm -rf "$TMP/app"; mkdir -p "$TMP/app" "$TMP/sli_share3/qml_eco3.0/components/mainComponents" "$TMP/sli_run3" "$TMP/sli_base3"
cat > "$TMP/app/AppSetting_Enum.js" <<'EOF2'
.pragma library
var E_DA_SPEED_LIMIT_ASSIST = 100;
var E_DA_DAW_GAZE_ON_THE_ROAD_WARING = 2;
var E_DA_DS_LANE_SAFETY = 4;
var E_USM_SIG_CF_Hud_Brightness = 261;
EOF2
cat > "$TMP/sli_share3/qml_eco3.0/components/mainComponents/Q_Appsetting_TopBar_New.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
import AppSetting_Enum 1.0
Item {
    id: rootTopBar
    width: 1920; height: 90
    property var sliBridge: ioniqSliBridge
    property var fawBridge: ioniqFawBridge
    property var lkaBridge: ioniqLkaBridge
}
EOF2
IONIQAPP_BASE="$TMP/sli_base3" IONIQAPP_RUNDIR="$TMP/sli_run3" IONIQAPP_APPSETUP_SHARE="$TMP/sli_share3" \
    IONIQAPP_MOUNT_CMD="$TMP/mock-mount" IONIQAPP_UMOUNT_CMD=true IONIQAPP_MOUNTS_FILE="$TMP/sli_mounts3" \
    IONIQAPP_MOCK=1 IONIQAPP_ALLOW_MOCK_MOUNT=1 sh "$ROOT/backend/ioniq-sli.sh" lka_config warn >/dev/null 2>&1
IONIQAPP_BASE="$TMP/sli_base3" IONIQAPP_RUNDIR="$TMP/sli_run3" IONIQAPP_APPSETUP_SHARE="$TMP/sli_share3" \
    IONIQAPP_MOUNT_CMD="$TMP/mock-mount" IONIQAPP_UMOUNT_CMD=true IONIQAPP_MOUNTS_FILE="$TMP/sli_mounts3" \
    IONIQAPP_MOCK=1 sh "$ROOT/backend/ioniq-sli.sh" stop >/dev/null 2>&1 || true
printf '{"target":"auto","mode":"oem","fallback_off_on_3mode":true,"settle_ms":200,"lka_settle_ms":250,"max_retries":3,"retry_interval_ms":1500,"seq":0,"faw_off":true,"faw_seq":0,"lka_mode":"warn","lka_seq":0,"hud_mode":"off","hud_offset":0,"hud_day":16,"hud_night":6,"hud_seq":0}\n' > "$TMP/sli_cfg3.json"
sed -e "s|file:///run/ioniqapp/sli.json|file://$TMP/sli_cfg3.json|g" \
    -e 's|import AppSetting_Enum 1\.0|import "AppSetting_Enum.js" as AppSetting_Enum|' \
    "$TMP/sli_share3/qml_eco3.0/components/mainComponents/Q_Appsetting_TopBar_New.qml" > "$TMP/app/TopBar.qml"
cat > "$TMP/app/main.qml" <<'EOF2'
import QtQuick 2.0
import Stock 1.0
Item {
    id: host
    width: 1920; height: 90
    function check(ok, what) { console.log((ok ? "CHECK ok " : "CHECK bad ") + what) }
    property int multiWrites: 0
    property int gsr2Writes: 0
    property int busyPolls: 0
    property bool timerBusy: true
    property int step: 0
    property QtObject modelUsm: QtObject {
        property int usmSpeedLimit: 1
        property bool usmDASpeedLimitWarningSound: false
        property var listModelUsmDriveAssistSpeedLimit: [
            { idx: 101, itemVisible: true, itemEnabled: true },
            { idx: 102, itemVisible: true, itemEnabled: true }
        ]
        property bool usmGazeOnTheRoadWarning: true
        property var listModelUsmDriveAssistDAW: [{ idx: 2, itemVisible: true, itemEnabled: true }]
        property int usmDALaneSafety: 1
        property var listModelUsmDriveAssistLaneSafety: [
            { idx: 1, itemVisible: true, itemEnabled: true },
            { idx: 2, itemVisible: false, itemEnabled: false },
            { idx: 3, itemVisible: false, itemEnabled: false }
        ]
        property bool usmDADSLaneSafety: false
        property var listModelUsmDriveAssistDrivingSafety: []
        property int usmADASInhbtOffDispSta: 0
        property int usmDispCtrlBrightness: 10
        property bool ignOn: true
        function _RUNTIME_MENU_VISIBLE(idx) { return false }
        function isSettingTimerRunning() {
            if (host.timerBusy) { host.busyPolls = host.busyPolls + 1; return true }
            return false
        }
        onUsmDALaneSafetyChanged: {
            if (usmDALaneSafety === 2 || usmDALaneSafety === 3) host.multiWrites = host.multiWrites + 1
        }
        onUsmDADSLaneSafetyChanged: {
            if (usmDADSLaneSafety === false) host.gsr2Writes = host.gsr2Writes + 1
        }
    }
    Loader { id: barMulti; source: "TopBar.qml" }
    Loader { id: barGsr2; active: false; source: "TopBar.qml" }
    Timer {
        interval: 350; repeat: true; running: true
        onTriggered: {
            host.step = host.step + 1
            if (host.step === 1) {
                check(barMulti.status === Loader.Ready && barMulti.item.lkaBridge.fsmState === "WAIT_FEEDBACK", "Layout A staggered cold boot waits until LDW(2) is ready")
                modelUsm.listModelUsmDriveAssistLaneSafety = [
                    { idx: 1, itemVisible: true, itemEnabled: true },
                    { idx: 2, itemVisible: true, itemEnabled: true },
                    { idx: 3, itemVisible: true, itemEnabled: true }
                ]
                check(barMulti.item.lkaBridge.fsmState === "SETTLING", "Layout A arms SETTLING once LDW(2) becomes ready")
            } else if (host.step === 3) {
                // While timerBusy is true, LKA must defer via busyRetries without consuming write attempts!
                check(host.multiWrites === 0 && barMulti.item.lkaBridge.attempts === 0 && host.busyPolls > 0, "m_settingTimer contention defers without burning write attempts")
                host.timerBusy = false
            } else if (host.step === 6) {
                check(modelUsm.usmDALaneSafety === 2 && host.multiWrites === 1 && barMulti.item.lkaBridge.fsmState === "DONE_CONFIRMED", "Layout A writes LDW(2) once m_settingTimer clears and confirms")
                // Manual steering-wheel press back to LKA(1) must not be overridden
                modelUsm.usmDALaneSafety = 1
            } else if (host.step === 8) {
                check(modelUsm.usmDALaneSafety === 1 && host.multiWrites === 1, "Layout A respects manual override after DONE_CONFIRMED")
                // Switch mock to Layout B (GSR2 2-state bool) + driving inhibit = 2 (moving)
                modelUsm.usmDALaneSafety = -1
                modelUsm.listModelUsmDriveAssistLaneSafety = []
                modelUsm.listModelUsmDriveAssistDrivingSafety = [{ idx: 4, itemVisible: true, itemEnabled: true }]
                modelUsm.usmDADSLaneSafety = false
                modelUsm.usmADASInhbtOffDispSta = 2
                barGsr2.active = true
            } else if (host.step === 9) {
                check(barGsr2.status === Loader.Ready && barGsr2.item.lkaBridge.fsmState === "WAIT_FEEDBACK", "Layout B does not falsely confirm bool false on init")
                // CAN arrives with Lane Safety ON while moving (inhibit=2) -> MUST NOT write!
                modelUsm.usmDADSLaneSafety = true
            } else if (host.step === 11) {
                check(modelUsm.usmDADSLaneSafety === true && host.gsr2Writes === 0, "Layout B driving inhibit guard (usmADASInhbtOffDispSta=2) blocks write")
                // Vehicle stops (inhibit=0) -> bridge arms and disables GSR2 Lane Safety
                modelUsm.usmADASInhbtOffDispSta = 0
            } else if (host.step === 13) {
                check(modelUsm.usmDADSLaneSafety === false && host.gsr2Writes === 1 && barGsr2.item.lkaBridge.fsmState === "DONE_CONFIRMED", "Layout B writes false once parked and confirms")
                Qt.quit()
            }
        }
    }
}
EOF2
show "TopBar LKA multi + GSR2 bridge" 8
echo "qml-load.sh: ALL PASS ($QML)"
