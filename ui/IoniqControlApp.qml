import QtQuick 2.3
import HMIEVENTS 1.0
import "I18n.js" as I18n
import "Vehicle.js" as Vehicle
import "Theme.js" as Theme

/*
 * IoniqControlApp.qml - Native OOTB Hyundai Gen5W eco3.0 styled app (1920x720, Qt 5.4).
 * Matches Hyundai's stock Settings/EV design language:
 *   - Auto-adapts live to Day (#GUI_DAY) and Night (#GUI_NIGHT) themes
 *   - Uses genuine Hyundai fonts (HKMC_FONT_R / HKMC_FONT_B) and OEM beep feedback
 *   - Authentic 90px OEM Title Bar + 380px Left Category Rail + Split Settings View
 *   - Built-in Settings tab with persistent language switch (see I18n.js) (English default)
 * Pure QtQuick 2.3 + ES5 JavaScript.
 */
Rectangle {
    id: appRoot
    width: 1920
    height: 720

    // Live Day / Night detection straight from AppHomeModel
    property bool isDay: (typeof AppHomeModel !== "undefined" && AppHomeModel.dayLightSuffix === "#GUI_DAY")

    // UI language code, persisted in /rw_data/ioniqapp/settings.conf (English default).
    // Translations live in lang_<code>.js; see I18n.js.
    property string langMode: "auto"
    property string detectedLang: "en"
    property string appLang: "en"
    // tr("English text with %1", value): English is the lookup key and the fallback
    function tr(text) {
        return I18n.translate(appLang, text, Array.prototype.slice.call(arguments, 1));
    }

    // Automatic & manually overridable vehicle brand/theme (Hyundai Day/Night, Kia Eco Blue, Kia Neon Dark).
    // Precedence: manual brandMode override -> cached detectedBrand -> initialBrand (seeded by Home).
    property string initialBrand: "hyundai"
    property string brandMode: "auto"
    property string detectedBrand: ""
    property string activeBrand: (brandMode === "kia" || brandMode === "kia_blue" || brandMode === "hyundai")
                                 ? brandMode
                                 : (detectedBrand.length ? detectedBrand : initialBrand)
    property bool isKia: activeBrand === "kia" || activeBrand === "kia_blue"
    property bool isKiaBlue: activeBrand === "kia_blue"
    property string brandAppName: isKia ? "Kia Control"
                                   : Vehicle.launchArg(Qt.application.arguments, "gui") === "1" ? "Hyundai Control" : "IONIQ Control"
    property string brandName: isKia ? "Kia" : "Hyundai"
    property string brandConnect: isKia ? "Kia Connect" : "Bluelink"

    // Centralized Hyundai/Kia color tokens (edit ui/Theme.js to retheme all QML surfaces).
    property var th: Theme.palette(activeBrand, isDay)
    property string cBg:            th.bg
    property string cTitleBg:       th.titleBg
    property string cRailBg:        th.railBg
    property string cRailActiveBg:  th.railActiveBg
    property string cRowPressed:    th.rowPressed
    property string cCardBg:        th.cardBg
    property string cDivider:       th.divider
    property string cDividerStrong: th.dividerStrong
    property string cBtnBg:         th.btnBg
    property string cBtnBorder:     th.btnBorder
    property string cBtnPressed:    th.btnPressed
    property string cText:          th.text
    property string cTextStrong:    th.textStrong
    property string cTextSub:       th.textSub
    property string cAccent:        th.accent
    property string cAccentPressed: th.accentPressed
    property string cTeal:          th.teal
    property string cWarn:          th.warn
    property string cWarnBg:        th.warnBg
    property string cDanger:        th.danger
    property string cSwitchOff:     th.switchOff
    property string cToastBg:       th.toastBg
    property string cToastErrBg:    th.toastErrBg

    color: cBg

    signal closeRequested()

    property string apiBase: "http://127.0.0.1:8787"
    property int currentTab: 0          // 0=CarPlay&SSH, 1=Climate, 2=Vehicle, 3=Wi-Fi Details, 4=Wi-Fi Networks, 5=Tools&Logs, 6=Settings
    property int climateSubTab: 0       // 0=Ignition & °C, 1=Bluelink Climate
    property string helpTopic: ""
    onCurrentTabChanged: {
        helpTopic = "";
        drivesOpen = false;
        ddOpen = false;
        if (ahThreshDirty) flushAhThresholds(null);
        if (rcDurDirty) flushRcDuration(null);
    }
    onClimateSubTabChanged: {
        helpTopic = "";
    }
    property bool backendOnline: false
    property bool initialLoadPending: true
    property bool mockMode: false
    property bool busy: false
    property string busyLabel: ""
    property string toastText: ""
    property bool toastIsError: false

    // Live state populated from GET /api/status
    property bool cpInstalled: false
    property bool cpAutostart: false
    property bool cpStartStopped: false     // on, but addioCable gave up after failed starts
    property bool cpShimLoaded: true
    property bool cpIap2bt: false
    property bool cpApActive: false
    property bool cpStarting: false
    property bool cpWiredboot: false
    property bool cpHudshimLoaded: false
    property bool cpHudshimActive: false
    property bool cpHudshimEnabled: true
    property string cpApSsid: "IONIQ6-CarPlay"
    property bool cpRebootPending: false
    property bool cpWaitingAdapter: false
    property string cpEvSoc: ""
    property string cpWirelessMode: "both"
    property string cpModeArmed: ""     // a mode that leaves one kind of phone out waits for a second tap
    property string cpEvPack: "auto"
    property string cpEvPlug: "auto"
    property string cpUltraMode: "off"
    property string cpUltraStyle: "classic"
    property bool cpUltraReady: true
    property string cpRadioMode: "off"
    property bool cpRadioReady: false
    property bool cpSplitScreen: false
    property string cpDockMode: "auto"
    property string cpCornersMode: "rounded"
    property string cpThemeMode: "vehicle"
    property string cpHotspotMode: ""       // empty: an older backend, nothing is offered
    property string cpScale: ""             // the same; also empty with an addioCable that cannot do it
    property string cpScaleUltra: ""
    property bool sshRunning: false
    property int sshPort: 2222
    property bool sshBinPresent: true
    property string sshIp: ""
    property string sshCmd: ""

    property bool confirmSkipEnabled: false
    property bool confirmSkipBound: false
    property bool autoProjEnabled: false
    property bool autoProjWatcher: false
    property bool fastBootEnabled: false
    property bool fastBootActive: false

    // Tier 1 + Tier 2 vehicle, OTA, star key, remote climate, statusbar, CAN & logs state
    property bool precondRunning: false
    property bool precondAuto: false
    property int precondMinSoc: 20
    property int precondMaxMin: 30
    property int precondElapsed: 0
    property int precondMax: 1800
    property bool otaEnabled: false
    property bool otaWatcher: false
    property string otaClientState: "unknown"
    property string otaLastCheck: "none"
    property string starKeyMode: "off"
    property bool starKeyToggle: false
    property string wheelKeyMode: "off"
    property string mapKeyMode: "off"
    property string navKeyMode: "off"
    property string mediaKeyMode: "off"
    property string modeKeyMode: "off"
    property bool starKeyWatcher: false
    property bool swrcSwap: false
    property bool hudshimActive: false
    property bool dualNavEnabled: false
    property bool mutePause: false
    property bool tbtOnboard: false
    property int aaDpi: 0
    property string sliMode: "off"
    property bool sliWatcher: false
    property string sliLastEvent: "none"
    property bool sliThreeMode: false
    property bool camNavEnabled: false
    property bool camNavWatcher: false
    property string selfotaState: "idle"
    property string selfotaCurrent: "unknown"
    property string selfotaLatest: ""
    property string selfotaDetail: ""
    property bool selfotaAuto: false
    property bool selfotaWaiting: false
    property int selfotaWaits: 0
    function sfStartWaiting() {
        selfotaWaiting = true;
        selfotaWaits = 0;
    }
    function selfotaStateSettled() {
        return selfotaState === "idle" || selfotaState === "available" || selfotaState === "ready"
            || selfotaState === "up_to_date" || selfotaState === "no_internet"
            || selfotaState === "error" || selfotaState === "installed";
    }
    Timer {
        id: selfotaPollTimer
        interval: 3000
        repeat: true
        running: appRoot.visible && appRoot.currentTab === 6 && appRoot.selfotaWaiting
        onTriggered: {
            selfotaWaits += 1;
            if (selfotaStateSettled() || selfotaWaits > 40) {
                selfotaWaiting = false;
                selfotaWaits = 0;
                return;
            }
            if (!busy && !kbVisible) fetchStatus(false);
        }
    }
    property bool fawEnabled: false
    property string fawLastEvent: "none"
    property string lkaMode: "off"
    property string lkaLastEvent: "none"
    property string hudMode: "off"
    property int hudOffset: 0
    property int hudDay: 16
    property int hudNight: 6
    property string hudLastEvent: "none"
    property bool ahEnabled: false
    property bool ahWatcher: false
    property string ahDrv: "off"
    property string ahWheel: "off"
    property string ahPas: "off"
    property string ahRl: "off"
    property string ahRr: "off"
    property string ahDriverOnly: "off"
    property int ahTLvl1: 10
    property int ahTLvl2: 5
    property int ahTLvl3: 0
    property int ahTWheel: 10
    property int ahDrvT1: 10
    property int ahDrvT2: 5
    property int ahDrvT3: 0
    property int ahPasT1: 10
    property int ahPasT2: 5
    property int ahPasT3: 0
    property int ahRlT1: 10
    property int ahRlT2: 5
    property int ahRlT3: 0
    property int ahRrT1: 10
    property int ahRrT2: 5
    property int ahRrT3: 0
    property string ahVentIgn: "off"
    property int ahVentT1: 22
    property int ahVentT2: 26
    property int ahVentT3: 30
    property string ahThreshZone: "all"
    property bool ahThreshUserPicked: false
    property bool ahThreshDirty: false
    property bool ahThreshSaving: false
    property bool ahThreshKnown: false      // the car's values were read: before, the page only has defaults
    property bool ahThreshFailed: false     // the last try to save them did not work
    property int ahThreshEditGen: 0
    property bool ahSeatsUniform: (ahDrvT1 === ahPasT1 && ahDrvT1 === ahRlT1 && ahDrvT1 === ahRrT1 &&
                                   ahDrvT2 === ahPasT2 &&
                                   ahDrvT3 === ahPasT3 && ahDrvT3 === ahRlT3 && ahDrvT3 === ahRrT3)
    property int ahMaxActiveT1: {
        var m = -99;
        if (ahDrv !== "off" && ahDrvT1 > m) m = ahDrvT1;
        if (ahPas !== "off" && ahPasT1 > m) m = ahPasT1;
        if (ahRl !== "off" && ahRlT1 > m) m = ahRlT1;
        if (ahRr !== "off" && ahRrT1 > m) m = ahRrT1;
        if (ahWheel !== "off" && ahTWheel > m) m = ahTWheel;
        return (m > -99) ? m : ahDrvT1;
    }
    property string ahLastEvent: "none"
    property string rcSeats: "off"
    property string rcSeatsVent: "off"
    property string rcVentOnly: "off"
    property string rcRecirc: "stock"
    property int rcMinMin: 15
    property int rcMaxMin: 15
    property var rcDurationSteps: [15, 30, 45, 60, 75, 90, 120, 150, 180, 210, 240, 270, 300, 360, 420, 480, 540, 600, 660, 720, 900, 1080, 1260, 1440]
    property bool rcDurDirty: false
    property bool rcDurSaving: false
    property bool rcDurKnown: false
    property bool rcDurFailed: false
    property bool closeTried: false         // Home was tapped, and nothing was changed since
    property int rcDurEditGen: 0
    property string rcExtend: "0"
    property bool rcLogEnabled: false
    property bool rcWatcher: false
    property bool statusBarEnabled: true
    property bool statusBarBound: false
    property bool evPanelEnabled: true
    property bool evPanelBound: false
    property string evPanelSlot: "electricity"
    property int evPanelHero: 0
    // The same for cars that are not electric, and km to the next service (null = not known yet)
    property string fuelPanelSlot: "off"
    property bool fuelPanelBound: false
    property string serviceKm: "off"
    property bool drivesRecord: false
    property var serviceLeft: null
    property bool drivesOpen: false
    property bool drivesShown: drivesOpen && !evFeatures
    property var driveRows: []          // from /api/drives/list, newest first
    property string drivesState: ""     // "loading" | "error" | ""
    // Drive data (beta). ddKnown stays false with an older backend, which hides the row
    property bool ddKnown: false
    property bool ddOn: false
    property bool ddFuel: false         // a petrol car, the only kind with a known fuel signal
    property bool ddOpen: false
    property var ddLive: ({})           // the values; one that is not known is missing
    property bool ddFresh: false        // the car sends right now
    property int ddCount: 0             // answers with fresh values since the page was opened
    property bool ddAsked: false
    property var ddDigits: [0, 0, 0, 0, 0]      // price of a litre: 006.49
    property string ddCur: ""
    property bool ddPriceEdited: false
    property var ddCurs: ["EUR", "PLN", "GBP", "CZK", "SEK", "NOK", "DKK", "CHF", "HUF", "RON", "TRY", "USD"]
    property bool canLogRunning: false
    property string canLogFile: ""
    property int canLogLines: 0
    property real canLogSize: 0
    property bool radioLogRunning: false
    property string radioLogFile: ""
    property real radioLogSize: 0
    property string bootLogoPreset: "stock"
    property bool bootLogoMounted: false
    property real bootLogoCachedBytes: 0
    property string bootLogoUsbMp4: ""
    property var bootLogoPresets: [
        { id: "stock",      label: "Stock — Hyundai E New",  sub: "hyundaiENew.mp4" },
        { id: "hyundaiN",   label: "Hyundai N",              sub: "hyundaiN.mp4" },
        { id: "hyundaiE",   label: "Hyundai E (Classic)",    sub: "hyundaiE.mp4" },
        { id: "hyundaiNew", label: "Hyundai New",            sub: "hyundaiNew.mp4" },
        { id: "genesis",    label: "Genesis",                sub: "genesis.mp4" },
        { id: "genesisN",   label: "Genesis N",              sub: "genesisN.mp4" },
        { id: "kiaN",       label: "Kia N",                  sub: "kiaN.mp4" },
        { id: "kiaE",       label: "Kia EV",                 sub: "kiaE.mp4" },
        { id: "usb",        label: "USB Custom (.mp4)",      sub: "/media/usb/*.mp4" }
    ]

    // Tools & Logs sub-tab state
    property int toolsSubTab: 0         // 0=Logs&Export, 1=CAN Logger, 2=Run from USB, 3=Boot Logo, 4=Profile Pictures
    property var avatarSlots: []
    property bool avatarAvailable: true
    property string avatarDir: ""
    property int avatarRev: 0
    property string selectedLogKey: ""
    property string selectedLogName: ""
    property string selectedLogContent: ""
    property bool selectedLogTruncated: false
    property bool logLoading: false
    property string canPreviewText: ""
    property string selectedUsbPath: ""
    property string selectedUsbName: ""
    property string selectedUsbMount: ""
    property real selectedUsbSize: 0
    property string usbRunOutput: ""

    FontLoader { id: monoFont; source: "file:///usr/share/fonts/ttf/LiberationMono-Regular.ttf" }

    property bool wifiHasRadio: true
    property bool wifiHasHw: true
    property string wifiIface: "wlan0"
    property string wifiMode: "disconnected"
    property bool wifiConnected: false
    property string wifiSsid: ""
    property string wifiBssid: ""
    property string wifiIpv4: ""
    property string wifiIpv6: ""
    property string wifiMac: ""
    property int wifiFreq: 0
    property int wifiChannel: 0
    property int wifiSignal: 0
    property int wifiBars: 0
    property string wifiWpaState: ""
    property string wifiSecurity: ""
    property string wifiGateway: ""
    property int wifiApClients: 0
    property real wifiRxBytes: 0
    property real wifiTxBytes: 0

    property int sysUptime: 0
    property string sysHostname: "Gen5W"
    property string sysFwVersion: ""
    property string sysAppVersion: ""
    // Electric-only rows show when true; the backend adds the owner's choice from Settings -> Vehicle Type
    property bool evFeatures: Vehicle.isElectric(Qt.application.arguments)
    property bool smallScreen: Vehicle.isSmallScreen(Qt.application.arguments)
    function fs(px) { return Vehicle.fontSize(px, smallScreen); }
    property string vehicleSetting: "auto"
    property string vehicleType: "unknown"
    property string sysCarType: ""
    property string sysLcdType: ""

    property bool scanInProgress: false
    property bool scanApBlocked: false
    property bool showSavedOnly: false
    property int savedVersion: 0
    property var savedLookup: ({})
    property bool kbVisible: false
    property string kbFlow: ""
    property string pendingSsid: ""
    property bool rebootModalVisible: false
    property var rebootUndo: []   // settings that wait for a restart, newest last: { name, label, path, body }, body "" = no way back
    property bool rebootNeeded: cpRebootPending || rebootUndo.length > 0
    property bool drivesModalVisible: false
    property bool ultraModalVisible: false

    ListModel { id: scanModel }
    ListModel { id: savedModel }
    ListModel { id: logsModel }
    ListModel { id: usbFilesModel }

    // Block clicks from falling through to Home grid underneath
    MouseArea {
        anchors.fill: parent
        onClicked: {}
    }

    function playBeep() {
        if (typeof QML_Handler !== "undefined") {
            QML_Handler.qmlSendEvtKey(HMIEVENTS.EVT_HOME_SOUND_BEEP_PLAY);
        }
    }

    function showToast(msg, isErr) {
        toastText = msg || "";
        toastIsError = !!isErr;
        toastTimer.restart();
    }

    function formatBytes(b) {
        if (!b || b <= 0) return "0 B";
        if (b < 1024) return Math.round(b) + " B";
        if (b < 1048576) return (b / 1024).toFixed(1) + " KB";
        if (b < 1073741824) return (b / 1048576).toFixed(1) + " MB";
        return (b / 1073741824).toFixed(2) + " GB";
    }

    function formatUptime(sec) {
        if (!sec || sec <= 0) return "-";
        var h = Math.floor(sec / 3600);
        var m = Math.floor((sec % 3600) / 60);
        var s = Math.floor(sec % 60);
        if (h > 0) return h + "h " + m + "m";
        if (m > 0) return m + "m " + s + "s";
        return s + "s";
    }

    function isNetworkSaved(ssid) {
        var _v = savedVersion; // reactive dependency
        return !!(ssid && savedLookup && savedLookup[ssid]);
    }

    function wifiModeLabel() {
        if (!wifiHasRadio || wifiMode === "no_radio") return tr("No Wi-Fi radio");
        if (wifiMode === "ap") return wifiFreq > 0 ? ("CarPlay AP (" + bandLabel(wifiFreq) + ")") : "CarPlay AP";
        if (wifiMode === "client") return tr("Wi-Fi Client");
        return tr("Disconnected");
    }

    function bandLabel(freq) {
        if (!freq || freq <= 0) return "-";
        return freq >= 5000 ? "5 GHz" : "2.4 GHz";
    }

    property bool isDestroyed: false
    readonly property var page: ({ gone: false })      // for answers that come when nothing else here can be read any more
    property bool statusInFlight: false
    property int statusGen: 0
    property bool statusAgain: false    // something changed while a status was on its way: ask once more
    property var statusDone: null
    property var statusXhr: null
    property var actionXhr: null
    property var scanXhr: null
    property var statusCbRef: null
    property var actionCbRef: null
    property var scanCbRef: null

    function apiRequest(method, path, body, cb, channel, timeoutMs) {
        if (isDestroyed) return;
        var xhr = new XMLHttpRequest();
        var settled = false;
        var pg = page;
        var finish = function(err, data, xhrObj) {
            if (settled) return;
            settled = true;
            if (channel === "status") { statusWatchdog.stop(); statusXhr = null; statusCbRef = null; statusInFlight = false; }
            else if (channel === "action") { actionWatchdog.stop(); actionXhr = null; actionCbRef = null; }
            else if (channel === "scan") { scanWatchdog.stop(); scanXhr = null; scanCbRef = null; }
            else unwatchRequest(xhr);
            if (!isDestroyed && cb) cb(err, data, xhrObj);
        };
        if (channel === "status") {
            statusXhr = xhr;
            statusCbRef = finish;
            statusWatchdog.interval = timeoutMs || 12000;
            statusWatchdog.restart();
        } else if (channel === "action") {
            actionXhr = xhr;
            actionCbRef = finish;
            actionWatchdog.interval = timeoutMs || 35000;
            actionWatchdog.restart();
        } else if (channel === "scan") {
            scanXhr = xhr;
            scanCbRef = finish;
            scanWatchdog.interval = timeoutMs || 25000;
            scanWatchdog.restart();
        } else {
            watchRequest(xhr, timeoutMs || 35000, function() { finish(tr("Backend request timed out"), null, null); });
        }
        xhr.open(method, apiBase + path);
        if (method === "POST") {
            xhr.setRequestHeader("Content-Type", "application/x-www-form-urlencoded");
        }
        xhr.onreadystatechange = function() {
            if (pg.gone || settled) return;
            if (xhr.readyState === XMLHttpRequest.DONE) {
                if (xhr.status >= 200 && xhr.status < 300) {
                    try {
                        var data = JSON.parse(xhr.responseText);
                        finish(null, data, xhr);
                    } catch (e) {
                        finish(tr("Invalid JSON response"), null, xhr);
                    }
                } else {
                    finish(tr("Backend unreachable (HTTP %1)", xhr.status), null, xhr);
                }
            }
        };
        xhr.send(body || null);
    }

    // Time limit for the requests without a channel, of which several can run at once. Counted in ticks,
    // because the clock of the unit jumps when the GPS time comes in.
    property var watchedRequests: []

    function watchRequest(xhr, ms, onTimeout) {
        watchedRequests.push({ xhr: xhr, left: Math.ceil(ms / requestWatchdog.interval), cb: onTimeout });
        requestWatchdog.start();
    }

    function unwatchRequest(xhr) {
        watchedRequests = watchedRequests.filter(function(w) { return w.xhr !== xhr; });
        if (!watchedRequests.length) requestWatchdog.stop();
    }

    Timer {
        id: requestWatchdog
        interval: 1000
        repeat: true
        onTriggered: {
            var late = watchedRequests.filter(function(w) { w.left -= 1; return w.left <= 0; });
            for (var i = 0; i < late.length; i++) {
                unwatchRequest(late[i].xhr);
                late[i].cb();
                try { late[i].xhr.abort(); } catch (e) {}
            }
        }
    }

    Timer {
        id: cpModeArmTimer
        interval: 6000
        onTriggered: cpModeArmed = ""
    }

    Timer {
        id: statusWatchdog
        interval: 12000
        repeat: false
        onTriggered: {
            var fn = statusCbRef;
            statusCbRef = null;
            var req = statusXhr;
            statusXhr = null;
            statusInFlight = false;
            initialLoadPending = false;
            backendOnline = false;
            if (fn) fn("timeout", null, null);
            if (req) { try { req.abort(); } catch (e) {} }
        }
    }

    // ioniqappd may only be starting: every 600 ms there is a new question. This is the limit for all of them.
    Timer {
        interval: 12000
        running: initialLoadPending
        onTriggered: initialLoadPending = false
    }

    Timer {
        id: actionWatchdog
        interval: 35000
        repeat: false
        onTriggered: {
            var fn = actionCbRef;
            actionCbRef = null;
            var req = actionXhr;
            actionXhr = null;
            if (fn) fn(tr("Backend request timed out"), null);
            else { busy = false; busyLabel = ""; }
            if (req) { try { req.abort(); } catch (e) {} }
        }
    }

    Timer {
        id: scanWatchdog
        interval: 25000
        repeat: false
        onTriggered: {
            var fn = scanCbRef;
            scanCbRef = null;
            var req = scanXhr;
            scanXhr = null;
            if (fn) fn(tr("Wi-Fi scan timed out"), null);
            else { scanInProgress = false; }
            if (req) { try { req.abort(); } catch (e) {} }
        }
    }

    Timer {
        id: fastRevalidateTimer
        interval: 150
        repeat: false
        onTriggered: {
            if (!isDestroyed && !busy && !kbVisible) fetchStatus(false);
        }
    }

    // After a change, or when the driver asks. The answer to an earlier question may still be on its way and show the
    // state before the change: it does not count, and the next question follows it.
    function refreshStatus(done) {
        if (done) statusDone = done;
        if (statusInFlight) {
            statusGen += 1;
            statusAgain = true;
        } else {
            fetchStatus(false);
        }
    }

    function refreshByDriver(msg) {
        refreshStatus(function(err) { showToast(err || msg, !!err); });
    }

    function fetchStatus(fastOpen) {
        if (isDestroyed || statusInFlight) return;
        statusInFlight = true;
        statusAgain = false;
        statusGen += 1;
        var myGen = statusGen;
        var statusPath = fastOpen ? "/api/status?fast=1" : "/api/status";
        apiRequest("GET", statusPath, null, function(err, d, xhrObj) {
            if (statusAgain && !busy) {
                fetchStatus(false);
                return;
            }
            if (myGen !== statusGen || busy) return;
            var failed = (err || !d || !d.ok) ? (err || tr("Operation failed")) : "";
            var done = statusDone;
            statusDone = null;
            if (done) done(failed);
            if (failed) {
                backendOnline = false;
                return;
            }
            initialLoadPending = false;
            backendOnline = true;
            if (fastOpen && xhrObj) {
                var ageHdr = xhrObj.getResponseHeader("X-Cache-Age-Ms");
                var ageMs = ageHdr ? parseInt(ageHdr, 10) : 0;
                if (!isNaN(ageMs) && ageMs > 1200) {
                    fastRevalidateTimer.restart();
                }
            }
            mockMode = !!d.mock;
            if (d.settings) {
                if (d.settings.lang) {
                    appLang = I18n.isSupported(d.settings.lang) ? d.settings.lang : "en";
                }
                if (d.settings.lang_mode === "auto" || I18n.isSupported(d.settings.lang_mode)) {
                    langMode = d.settings.lang_mode;
                }
                if (d.settings.detected_lang && I18n.isSupported(d.settings.detected_lang)) {
                    detectedLang = d.settings.detected_lang;
                }
                if (d.settings.brand_mode === "auto" || d.settings.brand_mode === "hyundai" || d.settings.brand_mode === "kia" || d.settings.brand_mode === "kia_blue") {
                    brandMode = d.settings.brand_mode;
                }
                if (d.settings.detected_brand === "hyundai" || d.settings.detected_brand === "kia" || d.settings.detected_brand === "kia_blue") {
                    detectedBrand = d.settings.detected_brand;
                }
            }
            if (d.confirm) {
                confirmSkipEnabled = !!d.confirm.skip_enabled;
                confirmSkipBound = !!d.confirm.bound;
            }
            if (d.autoproj) {
                autoProjEnabled = !!d.autoproj.enabled;
                autoProjWatcher = !!d.autoproj.watcher;
            }
            if (d.fastboot) {
                fastBootEnabled = !!d.fastboot.enabled;
                fastBootActive = !!d.fastboot.active;
            }
            if (d.vehicle) {
                evFeatures = (d.vehicle.ev !== false);
                vehicleSetting = d.vehicle.setting || "auto";
                vehicleType = d.vehicle.type || "unknown";
                if (d.vehicle.pitch) smallScreen = Vehicle.isSmallScreen(["-pitch:" + d.vehicle.pitch]);
            }
            if (d.precond) {
                precondRunning = !!d.precond.running;
                precondAuto = !!d.precond.auto;
                if (typeof d.precond.min_soc === "number" && d.precond.min_soc >= 10 && d.precond.min_soc <= 50) {
                    precondMinSoc = d.precond.min_soc;
                }
                if (typeof d.precond.max_min === "number" && (d.precond.max_min === 30 || d.precond.max_min === 45 || d.precond.max_min === 60)) {
                    precondMaxMin = d.precond.max_min;
                }
                precondElapsed = d.precond.elapsed_s || 0;
                precondMax = d.precond.max_s || 1800;
            }
            if (d.ota) {
                otaEnabled = !!d.ota.enabled;
                otaWatcher = !!d.ota.watcher;
                otaClientState = d.ota.client_state || "unknown";
                otaLastCheck = d.ota.last_check || "none";
            }
            if (typeof d.hudshim_active === "boolean") hudshimActive = d.hudshim_active;
            if (typeof d.swrc_swap === "boolean") swrcSwap = d.swrc_swap;
            if (typeof d.dual_nav === "boolean") dualNavEnabled = d.dual_nav;
            if (typeof d.mute_pause === "boolean") mutePause = d.mute_pause;
            if (typeof d.tbt_onboard === "boolean") tbtOnboard = d.tbt_onboard;
            if (typeof d.aa_dpi === "number") aaDpi = d.aa_dpi;
            if (d.starkey) {
                starKeyMode = d.starkey.mode || "off";
                wheelKeyMode = d.starkey.wheel_mode || "off";
                mapKeyMode = d.starkey.map_mode || "off";
                navKeyMode = d.starkey.nav_mode || "off";
                mediaKeyMode = d.starkey.media_mode || "off";
                modeKeyMode = d.starkey.mode_mode || "off";
                starKeyWatcher = !!d.starkey.watcher;
                starKeyToggle = !!d.starkey.toggle;
            }
            if (d.sli) {
                sliMode = d.sli.mode || "off";
                sliWatcher = !!d.sli.watcher;
                sliLastEvent = d.sli.last_event || "none";
                sliThreeMode = !!d.sli.three_mode;
            }
            if (d.camnav) {
                camNavEnabled = !!d.camnav.enabled;
                camNavWatcher = !!d.camnav.watcher;
            }
            if (d.selfota) {
                selfotaState = d.selfota.state || "idle";
                selfotaCurrent = d.selfota.current || "unknown";
                selfotaLatest = d.selfota.latest || "";
                selfotaDetail = d.selfota.detail || "";
                selfotaAuto = !!d.selfota.auto;
            }
            if (d.faw) {
                fawEnabled = !!d.faw.enabled;
                fawLastEvent = d.faw.last_event || "none";
            }
            if (d.lka) {
                lkaMode = d.lka.mode || "off";
                lkaLastEvent = d.lka.last_event || "none";
            }
            if (d.hud) {
                hudMode = d.hud.mode || "off";
                if (typeof d.hud.offset === "number") hudOffset = d.hud.offset;
                if (typeof d.hud.day === "number") hudDay = d.hud.day;
                if (typeof d.hud.night === "number") hudNight = d.hud.night;
                hudLastEvent = d.hud.last_event || "none";
            }
            if (d.autoheat) {
                ahEnabled = !!d.autoheat.enabled;
                ahWatcher = !!d.autoheat.watcher;
                ahDrv = d.autoheat.drv || "off";
                ahWheel = d.autoheat.wheel || "off";
                ahPas = d.autoheat.pas || "off";
                ahRl = d.autoheat.rl || "off";
                ahRr = d.autoheat.rr || "off";
                ahDriverOnly = d.autoheat.driver_only || "off";
                if (typeof d.autoheat.drv_t1 === "number" || typeof d.autoheat.t_lvl1 === "number") ahThreshKnown = true;
                if (!ahThreshDirty && !ahThreshSaving) {
                    ahVentIgn = d.autoheat.vent_ign || "off";
                    if (typeof d.autoheat.t_lvl1 === "number") ahTLvl1 = d.autoheat.t_lvl1;
                    if (typeof d.autoheat.t_lvl2 === "number") ahTLvl2 = d.autoheat.t_lvl2;
                    if (typeof d.autoheat.t_lvl3 === "number") ahTLvl3 = d.autoheat.t_lvl3;
                    if (typeof d.autoheat.t_wheel === "number") ahTWheel = d.autoheat.t_wheel;
                    ahDrvT1 = (typeof d.autoheat.drv_t1 === "number") ? d.autoheat.drv_t1 : ahTLvl1;
                    ahDrvT2 = (typeof d.autoheat.drv_t2 === "number") ? d.autoheat.drv_t2 : ahTLvl2;
                    ahDrvT3 = (typeof d.autoheat.drv_t3 === "number") ? d.autoheat.drv_t3 : ahTLvl3;
                    ahPasT1 = (typeof d.autoheat.pas_t1 === "number") ? d.autoheat.pas_t1 : ahTLvl1;
                    ahPasT2 = (typeof d.autoheat.pas_t2 === "number") ? d.autoheat.pas_t2 : ahTLvl2;
                    ahPasT3 = (typeof d.autoheat.pas_t3 === "number") ? d.autoheat.pas_t3 : ahTLvl3;
                    ahRlT1 = (typeof d.autoheat.rl_t1 === "number") ? d.autoheat.rl_t1 : ahTLvl1;
                    ahRlT2 = (typeof d.autoheat.rl_t2 === "number") ? d.autoheat.rl_t2 : ahTLvl2;
                    ahRlT3 = (typeof d.autoheat.rl_t3 === "number") ? d.autoheat.rl_t3 : ahTLvl3;
                    ahRrT1 = (typeof d.autoheat.rr_t1 === "number") ? d.autoheat.rr_t1 : ahTLvl1;
                    ahRrT2 = (typeof d.autoheat.rr_t2 === "number") ? d.autoheat.rr_t2 : ahTLvl2;
                    ahRrT3 = (typeof d.autoheat.rr_t3 === "number") ? d.autoheat.rr_t3 : ahTLvl3;
                    ahVentT1 = (typeof d.autoheat.vent_t1 === "number") ? d.autoheat.vent_t1 : 22;
                    ahVentT2 = (typeof d.autoheat.vent_t2 === "number") ? d.autoheat.vent_t2 : 26;
                    ahVentT3 = (typeof d.autoheat.vent_t3 === "number") ? d.autoheat.vent_t3 : 30;
                    if (!ahThreshUserPicked && ahThreshZone === "all" && !ahSeatsUniform) {
                        ahThreshZone = "drv";
                    }
                }
                ahLastEvent = d.autoheat.last_event || "none";
            }
            if (d.rclimate) {
                rcSeats = d.rclimate.seats_heat || d.rclimate.seats || "off";
                rcSeatsVent = d.rclimate.seats_vent || "off";
                rcVentOnly = d.rclimate.vent_only || "off";
                rcRecirc = d.rclimate.recirc || "stock";
                if (typeof d.rclimate.min_min === "number") rcDurKnown = true;
                if (!rcDurDirty && !rcDurSaving) {
                    if (typeof d.rclimate.min_min === "number" && d.rclimate.min_min >= 5) rcMinMin = d.rclimate.min_min;
                    if (typeof d.rclimate.max_min === "number" && d.rclimate.max_min >= 5) rcMaxMin = d.rclimate.max_min;
                }
                rcExtend = d.rclimate.extend || "0";
                rcLogEnabled = !!d.rclimate.log_enabled;
                rcWatcher = !!d.rclimate.watcher;
            }
            if (d.statusbar) {
                statusBarEnabled = (d.statusbar.enabled !== false);
                statusBarBound = !!d.statusbar.bound;
            }
            if (d.evpanel) {
                evPanelEnabled = (d.evpanel.enabled !== false);
                evPanelBound = !!d.evpanel.bound;
                evPanelSlot = d.evpanel.slot || "electricity";
                evPanelHero = (typeof d.evpanel.hero === "number" && d.evpanel.hero >= 0 && d.evpanel.hero <= 2) ? d.evpanel.hero : 0;
            }
            if (d.fuelpanel) {
                fuelPanelSlot = d.fuelpanel.slot || "off";
                fuelPanelBound = !!d.fuelpanel.bound;
                serviceKm = d.fuelpanel.service_km || "off";
                drivesRecord = d.fuelpanel.drives === "on";
                serviceLeft = (typeof d.fuelpanel.svc === "number") ? d.fuelpanel.svc : null;
            }
            if (d.drivedata) {
                ddKnown = true;
                ddOn = !!d.drivedata.on;
                ddFuel = !!d.drivedata.fuel;
                if (!ddPriceEdited) setDdPrice(d.drivedata.price || "");
            }
            if (d.canlog) {
                canLogRunning = !!d.canlog.running;
                canLogFile = d.canlog.file || "";
                canLogLines = d.canlog.lines || 0;
                canLogSize = d.canlog.size_bytes || 0;
            }
            if (d.radiolog) {
                radioLogRunning = !!d.radiolog.running;
                radioLogFile = d.radiolog.file || "";
                radioLogSize = d.radiolog.size_bytes || 0;
            }
            if (d.bootlogo) {
                bootLogoPreset = d.bootlogo.preset || "stock";
                bootLogoMounted = !!d.bootlogo.mounted;
                bootLogoCachedBytes = d.bootlogo.cached_bytes || 0;
                bootLogoUsbMp4 = d.bootlogo.usb_mp4 || "";
            }
            if (d.carplay) {
                cpInstalled = !!d.carplay.installed;
                cpAutostart = !!d.carplay.autostart && !d.carplay.start_stopped;
                cpStartStopped = !!d.carplay.start_stopped;
                cpShimLoaded = (d.carplay.shim_loaded !== false);
                cpIap2bt = !!d.carplay.iap2bt_running;
                cpApActive = !!d.carplay.ap_active;
                cpStarting = !!d.carplay.starting;
                cpWiredboot = !!d.carplay.wiredboot;
                cpHudshimLoaded = !!d.carplay.hudshim_loaded;
                cpHudshimActive = !!d.carplay.hudshim_active;
                cpHudshimEnabled = (d.carplay.hudshim_enabled !== false);
                cpApSsid = d.carplay.ap_ssid || "IONIQ6-CarPlay";
                cpRebootPending = !!d.carplay.reboot_pending;
                cpWaitingAdapter = !!d.carplay.waiting_adapter;
                cpEvSoc = d.carplay.ev_soc || "";
                cpWirelessMode = d.carplay.wireless_mode || "both";
                cpEvPack = d.carplay.ev_pack || "auto";
                cpEvPlug = d.carplay.ev_plug || "auto";
                cpUltraMode = d.carplay.ultra_mode || "off";
                cpUltraStyle = d.carplay.ultra_style || "classic";
                cpUltraReady = (d.carplay.ultra_ready !== false);
                cpRadioMode = d.carplay.radio_mode || "off";
                cpRadioReady = (d.carplay.radio_ready === true);
                cpSplitScreen = !!d.carplay.split_screen;
                cpDockMode = d.carplay.dock_mode || "auto";
                cpCornersMode = d.carplay.corners_mode || "rounded";
                cpThemeMode = d.carplay.theme_mode || "vehicle";
                cpHotspotMode = d.carplay.hotspot_mode || "";
                cpScale = d.carplay.scale || "";
                cpScaleUltra = d.carplay.scale_ultra || "";
            }
            if (d.ssh) {
                sshRunning = !!d.ssh.running;
                sshPort = d.ssh.port || 2222;
                sshBinPresent = (d.ssh.binary_present !== false);
                sshIp = d.ssh.ip || "";
                sshCmd = d.ssh.cmd || "";
            }
            if (d.wifi) {
                wifiHasRadio = (d.wifi.has_radio !== false);
                wifiHasHw = (d.wifi.has_hw !== false);
                wifiIface = d.wifi.iface || "wlan0";
                wifiMode = d.wifi.mode || "disconnected";
                wifiConnected = !!d.wifi.connected;
                wifiSsid = d.wifi.ssid || "";
                wifiBssid = d.wifi.bssid || "";
                wifiIpv4 = d.wifi.ipv4 || "";
                wifiIpv6 = d.wifi.ipv6_ll || "";
                wifiMac = d.wifi.mac || "";
                wifiFreq = d.wifi.freq_mhz || 0;
                wifiChannel = d.wifi.channel || 0;
                wifiSignal = d.wifi.signal_dbm || 0;
                wifiBars = d.wifi.signal_bars || 0;
                wifiWpaState = d.wifi.wpa_state || "";
                wifiSecurity = d.wifi.security || "";
                wifiGateway = d.wifi.gateway || "";
                wifiApClients = d.wifi.ap_clients || 0;
                wifiRxBytes = d.wifi.rx_bytes || 0;
                wifiTxBytes = d.wifi.tx_bytes || 0;
            }
            if (d.system) {
                sysUptime = d.system.uptime_s || 0;
                sysHostname = d.system.hostname || "Gen5W";
                sysFwVersion = d.system.fw_version || "";
                sysAppVersion = d.system.app_version || "";
                sysCarType = d.system.car_type || "";
                sysLcdType = d.system.lcd_type || "";
            }
        }, "status", 12000);
    }

    function sendCanMarker(labelText) {
        if (isDestroyed) return;
        showToast(tr("Stamping marker..."), false);
        var xhr = new XMLHttpRequest();
        var done = false;
        xhr.open("POST", apiBase + "/api/canlog/mark");
        xhr.setRequestHeader("Content-Type", "application/x-www-form-urlencoded");
        xhr.onreadystatechange = function() {
            if (isDestroyed || done || xhr.readyState !== XMLHttpRequest.DONE) return;
            done = true;
            if (xhr.status >= 200 && xhr.status < 300) {
                try {
                    var d = JSON.parse(xhr.responseText);
                    if (d && d.ok) {
                        showToast(d.message || ("MARK: " + labelText), false);
                        refreshCanPreview();
                        return;
                    }
                    showToast((d && d.message) ? d.message : tr("Operation failed"), true);
                    return;
                } catch (e) {}
            }
            showToast(tr("Backend unreachable (HTTP %1)", xhr.status), true);
        };
        xhr.send("extra=" + encodeURIComponent(labelText || "marker"));
    }

    function runAction(label, path, body, afterCb, customSuccessMsg) {
        if (busy || isDestroyed) return;
        busy = true;
        busyLabel = label;
        statusGen += 1;
        var tmo = (path === "/api/wifi/connect") ? 50000
                : (path === "/api/logs/export") ? 310000
                : 35000;
        apiRequest("POST", path, body, function(err, d) {
            busy = false;
            busyLabel = "";
            if (err) {
                showToast(err, true);
            } else if (!d || !d.ok) {
                showToast((d && d.message) ? d.message : tr("Operation failed"), true);
            } else {
                showToast(customSuccessMsg || d.message || tr("Done"), false);
            }
            refreshStatus();
            if (afterCb) afterCb(err, d);
        }, "action", tmo);
    }

    function rebootUndoWithout(path) {
        return rebootUndo.filter(function(u) { return u.path !== path; });
    }

    // A setting that may only work after a restart: then ask for it at once. undoBody brings back what is set now.
    function runRebootAction(name, label, path, body, undoBody) {
        runAction(label, path, body, function(err, d) {
            if (err || !d || !d.ok) return;
            var rest = rebootUndoWithout(path);
            if (d.reboot !== true) {
                rebootUndo = rest;
                return;
            }
            // changed twice before the restart: the way back is still to what runs now
            var first = rebootUndo.filter(function(u) { return u.path === path; })[0];
            rest.push(first || { name: name, label: label, path: path, body: undoBody === body ? "" : undoBody });
            rebootUndo = rest;
            rebootModalVisible = true;
        });
    }

    function undoRebootChange() {
        var u = rebootUndo[rebootUndo.length - 1];
        rebootModalVisible = false;
        if (!u || u.body === "") return;
        runAction(u.label, u.path, u.body, function(err, d) {
            if (!err && d && d.ok) rebootUndo = rebootUndoWithout(u.path);
        });
    }

    function fetchAvatars(doneMsg) {
        apiRequest("GET", "/api/avatar/list", null, function(err, d) {
            if (err || !d || !d.ok) {
                showToast(err || tr("Operation failed"), true);
                return;
            }
            avatarAvailable = !!d.available;
            avatarDir = d.dir || "";
            avatarSlots = d.slots || [];
            avatarRev += 1;
            if (doneMsg) showToast(doneMsg, false);
        });
    }

    function langDisplayName(code) {
        for (var i = 0; i < I18n.languages.length; i++) {
            if (I18n.languages[i].code === code) return I18n.languages[i].name;
        }
        return "English";
    }

    function detectQmlLangHint() {
        var tSetup = "";
        if (typeof TranslationsModel !== "undefined" && TranslationsModel) {
            if (TranslationsModel.STR_HOME_SETUP) tSetup += " " + TranslationsModel.STR_HOME_SETUP;
            if (typeof TranslationsModel.getDefineLocalize === "function") {
                try { tSetup += " " + TranslationsModel.getDefineLocalize("STR_HOME_SETUP"); } catch (e) {}
            }
        }
        tSetup = tSetup.toLowerCase();
        if (/inställningar/.test(tSetup)) return "sv";
        if (/einstellungen/.test(tSetup)) return "de";
        if (/paramètres/.test(tSetup)) return "fr";
        if (/impostazioni/.test(tSetup)) return "it";
        if (/ustawienia/.test(tSetup)) return "pl";
        if (/nastavenia/.test(tSetup)) return "sk";
        if (/ayarlar/.test(tSetup)) return "tr";
        if (/ajustes|configuración/.test(tSetup)) return "es";
        if (/settings/.test(tSetup)) return "en";
        if (typeof AppHomeModel !== "undefined" && typeof AppHomeModel.language === "string") {
            var hl = AppHomeModel.language.replace(/^\s+|\s+$/g, "");
            if (/^[a-zA-Z]{2}/.test(hl)) return hl.toLowerCase();
        }
        var loc = (typeof Qt !== "undefined" && Qt.locale) ? ("" + Qt.locale().name).toLowerCase() : "";
        var lp = loc.slice(0, 2);
        if (lp === "ko" || lp === "en") return "";
        return I18n.isSupported(lp) ? lp : "";
    }

    function setLanguage(langCode) {
        if (busy) return;
        if (langCode === "auto") {
            langMode = "auto";
            runAction(
                tr("Saving language..."),
                "/api/settings/lang",
                "lang=auto&extra=" + encodeURIComponent(detectQmlLangHint()),
                function(err, d) {
                    if (!err && d && d.ok) {
                        langMode = "auto";
                        if (d.detected_lang && I18n.isSupported(d.detected_lang)) detectedLang = d.detected_lang;
                        if (d.lang && I18n.isSupported(d.lang)) appLang = d.lang;
                    }
                }
            );
            return;
        }
        if (!I18n.isSupported(langCode)) return;
        langMode = langCode;
        appLang = langCode;
        runAction(
            tr("Saving language..."),
            "/api/settings/lang",
            "lang=" + langCode,
            null,
            tr("Language set to English.")
        );
    }

    function setBrandMode(mode) {
        if (busy || (mode !== "auto" && mode !== "hyundai" && mode !== "kia" && mode !== "kia_blue")) return;
        brandMode = mode;
        runAction(
            tr("Updating brand theme..."),
            "/api/settings/brand",
            "extra=" + encodeURIComponent(mode),
            function(err, d) {
                if (!err && d && d.ok) {
                    if (d.brand_mode === "auto" || d.brand_mode === "hyundai" || d.brand_mode === "kia" || d.brand_mode === "kia_blue") {
                        brandMode = d.brand_mode;
                    }
                    if (d.detected_brand === "hyundai" || d.detected_brand === "kia" || d.detected_brand === "kia_blue") {
                        detectedBrand = d.detected_brand;
                    }
                }
            }
        );
    }

    function readBrandFallback() {
        var xhr = new XMLHttpRequest();
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            var b = ("" + xhr.responseText).replace(/\s+/g, "").toLowerCase();
            if (b === "kia" || b === "hyundai") initialBrand = b;
        };
        try { xhr.open("GET", "file:///rw_data/ioniqapp/brand", true); xhr.send(null); } catch (e) {}
    }

    // The language of the last time, before the first answer of the backend
    function readLangFallback() {
        var xhr = new XMLHttpRequest();
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return;
            var m = /(^|\n)LANG=([a-z]+)/.exec("" + xhr.responseText);
            if (m && initialLoadPending && I18n.isSupported(m[2])) appLang = m[2];
        };
        try { xhr.open("GET", "file:///rw_data/ioniqapp/settings.conf", true); xhr.send(null); } catch (e) {}
    }

    function scanWifi() {
        if (scanInProgress || isDestroyed) return;
        scanInProgress = true;
        apiRequest("GET", "/api/wifi/scan", null, function(err, d) {
            scanInProgress = false;
            if (err || !d) {
                showToast(err || tr("Wi-Fi scan error"), true);
                return;
            }
            scanApBlocked = !!d.ap_active;
            scanModel.clear();
            if (d.networks && d.networks.length) {
                for (var i = 0; i < d.networks.length; i++) {
                    var n = d.networks[i];
                    scanModel.append({
                        ssid: n.ssid || "",
                        bssid: n.bssid || "",
                        freq_mhz: n.freq_mhz || 0,
                        channel: n.channel || 0,
                        signal_dbm: n.signal_dbm || -90,
                        signal_bars: n.signal_bars || 0,
                        security: n.security || "WPA2",
                        bands: n.bands || "",
                        saved: !!n.saved
                    });
                }
            }
            if (!d.ok) {
                showToast(d.message || tr("Wi-Fi scan failed"), true);
            } else if (d.ap_active) {
                showToast(tr("CarPlay AP is active on wlan0. Pause AP to scan Wi-Fi."), false);
            } else if (scanModel.count === 0) {
                showToast(tr("No networks found. Try again in a moment."), false);
            }
        }, "scan", 25000);
    }

    function fetchSavedWifi() {
        apiRequest("GET", "/api/wifi/saved", null, function(err, d) {
            if (err || !d || !d.ok) return;
            savedModel.clear();
            var map = {};
            if (d.networks && d.networks.length) {
                for (var i = 0; i < d.networks.length; i++) {
                    var n = d.networks[i];
                    var s = n.ssid || "";
                    if (s) map[s] = true;
                    savedModel.append({
                        ssid: s,
                        security: n.security || "WPA2",
                        has_psk: !!n.has_psk
                    });
                }
            }
            savedLookup = map;
            savedVersion += 1;
        });
    }

    function connectToNetwork(ssid, psk, useSaved) {
        var body = "ssid=" + encodeURIComponent(ssid)
                 + "&psk=" + encodeURIComponent(psk || "")
                 + "&use_saved=" + (useSaved ? "1" : "0");
        runAction(
            tr("Connecting to %1...", ssid),
            "/api/wifi/connect",
            body,
            function(err, d) {
                fetchSavedWifi();
                if (d && d.ok && !d.ipv4) {
                    showToast(d.message || tr("Operation failed"), true);
                } else if (d && d.ok) {
                    showToast(tr("Connected to %1", ssid) + " (" + d.ipv4 + ")", false);
                } else if (d && useSaved && (d.error === "assoc_failed" || d.error === "missing_psk")) {
                    openPasswordKeyboard(ssid);
                }
            }
        );
    }

    function openPasswordKeyboard(ssid) {
        pendingSsid = ssid;
        kbFlow = "connect_psk";
        touchKb.title = tr("Wi-Fi Password");
        touchKb.subtitle = tr("Network: %1", ssid);
        touchKb.passwordMode = true;
        touchKb.showPassword = false;
        touchKb.allowEmpty = false;
        touchKb.minLength = 8;
        touchKb.maxLength = 63;
        touchKb.allowHex64 = true;
        touchKb.confirmLabel = tr("Connect");
        touchKb.placeholderText = "";
        touchKb.text = "";
        touchKb.shifted = false;
        touchKb.capsLock = false;
        touchKb.symbolMode = false;
        kbVisible = true;
    }

    function openManualSsidKeyboard() {
        pendingSsid = "";
        kbFlow = "manual_ssid";
        touchKb.title = tr("Join Hidden / Manual Network");
        touchKb.subtitle = tr("Step 1/2: network name (SSID)");
        touchKb.passwordMode = false;
        touchKb.showPassword = true;
        touchKb.allowEmpty = false;
        touchKb.minLength = 1;
        touchKb.maxLength = 32;
        touchKb.allowHex64 = false;
        touchKb.confirmLabel = tr("Next");
        touchKb.placeholderText = "";
        touchKb.text = "";
        touchKb.shifted = false;
        touchKb.capsLock = false;
        touchKb.symbolMode = false;
        kbVisible = true;
    }

    function openCanMarkerKeyboard() {
        kbFlow = "can_marker";
        touchKb.title = tr("CAN Bus Marker");
        touchKb.subtitle = tr("Enter a short label to stamp into the active CAN log");
        touchKb.passwordMode = false;
        touchKb.showPassword = true;
        touchKb.allowEmpty = false;
        touchKb.minLength = 1;
        touchKb.maxLength = 60;
        touchKb.allowHex64 = false;
        touchKb.confirmLabel = tr("Stamp");
        touchKb.placeholderText = tr("Enter marker label...");
        touchKb.text = "";
        touchKb.shifted = false;
        touchKb.capsLock = false;
        touchKb.symbolMode = false;
        kbVisible = true;
    }

    function fetchLogsList(autoSelectFirst) {
        apiRequest("GET", "/api/logs/list", null, function(err, d) {
            if (err || !d || !d.ok) return;
            logsModel.clear();
            var keepFound = false;
            if (d.files && d.files.length) {
                for (var i = 0; i < d.files.length; i++) {
                    var f = d.files[i];
                    if (f.key === selectedLogKey) keepFound = true;
                    logsModel.append({
                        key: f.key || "",
                        name: f.name || "",
                        group: f.group || "app",
                        size: f.size || 0
                    });
                }
            }
            if (keepFound && selectedLogKey.length > 0) {
                readLogFile(selectedLogKey, selectedLogName);
            } else if (autoSelectFirst && logsModel.count > 0) {
                var first = logsModel.get(0);
                readLogFile(first.key, first.name);
            } else if (!keepFound) {
                selectedLogKey = "";
                selectedLogName = "";
                selectedLogContent = "";
                selectedLogTruncated = false;
            }
        });
    }

    // "6.49:PLN"
    function setDdPrice(text) {
        var m = /^(\d{1,3})\.(\d\d):([A-Z]{3})$/.exec(text), n = m ? ("00" + m[1]).slice(-3) + m[2] : "00000", l = [];
        for (var i = 0; i < 5; i++) l.push(parseInt(n.charAt(i), 10));
        ddDigits = l;
        ddCur = m ? m[3] : appLang === "pl" ? "PLN" : appLang === "sv" ? "SEK" : appLang === "tr" ? "TRY" : "EUR";
    }

    function ddTapDigit(i) {
        var l = ddDigits.slice(0);
        l[i] = (l[i] + 1) % 10;
        ddDigits = l;
        ddPriceEdited = true;
    }

    function ddTapCur() {
        ddCur = ddCurs[(ddCurs.indexOf(ddCur) + 1) % ddCurs.length];
        ddPriceEdited = true;
    }

    // Not saved: the digits stay as they are, and so does the button
    function ddSavePrice() {
        var v = parseInt(ddDigits.slice(0, 3).join(""), 10) + "." + ddDigits.slice(3).join("") + ":" + ddCur;
        runAction(tr("Saving..."), "/api/drive-data/price", "extra=" + v, function(err, d) {
            if (!err && d && d.ok) ddPriceEdited = false;
        });
    }

    function openDriveData() {
        helpTopic = "";
        ddLive = ({});
        ddFresh = false;
        ddCount = 0;
        ddPriceEdited = false;
        ddOpen = true;
        refreshStatus();
    }

    function fetchDriveData() {
        if (ddAsked) return;
        ddAsked = true;
        apiRequest("GET", "/api/drive-data/live", null, function(err, d) {
            ddAsked = false;
            var ok = !err && d && d.ok && d.data;
            ddFresh = !!ok && ddOn && d.age >= 0 && d.age <= 5;
            ddLive = ok && ddOn ? d.data : ({});
            if (ddFresh) ddCount += 1;
        }, "", 5000);
    }

    // What a tile shows: the value, "--" while it can still come, or that this car does not send it
    function ddValue(key, dec) {
        var v = ddLive[key];
        return typeof v === "number" ? v.toFixed(dec) : "--";
    }
    function ddG(key) {
        var v = ddLive[key];
        return typeof v === "number" ? Math.abs(v / 9.81).toFixed(2) : "--";
    }
    property bool ddNoMotion: ddCount >= 15 && ddLive.brakes === undefined
    property bool ddNoFuel: !ddFuel || (ddCount >= 15 && ddLive.trip_l === undefined)
    property var ddTiles: [
        { k: "0–100 km/h", v: ddValue("t100", 1), u: "s", no: ddNoMotion },
        { k: "80–120 km/h", v: ddValue("t80120", 1), u: "s", no: ddNoMotion },
        { k: tr("Acceleration, peak"), v: ddG("axmax"), u: "g", no: ddNoMotion, n: ddLive.accels },
        { k: tr("Braking, peak"), v: ddG("axmin"), u: "g", no: ddNoMotion, n: ddLive.brakes },
        { k: tr("Cornering, peak"), v: ddG("aymax"), u: "g", no: ddNoMotion },
        { k: tr("Fuel now"), v: ddValue(ddLive.l100 !== undefined ? "l100" : "lh", 1), u: ddLive.l100 !== undefined ? "L/100 km" : "L/h", no: ddNoFuel },
        { k: tr("Fuel, this drive"), v: ddValue("trip_l", 2), u: "L", no: ddNoFuel },
        { k: tr("Fuel cost, this drive"), v: ddValue("trip_cost", 2), u: ddLive.cur || "", no: ddNoFuel }
    ]

    Timer {
        interval: 1000; repeat: true; triggeredOnStart: true
        running: ddOpen && ddOn && backendOnline && appRoot.visible && !(typeof AppHomeModel !== "undefined" && AppHomeModel.isAtOtherApp)
        onTriggered: fetchDriveData()
    }
    onDdOnChanged: if (!ddOn) { ddLive = ({}); ddFresh = false; ddCount = 0; }

    function openDrives() {
        helpTopic = "";
        driveRows = [];
        drivesOpen = true;
        fetchDrives();
    }

    function fetchDrives() {
        drivesState = "loading";
        apiRequest("GET", "/api/drives/list", null, function(err, d) {
            var ok = !err && d && d.ok && d.drives;
            driveRows = ok ? d.drives : [];
            drivesState = ok ? "" : "error";
        });
    }

    function drivesSum(key) {
        var sum = 0;
        for (var i = 0; i < driveRows.length; i++) sum += driveRows[i][key];
        return sum;
    }

    function formatDriveTime(min) {
        var m = Math.round(min);
        return m < 60 ? m + " min" : Math.floor(m / 60) + " h " + (m % 60) + " min";
    }

    function driveDetails(d) {
        var parts = [];
        if (d.avg_kmh !== null) parts.push(tr("avg %1", d.avg_kmh + " km/h"));
        if (d.clt_max !== null) parts.push(tr("peak %1", d.clt_max + " °C"));
        if (d.rpm_max !== null) parts.push(tr("peak %1", d.rpm_max + " rpm"));
        if (d.car_avg !== null) parts.push(tr("car average %1", d.car_avg.toFixed(1) + " L/100 km"));
        if (d.odo !== null) parts.push(tr("Odometer") + " " + d.odo + " km");
        return parts.join("  ·  ");
    }

    function readLogFile(key, name) {
        if (!key) return;
        selectedLogKey = key;
        selectedLogName = name || key;
        logLoading = true;
        apiRequest("GET", "/api/logs/read?extra=" + encodeURIComponent(key), null, function(err, d) {
            if (key !== selectedLogKey) return;     // another file was tapped meanwhile
            logLoading = false;
            if (err || !d || !d.ok) {
                selectedLogContent = tr("Unable to read log file.");
                selectedLogTruncated = false;
                return;
            }
            selectedLogContent = d.content || tr("(empty file)");
            selectedLogTruncated = !!d.truncated;
        });
    }

    function refreshCanPreview() {
        apiRequest("GET", "/api/logs/read?extra=" + encodeURIComponent("app/can-log.log"), null, function(err, d) {
            if (err || !d || !d.ok) {
                canPreviewText = tr("No CAN log yet.\nTurn on CAN logging on the left to start capturing from the DLT trace.");
                return;
            }
            canPreviewText = d.content || "";
        });
    }

    function fetchUsbFiles(tell) {
        apiRequest("GET", "/api/usb/list", null, function(err, d) {
            if (err || !d || !d.ok) {
                if (tell) showToast(err || tr("Operation failed"), true);
                return;
            }
            if (tell) showToast(tr("USB drives rescanned."), false);
            usbFilesModel.clear();
            var keepFound = false;
            if (d.files && d.files.length) {
                for (var i = 0; i < d.files.length; i++) {
                    var f = d.files[i];
                    if (f.path === selectedUsbPath) keepFound = true;
                    usbFilesModel.append({
                        path: f.path || "",
                        name: f.name || "",
                        mount: f.mount || "",
                        size: f.size || 0
                    });
                }
            }
            if (!keepFound) {
                if (usbFilesModel.count > 0) {
                    var f0 = usbFilesModel.get(0);
                    selectedUsbPath = f0.path;
                    selectedUsbName = f0.name;
                    selectedUsbMount = f0.mount;
                    selectedUsbSize = f0.size;
                } else {
                    selectedUsbPath = "";
                    selectedUsbName = "";
                    selectedUsbMount = "";
                    selectedUsbSize = 0;
                }
            }
        });
    }

    function refreshUsbRunOutput() {
        apiRequest("GET", "/api/logs/read?extra=" + encodeURIComponent("app/usb-run.log"), null, function(err, d) {
            if (err || !d || !d.ok) {
                usbRunOutput = tr("No recent run output (execute a script from USB).");
                return;
            }
            usbRunOutput = d.content || "";
        });
    }

    function seatLevelLabel(lvl) {
        if (lvl === "auto") return tr("Auto °C");
        if (lvl === "6" || lvl === "3") return tr("Low");
        if (lvl === "7" || lvl === "4") return tr("Med");
        if (lvl === "8" || lvl === "5") return tr("High");
        return tr("Off");
    }

    function ventIgnModeLabel(m) {
        if (m === "driver") return tr("Driver");
        if (m === "door") return tr("Door");
        if (m === "always") return tr("Both");
        return tr("Off");
    }

    function stepVentIgnMode(cur, dir) {
        var modes = ["off", "driver", "door", "always"];
        var idx = 0;
        for (var i = 0; i < modes.length; i++) {
            if (modes[i] === cur) { idx = i; break; }
        }
        return modes[(idx + (dir > 0 ? 1 : -1) + modes.length) % modes.length];
    }

    function applyVentIgnMode(nextMode) {
        flushAhThresholds(function() {
            var old = ahVentIgn;
            ahVentIgn = nextMode;
            runAction(tr("Updating auto-heat settings..."), "/api/autoheat/set", "extra=vent_ign=" + nextMode, function(err, d) {
                if (err || !d || !d.ok) ahVentIgn = old;
            });
        });
    }

    function formatRcMin(m) {
        if (m < 60) return m + " min";
        var h = Math.floor(m / 60);
        var r = m % 60;
        return (r === 0) ? (h + " h") : (h + "h " + r + "m");
    }

    function stepRcDuration(cur, dir) {
        var steps = rcDurationSteps;
        var len = steps.length;
        var i;
        for (i = 0; i < len; i++) {
            if (steps[i] === cur) {
                return steps[(i + (dir > 0 ? 1 : -1) + len) % len];
            }
        }
        if (dir > 0) {
            for (i = 0; i < len; i++) {
                if (steps[i] > cur) return steps[i];
            }
            return steps[0];
        }
        for (i = len - 1; i >= 0; i--) {
            if (steps[i] < cur) return steps[i];
        }
        return steps[len - 1];
    }

    // All values are saved together. Without the car's own ones the defaults of the page would replace them.
    function mayEdit(p) {
        if (!appRoot[p + "Known"]) {
            showToast(tr("Service offline"), true);
            refreshStatus();
            return false;
        }
        closeTried = false;
        return true;
    }

    function adjustRcDuration(which, dir) {
        if (!mayEdit("rcDur")) return;
        if (which === "min") {
            var nm = stepRcDuration(rcMinMin, dir);
            rcMinMin = nm;
            if (rcMaxMin < nm) rcMaxMin = nm;
        } else {
            var nx = stepRcDuration(rcMaxMin, dir);
            rcMaxMin = nx;
            if (rcMinMin > nx) rcMinMin = nx;
        }
        rcDurEditGen += 1;
        rcDurDirty = true;
        rcDurFailed = false;
        rcDurSaveTimer.restart();
    }

    function rcDurValues() { return "min_min=" + rcMinMin + ",max_min=" + rcMaxMin; }

    // The page goes away, for example because CarPlay opens: what was changed a moment ago is still saved
    function saveAndForget(path, values) {
        var xhr = new XMLHttpRequest();
        xhr.open("POST", apiBase + path);
        xhr.setRequestHeader("Content-Type", "application/x-www-form-urlencoded");
        xhr.send("extra=" + encodeURIComponent(values));
    }

    // Values that the driver changes in small steps and that are saved a moment later: "ahThresh", the temperatures of
    // auto-heat, and "rcDur", the times of remote climate. One save at a time for each. What was not saved stays on the
    // screen and is not replaced by a status; the next change, tab, preset or zone tries again.
    readonly property var edited: ({
        ahThresh: { path: "/api/autoheat/set", values: ahThreshValues, timer: ahSaveTimer, sent: -1, then: null },
        rcDur:    { path: "/api/rclimate/set", values: rcDurValues, timer: rcDurSaveTimer, sent: -1, then: null }
    })

    // afterCb: what needs the values, only done once they are saved. Until then the page waits, as for any action.
    function flushEdited(p, afterCb) {
        if (isDestroyed || (afterCb && busy)) return;
        edited[p].timer.stop();
        if (!appRoot[p + "Dirty"]) {
            if (afterCb) afterCb();
            return;
        }
        if (afterCb) {
            edited[p].then = afterCb;
            busy = true;
            busyLabel = "";
        }
        if (!appRoot[p + "Saving"]) sendEdited(p);     // else its answer goes on from here
    }

    function sendEdited(p) {
        var e = edited[p];
        e.sent = appRoot[p + "EditGen"];
        appRoot[p + "Saving"] = true;
        apiRequest("POST", e.path, "extra=" + encodeURIComponent(e.values()), function(err, d) {
            var ok = !err && !!d && d.ok === true;
            var newer = appRoot[p + "EditGen"] !== e.sent;
            var then = e.then;
            appRoot[p + "Saving"] = false;
            if (ok && newer && then) { sendEdited(p); return; }
            if (newer) e.timer.restart();
            appRoot[p + "Failed"] = !ok && !newer;
            if (ok && newer) return;
            if (ok) appRoot[p + "Dirty"] = false;
            e.then = null;
            if (then) busy = false;
            showToast(err || (d && d.message) || (ok ? tr("Done") : tr("Operation failed")), !ok);
            refreshStatus();
            if (ok && then) then();
        });
    }

    // For the page that goes away: changed, and not on its way to the backend
    function notSent(p) {
        return appRoot[p + "Dirty"] && !(appRoot[p + "Saving"] && edited[p].sent === appRoot[p + "EditGen"]);
    }

    function flushRcDuration(afterCb) { flushEdited("rcDur", afterCb); }
    function flushAhThresholds(afterCb) { flushEdited("ahThresh", afterCb); }

    // Home: saves first, and stays open when that does not work. The next tap closes in any case.
    function closeWhenSaved() {
        if (closeTried) { closeRequested(); return; }
        closeTried = true;
        flushAhThresholds(function() { flushRcDuration(function() { closeRequested(); }); });
    }

    Timer {
        id: rcDurSaveTimer
        interval: 1200
        repeat: false
        onTriggered: flushRcDuration(null)
    }

    function ventOnlyModeLabel(m) {
        if (m === "smart") return tr("Smart");
        if (m === "always") return tr("Always");
        return tr("Off");
    }

    function recircModeLabel(m) {
        if (m === "fresh") return tr("Fresh Air");
        if (m === "recirc") return tr("Recirculate");
        return tr("Stock");
    }

    function vehicleTypeLabel(t) {
        if (t === "ev") return tr("Detected: electric");
        if (t === "combustion") return tr("Detected: petrol or diesel");
        if (t === "hybrid") return tr("Detected: hybrid");
        if (t === "other") return tr("Detected: not electric");
        return tr("Not detected — showing everything");
    }

    function starModeLabel(m) {
        if (m === "control") return "App";
        if (m === "carplay") return "CarPlay/AA";
        if (m === "carplay_next") return tr("Switch Phone");
        if (m === "precond") return tr("Pre-cond.|label");
        if (m === "sli") return "SLI/ISLA";
        if (m === "script") return tr("Script");
        return tr("Off");
    }

    function starActionDesc(m) {
        if (m === "control" && hudshimActive) return tr("Opens %1", brandAppName);
        if (m === "control") return tr("Opens %1 (set ★ to Home in car Settings)", brandAppName);
        if (m === "carplay") return tr("Jumps to Apple CarPlay or Android Auto");
        if (m === "carplay_home") return tr("Opens CarPlay directly to the Home / App Grid");
        if (m === "carplay_maps") return tr("Opens CarPlay directly to Maps (falls back to AA)");
        if (m === "carplay_music") return tr("Opens Apple Music directly in CarPlay");
        if (m === "carplay_nowplaying") return tr("Opens CarPlay directly to Now Playing");
        if (m === "carplay_next") return tr("Cycles wireless CarPlay / Android Auto to the next paired phone");
        if (m === "climate") return tr("Opens the native Climate control screen");
        if (m === "precond") return tr("Toggles battery pre-conditioning with native pop-up");
        if (m === "sli") return tr("Sends Speed Limit Info (ISLA mute) pulse + pop-up");
        if (m === "script") return tr("Runs star.sh from /rw_data/ioniqapp or USB stick");
        return tr("Off — stock %1 setting only", brandName);
    }

    function hwKeyDesc(m, needsShim) {
        if (needsShim && !hudshimActive) {
            if (m !== "off") return tr("Saved — requires addioCable active (reboot once)");
            return tr("Off — requires addioCable (next reboot)");
        }
        return starActionDesc(m);
    }

    function hwKeyRow1() {
        return [
            { val: "off",           label: tr("Off"),          w: 82 },
            { val: "control",       label: "App",              w: 86 },
            { val: "carplay",       label: "CarPlay / AA",     w: 156 },
            { val: "carplay_home",  label: tr("CarPlay Home"), w: 162 },
            { val: "carplay_maps",  label: tr("CarPlay Maps"), w: 164 },
            { val: "carplay_music", label: tr("Apple Music"),  w: 162 }
        ];
    }

    function hwKeyRow2() {
        var r = [
            { val: "carplay_nowplaying", label: tr("Now Playing"),  w: 154 },
            { val: "carplay_next",       label: tr("Switch Phone"), w: 156 },
            { val: "climate",            label: tr("Climate"),      w: 126 },
            { val: "precond",            label: tr("Pre-cond."),    w: 132 },
            { val: "sli",                label: "SLI / ISLA",       w: 130 },
            { val: "script",             label: tr("Script"),       w: 114 }
        ];
        return r.filter(function(o) { return evFeatures || o.val !== "precond"; });
    }

    function cpScaleDesc(v) {
        if (v === "small")   return tr("Smaller text and buttons, more fits on the screen");
        if (v === "default") return tr("The size CarPlay picks for this screen");
        if (v === "medium")  return tr("Larger text and buttons");
        if (v === "large")   return tr("The largest text and buttons");
        if (v === "custom")  return tr("Set with a display.conf file, which is kept");
        return tr("%1 % - set by hand", v);
    }

    function aaDpiDesc(v) {
        if (!v || v === 0) return tr("Stock (240 DPI — Hyundai/Kia default)");
        if (v === 140) return tr("140 DPI — Compact (max map & split cards)");
        if (v === 160) return tr("160 DPI — Native 12.3\" (sharp widescreen sweet spot)");
        if (v === 180) return tr("180 DPI — Balanced (roomier map & easy tap targets)");
        if (v === 200) return tr("200 DPI — Medium (+20% space vs stock)");
        if (v === 280) return tr("280 DPI — Large (bigger text & icons)");
        return tr("Custom: %1 DPI", v);
    }

    function sliModeLabel(m) {
        if (m === "can4ae") return "CAN";
        if (m === "mute2s") return tr("Mute 2s");
        if (m === "oem") return "OEM";
        return tr("Off");
    }

    function autoHeatStatusLabel() {
        if (!ahEnabled && ahVentIgn === "off") return tr("Off");
        var n = 0;
        if (ahDrv !== "off") n++;
        if (ahWheel !== "off") n++;
        if (ahPas !== "off") n++;
        if (ahRl !== "off") n++;
        if (ahRr !== "off") n++;
        if (n === 0 && ahVentIgn !== "off" && ahDriverOnly === "off") return "≥ " + ahVentT1 + "°C";
        if (n === 0 && ahDriverOnly !== "off" && ahVentIgn === "off") return tr("Driver Only");
        if (ahDriverOnly !== "off") n++;
        if (ahVentIgn !== "off") return "< " + ahTLvl1 + "°C · ≥ " + ahVentT1 + "°C";
        return "< " + ahTLvl1 + "°C (" + n + ")";
    }

    function evPanelSlotLabel(s) {
        if (s === "compass") return tr("Compass");
        if (s === "clock") return tr("Clock");
        if (s === "ev") return "EV";
        return tr("Energy");
    }

    function bootLogoLabel(pid) {
        for (var i = 0; i < bootLogoPresets.length; i++) {
            if (bootLogoPresets[i].id === pid) {
                return tr(bootLogoPresets[i].label);
            }
        }
        return pid || "Stock";
    }
    Timer {
        id: pollTimer
        interval: backendOnline ? 5000 : 600
        repeat: true
        // Pause periodic status polling on Settings (Tab 6) while online; keep polling offline to auto-reconnect
        running: appRoot.visible && (currentTab !== 6 || !backendOnline) && !(typeof AppHomeModel !== "undefined" && AppHomeModel.isAtOtherApp)
        onTriggered: {
            if (!busy && !kbVisible) fetchStatus(false);
        }
    }

    Timer {
        id: toastTimer
        interval: 4500
        repeat: false
        onTriggered: toastText = ""
    }

    function clampAhTemp(v) {
        return Math.max(-25, Math.min(25, v));
    }

    function adjustAhThreshold(key, newVal) {
        if (!mayEdit("ahThresh")) return;
        var minVent = Math.max(10, Math.max(ahDrvT1, ahPasT1) + 2);
        if (key === "vent_t1") {
            ahVentT1 = Math.max(minVent, Math.min(40, newVal));
            if (ahVentT2 < ahVentT1) ahVentT2 = ahVentT1;
            if (ahVentT3 < ahVentT2) ahVentT3 = ahVentT2;
        } else if (key === "vent_t2") {
            ahVentT2 = Math.max(minVent, Math.min(40, newVal));
            if (ahVentT1 > ahVentT2) ahVentT1 = ahVentT2;
            if (ahVentT3 < ahVentT2) ahVentT3 = ahVentT2;
        } else if (key === "vent_t3") {
            ahVentT3 = Math.max(minVent, Math.min(40, newVal));
            if (ahVentT2 > ahVentT3) ahVentT2 = ahVentT3;
            if (ahVentT1 > ahVentT2) ahVentT1 = ahVentT2;
        } else {
            var nv = clampAhTemp(newVal);
            if (key === "t_wheel") {
                ahTWheel = nv;
            } else if (key === "t_lvl1") {
                ahTLvl1 = nv;
                ahDrvT1 = nv; if (ahDrvT2 > ahDrvT1) ahDrvT2 = ahDrvT1; if (ahDrvT3 > ahDrvT2) ahDrvT3 = ahDrvT2;
                ahPasT1 = nv; if (ahPasT2 > ahPasT1) ahPasT2 = ahPasT1; if (ahPasT3 > ahPasT2) ahPasT3 = ahPasT2;
                ahRlT1  = nv; if (ahRlT2  > ahRlT1)  ahRlT2  = ahRlT1;  if (ahRlT3  > ahRlT2)  ahRlT3  = ahRlT2;
                ahRrT1  = nv; if (ahRrT2  > ahRrT1)  ahRrT2  = ahRrT1;  if (ahRrT3  > ahRrT2)  ahRrT3  = ahRrT2;
                ahTLvl2 = ahDrvT2; ahTLvl3 = ahDrvT3;
            } else if (key === "t_lvl2") {
                ahTLvl2 = nv;
                ahDrvT2 = nv; if (ahDrvT1 < ahDrvT2) ahDrvT1 = ahDrvT2; if (ahDrvT3 > ahDrvT2) ahDrvT3 = ahDrvT2;
                ahPasT2 = nv; if (ahPasT1 < ahPasT2) ahPasT1 = ahPasT2; if (ahPasT3 > ahPasT2) ahPasT3 = ahPasT2;
                ahRlT2  = nv; if (ahRlT1  < ahRlT2)  ahRlT1  = ahRlT2;  if (ahRlT3  > ahRlT2)  ahRlT3  = ahRlT2;
                ahRrT2  = nv; if (ahRrT1  < ahRrT2)  ahRrT1  = ahRrT2;  if (ahRrT3  > ahRrT2)  ahRrT3  = ahRrT2;
                ahTLvl1 = ahDrvT1; ahTLvl3 = ahDrvT3;
            } else if (key === "t_lvl3") {
                ahTLvl3 = nv;
                ahDrvT3 = nv; if (ahDrvT2 < ahDrvT3) ahDrvT2 = ahDrvT3; if (ahDrvT1 < ahDrvT2) ahDrvT1 = ahDrvT2;
                ahPasT3 = nv; if (ahPasT2 < ahPasT3) ahPasT2 = ahPasT3; if (ahPasT1 < ahPasT2) ahPasT1 = ahPasT2;
                ahRlT3  = nv; ahRlT2 = nv; if (ahRlT1 < ahRlT3) ahRlT1 = ahRlT3;
                ahRrT3  = nv; ahRrT2 = nv; if (ahRrT1 < ahRrT3) ahRrT1 = ahRrT3;
                ahTLvl1 = ahDrvT1; ahTLvl2 = ahDrvT2;
            } else if (key === "drv_t1") {
                ahDrvT1 = nv; if (ahDrvT2 > ahDrvT1) ahDrvT2 = ahDrvT1; if (ahDrvT3 > ahDrvT2) ahDrvT3 = ahDrvT2;
                ahTLvl1 = ahDrvT1; ahTLvl2 = ahDrvT2; ahTLvl3 = ahDrvT3;
            } else if (key === "drv_t2") {
                ahDrvT2 = nv; if (ahDrvT1 < ahDrvT2) ahDrvT1 = ahDrvT2; if (ahDrvT3 > ahDrvT2) ahDrvT3 = ahDrvT2;
                ahTLvl1 = ahDrvT1; ahTLvl2 = ahDrvT2; ahTLvl3 = ahDrvT3;
            } else if (key === "drv_t3") {
                ahDrvT3 = nv; if (ahDrvT2 < ahDrvT3) ahDrvT2 = ahDrvT3; if (ahDrvT1 < ahDrvT2) ahDrvT1 = ahDrvT2;
                ahTLvl1 = ahDrvT1; ahTLvl2 = ahDrvT2; ahTLvl3 = ahDrvT3;
            } else if (key === "pas_t1") {
                ahPasT1 = nv; if (ahPasT2 > ahPasT1) ahPasT2 = ahPasT1; if (ahPasT3 > ahPasT2) ahPasT3 = ahPasT2;
            } else if (key === "pas_t2") {
                ahPasT2 = nv; if (ahPasT1 < ahPasT2) ahPasT1 = ahPasT2; if (ahPasT3 > ahPasT2) ahPasT3 = ahPasT2;
            } else if (key === "pas_t3") {
                ahPasT3 = nv; if (ahPasT2 < ahPasT3) ahPasT2 = ahPasT3; if (ahPasT1 < ahPasT2) ahPasT1 = ahPasT2;
            } else if (key === "rl_t1") {
                ahRlT1 = nv; if (ahRlT3 > ahRlT1) ahRlT3 = ahRlT1; ahRlT2 = ahRlT3;
            } else if (key === "rl_t3") {
                ahRlT3 = nv; ahRlT2 = nv; if (ahRlT1 < ahRlT3) ahRlT1 = ahRlT3;
            } else if (key === "rr_t1") {
                ahRrT1 = nv; if (ahRrT3 > ahRrT1) ahRrT3 = ahRrT1; ahRrT2 = ahRrT3;
            } else if (key === "rr_t3") {
                ahRrT3 = nv; ahRrT2 = nv; if (ahRrT1 < ahRrT3) ahRrT1 = ahRrT3;
            }
            minVent = Math.max(10, Math.max(ahDrvT1, ahPasT1) + 2);
            if (ahVentT1 < minVent) ahVentT1 = Math.min(40, minVent);
            if (ahVentT2 < ahVentT1) ahVentT2 = ahVentT1;
            if (ahVentT3 < ahVentT2) ahVentT3 = ahVentT2;
        }
        ahThreshEditGen += 1;
        ahThreshDirty = true;
        ahThreshFailed = false;
        ahSaveTimer.restart();
    }

    function ahThreshValues() {
        return "drv_t1=" + ahDrvT1 + ",drv_t2=" + ahDrvT2 + ",drv_t3=" + ahDrvT3
                  + ",pas_t1=" + ahPasT1 + ",pas_t2=" + ahPasT2 + ",pas_t3=" + ahPasT3
                  + ",rl_t1=" + ahRlT1 + ",rl_t2=" + ahRlT2 + ",rl_t3=" + ahRlT3
                  + ",rr_t1=" + ahRrT1 + ",rr_t2=" + ahRrT2 + ",rr_t3=" + ahRrT3
                  + ",t_wheel=" + ahTWheel
                  + ",vent_t1=" + ahVentT1 + ",vent_t2=" + ahVentT2 + ",vent_t3=" + ahVentT3;
    }

    Timer {
        id: ahSaveTimer
        interval: 5000
        repeat: false
        onTriggered: flushAhThresholds(null)
    }

    function selectHelp(key) {
        playBeep();
        helpTopic = (helpTopic === key) ? "" : key;
    }

    function getHelpSpec(key) {
        if (key === "cp_live") {
            return {
                title: tr("CarPlay Wireless"),
                summary: tr("Starts or pauses the head unit's wireless CarPlay & Android Auto access point and Bluetooth bridge live without rebooting."),
                options: [
                    { name: tr("ON (AP Active)"), desc: tr("Broadcasts the vehicle Wi-Fi access point and pairs automatically over Bluetooth for wireless projection.") },
                    { name: tr("OFF (Paused)"), desc: tr("Stops the CarPlay access point immediately so wlan0 can scan and join home Wi-Fi or a phone hotspot.") }
                ],
                note: tr("Tip: SSH on port 2222 works both over home Wi-Fi and while connected to the CarPlay AP.")
            };
        }
        if (key === "cp_boot") {
            return {
                title: tr("CarPlay auto-start on boot"),
                summary: tr("Controls whether the wireless projection bridge and AAC audio shim load automatically every time the car starts."),
                options: [
                    { name: tr("Enabled"), desc: tr("Preloads the glitch-free AAC audio shim and starts wireless projection automatically on every ignition boot.") },
                    { name: tr("Disabled"), desc: tr("Boots in stock wired-only projection mode and leaves Wi-Fi free for client connections.") }
                ],
                note: tr("If the head unit booted with auto-start disabled, enable it and reboot once so wireless AAC audio is loaded.")
            };
        }
        if (key === "cp_mode") {
            return {
                title: tr("Wireless Mode"),
                summary: tr("Chooses which wireless smartphone projection protocols are advertised by the head unit."),
                options: [
                    { name: tr("Both"), desc: tr("Accepts both Apple CarPlay and Android Auto phones wirelessly.") },
                    { name: tr("CarPlay Only"), desc: tr("Advertises wireless Apple CarPlay only (useful in households with both iPhone and Android phones).") },
                    { name: tr("Android Auto Only"), desc: tr("Advertises wireless Android Auto only.") }
                ],
                note: ""
            };
        }
        if (key === "cp_ev_pack") {
            return {
                title: tr("EV Routing Battery (kWh)"),
                summary: tr("Streams live battery state-of-charge and usable pack capacity to Apple Maps and Google Maps for automatic charging-stop planning."),
                options: [
                    { name: tr("Auto|ev"), desc: tr("Selects the standard usable pack size for your detected model (77.4 kWh E-GMP or 49.0 kWh Inster).") },
                    { name: tr("42 – 84 kWh"), desc: tr("Pins the exact usable battery capacity in kWh for accurate arrival SoC predictions.") },
                    { name: tr("Off|ev"), desc: tr("Stops sending EV battery telemetry to CarPlay and Android Auto navigation apps.") }
                ],
                note: ""
            };
        }
        if (key === "cp_ev_plug") {
            return {
                title: tr("EV Charging Plugs"),
                summary: tr("Tells Apple Maps and Google Maps which DC fast-charging connectors your vehicle supports when selecting charging stops."),
                options: [
                    { name: tr("Auto (CCS2)"), desc: tr("European / international Type 2 + CCS Combo 2 fast-charging profile.") },
                    { name: tr("CCS1 / NACS / CHAdeMO"), desc: tr("Selects North American CCS1, Tesla/NACS, or CHAdeMO connector filtering.") }
                ],
                note: ""
            };
        }
        if (key === "cp_ultra") {
            return {
                title: tr("CarPlay Climate & Car Page"),
                summary: tr("Exposes live Hyundai cabin climate, seat heaters, vehicle telemetry, and volume feedback directly inside CarPlay."),
                options: [
                    { name: tr("Off|ev"), desc: tr("Standard Apple CarPlay interface without vehicle climate integration.") },
                    { name: tr("View"), desc: tr("Read-only climate bar, live Car Page telemetry, and on-screen car volume indicator.") },
                    { name: tr("Temp"), desc: tr("Allows adjusting cabin temperature from CarPlay plus live Car Page and volume display.") },
                    { name: tr("Full"), desc: tr("Full two-way control of cabin temperature, HVAC modes, seat heating/cooling, and steering wheel heat.") }
                ],
                note: ""
            };
        }
        if (key === "cp_radio") {
            return {
                title: tr("CarPlay Radio (FM)"),
                summary: tr("Shows the FM stations your car receives in CarPlay's Radio app (experimental)."),
                options: [
                    { name: tr("Off|ev"), desc: tr("CarPlay has no app for the car's radio.") },
                    { name: tr("View"), desc: tr("Station list, current station and its text. Nothing is sent to the radio.") },
                    { name: tr("Full"), desc: tr("A tap on a station in CarPlay also starts it in the car.") }
                ],
                note: tr("With DAB, only the station that is on is shown. Pause turns the volume to 0 until you press Play.")
            };
        }
        if (key === "cp_style") {
            return {
                title: tr("CarPlay Climate Style"),
                summary: tr("Selects how CarPlay renders vehicle climate controls and native car apps on screen."),
                options: [
                    { name: tr("Classic"), desc: tr("Adds a compact climate bar along the bottom of CarPlay without re-pairing your iPhone.") },
                    { name: tr("Apps"), desc: tr("Adds dedicated Climate and Vehicle apps plus CarPlay wallpapers while keeping the standard dock.") },
                    { name: tr("Ultra"), desc: tr("Full next-generation CarPlay Ultra app layout (requires Forget This Car on iPhone and re-pairing once).") }
                ],
                note: ""
            };
        }
        if (key === "cp_dock") {
            return {
                title: tr("CarPlay Dock Position"),
                summary: tr("Sets where the CarPlay app shortcut bar sits on the widescreen display."),
                options: [
                    { name: tr("Auto|ev"), desc: tr("Uses the left side dock in standard CarPlay, or the bottom dock when CarPlay Climate is enabled.") },
                    { name: tr("Bottom"), desc: tr("Places a horizontal dock along the bottom edge (reconnect CarPlay to apply).") },
                    { name: tr("Side"), desc: tr("Places the vertical iOS dock on the driver side (reconnect CarPlay to apply).") }
                ],
                note: ""
            };
        }
        if (key === "cp_corners") {
            return {
                title: tr("CarPlay Display Corners"),
                summary: tr("Controls whether CarPlay rounds the four video corners or fills every pixel of the rectangular LCD."),
                options: [
                    { name: tr("Rounded"), desc: tr("Stock iOS rounded video corners with small black corner masks.") },
                    { name: tr("Square"), desc: tr("True edge-to-edge full-bleed video with no black corner triangles (reconnect CarPlay to apply).") }
                ],
                note: ""
            };
        }
        if (key === "cp_theme") {
            return {
                title: tr("Day / Night Mode"),
                summary: tr("Controls how wireless CarPlay and Android Auto switch between Day (light) and Night (dark) appearance. Applies live within 1 second with no reboot."),
                options: [
                    { name: tr("Hyundai UI"), desc: tr("Follows the head unit's White / Black display theme.") },
                    { name: tr("Light Sensor"), desc: tr("Follows the vehicle's headlight and tunnel ambient light sensor.") },
                    { name: tr("Dark if Either"), desc: tr("Switches to dark mode when either the car UI is dark or the light sensor detects a tunnel / night.") },
                    { name: tr("Dark"), desc: tr("Always requests dark appearance.") },
                    { name: tr("Light"), desc: tr("Always requests light appearance.") }
                ],
                note: tr("In Apple CarPlay, open Settings -> Appearance and select Automatic (iOS defaults to Always Dark and ignores car night-mode updates until set to Automatic).")
            };
        }
        if (key === "cp_hotspot") {
            return {
                title: tr("Car Hotspot Wi-Fi"),
                summary: tr("The Wi-Fi the car opens for wireless CarPlay and Android Auto. Change it only if sound and picture stop for a moment again and again."),
                options: [
                    { name: tr("Automatic"), desc: tr("5 GHz with the channel width that fits your region. Best for most cars.") },
                    { name: tr("5 GHz, narrow"), desc: tr("A 20 MHz channel: slower, but it can reach the phone better. Try this first.") },
                    { name: tr("2.4 GHz"), desc: tr("Longer range, but slower and shared with Bluetooth. Only as a test.") }
                ],
                note: tr("Takes effect after a restart of the screen.")
            };
        }
        if (key === "cp_scale" || key === "cp_scale_ultra") {
            return {
                title: key === "cp_scale" ? tr("CarPlay Display Scale") : tr("CarPlay Ultra Display Scale"),
                summary: key === "cp_scale"
                         ? tr("How large CarPlay draws its text and buttons. The picture stays sharp and fills the same space.")
                         : tr("The size of text and buttons in the full-screen Ultra style. In Split Screen the setting of normal CarPlay counts."),
                options: [
                    { name: tr("Small"), desc: cpScaleDesc("small") },
                    { name: tr("Default"), desc: cpScaleDesc("default") },
                    { name: tr("Medium"), desc: cpScaleDesc("medium") },
                    { name: tr("Large"), desc: cpScaleDesc("large") }
                ],
                note: tr("Experimental: the iPhone may change the size only in steps, and Ultra may ignore it. Disconnect and reconnect the phone to apply.")
            };
        }
        if (key === "skip_confirm") {
            return {
                title: tr("Auto-confirm safety disclaimer"),
                summary: tr("Automatically dismisses the startup driver profile and safety disclaimer screen so the head unit is ready without tapping Confirm."),
                options: [
                    { name: tr("Enabled"), desc: tr("Confirms the active profile automatically right after boot.") },
                    { name: tr("Disabled"), desc: tr("Leaves the factory Hyundai Confirm countdown screen untouched.") }
                ],
                note: ""
            };
        }
        if (key === "auto_proj") {
            return {
                title: tr("Auto-open CarPlay / Android Auto"),
                summary: tr("Automatically brings wireless CarPlay or Android Auto to the foreground as soon as your phone connects after startup."),
                options: [
                    { name: tr("Enabled"), desc: tr("Switches from the Hyundai Home screen straight into CarPlay or Android Auto once projection links.") },
                    { name: tr("Disabled"), desc: tr("Keeps projection connected in the background on the Home screen until you tap CarPlay / Android Auto.") }
                ],
                note: ""
            };
        }
        if (key === "mute_pause") {
            return {
                title: tr("Pause music while muted (CarPlay)"),
                summary: tr("Pauses the music, podcast or audiobook on the iPhone when you mute the car with the steering wheel button, and goes on when you unmute."),
                options: [
                    { name: tr("Enabled"), desc: tr("Unmuting only takes back the pause of the mute button. What you paused, started or chose yourself since then stays as it is, and so does everything during a call.") },
                    { name: tr("Disabled"), desc: tr("Factory behavior: muting only turns off the sound.") }
                ],
                note: tr("Wireless CarPlay only, and needs an addioCable version with this feature. After switching it on, disconnect CarPlay once and connect it again.")
            };
        }
        if (key === "dual_nav") {
            return {
                title: tr("Dual Navigation (Built-in + CarPlay / AA)"),
                summary: tr("Allows built-in Hyundai/Kia navigation (e.g. for EV battery preconditioning or speed cameras) and CarPlay / Android Auto navigation (Waze, Google Maps, Apple Maps) to run simultaneously without canceling each other."),
                options: [
                    { name: tr("Enabled"), desc: tr("Keeps both routes active at the same time.") },
                    { name: tr("Disabled"), desc: tr("Factory behavior: starting navigation in one cancels the other.") }
                ],
                note: tr("Requires addioCable installed (takes effect live for wireless & wired projection).")
            };
        }
        if (key === "tbt_source") {
            return {
                title: tr("Cluster / HUD Directions Source"),
                summary: tr("Chooses which navigation system draws Turn-by-Turn arrows and distance in the instrument cluster and Head-Up Display."),
                options: [
                    { name: tr("Phone (CarPlay / AA)"), desc: tr("Displays Apple Maps / Google Maps directions from CarPlay / Android Auto on the cluster and HUD.") },
                    { name: tr("Built-in Navigation"), desc: tr("Keeps factory Hyundai/Kia navigation arrows on the cluster and HUD (ideal when using Dual Navigation or Waze).") }
                ],
                note: tr("Requires addioCable installed (takes effect live with no reboot).")
            };
        }
        if (key === "aa_dpi") {
            return {
                title: tr("Android Auto Display Scale (DPI)"),
                summary: tr("Changes the logical density reported to Android Auto on the 12.3\" 1920x720 widescreen. Lower DPI shows more map area and Coolwalk cards; higher DPI enlarges text and buttons."),
                options: [
                    { name: tr("Stock"), desc: tr("Hyundai/Kia factory 240 DPI density.") },
                    { name: "140 / 160 DPI", desc: tr("140 = compact max map; 160 = native 12.3\" sharp widescreen sweet spot.") },
                    { name: "180 / 200 / 280 DPI", desc: tr("180 = balanced; 200 = +20% space vs stock; 280 = larger text & icons.") }
                ],
                note: tr("Active wireless Android Auto reconnects automatically in ~2 seconds to apply the new scale (no reboot needed).")
            };
        }
        if (key === "fast_boot") {
            return {
                title: tr("Fast Boot (Navigation later)"),
                summary: tr("Reorders cold-boot service startup so the Home screen and wireless projection become interactive roughly 10 seconds sooner."),
                options: [
                    { name: tr("Enabled"), desc: tr("Shows the Home screen first and launches stock Hyundai Navigation right afterwards in the background.") },
                    { name: tr("Disabled"), desc: tr("Uses the factory boot sequence that waits for stock Navigation before showing Home.") }
                ],
                note: ""
            };
        }
        if (key === "ota_block") {
            return {
                title: tr("Block OTA Updates"),
                summary: tr("Prevents background over-the-air firmware updates from overwriting root access while keeping Bluelink remote services and SOS working normally."),
                options: [
                    { name: tr("Enabled"), desc: tr("Blocks the head-unit OTA update client while leaving Bluelink telematics and eCall/SOS untouched.") },
                    { name: tr("Disabled"), desc: tr("Allows Hyundai over-the-air software downloads as normal.") }
                ],
                note: ""
            };
        }
        if (key === "ssh_access") {
            return {
                title: tr("SSH Access (Dropbear)"),
                summary: tr("Runs the lightweight Dropbear SSH daemon on TCP port 2222 for diagnostics and command-line access."),
                options: [
                    { name: tr("Enabled"), desc: tr("Accepts SSH connections on port 2222 over either client Wi-Fi or the CarPlay Wi-Fi AP.") },
                    { name: tr("Disabled"), desc: tr("Stops the Dropbear SSH process immediately.") }
                ],
                note: ""
            };
        }
        if (key === "wifi_jump") {
            return {
                title: tr("Wi-Fi Connections"),
                summary: tr("Opens the Wi-Fi scanner and saved networks manager to join a home network or phone hotspot."),
                options: [
                    { name: tr("Scan & Connect"), desc: tr("Pauses the CarPlay AP if active, scans 2.4 / 5 GHz networks, and saves WPA2 credentials.") }
                ],
                note: ""
            };
        }
        if (key === "ah_main") {
            return {
                title: tr("Ignition Auto-Heat & Seat Cool (°C)"),
                summary: tr("Automatically warms or cools seats and the steering wheel once per startup based on outside temperature and live door occupancy, and shares these exact °C thresholds with Bluelink Auto °C."),
                options: [
                    { name: tr("Off / Auto / Door / Always"), desc: tr("Driver & Wheel run in Auto; Passenger & Rear seats can trigger only when their door opens (Door) or on every cold start (Always).") },
                    { name: tr("Driver Only (Solo)"), desc: tr("Engages Driver-Only HVAC airflow automatically when no passenger doors open.") },
                    { name: tr("Seat Cool (≥ °C)"), desc: tr("Auto-ventilates front seats on warm startups (Off, Driver, Door, or Both) using non-overlapping ≥ Low / Med / High °C thresholds.") },
                    { name: tr("Shared °C Thresholds"), desc: tr("Cold (< °C) and Seat Cool (≥ °C) thresholds are enforced at least 2 °C apart and reused directly by Bluelink Auto °C.") }
                ],
                note: tr("Tip: Manual button presses on the console are never overridden after the initial startup trigger.")
            };
        }
        if (key === "rc_vent_only") {
            return {
                title: tr("Summer Vent-Only Mode"),
                summary: tr("Lets Bluelink flush trapped hot cabin air using fresh outside air without running the A/C compressor or PTC cabin heater."),
                options: [
                    { name: tr("Off"), desc: tr("Standard Bluelink behavior — uses A/C cooling and PTC heating normally on every remote start.") },
                    { name: tr("Smart"), desc: tr("Normal Bluelink climate starts run normal A/C cooling or heating unchanged, and Max Cooling keeps full A/C cooling. Tapping Max Heating in Bluelink runs fresh-air Vent-Only (A/C, heater, defrost & wheel heat OFF) when outside temperature is at or above your Seat Cool Low °C threshold, or normal Max Heating when colder.") },
                    { name: tr("Always"), desc: tr("Forces fresh-air fan ventilation (A/C & heater OFF) on every Bluelink start, except when Front Defrost is requested for windshield safety.") }
                ],
                note: ""
            };
        }
        if (key === "rc_recirc") {
            return {
                title: tr("Air Intake / Recirculation"),
                summary: tr("Controls the HVAC outside air intake damper during Bluelink remote climatization."),
                options: [
                    { name: tr("Stock"), desc: tr("Leaves intake control to the factory climate controller (Vent-Only automatically selects Fresh Air).") },
                    { name: tr("Fresh Air"), desc: tr("Forces outside air intake open to expel hot, stale cabin air faster.") },
                    { name: tr("Recirculate"), desc: tr("Closes the outside intake flap to maximize A/C cool-down or cabin warm-up in dusty or polluted areas.") }
                ],
                note: ""
            };
        }
        if (key === "rc_seat_heat") {
            return {
                title: tr("Front Seat Heating (Cold)"),
                summary: tr("Automatically warms the front seats during Bluelink remote climate starts."),
                options: [
                    { name: tr("Off"), desc: tr("Leaves remote front seat heating off.") },
                    { name: tr("Auto °C"), desc: tr("Uses the exact Driver, Passenger, and Steering Wheel cold temperature thresholds from Ignition & °C — no duplicate settings, and never turns on in warm weather.") },
                    { name: tr("Low / Med / High"), desc: tr("Requests a fixed heating level on cold Bluelink starts.") }
                ],
                note: ""
            };
        }
        if (key === "rc_seat_vent") {
            return {
                title: tr("Front Seat Ventilation (Summer)"),
                summary: tr("Automatically ventilates the front seats during warm or Vent-Only Bluelink remote climate starts."),
                options: [
                    { name: tr("Off"), desc: tr("Leaves remote front seat ventilation off.") },
                    { name: tr("Auto °C"), desc: tr("Uses the Seat Cool outside temperature thresholds (≥ Low / Med / High °C) from Ignition & °C — can be left on Auto °C year-round alongside Seat Heating Auto °C with zero conflict.") },
                    { name: tr("Low / Med / High"), desc: tr("Requests a fixed seat ventilation level on summer or Vent-Only Bluelink starts.") }
                ],
                note: ""
            };
        }
        if (key === "rc_duration") {
            return {
                title: tr("Climatization Time (Min / Max)"),
                summary: tr("Sets the minimum and maximum runtime from 15 min up to 24 h (using 15m, 30m, 1h, and 3h steps with wrap-around across 15 min ↔ 24 h)."),
                options: [
                    { name: tr("Min"), desc: tr("Guaranteed minimum runtime before the watcher checks whether the cabin has reached target temperature.") },
                    { name: tr("Max"), desc: tr("Maximum total runtime (up to 24 h); stops automatically between Min and Max once the cabin AUTO blower tapers down.") },
                    { name: tr("Safety Stops"), desc: tr("Stops immediately on door unlock or open, vehicle READY / gear shift, or if HV battery drops below 20%.") }
                ],
                note: tr("Tip: If you do not want climatization to stop early when the cabin settles, simply set Min = Max = your desired time (for example 2 h / 2 h).")
            };
        }
        if (key === "rc_log") {
            return {
                title: tr("%1 Remote Climate Log", brandConnect),
                summary: tr("Records Bluelink TmsRemoteApp climate requests, CAN 0x4A2 HVAC frames, and duration extensions to remote-climate.log for diagnostics."),
                options: [
                    { name: tr("ON"), desc: tr("Logs remote climate start/stop events and HVAC state transitions (viewable under Tools & Logs).") },
                    { name: tr("Off"), desc: tr("Disables diagnostic logging during normal everyday use.") }
                ],
                note: ""
            };
        }
        if (key === "precond") {
            return {
                title: tr("Manual Battery Pre-conditioning"),
                summary: tr("Triggers high-voltage battery pack heating on demand before DC fast charging without entering a charger in stock Hyundai Navigation."),
                options: [
                    { name: tr("ON"), desc: tr("Sends CAN pre-conditioning requests for up to your chosen max duration (30, 45, or 60 min; re-arms automatically at 30 min) when battery temperature is below ~21 °C.") },
                    { name: tr("Off"), desc: tr("Stops manual battery heating immediately.") }
                ],
                note: tr("Requires Battery Conditioning Mode enabled in the car's EV Settings and sufficient HV battery SoC.")
            };
        }
        if (key === "auto_precond") {
            return {
                title: tr("Auto Preconditioning (Google / Apple Maps)"),
                summary: tr("Automatically starts and stops HV battery pre-conditioning when navigating to a >= 50 kW DC fast charger in Google Maps (Android Auto) or Apple Maps EV Routing (CarPlay)."),
                options: [
                    { name: tr("Enabled"), desc: tr("Triggers heating automatically when approaching a DC fast charger with battery temp < 20 °C and SoC >= %1%, and stops when leaving the route or arriving.", precondMinSoc) },
                    { name: tr("Min SoC (15%–30%)"), desc: tr("Sets the minimum HV battery SoC required for automatic pre-conditioning (e.g. 17% for newer E-GMP BMS, 20% default for older BMS).") },
                    { name: tr("Disabled"), desc: tr("Only manual battery pre-conditioning or stock Hyundai Navigation triggers battery heating.") }
                ],
                note: tr("Requires addioCable installed (writes /rw_data/om/aa-precond & aa-precond-min-soc; takes effect live with no reboot).")
            };
        }
        if (key === "star_console") {
            return {
                title: tr("Physical Star (★) Button"),
                summary: tr("Assigns a one-press custom shortcut to the center-console Favorite (★) hardware button."),
                options: [
                    { name: tr("Off"), desc: tr("Uses only the stock Hyundai Custom Button ★ assignment.") },
                    { name: tr("App / CarPlay / AA"), desc: tr("Opens IONIQ Control directly or jumps straight into Apple CarPlay / Android Auto.") },
                    { name: tr("Pre-cond. / SLI / Script"), desc: tr("Toggles manual battery pre-conditioning, mutes Speed Limit Info (ISLA), or executes your custom star.sh script.") }
                ],
                note: tr("Set the console ★ button to Home in Hyundai Settings → Button so presses are intercepted cleanly.")
            };
        }
        if (key === "star_wheel") {
            return {
                title: tr("Steering-Wheel Star (★) Button"),
                summary: tr("Assigns an independent custom shortcut to the steering-wheel Favorite (★) button while driving."),
                options: [
                    { name: tr("Off"), desc: tr("Keeps the stock steering-wheel ★ function.") },
                    { name: tr("App / CarPlay / AA"), desc: tr("Opens IONIQ Control or switches immediately to CarPlay / Android Auto.") },
                    { name: tr("Pre-cond. / SLI / Script"), desc: tr("Toggles battery pre-conditioning, sends an ISLA speed-limit mute pulse, or runs star.sh.") }
                ],
                note: ""
            };
        }
        if (key === "star_toggle") {
            return {
                title: tr("Press Star (★) Again for Home"),
                summary: tr("Works with remapped buttons set to App, CarPlay / AA, or Climate. Pressing again returns to Home (or back to CarPlay / AA from Climate). CarPlay sub-page shortcuts stay inside CarPlay so you can switch apps directly."),
                options: [],
                note: ""
            };
        }
        if (key === "map_key") {
            return {
                title: tr("Console MAP Button"),
                summary: tr("Intercepts the physical center-console MAP button before Hyundai Navigation opens and runs your chosen shortcut instead."),
                options: [
                    { name: tr("Off"), desc: tr("Keeps the stock Hyundai MAP button behavior.") },
                    { name: tr("CarPlay Shortcuts"), desc: tr("Jumps straight into CarPlay Home / Apps, Maps, Apple Music, or Now Playing (falls back to Android Auto when active).") },
                    { name: tr("Climate / App / Actions"), desc: tr("Opens the native Climate screen, IONIQ Control, pre-conditioning, SLI mute, or your custom star.sh script.") }
                ],
                note: tr("Requires addioCable's early-boot shim (active immediately on AIO installs; reboot once after upgrading).")
            };
        }
        if (key === "nav_key") {
            return {
                title: tr("Console NAV Button"),
                summary: tr("Intercepts the physical center-console NAV button independently from MAP — ideal for CarPlay Home / App Grid, Maps, or Climate."),
                options: [
                    { name: tr("Off"), desc: tr("Keeps the stock Hyundai NAV button behavior.") },
                    { name: tr("CarPlay Shortcuts"), desc: tr("Jumps straight into CarPlay Home / Apps, Maps, Apple Music, or Now Playing (falls back to Android Auto when active).") },
                    { name: tr("Climate / App / Actions"), desc: tr("Opens the native Climate screen, IONIQ Control, pre-conditioning, SLI mute, or your custom star.sh script.") }
                ],
                note: tr("Requires addioCable's early-boot shim (active immediately on AIO installs; reboot once after upgrading).")
            };
        }
        if (key === "media_key") {
            return {
                title: tr("Console MEDIA Button"),
                summary: tr("Intercepts the physical center-console MEDIA button independently — ideal for jumping straight to Apple Music or Now Playing in CarPlay."),
                options: [
                    { name: tr("Off"), desc: tr("Keeps the stock Hyundai MEDIA button behavior.") },
                    { name: tr("CarPlay Shortcuts"), desc: tr("Jumps straight into CarPlay Home / Apps, Maps, Apple Music, or Now Playing (falls back to Android Auto when active).") },
                    { name: tr("Climate / App / Actions"), desc: tr("Opens the native Climate screen, IONIQ Control, pre-conditioning, SLI mute, or your custom star.sh script.") }
                ],
                note: tr("Requires addioCable's early-boot shim (active immediately on AIO installs; reboot once after upgrading).")
            };
        }
        if (key === "mode_key") {
            return {
                title: tr("Steering-Wheel MODE Button"),
                summary: tr("Intercepts the steering-wheel MODE button (instead of cycling FM/DAB/BT sources) and triggers your chosen shortcut while driving."),
                options: [
                    { name: tr("Off"), desc: tr("Keeps the stock steering-wheel audio source cycling.") },
                    { name: tr("CarPlay Shortcuts"), desc: tr("Jumps straight into CarPlay Home / Apps, Maps, Apple Music, or Now Playing (falls back to Android Auto when active).") },
                    { name: tr("Climate / App / Actions"), desc: tr("Opens Climate, IONIQ Control, battery pre-conditioning, SLI mute, or star.sh.") }
                ],
                note: tr("Requires addioCable's early-boot shim (active immediately on AIO installs; reboot once after upgrading).")
            };
        }
        if (key === "swrc_swap") {
            return {
                title: tr("Reverse Steering-Wheel Track Controls"),
                summary: tr("Swaps the steering-wheel Seek/Track rocker so pushing Up skips to the Next track and pushing Down goes to the Previous track — for both short presses and long fast-forward/rewind."),
                options: [
                    { name: tr("Enabled"), desc: tr("Up = Next Track / Fast-Forward, Down = Previous Track / Rewind across CarPlay, Android Auto, Radio, Bluetooth, and USB.") },
                    { name: tr("Disabled"), desc: tr("Keeps Hyundai/Kia's factory rocker direction (Up = Previous, Down = Next).") }
                ],
                note: tr("Takes effect live with no reboot when addioCable is installed (reboot once after upgrading addioCable).")
            };
        }
        if (key === "statusbar") {
            return {
                title: tr("Status Bar Quick Buttons"),
                summary: tr("Adds native quick-action icons (CarPlay shortcut and EV battery pre-conditioning toggle) into Hyundai's top status bar via a non-persistent tmpfs bind mount."),
                options: [
                    { name: tr("Enabled"), desc: tr("Displays one-tap CarPlay and Battery icons in the top bar across Hyundai screens.") },
                    { name: tr("Disabled"), desc: tr("Restores the unmodified factory Hyundai top status bar.") }
                ],
                note: ""
            };
        }
        if (key === "evpanel") {
            return {
                title: tr("Split-Screen EV Dashboard"),
                summary: tr("Replaces one of the right-hand Split-Screen widget cards with a live EV power, efficiency, 12V battery, and pack temperature dashboard."),
                options: [
                    { name: tr("Off"), desc: tr("Keeps all factory Hyundai Split-Screen cards.") },
                    { name: tr("Energy / Compass / Clock / EV"), desc: tr("Chooses which host Split-Screen card displays the live EV telemetry panel (reboot once after changing host slot).") },
                    { name: tr("Upper display (Power / Consumption / Next Stop)"), desc: tr("Choose the top section of the Split-Screen EV Dashboard, including live Next Stop ETA from CarPlay / Android Auto and the Just-in-Time Battery Preconditioning advisor. You can also tap the top of the panel to cycle views anytime.") }
                ],
                note: ""
            };
        }
        if (key === "fuelpanel") {
            return {
                title: tr("Side panel"),
                summary: tr("Shows live engine speed, engine temperature, fuel use and trip data on one of the Split-Screen cards. It only reads what the car already sends."),
                options: [
                    { name: tr("Off"), desc: tr("Keeps all factory Hyundai Split-Screen cards.") },
                    { name: tr("Compass") + " / " + tr("Clock"), desc: tr("Chooses the card that shows the panel. Turn that card on in the car's Split Screen settings and reboot once after switching.") }
                ],
                note: ""
            };
        }
        if (key === "drivedata") {
            return {
                title: tr("Drive data (beta)"),
                summary: tr("Shows acceleration, 0–100 and 80–120 km/h times and, on petrol cars, fuel use. It only reads what the car already sends."),
                options: [
                    { name: tr("Off"), desc: tr("Nothing is read or calculated.") }
                ],
                note: tr("Decoded from the car's CAN data and checked on one recording of a drive in an Inster. Not yet confirmed on other cars.")
            };
        }
        if (key === "service") {
            return {
                title: tr("Service reminder"),
                summary: tr("Shows a pop-up after you start the engine when the next service is close. The distance comes from the car's own service interval."),
                options: [
                    { name: tr("Off"), desc: tr("No reminder.") },
                    { name: "500 / 1000 / 2000 km", desc: tr("Reminds you once a day when fewer km than this are left.") }
                ],
                note: tr("The car sends this distance only when it starts, so it can take one drive to appear.")
            };
        }
        if (key === "sli") {
            return {
                title: tr("Speed Limit Info (SLI) on Ignition"),
                summary: tr("Automatically switches EU UNECE Intelligent Speed Limit Assist (ISLA) from overspeed chimes to silent visual-only Speed Limit Info once after each ignition start."),
                options: [
                    { name: tr("Off"), desc: tr("Leaves factory EU speed-limit acoustic warnings enabled on startup.") },
                    { name: tr("OEM"), desc: tr("Calls the head unit's native D-Bus vrSetISLA voice-command handler once after startup.") },
                    { name: tr("Mute 2s"), desc: tr("Simulates the steering-wheel 2-second Mute hold shortcut once per ignition cycle.") },
                    { name: tr("CAN"), desc: tr("Sends direct CAN + OEM ISLA mode frames automatically on ignition.") }
                ],
                note: tr("Tap Test while the car is in READY mode to verify which method works best on your model year.")
            };
        }
        if (key === "sli3mode") {
            return {
                title: tr("3-Mode ISLA CAN Fallback (0x04AE)"),
                summary: tr("Lets the immediate SLI apply send the 3-mode ISLA CAN frame (0x04AE) on cars whose USM family is not auto-detected (for example Tucson NX4), so the cluster updates without waiting for a reboot."),
                options: [
                    { name: tr("Off"), desc: tr("CAN frames are refused on cars that are not confirmed yet; SLI still applies at the next ignition or reboot.") },
                    { name: tr("On"), desc: tr("Sends the 0x04AE frame confirmed on a 2024 Elantra. Verify the cluster behavior on your car after enabling.") }
                ],
                note: tr("Only affects SLI mode OEM and CAN. Turn it off if your cluster behaves oddly.")
            };
        }
        if (key === "camnav") {
            return {
                title: tr("Speed Camera Alerts (POI)"),
                summary: tr("Keeps the stock Navigation app alive in the background while you drive with Apple CarPlay or Android Auto, so the cluster keeps showing speed camera warnings from the map data."),
                options: [
                    { name: tr("Off"), desc: tr("Camera alerts only appear while the stock Navigation is on the screen.") },
                    { name: tr("On"), desc: tr("Relaunches Navigation in the background (it never takes over the screen) while a phone is projecting.") }
                ],
                note: tr("Camera data comes from the stock Navigation maps, so it cannot show cameras that only your phone app knows about.")
            };
        }
        if (key === "selfota") {
            return {
                title: tr("App update"),
                summary: tr("Checks IONIQ Tools updates over the car's own Wi-Fi internet and installs them live without a reboot. Downloads are verified against the bundle checksums, and the previous version is kept for rollback."),
                options: [
                    { name: tr("Check"), desc: tr("Asks the project's GitHub releases once. Needs car Wi-Fi with internet.") },
                    { name: tr("Install"), desc: tr("Downloads the new version, verifies it and installs it the same way as the USB stick, then reloads the Home screen.") },
                    { name: tr("Auto"), desc: tr("Checks once a day in the background when car Wi-Fi has internet and shows a pop-up when a new version exists.") }
                ],
                note: tr("Installing never touches Hyundai firmware files, and a failed install can be rolled back over SSH.")
            };
        }
        if (key === "faw") {
            return {
                title: tr("Forward Attention Warning (FAW)"),
                summary: tr("Automatically disables the steering-column camera Forward Attention Warning (driver gaze alert) once after each ignition start — without overriding manual re-enabling later in the drive."),
                options: [
                    { name: tr("Enabled"), desc: tr("Uses the head unit's native AppSetup Driver Attention setting (and vehicle-matched CAN fallback before first reboot) once per ignition cycle. Safely skipped on cars without an attention camera.") },
                    { name: tr("Disabled"), desc: tr("Leaves factory Forward Attention Warning enabled on startup.") }
                ],
                note: tr("Tap Test while the car is in READY mode to verify it disables immediately (reboot once after enabling for native AppSetup auto-off on every cold boot).")
            };
        }
        if (key === "lka") {
            return {
                title: tr("Lane Safety on Ignition"),
                summary: tr("Automatically switches Lane Keeping Assist (LKA) to Warning Only or Off once after each ignition start, without overriding manual steering-wheel Lane button presses later in the drive."),
                options: [
                    { name: tr("Stock"), desc: tr("Leaves factory Lane Safety behavior enabled on startup.") },
                    { name: tr("Warning Only"), desc: tr("Switches Lane Safety to Lane Departure Warning (LDW) on cars with multi-option Lane Safety, or Off on GSR2 2-state cars.") },
                    { name: tr("Off"), desc: tr("Turns Lane Safety off once per ignition start via the head unit's native AppSetup setting.") }
                ],
                note: tr("Only applies while parked (skipped while driving to avoid GSR2 safety popups). Restart the screen once after first enabling so the native AppSetup bridge loads at startup.")
            };
        }
        if (key === "hud_brightness") {
            return {
                title: tr("HUD Auto-Brightness"),
                summary: tr("Automatically adjusts the Head-Up Display brightness (levels 1-20) to match either the instrument cluster illumination dimmer or Day / Night light sensor transitions."),
                options: [
                    { name: tr("Off"), desc: tr("Leaves HUD brightness fully manual in the factory Vehicle -> Head-Up Display menu.") },
                    { name: tr("Follow Cluster"), desc: tr("Mirrors the instrument cluster illumination level (1-20) plus your chosen offset (-5 to +5).") },
                    { name: tr("Day / Night"), desc: tr("Switches automatically between your chosen Day (1-20) and Night (1-20) brightness levels when headlights or tunnels trigger night mode.") }
                ],
                note: tr("Safely skipped on vehicles without a Head-Up Display. Reboot once after first enabling so the native AppSetup display bridge loads at startup.")
            };
        }
        if (key === "lang") {
            return {
                title: tr("Language / Lingua"),
                summary: tr("Changes the display language of IONIQ Control, backend toast notifications, and the on-screen touch keyboard immediately without rebooting."),
                options: [
                    { name: tr("Persistent Preference"), desc: tr("Saved in /rw_data/ioniqapp/settings.conf and remembered across reboots.") }
                ],
                note: ""
            };
        }
        if (key === "vehicle_type") {
            return {
                title: tr("Vehicle Type"),
                summary: tr("Controls whether EV-only features (EV routing telemetry, battery pre-conditioning, 24 h climatization time, and Split-Screen EV dashboard) are shown."),
                options: [
                    { name: tr("Auto|ev"), desc: tr("Detects your powertrain automatically from the head unit's vehicle configuration.") },
                    { name: tr("Electric"), desc: tr("Shows all EV battery, charging, and remote climatization controls.") },
                    { name: tr("Petrol / Hybrid"), desc: tr("Hides high-voltage EV-only rows for combustion and hybrid models.") }
                ],
                note: ""
            };
        }
        if (key === "sys_info") {
            return {
                title: tr("System Information"),
                summary: tr("Displays the installed IONIQ Control version, Gen5W_L firmware build, Day/Night theme state, and local root backend health."),
                options: [
                    { name: tr("Automatic Day / Night"), desc: tr("Follows the instrument cluster dimmer and headlight sensor live via AppHomeModel.") },
                    { name: tr("Local Backend (127.0.0.1:8787)"), desc: tr("Executes privileged head-unit actions locally on the loopback interface with zero external network exposure.") }
                ],
                note: ""
            };
        }
        return null;
    }

    Component {
        id: helpDetailComp
        Item {
            anchors.fill: parent
            property var spec: appRoot.getHelpSpec(appRoot.helpTopic)

            Connections {
                target: appRoot
                onHelpTopicChanged: helpFlick.contentY = 0
            }

            Item {
                x: 28; y: 14; width: parent.width - 56; height: 48

                Text {
                    anchors.left: parent.left
                    anchors.right: helpCloseBtn.left; anchors.rightMargin: 12
                    anchors.verticalCenter: parent.verticalCenter
                    text: spec ? spec.title : ""
                    color: cTextStrong
                    font.family: "HKMC_FONT_B"
                    font.pixelSize: fs(25)
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: 18
                    elide: Text.ElideRight
                }

                Rectangle {
                    id: helpCloseBtn
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    width: 124; height: 42; radius: 10
                    color: helpCloseMa.pressed ? cBtnPressed : cBtnBg
                    border.color: helpCloseMa.pressed ? cAccent : cBtnBorder
                    border.width: 1
                    Text {
                        anchors.centerIn: parent
                        text: "×  " + tr("Close")
                        color: helpCloseMa.pressed ? cAccent : cText
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: fs(19)
                        width: parent.width - 14; height: parent.height
                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                    }
                    MouseArea {
                        id: helpCloseMa; anchors.fill: parent
                        onClicked: { playBeep(); appRoot.helpTopic = ""; }
                    }
                }
            }

            Rectangle {
                x: 28; y: 66; width: parent.width - 56; height: 1
                color: cDividerStrong
            }

            Flickable {
                id: helpFlick
                x: 28; y: 76; width: parent.width - 56; height: parent.height - 88
                contentWidth: width
                contentHeight: helpBodyCol.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: helpBodyCol
                    width: parent.width
                    spacing: 12

                    Text {
                        width: parent.width
                        text: spec ? spec.summary : ""
                        color: cText
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(20)
                        lineHeightMode: Text.FixedHeight; lineHeight: 28
                        wrapMode: Text.WordWrap
                    }

                    Rectangle {
                        visible: !!(spec && spec.options && spec.options.length > 0)
                        width: parent.width
                        height: helpOptsCol.height + 24
                        radius: 14
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1

                        Column {
                            id: helpOptsCol
                            x: 16; y: 12
                            width: parent.width - 32
                            spacing: 10

                            Repeater {
                                model: (spec && spec.options) ? spec.options : []
                                delegate: Column {
                                    width: helpOptsCol.width
                                    spacing: 2

                                    Text {
                                        width: parent.width
                                        text: modelData.name
                                        color: cAccent
                                        font.family: "HKMC_FONT_B"
                                        font.pixelSize: fs(19)
                                        wrapMode: Text.WordWrap
                                    }
                                    Text {
                                        width: parent.width
                                        text: modelData.desc
                                        color: cText
                                        font.family: "HKMC_FONT_R"
                                        font.pixelSize: fs(18)
                                        lineHeightMode: Text.FixedHeight; lineHeight: 25
                                        wrapMode: Text.WordWrap
                                    }
                                    Item {
                                        visible: index < ((spec && spec.options) ? (spec.options.length - 1) : 0)
                                        width: parent.width; height: 6
                                        Rectangle {
                                            anchors.bottom: parent.bottom
                                            width: parent.width; height: 1
                                            color: cDivider
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        visible: !!(spec && spec.note && spec.note.length > 0)
                        width: parent.width
                        height: helpNoteTxt.height + 20
                        radius: 12
                        color: cRailActiveBg
                        border.color: cAccent
                        border.width: 1

                        Text {
                            id: helpNoteTxt
                            x: 14; y: 10
                            width: parent.width - 28
                            text: (spec && spec.note) ? spec.note : ""
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(18)
                            lineHeightMode: Text.FixedHeight; lineHeight: 25
                            wrapMode: Text.WordWrap
                        }
                    }
                }
            }
        }
    }

    Component.onCompleted: {
        readBrandFallback();
        readLangFallback();
        fetchStatus(true);
        fetchSavedWifi();
    }

    Component.onDestruction: {
        ahSaveTimer.stop();
        rcDurSaveTimer.stop();
        if (notSent("ahThresh")) saveAndForget("/api/autoheat/set", ahThreshValues());
        if (notSent("rcDur")) saveAndForget("/api/rclimate/set", rcDurValues());
        isDestroyed = true;
        page.gone = true;
        pollTimer.stop();
        fastRevalidateTimer.stop();
        statusWatchdog.stop();
        requestWatchdog.stop();
        actionWatchdog.stop();
        scanWatchdog.stop();
        if (statusXhr) { try { statusXhr.abort(); } catch (e) {} statusXhr = null; }
        if (actionXhr) { try { actionXhr.abort(); } catch (e) {} actionXhr = null; }
        if (scanXhr) { try { scanXhr.abort(); } catch (e) {} scanXhr = null; }
    }

    // Until the first answer nothing is known: all switches would show "off", and a tap would change the wrong way.
    // The title bar with "Home" stays free. Without a good answer it goes away after 12 s.
    Rectangle {
        id: firstLoadCover
        objectName: "firstLoadCover"
        x: 0; y: 180; width: 1920; height: 540
        z: 9
        visible: initialLoadPending
        color: cBg
        MouseArea { anchors.fill: parent }
        Text {
            anchors.centerIn: parent
            text: tr("Loading...")
            color: cTextSub
            font.family: "HKMC_FONT_R"
            font.pixelSize: 34
        }
    }

    // =========================================================================
    // OEM TITLE BAR (y: 90..180, height: 90px)
    // =========================================================================
    Rectangle {
        id: titleBar
        x: 0; y: 90; width: 1920; height: 90
        color: cTitleBg
        z: 10

        Rectangle {
            anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
            height: 1; color: cDivider
        }

        // Left OEM Title Buttons
        Row {
            anchors.left: parent.left; anchors.leftMargin: 16
            anchors.verticalCenter: parent.verticalCenter
            spacing: 10

            Rectangle {
                width: 174; height: 68; radius: 14
                color: backMa.pressed ? cBtnPressed : cBtnBg
                border.color: backMa.pressed ? cAccent : cBtnBorder
                border.width: 1
                Text {
                    anchors.centerIn: parent
                    text: "<  Home"
                    color: backMa.pressed ? cAccent : cText
                    font.family: "HKMC_FONT_R"
                    font.pixelSize: 32
                }
                MouseArea {
                    id: backMa; anchors.fill: parent
                    onClicked: {
                        playBeep();
                        appRoot.closeWhenSaved();
                    }
                }
            }

            Rectangle {
                width: rebootNeeded ? 280 : 196; height: 68; radius: 14
                color: rbTopMa.pressed ? cBtnPressed : cBtnBg
                border.color: rebootNeeded ? cWarn : (rbTopMa.pressed ? cAccent : cBtnBorder)
                border.width: rebootNeeded ? 2 : 1
                Text {
                    anchors.centerIn: parent
                    text: rebootNeeded ? tr("Reboot (required)") : tr("Reboot")
                    color: rebootNeeded ? cWarn : (rbTopMa.pressed ? cAccent : cText)
                    font.family: rebootNeeded ? "HKMC_FONT_B" : "HKMC_FONT_R"
                    font.pixelSize: 30
                    width: parent.width - 16; height: parent.height
                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                    fontSizeMode: Text.HorizontalFit
                    minimumPixelSize: 24
                }
                MouseArea {
                    id: rbTopMa; anchors.fill: parent
                    onClicked: { playBeep(); rebootModalVisible = true; }
                }
            }
        }

        // Centered OEM Bold Title
        Text {
            anchors.centerIn: parent
            text: brandAppName
            color: cText
            font.family: "HKMC_FONT_B"
            font.pixelSize: 42
        }

        // Right Status Indicator Pill
        Row {
            anchors.right: parent.right; anchors.rightMargin: 28
            anchors.verticalCenter: parent.verticalCenter
            spacing: 12

            Rectangle {
                width: 12; height: 12; radius: 6
                anchors.verticalCenter: parent.verticalCenter
                color: !backendOnline ? (initialLoadPending ? cTextSub : cDanger) : (wifiConnected ? cTeal : cTextSub)
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, 640)
                horizontalAlignment: Text.AlignRight
                elide: Text.ElideRight
                textFormat: Text.PlainText
                text: !backendOnline
                      ? (initialLoadPending ? tr("Loading...") : tr("Service offline"))
                      : (wifiConnected ? (wifiSsid + (wifiIpv4 ? (" · " + wifiIpv4) : "")) : tr("Wi-Fi disconnected"))
                color: cTextSub
                font.family: "HKMC_FONT_R"
                font.pixelSize: fs(26)
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: 17
            }
        }

        Rectangle {
            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
            height: 2; color: cDividerStrong
        }
        Rectangle {
            x: 0; y: 90; width: 1920; height: 8
            gradient: Gradient {
                GradientStop { position: 0.0; color: th.titleShadow }
                GradientStop { position: 1.0; color: "#00000000" }
            }
        }
    }

    // =========================================================================
    // LEFT CATEGORY MENU (x: 0..380, y: 180..720) — 6 OOTB Hyundai Tabs
    // =========================================================================
    Rectangle {
        id: leftRail
        x: 0; y: 180; width: 380; height: 540
        color: cRailBg

        Column {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.right: parent.right

            Repeater {
                model: [
                    { title: "CarPlay & SSH", sub: tr("Wireless, OTA & boot") },
                    { title: tr("Climate"), sub: tr("Auto-heat & %1", brandConnect) },
                    { title: tr("Vehicle & Controls"), sub: evFeatures ? tr("Precond., buttons, bar") : tr("Buttons, SLI & bar") },
                    { title: tr("Wi-Fi Details"), sub: tr("IP, signal & channel") },
                    { title: tr("Wi-Fi Networks"), sub: tr("Scan & connect") },
                    { title: tr("Tools & Logs"), sub: tr("Logs, CAN, USB & Logo") },
                    { title: tr("Settings"), sub: tr("Language & app info") }
                ]
                delegate: Rectangle {
                    width: 378
                    height: 70
                    property bool active: appRoot.currentTab === index
                    color: tabMa.pressed ? cRowPressed : (active ? cRailActiveBg : "transparent")

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 30
                        anchors.right: parent.right; anchors.rightMargin: 18
                        spacing: 2

                        Text {
                            text: modelData.title
                            color: parent.parent.active ? cAccent : cText
                            font.family: parent.parent.active ? "HKMC_FONT_B" : "HKMC_FONT_R"
                            font.pixelSize: 28
                            height: 34; verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight
                            width: parent.width
                        }
                        Text {
                            text: modelData.sub
                            color: parent.parent.active ? cAccent : cTextSub
                            opacity: parent.parent.active ? 0.85 : 1.0
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(19)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                            height: 28; verticalAlignment: Text.AlignVCenter
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom
                        anchors.left: parent.left; anchors.right: parent.right
                        height: parent.active ? 3 : 1
                        color: parent.active ? cAccent : cDivider
                    }

                    MouseArea {
                        id: tabMa
                        anchors.fill: parent
                        onClicked: {
                            playBeep();
                            appRoot.currentTab = index;
                            fetchStatus();
                            if (index === 4) {
                                fetchSavedWifi();
                                if (scanModel.count === 0) scanWifi();
                            } else if (index === 5) {
                                if (toolsSubTab === 0) fetchLogsList(true);
                                else if (toolsSubTab === 1) refreshCanPreview();
                                else if (toolsSubTab === 2) { fetchUsbFiles(); refreshUsbRunOutput(); }
                                else if (toolsSubTab === 4) fetchAvatars();
                                else fetchStatus();
                            }
                        }
                    }
                }
            }
        }

        Text {
            anchors.left: parent.left; anchors.leftMargin: 30
            anchors.bottom: parent.bottom; anchors.bottomMargin: 18
            text: (mockMode ? "VM Mock · " : "Gen5W_L · ") + "Uptime " + formatUptime(sysUptime)
            color: cTextSub
            font.family: "HKMC_FONT_R"
            font.pixelSize: fs(20)
        }

        Rectangle {
            anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
            width: 2; color: cDividerStrong
        }
    }

    // =========================================================================
    // MAIN CONTENT AREA (x: 380..1920, y: 180..720)
    // =========================================================================
    Item {
        id: contentArea
        x: 380; y: 180; width: 1540; height: 540

        // Floating OEM Toast Notification
        Rectangle {
            id: toastBanner
            visible: toastText.length > 0
            x: 36; y: parent.height - 76; width: parent.width - 72; height: 58; radius: 12
            z: 90
            color: toastIsError ? cToastErrBg : cToastBg

            Text {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left; anchors.leftMargin: 24
                anchors.right: parent.right; anchors.rightMargin: 96
                text: toastText
                color: "#FFFFFF"
                font.family: "HKMC_FONT_R"
                font.pixelSize: fs(25)
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: 17
                elide: Text.ElideRight
            }

            Text {
                anchors.verticalCenter: parent.verticalCenter
                anchors.right: parent.right; anchors.rightMargin: 26
                text: "OK"
                color: th.toastOk
                font.family: "HKMC_FONT_B"
                font.pixelSize: fs(24)
            }
            MouseArea {
                anchors.fill: parent
                onClicked: { playBeep(); toastText = ""; }
            }
        }

        // =====================================================================
        // TAB 0: CARPLAY & SSH (plus Auto-Confirm & OTA Guard)
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 0
            anchors.fill: parent

            Flickable {
                x: 0; y: 0; width: 950; height: parent.height
                contentWidth: width
                contentHeight: tab0Col.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: tab0Col
                    width: 950

                // Row 1: CarPlay Wireless (Live Toggle)
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_live" ? cRailActiveBg : ((rowCpHelpMa.pressed || rowCpMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_live"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: "CarPlay Wireless"
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 32
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: cpApActive
                                  ? (tr("AP active (%1) — tap to pause", cpApSsid + (wifiFreq > 0 ? (" · " + bandLabel(wifiFreq)) : "")))
                                  : (cpStarting
                                     ? tr("Starting CarPlay AP...")
                                     : (cpWiredboot
                                        ? tr("Wiredboot mode active — tap to resume Wireless CarPlay")
                                        : (cpWaitingAdapter
                                           ? tr("Waiting for 5 GHz USB Wi-Fi adapter — wired projection active")
                                           : tr("Paused — tap to resume AP & iap2bt without reboot"))))
                            color: cpWiredboot ? cWarn : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(22)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: cpSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: cpApActive ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: cpApActive ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowCpHelpMa
                        anchors.left: parent.left; anchors.right: rowCpMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("cp_live")
                    }

                    MouseArea {
                        id: rowCpMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            if (cpApActive) {
                                runAction(
                                    tr("Pausing CarPlay AP (live)..."),
                                    "/api/carplay/live-off", "", null,
                                    tr("CarPlay AP paused (no reboot). wlan0 ready for Wi-Fi!")
                                );
                            } else {
                                runAction(
                                    tr("Starting CarPlay Wireless (live)..."),
                                    "/api/carplay/live-on", ""    // the backend says if it runs already
                                );
                            }
                        }
                    }
                }

                // Row 2: CarPlay Autostart at boot
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_boot" ? cRailActiveBg : ((rowBootHelpMa.pressed || rowBootMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_boot"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: bootSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("CarPlay auto-start on boot")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 32
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: cpStartStopped ? tr("Stopped after several failed starts — switch on to try again")
                                  : (cpWaitingAdapter && cpAutostart && !cpShimLoaded)
                                  ? tr("Waiting for 5 GHz USB Wi-Fi adapter — wired projection active")
                                  : cpShimLoaded
                                  ? tr("AAC audio shim loaded — switch CarPlay & Wi-Fi/SSH without reboot")
                                  : tr("Booted without AAC shim: enable and reboot once for wireless audio")
                            color: (cpShimLoaded || (cpWaitingAdapter && cpAutostart)) && !cpStartStopped ? cTextSub : cWarn
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(21)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: bootSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: cpAutostart ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: cpAutostart ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowBootHelpMa
                        anchors.left: parent.left; anchors.right: rowBootMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("cp_boot")
                    }

                    MouseArea {
                        id: rowBootMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            if (cpAutostart) {
                                runAction(
                                    tr("Disabling boot auto-start..."),
                                    "/api/carplay/autostart-off", "", null,
                                    tr("CarPlay boot auto-start: OFF.")
                                );
                            } else {
                                runAction(
                                    tr("Enabling boot auto-start..."),
                                    "/api/carplay/autostart-on", "", null,
                                    tr("CarPlay boot auto-start: ON.")
                                );
                            }
                        }
                    }
                }

                // Row 2b: Wireless Mode (Both / CarPlay / Android Auto)
                Rectangle {
                    visible: cpInstalled
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_mode" ? cRailActiveBg : (cpModeHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_mode"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpModeHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_mode") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpModeSegRow.left; anchors.rightMargin: 20
                        spacing: 0

                        Text {
                            text: tr("Wireless Mode")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 32
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            elide: Text.ElideRight; width: parent.width
                        }
                        Text {
                            text: tr("CarPlay, Android Auto or both")
                            color: cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(21)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Row {
                        id: cpModeSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "both",    label: tr("Both"), w: 124 },
                                { val: "carplay", label: "CarPlay",              w: 118 },
                                { val: "aa",      label: "Android Auto",         w: 158 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 56; radius: 12
                                property bool sel: appRoot.cpWirelessMode === modelData.val
                                color: sel ? cAccent : (cpModeMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: appRoot.cpModeArmed === modelData.val ? tr("Tap again") : modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(22)
                                    width: parent.width - 16
                                    height: parent.height
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 19
                                }
                                MouseArea {
                                    id: cpModeMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        if (modelData.val !== "both" && !parent.sel && appRoot.cpModeArmed !== modelData.val) {
                                            appRoot.cpModeArmed = modelData.val;
                                            cpModeArmTimer.restart();
                                            showToast(modelData.val === "aa"
                                                      ? tr("Android Auto only: an iPhone will not start CarPlay. Tap again to save.")
                                                      : tr("CarPlay only: an Android phone will not start Android Auto. Tap again to save."), true);
                                            return;
                                        }
                                        appRoot.cpModeArmed = "";
                                        cpModeArmTimer.stop();
                                        runAction(
                                            tr("Saving wireless mode..."),
                                            "/api/carplay/mode", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2c: EV Routing Battery (kWh) — Apple Maps & Google Maps
                Rectangle {
                    visible: cpInstalled && evFeatures
                    width: parent.width; height: 126
                    color: appRoot.helpTopic === "cp_ev_pack" ? cRailActiveBg : (evPackHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_ev_pack"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: evPackHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_ev_pack") }

                    Row {
                        anchors.top: parent.top; anchors.topMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: parent.right; anchors.rightMargin: 32
                        spacing: 14

                        Text {
                            id: evPackTitle
                            text: tr("EV Routing Battery (kWh)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: cpEvPack === "off"
                                  ? tr("Disabled — no EV telemetry sent to Apple Maps or Google Maps")
                                  : (cpEvPack === "auto"
                                     ? tr("Auto (77.4 kWh E-GMP · 49 kWh Inster)")
                                     : tr("%1 kWh active — Apple Maps & Google Maps", cpEvPack))
                            color: cpEvPack === "off" ? cWarn : (cpEvPack === "auto" ? cTextSub : cAccent)
                            width: parent.width - evPackTitle.width - 14
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(19)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                        }
                    }

                    Row {
                        anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "auto", label: tr("Auto|ev"), w: 88 },
                                { val: "42.0", label: "42",          w: 74 },
                                { val: "49.0", label: "49",          w: 74 },
                                { val: "53.0", label: "53",          w: 74 },
                                { val: "58.0", label: "58",          w: 74 },
                                { val: "64.0", label: "64",          w: 74 },
                                { val: "72.6", label: "72.6",        w: 88 },
                                { val: "77.4", label: "77.4",        w: 88 },
                                { val: "84.0", label: "84",          w: 74 },
                                { val: "off",  label: tr("Off|ev"),  w: 82 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 48; radius: 10
                                property bool sel: appRoot.cpEvPack === modelData.val
                                color: sel ? (modelData.val === "off" ? cWarn : cAccent) : (evPackMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? (modelData.val === "off" ? cWarn : cAccent) : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: evPackMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Saving EV routing profile..."),
                                            "/api/carplay/ev", "extra=pack:" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2d: EV Charging Plugs (CCS2 / CCS1 / NACS / CHAdeMO)
                Rectangle {
                    visible: cpInstalled && evFeatures
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_ev_plug" ? cRailActiveBg : (evPlugHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_ev_plug"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: evPlugHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_ev_plug") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpPlugSegRow.left; anchors.rightMargin: 16
                        spacing: 4

                        Text {
                            text: tr("EV Charging Plugs")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: tr("Connector profile for Maps charging stops")
                            color: cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            elide: Text.ElideRight
                            width: parent.width
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                        }
                    }

                    Row {
                        id: cpPlugSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "auto",    label: tr("Auto (CCS2)"), w: 146 },
                                { val: "ccs1",    label: "CCS1",            w: 92 },
                                { val: "nacs",    label: "NACS",            w: 92 },
                                { val: "chademo", label: "CHAdeMO",         w: 122 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 52; radius: 12
                                property bool sel: (appRoot.cpEvPlug === modelData.val) || (modelData.val === "auto" && appRoot.cpEvPlug === "ccs2")
                                color: sel ? cAccent : (evPlugMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: evPlugMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Saving EV routing profile..."),
                                            "/api/carplay/ev", "extra=plug:" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2e: CarPlay Ultra (Climate, Car Page, Car Volume & Notices)
                Rectangle {
                    visible: cpInstalled
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_ultra" ? cRailActiveBg : (cpUltraHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_ultra"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpUltraHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_ultra") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpUltraSegRow.left; anchors.rightMargin: 16
                        spacing: 0

                        Text {
                            text: tr("CarPlay Climate & Car Page")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            elide: Text.ElideRight; width: parent.width
                        }
                        Text {
                            text: cpUltraMode === "all"
                                  ? tr("Full — climate, seats, wheel, Car Page, volume")
                                  : (cpUltraMode === "temp"
                                     ? tr("Temperature + live Car Page & volume")
                                     : (cpUltraMode === "read"
                                        ? tr("Read-only — climate, Car Page & volume")
                                        : tr("Disabled — standard CarPlay interface")))
                            color: cpUltraMode !== "off" ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Row {
                        id: cpUltraSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "off",  label: tr("Off|ev"),   w: 84 },
                                { val: "read", label: tr("View"),     w: 96 },
                                { val: "temp", label: tr("Temp"),     w: 96 },
                                { val: "all",  label: tr("Full"),     w: 96 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 52; radius: 12
                                property bool sel: appRoot.cpUltraMode === modelData.val
                                color: sel ? (modelData.val === "off" ? cSwitchOff : cAccent) : (cpUltraMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? (modelData.val === "off" ? cBtnBorder : cAccent) : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 16
                                    height: parent.height
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: cpUltraMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Updating CarPlay Ultra mode..."),
                                            "/api/carplay/ultra", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2e2: CarPlay Climate Style (Classic / Apps / Ultra)
                Rectangle {
                    visible: cpInstalled && cpUltraMode !== "off"
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_style" ? cRailActiveBg : (cpStyleHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_style"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpStyleHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_style") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpStyleSegRow.left; anchors.rightMargin: 16
                        spacing: 0

                        Text {
                            text: tr("CarPlay Climate Style")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            elide: Text.ElideRight; width: parent.width
                        }
                        Text {
                            text: cpUltraStyle === "ultra"
                                  ? (cpSplitScreen
                                     ? tr("Ultra — Split Screen is ON (uses 1280×720 Apps; turn off Split Screen for full Ultra)")
                                     : tr("Ultra — own apps (first: Forget This Car on iPhone, re-pair)"))
                                  : (cpUltraStyle === "apps"
                                     ? tr("Apps — Climate & Vehicle apps + wallpapers, no sidebar")
                                     : tr("Classic — bottom climate bar, no re-pairing"))
                            color: (cpUltraStyle === "ultra" && cpSplitScreen) ? cWarn : (cpUltraStyle !== "classic" ? cAccent : cTextSub)
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Row {
                        id: cpStyleSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "classic", label: tr("Classic"), w: 112 },
                                { val: "apps",    label: tr("Apps"),    w: 112 },
                                { val: "ultra",   label: tr("Ultra"),   w: 100 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 52; radius: 12
                                property bool sel: appRoot.cpUltraStyle === modelData.val
                                color: sel ? cAccent : (cpStyleMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 16
                                    height: parent.height
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: cpStyleMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        if (modelData.val === "ultra" && appRoot.cpUltraStyle !== "ultra") {
                                            if (!appRoot.cpUltraReady) {
                                                showToast(tr("Please update addioCable to v1.2.48+ before enabling CarPlay Ultra."), true);
                                                return;
                                            }
                                            appRoot.ultraModalVisible = true;
                                            return;
                                        }
                                        runAction(
                                            tr("Updating CarPlay Climate style..."),
                                            "/api/carplay/ultra-style", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2e3: the car's FM radio in CarPlay's Radio app (only the Apps and Ultra styles have it)
                Rectangle {
                    visible: cpInstalled && cpUltraMode !== "off" && cpUltraStyle !== "classic" && cpRadioReady
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_radio" ? cRailActiveBg : (cpRadioHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_radio"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpRadioHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_radio") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpRadioSegRow.left; anchors.rightMargin: 16
                        spacing: 0

                        Text {
                            text: tr("CarPlay Radio (FM)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            elide: Text.ElideRight; width: parent.width
                        }
                        Text {
                            text: cpRadioMode === "all"
                                  ? tr("Full — a tap on a station starts it")
                                  : (cpRadioMode === "read"
                                     ? tr("Read-only — stations and what is playing")
                                     : tr("Disabled — no car radio in CarPlay"))
                            color: cpRadioMode !== "off" ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Row {
                        id: cpRadioSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "off",  label: tr("Off|ev"),   w: 84 },
                                { val: "read", label: tr("View"),     w: 96 },
                                { val: "all",  label: tr("Full"),     w: 96 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 52; radius: 12
                                property bool sel: appRoot.cpRadioMode === modelData.val
                                color: sel ? (modelData.val === "off" ? cSwitchOff : cAccent) : (cpRadioMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? (modelData.val === "off" ? cBtnBorder : cAccent) : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 16
                                    height: parent.height
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: cpRadioMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Updating CarPlay radio..."),
                                            "/api/carplay/radio", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2f: CarPlay Dock Position (Auto / Bottom / Side)
                Rectangle {
                    visible: cpInstalled
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_dock" ? cRailActiveBg : (cpDockHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_dock"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpDockHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_dock") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpDockSegRow.left; anchors.rightMargin: 16
                        spacing: 0

                        Text {
                            text: tr("CarPlay Dock Position")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            elide: Text.ElideRight; width: parent.width
                        }
                        Text {
                            text: cpDockMode === "bottom"
                                  ? tr("Bottom dock (reconnect CarPlay to apply)")
                                  : (cpDockMode === "side"
                                     ? tr("Side dock (reconnect CarPlay to apply)")
                                     : (cpUltraMode !== "off"
                                        ? tr("Auto — bottom dock (shows climate temps)")
                                        : tr("Auto — side, or bottom with CarPlay Climate")))
                            color: cpDockMode !== "auto" ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Row {
                        id: cpDockSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "auto",   label: tr("Auto|ev"), w: 96 },
                                { val: "bottom", label: tr("Bottom"),  w: 118 },
                                { val: "side",   label: tr("Side"),    w: 108 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 52; radius: 12
                                property bool sel: appRoot.cpDockMode === modelData.val
                                color: sel ? cAccent : (cpDockMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 16
                                    height: parent.height
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: cpDockMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Updating CarPlay dock..."),
                                            "/api/carplay/dock", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2g: CarPlay Display Corners (Rounded / Square)
                Rectangle {
                    visible: cpInstalled
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "cp_corners" ? cRailActiveBg : (cpCornersHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_corners"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpCornersHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_corners") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: cpCornersSegRow.left; anchors.rightMargin: 16
                        spacing: 0

                        Text {
                            text: tr("CarPlay Display Corners")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            elide: Text.ElideRight; width: parent.width
                        }
                        Text {
                            text: cpCornersMode === "square"
                                  ? tr("Square — edge-to-edge video with no black corner triangles (reconnect CarPlay)")
                                  : tr("Rounded — stock iOS rounded corners")
                            color: cpCornersMode === "square" ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Row {
                        id: cpCornersSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "rounded", label: tr("Rounded"), w: 128 },
                                { val: "square",  label: tr("Square"),  w: 120 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 52; radius: 12
                                property bool sel: appRoot.cpCornersMode === modelData.val
                                color: sel ? cAccent : (cpCornersMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 16
                                    height: parent.height
                                    horizontalAlignment: Text.AlignHCenter
                                    verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: cpCornersMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Updating CarPlay corners..."),
                                            "/api/carplay/corners", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2g2: Projection Day / Night Mode (#166)
                Rectangle {
                    visible: cpInstalled
                    width: parent.width; height: 126
                    color: appRoot.helpTopic === "cp_theme" ? cRailActiveBg : (cpThemeHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_theme"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpThemeHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_theme") }

                    Row {
                        anchors.top: parent.top; anchors.topMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: parent.right; anchors.rightMargin: 32
                        spacing: 14

                        Text {
                            id: cpThemeTitle
                            text: tr("Day / Night Mode")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - cpThemeTitle.width - 14
                            text: cpThemeMode === "sensor"
                                  ? tr("Light Sensor - follows headlights & tunnels (live)")
                                  : cpThemeMode === "either"
                                  ? tr("Dark if Either - dark when car UI is dark or in a tunnel (live)")
                                  : cpThemeMode === "dark"
                                  ? tr("Dark - always dark mode (live)")
                                  : cpThemeMode === "light"
                                  ? tr("Light - always light mode (live)")
                                  : tr("Hyundai UI - follows car White/Black theme (live)")
                            color: cpThemeMode !== "vehicle" ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(19)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 16
                            elide: Text.ElideRight
                        }
                    }

                    Row {
                        anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        spacing: 10

                        Repeater {
                            model: [
                                { val: "vehicle", label: tr("Hyundai UI"),     w: 168 },
                                { val: "sensor",  label: tr("Light Sensor"),   w: 174 },
                                { val: "either",  label: tr("Dark if Either"), w: 196 },
                                { val: "dark",    label: tr("Dark"),           w: 120 },
                                { val: "light",   label: tr("Light"),          w: 120 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 48; radius: 10
                                property bool sel: appRoot.cpThemeMode === modelData.val
                                color: sel ? cAccent : (cpThemeMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 14; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                }
                                MouseArea {
                                    id: cpThemeMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Updating Day / Night mode..."),
                                            "/api/carplay/theme", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2g3: the hotspot of addioCable (addioCable#34)
                Rectangle {
                    visible: cpInstalled && cpHotspotMode !== ""
                    width: parent.width; height: 126
                    color: appRoot.helpTopic === "cp_hotspot" ? cRailActiveBg : (cpHotspotHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "cp_hotspot"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: cpHotspotHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("cp_hotspot") }

                    Row {
                        anchors.top: parent.top; anchors.topMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: parent.right; anchors.rightMargin: 32
                        spacing: 14

                        Text {
                            id: cpHotspotTitle
                            text: tr("Car Hotspot Wi-Fi")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - cpHotspotTitle.width - 14
                            text: cpHotspotMode === "40" || cpHotspotMode === "80"
                                  ? tr("5 GHz, %1 MHz - set with a USB marker", cpHotspotMode)
                                  : cpHotspotMode === "20"
                                  ? tr("5 GHz, narrow 20 MHz channel")
                                  : cpHotspotMode === "24"
                                  ? tr("2.4 GHz - only as a test")
                                  : tr("5 GHz - recommended")
                            color: cpHotspotMode !== "auto" ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(19)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 16
                            elide: Text.ElideRight
                        }
                    }

                    Row {
                        anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        spacing: 10

                        Repeater {
                            model: [
                                { val: "auto", label: tr("Automatic"),     w: 190 },
                                { val: "20",   label: tr("5 GHz, narrow"), w: 230 },
                                { val: "24",   label: tr("2.4 GHz"),       w: 160 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 48; radius: 10
                                property bool sel: appRoot.cpHotspotMode === modelData.val
                                color: sel ? cAccent : (cpHotspotMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 14; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                }
                                MouseArea {
                                    id: cpHotspotMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        if (sel) return;
                                        runRebootAction(
                                            tr("Car Hotspot Wi-Fi"), tr("Changing the car's hotspot..."),
                                            "/api/carplay/hotspot", "extra=" + modelData.val,
                                            /^(auto|20|24)$/.test(cpHotspotMode) ? "extra=" + cpHotspotMode : ""
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 2g4: how large CarPlay draws; one row for normal CarPlay, one for the full-screen Ultra style
                Repeater {
                    model: ["classic", "ultra"]
                    delegate: Rectangle {
                        id: cpScaleRow
                        property string what: modelData       // the key in addioCable: classic or ultra
                        property bool ultra: what === "ultra"
                        property string mode: ultra ? cpScaleUltra : cpScale
                        property string topic: ultra ? "cp_scale_ultra" : "cp_scale"
                        visible: cpInstalled && mode !== "" && (!ultra || (cpUltraMode !== "off" && cpUltraStyle === "ultra"))
                        width: parent.width; height: 126
                        color: appRoot.helpTopic === topic ? cRailActiveBg : (cpScaleHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === cpScaleRow.topic; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: cpScaleHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp(cpScaleRow.topic) }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: cpScaleTitle
                                text: cpScaleRow.ultra ? tr("CarPlay Ultra Display Scale") : tr("CarPlay Display Scale")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - cpScaleTitle.width - 14
                                text: cpScaleDesc(cpScaleRow.mode)
                                color: cpScaleRow.mode !== "default" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                                elide: Text.ElideRight
                            }
                        }

                        Row {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 10

                            Repeater {
                                model: [
                                    { val: "small",   label: tr("Small"),   w: 160 },
                                    { val: "default", label: tr("Default"), w: 190 },
                                    { val: "medium",  label: tr("Medium"),  w: 160 },
                                    { val: "large",   label: tr("Large"),   w: 160 }
                                ]
                                delegate: Rectangle {
                                    width: modelData.w; height: 48; radius: 10
                                    property bool sel: cpScaleRow.mode === modelData.val
                                    color: sel ? cAccent : (cpScaleMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: sel ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cText
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(20)
                                        width: parent.width - 14; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                    }
                                    MouseArea {
                                        id: cpScaleMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            if (sel) return;
                                            runAction(
                                                tr("Changing the display scale..."),
                                                "/api/carplay/scale", "extra=" + cpScaleRow.what + "=" + modelData.val
                                            );
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }
                }

                // Row 2h: Android Auto Display Scale (DPI) (#148)
                Rectangle {
                    width: parent.width; height: 126
                    color: appRoot.helpTopic === "aa_dpi" ? cRailActiveBg : (aaDpiHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "aa_dpi"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: aaDpiHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("aa_dpi") }

                    Row {
                        anchors.top: parent.top; anchors.topMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: parent.right; anchors.rightMargin: 32
                        spacing: 14

                        Text {
                            id: aaDpiTitle
                            text: tr("Android Auto Display Scale (DPI)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - aaDpiTitle.width - 14
                            text: aaDpiDesc(aaDpi)
                            color: aaDpi !== 0 ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(19)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 16
                            elide: Text.ElideRight
                        }
                    }

                    Row {
                        anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        spacing: 10

                        Repeater {
                            model: [
                                { val: 0,   label: tr("Stock"), w: 158 },
                                { val: 140, label: "140",       w: 132 },
                                { val: 160, label: "160",       w: 132 },
                                { val: 180, label: "180",       w: 132 },
                                { val: 200, label: "200",       w: 132 },
                                { val: 280, label: "280",       w: 132 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 48; radius: 10
                                property bool sel: appRoot.aaDpi === modelData.val
                                color: sel ? cAccent : (aaDpiMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(21)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: aaDpiMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(tr("Updating Android Auto scale..."), "/api/carplay/aa-dpi", "extra=" + modelData.val);
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }
                // Row 3: Auto-Confirm Safety Disclaimer on boot
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "skip_confirm" ? cRailActiveBg : ((rowConfHelpMa.pressed || rowConfMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "skip_confirm"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: confSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("Auto-confirm safety disclaimer")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 32
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: confirmSkipEnabled
                                  ? tr("Enabled — automatically confirms driver profile on boot")
                                  : tr("Disabled — shows stock Confirm screen on boot")
                            color: confirmSkipEnabled ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(21)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: confSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: confirmSkipEnabled ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: confirmSkipEnabled ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowConfHelpMa
                        anchors.left: parent.left; anchors.right: rowConfMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("skip_confirm")
                    }

                    MouseArea {
                        id: rowConfMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            if (confirmSkipEnabled) {
                                runAction(
                                    tr("Disabling auto-confirm..."),
                                    "/api/confirm/disable", "", null,
                                    tr("Auto-confirm disabled (stock disclaimer restored).")
                                );
                            } else {
                                runAction(
                                    tr("Enabling auto-confirm..."),
                                    "/api/confirm/enable", "", null,
                                    tr("Auto-confirm enabled for every boot!")
                                );
                            }
                        }
                    }
                }

                // Row 3a2: Auto-open CarPlay / Android Auto on Boot
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "auto_proj" ? cRailActiveBg : ((rowApOpenHelpMa.pressed || rowApOpenMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "auto_proj"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: apOpenSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("Auto-open CarPlay / Android Auto")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: autoProjEnabled
                                  ? tr("Enabled — switches from Home screen once wireless projection connects")
                                  : tr("Disabled — stays on Home screen after boot until you tap CarPlay / AA")
                            color: autoProjEnabled ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: apOpenSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: autoProjEnabled ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: autoProjEnabled ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowApOpenHelpMa
                        anchors.left: parent.left; anchors.right: rowApOpenMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("auto_proj")
                    }

                    MouseArea {
                        id: rowApOpenMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            if (autoProjEnabled) {
                                runAction(
                                    tr("Disabling auto-open projection..."),
                                    "/api/autoproj/disable", "", null,
                                    tr("Auto-open CarPlay / Android Auto disabled.")
                                );
                            } else {
                                runAction(
                                    tr("Enabling auto-open projection..."),
                                    "/api/autoproj/enable", "", null,
                                    tr("Auto-open CarPlay / Android Auto enabled!")
                                );
                            }
                        }
                    }
                }

                // Row 3a2: Dual Navigation (Built-in + CarPlay / AA) (#146)
                Rectangle {
                    width: parent.width; height: 96
                    color: appRoot.helpTopic === "dual_nav" ? cRailActiveBg : ((rowDualNavHelpMa.pressed || rowDualNavMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "dual_nav"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: dualNavSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("Dual Navigation (Built-in + CarPlay / AA)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 22
                            width: parent.width
                        }
                        Text {
                            text: dualNavEnabled
                                  ? tr("Enabled — built-in navigation and phone maps run together")
                                  : tr("Disabled — starting one navigation cancels the other")
                            color: dualNavEnabled ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: dualNavSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: dualNavEnabled ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: dualNavEnabled ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowDualNavHelpMa
                        anchors.left: parent.left; anchors.right: rowDualNavMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("dual_nav")
                    }

                    MouseArea {
                        id: rowDualNavMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            runAction(tr("Updating navigation setting..."), "/api/dual_nav", "extra=" + (dualNavEnabled ? "off" : "on"));
                        }
                    }
                }

                // Row 3a4: Pause the phone while the car is muted (#58)
                Rectangle {
                    width: parent.width; height: 96
                    color: appRoot.helpTopic === "mute_pause" ? cRailActiveBg : ((rowMutePauseHelpMa.pressed || rowMutePauseMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "mute_pause"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: mutePauseSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("Pause music while muted (CarPlay)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                            height: 40; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 22
                            width: parent.width
                        }
                        Text {
                            text: mutePause
                                  ? tr("Enabled — the mute button pauses the phone, unmuting goes on")
                                  : tr("Disabled — the phone plays on without sound")
                            color: mutePause ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: mutePauseSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: mutePause ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: mutePause ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowMutePauseHelpMa
                        anchors.left: parent.left; anchors.right: rowMutePauseMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("mute_pause")
                    }

                    MouseArea {
                        id: rowMutePauseMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            runAction(tr("Updating mute setting..."), "/api/mute_pause", "extra=" + (mutePause ? "off" : "on"));
                        }
                    }
                }

                // Row 3a3: Cluster / HUD Directions Source (#146)
                Rectangle {
                    width: parent.width; height: 126
                    color: appRoot.helpTopic === "tbt_source" ? cRailActiveBg : (tbtSrcHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "tbt_source"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: tbtSrcHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("tbt_source") }

                    Row {
                        anchors.top: parent.top; anchors.topMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: parent.right; anchors.rightMargin: 32
                        spacing: 14

                        Text {
                            id: tbtSrcTitle
                            text: tr("Cluster / HUD Directions Source")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                        }
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            width: parent.width - tbtSrcTitle.width - 14
                            text: tbtOnboard ? tr("Built-in Navigation") : tr("Phone (CarPlay / AA)")
                            color: cAccent
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(19)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                        }
                    }

                    Row {
                        anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 36
                        spacing: 10

                        Repeater {
                            model: [
                                { val: "phone",   label: tr("Phone (CarPlay / AA)"), w: 340 },
                                { val: "onboard", label: tr("Built-in Navigation"),  w: 340 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 48; radius: 10
                                property bool sel: (modelData.val === "onboard") ? appRoot.tbtOnboard : !appRoot.tbtOnboard
                                color: sel ? cAccent : (tbtSrcMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(21)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: tbtSrcMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(tr("Updating HUD directions source..."), "/api/tbt_source", "extra=" + modelData.val);
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                // Row 3b: Fast Boot (Navigation later + Home screen priority)
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "fast_boot" ? cRailActiveBg : ((rowFbHelpMa.pressed || rowFbMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "fast_boot"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: fbSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("Fast Boot (Navigation later)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: fastBootEnabled
                                  ? tr("Enabled — Home screen ~10s sooner; Navigation starts right after")
                                  : tr("Disabled — stock boot order (waits for Navigation before Home)")
                            color: fastBootEnabled ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: fbSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: fastBootEnabled ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: fastBootEnabled ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowFbHelpMa
                        anchors.left: parent.left; anchors.right: rowFbMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("fast_boot")
                    }

                    MouseArea {
                        id: rowFbMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            if (fastBootEnabled) {
                                runAction(
                                    tr("Disabling Fast Boot..."),
                                    "/api/fastboot/disable", "", null,
                                    tr("Fast Boot disabled (stock boot order restored).")
                                );
                            } else {
                                runAction(
                                    tr("Enabling Fast Boot..."),
                                    "/api/fastboot/enable", "", null,
                                    tr("Fast Boot enabled from next cold start!")
                                );
                            }
                        }
                    }
                }

                // Row 4: Block OTA Updates (keeps Bluelink & SOS working)
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "ota_block" ? cRailActiveBg : ((rowOtaHelpMa.pressed || rowOtaMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "ota_block"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: otaSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("Block OTA Updates")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: otaEnabled
                                  ? (tr("Blocked (client: %1) — %2 & SOS unaffected", otaClientState, brandConnect))
                                  : tr("OTA allowed — %1 & SOS are never touched", brandConnect)
                            color: otaEnabled ? cTeal : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(20)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: otaSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: otaEnabled ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: otaEnabled ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowOtaHelpMa
                        anchors.left: parent.left; anchors.right: rowOtaMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("ota_block")
                    }

                    MouseArea {
                        id: rowOtaMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            if (otaEnabled) {
                                runAction(
                                    tr("Disabling OTA block..."),
                                    "/api/ota/disable", "", null,
                                    tr("OTA guard disabled.")
                                );
                            } else {
                                runAction(
                                    tr("Enabling OTA block..."),
                                    "/api/ota/enable", ""
                                );
                            }
                        }
                    }
                }

                // Row 5: SSH Access
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "ssh_access" ? cRailActiveBg : ((rowSshHelpMa.pressed || rowSshMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "ssh_access"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: sshSwitch.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("SSH Access (Dropbear :%1)", sshPort)
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 32
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: sshRunning
                                  ? ((wifiIpv4.length > 0 || sshIp.length > 0)
                                     ? ("ssh -p " + sshPort + " sinon@" + (wifiIpv4.length > 0 ? wifiIpv4 : sshIp))
                                     : tr("SSH running (:2222) — join Wi-Fi or start CarPlay AP for an IP"))
                                  : tr("SSH server stopped — also works alongside CarPlay AP")
                            color: sshRunning ? cAccent : cTextSub
                            font.family: sshRunning ? "HKMC_FONT_B" : "HKMC_FONT_R"
                            font.pixelSize: fs(22)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: sshSwitch
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 25
                        color: sshRunning ? cAccent : cSwitchOff

                        Rectangle {
                            width: 40; height: 40; radius: 20
                            y: 5
                            x: sshRunning ? 59 : 5
                            color: "#FFFFFF"
                            Behavior on x { NumberAnimation { duration: 150 } }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }

                    MouseArea {
                        id: rowSshHelpMa
                        anchors.left: parent.left; anchors.right: rowSshMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("ssh_access")
                    }

                    MouseArea {
                        id: rowSshMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            if (sshRunning) {
                                runAction(
                                    tr("Stopping Dropbear SSH..."),
                                    "/api/ssh/disable", "", null,
                                    tr("Dropbear SSH disabled.")
                                );
                            } else {
                                runAction(
                                    tr("Starting Dropbear SSH..."),
                                    "/api/ssh/enable", "", null,
                                    tr("Dropbear SSH enabled on port 2222.")
                                );
                            }
                        }
                    }
                }

                // Row 6: Quick link to Wi-Fi Networks
                Rectangle {
                    width: parent.width; height: 90
                    color: appRoot.helpTopic === "wifi_jump" ? cRailActiveBg : ((rowWifiHelpMa.pressed || rowWifiMa.pressed) ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "wifi_jump"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: wifiArrowBtn.left; anchors.rightMargin: 24
                        spacing: 0

                        Text {
                            text: tr("Wi-Fi Connections")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 32
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: wifiConnected
                                  ? (wifiSsid + "  ·  " + wifiModeLabel() + (wifiIpv4 ? ("  ·  " + wifiIpv4) : ""))
                                  : tr("Not connected — tap to scan Wi-Fi networks")
                            color: cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(22)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                            elide: Text.ElideRight
                            width: parent.width
                        }
                    }

                    Rectangle {
                        id: wifiArrowBtn
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        width: 104; height: 50; radius: 12
                        color: rowWifiMa.pressed ? cBtnPressed : cBtnBg
                        border.color: rowWifiMa.pressed ? cAccent : cBtnBorder
                        border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: ">"
                            color: rowWifiMa.pressed ? cAccent : cTextStrong
                            font.family: "HKMC_FONT_B"
                            font.pixelSize: 28
                        }
                    }

                    MouseArea {
                        id: rowWifiHelpMa
                        anchors.left: parent.left; anchors.right: rowWifiMa.left
                        anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: appRoot.selectHelp("wifi_jump")
                    }

                    MouseArea {
                        id: rowWifiMa
                        width: 168
                        anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                        onClicked: {
                            playBeep();
                            appRoot.currentTab = 4;
                            fetchSavedWifi();
                            scanWifi();
                        }
                    }
                }
                }
            }

            Rectangle {
                x: 950; y: 0; width: 1; height: parent.height
                color: cDivider
            }

            // Right Contextual Info Panel
            Item {
                x: 951; y: 0; width: 589; height: parent.height

                Column {
                    visible: appRoot.helpTopic === ""
                    anchors.top: parent.top; anchors.topMargin: 22
                    anchors.left: parent.left; anchors.leftMargin: 36
                    anchors.right: parent.right; anchors.rightMargin: 36
                    spacing: 14
                    Row {
                        width: parent.width
                        spacing: 20

                        Rectangle {
                            width: 92; height: 92; radius: 20
                            color: cCardBg
                            border.color: cDividerStrong
                            border.width: 1

                            Row {
                                anchors.centerIn: parent
                                spacing: 7
                                Repeater {
                                    model: 4
                                    delegate: Rectangle {
                                        width: 12
                                        height: 15 + index * 11
                                        radius: 3
                                        anchors.bottom: parent.bottom
                                        color: (wifiConnected && wifiBars > index) ? cAccent : cSwitchOff
                                    }
                                }
                            }
                        }

                        Column {
                            width: parent.width - 112
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0

                            Text {
                                text: wifiConnected ? wifiSsid : tr("Wi-Fi disconnected")
                                color: cTextStrong
                                font.family: "HKMC_FONT_B"
                                font.pixelSize: 30
                                height: 38; verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                                width: parent.width
                            }
                            Text {
                                text: wifiModeLabel()
                                color: wifiConnected ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(24)
                                height: 36; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: wifiIpv4 ? ("IP: " + wifiIpv4) : tr("No IP address")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(22)
                                height: 34; verticalAlignment: Text.AlignVCenter
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: tr("SSH works alongside CarPlay AP. Pause CarPlay to join another Wi-Fi network without rebooting.")
                        color: cText
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(21)
                        lineHeightMode: Text.FixedHeight; lineHeight: 35
                        wrapMode: Text.WordWrap
                    }

                    // addioCable Cluster/HUD TBT Filter quick status & live toggle
                    Rectangle {
                        visible: cpInstalled
                        width: parent.width; height: 84; radius: 14
                        color: cCardBg
                        border.color: cpHudshimEnabled ? cAccent : cDividerStrong
                        border.width: 1

                        Column {
                            anchors.left: parent.left; anchors.leftMargin: 18
                            anchors.right: hudBtn.left; anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0
                            Text {
                                text: tr("Cluster/HUD TBT Filter")
                                color: cTextStrong
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(22)
                                height: 31; verticalAlignment: Text.AlignVCenter; width: parent.width
                                fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            }
                            Text {
                                text: cpHudshimEnabled
                                      ? (cpHudshimLoaded ? tr("Active (libhudshim loaded)") : tr("Enabled on next boot"))
                                      : tr("Pass-through (stock compass)")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(19); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                height: 31; verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight; width: parent.width
                            }
                        }

                        Rectangle {
                            id: hudBtn
                            anchors.right: parent.right; anchors.rightMargin: 14
                            anchors.verticalCenter: parent.verticalCenter
                            width: 112; height: 50; radius: 10
                            color: hudMa.pressed ? cBtnPressed : (cpHudshimEnabled ? cAccent : cBtnBg)
                            border.color: cpHudshimEnabled ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: cpHudshimEnabled ? tr("ON") : tr("Off")
                                color: cpHudshimEnabled ? "#FFFFFF" : cText
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 19
                            }
                            MouseArea {
                                id: hudMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    if (cpHudshimEnabled) {
                                        runAction(
                                            tr("Disabling TBT filter..."),
                                            "/api/carplay/hudshim-off", "", null,
                                            tr("Cluster/HUD TBT filter disabled (live pass-through).")
                                        );
                                    } else {
                                        runAction(
                                            tr("Enabling TBT filter..."),
                                            "/api/carplay/hudshim-on", "", null,
                                            tr("Cluster/HUD TBT filter enabled.")
                                        );
                                    }
                                }
                            }
                        }
                    }
                    Text {
                        width: parent.width
                        text: tr("Tip: Tap any setting name on the left for a detailed option guide.")
                        color: cTextSub
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(18)
                        wrapMode: Text.WordWrap
                    }
                }

                Row {
                    visible: appRoot.helpTopic === ""
                    anchors.left: parent.left; anchors.leftMargin: 36
                    anchors.right: parent.right; anchors.rightMargin: 36
                    anchors.bottom: parent.bottom; anchors.bottomMargin: 28
                    spacing: 14

                    Rectangle {
                        width: (parent.width - 14) / 2; height: 68; radius: 14
                        color: detQMa.pressed ? cBtnPressed : cBtnBg
                        border.color: detQMa.pressed ? cAccent : cBtnBorder
                        border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: tr("Wi-Fi Details")
                            color: detQMa.pressed ? cAccent : cText
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(26)
                            width: parent.width - 16
                            height: parent.height
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 23
                        }
                        MouseArea {
                            id: detQMa; anchors.fill: parent
                            onClicked: { playBeep(); appRoot.currentTab = 3; fetchStatus(); }
                        }
                    }

                    Rectangle {
                        width: (parent.width - 14) / 2; height: 68; radius: 14
                        color: refQMa.pressed ? cBtnPressed : cBtnBg
                        border.color: refQMa.pressed ? cAccent : cBtnBorder
                        border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: tr("Refresh|status")
                            color: refQMa.pressed ? cAccent : cText
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(26)
                            width: parent.width - 16
                            height: parent.height
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 23
                        }
                        MouseArea {
                            id: refQMa; anchors.fill: parent
                            onClicked: { playBeep(); refreshByDriver(tr("Status refreshed.")); }
                        }
                    }
                }

                Loader {
                    anchors.fill: parent
                    active: appRoot.helpTopic !== ""
                    visible: active
                    sourceComponent: helpDetailComp
                }
            }
        }

        // =====================================================================
        // TAB 1: CLIMATE (Ignition Auto-Heat & Bluelink Remote Climatization)
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 1
            anchors.fill: parent

            // Left Climate Pane (x: 0..950)
            Item {
                x: 0; y: 0; width: 950; height: parent.height

                // Top Climate Sub-Tab Bar (y: 0..64)
                Item {
                    x: 0; y: 0; width: parent.width; height: 64

                    Row {
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 12

                        Repeater {
                            model: [
                                { title: tr("Ignition & °C") },
                                { title: tr("%1 Climate", brandConnect) }
                            ]
                            delegate: Rectangle {
                                width: 290; height: 48; radius: 12
                                property bool active: appRoot.climateSubTab === index
                                color: active ? cAccent : (climSubMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: active ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.title
                                    color: parent.active ? "#FFFFFF" : cText
                                    font.family: parent.active ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(22)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: climSubMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        if (appRoot.ahThreshDirty) appRoot.flushAhThresholds(null);
                                        if (appRoot.rcDurDirty) appRoot.flushRcDuration(null);
                                        appRoot.climateSubTab = index;
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDividerStrong
                    }
                }

                // SUB-TAB 0: IGNITION AUTO-HEAT
                Flickable {
                    visible: appRoot.climateSubTab === 0
                    x: 0; y: 64; width: parent.width; height: parent.height - 64
                    contentWidth: width
                    contentHeight: climAhCol.height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Column {
                        id: climAhCol
                        width: 950

                    // Row 1b: Auto-Heat Seats & Steering Wheel on Ignition
                    Rectangle {
                        width: parent.width; height: 444
                        color: appRoot.helpTopic === "ah_main" ? cRailActiveBg : (ahMainHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "ah_main"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: ahMainHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("ah_main") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: ahTitleText
                                text: tr("Auto-Heat on Ignition")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 30
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - ahTitleText.width - 14
                                text: (ahEnabled || ahVentIgn !== "off")
                                      ? ((ahDrv === "off" && ahWheel === "off" && ahPas === "off" && ahRl === "off" && ahRr === "off")
                                         ? (ahVentIgn !== "off"
                                            ? tr("Seat Cool ≥ %1°C (last: %2)", ahVentT1, ahLastEvent)
                                            : (ahDriverOnly !== "off"
                                               ? tr("Solo climate active (last: %1)", ahLastEvent)
                                               : tr("Active below %1°C (last: %2)", ahMaxActiveT1, ahLastEvent)))
                                         : (ahVentIgn !== "off"
                                            ? tr("Heat < %1°C · Cool ≥ %2°C (last: %3)", ahMaxActiveT1, ahVentT1, ahLastEvent)
                                            : tr("Active below %1°C (last: %2)", ahMaxActiveT1, ahLastEvent)))
                                      : tr("Off — auto-heats seats & wheel on cold startup")
                                color: (ahEnabled || ahVentIgn !== "off") ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                            }
                        }

                        // Quick Presets + Test button
                        Item {
                            x: 36; y: 60; width: parent.width - 68; height: 48

                            Row {
                                anchors.left: parent.left
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 8

                                Repeater {
                                    model: [
                                        {
                                            val: "preset=off",
                                            label: tr("Off"),
                                            w: 96,
                                            sel: (!appRoot.ahEnabled && appRoot.ahVentIgn === "off")
                                        },
                                        {
                                            val: "preset=driver",
                                            label: tr("Driver + Wheel"),
                                            w: 214,
                                            sel: (appRoot.ahDrv === "auto" && appRoot.ahWheel === "auto" &&
                                                  appRoot.ahPas === "off" && appRoot.ahRl === "off" && appRoot.ahRr === "off")
                                        },
                                        {
                                            val: "preset=all_doors",
                                            label: tr("All Doors"),
                                            w: 164,
                                            sel: (appRoot.ahDrv === "auto" && appRoot.ahWheel === "auto" &&
                                                  appRoot.ahPas === "door" && appRoot.ahRl === "door" && appRoot.ahRr === "door")
                                        }
                                    ]
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        color: modelData.sel ? cAccent : (ahPreMa.pressed ? cBtnPressed : cBtnBg)
                                        border.color: modelData.sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: modelData.sel ? "#FFFFFF" : cText
                                            font.family: modelData.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 16; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                        }
                                        MouseArea {
                                            id: ahPreMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                var preset = modelData.val;
                                                appRoot.flushAhThresholds(function() {	// a threshold just changed is saved first
                                                    runAction(tr("Updating auto-heat settings..."), "/api/autoheat/set", "extra=" + preset);
                                                });
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                width: 106; height: 46; radius: 10
                                color: ahTestMa.pressed ? cBtnPressed : cBtnBg
                                border.color: ahTestMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: tr("Test")
                                    color: ahTestMa.pressed ? cAccent : cText
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    width: parent.width - 14; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                }
                                MouseArea {
                                    id: ahTestMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        var doTrigger = function() {
                                            runAction(
                                                tr("Testing ignition auto-heat..."),
                                                "/api/autoheat/trigger", ""
                                            );
                                        };
                                        appRoot.flushAhThresholds(doTrigger);
                                    }
                                }
                            }
                        }

                        // Per-Zone Grid (Driver, Wheel, Passenger, Rear L, Rear R)
                        Grid {
                            x: 36; y: 120
                            width: parent.width - 68
                            columns: 2
                            columnSpacing: 18
                            rowSpacing: 8

                            Repeater {
                                model: [
                                    { key: "drv",         title: tr("Driver"),      cur: appRoot.ahDrv,        kind: "two" },
                                    { key: "wheel",       title: tr("Wheel"),       cur: appRoot.ahWheel,      kind: "two" },
                                    { key: "pas",         title: tr("Passenger"),   cur: appRoot.ahPas,        kind: "three" },
                                    { key: "rl",          title: tr("Rear L"),      cur: appRoot.ahRl,         kind: "three" },
                                    { key: "rr",          title: tr("Rear R"),      cur: appRoot.ahRr,         kind: "three" },
                                    { key: "driver_only", title: tr("Driver Only"), cur: appRoot.ahDriverOnly, kind: "solo" }
                                ]
                                delegate: Rectangle {
                                    id: zoneCard
                                    property var zItem: modelData
                                    width: 432; height: 54; radius: 11
                                    color: cCardBg
                                    border.color: zItem.cur !== "off" ? cAccent : cDividerStrong
                                    border.width: 1

                                    Text {
                                        anchors.left: parent.left; anchors.leftMargin: 14
                                        anchors.right: zoneOptsRow.left; anchors.rightMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: zoneCard.zItem.title
                                        color: cTextStrong
                                        font.family: zoneCard.zItem.cur !== "off" ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(20)
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        elide: Text.ElideRight
                                    }

                                    Row {
                                        id: zoneOptsRow
                                        anchors.right: parent.right; anchors.rightMargin: 8
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 5

                                        Repeater {
                                            model: zoneCard.zItem.kind === "two"
                                                   ? [
                                                         { v: "off",  lbl: tr("Off"),  w: 84 },
                                                         { v: "auto", lbl: tr("Auto"), w: 96 }
                                                     ]
                                                   : (zoneCard.zItem.kind === "solo"
                                                      ? [
                                                            { v: "off",  lbl: tr("Off"),  w: 84 },
                                                            { v: "solo", lbl: tr("Solo"), w: 96 }
                                                        ]
                                                      : [
                                                            { v: "off",    lbl: tr("Off"),    w: 72 },
                                                            { v: "door",   lbl: tr("Door"),   w: 86 },
                                                            { v: "always", lbl: tr("Always"), w: 96 }
                                                        ])
                                            delegate: Rectangle {
                                                width: modelData.w; height: 40; radius: 8
                                                property bool zSel: zoneCard.zItem.cur === modelData.v
                                                color: zSel ? cAccent : (zOptMa.pressed ? cBtnPressed : cBtnBg)
                                                border.color: zSel ? cAccent : cBtnBorder
                                                border.width: 1
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: modelData.lbl
                                                    color: parent.zSel ? "#FFFFFF" : cText
                                                    font.family: parent.zSel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                                    font.pixelSize: fs(18)
                                                    width: parent.width - 10; height: parent.height
                                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                                }
                                                MouseArea {
                                                    id: zOptMa; anchors.fill: parent
                                                    onClicked: {
                                                        playBeep();
                                                        var zone = zoneCard.zItem.key + "=" + modelData.v;
                                                        appRoot.flushAhThresholds(function() {
                                                            runAction(tr("Updating auto-heat settings..."), "/api/autoheat/set", "extra=" + zone);
                                                        });
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Seat Threshold Scope Selector (All Seats vs per-seat Low / Med / High + Seat Cool)
                        Row {
                            x: 36; y: 310
                            width: parent.width - 68
                            spacing: 6

                            Repeater {
                                model: [
                                    { z: "all",  lbl: tr("All Seats"), w: 148 },
                                    { z: "drv",  lbl: tr("Driver"),    w: 138 },
                                    { z: "pas",  lbl: tr("Passenger"), w: 152 },
                                    { z: "rl",   lbl: tr("Rear L"),    w: 132 },
                                    { z: "rr",   lbl: tr("Rear R"),    w: 132 },
                                    { z: "vent", lbl: tr("Seat Cool"), w: 150 }
                                ]
                                delegate: Rectangle {
                                    width: modelData.w; height: 44; radius: 10
                                    property bool zSel: appRoot.ahThreshZone === modelData.z
                                    color: zSel ? cAccent : (ahTzMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: zSel ? cAccent : cBtnBorder
                                    border.width: 1

                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.lbl
                                        color: parent.zSel ? "#FFFFFF" : cText
                                        font.family: parent.zSel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(18)
                                        width: parent.width - 14; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                    }

                                    MouseArea {
                                        id: ahTzMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.ahThreshUserPicked = true;
                                            appRoot.ahThreshZone = modelData.z;
                                        }
                                    }
                                }
                            }
                        }

                        // Context-Aware Outside Temperature Threshold Steppers
                        // - All Seats / Driver: Low, Med, High, Wheel (4 steppers)
                        // - Passenger:          Low, Med, High        (3 steppers; no steering wheel)
                        // - Rear L / Rear R:    Low, High             (2 steppers; 2-stage rear heaters, no wheel)
                        // - Seat Cool:          Ignition mode + Low, Med, High (≥ °C)
                        Row {
                            x: 36; y: 366
                            width: parent.width - 68
                            spacing: appRoot.ahThreshZone === "vent" ? 10 : 12

                            Rectangle {
                                visible: appRoot.ahThreshZone === "vent"
                                width: 242; height: 58; radius: 11
                                color: cCardBg
                                border.color: appRoot.ahVentIgn !== "off" ? cAccent : cDividerStrong
                                border.width: 1

                                Rectangle {
                                    anchors.left: parent.left; anchors.leftMargin: 6
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 44; height: 46; radius: 8
                                    color: vIgnPrevMa.pressed ? cBtnPressed : cBtnBg
                                    border.color: vIgnPrevMa.pressed ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: "‹"
                                        color: cTextStrong
                                        font.family: "HKMC_FONT_B"; font.pixelSize: 28
                                    }
                                    MouseArea {
                                        id: vIgnPrevMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.applyVentIgnMode(appRoot.stepVentIgnMode(appRoot.ahVentIgn, -1));
                                        }
                                    }
                                }

                                Column {
                                    anchors.centerIn: parent
                                    width: parent.width - 104
                                    spacing: 0
                                    Text {
                                        width: parent.width
                                        horizontalAlignment: Text.AlignHCenter
                                        text: tr("On Ignition")
                                        color: cTextSub
                                        font.family: "HKMC_FONT_R"; font.pixelSize: fs(15)
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 13
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        width: parent.width
                                        horizontalAlignment: Text.AlignHCenter
                                        text: appRoot.ventIgnModeLabel(appRoot.ahVentIgn)
                                        color: appRoot.ahVentIgn !== "off" ? cAccent : cTextStrong
                                        font.family: "HKMC_FONT_B"; font.pixelSize: fs(19)
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                        elide: Text.ElideRight
                                    }
                                }

                                MouseArea {
                                    anchors.left: parent.left; anchors.leftMargin: 52
                                    anchors.right: parent.right; anchors.rightMargin: 52
                                    anchors.top: parent.top; anchors.bottom: parent.bottom
                                    onClicked: {
                                        playBeep();
                                        appRoot.applyVentIgnMode(appRoot.stepVentIgnMode(appRoot.ahVentIgn, 1));
                                    }
                                }

                                Rectangle {
                                    anchors.right: parent.right; anchors.rightMargin: 6
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 44; height: 46; radius: 8
                                    color: vIgnNextMa.pressed ? cBtnPressed : cBtnBg
                                    border.color: vIgnNextMa.pressed ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: "›"
                                        color: cTextStrong
                                        font.family: "HKMC_FONT_B"; font.pixelSize: 28
                                    }
                                    MouseArea {
                                        id: vIgnNextMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.applyVentIgnMode(appRoot.stepVentIgnMode(appRoot.ahVentIgn, 1));
                                        }
                                    }
                                }
                            }

                            Repeater {
                                model: (appRoot.ahThreshZone === "vent") ? [
                                    { key: "vent_t1", title: tr("Low"),  w: 202, val: appRoot.ahVentT1, isVent: true },
                                    { key: "vent_t2", title: tr("Med"),  w: 202, val: appRoot.ahVentT2, isVent: true },
                                    { key: "vent_t3", title: tr("High"), w: 202, val: appRoot.ahVentT3, isVent: true }
                                ] : (appRoot.ahThreshZone === "rl" || appRoot.ahThreshZone === "rr") ? [
                                    {
                                        key: appRoot.ahThreshZone + "_t1",
                                        title: tr("Low"),
                                        w: 434,
                                        val: (appRoot.ahThreshZone === "rl") ? appRoot.ahRlT1 : appRoot.ahRrT1
                                    },
                                    {
                                        key: appRoot.ahThreshZone + "_t3",
                                        title: tr("High"),
                                        w: 434,
                                        val: (appRoot.ahThreshZone === "rl") ? appRoot.ahRlT3 : appRoot.ahRrT3
                                    }
                                ] : (appRoot.ahThreshZone === "pas") ? [
                                    { key: "pas_t1", title: tr("Low"),  w: 285, val: appRoot.ahPasT1 },
                                    { key: "pas_t2", title: tr("Med"),  w: 285, val: appRoot.ahPasT2 },
                                    { key: "pas_t3", title: tr("High"), w: 285, val: appRoot.ahPasT3 }
                                ] : [
                                    {
                                        key: (appRoot.ahThreshZone === "all") ? "t_lvl1" : "drv_t1",
                                        title: tr("Low"),
                                        w: 211,
                                        val: (appRoot.ahThreshZone === "drv") ? appRoot.ahDrvT1 : appRoot.ahTLvl1
                                    },
                                    {
                                        key: (appRoot.ahThreshZone === "all") ? "t_lvl2" : "drv_t2",
                                        title: tr("Med"),
                                        w: 211,
                                        val: (appRoot.ahThreshZone === "drv") ? appRoot.ahDrvT2 : appRoot.ahTLvl2
                                    },
                                    {
                                        key: (appRoot.ahThreshZone === "all") ? "t_lvl3" : "drv_t3",
                                        title: tr("High"),
                                        w: 211,
                                        val: (appRoot.ahThreshZone === "drv") ? appRoot.ahDrvT3 : appRoot.ahTLvl3
                                    },
                                    { key: "t_wheel", title: tr("Wheel"), w: 211, val: appRoot.ahTWheel }
                                ]
                                delegate: Rectangle {
                                    id: tStepCard
                                    property var tItem: modelData
                                    width: tStepCard.tItem.w; height: 58; radius: 11
                                    color: cCardBg
                                    border.color: appRoot.ahThreshFailed ? cWarn : appRoot.ahThreshDirty ? cAccent : cDividerStrong
                                    border.width: 1

                                    Rectangle {
                                        anchors.left: parent.left; anchors.leftMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 46; height: 46; radius: 8
                                        color: tDecMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: tDecMa.pressed ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: "−"
                                            color: cTextStrong
                                            font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                        }
                                        MouseArea {
                                            id: tDecMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                appRoot.adjustAhThreshold(tStepCard.tItem.key, tStepCard.tItem.val - 1);
                                            }
                                        }
                                    }

                                    Column {
                                        anchors.centerIn: parent
                                        width: parent.width - 108
                                        spacing: 0
                                        Text {
                                            width: parent.width
                                            horizontalAlignment: Text.AlignHCenter
                                            text: tStepCard.tItem.title
                                            color: cTextSub
                                            font.family: "HKMC_FONT_R"; font.pixelSize: fs(17)
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 14
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            width: parent.width
                                            horizontalAlignment: Text.AlignHCenter
                                            text: (tStepCard.tItem.isVent ? "≥ " : "< ") + tStepCard.tItem.val + "°C"
                                            color: cTextStrong
                                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(20)
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                    }

                                    Rectangle {
                                        anchors.right: parent.right; anchors.rightMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 46; height: 46; radius: 8
                                        color: tIncMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: tIncMa.pressed ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: "+"
                                            color: cTextStrong
                                            font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                        }
                                        MouseArea {
                                            id: tIncMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                appRoot.adjustAhThreshold(tStepCard.tItem.key, tStepCard.tItem.val + 1);
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                            visible: false
                        }
                    }
                    }
                }

                // SUB-TAB 1: BLUELINK REMOTE CLIMATIZATION
                Flickable {
                    visible: appRoot.climateSubTab === 1
                    x: 0; y: 64; width: parent.width; height: parent.height - 64
                    contentWidth: width
                    contentHeight: climRcCol.height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    Column {
                        id: climRcCol
                        width: 950

                        // 1. Summer Vent-Only Mode (Off / Smart / Always)
                        Rectangle {
                            width: parent.width; height: 108
                            color: appRoot.helpTopic === "rc_vent_only" ? cRailActiveBg : (rcVoHelpMa.pressed ? cRowPressed : "transparent")
                            Rectangle { visible: appRoot.helpTopic === "rc_vent_only"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                            MouseArea { id: rcVoHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("rc_vent_only") }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.leftMargin: 36
                                anchors.right: rcVentModeRow.left; anchors.rightMargin: 16
                                spacing: 4

                                Row {
                                    height: 38
                                    spacing: 10
                                    Text {
                                        text: tr("Summer Vent-Only Mode")
                                        color: cTextStrong
                                        font.family: "HKMC_FONT_R"
                                        font.pixelSize: 29
                                        height: 38; verticalAlignment: Text.AlignVCenter
                                    }
                                    Rectangle {
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: voBetaTxt.implicitWidth + 16
                                        height: 24
                                        radius: 6
                                        color: cWarnBg
                                        border.width: 1
                                        border.color: cWarn
                                        Text {
                                            id: voBetaTxt
                                            anchors.centerIn: parent
                                            text: "BETA"
                                            color: cWarn
                                            font.family: "HKMC_FONT_B"
                                            font.pixelSize: 13
                                        }
                                    }
                                }
                                Text {
                                    text: rcVentOnly === "always"
                                          ? tr("Always — fresh-air fan only on every start (A/C & heater off unless Defrost)")
                                          : (rcVentOnly === "smart"
                                             ? tr("Smart — Max Heating runs Vent-Only when warm (≥ Seat Cool °C); Normal & Max Cool unchanged")
                                             : tr("Off — standard %1 A/C cooling and cabin heating", brandConnect))
                                    color: rcVentOnly !== "off" ? cAccent : cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(19)
                                    elide: Text.ElideRight
                                    width: parent.width
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 16
                                }
                            }

                            Row {
                                id: rcVentModeRow
                                anchors.right: parent.right; anchors.rightMargin: 32
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 8

                                Repeater {
                                    model: [
                                        { val: "off",    label: tr("Off"),        w: 88 },
                                        { val: "smart",  label: tr("Smart"),  w: 118 },
                                        { val: "always", label: tr("Always"), w: 124 }
                                    ]
                                    delegate: Rectangle {
                                        width: modelData.w; height: 54; radius: 12
                                        property bool sel: appRoot.rcVentOnly === modelData.val
                                        color: sel ? cAccent : (rcVoMa.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(21)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                        }
                                        MouseArea {
                                            id: rcVoMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                runAction(
                                                    tr("Updating remote climate settings..."),
                                                    "/api/rclimate/set", "extra=vent_only=" + modelData.val
                                                );
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                                anchors.leftMargin: 32; anchors.rightMargin: 32
                                height: 1; color: cDivider
                            }
                        }

                        // 2. Air Intake / Recirculation Override
                        Rectangle {
                            width: parent.width; height: 108
                            color: appRoot.helpTopic === "rc_recirc" ? cRailActiveBg : (rcRecHelpMa.pressed ? cRowPressed : "transparent")
                            Rectangle { visible: appRoot.helpTopic === "rc_recirc"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                            MouseArea { id: rcRecHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("rc_recirc") }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.leftMargin: 36
                                anchors.right: rcRecircRow.left; anchors.rightMargin: 16
                                spacing: 4

                                Text {
                                    text: tr("Air Intake / Recirculation")
                                    color: cTextStrong
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: 29
                                    height: 38; verticalAlignment: Text.AlignVCenter
                                }
                                Text {
                                    text: rcRecirc === "fresh"
                                          ? tr("Fresh Air — flushes hot cabin air using outside intake")
                                          : (rcRecirc === "recirc"
                                             ? tr("Recirculate — closes outside intake during remote climate")
                                             : tr("Stock — automatic DATC intake (Vent-Only uses Fresh Air)"))
                                    color: rcRecirc !== "stock" ? cAccent : cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(19)
                                    elide: Text.ElideRight
                                    width: parent.width
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 16
                                }
                            }

                            Row {
                                id: rcRecircRow
                                anchors.right: parent.right; anchors.rightMargin: 32
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 8

                                Repeater {
                                    model: [
                                        { val: "stock",  label: tr("Stock"),       w: 96 },
                                        { val: "fresh",  label: tr("Fresh Air"),   w: 132 },
                                        { val: "recirc", label: tr("Recirculate"), w: 146 }
                                    ]
                                    delegate: Rectangle {
                                        width: modelData.w; height: 54; radius: 12
                                        property bool sel: appRoot.rcRecirc === modelData.val
                                        color: sel ? cAccent : (rcRecMa.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: rcRecMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                runAction(
                                                    tr("Updating remote climate settings..."),
                                                    "/api/rclimate/set", "extra=recirc=" + modelData.val
                                                );
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                                anchors.leftMargin: 32; anchors.rightMargin: 32
                                height: 1; color: cDivider
                            }
                        }

                        // 3. Remote Climate: Heated Front Seats (cold starts)
                        Rectangle {
                            width: parent.width; height: 108
                            color: appRoot.helpTopic === "rc_seat_heat" ? cRailActiveBg : (rcShHelpMa.pressed ? cRowPressed : "transparent")
                            Rectangle { visible: appRoot.helpTopic === "rc_seat_heat"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                            MouseArea { id: rcShHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("rc_seat_heat") }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.leftMargin: 36
                                anchors.right: rcSegRow.left; anchors.rightMargin: 16
                                spacing: 4

                                Text {
                                    text: tr("Front Seat Heating (Cold)")
                                    color: cTextStrong
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: 29
                                    height: 38; verticalAlignment: Text.AlignVCenter
                                }
                                Text {
                                    text: rcSeats === "auto"
                                          ? tr("Auto (< %1°C) — uses your Driver & Passenger temperature thresholds", Math.max(ahDrvT1, ahPasT1))
                                          : (rcSeats !== "off"
                                             ? (tr("Auto-heats front seats (level %1) on cold %2 start", seatLevelLabel(rcSeats), brandConnect))
                                             : tr("Off — leave %1 remote seat heating off", brandConnect))
                                    color: rcSeats !== "off" ? cAccent : cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(19)
                                    elide: Text.ElideRight
                                    width: parent.width
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 16
                                }
                            }

                            Row {
                                id: rcSegRow
                                anchors.right: parent.right; anchors.rightMargin: 32
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 6

                                Repeater {
                                    model: [
                                        { val: "off",  label: tr("Off"),         w: 70 },
                                        { val: "auto", label: tr("Auto °C"), w: 104 },
                                        { val: "6",    label: tr("Low"),     w: 74 },
                                        { val: "7",    label: tr("Med"),     w: 74 },
                                        { val: "8",    label: tr("High"),    w: 78 }
                                    ]
                                    delegate: Rectangle {
                                        width: modelData.w; height: 54; radius: 12
                                        property bool sel: appRoot.rcSeats === modelData.val
                                        color: sel ? cAccent : (rcLvlMa.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(21)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit
                                            minimumPixelSize: 17
                                        }
                                        MouseArea {
                                            id: rcLvlMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                runAction(
                                                    tr("Updating remote seat heating..."),
                                                    "/api/rclimate/set", "extra=seats_heat=" + modelData.val
                                                );
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                                anchors.leftMargin: 32; anchors.rightMargin: 32
                                height: 1; color: cDivider
                            }
                        }

                        // 4. Remote Climate: Ventilated Front Seats (cooling / Vent-Only starts)
                        Rectangle {
                            width: parent.width; height: 108
                            color: appRoot.helpTopic === "rc_seat_vent" ? cRailActiveBg : (rcSvHelpMa.pressed ? cRowPressed : "transparent")
                            Rectangle { visible: appRoot.helpTopic === "rc_seat_vent"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                            MouseArea { id: rcSvHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("rc_seat_vent") }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.leftMargin: 36
                                anchors.right: rcVentSeatRow.left; anchors.rightMargin: 16
                                spacing: 4

                                Text {
                                    text: tr("Front Seat Ventilation (Summer)")
                                    color: cTextStrong
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: 29
                                    height: 38; verticalAlignment: Text.AlignVCenter
                                }
                                Text {
                                    text: rcSeatsVent === "auto"
                                          ? tr("Auto (≥ %1°C) — uses your Seat Cool temperature thresholds", ahVentT1)
                                          : (rcSeatsVent !== "off"
                                             ? tr("Cools front seats (level %1) on summer / Vent-Only start", seatLevelLabel(rcSeatsVent))
                                             : tr("Off — leave front seat ventilation off during remote climate"))
                                    color: rcSeatsVent !== "off" ? cAccent : cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(19)
                                    elide: Text.ElideRight
                                    width: parent.width
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 16
                                }
                            }

                            Row {
                                id: rcVentSeatRow
                                anchors.right: parent.right; anchors.rightMargin: 32
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 6

                                Repeater {
                                    model: [
                                        { val: "off",  label: tr("Off"),         w: 70 },
                                        { val: "auto", label: tr("Auto °C"), w: 104 },
                                        { val: "3",    label: tr("Low"),     w: 74 },
                                        { val: "4",    label: tr("Med"),     w: 74 },
                                        { val: "5",    label: tr("High"),    w: 78 }
                                    ]
                                    delegate: Rectangle {
                                        width: modelData.w; height: 54; radius: 12
                                        property bool sel: appRoot.rcSeatsVent === modelData.val
                                        color: sel ? cAccent : (rcVstMa.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(21)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit
                                            minimumPixelSize: 17
                                        }
                                        MouseArea {
                                            id: rcVstMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                runAction(
                                                    tr("Updating remote climate settings..."),
                                                    "/api/rclimate/set", "extra=seats_vent=" + modelData.val
                                                );
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                                anchors.leftMargin: 32; anchors.rightMargin: 32
                                height: 1; color: cDivider
                            }
                        }

                        // 5. Climatization Time (Min / Max 15 min .. 24 h)
                        Rectangle {
                            visible: evFeatures
                            width: parent.width; height: 114
                            color: appRoot.helpTopic === "rc_duration" ? cRailActiveBg : (rcDurHelpMa.pressed ? cRowPressed : "transparent")
                            Rectangle { visible: appRoot.helpTopic === "rc_duration"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                            MouseArea { id: rcDurHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("rc_duration") }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.leftMargin: 36
                                anchors.right: rcMinMaxRow.left; anchors.rightMargin: 16
                                spacing: 4

                                Text {
                                    text: tr("Climatization Time (Min / Max)")
                                    color: cTextStrong
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: 29
                                    height: 38; verticalAlignment: Text.AlignVCenter
                                }
                                Text {
                                    text: (rcMinMin === 15 && rcMaxMin === 15)
                                          ? tr("Stock 15 min — adjust Min/Max up to 24 h (set Min = Max for fixed time)")
                                          : ((rcMinMin === rcMaxMin)
                                             ? tr("Fixed %1 — runs full duration without stopping early", formatRcMin(rcMinMin))
                                             : tr("Runs at least %1, up to %2 until cabin settles", formatRcMin(rcMinMin), formatRcMin(rcMaxMin)))
                                    color: (rcMinMin !== 15 || rcMaxMin !== 15) ? cAccent : cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(19)
                                    elide: Text.ElideRight
                                    width: parent.width
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 16
                                }
                            }

                            Row {
                                id: rcMinMaxRow
                                anchors.right: parent.right; anchors.rightMargin: 32
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 10

                                // Min Time Stepper
                                Rectangle {
                                    width: 192; height: 60; radius: 11
                                    color: cCardBg
                                    border.color: appRoot.rcDurFailed ? cWarn : appRoot.rcDurDirty ? cAccent : cDividerStrong; border.width: 1

                                    Rectangle {
                                        anchors.left: parent.left; anchors.leftMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 44; height: 46; radius: 8
                                        color: rcMinDecMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: rcMinDecMa.pressed ? cAccent : cBtnBorder; border.width: 1
                                        opacity: 1.0
                                        Text { anchors.centerIn: parent; text: "−"; color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26 }
                                        MouseArea {
                                            id: rcMinDecMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                appRoot.adjustRcDuration("min", -1);
                                            }
                                        }
                                    }
                                    Column {
                                        anchors.centerIn: parent; width: parent.width - 104; spacing: 0
                                        Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: tr("Min"); color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: fs(16) }
                                        Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: appRoot.formatRcMin(appRoot.rcMinMin); color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: fs(20); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15 }
                                    }
                                    Rectangle {
                                        anchors.right: parent.right; anchors.rightMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 44; height: 46; radius: 8
                                        color: rcMinIncMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: rcMinIncMa.pressed ? cAccent : cBtnBorder; border.width: 1
                                        opacity: 1.0
                                        Text { anchors.centerIn: parent; text: "+"; color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26 }
                                        MouseArea {
                                            id: rcMinIncMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                appRoot.adjustRcDuration("min", 1);
                                            }
                                        }
                                    }
                                }

                                // Max Time Stepper
                                Rectangle {
                                    width: 192; height: 60; radius: 11
                                    color: cCardBg
                                    border.color: appRoot.rcDurFailed ? cWarn : appRoot.rcDurDirty ? cAccent : cDividerStrong; border.width: 1

                                    Rectangle {
                                        anchors.left: parent.left; anchors.leftMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 44; height: 46; radius: 8
                                        color: rcMaxDecMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: rcMaxDecMa.pressed ? cAccent : cBtnBorder; border.width: 1
                                        opacity: 1.0
                                        Text { anchors.centerIn: parent; text: "−"; color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26 }
                                        MouseArea {
                                            id: rcMaxDecMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                appRoot.adjustRcDuration("max", -1);
                                            }
                                        }
                                    }
                                    Column {
                                        anchors.centerIn: parent; width: parent.width - 104; spacing: 0
                                        Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: tr("Max"); color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: fs(16) }
                                        Text { width: parent.width; horizontalAlignment: Text.AlignHCenter; text: appRoot.formatRcMin(appRoot.rcMaxMin); color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: fs(20); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15 }
                                    }
                                    Rectangle {
                                        anchors.right: parent.right; anchors.rightMargin: 6
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 44; height: 46; radius: 8
                                        color: rcMaxIncMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: rcMaxIncMa.pressed ? cAccent : cBtnBorder; border.width: 1
                                        opacity: 1.0
                                        Text { anchors.centerIn: parent; text: "+"; color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26 }
                                        MouseArea {
                                            id: rcMaxIncMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                appRoot.adjustRcDuration("max", 1);
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                                anchors.leftMargin: 32; anchors.rightMargin: 32
                                height: 1; color: cDivider
                            }
                        }

                        // 6. Remote Climate DLT Logging Toggle
                        Rectangle {
                            width: parent.width; height: 92
                            color: appRoot.helpTopic === "rc_log" ? cRailActiveBg : ((rowRcLogHelpMa.pressed || rowRcLogMa.pressed) ? cRowPressed : "transparent")
                            Rectangle { visible: appRoot.helpTopic === "rc_log"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.leftMargin: 36
                                anchors.right: rcLogSwitch.left; anchors.rightMargin: 24
                                spacing: 3

                                Text {
                                    text: tr("%1 Remote Climate Log", brandConnect)
                                    color: cTextStrong
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: 29
                                    height: 38; verticalAlignment: Text.AlignVCenter
                                }
                                Text {
                                    text: rcLogEnabled
                                          ? tr("Active — logs TmsRemoteApp requests & 0x4A2 frames in remote-climate.log")
                                          : tr("Off — enable to inspect %1 remote climate events", brandConnect)
                                    color: cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    elide: Text.ElideRight
                                    width: parent.width
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                            }

                            Rectangle {
                                id: rcLogSwitch
                                anchors.right: parent.right; anchors.rightMargin: 36
                                anchors.verticalCenter: parent.verticalCenter
                                width: 104; height: 50; radius: 25
                                color: rcLogEnabled ? cAccent : cSwitchOff

                                Rectangle {
                                    width: 40; height: 40; radius: 20
                                    y: 5
                                    x: rcLogEnabled ? 59 : 5
                                    color: "#FFFFFF"
                                    Behavior on x { NumberAnimation { duration: 150 } }
                                }
                            }

                            MouseArea {
                                id: rowRcLogHelpMa
                                anchors.left: parent.left; anchors.right: rowRcLogMa.left
                                anchors.top: parent.top; anchors.bottom: parent.bottom
                                onClicked: appRoot.selectHelp("rc_log")
                            }

                            MouseArea {
                                id: rowRcLogMa
                                width: 168
                                anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                                onClicked: {
                                    playBeep();
                                    runAction(
                                        tr("Updating remote climate log..."),
                                        "/api/rclimate/log", "extra=" + (rcLogEnabled ? "off" : "on")
                                    );
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                x: 950; y: 0; width: 1; height: parent.height
                color: cDivider
            }

            // Right Climate Summary Panel
            Item {
                x: 951; y: 0; width: 589; height: parent.height

                Column {
                    visible: appRoot.helpTopic === ""
                    anchors.top: parent.top; anchors.topMargin: 18
                    anchors.left: parent.left; anchors.leftMargin: 32
                    anchors.right: parent.right; anchors.rightMargin: 32
                    spacing: 12

                    Text {
                        text: tr("Climate Services Status")
                        color: cTextStrong
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: fs(26)
                        height: 38; verticalAlignment: Text.AlignVCenter
                    }

                    Rectangle {
                        width: parent.width; height: evFeatures ? 246 : 214; radius: 14
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1

                        Column {
                            anchors.fill: parent
                            anchors.leftMargin: 18; anchors.rightMargin: 18
                            anchors.topMargin: 12; anchors.bottomMargin: 12
                            spacing: 4

                            Repeater {
                                model: [
                                    { k: tr("Ignition auto-heat"), v: autoHeatStatusLabel(), hi: (ahEnabled || ahVentIgn !== "off") },
                                    { k: tr("Summer Vent-Only"), v: ventOnlyModeLabel(rcVentOnly), hi: rcVentOnly !== "off" },
                                    { k: tr("Air intake"), v: recircModeLabel(rcRecirc), hi: rcRecirc !== "stock" },
                                    { k: tr("Remote seat heat"), v: seatLevelLabel(rcSeats), hi: rcSeats !== "off" },
                                    { k: tr("Remote seat vent"), v: seatLevelLabel(rcSeatsVent), hi: rcSeatsVent !== "off" },
                                    { ev: true, k: tr("Climatization time"), v: (rcMinMin === rcMaxMin) ? formatRcMin(rcMinMin) : (formatRcMin(rcMinMin) + " – " + formatRcMin(rcMaxMin)), hi: (rcMinMin !== 15 || rcMaxMin !== 15) },
                                    { k: tr("Remote climate log"), v: rcLogEnabled ? tr("ON") : tr("Off"), hi: rcLogEnabled }
                                ].filter(function(o) { return evFeatures || !o.ev; })
                                delegate: Row {
                                    width: parent ? parent.width : 0
                                    Text {
                                        width: parent.width * 0.56
                                        text: modelData.k
                                        color: cTextSub
                                        font.family: "HKMC_FONT_R"; font.pixelSize: fs(20); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17; height: 28; verticalAlignment: Text.AlignVCenter
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        width: parent.width * 0.44
                                        horizontalAlignment: Text.AlignRight
                                        text: modelData.v
                                        color: modelData.hi ? cAccent : cTextStrong
                                        font.family: modelData.hi ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(20); height: 28; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17; elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: appRoot.climateSubTab === 0
                              ? tr("Ignition auto-heat triggers once per cold startup based on outside temperature and live door boarding without overriding manual changes.")
                              : tr("Smart Vent-Only flushes hot summer cabin air with fresh outside air (A/C & PTC off) on mild %1 starts while keeping Max Cooling (LO) A/C and winter heating active.", brandConnect)
                        color: cText
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(20)
                        lineHeightMode: Text.FixedHeight; lineHeight: 28
                        wrapMode: Text.WordWrap
                    }

                    Text {
                        width: parent.width
                        text: tr("Tip: Tap any setting name on the left for a detailed option guide.")
                        color: cTextSub
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(18)
                        wrapMode: Text.WordWrap
                    }
                }

                Loader {
                    anchors.fill: parent
                    active: appRoot.helpTopic !== ""
                    visible: active
                    sourceComponent: helpDetailComp
                }
            }
        }

        // =====================================================================
        // TAB 2: VEHICLE & CONTROLS (Pre-conditioning, Star Buttons, SLI, Status Bar)
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 2 && !drivesShown && !ddOpen
            anchors.fill: parent

            Flickable {
                x: 0; y: 0; width: 950; height: parent.height
                contentWidth: width
                contentHeight: tab1Col.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds

                Column {
                    id: tab1Col
                    width: 950

                    // Row 1: Manual Battery Pre-conditioning + Max Duration (30 / 45 / 60 min) (#109)
                    Rectangle {
                        visible: evFeatures
                        width: parent.width; height: 174
                        color: appRoot.helpTopic === "precond" ? cRailActiveBg : ((rowPcHelpMa.pressed || rowPcMa.pressed) ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "precond"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                        MouseArea {
                            id: rowPcHelpMa
                            anchors.fill: parent
                            onClicked: appRoot.selectHelp("precond")
                        }

                        Column {
                            anchors.top: parent.top; anchors.topMargin: 16
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: pcSwitch.left; anchors.rightMargin: 24
                            spacing: 4

                            Text {
                                text: tr("Manual Battery Pre-conditioning")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 31
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: precondRunning
                                      ? (tr("ACTIVE · %1 / %2 min — sending CAN 0x4ED/0x0C7", Math.floor(precondElapsed / 60), Math.floor(precondMax / 60)))
                                      : tr("Off — trigger battery heating without setting a nav charger")
                                color: precondRunning ? cWarn : cTextSub
                                font.family: precondRunning ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 34; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        Rectangle {
                            id: pcSwitch
                            anchors.right: parent.right; anchors.rightMargin: 36
                            anchors.top: parent.top; anchors.topMargin: 30
                            width: 104; height: 50; radius: 25
                            color: precondRunning ? cWarn : cSwitchOff

                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: precondRunning ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }

                        MouseArea {
                            id: rowPcMa
                            width: 168; height: 104
                            anchors.right: parent.right; anchors.top: parent.top
                            onClicked: {
                                playBeep();
                                if (precondRunning) {
                                    runAction(
                                        tr("Stopping pre-conditioning..."),
                                        "/api/precond/stop", "", null,
                                        tr("Battery pre-conditioning stopped.")
                                    );
                                } else {
                                    runAction(
                                        tr("Requesting pre-conditioning..."),
                                        "/api/precond/start", "", null,
                                        tr("Pre-conditioning requested (starts in ~1 min if < 21 C).")
                                    );
                                }
                            }
                        }

                        Row {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 16
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 12

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: tr("Max duration")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                            }

                            Repeater {
                                model: [
                                    { val: 30, label: tr("30 min") },
                                    { val: 45, label: tr("45 min") },
                                    { val: 60, label: tr("60 min") }
                                ]
                                delegate: Rectangle {
                                    width: 118; height: 46; radius: 10
                                    property bool sel: appRoot.precondMaxMin === modelData.val
                                    color: sel ? cAccent : (pcDurMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: sel ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cText
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(20)
                                        width: parent.width - 12; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                    }
                                    MouseArea {
                                        id: pcDurMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.selectHelp("precond");
                                            runAction(
                                                tr("Updating preconditioning duration..."),
                                                "/api/precond/max-min", "extra=" + modelData.val
                                            );
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 1b: Auto Preconditioning (Google Maps / Apple Maps) + Min SoC selector
                    Rectangle {
                        visible: evFeatures
                        width: parent.width; height: 184
                        color: appRoot.helpTopic === "auto_precond" ? cRailActiveBg : ((rowPcAutoHelpMa.pressed || rowPcAutoMa.pressed) ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "auto_precond"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                        MouseArea {
                            id: rowPcAutoHelpMa
                            anchors.fill: parent
                            onClicked: appRoot.selectHelp("auto_precond")
                        }

                        Column {
                            anchors.top: parent.top; anchors.topMargin: 16
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: pcAutoSwitch.left; anchors.rightMargin: 24
                            spacing: 4

                            Text {
                                text: tr("Auto Preconditioning (Google / Apple Maps)")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 31
                                height: 40; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit; minimumPixelSize: 18
                                elide: Text.ElideRight; width: parent.width
                            }
                            Text {
                                text: precondAuto
                                      ? tr("Enabled — heats automatically on routes to >= 50 kW DC chargers (< 20 °C, >= %1% SoC)", precondMinSoc)
                                      : tr("Off — start battery heating manually or via built-in Navigation")
                                color: precondAuto ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 34; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                            }
                        }

                        Rectangle {
                            id: pcAutoSwitch
                            anchors.right: parent.right; anchors.rightMargin: 36
                            anchors.top: parent.top; anchors.topMargin: 28
                            width: 104; height: 50; radius: 25
                            color: precondAuto ? cAccent : cSwitchOff

                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: precondAuto ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }

                        MouseArea {
                            id: rowPcAutoMa
                            width: 168; height: 106
                            anchors.right: parent.right; anchors.top: parent.top
                            onClicked: {
                                playBeep();
                                runAction(
                                    tr("Updating auto preconditioning..."),
                                    "/api/precond/auto", "extra=" + (precondAuto ? "off" : "on")
                                );
                            }
                        }

                        // Compact Min SoC selector pills (15% / 17% / 20% / 25% / 30%)
                        Row {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 18
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 36
                            spacing: 12

                            Text {
                                id: pcMinSocLbl
                                text: tr("Min SoC (%1%)", precondMinSoc)
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                                height: 52; verticalAlignment: Text.AlignVCenter
                                width: 170
                                fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                elide: Text.ElideRight
                            }

                            Repeater {
                                model: [17, 20]
                                delegate: Rectangle {
                                    property bool sel: appRoot.precondMinSoc === modelData
                                    width: Math.floor((parent.width - pcMinSocLbl.width - 12 * 2) / 2)
                                    height: 52; radius: 10
                                    color: sel ? cAccent : (pcSocMa.pressed ? cBtnPressed : cBtnBg)
                                    border.width: sel ? 0 : 1
                                    border.color: cBtnBorder

                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData + "%"
                                        color: sel ? "#FFFFFF" : cTextStrong
                                        font.family: "HKMC_FONT_R"
                                        font.pixelSize: fs(22)
                                    }
                                    MouseArea {
                                        id: pcSocMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.selectHelp("auto_precond");
                                            runAction(
                                                tr("Updating minimum SoC..."),
                                                "/api/precond/min-soc", "extra=" + modelData
                                            );
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 4a: Physical Console Star (★) Button Remap
                    Rectangle {
                        width: parent.width; height: 178
                        color: appRoot.helpTopic === "star_console" ? cRailActiveBg : (starConsHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "star_console"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: starConsHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("star_console") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: starTitle
                                text: tr("Physical Star (★) Button")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - starTitle.width - 14
                                text: starActionDesc(starKeyMode)
                                color: starKeyMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                            }
                        }

                        Column {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 8

                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow1()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.starKeyMode === modelData.val
                                        color: sel ? cAccent : (starMa1.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: starMa1; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring Star button..."), "/api/starkey/mode", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow2()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.starKeyMode === modelData.val
                                        color: sel ? cAccent : (starMa2.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: starMa2; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring Star button..."), "/api/starkey/mode", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 4b: Steering-Wheel Star (★) Button Remap
                    Rectangle {
                        width: parent.width; height: 178
                        color: appRoot.helpTopic === "star_wheel" ? cRailActiveBg : (starWheelHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "star_wheel"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: starWheelHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("star_wheel") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: wheelTitle
                                text: tr("Steering-Wheel Star (★) Button")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - wheelTitle.width - 14
                                text: starActionDesc(wheelKeyMode)
                                color: wheelKeyMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                            }
                        }

                        Column {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 8

                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow1()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.wheelKeyMode === modelData.val
                                        color: sel ? cAccent : (wheelStarMa1.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: wheelStarMa1; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring Star button..."), "/api/starkey/wheel", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow2()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.wheelKeyMode === modelData.val
                                        color: sel ? cAccent : (wheelStarMa2.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: wheelStarMa2; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring Star button..."), "/api/starkey/wheel", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 4d: Console MAP Button Remap (#81)
                    Rectangle {
                        width: parent.width; height: 178
                        color: appRoot.helpTopic === "map_key" ? cRailActiveBg : (mapKeyHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "map_key"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: mapKeyHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("map_key") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: mapKeyTitle
                                text: tr("Console MAP Button")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - mapKeyTitle.width - 14
                                text: hwKeyDesc(mapKeyMode, true)
                                color: mapKeyMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                            }
                        }

                        Column {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 8

                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow1()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.mapKeyMode === modelData.val
                                        color: sel ? cAccent : (mapKeyMa1.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: mapKeyMa1; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/map", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow2()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.mapKeyMode === modelData.val
                                        color: sel ? cAccent : (mapKeyMa2.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: mapKeyMa2; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/map", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 4d2: Console NAV Button Remap (#81)
                    Rectangle {
                        width: parent.width; height: 178
                        color: appRoot.helpTopic === "nav_key" ? cRailActiveBg : (navKeyHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "nav_key"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: navKeyHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("nav_key") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: navKeyTitle
                                text: tr("Console NAV Button")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - navKeyTitle.width - 14
                                text: hwKeyDesc(navKeyMode, true)
                                color: navKeyMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                            }
                        }

                        Column {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 8

                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow1()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.navKeyMode === modelData.val
                                        color: sel ? cAccent : (navKeyMa1.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                        }
                                        MouseArea {
                                            id: navKeyMa1; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/nav", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow2()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.navKeyMode === modelData.val
                                        color: sel ? cAccent : (navKeyMa2.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                        }
                                        MouseArea {
                                            id: navKeyMa2; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/nav", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 4d3: Console MEDIA Button Remap (#81)
                    Rectangle {
                        width: parent.width; height: 178
                        color: appRoot.helpTopic === "media_key" ? cRailActiveBg : (mediaKeyHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "media_key"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: mediaKeyHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("media_key") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: mediaKeyTitle
                                text: tr("Console MEDIA Button")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - mediaKeyTitle.width - 14
                                text: hwKeyDesc(mediaKeyMode, true)
                                color: mediaKeyMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                            }
                        }

                        Column {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 8

                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow1()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.mediaKeyMode === modelData.val
                                        color: sel ? cAccent : (mediaKeyMa1.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                        }
                                        MouseArea {
                                            id: mediaKeyMa1; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/media", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow2()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.mediaKeyMode === modelData.val
                                        color: sel ? cAccent : (mediaKeyMa2.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                        }
                                        MouseArea {
                                            id: mediaKeyMa2; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/media", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 4e: Steering-Wheel MODE Button Remap (#81)
                    Rectangle {
                        width: parent.width; height: 178
                        color: appRoot.helpTopic === "mode_key" ? cRailActiveBg : (modeKeyHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "mode_key"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: modeKeyHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("mode_key") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: modeKeyTitle
                                text: tr("Steering-Wheel MODE Button")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - modeKeyTitle.width - 14
                                text: hwKeyDesc(modeKeyMode, true)
                                color: modeKeyMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                            }
                        }

                        Column {
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 8

                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow1()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.modeKeyMode === modelData.val
                                        color: sel ? cAccent : (modeKeyMa1.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: modeKeyMa1; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/modekey", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                            Row {
                                spacing: 8
                                Repeater {
                                    model: hwKeyRow2()
                                    delegate: Rectangle {
                                        width: modelData.w; height: 46; radius: 10
                                        property bool sel: appRoot.modeKeyMode === modelData.val
                                        color: sel ? cAccent : (modeKeyMa2.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(20)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                        }
                                        MouseArea {
                                            id: modeKeyMa2; anchors.fill: parent
                                            onClicked: { playBeep(); runAction(tr("Configuring button..."), "/api/starkey/modekey", "extra=" + modelData.val); }
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 4f: Reverse Steering-Wheel Track Controls (#80)
                    Rectangle {
                        width: parent.width; height: 96
                        color: appRoot.helpTopic === "swrc_swap" ? cRailActiveBg : ((rowSwrcSwapHelpMa.pressed || rowSwrcSwapMa.pressed) ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "swrc_swap"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: swrcSwapSwitch.left; anchors.rightMargin: 24
                            spacing: 0

                            Text {
                                text: tr("Reverse Steering-Wheel Track Controls")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: swrcSwap
                                      ? (hudshimActive
                                         ? tr("Enabled — Up = Next Track, Down = Previous Track")
                                         : tr("Saved — requires addioCable active (reboot once)"))
                                      : (hudshimActive
                                         ? tr("Disabled — factory Up = Previous, Down = Next")
                                         : tr("Disabled — requires addioCable (next reboot)"))
                                color: swrcSwap ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                                width: parent.width
                            }
                        }

                        Rectangle {
                            id: swrcSwapSwitch
                            anchors.right: parent.right; anchors.rightMargin: 36
                            anchors.verticalCenter: parent.verticalCenter
                            width: 104; height: 50; radius: 25
                            color: swrcSwap ? cAccent : cSwitchOff

                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: swrcSwap ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }

                        MouseArea {
                            id: rowSwrcSwapHelpMa
                            anchors.left: parent.left; anchors.right: rowSwrcSwapMa.left
                            anchors.top: parent.top; anchors.bottom: parent.bottom
                            onClicked: appRoot.selectHelp("swrc_swap")
                        }

                        MouseArea {
                            id: rowSwrcSwapMa
                            width: 168
                            anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                            onClicked: {
                                playBeep();
                                runAction(tr("Configuring track controls..."), "/api/swrc_swap", "extra=" + (swrcSwap ? "off" : "on"));
                            }
                        }
                    }

                    // Row 4c: Star (★) buttons go back to Home on the second press
                    Rectangle {
                        width: parent.width; height: 90
                        color: appRoot.helpTopic === "star_toggle" ? cRailActiveBg : ((rowStarTgHelpMa.pressed || rowStarTgMa.pressed) ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "star_toggle"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: starTgSwitch.left; anchors.rightMargin: 24
                            spacing: 0

                            Text {
                                text: tr("Press Star (★) Again for Home")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 30
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: starKeyToggle
                                      ? tr("Enabled — a second press leaves IONIQ Control or CarPlay / AA")
                                      : tr("Disabled — the button only opens its screen")
                                color: starKeyToggle ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                                width: parent.width
                            }
                        }

                        Rectangle {
                            id: starTgSwitch
                            anchors.right: parent.right; anchors.rightMargin: 36
                            anchors.verticalCenter: parent.verticalCenter
                            width: 104; height: 50; radius: 25
                            color: starKeyToggle ? cAccent : cSwitchOff

                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: starKeyToggle ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }

                        MouseArea {
                            id: rowStarTgHelpMa
                            anchors.left: parent.left; anchors.right: rowStarTgMa.left
                            anchors.top: parent.top; anchors.bottom: parent.bottom
                            onClicked: appRoot.selectHelp("star_toggle")
                        }

                        MouseArea {
                            id: rowStarTgMa
                            width: 168
                            anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                            onClicked: {
                                playBeep();
                                runAction(tr("Configuring Star button..."), "/api/starkey/toggle", "extra=" + (starKeyToggle ? "off" : "on"));
                            }
                        }
                    }

                    // Row 5: Top Status Bar Quick-Action Buttons
                    Rectangle {
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "statusbar" ? cRailActiveBg : ((rowSbHelpMa.pressed || rowSbMa.pressed) ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "statusbar"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: sbSwitch.left; anchors.rightMargin: 24
                            spacing: 0

                            Text {
                                text: tr("Status Bar Quick Buttons")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 30
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: statusBarEnabled
                                      ? (statusBarBound
                                         ? tr("Active — CarPlay & Battery icons bound in top status bar")
                                         : tr("Enabled — active on next app launch or reboot"))
                                      : tr("Disabled — stock %1 status bar", brandName)
                                color: statusBarEnabled ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideRight
                                width: parent.width
                            }
                        }

                        Rectangle {
                            id: sbSwitch
                            anchors.right: parent.right; anchors.rightMargin: 36
                            anchors.verticalCenter: parent.verticalCenter
                            width: 104; height: 50; radius: 25
                            color: statusBarEnabled ? cAccent : cSwitchOff

                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: statusBarEnabled ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }

                        MouseArea {
                            id: rowSbHelpMa
                            anchors.left: parent.left; anchors.right: rowSbMa.left
                            anchors.top: parent.top; anchors.bottom: parent.bottom
                            onClicked: appRoot.selectHelp("statusbar")
                        }

                        MouseArea {
                            id: rowSbMa
                            width: 168
                            anchors.right: parent.right; anchors.top: parent.top; anchors.bottom: parent.bottom
                            onClicked: {
                                playBeep();
                                if (statusBarEnabled) {
                                    runAction(
                                        tr("Restoring stock status bar..."),
                                        "/api/statusbar/disable", ""
                                    );
                                } else {
                                    runAction(
                                        tr("Enabling status bar buttons..."),
                                        "/api/statusbar/enable", ""
                                    );
                                }
                            }
                        }
                    }

                    // Row 5b: Split-Screen Live EV Power & Efficiency Dashboard
                    // Row 5: Split-Screen EV Dashboard & host card selector
                    Rectangle {
                        visible: evFeatures
                        width: parent.width; height: evPanelEnabled ? 178 : 112
                        color: appRoot.helpTopic === "evpanel" ? cRailActiveBg : (evPanelHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "evpanel"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: evPanelHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("evpanel") }

                        Item {
                            width: parent.width; height: 112

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.leftMargin: 36
                                anchors.right: epSegRow.left; anchors.rightMargin: 16
                                spacing: 4

                                Text {
                                    text: tr("Split-Screen EV Dashboard")
                                    color: cTextStrong
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: 30
                                    height: 40; verticalAlignment: Text.AlignVCenter
                                }
                                Text {
                                    text: evPanelEnabled
                                          ? (evPanelBound
                                             ? tr("Active on %1 card — swipe Split Screen to view (reboot after switching)", evPanelSlotLabel(evPanelSlot))
                                             : tr("Enabled on %1 card — active on next Split Screen reload or reboot", evPanelSlotLabel(evPanelSlot)))
                                          : tr("Off — stock Split-Screen cards")
                                    color: evPanelEnabled ? cAccent : cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(20)
                                    elide: Text.ElideRight
                                    width: parent.width
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                }
                            }

                            Row {
                                id: epSegRow
                                anchors.right: parent.right; anchors.rightMargin: 32
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 6

                                Repeater {
                                    model: [
                                        { val: "off",         label: tr("Off"),     w: 68 },
                                        { val: "electricity", label: tr("Energy"),  w: 98 },
                                        { val: "compass",     label: tr("Compass"), w: 110 },
                                        { val: "clock",       label: tr("Clock"),   w: 88 },
                                        { val: "ev",          label: "EV",          w: 66 }
                                    ]
                                    delegate: Rectangle {
                                        width: modelData.w; height: 56; radius: 12
                                        property bool sel: (modelData.val === "off") ? (!appRoot.evPanelEnabled) : (appRoot.evPanelEnabled && appRoot.evPanelSlot === modelData.val)
                                        color: sel ? cAccent : (epSlotMa.pressed ? cBtnPressed : cBtnBg)
                                        border.color: sel ? cAccent : cBtnBorder
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: modelData.label
                                            color: parent.sel ? "#FFFFFF" : cText
                                            font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(21)
                                            width: parent.width - 14; height: parent.height
                                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit
                                            minimumPixelSize: 17
                                        }
                                        MouseArea {
                                            id: epSlotMa; anchors.fill: parent
                                            onClicked: {
                                                playBeep();
                                                if (modelData.val === "off") {
                                                    runAction(
                                                        tr("Restoring stock Split-Screen panel..."),
                                                        "/api/evpanel/slot", "extra=off"
                                                    );
                                                } else {
                                                    runAction(
                                                        tr("Switching Split-Screen EV card..."),
                                                        "/api/evpanel/slot", "extra=" + modelData.val
                                                    );
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Compact Upper Display selector pills (Power / Consumption / Next Stop)
                        Row {
                            visible: evPanelEnabled
                            anchors.bottom: parent.bottom; anchors.bottomMargin: 18
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 10

                            Text {
                                id: epHeroLbl
                                text: tr("Upper display")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                                height: 52; verticalAlignment: Text.AlignVCenter
                                width: 170
                                fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                elide: Text.ElideRight
                            }

                            Repeater {
                                model: [
                                    { val: 0, label: tr("Power") },
                                    { val: 1, label: tr("Consumption") },
                                    { val: 2, label: tr("Next Stop") }
                                ]
                                delegate: Rectangle {
                                    property bool sel: appRoot.evPanelHero === modelData.val
                                    width: Math.floor((parent.width - epHeroLbl.width - 10 * 3) / 3)
                                    height: 52; radius: 10
                                    color: sel ? cAccent : (epHeroMa.pressed ? cBtnPressed : cBtnBg)
                                    border.width: sel ? 0 : 1
                                    border.color: cBtnBorder

                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cTextStrong
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(21)
                                        width: parent.width - 14; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit
                                        minimumPixelSize: 16
                                        elide: Text.ElideRight
                                    }
                                    MouseArea {
                                        id: epHeroMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.selectHelp("evpanel");
                                            runAction(
                                                tr("Updating Split-Screen view..."),
                                                "/api/evpanel/hero", "extra=" + modelData.val
                                            );
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Rows 5, 5b and 5c on cars that are not electric: side panel card, service reminder and drive history
                    Rectangle {
                        visible: !evFeatures
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "fuelpanel" ? cRailActiveBg : (fpHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "fuelpanel"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: fpHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("fuelpanel") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: fpSegRow.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Side panel")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 30
                                elide: Text.ElideRight
                                width: parent.width
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: fuelPanelSlot === "off"
                                      ? tr("Off — stock Split-Screen cards")
                                      : (fuelPanelBound
                                         ? tr("Active on %1 card — swipe Split Screen to view (reboot after switching)", evPanelSlotLabel(fuelPanelSlot))
                                         : tr("Enabled on %1 card — active on next Split Screen reload or reboot", evPanelSlotLabel(fuelPanelSlot)))
                                color: fuelPanelSlot !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        Row {
                            id: fpSegRow
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 6

                            Repeater {
                                model: [
                                    { val: "off",     label: tr("Off"),     w: 110 },
                                    { val: "compass", label: tr("Compass"), w: 120 },
                                    { val: "clock",   label: tr("Clock"),   w: 110 }
                                ]
                                delegate: Rectangle {
                                    width: modelData.w; height: 56; radius: 12
                                    property bool sel: appRoot.fuelPanelSlot === modelData.val
                                    color: sel ? cAccent : (fpMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: sel ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cText
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(21)
                                        width: parent.width - 14; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit
                                        minimumPixelSize: 17
                                    }
                                    MouseArea {
                                        id: fpMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            runAction(tr("Switching side panel..."), "/api/fuelpanel/slot", "extra=" + modelData.val);
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    Rectangle {
                        visible: !evFeatures
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "service" ? cRailActiveBg : (svcHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "service"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: svcHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("service") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: svcSegRow.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Service reminder")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 30
                                elide: Text.ElideRight
                                width: parent.width
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: (serviceLeft !== null && serviceLeft < 0)
                                      ? tr("Service overdue by %1 km", -serviceLeft)
                                      : tr("Next service in %1 km", serviceLeft === null ? "--" : serviceLeft)
                                color: serviceKm !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        Row {
                            id: svcSegRow
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 6

                            Repeater {
                                model: [
                                    { val: "off",  label: tr("Off"), w: 110 },
                                    { val: "500",  label: "500 km",  w: 106 },
                                    { val: "1000", label: "1000 km", w: 112 },
                                    { val: "2000", label: "2000 km", w: 112 }
                                ]
                                delegate: Rectangle {
                                    width: modelData.w; height: 56; radius: 12
                                    property bool sel: appRoot.serviceKm === modelData.val
                                    color: sel ? cAccent : (svcMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: sel ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cText
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(21)
                                        width: parent.width - 14; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit
                                        minimumPixelSize: 17
                                    }
                                    MouseArea {
                                        id: svcMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            runAction(tr("Saving service reminder..."), "/api/service/remind", "extra=" + modelData.val);
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    Rectangle {
                        visible: !evFeatures
                        width: parent.width; height: 112
                        color: drMa.pressed ? cRowPressed : "transparent"

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: drShowBtn.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Drive history")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 30
                                elide: Text.ElideRight
                                width: parent.width
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: tr("Distance, time and engine data of past drives")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        Rectangle {
                            id: drShowBtn
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            width: 160; height: 56; radius: 12
                            color: drMa.pressed ? cBtnPressed : cBtnBg
                            border.color: cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("Show")
                                color: cText
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                                width: parent.width - 14; height: parent.height
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        MouseArea { id: drMa; anchors.fill: parent; onClicked: { playBeep(); openDrives(); } }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 5d: drive data (beta), on every kind of car
                    Rectangle {
                        visible: ddKnown
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "drivedata" ? cRailActiveBg : (ddHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "drivedata"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: ddHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("drivedata") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: ddShowBtn.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Drive data (beta)")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 30
                                elide: Text.ElideRight
                                width: parent.width
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: ddOn ? tr("On — acceleration, 0–100 km/h and fuel use") : tr("Off — acceleration, 0–100 km/h and fuel use")
                                color: ddOn ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        Rectangle {
                            id: ddShowBtn
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            width: 160; height: 56; radius: 12
                            color: ddShowMa.pressed ? cBtnPressed : cBtnBg
                            border.color: cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("Show")
                                color: cText
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                                width: parent.width - 14; height: parent.height
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                            MouseArea { id: ddShowMa; anchors.fill: parent; onClicked: { playBeep(); openDriveData(); } }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 6: EU UNECE Speed Limit Info on Ignition (SLI)
                    Rectangle {
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "sli" ? cRailActiveBg : (sliHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "sli"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: sliHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("sli") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: sliSegRow.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Speed Limit Info (SLI) on Ignition")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                                height: 38; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: sliMode === "can4ae"
                                      ? (tr("Auto CAN (00C2 / 0013 / 04AE) + OEM (last: %1)", sliLastEvent))
                                      : (sliMode === "mute2s"
                                         ? (tr("Steering-wheel 2s Mute shortcut (1-shot per ignition · last: %1)", sliLastEvent))
                                         : (sliMode === "oem"
                                            ? (tr("OEM D-Bus vrSetISLA (1-shot per ignition · last: %1)", sliLastEvent))
                                            : tr("Off — stock EU UNECE speed limit warning on startup")))
                                color: sliMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 30; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        Row {
                            id: sliSegRow
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 6

                            Repeater {
                                model: [
                                    { val: "off",    label: tr("Off"),           w: 68 },
                                    { val: "oem",    label: "OEM",           w: 76 },
                                    { val: "mute2s", label: tr("Mute 2s"),   w: 102 },
                                    { val: "can4ae", label: "CAN",           w: 76 }
                                ]
                                delegate: Rectangle {
                                    width: modelData.w; height: 56; radius: 12
                                    property bool sel: appRoot.sliMode === modelData.val
                                    color: sel ? cAccent : (sliMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: sel ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cText
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(21)
                                        width: parent.width - 16; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit
                                        minimumPixelSize: 18
                                    }
                                    MouseArea {
                                        id: sliMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            runRebootAction(
                                                tr("Speed Limit Info (SLI) on Ignition"), tr("Configuring SLI mode..."),
                                                "/api/sli/mode", "extra=" + modelData.val,
                                                "extra=" + sliMode
                                            );
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                width: 76; height: 56; radius: 12
                                color: sliTestMa.pressed ? cBtnPressed : cBtnBg
                                border.color: sliTestMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: tr("Test")
                                    color: sliTestMa.pressed ? cAccent : cText
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(21)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 18
                                }
                                MouseArea {
                                    id: sliTestMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Sending SLI pulse..."),
                                            "/api/sli/trigger", ""
                                        );
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 6b: Force 3-mode ISLA 0x04AE CAN fallback (unknown USM family cars, e.g. Tucson NX4)
                    Rectangle {
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "sli3mode" ? cRailActiveBg : (sli3HelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "sli3mode"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: sli3HelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("sli3mode") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: sli3CtrlRow.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("3-Mode ISLA CAN Fallback (0x04AE)")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                                height: 38; verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                                width: parent.width
                            }
                            Text {
                                text: sliThreeMode
                                      ? tr("Forced 0x04AE frames (confirmed on 2024 Elantra)")
                                      : tr("Off — CAN frames refused on cars not yet confirmed")
                                color: sliThreeMode ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 30; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                            }
                        }

                        Row {
                            id: sli3CtrlRow
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 12

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 104; height: 50; radius: 25
                                color: sliThreeMode ? cAccent : cSwitchOff

                                Rectangle {
                                    width: 40; height: 40; radius: 20
                                    y: 5
                                    x: sliThreeMode ? 59 : 5
                                    color: "#FFFFFF"
                                    Behavior on x { NumberAnimation { duration: 150 } }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        appRoot.selectHelp("sli3mode");
                                        runAction(
                                            tr("Updating 3-mode fallback..."),
                                            "/api/sli/3mode", "extra=" + (sliThreeMode ? "off" : "on")
                                        );
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 6c: Speed camera (POI) alerts during CarPlay / Android Auto
                    Rectangle {
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "camnav" ? cRailActiveBg : (cnHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "camnav"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: cnHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("camnav") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: cnCtrlRow.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Speed Camera Alerts (POI)")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                                height: 38; verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                                width: parent.width
                            }
                            Text {
                                text: camNavEnabled
                                      ? tr("Stock Navigation stays alive during CarPlay / Android Auto")
                                      : tr("Off — camera alerts only while stock Navigation is in front")
                                color: camNavEnabled ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 30; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                            }
                        }

                        Row {
                            id: cnCtrlRow
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 12

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 104; height: 50; radius: 25
                                color: camNavEnabled ? cAccent : cSwitchOff

                                Rectangle {
                                    width: 40; height: 40; radius: 20
                                    y: 5
                                    x: camNavEnabled ? 59 : 5
                                    color: "#FFFFFF"
                                    Behavior on x { NumberAnimation { duration: 150 } }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        appRoot.selectHelp("camnav");
                                        runAction(
                                            tr("Updating camera alerts..."),
                                            "/api/camnav/set", "extra=" + (camNavEnabled ? "off" : "on")
                                        );
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 7: Auto-Disable Forward Attention Warning (FAW) on Ignition (#96)
                    Rectangle {
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "faw" ? cRailActiveBg : (fawHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "faw"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: fawHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("faw") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: fawCtrlRow.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Forward Attention Warning (FAW)")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                                height: 38; verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                                width: parent.width
                            }
                            Text {
                                text: fawEnabled
                                      ? tr("Auto-disabled on ignition (last: %1)", fawLastEvent)
                                      : tr("Off — stock driver attention camera warning on startup")
                                color: fawEnabled ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 30; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                            }
                        }

                        Row {
                            id: fawCtrlRow
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 12

                            Rectangle {
                                width: 88; height: 54; radius: 12
                                color: fawTestMa.pressed ? cBtnPressed : cBtnBg
                                border.color: fawTestMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: tr("Test")
                                    color: fawTestMa.pressed ? cAccent : cText
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(21)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 18
                                }
                                MouseArea {
                                    id: fawTestMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        appRoot.selectHelp("faw");
                                        runAction(
                                            tr("Disabling Forward Attention Warning..."),
                                            "/api/faw/trigger", ""
                                        );
                                    }
                                }
                            }

                            Rectangle {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 104; height: 50; radius: 25
                                color: fawEnabled ? cAccent : cSwitchOff

                                Rectangle {
                                    width: 40; height: 40; radius: 20
                                    y: 5
                                    x: fawEnabled ? 59 : 5
                                    color: "#FFFFFF"
                                    Behavior on x { NumberAnimation { duration: 150 } }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        appRoot.selectHelp("faw");
                                        runAction(
                                            tr("Updating Forward Attention Warning..."),
                                            "/api/faw/set", "extra=" + (fawEnabled ? "off" : "on")
                                        );
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 7b: Lane Safety (LKA) on Ignition (#116)
                    Rectangle {
                        width: parent.width; height: 112
                        color: appRoot.helpTopic === "lka" ? cRailActiveBg : (lkaHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "lka"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: lkaHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("lka") }

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: lkaSegRow.left; anchors.rightMargin: 16
                            spacing: 4

                            Text {
                                text: tr("Lane Safety on Ignition")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                                height: 38; verticalAlignment: Text.AlignVCenter
                                elide: Text.ElideRight
                                width: parent.width
                            }
                            Text {
                                text: lkaMode === "disable"
                                      ? tr("Auto-off on ignition (last: %1)", lkaLastEvent)
                                      : (lkaMode === "warn"
                                         ? tr("Warning Only on ignition (last: %1)", lkaLastEvent)
                                         : tr("Stock lane safety on startup"))
                                color: lkaMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                elide: Text.ElideRight
                                width: parent.width
                                height: 30; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                            }
                        }

                        Row {
                            id: lkaSegRow
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 6

                            Repeater {
                                model: [
                                    { val: "off",     label: tr("Stock"),        w: 84 },
                                    { val: "warn",    label: tr("Warning Only"), w: 138 },
                                    { val: "disable", label: tr("Off"),          w: 72 }
                                ]
                                delegate: Rectangle {
                                    width: modelData.w; height: 56; radius: 12
                                    property bool sel: appRoot.lkaMode === modelData.val
                                    color: sel ? cAccent : (lkaMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: sel ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cText
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(21)
                                        width: parent.width - 14; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit
                                        minimumPixelSize: 17
                                    }
                                    MouseArea {
                                        id: lkaMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.selectHelp("lka");
                                            runRebootAction(
                                                tr("Lane Safety on Ignition"), tr("Configuring Lane Safety..."),
                                                "/api/lka", "extra=" + modelData.val,
                                                "extra=" + lkaMode
                                            );
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                visible: appRoot.lkaMode !== "off"
                                width: 76; height: 56; radius: 12
                                color: lkaTestMa.pressed ? cBtnPressed : cBtnBg
                                border.color: lkaTestMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: tr("Test")
                                    color: lkaTestMa.pressed ? cAccent : cText
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(21)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 18
                                }
                                MouseArea {
                                    id: lkaTestMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        appRoot.selectHelp("lka");
                                        runAction(
                                            tr("Testing Lane Safety..."),
                                            "/api/lka/test", ""
                                        );
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }
                    }

                    // Row 8: HUD Auto-Brightness (#104)
                    Rectangle {
                        width: parent.width
                        height: hudMode === "off" ? 126 : 188
                        color: appRoot.helpTopic === "hud_brightness" ? cRailActiveBg : (hudHelpMa.pressed ? cRowPressed : "transparent")
                        Rectangle { visible: appRoot.helpTopic === "hud_brightness"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                        MouseArea { id: hudHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("hud_brightness") }

                        Row {
                            anchors.top: parent.top; anchors.topMargin: 14
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.right: parent.right; anchors.rightMargin: 32
                            spacing: 14

                            Text {
                                id: hudTitle
                                text: tr("HUD Auto-Brightness")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: 29
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: parent.width - hudTitle.width - 14
                                text: hudMode === "cluster"
                                      ? tr("Follow Cluster (%1) - tracks cluster dimmer (1-20)", (hudOffset > 0 ? "+" : "") + hudOffset)
                                      : hudMode === "daynight"
                                      ? tr("Day / Night - Day %1 / Night %2", hudDay, hudNight)
                                      : tr("Off - manual HUD brightness in vehicle settings")
                                color: hudMode !== "off" ? cAccent : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                                elide: Text.ElideRight
                            }
                        }

                        Row {
                            y: 62
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 12

                            Repeater {
                                model: [
                                    { val: "off",      label: tr("Off"),            w: 136 },
                                    { val: "cluster",  label: tr("Follow Cluster"), w: 230 },
                                    { val: "daynight", label: tr("Day / Night"),    w: 204 }
                                ]
                                delegate: Rectangle {
                                    width: modelData.w; height: 48; radius: 10
                                    property bool sel: appRoot.hudMode === modelData.val
                                    color: sel ? cAccent : (hudModeMa.pressed ? cBtnPressed : cBtnBg)
                                    border.color: sel ? cAccent : cBtnBorder
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        color: parent.sel ? "#FFFFFF" : cText
                                        font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(21)
                                        width: parent.width - 16; height: parent.height
                                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                    }
                                    MouseArea {
                                        id: hudModeMa; anchors.fill: parent
                                        onClicked: {
                                            playBeep();
                                            appRoot.selectHelp("hud_brightness");
                                            runRebootAction(
                                                tr("HUD Auto-Brightness"), tr("Updating HUD auto-brightness..."),
                                                "/api/hud/set", "extra=mode:" + modelData.val,
                                                "extra=mode:" + hudMode
                                            );
                                        }
                                    }
                                }
                            }
                        }

                        // Contextual offset stepper for Follow Cluster mode (-5..+5)
                        Row {
                            visible: hudMode === "cluster"
                            y: 124
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 12

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: tr("Offset")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                            }
                            Rectangle {
                                width: 54; height: 46; radius: 10
                                opacity: hudOffset > -5 ? 1.0 : 0.4
                                color: hudOffMinusMa.pressed ? cBtnPressed : cBtnBg
                                border.color: hudOffMinusMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "-"
                                    color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                }
                                MouseArea {
                                    id: hudOffMinusMa; anchors.fill: parent
                                    onClicked: {
                                        if (hudOffset <= -5) return;
                                        playBeep();
                                        var nv = hudOffset - 1;
                                        runAction(
                                            tr("Updating HUD auto-brightness..."),
                                            "/api/hud/set", "extra=offset:" + nv
                                        );
                                    }
                                }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 64; horizontalAlignment: Text.AlignHCenter
                                text: (hudOffset > 0 ? "+" : "") + hudOffset
                                color: cTextStrong
                                font.family: "HKMC_FONT_B"
                                font.pixelSize: fs(23)
                            }
                            Rectangle {
                                width: 54; height: 46; radius: 10
                                opacity: hudOffset < 5 ? 1.0 : 0.4
                                color: hudOffPlusMa.pressed ? cBtnPressed : cBtnBg
                                border.color: hudOffPlusMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "+"
                                    color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                }
                                MouseArea {
                                    id: hudOffPlusMa; anchors.fill: parent
                                    onClicked: {
                                        if (hudOffset >= 5) return;
                                        playBeep();
                                        var nv = hudOffset + 1;
                                        runAction(
                                            tr("Updating HUD auto-brightness..."),
                                            "/api/hud/set", "extra=offset:" + nv
                                        );
                                    }
                                }
                            }
                        }

                        // Contextual Day / Night level steppers (1..20)
                        Row {
                            visible: hudMode === "daynight"
                            y: 124
                            anchors.left: parent.left; anchors.leftMargin: 36
                            spacing: 12

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: tr("Day")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                            }
                            Rectangle {
                                width: 54; height: 46; radius: 10
                                opacity: hudDay > 1 ? 1.0 : 0.4
                                color: hudDayMinusMa.pressed ? cBtnPressed : cBtnBg
                                border.color: hudDayMinusMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "-"
                                    color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                }
                                MouseArea {
                                    id: hudDayMinusMa; anchors.fill: parent
                                    onClicked: {
                                        if (hudDay <= 1) return;
                                        playBeep();
                                        var nv = hudDay - 1;
                                        runAction(
                                            tr("Updating HUD auto-brightness..."),
                                            "/api/hud/set", "extra=day:" + nv
                                        );
                                    }
                                }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 52; horizontalAlignment: Text.AlignHCenter
                                text: "" + hudDay
                                color: cTextStrong
                                font.family: "HKMC_FONT_B"
                                font.pixelSize: fs(23)
                            }
                            Rectangle {
                                width: 54; height: 46; radius: 10
                                opacity: hudDay < 20 ? 1.0 : 0.4
                                color: hudDayPlusMa.pressed ? cBtnPressed : cBtnBg
                                border.color: hudDayPlusMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "+"
                                    color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                }
                                MouseArea {
                                    id: hudDayPlusMa; anchors.fill: parent
                                    onClicked: {
                                        if (hudDay >= 20) return;
                                        playBeep();
                                        var nv = hudDay + 1;
                                        runAction(
                                            tr("Updating HUD auto-brightness..."),
                                            "/api/hud/set", "extra=day:" + nv
                                        );
                                    }
                                }
                            }

                            Item { width: 22; height: 1 }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: tr("Night")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(21)
                            }
                            Rectangle {
                                width: 54; height: 46; radius: 10
                                opacity: hudNight > 1 ? 1.0 : 0.4
                                color: hudNightMinusMa.pressed ? cBtnPressed : cBtnBg
                                border.color: hudNightMinusMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "-"
                                    color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                }
                                MouseArea {
                                    id: hudNightMinusMa; anchors.fill: parent
                                    onClicked: {
                                        if (hudNight <= 1) return;
                                        playBeep();
                                        var nv = hudNight - 1;
                                        runAction(
                                            tr("Updating HUD auto-brightness..."),
                                            "/api/hud/set", "extra=night:" + nv
                                        );
                                    }
                                }
                            }
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 52; horizontalAlignment: Text.AlignHCenter
                                text: "" + hudNight
                                color: cTextStrong
                                font.family: "HKMC_FONT_B"
                                font.pixelSize: fs(23)
                            }
                            Rectangle {
                                width: 54; height: 46; radius: 10
                                opacity: hudNight < 20 ? 1.0 : 0.4
                                color: hudNightPlusMa.pressed ? cBtnPressed : cBtnBg
                                border.color: hudNightPlusMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "+"
                                    color: cTextStrong; font.family: "HKMC_FONT_B"; font.pixelSize: 26
                                }
                                MouseArea {
                                    id: hudNightPlusMa; anchors.fill: parent
                                    onClicked: {
                                        if (hudNight >= 20) return;
                                        playBeep();
                                        var nv = hudNight + 1;
                                        runAction(
                                            tr("Updating HUD auto-brightness..."),
                                            "/api/hud/set", "extra=night:" + nv
                                        );
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Rectangle {
                x: 950; y: 0; width: 1; height: parent.height
                color: cDivider
            }

            // Right Contextual Info & Quick Actions Panel
            Item {
                x: 951; y: 0; width: 589; height: parent.height

                Column {
                    visible: appRoot.helpTopic === ""
                    anchors.top: parent.top; anchors.topMargin: 18
                    anchors.left: parent.left; anchors.leftMargin: 32
                    anchors.right: parent.right; anchors.rightMargin: 32
                    spacing: 12

                    Text {
                        text: tr("Vehicle Services Status")
                        color: cTextStrong
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: fs(26)
                        height: 38; verticalAlignment: Text.AlignVCenter
                    }

                    Rectangle {
                        width: parent.width; height: 304; radius: 14
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1

                        Column {
                            anchors.fill: parent
                            anchors.leftMargin: 18; anchors.rightMargin: 18
                            anchors.topMargin: 12; anchors.bottomMargin: 12
                            spacing: 3

                            Repeater {
                                model: [
                                    { ev: true, k: tr("Pre-conditioning"), v: precondRunning ? (tr("ACTIVE (%1m)", Math.floor(precondElapsed / 60))) : tr("Off"), hi: precondRunning },
                                    { k: tr("Ignition auto-heat"), v: autoHeatStatusLabel(), hi: ahEnabled },
                                    { k: tr("Remote seat heat"), v: seatLevelLabel(rcSeats), hi: rcSeats !== "off" },
                                    { k: tr("Star (★) button"), v: starModeLabel(starKeyMode) + " / " + starModeLabel(wheelKeyMode), hi: (starKeyMode !== "off" || wheelKeyMode !== "off") },
                                    { k: tr("Speed Limit Info"), v: sliModeLabel(sliMode), hi: sliMode !== "off" },
                                    { k: tr("Attention warning"), v: fawEnabled ? tr("Auto-off") : tr("Off"), hi: fawEnabled },
                                    { k: tr("Lane safety"), v: lkaMode === "disable" ? tr("Off") : (lkaMode === "warn" ? tr("Warning Only") : tr("Stock")), hi: lkaMode !== "off" },
                                    { k: tr("Status bar icons"), v: statusBarBound ? tr("Bound (tmpfs)") : (statusBarEnabled ? tr("Armed") : tr("Off")), hi: statusBarBound },
                                    { ev: true, k: tr("Split-screen EV"), v: evPanelBound ? (tr("Bound (tmpfs)") + " · " + evPanelSlotLabel(evPanelSlot)) : (evPanelEnabled ? (tr("Armed") + " · " + evPanelSlotLabel(evPanelSlot)) : tr("Off")), hi: evPanelBound },
                                    { fuel: true, k: tr("Side panel"), v: fuelPanelSlot === "off" ? tr("Off") : (fuelPanelBound ? tr("Bound (tmpfs)") : tr("Armed")) + " · " + evPanelSlotLabel(fuelPanelSlot), hi: fuelPanelBound },
                                    { fuel: true, k: tr("Service"), v: serviceLeft === null ? "--" : (serviceLeft < 0 ? tr("Overdue") : serviceLeft + " km"), hi: serviceKm !== "off" },
                                    { k: tr("OTA guard"), v: otaEnabled ? (tr("ON (%1)", otaClientState)) : tr("Off"), hi: otaEnabled }
                                ].filter(function(o) { return evFeatures ? !o.fuel : !o.ev; })
                                delegate: Row {
                                    width: parent ? parent.width : 0
                                    Text {
                                        width: parent.width * 0.54
                                        text: modelData.k
                                        color: cTextSub
                                        font.family: "HKMC_FONT_R"; font.pixelSize: fs(20); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17; height: 28; verticalAlignment: Text.AlignVCenter
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        width: parent.width * 0.46
                                        horizontalAlignment: Text.AlignRight
                                        text: modelData.v
                                        color: modelData.hi ? cAccent : cTextStrong
                                        font.family: modelData.hi ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                        font.pixelSize: fs(20)
                                        height: 28; verticalAlignment: Text.AlignVCenter
                                        fontSizeMode: Text.HorizontalFit
                                        minimumPixelSize: 17
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    Text {
                        visible: evFeatures
                        width: parent.width
                        text: tr("Manual pre-conditioning sends CAN 0x4ED/0x0C7 frames (auto-stops after 30 min). Requires Battery conditioning mode ON in EV settings and pack < ~21 C.")
                        color: cText
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: 19  // no fs(): four lines just fit above the buttons
                        lineHeightMode: Text.FixedHeight; lineHeight: 23
                        wrapMode: Text.WordWrap
                    }
                    Text {
                        visible: !evFeatures
                        width: parent.width
                        text: tr("Tip: Tap any setting name on the left for a detailed option guide.")
                        color: cTextSub
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(18)
                        wrapMode: Text.WordWrap
                    }
                }

                Row {
                    visible: appRoot.helpTopic === ""
                    anchors.left: parent.left; anchors.leftMargin: 32
                    anchors.right: parent.right; anchors.rightMargin: 32
                    anchors.bottom: parent.bottom; anchors.bottomMargin: 22
                    spacing: 14

                    Rectangle {
                        width: (parent.width - 14) / 2; height: 64; radius: 14
                        color: cpFrontMa.pressed ? cBtnPressed : cBtnBg
                        border.color: cpFrontMa.pressed ? cAccent : cBtnBorder
                        border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: tr("Open CarPlay")
                            color: cpFrontMa.pressed ? cAccent : cText
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(25)
                            width: parent.width - 16
                            height: parent.height
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 22
                        }
                        MouseArea {
                            id: cpFrontMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                runAction(tr("Switching to CarPlay..."), "/api/carplay/front", "");
                            }
                        }
                    }

                    Rectangle {
                        width: (parent.width - 14) / 2; height: 64; radius: 14
                        color: popTestMa.pressed ? cBtnPressed : cBtnBg
                        border.color: popTestMa.pressed ? cAccent : cBtnBorder
                        border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: tr("Test Pop-up")
                            color: popTestMa.pressed ? cAccent : cText
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(25)
                            width: parent.width - 16
                            height: parent.height
                            horizontalAlignment: Text.AlignHCenter
                            verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 22
                        }
                        MouseArea {
                            id: popTestMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                runAction(tr("Sending pop-up..."), "/api/popup/test", "");
                            }
                        }
                    }
                }

                Loader {
                    anchors.fill: parent
                    active: appRoot.helpTopic !== ""
                    visible: active
                    sourceComponent: helpDetailComp
                }
            }
        }

        // =====================================================================
        // TAB 2b: DRIVE HISTORY (petrol, diesel & hybrid, opened from the Vehicle tab)
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 2 && drivesShown && !ddOpen
            anchors.fill: parent

            ListView {
                id: drivesListView
                x: 0; y: 0; width: 950; height: parent.height
                clip: true
                boundsBehavior: Flickable.StopAtBounds
                model: drivesShown ? driveRows : []

                delegate: Item {
                    width: drivesListView.width; height: 90

                    Text {
                        id: drDate
                        anchors.left: parent.left; anchors.leftMargin: 36
                        y: 10; height: 38; verticalAlignment: Text.AlignVCenter
                        text: modelData.start || tr("Date unknown")
                        color: cTextStrong
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: 28
                    }
                    Text {
                        anchors.right: parent.right; anchors.rightMargin: 32
                        y: 10; height: 38; verticalAlignment: Text.AlignVCenter
                        text: modelData.km.toFixed(1) + " km  ·  " + formatDriveTime(modelData.min)
                        color: cTextStrong
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: 28
                    }
                    Text {
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: parent.right; anchors.rightMargin: 32
                        y: 48; height: 30; verticalAlignment: Text.AlignVCenter
                        text: driveDetails(modelData)
                        color: cTextSub
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(20)
                        fontSizeMode: Text.HorizontalFit
                        minimumPixelSize: 17
                        elide: Text.ElideRight
                    }
                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDivider
                    }
                }

                Text {
                    anchors.centerIn: parent
                    visible: driveRows.length === 0
                    text: drivesState === "loading" ? tr("Loading...") : drivesState === "error" ? tr("Operation failed") : tr("No drives yet.")
                    color: cTextSub
                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(24)
                    width: parent.width - 72; wrapMode: Text.WordWrap
                    horizontalAlignment: Text.AlignHCenter
                }
            }

            Rectangle {
                x: 950; y: 0; width: 1; height: parent.height
                color: cDivider
            }

            Item {
                x: 951; y: 0; width: 589; height: parent.height

                Column {
                    anchors.top: parent.top; anchors.topMargin: 14
                    anchors.left: parent.left; anchors.leftMargin: 32
                    anchors.right: parent.right; anchors.rightMargin: 32
                    spacing: 12

                    Item {
                        width: parent.width; height: 52

                        Text {
                            anchors.left: parent.left
                            anchors.right: drBackBtn.left; anchors.rightMargin: 12
                            height: parent.height; verticalAlignment: Text.AlignVCenter
                            text: tr("Drive history")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"
                            font.pixelSize: fs(26)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 20
                            elide: Text.ElideRight
                        }
                        Rectangle {
                            id: drBackBtn
                            anchors.right: parent.right
                            width: 160; height: 52; radius: 12
                            color: drBackMa.pressed ? cBtnPressed : cBtnBg
                            border.color: drBackMa.pressed ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: "‹  " + tr("Back")
                                color: drBackMa.pressed ? cAccent : cText
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(22)
                                width: parent.width - 16; height: parent.height
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 18
                            }
                            MouseArea { id: drBackMa; anchors.fill: parent; onClicked: { playBeep(); drivesOpen = false; } }
                        }
                    }

                    Rectangle {
                        width: parent.width; height: 122; radius: 14
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1

                        Column {
                            anchors.fill: parent
                            anchors.leftMargin: 18; anchors.rightMargin: 18
                            anchors.topMargin: 12; anchors.bottomMargin: 12
                            spacing: 4

                            Repeater {
                                model: [
                                    { k: tr("Drives"), v: "" + driveRows.length },
                                    { k: tr("Total distance"), v: drivesSum("km").toFixed(1) + " km" },
                                    { k: tr("Total time"), v: formatDriveTime(drivesSum("min")) }
                                ]
                                delegate: Row {
                                    width: parent ? parent.width : 0
                                    Text {
                                        width: parent.width * 0.54
                                        text: modelData.k
                                        color: cTextSub
                                        font.family: "HKMC_FONT_R"; font.pixelSize: fs(21); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17; height: 30; verticalAlignment: Text.AlignVCenter
                                        elide: Text.ElideRight
                                    }
                                    Text {
                                        width: parent.width * 0.46
                                        horizontalAlignment: Text.AlignRight
                                        text: modelData.v
                                        color: cTextStrong
                                        font.family: "HKMC_FONT_B"; font.pixelSize: fs(21); height: 30; verticalAlignment: Text.AlignVCenter
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        width: parent.width; height: 64; radius: 14
                        color: drRecMa.pressed ? cBtnPressed : cCardBg
                        border.color: cDividerStrong
                        border.width: 1

                        Text {
                            anchors.left: parent.left; anchors.leftMargin: 18
                            anchors.right: drRecSwitch.left; anchors.rightMargin: 12
                            height: parent.height; verticalAlignment: Text.AlignVCenter
                            text: tr("Record drives")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(24)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 18
                            elide: Text.ElideRight
                        }
                        Rectangle {
                            id: drRecSwitch
                            anchors.right: parent.right; anchors.rightMargin: 14
                            anchors.verticalCenter: parent.verticalCenter
                            width: 92; height: 44; radius: 22
                            color: drivesRecord ? cAccent : cSwitchOff
                            Rectangle {
                                width: 34; height: 34; radius: 17
                                y: 5
                                x: drivesRecord ? 53 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }
                        MouseArea {
                            id: drRecMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                runAction(tr("Drive history") + "...", "/api/drives/record", "extra=" + (drivesRecord ? "off" : "on"));
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: drivesRecord ? tr("Stores the newest 200 drives of at least 0.5 km.")
                                           : tr("Not recording. Drives already stored stay here.")
                        color: drivesRecord ? cText : cWarn
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(19)
                        wrapMode: Text.WordWrap
                    }
                    Text {
                        width: parent.width
                        text: tr("\"Car average\" is the car's own fuel use figure at the end of the drive, not measured for that drive alone.")
                        color: cTextSub
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(19)
                        wrapMode: Text.WordWrap
                    }
                }

                Row {
                    visible: driveRows.length > 0
                    anchors.left: parent.left; anchors.leftMargin: 32
                    anchors.right: parent.right; anchors.rightMargin: 32
                    anchors.bottom: parent.bottom; anchors.bottomMargin: 22
                    spacing: 14

                    Rectangle {
                        width: (parent.width - 14) / 2; height: 64; radius: 14
                        color: drDelMa.pressed ? cBtnPressed : cBtnBg
                        border.color: cBtnBorder; border.width: 1
                        Text {
                            anchors.centerIn: parent
                            text: tr("Delete all")
                            color: cDanger
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(24)
                            width: parent.width - 16; height: parent.height
                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 18
                        }
                        MouseArea { id: drDelMa; anchors.fill: parent; onClicked: { playBeep(); drivesModalVisible = true; } }
                    }

                    Rectangle {
                        width: (parent.width - 14) / 2; height: 64; radius: 14
                        color: drExpMa.pressed ? cAccentPressed : cAccent
                        Text {
                            anchors.centerIn: parent
                            text: tr("Export to USB")
                            color: "#FFFFFF"
                            font.family: "HKMC_FONT_B"
                            font.pixelSize: fs(24)
                            width: parent.width - 16; height: parent.height
                            horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 18
                        }
                        MouseArea {
                            id: drExpMa; anchors.fill: parent
                            onClicked: { playBeep(); runAction(tr("Exporting to USB..."), "/api/drives/export", ""); }
                        }
                    }
                }
            }
        }

        // =====================================================================
        // TAB 2c: DRIVE DATA (beta, opened from the Vehicle tab)
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 2 && ddOpen
            anchors.fill: parent

            // G meter: the dot goes up when the car speeds up, down when it brakes, and to the side it turns to
            Item {
                id: ddMeter
                x: 36; y: 70; width: 380; height: 380
                property bool live: ddFresh && typeof ddLive.ax === "number" && typeof ddLive.ay === "number"
                property real gx: live ? -ddLive.ay / 9.81 : 0
                property real gy: live ? -ddLive.ax / 9.81 : 0
                property real over: Math.max(1, Math.sqrt(gx * gx + gy * gy))   // the edge is 1 g

                Rectangle { anchors.fill: parent; radius: width / 2; color: cCardBg; border.color: cDividerStrong; border.width: 2 }
                Rectangle { anchors.centerIn: parent; width: parent.width / 2; height: width; radius: width / 2; color: "transparent"; border.color: cDivider; border.width: 2 }
                Rectangle { anchors.centerIn: parent; width: parent.width - 4; height: 1; color: cDivider }
                Rectangle { anchors.centerIn: parent; width: 1; height: parent.height - 4; color: cDivider }
                Text { x: parent.width * 0.75 + 6; y: parent.height / 2; text: "0.5"; color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                Text { x: parent.width - 24; y: parent.height / 2; text: "1"; color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: 18 }
                Rectangle {
                    visible: ddMeter.live
                    width: 40; height: 40; radius: 20
                    color: cAccent
                    x: parent.width / 2 * (1 + ddMeter.gx / ddMeter.over) - 20
                    y: parent.height / 2 * (1 + ddMeter.gy / ddMeter.over) - 20
                    Behavior on x { NumberAnimation { duration: 300 } }
                    Behavior on y { NumberAnimation { duration: 300 } }
                }
            }
            Text {
                x: 36; y: 28; width: 380; height: 36
                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                text: tr("Acceleration"); color: cTextSub
                font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
            }
            Text {
                x: 36; y: 456; width: 380; height: 36
                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                text: tr("Braking"); color: cTextSub
                font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
            }

            Grid {
                x: 446; y: 22; columns: 2; spacing: 12

                Repeater {
                    model: 8
                    Rectangle {
                        property var t: ddTiles[index]
                        width: 232; height: 115; radius: 14
                        color: cCardBg
                        border.color: cDividerStrong; border.width: 1
                        Text {
                            x: 16; y: 8; width: parent.width - 32; height: 28
                            text: parent.t.k; color: cTextSub
                            font.family: "HKMC_FONT_R"; font.pixelSize: fs(20)
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15; elide: Text.ElideRight
                            verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            id: ddVal
                            visible: !parent.t.no
                            x: 16; y: 36; height: 48; verticalAlignment: Text.AlignVCenter
                            text: parent.t.v; color: cTextStrong
                            font.family: "HKMC_FONT_B"; font.pixelSize: 42
                        }
                        Text {
                            visible: ddVal.visible && parent.t.v !== "--"
                            anchors.left: ddVal.right; anchors.leftMargin: 8; anchors.baseline: ddVal.baseline
                            text: parent.t.u; color: cTextSub
                            font.family: "HKMC_FONT_R"; font.pixelSize: 21
                        }
                        Text {
                            visible: !parent.t.no && typeof parent.t.n === "number"
                            x: 16; y: 83; width: parent.width - 32; height: 24
                            text: tr("Hard: %1", parent.t.n); color: cTextSub
                            font.family: "HKMC_FONT_R"; font.pixelSize: 18
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                            verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            visible: !!parent.t.no
                            x: 16; y: 38; width: parent.width - 32; height: 68
                            text: tr("Not available in this car"); color: cTextSub
                            font.family: "HKMC_FONT_R"; font.pixelSize: fs(20)
                            wrapMode: Text.WordWrap; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.Fit; minimumPixelSize: 16
                        }
                    }
                }
            }

            Rectangle {
                x: 950; y: 0; width: 1; height: parent.height
                color: cDivider
            }

            Item {
                x: 951; y: 0; width: 589; height: parent.height

                Column {
                    anchors.top: parent.top; anchors.topMargin: 14
                    anchors.left: parent.left; anchors.leftMargin: 32
                    anchors.right: parent.right; anchors.rightMargin: 32
                    spacing: 12

                    Item {
                        width: parent.width; height: 52

                        Text {
                            anchors.left: parent.left
                            anchors.right: ddBackBtn.left; anchors.rightMargin: 12
                            height: parent.height; verticalAlignment: Text.AlignVCenter
                            text: tr("Drive data (beta)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"
                            font.pixelSize: fs(26)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 20
                            elide: Text.ElideRight
                        }
                        Rectangle {
                            id: ddBackBtn
                            anchors.right: parent.right
                            width: 160; height: 52; radius: 12
                            color: ddBackMa.pressed ? cBtnPressed : cBtnBg
                            border.color: ddBackMa.pressed ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: "‹  " + tr("Back")
                                color: ddBackMa.pressed ? cAccent : cText
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(22)
                                width: parent.width - 16; height: parent.height
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 18
                            }
                            MouseArea { id: ddBackMa; anchors.fill: parent; onClicked: { playBeep(); ddOpen = false; } }
                        }
                    }

                    Rectangle {
                        width: parent.width; height: 64; radius: 14
                        color: ddSwMa.pressed ? cBtnPressed : cCardBg
                        border.color: cDividerStrong
                        border.width: 1

                        Text {
                            anchors.left: parent.left; anchors.leftMargin: 18
                            anchors.right: ddSwitch.left; anchors.rightMargin: 12
                            height: parent.height; verticalAlignment: Text.AlignVCenter
                            text: tr("Read drive data")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(24)
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 18
                            elide: Text.ElideRight
                        }
                        Rectangle {
                            id: ddSwitch
                            anchors.right: parent.right; anchors.rightMargin: 14
                            anchors.verticalCenter: parent.verticalCenter
                            width: 92; height: 44; radius: 22
                            color: ddOn ? cAccent : cSwitchOff
                            Rectangle {
                                width: 34; height: 34; radius: 17
                                y: 5
                                x: ddOn ? 53 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }
                        MouseArea {
                            id: ddSwMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                runAction(tr("Drive data (beta)") + "...", "/api/drive-data/set", "extra=" + (ddOn ? "off" : "on"));
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: !ddOn ? tr("Nothing is read or calculated.") : ddFresh ? tr("The car is sending data.") : tr("Waiting for CAN data")
                        color: ddOn && !ddFresh ? cWarn : cText
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(20)
                        wrapMode: Text.WordWrap
                    }
                    Text {
                        width: parent.width
                        text: tr("Decoded from the car's CAN data and checked on one recording of a drive in an Inster. Not yet confirmed on other cars.")
                        color: cText
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(19)
                        wrapMode: Text.WordWrap
                    }
                    Text {
                        visible: ddFuel
                        width: parent.width
                        text: tr("Fuel is an estimate. The peaks and times are those of this drive.")
                        color: cTextSub
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(19)
                        wrapMode: Text.WordWrap
                    }
                    Rectangle {
                        visible: ddFuel
                        width: parent.width; height: 146; radius: 14
                        color: cCardBg
                        border.color: ddPriceEdited ? cWarn : cDividerStrong
                        border.width: 1

                        Text {
                            x: 18; y: 8; width: parent.width - 36; height: 30
                            text: tr("Fuel price per litre: tap a digit to change it")
                            color: cTextSub
                            font.family: "HKMC_FONT_R"; font.pixelSize: fs(20)
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15; elide: Text.ElideRight
                            verticalAlignment: Text.AlignVCenter
                        }
                        Row {
                            x: 18; y: 48; spacing: 6

                            Repeater {
                                model: 5
                                Item {
                                    width: index === 3 ? 66 : 54; height: 80
                                    Text {
                                        visible: index === 3
                                        x: 0; y: 34; text: "."; color: cTextStrong
                                        font.family: "HKMC_FONT_B"; font.pixelSize: 34
                                    }
                                    Rectangle {
                                        anchors.right: parent.right
                                        width: 54; height: 80; radius: 10
                                        color: ddDigMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: cBtnBorder; border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: "" + ddDigits[index]; color: cTextStrong
                                            font.family: "HKMC_FONT_B"; font.pixelSize: 34
                                        }
                                        MouseArea { id: ddDigMa; anchors.fill: parent; onClicked: { playBeep(); ddTapDigit(index); } }
                                    }
                                }
                            }
                            Rectangle {
                                width: 78; height: 80; radius: 10
                                color: ddCurMa.pressed ? cBtnPressed : cBtnBg
                                border.color: cBtnBorder; border.width: 1
                                Text { anchors.centerIn: parent; text: ddCur; color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: 24 }
                                MouseArea { id: ddCurMa; anchors.fill: parent; onClicked: { playBeep(); ddTapCur(); } }
                            }
                            Rectangle {
                                visible: ddPriceEdited
                                width: 100; height: 80; radius: 10
                                color: ddSaveMa.pressed ? cAccentPressed : cAccent
                                Text {
                                    anchors.centerIn: parent; text: tr("Save"); color: "#FFFFFF"
                                    font.family: "HKMC_FONT_B"; font.pixelSize: fs(22)
                                    width: parent.width - 12; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 15
                                }
                                MouseArea { id: ddSaveMa; anchors.fill: parent; onClicked: { playBeep(); ddSavePrice(); } }
                            }
                        }
                    }
                }
            }
        }

        // =====================================================================
        // TAB 3: WI-FI DETAILS
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 3
            anchors.fill: parent

            Column {
                anchors.fill: parent
                anchors.leftMargin: 36; anchors.rightMargin: 36
                anchors.topMargin: 18
                spacing: 0

                Item {
                    width: parent.width; height: 74

                    Text {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        text: tr("Wi-Fi Network Info (%1)", wifiIface)
                        color: cTextStrong
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: 32
                    }

                    Row {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 12

                        Rectangle {
                            width: 185; height: 58; radius: 12
                            color: dRefMa.pressed ? cBtnPressed : cBtnBg
                            border.color: dRefMa.pressed ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("Refresh")
                                color: dRefMa.pressed ? cAccent : cText
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(25); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 22
                            }
                            MouseArea {
                                id: dRefMa; anchors.fill: parent
                                onClicked: { playBeep(); refreshByDriver(tr("Wi-Fi details refreshed.")); }
                            }
                        }

                        Rectangle {
                            visible: wifiConnected
                            width: 250; height: 58; radius: 12
                            color: dDiscMa.pressed ? cBtnPressed : cBtnBg
                            border.color: dDiscMa.pressed ? cDanger : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: wifiMode === "ap" ? tr("Stop CarPlay AP") : tr("Disconnect Wi-Fi")
                                color: cDanger
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(25); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 22
                            }
                            MouseArea {
                                id: dDiscMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    if (wifiMode === "ap") {
                                        runAction(tr("Stopping CarPlay AP..."), "/api/carplay/live-off", "", null, tr("CarPlay AP stopped."));
                                    } else {
                                        runAction(tr("Disconnecting Wi-Fi..."), "/api/wifi/disconnect", "", null, tr("Wi-Fi disconnected."));
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        height: 1; color: cDividerStrong
                    }
                }

                Grid {
                    width: parent.width
                    columns: 2
                    columnSpacing: 44
                    rowSpacing: 0

                    Repeater {
                        model: [
                            { k: tr("Network (SSID)"), v: wifiConnected ? (wifiSsid || "-") : tr("Not connected"), accent: true },
                            { k: tr("Mode"), v: wifiModeLabel(), accent: false },
                            { k: tr("IPv4 Address"), v: wifiIpv4 || tr("None"), accent: true },
                            { k: "Gateway / Router", v: wifiGateway || "-", accent: false },
                            { k: "IPv6 Link-Local", v: wifiIpv6 || "-", accent: false },
                            { k: tr("Frequency & Channel"), v: wifiFreq > 0 ? (bandLabel(wifiFreq) + " · " + wifiFreq + " MHz (ch " + wifiChannel + ")") : "-", accent: false },
                            { k: tr("Signal"), v: wifiMode === "ap" ? (tr("Local AP · Clients: %1", wifiApClients)) : (wifiSignal !== 0 ? (wifiSignal + " dBm (" + wifiBars + "/4 " + tr("bars") + ")") : "-"), accent: false },
                            { k: tr("Security & WPA State"), v: (wifiSecurity || "-") + " · " + (wifiWpaState || "-"), accent: false },
                            { k: "MAC / BSSID", v: (wifiMac || "-") + (wifiBssid ? (" / " + wifiBssid) : ""), accent: false },
                            { k: tr("Data Traffic (RX / TX)"), v: "RX " + formatBytes(wifiRxBytes) + "  /  TX " + formatBytes(wifiTxBytes), accent: false }
                        ]
                        delegate: Item {
                            width: (contentArea.width - 72 - 44) / 2
                            height: 86

                            Column {
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.left: parent.left; anchors.right: parent.right
                                spacing: 0

                                Text {
                                    text: modelData.k
                                    color: cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(22)
                                    height: 32; verticalAlignment: Text.AlignVCenter
                                }
                                Text {
                                    text: modelData.v
                                    color: modelData.accent && wifiConnected ? cAccent : cTextStrong
                                    font.family: modelData.accent ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(27)
                                    height: 38; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 17
                                    elide: Text.ElideRight
                                    width: parent.width
                                }
                            }

                            Rectangle {
                                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                                height: 1; color: cDivider
                                visible: index < 8
                            }
                        }
                    }
                }
            }
        }

        // =====================================================================
        // TAB 4: WI-FI NETWORKS
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 4
            anchors.fill: parent

            Column {
                anchors.fill: parent
                anchors.leftMargin: 36; anchors.rightMargin: 36
                anchors.topMargin: 16
                spacing: 12

                Item {
                    width: parent.width; height: 70

                    Text {
                        anchors.left: parent.left
                        anchors.verticalCenter: parent.verticalCenter
                        text: showSavedOnly ? tr("Saved Wi-Fi Networks") : tr("Available Wi-Fi Networks")
                        color: cTextStrong
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: 32
                    }

                    Row {
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 12

                        Rectangle {
                            width: 215; height: 58; radius: 12
                            color: svTogMa.pressed ? cBtnPressed : (showSavedOnly ? cRailActiveBg : cBtnBg)
                            border.color: showSavedOnly ? cAccent : cBtnBorder
                            border.width: showSavedOnly ? 2 : 1
                            Text {
                                anchors.centerIn: parent
                                text: showSavedOnly ? tr("Show Scan") : (tr("Saved (%1)", savedModel.count))
                                color: showSavedOnly ? cAccent : cText
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                            }
                            MouseArea {
                                id: svTogMa; anchors.fill: parent
                                onClicked: { playBeep(); showSavedOnly = !showSavedOnly; fetchSavedWifi(); }
                            }
                        }

                        Rectangle {
                            width: 225; height: 58; radius: 12
                            color: manMa.pressed ? cBtnPressed : cBtnBg
                            border.color: manMa.pressed ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("+ Add Manually")
                                color: manMa.pressed ? cAccent : cText
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                            }
                            MouseArea {
                                id: manMa; anchors.fill: parent
                                onClicked: { playBeep(); openManualSsidKeyboard(); }
                            }
                        }

                        Rectangle {
                            width: 215; height: 58; radius: 12
                            color: scanMa.pressed ? cAccentPressed : cAccent
                            Text {
                                anchors.centerIn: parent
                                text: scanInProgress ? tr("Scanning...") : tr("Scan")
                                color: "#FFFFFF"
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(25); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 22
                            }
                            MouseArea {
                                id: scanMa; anchors.fill: parent
                                enabled: !scanInProgress
                                onClicked: { playBeep(); showSavedOnly = false; scanWifi(); }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        height: 1; color: cDividerStrong
                    }
                }

                // Banner when CarPlay AP occupies wlan0
                Rectangle {
                    visible: !showSavedOnly && (scanApBlocked || wifiMode === "ap")
                    width: parent.width; height: 102; radius: 14
                    color: cCardBg
                    border.color: cWarn
                    border.width: 2

                    Column {
                        anchors.left: parent.left; anchors.leftMargin: 24
                        anchors.right: stopApBtn.left; anchors.rightMargin: 20
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 0
                        Text {
                            text: tr("CarPlay AP active on wlan0 (%1)", cpApSsid)
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(26)
                            height: 38; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: tr("Pause CarPlay AP to scan and join a Wi-Fi network (no reboot).")
                            color: cTextSub
                            font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                            height: 34; verticalAlignment: Text.AlignVCenter
                            elide: Text.ElideRight; width: parent.width
                        }
                    }

                    Rectangle {
                        id: stopApBtn
                        anchors.right: parent.right; anchors.rightMargin: 20
                        anchors.verticalCenter: parent.verticalCenter
                        width: 340; height: 64; radius: 12
                        color: stopApScanMa.pressed ? cAccentPressed : cAccent
                        Text {
                            anchors.centerIn: parent
                            text: tr("Pause AP & Scan Wi-Fi")
                            color: "#FFFFFF"
                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                        }
                        MouseArea {
                            id: stopApScanMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                runAction(
                                    tr("Pausing CarPlay AP (live)..."),
                                    "/api/carplay/live-off", "",
                                    function(err, d) {
                                        if (!err && d && d.ok) {
                                            scanApBlocked = false;
                                            scanWifi();
                                        }
                                    },
                                    tr("CarPlay AP paused. Scanning networks...")
                                );
                            }
                        }
                    }
                }

                // Scanned Networks List
                ListView {
                    id: wifiListView
                    visible: !showSavedOnly
                    width: parent.width
                    height: parent.height - 90 - ((scanApBlocked || wifiMode === "ap") ? 114 : 0)
                    clip: true
                    model: scanModel

                    delegate: Rectangle {
                        id: netRow
                        width: wifiListView.width
                        height: 94
                        property bool isCurrent: (wifiMode === "client" && wifiSsid === model.ssid)
                        property bool isSaved: appRoot.isNetworkSaved(model.ssid)
                        property int rowBars: model.signal_bars
                        color: isCurrent ? cRailActiveBg : "transparent"

                        Row {
                            id: sigBarsRow
                            anchors.left: parent.left; anchors.leftMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 5
                            Repeater {
                                model: 4
                                delegate: Rectangle {
                                    width: 9
                                    height: 14 + index * 9
                                    radius: 3
                                    anchors.bottom: parent.bottom
                                    color: netRow.rowBars > index ? cAccent : cSwitchOff
                                }
                            }
                        }

                        Column {
                            anchors.left: sigBarsRow.right; anchors.leftMargin: 24
                            anchors.right: rowBtns.left; anchors.rightMargin: 18
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0
                            Row {
                                width: parent.width
                                clip: true
                                spacing: 12
                                Text {
                                    width: Math.min(implicitWidth, parent.width - (netRow.isCurrent ? 150 : (netRow.isSaved ? 126 : 0)))
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: model.ssid
                                    color: netRow.isCurrent ? cAccent : cTextStrong
                                    font.family: netRow.isCurrent ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: 31
                                    height: 40; verticalAlignment: Text.AlignVCenter
                                }
                                Rectangle {
                                    visible: netRow.isCurrent
                                    width: 132; height: 30; radius: 15
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: "transparent"; border.color: cTeal; border.width: 2
                                    Text { anchors.centerIn: parent; text: tr("Connected"); color: cTeal; font.family: "HKMC_FONT_B"; font.pixelSize: fs(18); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16 }
                                }
                                Rectangle {
                                    visible: !netRow.isCurrent && netRow.isSaved
                                    width: 108; height: 30; radius: 15
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: "transparent"; border.color: cAccent; border.width: 1
                                    Text { anchors.centerIn: parent; text: tr("Saved"); color: cAccent; font.family: "HKMC_FONT_R"; font.pixelSize: fs(18); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16 }
                                }
                            }
                            Text {
                                text: (model.bands ? model.bands : bandLabel(model.freq_mhz)) + " (ch " + model.channel + ")  ·  " + model.security + "  ·  " + model.signal_dbm + " dBm"
                                color: model.security === "WPA3-SAE" ? cWarn : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(22)
                                height: 34; verticalAlignment: Text.AlignVCenter
                            }
                        }

                        Row {
                            id: rowBtns
                            anchors.right: parent.right; anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 12

                            Rectangle {
                                visible: netRow.isSaved && !netRow.isCurrent
                                width: 146; height: 58; radius: 12
                                color: pwdMa.pressed ? cBtnPressed : cBtnBg
                                border.color: pwdMa.pressed ? cAccent : cBtnBorder
                                border.width: 1
                                Text { anchors.centerIn: parent; text: "Password"; color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 19 }
                                MouseArea {
                                    id: pwdMa; anchors.fill: parent
                                    onClicked: { playBeep(); openPasswordKeyboard(model.ssid); }
                                }
                            }

                            Rectangle {
                                width: 196; height: 58; radius: 12
                                color: netRow.isCurrent
                                       ? (connMa.pressed ? cBtnPressed : cBtnBg)
                                       : (connMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: netRow.isCurrent ? cDanger : (model.security === "WPA3-SAE" ? cWarn : cAccent)
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: netRow.isCurrent ? tr("Disconnect") : (model.security === "OPEN" || netRow.isSaved ? tr("Connect") : tr("Connect..."))
                                    color: netRow.isCurrent ? cDanger : (model.security === "WPA3-SAE" ? cWarn : cAccent)
                                    font.family: "HKMC_FONT_B"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                                }
                                MouseArea {
                                    id: connMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        if (netRow.isCurrent) {
                                            runAction(
                                                tr("Disconnecting Wi-Fi..."),
                                                "/api/wifi/disconnect", "", null,
                                                tr("Wi-Fi disconnected.")
                                            );
                                        } else if (model.security === "WPA3-SAE") {
                                            showToast(tr("WPA3-only is unsupported on Gen5W. On iPhone enable 'Maximize Compatibility' in Personal Hotspot."), true);
                                        } else if (netRow.isSaved) {
                                            connectToNetwork(model.ssid, "", true);
                                        } else if (model.security === "OPEN") {
                                            connectToNetwork(model.ssid, "", false);
                                        } else {
                                            openPasswordKeyboard(model.ssid);
                                        }
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            height: 1; color: cDivider
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: scanModel.count === 0 && !scanInProgress && !(scanApBlocked || wifiMode === "ap")
                        text: wifiHasHw
                              ? tr("No networks found. Tap 'Scan' to search nearby Wi-Fi.")
                              : tr("No built-in Wi-Fi hardware detected on this head unit. Connect a supported 5 GHz USB Wi-Fi adapter (with addioCable installed).")
                        color: wifiHasHw ? cTextSub : cWarn
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(26)
                        width: parent.width - 32
                        height: parent.height
                        wrapMode: Text.WordWrap
                        horizontalAlignment: Text.AlignHCenter
                        verticalAlignment: Text.AlignVCenter
                        fontSizeMode: Text.HorizontalFit
                        minimumPixelSize: 21
                    }
                }

                // Saved Networks List
                ListView {
                    id: savedListView
                    visible: showSavedOnly
                    width: parent.width
                    height: parent.height - 90
                    clip: true
                    model: savedModel

                    delegate: Rectangle {
                        id: savedRow
                        width: savedListView.width
                        height: 92
                        property bool isCurrent: (wifiMode === "client" && wifiSsid === model.ssid)
                        color: isCurrent ? cRailActiveBg : "transparent"

                        Column {
                            anchors.left: parent.left; anchors.leftMargin: 12
                            anchors.right: svBtns.left; anchors.rightMargin: 18
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0
                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                                text: model.ssid
                                color: savedRow.isCurrent ? cAccent : cTextStrong
                                font.family: "HKMC_FONT_R"; font.pixelSize: 31
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: tr("Security: %1", model.security) + (model.has_psk ? tr(" · Saved password") : tr(" · Open network"))
                                color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: fs(22)
                                height: 34; verticalAlignment: Text.AlignVCenter
                            }
                        }

                        Row {
                            id: svBtns
                            anchors.right: parent.right; anchors.rightMargin: 8
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 12

                            Rectangle {
                                width: 165; height: 58; radius: 12
                                color: fgtMa.pressed ? cBtnPressed : cBtnBg
                                border.color: cBtnBorder; border.width: 1
                                Text { anchors.centerIn: parent; text: tr("Forget"); color: cDanger; font.family: "HKMC_FONT_R"; font.pixelSize: fs(23); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 20 }
                                MouseArea {
                                    id: fgtMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Forgetting network..."),
                                            "/api/wifi/forget",
                                            "ssid=" + encodeURIComponent(model.ssid),
                                            function() { fetchSavedWifi(); },
                                            tr("Network forgotten.")
                                        );
                                    }
                                }
                            }

                            Rectangle {
                                width: 185; height: 58; radius: 12
                                color: savedRow.isCurrent ? "transparent" : (scMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: savedRow.isCurrent ? cTeal : cAccent; border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: savedRow.isCurrent ? tr("Connected") : tr("Connect")
                                    color: savedRow.isCurrent ? cTeal : cAccent
                                    font.family: "HKMC_FONT_B"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                                }
                                MouseArea {
                                    id: scMa; anchors.fill: parent
                                    enabled: !savedRow.isCurrent
                                    onClicked: { playBeep(); connectToNetwork(model.ssid, "", true); }
                                }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            height: 1; color: cDivider
                        }
                    }

                    Text {
                        anchors.centerIn: parent
                        visible: savedModel.count === 0
                        text: tr("No saved networks yet. Connect to a Wi-Fi network to save it.")
                        color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: fs(26); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 23
                    }
                }
            }
        }

        // =====================================================================
        // TAB 5: TOOLS & LOGS (Log Viewer + USB Export, CAN Logger, Run from USB)
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 5
            anchors.fill: parent

            // Top OOTB Segmented Sub-Tab Bar (y: 0..68)
            Item {
                id: toolsTopBar
                x: 0; y: 0; width: parent.width; height: 68

                Row {
                    anchors.left: parent.left; anchors.leftMargin: 32
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: 12

                    Repeater {
                        model: [
                            { title: tr("Logs & Export") },
                            { title: tr("CAN Logger") },
                            { title: tr("Run from USB") },
                            { title: tr("Boot Logo") },
                            { title: tr("Profile Pictures") }
                        ]
                        delegate: Rectangle {
                            width: 230; height: 50; radius: 12
                            property bool active: appRoot.toolsSubTab === index
                            color: active ? cAccent : (tsMa.pressed ? cBtnPressed : cBtnBg)
                            border.color: active ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: modelData.title
                                color: parent.active ? "#FFFFFF" : cText
                                font.family: parent.active ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                font.pixelSize: fs(23)
                                width: parent.width - 16
                                height: parent.height
                                horizontalAlignment: Text.AlignHCenter
                                verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 16
                            }
                            MouseArea {
                                id: tsMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    appRoot.toolsSubTab = index;
                                    if (index === 0) fetchLogsList(true);
                                    else if (index === 1) { fetchStatus(); refreshCanPreview(); }
                                    else if (index === 2) { fetchUsbFiles(); refreshUsbRunOutput(); }
                                    else if (index === 4) fetchAvatars();
                                    else fetchStatus();
                                }
                            }
                        }
                    }
                }

                // Right live CAN indicator pill when recording
                Rectangle {
                    visible: canLogRunning
                    anchors.right: parent.right; anchors.rightMargin: 32
                    anchors.verticalCenter: parent.verticalCenter
                    width: 250; height: 42; radius: 21
                    color: cCardBg
                    border.color: cDanger; border.width: 1

                    Row {
                        anchors.centerIn: parent
                        spacing: 10
                        Rectangle { width: 12; height: 12; radius: 6; anchors.verticalCenter: parent.verticalCenter; color: cDanger }
                        Text {
                            text: "CAN REC · " + canLogLines
                            color: cDanger
                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(21)
                        }
                    }
                }

                Rectangle {
                    anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                    height: 1; color: cDividerStrong
                }
            }

            // -----------------------------------------------------------------
            // SUBTAB 0: LOG VIEWER & USB EXPORT
            // -----------------------------------------------------------------
            Item {
                visible: toolsSubTab === 0
                x: 0; y: 68; width: parent.width; height: parent.height - 68

                // Left File List (x: 0..490)
                Item {
                    x: 0; y: 0; width: 490; height: parent.height

                    ListView {
                        id: logsListView
                        anchors.fill: parent
                        clip: true
                        model: logsModel

                        delegate: Rectangle {
                            width: logsListView.width; height: 74
                            property bool sel: appRoot.selectedLogKey === model.key
                            color: logItemMa.pressed ? cRowPressed : (sel ? cRailActiveBg : "transparent")

                            Column {
                                anchors.left: parent.left; anchors.leftMargin: 24
                                anchors.right: logSizeTxt.left; anchors.rightMargin: 10
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 0

                                Text {
                                    width: parent.width
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: model.name
                                    color: parent.parent.sel ? cAccent : cTextStrong
                                    font.family: parent.parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(23)
                                    height: 34; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 23
                                }
                                Text {
                                    text: model.group.toUpperCase()
                                    color: cTextSub
                                    font.family: "HKMC_FONT_R"
                                    font.pixelSize: fs(17)
                                    height: 27; verticalAlignment: Text.AlignVCenter
                                }
                            }

                            Text {
                                id: logSizeTxt
                                anchors.right: parent.right; anchors.rightMargin: 18
                                anchors.verticalCenter: parent.verticalCenter
                                text: formatBytes(model.size)
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                            }

                            Rectangle {
                                anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                                height: 1; color: cDivider
                            }

                            MouseArea {
                                id: logItemMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    readLogFile(model.key, model.name);
                                }
                            }
                        }

                        Text {
                            anchors.centerIn: parent
                            visible: logsModel.count === 0
                            text: tr("No logs found.")
                            color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                        }
                    }
                }

                Rectangle { x: 490; y: 0; width: 1; height: parent.height; color: cDividerStrong }

                // Right Log Reader & Actions (x: 491..1540)
                Item {
                    x: 491; y: 0; width: parent.width - 491; height: parent.height

                    // Action Bar
                    Item {
                        id: logActBar
                        x: 0; y: 0; width: parent.width; height: 70

                        Text {
                            anchors.left: parent.left; anchors.leftMargin: 24
                            anchors.right: logBtnsRow.left; anchors.rightMargin: 12
                            anchors.verticalCenter: parent.verticalCenter
                            elide: Text.ElideRight
                            textFormat: Text.PlainText
                            text: selectedLogName.length ? (selectedLogName + (selectedLogTruncated ? tr(" (last 24 KB)") : "")) : tr("Select a log file")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(24); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 24
                        }

                        Row {
                            id: logBtnsRow
                            anchors.right: parent.right; anchors.rightMargin: 24
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 10

                            Rectangle {
                                width: 132; height: 48; radius: 10
                                color: logRefMa.pressed ? cBtnPressed : cBtnBg
                                border.color: cBtnBorder; border.width: 1
                                Text { anchors.centerIn: parent; text: tr("Refresh"); color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: fs(21); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 18 }
                                MouseArea {
                                    id: logRefMa; anchors.fill: parent
                                    onClicked: { playBeep(); fetchLogsList(true); }
                                }
                            }

                            Rectangle {
                                visible: selectedLogKey.length > 0
                                width: 130; height: 48; radius: 10
                                color: logDelMa.pressed ? cBtnPressed : cBtnBg
                                border.color: cBtnBorder; border.width: 1
                                Text { anchors.centerIn: parent; text: tr("Delete"); color: cDanger; font.family: "HKMC_FONT_R"; font.pixelSize: fs(21); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 18 }
                                MouseArea {
                                    id: logDelMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Deleting file..."),
                                            "/api/logs/delete", "extra=" + encodeURIComponent(selectedLogKey),
                                            function() { fetchLogsList(true); }
                                        );
                                    }
                                }
                            }

                            Rectangle {
                                width: 218; height: 48; radius: 10
                                color: logExpMa.pressed ? cAccentPressed : cAccent
                                Text { anchors.centerIn: parent; text: tr("Export All to USB"); color: "#FFFFFF"; font.family: "HKMC_FONT_B"; font.pixelSize: fs(21); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16 }
                                MouseArea {
                                    id: logExpMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Exporting logs to USB..."),
                                            "/api/logs/export", ""
                                        );
                                    }
                                }
                            }
                        }
                    }

                    // Monospace Log Viewer Box
                    Rectangle {
                        x: 24; y: 74; width: parent.width - 48; height: parent.height - 94; radius: 12
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1
                        clip: true

                        Flickable {
                            anchors.fill: parent
                            anchors.margins: 16
                            contentWidth: width
                            contentHeight: logTextBody.height
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds

                            Text {
                                id: logTextBody
                                width: parent.width
                                textFormat: Text.PlainText
                                wrapMode: Text.WrapAnywhere
                                text: logLoading ? tr("Loading...") : selectedLogContent
                                color: cText
                                font.family: monoFont.name.length ? monoFont.name : "monospace"
                                font.pixelSize: fs(18)
                            }
                        }
                    }
                }
            }

            // -----------------------------------------------------------------
            // SUBTAB 1: CAN BUS LOGGER + EVENT MARKERS
            // -----------------------------------------------------------------
            Item {
                visible: toolsSubTab === 1
                x: 0; y: 68; width: parent.width; height: parent.height - 68

                // Left Controls (x: 0..640)
                Column {
                    x: 0; y: 0; width: 640; height: parent.height

                    // Toggle Row
                    Rectangle {
                        width: parent.width; height: 80
                        color: canTogMa.pressed ? cRowPressed : "transparent"

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 32
                            anchors.right: canSwitch.left; anchors.rightMargin: 20
                            spacing: 0

                            Text {
                                text: tr("CAN Bus Logging")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"; font.pixelSize: 30
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: canLogRunning
                                      ? (canLogFile + " · " + tr("%1 lines (%2)", canLogLines, formatBytes(canLogSize)))
                                      : tr("Off — records the DLT trace (max 40 MB)")
                                color: canLogRunning ? cDanger : cTextSub
                                font.family: canLogRunning ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideMiddle; width: parent.width
                            }
                        }

                        Rectangle {
                            id: canSwitch
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            width: 104; height: 50; radius: 25
                            color: canLogRunning ? cDanger : cSwitchOff

                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: canLogRunning ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }

                        MouseArea {
                            id: canTogMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                if (canLogRunning) {
                                    runAction(
                                        tr("Stopping CAN logger..."),
                                        "/api/canlog/stop", "",
                                        function() { refreshCanPreview(); }
                                    );
                                } else {
                                    runAction(
                                        tr("Starting CAN logger..."),
                                        "/api/canlog/start", "",
                                        function() { refreshCanPreview(); }
                                    );
                                }
                            }
                        }
                    }

                    // Radio recording: D-Bus of the car's own radio, with the CAN logger beside it
                    Rectangle {
                        width: parent.width; height: 80
                        color: radTogMa.pressed ? cRowPressed : "transparent"

                        Column {
                            anchors.verticalCenter: parent.verticalCenter
                            anchors.left: parent.left; anchors.leftMargin: 32
                            anchors.right: radSwitch.left; anchors.rightMargin: 20
                            spacing: 0

                            Text {
                                text: tr("Radio Recording")
                                color: cTextStrong
                                font.family: "HKMC_FONT_R"; font.pixelSize: 30
                                height: 40; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: radioLogRunning
                                      ? (radioLogFile + " · " + formatBytes(radioLogSize))
                                      : tr("Off — records the car's radio app and CAN (10 min)")
                                color: radioLogRunning ? cDanger : cTextSub
                                font.family: radioLogRunning ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                font.pixelSize: fs(20)
                                height: 32; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                                elide: Text.ElideMiddle; width: parent.width
                            }
                        }

                        Rectangle {
                            id: radSwitch
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            width: 104; height: 50; radius: 25
                            color: radioLogRunning ? cDanger : cSwitchOff

                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: radioLogRunning ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            height: 1; color: cDivider
                        }

                        MouseArea {
                            id: radTogMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                if (radioLogRunning) {
                                    runAction(
                                        tr("Stopping radio recording..."),
                                        "/api/radiolog/stop", "",
                                        function() { refreshCanPreview(); }
                                    );
                                } else {
                                    runAction(
                                        tr("Starting radio recording..."),
                                        "/api/radiolog/start", "",
                                        function() { refreshCanPreview(); }
                                    );
                                }
                            }
                        }
                    }

                    // Event Markers Section
                    Item {
                        width: parent.width; height: 218

                        Column {
                            anchors.fill: parent
                            anchors.leftMargin: 32; anchors.rightMargin: 32
                            anchors.topMargin: 10
                            spacing: 8

                            Text {
                                text: tr("Drop Event Marker (MARK)")
                                color: cTextStrong
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(24)
                                height: 32; verticalAlignment: Text.AlignVCenter
                            }

                            Grid {
                                columns: 2
                                spacing: 8
                                width: parent.width

                                Repeater {
                                    model: ["Test", "Climate", "Lights", "Gear"]
                                    delegate: Rectangle {
                                        width: (parent.width - 8) / 2; height: 46; radius: 12
                                        color: mkMa.pressed ? cBtnPressed : cBtnBg
                                        border.color: canLogRunning ? cAccent : cBtnBorder
                                        border.width: 1
                                        opacity: canLogRunning ? 1.0 : 0.55

                                        Text {
                                            anchors.centerIn: parent
                                            text: "MARK: " + modelData
                                            color: canLogRunning ? cAccent : cTextSub
                                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 19
                                        }
                                        MouseArea {
                                            id: mkMa; anchors.fill: parent
                                            enabled: canLogRunning
                                            onClicked: {
                                                playBeep();
                                                sendCanMarker(modelData);
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width; height: 46; radius: 12
                                color: mkCustMa.pressed ? cBtnPressed : cBtnBg
                                border.color: canLogRunning ? cAccent : cBtnBorder
                                border.width: 1
                                opacity: canLogRunning ? 1.0 : 0.55
                                Text {
                                    anchors.centerIn: parent
                                    text: tr("+ Custom Marker (Keyboard)")
                                    color: canLogRunning ? cTextStrong : cTextSub
                                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 19
                                }
                                MouseArea {
                                    id: mkCustMa; anchors.fill: parent
                                    enabled: canLogRunning
                                    onClicked: { playBeep(); openCanMarkerKeyboard(); }
                                }
                            }
                        }
                    }

                    // Bottom Export Button
                    Item {
                        width: parent.width; height: 84
                        Rectangle {
                            anchors.left: parent.left; anchors.leftMargin: 32
                            anchors.right: parent.right; anchors.rightMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            height: 58; radius: 14
                            color: canExpMa.pressed ? cAccentPressed : cAccent
                            Text {
                                anchors.centerIn: parent
                                text: tr("Export CAN Captures & Logs to USB")
                                color: "#FFFFFF"
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                            }
                            MouseArea {
                                id: canExpMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    runAction(tr("Exporting to USB..."), "/api/logs/export", "");
                                }
                            }
                        }
                    }
                }

                Rectangle { x: 640; y: 0; width: 1; height: parent.height; color: cDividerStrong }

                // Right Live CAN Preview
                Item {
                    x: 641; y: 0; width: parent.width - 641; height: parent.height

                    Item {
                        x: 0; y: 0; width: parent.width; height: 66
                        Text {
                            anchors.left: parent.left; anchors.leftMargin: 24
                            anchors.verticalCenter: parent.verticalCenter
                            text: tr("Live Preview (can-log.log)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(24)
                        }
                        Rectangle {
                            anchors.right: parent.right; anchors.rightMargin: 24
                            anchors.verticalCenter: parent.verticalCenter
                            width: 150; height: 46; radius: 10
                            color: canRefMa.pressed ? cBtnPressed : cBtnBg
                            border.color: cBtnBorder; border.width: 1
                            Text { anchors.centerIn: parent; text: tr("Refresh"); color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: fs(21); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 18 }
                            MouseArea {
                                id: canRefMa; anchors.fill: parent
                                onClicked: { playBeep(); fetchStatus(); refreshCanPreview(); }
                            }
                        }
                    }

                    Rectangle {
                        x: 24; y: 70; width: parent.width - 48; height: parent.height - 90; radius: 12
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1
                        clip: true

                        Flickable {
                            anchors.fill: parent
                            anchors.margins: 16
                            contentWidth: width
                            contentHeight: canPrevTxt.height
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds

                            Text {
                                id: canPrevTxt
                                width: parent.width
                                textFormat: Text.PlainText
                                wrapMode: Text.WrapAnywhere
                                text: canPreviewText
                                color: cText
                                font.family: monoFont.name.length ? monoFont.name : "monospace"
                                font.pixelSize: fs(18)
                            }
                        }
                    }
                }
            }

            // -----------------------------------------------------------------
            // SUBTAB 2: RUN SCRIPT FROM USB
            // -----------------------------------------------------------------
            Item {
                visible: toolsSubTab === 2
                x: 0; y: 68; width: parent.width; height: parent.height - 68

                // Left USB Script List (x: 0..560)
                Item {
                    x: 0; y: 0; width: 560; height: parent.height

                    Item {
                        id: usbHdr
                        x: 0; y: 0; width: parent.width; height: 68
                        Text {
                            anchors.left: parent.left; anchors.leftMargin: 28
                            anchors.verticalCenter: parent.verticalCenter
                            text: tr("Scripts on USB Stick")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(24)
                        }
                        Rectangle {
                            anchors.right: parent.right; anchors.rightMargin: 20
                            anchors.verticalCenter: parent.verticalCenter
                            width: 150; height: 46; radius: 10
                            color: usbScanMa.pressed ? cBtnPressed : cBtnBg
                            border.color: cBtnBorder; border.width: 1
                            Text { anchors.centerIn: parent; text: tr("Rescan USB"); color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: fs(20); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17 }
                            MouseArea {
                                id: usbScanMa; anchors.fill: parent
                                onClicked: { playBeep(); fetchUsbFiles(true); }
                            }
                        }
                        Rectangle { anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right; height: 1; color: cDivider }
                    }

                    ListView {
                        id: usbListView
                        x: 0; y: 68; width: parent.width; height: parent.height - 68
                        clip: true
                        model: usbFilesModel

                        delegate: Rectangle {
                            width: usbListView.width; height: 82
                            property bool sel: appRoot.selectedUsbPath === model.path
                            color: usbRowMa.pressed ? cRowPressed : (sel ? cRailActiveBg : "transparent")

                            Column {
                                anchors.left: parent.left; anchors.leftMargin: 28
                                anchors.right: usbSzTxt.left; anchors.rightMargin: 12
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 0

                                Text {
                                    width: parent.width
                                    elide: Text.ElideRight
                                    textFormat: Text.PlainText
                                    text: model.name
                                    color: parent.parent.sel ? cAccent : cTextStrong
                                    font.family: parent.parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(25)
                                    height: 36; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 25
                                }
                                Text {
                                    width: parent.width
                                    elide: Text.ElideMiddle
                                    textFormat: Text.PlainText
                                    text: model.mount
                                    color: cTextSub
                                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(18); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                    height: 29; verticalAlignment: Text.AlignVCenter
                                }
                            }

                            Text {
                                id: usbSzTxt
                                anchors.right: parent.right; anchors.rightMargin: 20
                                anchors.verticalCenter: parent.verticalCenter
                                text: formatBytes(model.size)
                                color: cTextSub
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(19)
                            }

                            Rectangle { anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right; height: 1; color: cDivider }

                            MouseArea {
                                id: usbRowMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    selectedUsbPath = model.path;
                                    selectedUsbName = model.name;
                                    selectedUsbMount = model.mount;
                                    selectedUsbSize = model.size;
                                }
                            }
                        }

                        Text {
                            anchors.centerIn: parent
                            width: parent.width - 48
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            visible: usbFilesModel.count === 0
                            text: tr("No .sh scripts found on /media/usb.\nInsert a USB stick and tap 'Rescan USB'.")
                            color: cTextSub; font.family: "HKMC_FONT_R"; font.pixelSize: fs(23)
                        }
                    }
                }

                Rectangle { x: 560; y: 0; width: 1; height: parent.height; color: cDividerStrong }

                // Right Execution & Output Pane (x: 561..1540)
                Item {
                    x: 561; y: 0; width: parent.width - 561; height: parent.height

                    // Selected File Action Card
                    Rectangle {
                        id: usbRunCard
                        x: 24; y: 18; width: parent.width - 48; height: 108; radius: 14
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1

                        Column {
                            anchors.left: parent.left; anchors.leftMargin: 20
                            anchors.right: usbExecBtn.left; anchors.rightMargin: 16
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0

                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                textFormat: Text.PlainText
                                text: selectedUsbName.length ? selectedUsbName : tr("No script selected")
                                color: cTextStrong
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(25); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                height: 37; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                width: parent.width
                                elide: Text.ElideMiddle
                                textFormat: Text.PlainText
                                text: selectedUsbPath.length ? (selectedUsbPath + "  (" + formatBytes(selectedUsbSize) + ")") : tr("Copied to the head unit, then run as root")
                                color: cTextSub
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(19); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                height: 31; verticalAlignment: Text.AlignVCenter
                            }
                        }

                        Rectangle {
                            id: usbExecBtn
                            anchors.right: parent.right; anchors.rightMargin: 18
                            anchors.verticalCenter: parent.verticalCenter
                            width: 240; height: 64; radius: 12
                            color: selectedUsbPath.length ? (usbExecMa.pressed ? cAccentPressed : cAccent) : cSwitchOff
                            Text {
                                anchors.centerIn: parent
                                text: tr("Run as root")
                                color: "#FFFFFF"
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(24); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 21
                            }
                            MouseArea {
                                id: usbExecMa; anchors.fill: parent
                                enabled: selectedUsbPath.length > 0
                                onClicked: {
                                    playBeep();
                                    runAction(
                                        tr("Starting USB script..."),
                                        "/api/usb/run", "extra=" + encodeURIComponent(selectedUsbPath),
                                        function() { usbOutRefreshTimer.restart(); }
                                    );
                                }
                            }
                        }
                    }

                    Timer {
                        id: usbOutRefreshTimer
                        interval: 1500
                        repeat: false
                        onTriggered: refreshUsbRunOutput()
                    }

                    Item {
                        x: 24; y: 134; width: parent.width - 48; height: 46
                        Text {
                            anchors.left: parent.left
                            anchors.verticalCenter: parent.verticalCenter
                            text: tr("Last Execution Output (usb-run.log)")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"; font.pixelSize: fs(22)
                        }
                        Rectangle {
                            anchors.right: parent.right
                            anchors.verticalCenter: parent.verticalCenter
                            width: 150; height: 40; radius: 10
                            color: usbOutRefMa.pressed ? cBtnPressed : cBtnBg
                            border.color: cBtnBorder; border.width: 1
                            Text { anchors.centerIn: parent; text: tr("Refresh"); color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: fs(20); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17 }
                            MouseArea {
                                id: usbOutRefMa; anchors.fill: parent
                                onClicked: { playBeep(); refreshUsbRunOutput(); }
                            }
                        }
                    }

                    Rectangle {
                        x: 24; y: 188; width: parent.width - 48; height: parent.height - 208; radius: 12
                        color: cCardBg
                        border.color: cDividerStrong
                        border.width: 1
                        clip: true

                        Flickable {
                            anchors.fill: parent
                            anchors.margins: 16
                            contentWidth: width
                            contentHeight: usbOutTxt.height
                            clip: true
                            boundsBehavior: Flickable.StopAtBounds

                            Text {
                                id: usbOutTxt
                                width: parent.width
                                textFormat: Text.PlainText
                                wrapMode: Text.WrapAnywhere
                                text: usbRunOutput
                                color: cText
                                font.family: monoFont.name.length ? monoFont.name : "monospace"
                                font.pixelSize: fs(18)
                            }
                        }
                    }
                }
            }

            // -----------------------------------------------------------------
            // SUBTAB 3: CUSTOM BOOT LOGO / ANIMATION (from gen5w-n-studio)
            // -----------------------------------------------------------------
            Item {
                visible: toolsSubTab === 3
                x: 0; y: 68; width: parent.width; height: parent.height - 68

                // Left OOTB Radio Preset List (x: 0..760)
                ListView {
                    id: bootLogoList
                    x: 0; y: 0; width: 760; height: parent.height
                    clip: true
                    model: bootLogoPresets

                    delegate: Rectangle {
                        width: bootLogoList.width; height: 84
                        property bool isUsbRow: modelData.id === "usb"
                        property bool usbAvail: bootLogoUsbMp4.length > 0 || bootLogoCachedBytes > 0
                        property bool sel: appRoot.bootLogoPreset === modelData.id
                        color: blRowMa.pressed ? cRowPressed : (sel ? cRailActiveBg : "transparent")

                        // Native Hyundai OEM Circular Radio Button
                        Rectangle {
                            id: blRadio
                            anchors.left: parent.left; anchors.leftMargin: 32
                            anchors.verticalCenter: parent.verticalCenter
                            width: 36; height: 36; radius: 18
                            color: "transparent"
                            border.color: parent.sel ? cAccent : cBtnBorder
                            border.width: parent.sel ? 3 : 2

                            Rectangle {
                                visible: parent.parent.sel
                                anchors.centerIn: parent
                                width: 18; height: 18; radius: 9
                                color: cAccent
                            }
                        }

                        Column {
                            anchors.left: blRadio.right; anchors.leftMargin: 22
                            anchors.right: parent.right; anchors.rightMargin: 24
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0

                            Text {
                                width: parent.width
                                elide: Text.ElideRight
                                text: tr(modelData.label)
                                color: parent.parent.sel ? cAccent : cTextStrong
                                font.family: parent.parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                font.pixelSize: fs(27)
                                height: 38; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                            Text {
                                width: parent.width
                                elide: Text.ElideMiddle
                                textFormat: Text.PlainText
                                text: parent.parent.isUsbRow
                                      ? (bootLogoUsbMp4.length > 0
                                         ? ("USB: " + bootLogoUsbMp4)
                                         : (bootLogoCachedBytes > 0
                                            ? (tr("Cached: custom_boot.mp4 (%1)", formatBytes(bootLogoCachedBytes)))
                                            : tr("Insert USB stick with .mp4 (< 50 MB)")))
                                      : modelData.sub
                                color: (parent.parent.isUsbRow && parent.parent.usbAvail) ? cTeal : cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(19)
                                height: 30; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 17
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: 32; anchors.rightMargin: 24
                            height: 1; color: cDivider
                        }

                        MouseArea {
                            id: blRowMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                runAction(
                                    tr("Applying boot logo..."),
                                    "/api/bootlogo/set",
                                    "extra=" + encodeURIComponent(modelData.id)
                                );
                            }
                        }
                    }
                }

                Rectangle { x: 760; y: 0; width: 1; height: parent.height; color: cDividerStrong }

                // Right Status Card & Actions (x: 761..1540)
                Item {
                    x: 761; y: 0; width: parent.width - 761; height: parent.height

                    Column {
                        anchors.top: parent.top; anchors.topMargin: 14
                        anchors.left: parent.left; anchors.leftMargin: 32
                        anchors.right: parent.right; anchors.rightMargin: 32
                        spacing: 10

                        Text {
                            text: tr("Boot Logo & Splash Animation")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"
                            font.pixelSize: fs(27)
                            height: 38; verticalAlignment: Text.AlignVCenter
                        }

                        Rectangle {
                            width: parent.width; height: 188; radius: 14
                            color: cCardBg
                            border.color: cDividerStrong
                            border.width: 1

                            Column {
                                anchors.fill: parent
                                anchors.leftMargin: 20; anchors.rightMargin: 20
                                anchors.topMargin: 12; anchors.bottomMargin: 12
                                spacing: 9

                                Repeater {
                                    model: [
                                        { k: tr("Active preset"), v: bootLogoLabel(bootLogoPreset), hi: bootLogoPreset !== "stock" },
                                        { k: tr("Bind-mount overlay"), v: bootLogoMounted ? (bootLogoPreset === "usb" ? tr("Active (ro, tmpfs)") : tr("Active (ro bind)")) : tr("Factory stock"), hi: bootLogoMounted },
                                        { k: tr("Detected USB .mp4"), v: bootLogoUsbMp4.length ? bootLogoUsbMp4.split("/").pop() : tr("None"), hi: bootLogoUsbMp4.length > 0 },
                                        { k: tr("Cached custom .mp4"), v: bootLogoCachedBytes > 0 ? formatBytes(bootLogoCachedBytes) : tr("Empty"), hi: bootLogoCachedBytes > 0 }
                                    ]
                                    delegate: Row {
                                        width: parent ? parent.width : 0
                                        Text {
                                            width: parent.width * 0.48
                                            text: modelData.k
                                            color: cTextSub
                                            font.family: "HKMC_FONT_R"; font.pixelSize: fs(21); fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17; height: 34; verticalAlignment: Text.AlignVCenter
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            width: parent.width * 0.52
                                            horizontalAlignment: Text.AlignRight
                                            textFormat: Text.PlainText
                                            text: modelData.v
                                            color: modelData.hi ? cAccent : cTextStrong
                                            font.family: modelData.hi ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                            font.pixelSize: fs(21)
                                            height: 34; verticalAlignment: Text.AlignVCenter
                                            fontSizeMode: Text.HorizontalFit
                                            minimumPixelSize: 17
                                            elide: Text.ElideMiddle
                                        }
                                    }
                                }
                            }
                        }

                        Text {
                            width: parent.width
                            text: tr("Overrides /app/bin/hyundaiENew.mp4 via read-only bind-mount before ApplicationLauncher (zero writes to '/'). Custom USB .mp4 files are header-validated (< 50 MB) and staged on tmpfs.")
                            color: cText
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(18)
                            lineHeightMode: Text.FixedHeight; lineHeight: 28
                            wrapMode: Text.WordWrap
                        }
                    }

                    Row {
                        anchors.left: parent.left; anchors.leftMargin: 32
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.bottom: parent.bottom; anchors.bottomMargin: 22
                        spacing: 12

                        Rectangle {
                            width: (parent.width - 24) * 0.44; height: 62; radius: 14
                            color: blUsbMa.pressed ? cAccentPressed : cAccent
                            Text {
                                anchors.centerIn: parent
                                text: tr("Import USB .mp4")
                                color: "#FFFFFF"
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 19
                            }
                            MouseArea {
                                id: blUsbMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    runAction(
                                        tr("Importing USB boot video..."),
                                        "/api/bootlogo/set", "extra=usb"
                                    );
                                }
                            }
                        }

                        Rectangle {
                            width: (parent.width - 24) * 0.26; height: 62; radius: 14
                            color: blRefMa.pressed ? cBtnPressed : cBtnBg
                            border.color: cBtnBorder; border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("Scan USB")
                                color: cText
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 19
                            }
                            MouseArea {
                                id: blRefMa; anchors.fill: parent
                                onClicked: { playBeep(); refreshByDriver(tr("USB drive rescanned.")); }
                            }
                        }

                        Rectangle {
                            width: (parent.width - 24) * 0.30; height: 62; radius: 14
                            color: blResMa.pressed ? cBtnPressed : cBtnBg
                            border.color: bootLogoPreset !== "stock" ? cDanger : cBtnBorder; border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("Restore Stock")
                                color: bootLogoPreset !== "stock" ? cDanger : cText
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 19
                            }
                            MouseArea {
                                id: blResMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    runAction(
                                        tr("Restoring factory animation..."),
                                        "/api/bootlogo/restore", ""
                                    );
                                }
                            }
                        }
                    }
                }
            }

            // -----------------------------------------------------------------
            // SUBTAB 4: OWN PROFILE PICTURES (profile1..3.jpg/.png from USB)
            // -----------------------------------------------------------------
            Item {
                visible: toolsSubTab === 4
                x: 0; y: 68; width: parent.width; height: parent.height - 68

                Row {
                    id: avatarRow
                    x: 32; y: 22
                    spacing: 24

                    Repeater {
                        model: avatarSlots
                        delegate: Rectangle {
                            id: avCard
                            property var slot: modelData
                            width: (toolsTopBar.width - 64 - 48) / 3; height: 356; radius: 14
                            color: cCardBg
                            border.color: slot.active ? cAccent : cDividerStrong
                            border.width: 1

                            Text {
                                x: 20; y: 12; width: parent.width - 40; height: 38
                                text: tr("Picture %1", slot.id)
                                color: cTextStrong
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                font.family: "HKMC_FONT_B"; font.pixelSize: fs(25)
                            }

                            Rectangle {
                                anchors.horizontalCenter: parent.horizontalCenter
                                y: 58; width: 160; height: 160; radius: 80
                                color: "transparent"
                                border.color: cDividerStrong; border.width: slot.kept ? 0 : 2
                                Text {
                                    visible: !slot.kept
                                    anchors.centerIn: parent
                                    text: slot.id
                                    color: cTextSub
                                    font.family: "HKMC_FONT_B"; font.pixelSize: 56
                                }
                                Image {
                                    anchors.fill: parent
                                    visible: slot.kept
                                    cache: false
                                    smooth: true
                                    fillMode: Image.PreserveAspectFit
                                    source: slot.kept && avatarRev > 0 ? "file://" + avatarDir + "/" + slot.id + "/03.png" : ""
                                }
                            }

                            Text {
                                x: 20; y: 228; width: parent.width - 40; height: 34
                                textFormat: Text.PlainText
                                text: slot.usb ? "USB: " + slot.usb.split("/").pop()
                                      : (slot.kept ? (slot.active ? tr("Your photo") : tr("Not in use, import it again"))
                                                   : tr("No %1 on USB", "profile" + slot.id + ".jpg"))
                                color: slot.usb ? cTeal : cTextSub
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                font.family: "HKMC_FONT_R"; font.pixelSize: fs(20)
                                fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                elide: Text.ElideMiddle
                            }

                            Row {
                                x: 20; y: 278; width: parent.width - 40
                                spacing: 12
                                Rectangle {
                                    width: (parent.width - 12) / 2; height: 58; radius: 14
                                    opacity: (avatarAvailable && !!slot.usb) ? 1.0 : 0.45
                                    color: avSetMa.pressed ? cAccentPressed : cAccent
                                    border.color: cAccent; border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: tr("Import")
                                        color: "#FFFFFF"
                                        font.family: "HKMC_FONT_B"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                    }
                                    MouseArea {
                                        id: avSetMa; anchors.fill: parent
                                        enabled: (avatarAvailable && !!slot.usb)
                                        onClicked: {
                                            playBeep();
                                            runAction(tr("Importing photo..."), "/api/avatar/set", "extra=" + slot.id, function() { fetchAvatars(); });
                                        }
                                    }
                                }
                                Rectangle {
                                    width: (parent.width - 12) / 2; height: 58; radius: 14
                                    opacity: slot.kept ? 1.0 : 0.45
                                    color: avResMa.pressed ? cBtnPressed : cBtnBg
                                    border.color: cBtnBorder; border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: tr("Restore Stock")
                                        color: cText
                                        font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                                    }
                                    MouseArea {
                                        id: avResMa; anchors.fill: parent
                                        enabled: slot.kept
                                        onClicked: {
                                            playBeep();
                                            runAction(tr("Restoring picture..."), "/api/avatar/restore", "extra=" + slot.id, function() { fetchAvatars(); });
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                Text {
                    x: 32; y: 398; width: parent.width - 64 - 260
                    text: avatarAvailable
                          ? tr("Put profile1.jpg, profile2.jpg or profile3.jpg (or .png) on a USB stick and import it. The middle of the photo takes the place of one of the car's last three built-in profile pictures. Restart the screen, then choose it in the car's profile settings.")
                          : tr("The built-in profile pictures were not found on this firmware, so they cannot be replaced.")
                    color: avatarAvailable ? cText : cDanger
                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(20)
                    lineHeightMode: Text.FixedHeight; lineHeight: 30
                    wrapMode: Text.WordWrap
                }

                Rectangle {
                    anchors.right: parent.right; anchors.rightMargin: 32
                    y: 404; width: 220; height: 58; radius: 14
                    color: avRefMa.pressed ? cBtnPressed : cBtnBg
                    border.color: cBtnBorder; border.width: 1
                    Text {
                        anchors.centerIn: parent
                        text: tr("Scan USB")
                        color: cText
                        font.family: "HKMC_FONT_R"; font.pixelSize: fs(22); width: parent.width - 16; height: parent.height; horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter; fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                    }
                    MouseArea {
                        id: avRefMa; anchors.fill: parent
                        onClicked: { playBeep(); fetchAvatars(tr("USB drive rescanned.")); }
                    }
                }
            }
        }

        // =====================================================================
        // TAB 6: SETTINGS (OOTB Hyundai Language Radio List + App Info)
        // =====================================================================
        Item {
            visible: appRoot.currentTab === 6
            anchors.fill: parent

            // Left Settings Column (x: 0..950)
            Column {
                x: 0; y: 0; width: 950; height: parent.height

                // Section Title
                Rectangle {
                    width: parent.width; height: 72
                    color: appRoot.helpTopic === "lang" ? cRailActiveBg : (langHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "lang"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    Text {
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        text: tr("Language / Lingua")
                        color: cTextSub
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: fs(26)
                    }
                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDividerStrong
                    }
                    MouseArea { id: langHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("lang") }
                }

                // Languages (I18n.languages) in two columns, or three for more than 6; fits 12 entries, scrolls beyond
                GridView {
                    id: langGrid
                    // With Auto (Vehicle) in front. More than 9 entries make a 4th row, so the rows get lower to fit
                    property int columns: (I18n.languages.length + 1) > 6 ? 3 : 2
                    property bool compact: I18n.languages.length + 1 > 9
                    width: parent.width; height: 216
                    cellWidth: Math.floor(width / columns); cellHeight: compact ? 54 : 72
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: contentHeight > height
                    model: [{ code: "auto", name: tr("Auto (Vehicle)"), hint: tr("Auto-detected: %1", langDisplayName(detectedLang || appLang)) }].concat(I18n.languages)
                    delegate: Rectangle {
                        id: langRow
                        width: GridView.view.cellWidth; height: langGrid.cellHeight
                        property bool leftColumn: index % langGrid.columns === 0
                        property bool rightColumn: index % langGrid.columns === langGrid.columns - 1
                        property bool selected: langMode === modelData.code
                        color: langMa.pressed ? cRowPressed : "transparent"

                        // Hyundai OEM Radio Button
                        Rectangle {
                            id: langRadio
                            anchors.left: parent.left; anchors.leftMargin: 36
                            anchors.verticalCenter: parent.verticalCenter
                            width: 36; height: 36; radius: 18
                            color: "transparent"
                            border.color: langRow.selected ? cAccent : cBtnBorder
                            border.width: langRow.selected ? 3 : 2

                            Rectangle {
                                visible: langRow.selected
                                anchors.centerIn: parent
                                width: 16; height: 16; radius: 8
                                color: cAccent
                            }
                        }

                        Column {
                            anchors.left: langRadio.right; anchors.leftMargin: 24
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: 0
                            Text {
                                text: modelData.name
                                color: langRow.selected ? cAccent : cTextStrong
                                font.family: langRow.selected ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                font.pixelSize: fs(27)
                                height: langGrid.compact ? 30 : 36; verticalAlignment: Text.AlignVCenter
                            }
                            Text {
                                text: modelData.hint
                                color: cTextSub
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(18)
                                height: langGrid.compact ? 20 : 28; verticalAlignment: Text.AlignVCenter
                            }
                        }

                        Rectangle {
                            anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                            anchors.leftMargin: langRow.leftColumn ? 32 : 0; anchors.rightMargin: langRow.rightColumn ? 32 : 0
                            height: 1; color: cDivider
                        }

                        MouseArea {
                            id: langMa; anchors.fill: parent
                            onClicked: { playBeep(); setLanguage(modelData.code); }
                        }
                    }
                }

                // Vehicle Type: detected by itself; the buttons override it
                Rectangle {
                    width: parent.width; height: 104
                    color: appRoot.helpTopic === "vehicle_type" ? cRailActiveBg : (vehTypeHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "vehicle_type"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: vehTypeHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("vehicle_type") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: vehicleSegRow.left; anchors.rightMargin: 20
                        spacing: 4

                        Text {
                            text: tr("Vehicle Type")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 30
                            height: 40; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: vehicleTypeLabel(vehicleType)
                            color: cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(21)
                            elide: Text.ElideRight
                            width: parent.width
                            height: 34; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                        }
                    }

                    Row {
                        id: vehicleSegRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 8

                        Repeater {
                            model: [
                                { val: "auto",  label: tr("Auto|ev"),         w: 100 },
                                { val: "ev",    label: tr("Electric"),        w: 146 },
                                { val: "other", label: tr("Petrol / Hybrid"), w: 222 }
                            ]
                            delegate: Rectangle {
                                width: modelData.w; height: 56; radius: 12
                                property bool sel: appRoot.vehicleSetting === modelData.val
                                color: sel ? cAccent : (vehicleMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(22)
                                    width: parent.width - 16; height: parent.height
                                    horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                    fontSizeMode: Text.HorizontalFit
                                    minimumPixelSize: 19
                                }
                                MouseArea {
                                    id: vehicleMa; anchors.fill: parent
                                    onClicked: {
                                        playBeep();
                                        runAction(
                                            tr("Saving vehicle type..."),
                                            "/api/settings/vehicle", "extra=" + modelData.val
                                        );
                                    }
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDividerStrong
                    }
                }

                // App Update (self-OTA over car Wi-Fi)
                Rectangle {
                    width: parent.width; height: 150
                    color: appRoot.helpTopic === "selfota" ? cRailActiveBg : (sfHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "selfota"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: sfHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("selfota") }

                    Column {
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: sfBtnRow.left; anchors.rightMargin: 20
                        spacing: 4

                        Text {
                            text: tr("App update")
                            color: cTextStrong
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: 29
                            height: 38; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: selfotaState === "checking" ? tr("Checking...")
                                  : selfotaState === "downloading" ? tr("Downloading update...")
                                  : selfotaState === "installing" ? tr("Installing update...")
                                  : selfotaState === "installed" ? tr("Update installed — reloaded")
                                  : (selfotaState === "available" || selfotaState === "ready")
                                    ? tr("Update to %1 available", selfotaLatest)
                                  : selfotaState === "up_to_date" ? tr("Up to date (%1)", selfotaLatest || selfotaCurrent)
                                  : selfotaState === "no_internet" ? tr("Needs car Wi-Fi with internet")
                                  : selfotaState === "error" ? tr("Update failed — see logs")
                                  : tr("Installed: %1", selfotaCurrent)
                            color: (selfotaState === "available" || selfotaState === "ready" || selfotaState === "installed") ? cAccent : cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(21)
                            elide: Text.ElideRight
                            width: parent.width
                            height: 34; verticalAlignment: Text.AlignVCenter
                            fontSizeMode: Text.HorizontalFit
                            minimumPixelSize: 17
                        }
                    }

                    Row {
                        id: sfBtnRow
                        anchors.right: parent.right; anchors.rightMargin: 32
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 10

                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 104; height: 50; radius: 25
                            color: selfotaAuto ? cAccent : cSwitchOff
                            Rectangle {
                                width: 40; height: 40; radius: 20
                                y: 5
                                x: selfotaAuto ? 59 : 5
                                color: "#FFFFFF"
                                Behavior on x { NumberAnimation { duration: 150 } }
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    appRoot.selectHelp("selfota");
                                    sfStartWaiting();
                                    runAction(
                                        tr("Updating auto-check..."),
                                        "/api/selfota/auto", "extra=" + (selfotaAuto ? "off" : "on")
                                    );
                                }
                            }
                        }

                        Rectangle {
                            width: 110; height: 56; radius: 12
                            color: sfCheckMa.pressed ? cBtnPressed : cBtnBg
                            border.color: sfCheckMa.pressed ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("Check")
                                color: sfCheckMa.pressed ? cAccent : cText
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(22)
                                width: parent.width - 16; height: parent.height
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 19
                            }
                            MouseArea {
                                id: sfCheckMa; anchors.fill: parent
                                onClicked: {
                                    playBeep();
                                    appRoot.selectHelp("selfota");
                                    sfStartWaiting();
                                    runAction(
                                        tr("Checking for updates..."),
                                        "/api/selfota/check", ""
                                    );
                                }
                            }
                        }

                        Rectangle {
                            width: 120; height: 56; radius: 12
                            opacity: (selfotaState === "available" || selfotaState === "ready") ? 1.0 : 0.4
                            color: sfInstMa.pressed ? cBtnPressed : cBtnBg
                            border.color: sfInstMa.pressed ? cAccent : cBtnBorder
                            border.width: 1
                            Text {
                                anchors.centerIn: parent
                                text: tr("Install")
                                color: sfInstMa.pressed ? cAccent : cText
                                font.family: "HKMC_FONT_R"
                                font.pixelSize: fs(22)
                                width: parent.width - 16; height: parent.height
                                horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                                fontSizeMode: Text.HorizontalFit
                                minimumPixelSize: 19
                            }
                            MouseArea {
                                id: sfInstMa; anchors.fill: parent
                                enabled: (selfotaState === "available" || selfotaState === "ready")
                                onClicked: {
                                    playBeep();
                                    appRoot.selectHelp("selfota");
                                    sfStartWaiting();
                                    runAction(
                                        tr("Installing update - the screen reloads..."),
                                        "/api/selfota/install", ""
                                    );
                                }
                            }
                        }
                    }

                    Rectangle {
                        anchors.bottom: parent.bottom; anchors.left: parent.left; anchors.right: parent.right
                        anchors.leftMargin: 32; anchors.rightMargin: 32
                        height: 1; color: cDividerStrong
                    }
                }

                // App & System Info Row
                Rectangle {
                    width: parent.width; height: 134
                    color: appRoot.helpTopic === "sys_info" ? cRailActiveBg : (sysInfoHelpMa.pressed ? cRowPressed : "transparent")
                    Rectangle { visible: appRoot.helpTopic === "sys_info"; x: 0; y: 10; width: 4; height: parent.height - 20; radius: 2; color: cAccent }
                    MouseArea { id: sysInfoHelpMa; anchors.fill: parent; onClicked: appRoot.selectHelp("sys_info") }

                    Column {
                        anchors.left: parent.left; anchors.leftMargin: 36
                        anchors.right: parent.right; anchors.rightMargin: 36
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 3

                        Text {
                            text: tr("System Information")
                            color: cTextStrong
                            font.family: "HKMC_FONT_B"
                            font.pixelSize: 28
                            height: 32; verticalAlignment: Text.AlignVCenter
                        }
                        Text {
                            text: brandAppName + " " + (sysAppVersion ? sysAppVersion : "v2.8") + "  ·  " + (sysFwVersion ? sysFwVersion : "Gen5W_L") + "  ·  Host: " + sysHostname
                            color: cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(23)
                            height: 32; verticalAlignment: Text.AlignVCenter
                            width: parent.width; elide: Text.ElideRight
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 17
                        }
                        Text {
                            text: tr("Active theme: %1", isKiaBlue ? tr("Kia Blue (Eco)") : isKia ? tr("Kia Dark (neon)") : (isDay ? tr("Day (automatic)") : tr("Night (automatic)"))) + "  ·  Backend: " + (backendOnline ? "127.0.0.1:8787 OK" : "Offline")
                            color: cTextSub
                            font.family: "HKMC_FONT_R"
                            font.pixelSize: fs(22)
                            height: 32; verticalAlignment: Text.AlignVCenter
                        }
                    }
                }
            }

            // Vertical divider
            Rectangle {
                x: 950; y: 0; width: 1; height: parent.height
                color: cDivider
            }

            // Right Contextual Description Pane
            Item {
                x: 951; y: 0; width: 589; height: parent.height

                Flickable {
                    id: appPrefsFlick
                    visible: appRoot.helpTopic === ""
                    anchors.fill: parent
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    contentWidth: width
                    contentHeight: appPrefsCol.height + 44
                    interactive: contentHeight > height

                    Column {
                        id: appPrefsCol
                        x: 36; y: 22
                        width: appPrefsFlick.width - 72
                        spacing: 16

                    Text {
                        text: tr("App Preferences")
                        color: cTextStrong
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: 30
                        height: 40; verticalAlignment: Text.AlignVCenter
                    }

                    Text {
                        width: parent.width
                        text: tr("Select the display language for %1.\n\nYour preference is saved in /rw_data/ioniqapp/settings.conf, applies immediately to all screens and the touch keyboard, and persists across reboots.", brandAppName)
                        color: cText
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(23)
                        lineHeightMode: Text.FixedHeight; lineHeight: 37
                        wrapMode: Text.WordWrap
                    }

                    Rectangle {
                        width: parent.width
                        height: 1
                        color: cDividerStrong
                    }

                    Text {
                        text: tr("Vehicle Brand & Theme")
                        color: cTextStrong
                        font.family: "HKMC_FONT_B"
                        font.pixelSize: fs(26)
                    }

                    Text {
                        width: parent.width
                        text: brandMode === "auto"
                              ? tr("Auto-detected: %1", (detectedBrand.length ? detectedBrand : initialBrand) === "kia_blue" ? "Kia Blue (Eco)" : (detectedBrand.length ? detectedBrand : initialBrand) === "kia" ? "Kia Neon (Dark)" : "Hyundai (Day / Night)")
                              : (brandMode === "kia_blue"
                                 ? tr("Manual override: Kia Blue (Eco)")
                                 : (brandMode === "kia"
                                    ? tr("Manual override: Kia (Neon Dark)")
                                    : tr("Manual override: Hyundai (Day / Night)")))
                        color: cAccent
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(20)
                        wrapMode: Text.WordWrap
                    }

                    Grid {
                        width: parent.width
                        columns: 2
                        rowSpacing: 10
                        columnSpacing: 10

                        Repeater {
                            model: [
                                { val: "auto",     label: tr("Auto|brand") },
                                { val: "hyundai",  label: "Hyundai" },
                                { val: "kia_blue", label: tr("Kia Blue") },
                                { val: "kia",      label: tr("Kia Neon") }
                            ]
                            delegate: Rectangle {
                                width: Math.floor((parent.width - 10) / 2)
                                height: 54
                                radius: 12
                                property bool sel: appRoot.brandMode === modelData.val
                                color: sel ? cAccent : (brandMa.pressed ? cBtnPressed : cBtnBg)
                                border.color: sel ? cAccent : cBtnBorder
                                border.width: 1

                                Text {
                                    anchors.centerIn: parent
                                    width: parent.width - 12
                                    horizontalAlignment: Text.AlignHCenter
                                    text: modelData.label
                                    color: parent.sel ? "#FFFFFF" : cText
                                    font.family: parent.sel ? "HKMC_FONT_B" : "HKMC_FONT_R"
                                    font.pixelSize: fs(22)
                                    fontSizeMode: Text.HorizontalFit; minimumPixelSize: 16
                                    elide: Text.ElideRight
                                }

                                MouseArea {
                                    id: brandMa
                                    anchors.fill: parent
                                    onClicked: { playBeep(); setBrandMode(modelData.val); }
                                }
                            }
                        }
                    }

                    Text {
                        width: parent.width
                        text: tr("Tip: Tap any setting name on the left for a detailed option guide.")
                        color: cTextSub
                        font.family: "HKMC_FONT_R"
                        font.pixelSize: fs(19)
                        wrapMode: Text.WordWrap
                    }
                    }
                }

                // Subtle scroll indicator when App Preferences overflows vertically
                Rectangle {
                    visible: appRoot.helpTopic === "" && appPrefsFlick.contentHeight > appPrefsFlick.height
                    anchors.right: parent.right; anchors.rightMargin: 8
                    width: 6; radius: 3
                    color: cDividerStrong
                    opacity: appPrefsFlick.moving ? 0.9 : 0.45
                    height: Math.max(40, (appPrefsFlick.height / Math.max(1, appPrefsFlick.contentHeight)) * (appPrefsFlick.height - 24))
                    y: 12 + Math.max(0, Math.min(1, appPrefsFlick.contentY / Math.max(1, appPrefsFlick.contentHeight - appPrefsFlick.height))) * (appPrefsFlick.height - 24 - height)
                }

                Loader {
                    anchors.fill: parent
                    active: appRoot.helpTopic !== ""
                    visible: active
                    sourceComponent: helpDetailComp
                }
            }
        }
    }

    // =========================================================================
    // FULL-WIDTH OOTB TOUCH KEYBOARD OVERLAY
    // =========================================================================
    Rectangle {
        visible: kbVisible
        anchors.fill: parent
        color: th.scrimKb
        z: 200

        MouseArea {
            anchors.fill: parent
            onClicked: {}
        }

        TouchKeyboard {
            id: touchKb
            isDay: appRoot.isDay
            isKia: appRoot.isKia
            brand: appRoot.activeBrand
            lang: appRoot.appLang
            smallScreen: appRoot.smallScreen
            x: 36; y: 104
            width: 1848
            height: 598
            onKeyBeep: appRoot.playBeep()
            onCancelled: {
                kbVisible = false;
            }
            onAccepted: {
                if (kbFlow === "connect_psk") {
                    kbVisible = false;
                    connectToNetwork(pendingSsid, value, false);
                } else if (kbFlow === "manual_ssid") {
                    pendingSsid = value;
                    kbFlow = "manual_psk";
                    touchKb.title = tr("Wi-Fi Password (optional)");
                    touchKb.subtitle = tr("Step 2/2: network '%1' (leave empty for open)", pendingSsid);
                    touchKb.passwordMode = true;
                    touchKb.showPassword = false;
                    touchKb.allowEmpty = true;
                    touchKb.minLength = 8;
                    touchKb.maxLength = 63;
                    touchKb.allowHex64 = true;
                    touchKb.confirmLabel = tr("Connect");
                    touchKb.text = "";
                    touchKb.shifted = false;
                    touchKb.capsLock = false;
                    touchKb.symbolMode = false;
                } else if (kbFlow === "manual_psk") {
                    kbVisible = false;
                    connectToNetwork(pendingSsid, value, false);
                } else if (kbFlow === "can_marker") {
                    kbVisible = false;
                    sendCanMarker(value);
                }
            }
        }
    }

    // =========================================================================
    // OEM-STYLED CARPLAY ULTRA PRE-FLIGHT CHECK & PAIRING CONFIRMATION POPUP
    // =========================================================================
    Rectangle {
        visible: ultraModalVisible
        anchors.fill: parent
        color: th.scrimModal
        z: 255

        MouseArea { anchors.fill: parent; onClicked: {} }

        Rectangle {
            width: 960; height: ultraModalCol.height + 64; radius: 18
            anchors.centerIn: parent
            anchors.verticalCenterOffset: 24
            color: cBg
            border.color: cDividerStrong
            border.width: 2

            Column {
                id: ultraModalCol
                anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
                anchors.margins: 32
                spacing: 14

                Text {
                    text: tr("Enable CarPlay Ultra?")
                    color: cTextStrong
                    font.family: "HKMC_FONT_B"; font.pixelSize: 32
                    height: 42; verticalAlignment: Text.AlignVCenter
                }

                Rectangle {
                    width: parent.width
                    height: ultraSplitBannerTxt.paintedHeight + 24
                    radius: 12
                    color: cpSplitScreen
                           ? (isDay ? "#FFF4E5" : "#33240B")
                           : (isDay ? "#E6F7F4" : "#102E2A")
                    border.color: cpSplitScreen ? cWarn : cTeal
                    border.width: 1

                    Text {
                        id: ultraSplitBannerTxt
                        anchors.left: parent.left; anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.margins: 16
                        text: cpSplitScreen
                              ? tr("Split Screen is ON: CarPlay will adapt to the 1280×720 Apps layout. For full 1920×720 CarPlay Ultra, uncheck Use Split Screen in Setup → Device Connections → Phone Projection → Apple CarPlay.")
                              : tr("Full-screen CarPlay (1920×720) detected — ready for full widescreen CarPlay Ultra.")
                        color: cpSplitScreen ? cWarn : cTeal
                        font.family: "HKMC_FONT_B"; font.pixelSize: fs(21)
                        lineHeightMode: Text.FixedHeight; lineHeight: 30
                        wrapMode: Text.WordWrap
                    }
                }

                Text {
                    width: parent.width
                    text: tr("First-time setup requires a one-time clean Bluetooth re-pairing (iOS 18.4+ with cellular data on):")
                    color: cTextStrong
                    font.family: "HKMC_FONT_B"; font.pixelSize: fs(22)
                    wrapMode: Text.WordWrap
                }

                Text {
                    width: parent.width
                    text: "• " + tr("On iPhone: Settings → General → CarPlay → select your car → Forget This Car.") + "\n" +
                          "• " + tr("Delete the Bluetooth pairing on both the car and iPhone, then pair again once.") + "\n" +
                          "• " + tr("You can switch back to Classic or Apps anytime in %1.", brandAppName)
                    color: cText
                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(21)
                    lineHeightMode: Text.FixedHeight; lineHeight: 32
                    wrapMode: Text.WordWrap
                }

                Row {
                    width: parent.width
                    spacing: 18

                    Rectangle {
                        width: (parent.width - 18) / 2; height: 68; radius: 14
                        color: ulNoMa.pressed ? cBtnPressed : cBtnBg
                        border.color: cBtnBorder; border.width: 1
                        Text { anchors.centerIn: parent; text: tr("Cancel"); color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: 26 }
                        MouseArea {
                            id: ulNoMa; anchors.fill: parent
                            onClicked: { playBeep(); ultraModalVisible = false; }
                        }
                    }

                    Rectangle {
                        width: (parent.width - 18) / 2; height: 68; radius: 14
                        color: ulYesMa.pressed ? cBtnPressed : cAccent
                        Text { anchors.centerIn: parent; text: tr("Enable Ultra"); color: "#FFFFFF"; font.family: "HKMC_FONT_B"; font.pixelSize: 26 }
                        MouseArea {
                            id: ulYesMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                ultraModalVisible = false;
                                runAction(
                                    tr("Updating CarPlay Climate style..."),
                                    "/api/carplay/ultra-style", "extra=ultra"
                                );
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // OEM-STYLED REBOOT CONFIRMATION POPUP
    // =========================================================================
    Rectangle {
        visible: rebootModalVisible
        anchors.fill: parent
        color: th.scrimModal
        z: 250

        MouseArea { anchors.fill: parent; onClicked: {} }

        Rectangle {
            width: 820; height: rebootCol.height + 68; radius: 18
            anchors.centerIn: parent
            anchors.verticalCenterOffset: 35
            color: cBg
            border.color: cDividerStrong
            border.width: 2

            Column {
                id: rebootCol
                anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
                anchors.margins: 34
                spacing: 18

                Text {
                    text: rebootNeeded ? tr("Restart needed") : tr("Reboot head unit?")
                    color: cTextStrong
                    font.family: "HKMC_FONT_B"; font.pixelSize: 34
                    height: 46; verticalAlignment: Text.AlignVCenter
                }
                Text {
                    visible: text !== ""
                    width: parent.width
                    text: rebootUndo.map(function(u) { return u.name; }).join(", ")
                    color: cAccent
                    font.family: "HKMC_FONT_B"; font.pixelSize: fs(25)
                    wrapMode: Text.WordWrap
                }
                Text {
                    width: parent.width
                    text: rebootNeeded
                          ? tr("The change is saved and starts working after a restart. The screen goes dark meanwhile, so restart only while parked.")
                          : tr("The head unit will perform a clean reboot. Normally not required to switch between Wireless CarPlay, Wi-Fi and SSH.")
                    color: cText
                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(25)
                    lineHeightMode: Text.FixedHeight; lineHeight: 38
                    wrapMode: Text.WordWrap
                }

                Row {
                    id: rbRow
                    width: parent.width
                    spacing: 18
                    property bool canUndo: rebootUndo.length > 0 && rebootUndo[rebootUndo.length - 1].body !== ""
                    property real cell: canUndo ? (width - 36) / 3 : (width - 18) / 2

                    Rectangle {
                        visible: rbRow.canUndo
                        width: rbRow.cell; height: 74; radius: 14
                        color: rbUndoMa.pressed ? cBtnPressed : cBtnBg
                        border.color: cBtnBorder; border.width: 1
                        Text {
                            anchors.centerIn: parent; text: tr("Undo change"); color: cText
                            font.family: "HKMC_FONT_R"; font.pixelSize: 28
                            width: parent.width - 16; horizontalAlignment: Text.AlignHCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 20
                        }
                        MouseArea {
                            id: rbUndoMa; anchors.fill: parent
                            onClicked: { playBeep(); appRoot.undoRebootChange(); }
                        }
                    }

                    Rectangle {
                        width: rbRow.cell; height: 74; radius: 14
                        color: rbNoMa.pressed ? cBtnPressed : cBtnBg
                        border.color: cBtnBorder; border.width: 1
                        Text { anchors.centerIn: parent; text: rebootNeeded ? tr("Later") : tr("Cancel"); color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: 28 }
                        MouseArea {
                            id: rbNoMa; anchors.fill: parent
                            onClicked: { playBeep(); rebootModalVisible = false; }
                        }
                    }

                    Rectangle {
                        width: rbRow.cell; height: 74; radius: 14
                        color: rbYesMa.pressed ? "#A62E2E" : cDanger
                        Text {
                            anchors.centerIn: parent; text: tr("Reboot now"); color: "#FFFFFF"
                            font.family: "HKMC_FONT_B"; font.pixelSize: 28
                            width: parent.width - 16; horizontalAlignment: Text.AlignHCenter
                            fontSizeMode: Text.HorizontalFit; minimumPixelSize: 20
                        }
                        MouseArea {
                            id: rbYesMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                rebootModalVisible = false;
                                runAction(tr("Rebooting..."), "/api/system/reboot", "");
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // DELETE ALL DRIVES CONFIRMATION POPUP
    // =========================================================================
    Rectangle {
        visible: drivesModalVisible
        anchors.fill: parent
        color: th.scrimModal
        z: 250

        MouseArea { anchors.fill: parent; onClicked: {} }

        Rectangle {
            width: 820; height: drivesCol.height + 68; radius: 18
            anchors.centerIn: parent
            anchors.verticalCenterOffset: 35
            color: cBg
            border.color: cDividerStrong
            border.width: 2

            Column {
                id: drivesCol
                anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
                anchors.margins: 34
                spacing: 18

                Text {
                    text: tr("Delete all drives?")
                    color: cTextStrong
                    font.family: "HKMC_FONT_B"; font.pixelSize: 34
                    height: 46; verticalAlignment: Text.AlignVCenter
                }
                Text {
                    width: parent.width
                    text: tr("All stored drives will be removed from the head unit. To keep them, export them to USB first.")
                    color: cText
                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(25)
                    lineHeightMode: Text.FixedHeight; lineHeight: 38
                    wrapMode: Text.WordWrap
                }

                Row {
                    width: parent.width
                    spacing: 18

                    Rectangle {
                        width: (parent.width - 18) / 2; height: 74; radius: 14
                        color: drNoMa.pressed ? cBtnPressed : cBtnBg
                        border.color: cBtnBorder; border.width: 1
                        Text { anchors.centerIn: parent; text: tr("Cancel"); color: cText; font.family: "HKMC_FONT_R"; font.pixelSize: 28 }
                        MouseArea {
                            id: drNoMa; anchors.fill: parent
                            onClicked: { playBeep(); drivesModalVisible = false; }
                        }
                    }

                    Rectangle {
                        width: (parent.width - 18) / 2; height: 74; radius: 14
                        color: drYesMa.pressed ? "#A62E2E" : cDanger
                        Text { anchors.centerIn: parent; text: tr("Delete all"); color: "#FFFFFF"; font.family: "HKMC_FONT_B"; font.pixelSize: 28 }
                        MouseArea {
                            id: drYesMa; anchors.fill: parent
                            onClicked: {
                                playBeep();
                                drivesModalVisible = false;
                                runAction(tr("Deleting drives..."), "/api/drives/clear", "", fetchDrives);
                            }
                        }
                    }
                }
            }
        }
    }

    // =========================================================================
    // OEM BUSY POPUP
    // =========================================================================
    Rectangle {
        visible: busy
        anchors.fill: parent
        color: th.scrimBusy
        z: 300

        MouseArea { anchors.fill: parent; onClicked: {} }

        Rectangle {
            width: 640; height: 154; radius: 18
            anchors.centerIn: parent
            anchors.verticalCenterOffset: 35
            color: cBg
            border.color: cDividerStrong
            border.width: 2

            Column {
                anchors.centerIn: parent
                spacing: 10
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: busyLabel || tr("Please wait...")
                    color: cTextStrong
                    font.family: "HKMC_FONT_B"; font.pixelSize: 30
                }
                Text {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: tr("Running on head unit...")
                    color: cAccent
                    font.family: "HKMC_FONT_R"; font.pixelSize: fs(23)
                }
            }
        }
    }
}
