// IoniqSplitPanel.qml - Live EV Power & Efficiency Split-Screen Dashboard for Gen5W_L.
// Bound non-destructively over the chosen Split-Screen widget QML (Energy, Compass, Clock, or EV).
// Top: live kW power + 5-min bar graph, or efficiency + 30-km per-km bar graph (tap graph to switch;
// tap efficiency unit or period pill to cycle). Bottom: 6 customizable telemetry tiles (tap any tile
// to cycle through 15 live EV metrics).
// Uses local file:///tmp/ioniq_panel/line + Canvas.save() triggers (NEVER HTTP XMLHttpRequest, which
// would load conflicting libssl inside AppNavi when Navigation hosts the split screen).
import QtQuick 2.0
import "../../../../rw_data/ioniqapp/ui/I18n.js" as I18n

Item {
    id: root
    property bool omPanel: true
    property bool omShown: false
    property bool omDay: true
    property bool shown: omShown
    property bool fullSize: (typeof AWModel !== "undefined" && parent && parent.height >= 600) ? (parent.height >= 700)
                          : (typeof ElectricityUseWidgetModelAW !== "undefined") ? !!ElectricityUseWidgetModelAW.fullSize
                          : (typeof CompassWidgetModelAW !== "undefined") ? !!CompassWidgetModelAW.fullSize
                          : (typeof ClockWidgetModelAW !== "undefined") ? !!ClockWidgetModelAW.fullSize
                          : (typeof PHEVWidgetModelAW !== "undefined") ? !!PHEVWidgetModelAW.fullSize
                          : true
    width: 640
    height: (typeof AWModel !== "undefined" && parent && parent.height >= 600) ? parent.height : (fullSize ? 720 : 630)
    property string fontR: (typeof AWModel !== "undefined") ? "AW_FONT_R_NORMAL" : "HKMC_FONT_R"
    property string appLang: "en"
    property bool day: (typeof AWModel !== "undefined" && AWModel.dayNightSuffix !== undefined)
                       ? (AWModel.dayNightSuffix === "#GUI_DAY")
                       : (typeof ElectricityUseWidgetModelAW !== "undefined")
                         ? ElectricityUseWidgetModelAW.isDayLightTheme
                         : omDay
    property color ink: day ? "#26363c" : "#e6edf2"
    property color soft: day ? "#62797f" : "#b6c1c8"
    property color mark: day ? "#7f9198" : "#8fa1ad"
    property color into: day ? "#0b7f92" : "#4fd3e0"
    property color plate: day ? "#12000000" : "#14ffffff"
    property color line: day ? "#30000000" : "#30ffffff"

    function tr(text) {
        return I18n.translate(root.appLang, text, Array.prototype.slice.call(arguments, 1))
    }

    property var b: ({})                    // latest telemetry key=value snapshot
    property var ph: []                     // kW, 60 x 5 s
    property var kh: []                     // Wh of each of the last 30 km
    property int khn: 0                     // count of known per-km bars
    property var now: null                  // kW out of battery (negative = charging/regen)
    property var clim: null
    property var elec: null
    property bool chg: b.chg === 1 && (b.eage === undefined || b.eage < 180)
    property bool down: false               // ioniq-evpanel box service not answering
    property bool noTrace: false            // waiting for first DLT CAN trace frames
    property double held: 0                 // recent tap timestamp so an older line does not revert it
    property int eu: 0
    property int ep: 0
    property int hd: 0
    property int epn: root.per(root.ep) !== null ? root.ep : root.per(0) !== null ? 0 : root.per(2) !== null ? 2 : root.ep
    property var tl: [0, 1, 3, 4, 2, 7]
    property int hit: -1
    property var units: ["kWh/100 km", "km/kWh", "Wh/km", "mi/kWh"]

    function num(v, d) {
        return (v === null || v === undefined || isNaN(v))
               ? "--"
               : (Math.abs(v) < 0.5 * Math.pow(10, -d) ? 0 : v).toFixed(d)
    }

    // Wh/km -> chosen efficiency unit
    function eff(w) {
        if (w === null || w === undefined || isNaN(w)) return "--"
        if (root.eu === 0) return root.num(w / 10, 1)
        if (root.eu === 2) return root.num(w, 0)
        return w < 10 ? "--" : root.num((root.eu === 1 ? 1000 : 621.4) / w, 1)
    }

    property bool driving: b.dk >= 0.5
    function per(p) {
        if (p === 1) return root.driving ? b.dw / b.dk : b.ldr ? 10000 / b.ldr : null
        if (p === 2) return b.avg ? 10000 / b.avg : null
        return b.km >= 2 && b.use > 0 ? b.use / b.km : null
    }

    function perName(p) {
        if (p === 1) return root.driving ? tr("This drive") : tr("Last drive")
        if (p === 2) return tr("Since charge")
        return b.km >= 2 ? tr("Last %1 km", root.num(b.km, 0)) : tr("Latest")
    }

    function deg(v) { return [v === undefined || isNaN(v) ? "--" : "" + v, "°C"] }
    // Coldest / warmest part of the battery, only the coldest without the bridge
    function packTemp(o) { return o.tmax > o.temp ? [o.temp + " / " + o.tmax, "°C"] : root.deg(o.temp) }

    property int tiles: 15
    function tile(i) {
        var o = root.b
        var ts = (o.tsoc !== undefined && !isNaN(o.tsoc)) ? o.tsoc : 100
        switch (i) {
        case 0:  return [tr("Charge"), root.num(o.soc, 1), "%"]
        case 1:  return [tr("Range"), (o.range === undefined || isNaN(o.range)) ? "--" : "" + o.range, "km"]
        case 2:  return [root.perName(root.epn), root.eff(root.per(root.epn)), root.units[root.eu]]
        case 3:  return [tr("Battery temp")].concat(root.packTemp(o))
        case 4:  return [tr("Outside")].concat(root.deg(o.ot))
        case 5:  return [tr("Climate"), root.num(root.clim, 1), "kW"]
        case 6:  return [tr("Energy left"), o.e === undefined ? "--" : root.num(o.e / 1000, 1), "kWh"]
        case 7:  return [tr("Climate off gain"), (o.more === undefined || isNaN(o.more)) ? "--" : "+" + o.more, "km"]
        case 8:  return [tr("Trip distance"), o.dk === undefined ? "--" : root.num(o.dk, 1), "km"]
        case 9:  return [tr("Trip energy"), o.dw === undefined ? "--" : root.num(o.dw / 1000, 1), "kWh"]
        case 10: return [tr("Regen braking"), o.reg === undefined ? "--" : root.num(o.reg / 1000, 1), "kWh"]
        case 11: return [tr("Electronics"), root.num(root.elec, 1), "kW"]
        case 12: return [root.chg ? tr("Time left") : tr("Fast charge → %1%", ts), root.num(root.chg ? o.left : o.fc, 0), "min"]
        case 13: return [tr("Range at %1%", ts), (o.tgt === undefined || isNaN(o.tgt)) ? "--" : "" + o.tgt, "km"]
        default: return o.v12 > 0 ? [tr("12V battery"), root.num(o.v12, 1), "V"]
                                  : [tr("12V battery"), (o.b12 === undefined || isNaN(o.b12)) ? "--" : "" + o.b12, "%"]
        }
    }

    function readLangOnce() {
        var xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            var m = /LANG=([a-z]+)/.exec("" + xhr.responseText)
            if (m && I18n.isSupported(m[1])) root.appLang = m[1]
        }
        try { xhr.open("GET", "file:///rw_data/ioniqapp/settings.conf", true); xhr.send(null) } catch (e) {}
    }

    Component.onCompleted: {
        root.readLangOnce()
        root.read(false)
    }
    onShownChanged: {
        if (typeof ElectricityUseWidgetModelAW !== "undefined")
            ElectricityUseWidgetModelAW.requestSetPowerConsumptionTimer(root.shown)
        if (root.shown) { root.poll(); root.tick() }
    }
    Component.onDestruction: {
        if (typeof ElectricityUseWidgetModelAW !== "undefined")
            ElectricityUseWidgetModelAW.requestSetPowerConsumptionTimer(false)
    }
    Timer { interval: 1000; repeat: true; running: root.shown; onTriggered: root.tick() }
    Timer { interval: 5000; repeat: true; running: root.shown; onTriggered: root.poll() }
    Timer { id: hitOff; interval: 180; onTriggered: root.hit = -1 }

    function list(s) {
        var w = s.split(","), r = []
        for (var i = 0; i < w.length; i++) r.push(w[i] === "-" ? null : parseFloat(w[i]))
        return r
    }

    Canvas { id: note; width: 2; height: 2; contextType: "2d"; onAvailableChanged: if (root.shown) root.poll() }
    function poll() { note.save("/tmp/ioniq_panel/see.png"); answer.restart() }
    Timer { id: answer; interval: 1700; onTriggered: root.read(true) }
    property int seen: -1
    property int miss: 0
    function read(fromPoll) {
        var xhr = new XMLHttpRequest()
        xhr.onreadystatechange = function() {
            if (xhr.readyState !== XMLHttpRequest.DONE) return
            var txt = ("" + xhr.responseText).replace(/\s+$/, "")
            if (!txt) { if (fromPoll) { root.miss = root.miss + 1; root.down = (root.miss >= 2) } return }
            var o = {}, c = {}, w = txt.split(" ")
            for (var i = 0; i < w.length; i++) {
                var p = w[i].split("=")
                if (p.length === 2 && p[1] !== "") { o[p[0]] = parseFloat(p[1]); c[p[0]] = p[1] }
            }
            if (c.lang && I18n.isSupported(c.lang)) root.appLang = c.lang
            if (o.n === undefined) { if (fromPoll) { root.miss = root.miss + 1; root.down = (root.miss >= 2) } return }
            if (o.n === root.seen) {
                if (fromPoll) { root.miss = root.miss + 1; root.down = (root.miss >= 2) }
                return
            }
            root.miss = 0; root.down = false
            root.noTrace = (c.err === "no-trace")
            root.seen = o.n; root.b = o
            root.ph = c.ph ? root.list(c.ph) : []; root.kh = c.kh ? root.list(c.kh) : []
            root.khn = root.kh.filter(function(x) { return x !== null }).length
            root.tick()
            if (Date.now() - root.held < 4000) return
            if (!isNaN(o.eu)) root.eu = o.eu % 4
            if (!isNaN(o.ep)) root.ep = o.ep % 3
            if (!isNaN(o.hd)) root.hd = o.hd % 2
            var l = c.tl ? c.tl.split(".") : []
            if (l.length === 6) {
                for (i = 0; i < 6; i++) l[i] = (parseInt(l[i], 10) || 0) % root.tiles
                root.tl = l
            }
        }
        try { xhr.open("GET", "file:///tmp/ioniq_panel/line", true); xhr.send(null) } catch (e) { root.down = true }
    }

    function keep(k, v) { root.held = Date.now(); note.save("/tmp/ioniq_panel/" + k + "_" + v + ".png") }
    function kw(v, w) { return typeof v === "number" && !isNaN(v) && v >= 0 ? v / 1000 : (w === undefined || isNaN(w)) ? null : w / 1000 }
    function tick() {
        var m = (typeof ElectricityUseWidgetModelAW !== "undefined") ? ElectricityUseWidgetModelAW : null
        var o = (root.b.eage === undefined || root.b.eage < 120) ? root.b : ({})
        var d = (m && typeof m.drivingPwrInstant === "number" && m.drivingPwrInstant > -512) ? m.drivingPwrInstant : o.kw
        var h = (!m || (m.heatPwrInstant < 0 && m.batteryPwrInstant < 0))
                ? ((o.htw || 0) + (o.bcw || 0)) / 1000
                : (Math.max(0, m.heatPwrInstant || 0) + Math.max(0, m.batteryPwrInstant || 0)) / 1000
        // Battery heater from the bridge: the car's own value stays behind while parked
        if (root.b.heat > 0) h = root.b.heat / 1000
        else if (root.b.heat === 0) h = Math.max(0, (m ? m.batteryPwrInstant : o.bcw) || 0) / 1000
        root.clim = root.kw(m ? m.consumptionPwr : -1, o.clw)
        root.elec = root.kw(m ? m.electricPwrInstant : -1, o.elw)
        root.now = root.chg
                   ? (root.b.pkw === undefined ? null : -root.b.pkw)
                   : (d === undefined || isNaN(d) ? null : d + (root.clim || 0) + (root.elec || 0) + h)
    }

    // Forwarded tap from QHMI_RingList / QHMI_RingList4G
    function omTap(x, y) {
        y -= area.y
        if (y >= 336) {
            var i = Math.floor((y - 336) / 94) * 2 + (x >= 312 ? 1 : 0)
            if (i < 0 || i > 5 || x > 595) return
            var l = root.tl.slice(0), n = l[i]
            do n = (n + 1) % root.tiles; while (l.indexOf(n) >= 0)
            l[i] = n; root.tl = l; root.hit = i; hitOff.restart(); root.keep("tl", l.join("."))
        } else if (root.hd === 1 && y < 160 && x < 330) {
            root.eu = (root.eu + 1) % 4; root.keep("eu", root.eu)
        } else if (root.hd === 1 && y < 160) {
            var e = (root.epn + 1) % 3
            while (root.per(e) === null && e !== root.epn) e = (e + 1) % 3
            root.ep = e; root.keep("ep", e)
        } else {
            root.hd = 1 - root.hd; root.keep("hd", root.hd)
        }
    }

    Item {
        id: area
        width: 640; height: 630; y: root.fullSize ? 45 : 0

        Text {
            x: 40; y: 30; font.family: root.fontR; font.pixelSize: 26; color: root.soft
            text: root.hd === 1 ? tr("Consumption") : root.chg ? tr("Charging") : tr("Power now")
        }
        Text {
            id: big; x: 40; y: 58; font.family: root.fontR; font.pixelSize: 82
            color: root.hd === 0 && root.now < 0 ? root.into : root.ink
            text: root.hd === 1 ? root.eff(root.per(root.epn)) : root.num(root.now === null ? null : Math.abs(root.now), 1)
        }
        Rectangle {
            visible: root.hd === 1
            x: unit.x - 12; y: unit.y - 6; width: unit.width + 24; height: unit.height + 12
            radius: 10; color: root.plate
        }
        Text {
            id: unit
            anchors.left: big.right; anchors.leftMargin: root.hd === 1 ? 24 : 12
            anchors.baseline: big.baseline
            font.family: root.fontR; font.pixelSize: 28; color: root.soft
            text: root.hd === 1 ? root.units[root.eu] : "kW"
        }
        Rectangle {
            visible: root.hd === 1
            x: side.x - 12; y: side.y - 6; width: side.width + 24; height: side.height + 12
            radius: 10; color: root.plate
        }
        Text {
            id: side
            anchors.right: parent.right; anchors.rightMargin: root.hd === 1 ? 72 : 60
            y: 34; font.family: root.fontR; font.pixelSize: 24; color: root.soft
            text: root.hd === 1 ? root.perName(root.epn)
                : root.chg && root.b.left ? tr("%1 min left", root.num(root.b.left, 0))
                : root.now === null ? ""
                : root.now <= -0.05 ? tr("into battery")
                : root.now >= 0.05 ? tr("from battery") : ""
        }

        // Single Canvas bar chart: upward = drawn/used, downward (cyan) = regenerated/charging
        Canvas {
            id: graph
            x: 40; y: 168; width: 540; height: 126
            property var v: root.hd === 1 ? root.kh : root.ph
            property bool day: root.day
            property real mean: -1
            onVChanged: {
                var s = 0, c = 0
                for (var i = 0; v && i < v.length; i++) if (v[i] !== null) { s += v[i]; c++ }
                mean = root.hd === 1 && c > 1 ? s / c : -1
                requestPaint()
            }
            onDayChanged: requestPaint()
            onPaint: {
                var g = getContext("2d"), n = root.hd === 1 ? 30 : 60, u = 0, d = 0, i, w = width / n
                if (!g) return
                g.clearRect(0, 0, width, height)
                for (i = 0; v && i < v.length; i++) { u = Math.max(u, v[i] || 0); d = Math.max(d, -(v[i] || 0)) }
                if (root.hd === 1) { u = Math.min(500, Math.max(150, u)); d = Math.min(150, d) }
                else if (u + d < 5) { if (d > u) d = 5 - u; else u = 5 - d }
                var k = (height - 2) / (u + d), y0 = Math.round(u * k)
                for (i = 0; v && i < v.length; i++) {
                    if (!v[i]) continue
                    var h = Math.max(2, Math.min(Math.abs(v[i]), v[i] > 0 ? u : d) * k)
                    g.fillStyle = v[i] > 0 ? root.mark : root.into
                    g.fillRect(Math.round((i + n - v.length) * w), v[i] > 0 ? y0 - h : y0 + 1, Math.round(w) - 2, h)
                }
                g.fillStyle = root.line; g.fillRect(0, y0, width, 1)
                if (mean > 0) {
                    g.fillStyle = root.ink; g.globalAlpha = 0.55
                    g.fillRect(0, Math.round(y0 - mean * k), width, 2)
                    g.globalAlpha = 1
                }
            }
        }

        Text {
            x: 40; y: 300; font.family: root.fontR; font.pixelSize: 20; color: root.soft
            text: root.down ? tr("Telemetry service offline")
                : root.noTrace ? tr("Waiting for CAN data")
                : root.b.scan === 1 ? tr("Reading vehicle log...")
                : root.hd === 1 ? (root.khn > 1 ? tr("Last %1 km (per km)", root.khn)
                                   : root.khn === 1 ? tr("Last 1 km")
                                   : tr("Shown per km once driving"))
                : tr("Last 5 minutes")
        }
        Text {
            anchors.right: graph.right; y: 300; font.family: root.fontR; font.pixelSize: 20; color: root.soft
            text: {
                if (root.hd === 1) return graph.mean > 0 ? tr("avg %1", root.eff(graph.mean)) : ""
                var u = 0, d = 0
                for (var i = 0; i < root.ph.length; i++) {
                    u = Math.max(u, root.ph[i] || 0)
                    d = Math.max(d, -(root.ph[i] || 0))
                }
                return (u >= 0.5 ? tr("peak %1 kW", Math.round(u)) : "")
                     + (u >= 0.5 && d >= 0.5 ? ", " : "")
                     + (d >= 0.5 ? tr("in %1 kW", Math.round(d)) : "")
            }
        }

        Repeater {
            model: 6
            Rectangle {
                property var t: root.tile(root.tl[index])
                x: index % 2 ? 315 : 40; y: 338 + Math.floor(index / 2) * 94
                width: 265; height: 86; radius: 12
                color: root.hit === index ? root.line : root.plate
                Text {
                    x: 16; y: 8; width: 240
                    wrapMode: Text.NoWrap; elide: Text.ElideRight
                    font.family: root.fontR; font.pixelSize: 22; color: root.soft; text: parent.t[0]
                }
                Text {
                    id: val; x: 16; y: 34
                    font.family: root.fontR; font.pixelSize: 38; color: root.ink; text: parent.t[1]
                }
                Text {
                    anchors.left: val.right; anchors.leftMargin: 8; anchors.baseline: val.baseline
                    font.family: root.fontR; font.pixelSize: 22; color: root.soft; text: parent.t[2]
                }
            }
        }
    }
}
