#!/bin/sh
# ioniq-evpanel.sh - Live EV telemetry feeder for the Split-Screen EV Dashboard (IoniqSplitPanel.qml).
#
# Architecture:
#   - Serves /tmp/ioniq_panel/line via local file dropbox (NEVER HTTP inside AssistantWindow, because
#     an HTTP request inside AppNavi's Split Screen triggers an OpenSSL/libssl crash in AppNavi).
#   - Sleeps at 0% CPU on FIFO /tmp/ioniq_panel/.wait (`read -t 1`) whenever the Split-Screen widget
#     is off-screen (`see.png` only written while visible).
#   - Decodes 11-bit CAN frames (IONIQ 5, EV6, Niro, Kona), 29-bit CAN-FD sub-frames (IONIQ 6),
#     and 2D cluster frames (Hyundai Inster) from /log_data/dltlog/dlt_offlinetrace.*.dlt without
#     needing dlt-convert, plus live SoC fallback from /run/iap2bt/ev-soc when present.
#   - Persists tile/unit/period choices (`eu`, `ep`, `hd`, `tl`) in /rw_data/ioniqapp/panel.conf.
#
# Usage: ioniq-evpanel.sh {start|stop|restart|state|get [slow]|set <key:value>|box|keeper|once}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
if ! mkdir -p "$BASE" 2>/dev/null || [ ! -w "$BASE" ]; then
    BASE=/tmp/ioniqapp-data
    mkdir -p "$BASE" 2>/dev/null || true
fi
RUNDIR=/run/ioniqapp
mkdir -p "$RUNDIR" 2>/dev/null || RUNDIR=/tmp

DLT=${IONIQAPP_DLTDIR:-/log_data/dltlog}
BR=${IONIQAPP_BRIDGE_RUN:-/run/iap2bt}
T=${IONIQ_EVSTATS_TMP:-/tmp/ioniq_evstats}
B=${IONIQ_PANELBOX:-/tmp/ioniq_panel}
PIDF="$T/pid"
PGIDF="$RUNDIR/evpanel.pgid"
WANT="$T/want"
FAST="$T/fast"
ST="$T/state"
OUT="$T/line"
CONF="$BASE/panel.conf"
SETTINGS_FILE="$BASE/settings.conf"
. "${0%/*}/ioniq-lang.sh"
. "${0%/*}/ioniq-vehicle.sh"

cur_lang() {
    get_lang
}

fallback_soc() {
    for _sf in /run/iap2bt/ev-soc /rw_data/om/ev-soc; do
        if [ -s "$_sf" ]; then
            _sv=$(tr -d '\r\n ' < "$_sf" 2>/dev/null | sed -n '1p')
            case "$_sv" in
                ''|*[!0-9.]*) ;;
                *) printf '%s' "$_sv"; return 0 ;;
            esac
        fi
    done
    return 1
}

# Values from the addioCable bridge that the IONIQ 6 only sends on can1 (or raw SocketCAN can0),
# which are not in DLT debugCANFrame lines: 12V voltage, 12V SoC %, max battery temp, heater power
bridge_vals() {
    for _bv in v12:ev-12v b12:ev-12v-soc tmax:ev-temp-max heat:ev-heater; do
        _bf="$BR/${_bv#*:}"
        [ -s "$_bf" ] || continue
        _av=$(tr -d '\r\n ' 2>/dev/null < "$_bf" || echo "")
        case "${_av#-}" in
            ''|*[!0-9.]*) ;;
            *) printf ' %s=%s' "${_bv%%:*}" "$_av" ;;
        esac
    done
}

keeper_running() {
    [ -f "$PIDF" ] && kill -0 "$(cat "$PIDF" 2>/dev/null)" 2>/dev/null
}

box_running() {
    if [ -f "$B/.pid" ]; then
        _bp=$(cat "$B/.pid" 2>/dev/null || echo "")
        if [ -n "$_bp" ] && kill -0 "$_bp" 2>/dev/null && grep -q 'ioniq-evpanel' "/proc/$_bp/cmdline" 2>/dev/null; then
            return 0
        fi
    fi
    return 1
}

names() {
    ls "$DLT" 2>/dev/null | grep '^dlt_offlinetrace\..*\.dlt$'
}

frames() {
    p=""
    while read -r f; do
        [ -n "$p" ] && one "$p" "$f"
        p=$f
    done
    [ -n "$p" ] && one "$p" now.x
}

one() {
    a=${1%.dlt}; b=${2%.*}
    echo "F $1 ${a##*.} ${b##*.}"
    tr -c ' -~' '\n' < "$DLT/$1" 2>/dev/null | grep -E 'CAN ID: 0x|slotICU_BS2SoC\(int\)'
}

# BusyBox 1.23.2 safe awk (NO `awk -v`, NO space before `(` in function calls!)
digest() {
    { [ -f "$1" ] && cat "$1"; echo "GO"; cat; echo "F end"; } | \
    SCAN=$3 NOW=$(date +%Y%m%d_%H%M%S 2>/dev/null || echo 20261223_120000) UTC=$(date -u +%Y%m%d_%H%M%S 2>/dev/null || echo 20261223_120000) NEWST=$1.n awk '
        function hx(s){ return (index("0123456789abcdef", substr(s, 1, 1)) - 1) * 16 + index("0123456789abcdef", substr(s, 2, 1)) - 1 }
        function sec(s,  y, m, d){
            y = substr(s, 1, 4) + 0; m = substr(s, 5, 2) + 0; d = substr(s, 7, 2) + 0
            if (m < 3) { y--; m += 12 }
            return (365 * y + int(y / 4) - int(y / 100) + int(y / 400) + int((153 * m - 457) / 5) + d) * 86400 \
                   + substr(s, 10, 2) * 3600 + substr(s, 12, 2) * 60 + substr(s, 14, 2)
        }
        function clock(t,  l, u){
            l = sec(ENVIRON["NOW"]); u = sec(ENVIRON["UTC"])
            now = ((l - t) * (l - t) <= (u - t) * (u - t)) ? l : u
        }
        function put(k, v){ V[k] = v; A[k] = tm }
        function flush(  i){
            for (i = 1; i <= n; i++) { tm = int(t0 + (t1 - t0) * i / (n + 1)); if (i > skip) frame(L[i]) }
            if (cur != "") { V["file"] = cur; V["seen"] = n }
        }
        function frame(s,  id, b, v, i){
            if (index(s, "slotICU_BS2SoC(int)")) {
                v = s; sub(/.*slotICU_BS2SoC\(int\)/, "", v); sub(/.*\]/, "", v)
                sub(/^[^0-9]+/, "", v); sub(/[^0-9].*/, "", v)
                if (v != "" && v + 0 >= 1 && v + 0 <= 100) put("b12", v + 0)
                return
            }
            id = tolower(s); sub(/.*can id: 0x0*/, "", id); sub(/,.*/, "", id)
            if (id == "") id = "0"
            if (!(id in WANT)) return
            if (id in SAME) id = SAME[id]
            sub(/.*Data: /, "", s); s = tolower(s)
            if (split(s, b, " ") < 8 || length(b[8]) != 2) return
            for (i = 1; i <= 8; i++) b[i] = hx(b[i])
            if (id == "2fc" || id == "bc2fa02") {
                if (id == "bc2fa02" && b[7] >= 60 && b[7] <= 160 && !("v12_ldc" in V)) put("v12", sprintf("%.1f", b[7] / 10))
                if (b[8] > 0 && b[8] <= 200) {
                    put("soc", b[8] / 2)
                    # bc2fa02 is only checked on an IONIQ 6: skip a 0 that does not follow a temp near 0
                    v = b[3] > 127 ? b[3] - 256 : b[3]
                    if (id == "2fc" || v != 0 || (("temp" in V) && V["temp"] * V["temp"] <= 4)) put("temp", v)
                }
            }
            else if (id == "c832001") {
                if (b[8] > 0 && b[8] <= 200 && !("soc" in V)) put("soc", b[8] / 2)
                V["st"] = (int(b[5] / 4) % 2 > 0)
            }
            else if (id == "ec3b501") { if (int(b[4] / 32) % 2 > 0) V["st"] = 1 }
            else if (id == "ec3b502") { if (b[4] > 0 && b[4] <= 253) V["st"] = 1 }
            else if (id == "55d") { if (b[7] > 0 && b[7] <= 200) put("soc", b[7] / 2) }
            else if (id == "56a") {
                v = (b[7] % 4) * 256 + b[8]; if (v > 0 && v <= 1022) put("range", v)
                V["dc"] = (int(b[6] / 64) % 2 == 1)
            }
            else if (id == "5ae") { V["st"] = (int(b[2] / 32) % 2 == 1) }
            else if (id == "25c" || id == "9425a02") {
                if (id == "25c") V["dc"] = (b[1] == 16)
                else {
                    # The energy goes up by itself after hard driving, so it must not count as charging
                    V["est"] = 1
                    if (V["st"] + 0) V["dc"] = (int(b[1] / 16) % 4 == 1)
                }
                V["left"] = b[3] + b[4] * 256
                v = b[5] + b[6] * 256; if (v > 0 && v < 65535) energy(v * 2)
            }
            else if (id == "227") { v = (b[2] + b[3] * 256 + b[4] * 65536) / 10; if (v > 0) { put("odo", v); if (V["wait"] + 0) begin(); if (!("odo0" in V) && ("e" in V)) window(); perkm(int(v)) } }
            else if (id == "253") { v = b[6] + (b[7] % 4) * 256; put("kw", v > 511 ? v - 1024 : v); power() }
            else if (id == "397") { v = b[3] + b[4] * 256; i = b[5] + b[6] * 256; if (i < V["reg"] + 0) delete V["drv"]; used("drv", v > 32767 ? v - 65536 : v); put("reg", i); start() }
            else if (id == "91")  { used("cl", b[4] + b[5] * 256); used("bc", b[6] + b[7] * 256) }
            else if (id == "258") used("el", b[1] * 10)
            else if (id == "25d") { put("htw", b[3] * 100); used("ht", b[4] * 100) }
            else if (id == "92")  put("clw", (int(b[5] / 16) + (b[6] % 64) * 16) * 20)
            else if (id == "257") {
                put("elw", b[4] * 10)
                if (b[2] >= 60 && b[2] <= 160) { V["v12_ldc"] = 1; put("v12", sprintf("%.1f", b[2] / 10)) }
            }
            else if (id == "382") put("bcw", b[8] * 40)
            else if (id == "326" || id == "c832501") V["st"] = (b[5] % 4 > 0 || int(b[4] / 4) % 4 > 0)
            else if (id == "2b7" || id == "ac2b502") {
                v = b[1] + (b[2] % 8) * 256
                if (v > 0 && v <= 2046) {
                    put("range", v)
                    put("more", int(b[4] / 4) + (b[5] % 4) * 64)
                }
            }
            else if (id == "226" || id == "8822501") {
                if (b[4] > 0 && b[4] < 255) {
                    if (b[4] <= 140) put("ot", b[4] - 40)
                    if (id == "226") {
                        v = int(b[6] / 64) + b[7] * 4
                        if (v > 0 && v < 1023) put("avg", v); else delete V["avg"]
                    }
                }
            }
            else if (id == "2ff") { v = int(b[4] / 16) + (b[5] % 64) * 16; if (b[4] % 4 == 1 && v > 0 && v < 1023) put("ldr", v) }
            else if (id == "2b8") { V["tac"] = b[1] + (b[2] % 8) * 256; V["tdc"] = int(b[2] / 8) + (b[3] % 64) * 32 }
            else if (id == "333") { if (b[8] > 0 && b[8] <= 200) V["sac"] = b[8] / 2 }
            else if (id == "334") { if (b[1] > 0 && b[1] <= 200) V["sdc"] = b[1] / 2 }
            else if (id == "1f8") V["lac"] = b[6] + b[7] * 256
            else if (id == "410") { if (b[3] >= 1 && b[3] <= 100) put("b12", b[3]) }
        }
        function used(k, v,  d){
            if ((k in V) && tm - A[k] < 900 && !(V["st"] + 0 || V["dc"] + 0)) {
                d = v - V[k]
                if (d < 500 && d > (k == "drv" ? -500 : -1)) V["U"] += d
            }
            put(k, v)
        }
        function power(  i){
            if (V["st"] + 0 || V["dc"] + 0) return
            i = int(tm / 5); PS[i] += V["kw"] + (V["clw"] + V["elw"] + V["bcw"] + V["htw"]) / 1000; PN[i]++
        }
        function got(k){ return (k in V) ? V[k] : 0 }
        function rest(){ return got("cl") + got("el") + got("bc") + got("ht") }
        function start(){
            if (("os" in V) && V["reg"] < V["oreg"]) delete V["os"]
            V["oreg"] = V["reg"]
            if (V["reg"] < 5 && V["drv"] * V["drv"] < 900) { if ("odo" in V) begin(); else V["wait"] = 1 }
        }
        function begin(){ V["os"] = V["odo"]; V["ws"] = rest(); V["wait"] = 0 }
        function perkm(k){
            if (("Kk" in V) && k == V["Kk"]) return
            if (("KU" in V) && k == V["Kk"] + 1) KM[V["Kk"]] = V["U"] - V["KU"]
            if (("Kk" in V) && k == V["Kk"] + 1) V["KU"] = V["U"] + 0; else delete V["KU"]
            V["Kk"] = k
        }
        function window(){ V["odo0"] = V["odo"]; V["e0"] = V["e"]; V["emin"] = V["e"] }
        function energy(e,  was, i){
            was = ("e" in V) ? V["e"] : e; put("e", e)
            if (e < V["emin"] + 0) V["emin"] = e
            if (("odo" in V) && ("odo0" in V) && e > V["emin"] + 300 && V["odo"] - V["ominE"] < 0.3) window()
            if (e <= V["emin"] + 0) V["ominE"] = V["odo"]
            if (hn && e == was) return
            if (hn && tm - HT[hn] > 900) hn = 0
            hn++; HT[hn] = tm; HE[hn] = e; HO[hn] = V["odo"] + 0
            if (hn > 80) { for (i = 1; i < hn; i++) { HT[i] = HT[i+1]; HE[i] = HE[i+1]; HO[i] = HO[i+1] } hn-- }
        }
        function out(k, v){ line = line " " k "=" v }
        BEGIN {
            m = split("2fc bc2fa02 c832001 ec3b501 ec3b502 55d 56a 5ae 25c 9425a02 227 2b7 ac2b502 253 397 91 258 25d 92 257 382 326 c832501 410 226 8822501 2ff 2b8 333 334 1f8", K, " ")
            for (i = 1; i <= m; i++) WANT[K[i]] = 1
            # The same frames under their 29-bit id, checked on an IONIQ 6
            m = split("8822502 227 9425003 253 e439502 397 2409001 91 9425503 258 2409002 92 9425502 257 ac2b503 2b8 cc33003 333 cc33004 334", K, " ")
            for (i = 1; i < m; i += 2) { SAME[K[i]] = K[i+1]; WANT[K[i]] = 1 }
        }
        !go && $1 == "GO" { go = 1; next }
        !go && $1 == "H" { hn++; HT[hn] = $2; HE[hn] = $3; HO[hn] = $4; next }
        !go && $1 == "K" { KM[$2] = $3; next }
        !go && $1 == "P" { PS[$2] = $3; PN[$2] = $4; next }
        !go { V[$1] = $2; if (NF > 2) A[$1] = $3; next }
        $1 == "F" {
            flush(); n = 0; if ($2 == "end") next
            cur = $2; t0 = sec($3); clock(t0); t1 = ($4 == "now") ? now : sec($4); if (t1 < t0) t1 = t0
            skip = (cur == V["file"]) ? V["seen"] : 0; next
        }
        { L[++n] = $0 }
        END {
            line = "scan=" ENVIRON["SCAN"]
            m = split("soc temp e kw clw elw bcw htw odo drv reg cl el bc ht v12 b12 range more ot avg ldr", K, " ")
            for (i = 1; i <= m; i++) if (K[i] in V) out(K[i], V[K[i]])
            if ("temp" in A) out("tage", now - A["temp"])
            if ("e" in A) out("eage", now - A["e"])
            kw = 0
            if (hn > 1) {
                for (j = hn - 1; j > 1 && HT[hn] - HT[j] < 90; j--) ;
                while (j > 1 && HT[hn] - HT[j-1] <= 240) j--
                for (i = j + 1; i <= hn; i++) if (HE[i] <= HE[j]) j = i
                dt = HT[hn] - HT[j]; de = HE[hn] - HE[j]
                still = (HO[hn] == HO[j] && HO[hn] > 0)
                if (dt >= 45 && now - HT[hn] < 240) kw = de * 3.6 / dt
            }
            chg = (V["st"] + 0 || V["dc"] + 0 || (kw > 0.5 && still && !("est" in V))) ? 1 : 0
            if (("kw" in A) && now - A["kw"] < 60 && V["kw"] * V["kw"] > 1) chg = 0
            if (chg && !(V["chg"] + 0)) V["ec"] = (hn > 1 && still) ? HE[j] : V["e"]
            V["chg"] = chg
            out("chg", chg); out("dc", V["dc"] + 0)
            i = (chg && !(V["dc"] + 0)) ? "ac" : "dc"
            if (V["t" i] + 0) out("tgt", V["t" i]); if (V["s" i] + 0) out("tsoc", V["s" i])
            if (!chg && V["left"] + 0 > 0 && V["left"] < 65535) out("fc", V["left"])
            if (chg && !(V["dc"] + 0) && V["lac"] + 0 > 0 && V["lac"] < 65535) out("left", V["lac"])
            if (chg) {
                if (kw > 0) out("pkw", sprintf("%.1f", kw))
                if ("ec" in V) out("add", V["e"] - V["ec"])
                if (V["dc"] + 0 && V["left"] + 0) out("left", V["left"])
            }
            if (("odo0" in V) && ("e0" in V)) { out("km", sprintf("%.1f", V["odo"] - V["odo0"])); out("use", V["e0"] - V["e"]) }
            if (("os" in V) && V["odo"] - V["os"] > 0) { out("dk", sprintf("%.1f", V["odo"] - V["os"])); out("dw", V["drv"] + rest() - V["ws"]) }
            if ("Kk" in V) {
                s = ""
                for (i = V["Kk"] - 30; i < V["Kk"]; i++) s = s "," ((i in KM) ? KM[i] : "-")
                out("kh", substr(s, 2))
            }
            j = int(now / 5); if (chg && kw > 0) { PS[j] = -kw; PN[j] = 1 }
            s = ""; g = 9
            for (i = j - 59; i <= j; i++) {
                if (i in PN) { v = sprintf("%.1f", PS[i] / PN[i]); g = 0 }
                else if (++g > 4 || !chg || v > 0) v = "-"
                s = s "," v
            }
            out("ph", substr(s, 2))
            f = ENVIRON["NEWST"]
            for (i = j - 59; i <= j; i++) if (i in PN) print "P", i, PS[i], PN[i] > f
            for (k in KM) if (k > V["Kk"] - 31 && k < V["Kk"]) print "K", k, KM[k] > f
            for (k in V) if (V[k] != "") print k, V[k], (k in A) ? A[k] : "" > f
            for (i = 1; i <= hn; i++) print "H", HT[i], HE[i], HO[i] > f
            close(f)
            print line
        }
    ' > "$2.n"
    mv "$1.n" "$1" 2>/dev/null || true
    mv "$2.n" "$2" 2>/dev/null || true
}

follow() {
    lf=$(sed -n 's/^file \([^ ]*\).*/\1/p' "$ST" 2>/dev/null)
    [ -n "$lf" ] && [ -f "$DLT/$lf" ] || return 1
    names | L="$lf" awk '$0 >= ENVIRON["L"]' | frames | digest "$ST" "$OUT" "$FULL"
}

keeper() {
    FULL=0
    if ! follow; then
        grep -E '^(K|os|ws|oreg) ' "$ST" 2>/dev/null > "$T/seed" || : > "$T/seed"
        rm -f "$ST"
        f=$(names | sort -r | while read -r _fn; do
            if grep -qiE 'CAN ID: 0x0*(2fc|bc2fa02|c832001|55d)' "$DLT/$_fn" 2>/dev/null; then
                echo "$_fn"
                break
            fi
        done)
        { [ -n "$f" ] && echo "$f"; names | tail -n 20; } | sort -u | frames | digest "$ST" "$OUT" 1
        rm -f "$T/ready"; FULL=1; cp "$T/seed" "$T/full" 2>/dev/null || : > "$T/full"
        { names | frames | digest "$T/full" "$T/full.line" 0; : > "$T/ready"; } &
    fi
    while [ "$FULL" = 1 ] || [ $(($(date +%s) - $(cat "$WANT" 2>/dev/null || echo 0))) -lt 40 ]; do
        if [ "$FULL" = 1 ] && [ -e "$T/ready" ]; then
            FULL=0
            [ -s "$T/full" ] && mv "$T/full" "$ST"
            rm -f "$T/ready" "$T/full.line"
        fi
        if [ $(($(date +%s) - $(cat "$FAST" 2>/dev/null || echo 0))) -lt 15 ]; then
            sleep 3
        else
            sleep 10
        fi
        follow || { rm -f "$PIDF"; exit 0; }
    done
    rm -f "$PIDF"
}

emit_mock_line() {
    printf 'scan=0 soc=78.5 temp=24 tage=4 e=58400 eage=4 kw=14 clw=800 elw=340 bcw=0 htw=0 b12=89 range=392 more=18 ot=17 avg=62 ldr=58 chg=0 dc=0 tsoc=80 tgt=402 fc=14 km=118.4 use=18940 dk=24.6 dw=3890 reg=1420 kh=152,168,144,175,161,158,149,163,172,184,156,142,138,165,170,159,151,148,162,169,174,160,153,147,155,164,158,150,161,157 ph=12.4,15.2,18.0,9.4,-6.2,-12.5,4.1,11.8,14.6,16.2,13.5,8.2,2.4,-4.8,7.6,14.1,19.4,22.0,16.8,12.1,9.5,11.2,13.8,15.0,10.4,-8.6,-3.2,6.5,12.9,15.4,17.2,14.8,11.6,8.9,12.3,16.5,21.2,18.4,13.1,7.4,-5.4,3.8,11.5,14.9,16.1,13.7,10.8,9.2,12.6,15.8,17.9,14.2,9.8,-7.1,5.2,12.8,15.6,16.4,14.9,15.1'
}

cmd_get() {
    mkdir -p "$T" 2>/dev/null || true
    _lang=$(cur_lang)
    _conf=$(cat "$CONF" 2>/dev/null || echo "")
    if [ "${IONIQAPP_MOCK:-0}" = "1" ] || [ -f "$BASE/mock" ]; then
        echo "lang=$_lang $(emit_mock_line) $_conf"
        return 0
    fi
    date +%s > "$WANT.n"
    [ "${1:-}" = "slow" ] || cp "$WANT.n" "$FAST"
    mv "$WANT.n" "$WANT"
    if ! keeper_running; then
        if ! names | grep -q .; then
            _fsoc=$(fallback_soc || echo "")
            if [ -n "$_fsoc" ]; then
                echo "lang=$_lang scan=0 soc=$_fsoc $_conf"
            else
                echo "lang=$_lang err=no-trace $_conf"
            fi
            return 0
        fi
        rm -f "$OUT"
        if command -v setsid >/dev/null 2>&1; then
            setsid nice -n 10 /bin/sh "$0" keeper </dev/null >/dev/null 2>&1 &
        else
            nohup nice -n 10 /bin/sh "$0" keeper </dev/null >/dev/null 2>&1 &
        fi
        echo $! > "$PIDF"
    fi
    l=$(cat "$OUT" 2>/dev/null || echo "")
    if [ -z "$l" ]; then
        _fsoc=$(fallback_soc || echo "")
        if [ -n "$_fsoc" ]; then
            l="scan=1 soc=$_fsoc"
        else
            l="scan=1"
        fi
    elif ! printf ' %s ' "$l" | grep -q ' soc='; then
        _fsoc=$(fallback_soc || echo "")
        [ -n "$_fsoc" ] && l="$l soc=$_fsoc"
    fi
    echo "lang=$_lang $l$(bridge_vals) $_conf"
}

cmd_set() {
    k=${1%%:*}; v=${1#*:}
    case "$k" in eu|ep|gr|sh|hd|tl) ;; *) echo "unknown setting"; return 1 ;; esac
    case "$v" in ''|*[!0-9.]*) echo "bad value"; return 1 ;; esac
    mkdir -p "$BASE" 2>/dev/null || true
    { [ -f "$CONF" ] && tr ' ' '\n' < "$CONF" 2>/dev/null | grep -v "^$k="; echo "$k=$v"; } | grep . | tr '\n' ' ' > "$CONF.n"
    chmod 644 "$CONF.n" 2>/dev/null || true
    chsmack -a '_' "$CONF.n" 2>/dev/null || true
    mv -f "$CONF.n" "$CONF"
    cat "$CONF"
}

stop_old_box() {
    if [ -f "$PGIDF" ]; then
        _pg=$(cat "$PGIDF" 2>/dev/null || echo "")
        [ -n "$_pg" ] && { kill -TERM "-$_pg" 2>/dev/null || kill "$_pg" 2>/dev/null || true; }
        rm -f "$PGIDF" 2>/dev/null || true
    fi
    if [ -f "$B/.pid" ]; then
        _op=$(cat "$B/.pid" 2>/dev/null || echo "")
        if [ -n "$_op" ] && grep -q 'ioniq-evpanel' "/proc/$_op/cmdline" 2>/dev/null; then
            kill "$_op" 2>/dev/null || true
        fi
    fi
}

write_box_line() {
    _seq=$1
    echo "n=$_seq $(cmd_get slow)" > "$B/line.n"
    chmod 644 "$B/line.n" 2>/dev/null || true
    chsmack -a '*' "$B/line.n" 2>/dev/null || true
    mv -f "$B/line.n" "$B/line"
}

emit_power_timer() {
    command -v busctl >/dev/null 2>&1 || return 0
    _addr=""
    if [ -r /tmp/session_appmgr.env ]; then
        _addr=$(sed -n 's/^export DBUS_SESSION_BUS_ADDRESS=//p; s/^DBUS_SESSION_BUS_ADDRESS=//p' /tmp/session_appmgr.env 2>/dev/null | tr -d '"' | tr -d "'" | head -n 1)
    fi
    [ -n "$_addr" ] || return 0
    busctl --address="$_addr" emit /PhevInterface com.lge.hkmc.avn.appfunc.appphev.phevinterface requestSetPowerConsumpTimer b "$1" >/dev/null 2>&1 || true
}

run_box() {
    rm -rf "$B" 2>/dev/null || true
    mkdir -p "$B" "$T" || exit 1
    mkfifo "$B/.wait" || exit 1
    chmod 777 "$B" 2>/dev/null || true
    chsmack -a '*' "$B" "$B/.wait" 2>/dev/null || true
    echo $$ > "$B/.pid"
    trap 'emit_power_timer false; rm -f "$B/.pid" "$PGIDF" 2>/dev/null; exit 0' TERM INT
    i=1
    _vis=0
    _idle=0
    write_box_line "$i"
    exec 3<>"$B/.wait"
    while :; do
        read -t 1 _x <&3 || true
        _has=0
        for f in "$B"/*.png; do
            if [ -e "$f" ]; then
                _has=1
                break
            fi
        done
        if [ "$_has" != "1" ]; then
            if [ "$_vis" = "1" ]; then
                _idle=$((_idle + 1))
                if [ "$_idle" -ge 12 ]; then
                    _vis=0
                    _idle=0
                    emit_power_timer false
                fi
            fi
            continue
        fi
        _idle=0
        if [ "$_vis" = "0" ]; then
            _vis=1
            emit_power_timer true
        fi
        for f in "$B"/*.png; do
            [ -e "$f" ] || continue
            rm -f "$f" 2>/dev/null || true
            fn=${f##*/}
            fn=${fn%.png}
            case "$fn" in
                *_*) cmd_set "${fn%%_*}:${fn#*_}" >/dev/null 2>&1 || true ;;
            esac
        done
        i=$((i + 1))
        write_box_line "$i"
    done
}

do_start() {
    [ -f "$BASE/no_evpanel" ] && return 0
    has_ev_features || return 0
    box_running && return 0
    stop_old_box
    if command -v setsid >/dev/null 2>&1; then
        setsid /bin/sh "$0" box </dev/null >/dev/null 2>&1 &
    else
        nohup /bin/sh "$0" box </dev/null >/dev/null 2>&1 &
    fi
    echo $! > "$PGIDF" 2>/dev/null || true
    return 0
}

do_stop() {
    if keeper_running; then
        _kp=$(cat "$PIDF" 2>/dev/null || echo "")
        [ -n "$_kp" ] && { kill -TERM "-$_kp" 2>/dev/null || kill "$_kp" 2>/dev/null || true; }
    fi
    rm -rf "$T" 2>/dev/null || true
    stop_old_box
    rm -rf "$B" 2>/dev/null || true
    return 0
}

mkdir -p "$T" 2>/dev/null || true
case "${1:-state}" in
    start)   do_start ;;
    stop)    do_stop ;;
    restart) do_stop; do_start ;;
    state)   box_running && echo "running" || echo "stopped" ;;
    get)     cmd_get "${2:-}" ;;
    set)     cmd_set "${2:-}" ;;
    keeper)  keeper ;;
    box)     run_box ;;
    once)    rm -f "$T/once"; names | frames | digest "$T/once" "$T/once.line" 0; cat "$T/once.line" ;;
    *)       echo "Usage: $0 {start|stop|restart|state|get|set|box|once}" >&2; exit 2 ;;
esac
