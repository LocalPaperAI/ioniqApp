#!/bin/sh
# ioniq-sli.sh - Event-driven EU UNECE Speed Limit Information (SLI / ISLA mute) on Ignition for Gen5W_L.
#
# Combines:
#   1. Native AppSetup QML USM bridge (tmpfs bind-mount on Q_Appsetting_TopBar_New.qml before AppLauncher
#      starts, zero rootfs writes, zero Smack denials) that inspects live CAN feedback inside AppSetup
#      (`modelUsm.listModelUsmDriveAssistSpeedLimit`) to handle BOTH:
#        - 4-option EU ISA cars (`ISLA_OptUsm2Sta`: Assist | Warning | Info | Off) -> `Info` (2)
#        - 3-option ISLA cars   (`ISLA_OptUsmSta`:  Assist | Warning | Off, no Info) -> `Off` (3)
#      with single-shot cluster ACK verification (max 3 bounded retries) and zero mid-drive override fights.
#   2. Zero-CPU D-Bus ignition signal watcher (`ign_status` on `/tmp/session_appmgr`) that primes
#      AppSetup's USM cache via read-only `SetUSMInitialRequest` and handles `mute2s` (260820 2-second
#      steering-wheel Mute shortcut) plus immediate mid-drive enable / Star-button triggers before reboot.
#
# Modes (persisted in /rw_data/ioniqapp/sli_mode):
#   off     -> disabled (100% stock behavior; watcher stopped; TopBar overlay unmounted)
#   oem     -> AppSetup native 4-mode->Info / 3-mode->Off QML bridge + primed vrSetISLA(0 + 3)
#   mute2s  -> primes SetUSMInitialRequest + emits single-shot OEM mute_2s_press signal on /Information
#   can4ae  -> AppSetup native 4-mode->Info / 3-mode->Off QML bridge + vehicle-matched 120 ms M-CAN fallback:
#                - IONIQ 6 4-mode (3DHigh ISLA2):    0x00C2 [00 00 00 00 00 04 00 00] -> [00..00]
#                - IONIQ 5 / Inster 4-mode (2D/3DL): 0x0013 [00 00 00 00 00 20 00 00] -> [00..00]
#                - 3-mode ISLA (`ISLA_OptUsmSta`):   0x04AE [00 02 08 20 00 00 00 01] -> [00 02 08 20 00 00 00 00]
#
# Usage: ioniq-sli.sh {off|oem|mute2s|can4ae|can|state|watcher_state|last_event|trigger|watch|restart|stop}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
LOGDIR="$BASE/logs"
RUNDIR=/run/ioniqapp
mkdir -p "$LOGDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; RUNDIR=/tmp; }

LOG="$LOGDIR/sli.log"
FLAG="$BASE/sli_mode"
PGF="$RUNDIR/sli.pgid"
LASTF="$RUNDIR/sli.last"
BUSCTL_STAGE="$RUNDIR/AppHomeScreen"
SLI_JSON="$RUNDIR/sli.json"
SLI_SEQF="$RUNDIR/sli.seq"
TOPBAR_LIVE_FLAG="$RUNDIR/sli.topbar_live"

smack_open() {
    if command -v chsmack >/dev/null 2>&1; then
        chsmack -a '_' "$@" 2>/dev/null || true
    fi
}
smack_open "$RUNDIR"

log_sli() {
    if [ -f "$LOG" ]; then
        _sz=$(wc -c < "$LOG" 2>/dev/null | tr -d ' ' || echo 0)
        case "$_sz" in
            ''|*[!0-9]*) ;;
            *) [ "$_sz" -gt 131072 ] && tail -c 65536 "$LOG" > "$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" 2>/dev/null || true ;;
        esac
    fi
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    smack_open "$LOG"
}

set_last() {
    _stamp="$(date '+%H:%M:%S' 2>/dev/null || echo now) ($1)"
    printf '%s\n' "$_stamp" > "$LASTF.tmp" 2>/dev/null && mv -f "$LASTF.tmp" "$LASTF" 2>/dev/null || true
    chmod 644 "$LASTF" 2>/dev/null || true
    smack_open "$LASTF"
}

is_running() {
    [ -f "$PGF" ] || return 1
    _p=$(cat "$PGF" 2>/dev/null || echo "")
    [ -n "$_p" ] && kill -0 "$_p" 2>/dev/null && grep -q 'ioniq-sli' "/proc/$_p/cmdline" 2>/dev/null
}

normalize_mode() {
    case "${1:-off}" in
        oem)        echo "oem" ;;
        mute2s)     echo "mute2s" ;;
        can|can4ae) echo "can4ae" ;;
        *)          echo "off" ;;
    esac
}

get_mode() {
    [ -f "$FLAG" ] || { echo "off"; return; }
    _m=$(tr -d '\r\n ' < "$FLAG" 2>/dev/null)
    normalize_mode "$_m"
}

next_seq() {
    _s=0
    if [ -f "$SLI_SEQF" ]; then
        _s=$(tr -d '\r\n ' < "$SLI_SEQF" 2>/dev/null || echo 0)
    fi
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    if [ "${1:-0}" = "1" ]; then
        _s=$((_s + 1))
        printf '%s\n' "$_s" > "$SLI_SEQF" 2>/dev/null || true
        smack_open "$SLI_SEQF"
    fi
    echo "$_s"
}

write_sli_json() {
    _jm=$(normalize_mode "${1:-$(get_mode)}")
    _jbump=${2:-0}
    _jseq=$(next_seq "$_jbump")
    _jtarget="disabled"
    case "$_jm" in
        oem|can4ae) _jtarget="auto" ;;
        *)          _jtarget="disabled" ;;
    esac
    if [ -f "$BASE/sli_3mode_skip" ]; then
        _jfb="false"
    else
        _jfb="true"
    fi
    _jtmp="$RUNDIR/.sli.json.tmp"
    printf '{"target":"%s","mode":"%s","fallback_off_on_3mode":%s,"settle_ms":1500,"max_retries":3,"retry_interval_ms":2500,"seq":%s}\n' \
        "$_jtarget" "$_jm" "$_jfb" "$_jseq" > "$_jtmp" 2>/dev/null || return 1
    chmod 644 "$_jtmp" 2>/dev/null || true
    smack_open "$_jtmp"
    mv -f "$_jtmp" "$SLI_JSON" 2>/dev/null || return 1
    smack_open "$SLI_JSON"
    return 0
}

write_sli_snippet() {
    _snip="$1"
    cat > "$_snip" << 'EOF_SNIPPET'
    /* === GEN5W_IONIQ_SLI_BRIDGE_START === */
    Item {
        id: ioniqSliBridge
        visible: false

        property string cfgTarget: "auto"
        property bool cfgFallbackOffOn3Mode: true
        property int cfgSettleMs: 1500
        property int cfgMaxRetries: 3
        property int cfgRetryIntervalMs: 2500
        property int lastHandledSeq: 0
        property bool configLoaded: false

        property string fsmState: "WAIT_FEEDBACK"
        property int attempts: 0
        property int activeTargetVal: -1
        property bool sawIgnOff: false
        property bool lastIgnOn: false

        function logMsg(msg) {
            console.log("[ioniq_sli] " + msg)
        }

        function isOptionReady(speedLimitVal) {
            if (typeof modelUsm === "undefined" || modelUsm === null) return false
            var list = modelUsm.listModelUsmDriveAssistSpeedLimit
            if (!list || typeof list.length === "undefined") return false
            var wantedIdx = AppSetting_Enum.E_DA_SPEED_LIMIT_ASSIST + speedLimitVal
            for (var i = 0; i < list.length; i++) {
                var item = list[i]
                if (item && item.idx === wantedIdx) {
                    return !!(item.itemVisible && item.itemEnabled)
                }
            }
            return false
        }

        function isAlreadySatisfied(curVal, desiredVal) {
            if (curVal < 0) return false
            if (curVal === desiredVal) return true
            if (desiredVal === 2 && curVal === 3) return true
            return false
        }

        function resolveDesiredTarget() {
            if (cfgTarget === "disabled") return -1
            if (cfgTarget === "off") {
                return isOptionReady(3) ? 3 : -2
            }
            // "auto" / "info": prefer 4-option Speed Limit Information (2), fall back to Off (3) on 3-option ISLA cars
            if (isOptionReady(2)) return 2
            if (cfgFallbackOffOn3Mode && isOptionReady(3) && (isOptionReady(0) || isOptionReady(1))) {
                return 3
            }
            return -2
        }

        function stopTimers() {
            ioniqSliSettleTimer.stop()
            ioniqSliRetryTimer.stop()
            ioniqSliIgnWindowTimer.stop()
        }

        function disarm(newState, reason) {
            stopTimers()
            fsmState = newState
            logMsg("disarmed state=" + newState + " reason=" + reason +
                   " cur=" + (typeof modelUsm !== "undefined" && modelUsm ? modelUsm.usmSpeedLimit : -99) +
                   " target=" + activeTargetVal + " attempts=" + attempts)
        }

        function loadConfig(onDone) {
            try {
                var xhr = new XMLHttpRequest()
                xhr.onreadystatechange = function() {
                    if (xhr.readyState !== 4) return
                    var newSeq = lastHandledSeq
                    if ((xhr.status === 200 || xhr.status === 0) && xhr.responseText && xhr.responseText.length > 0) {
                        try {
                            var cfg = JSON.parse(xhr.responseText)
                            if (typeof cfg.target === "string") cfgTarget = cfg.target
                            if (typeof cfg.fallback_off_on_3mode === "boolean") cfgFallbackOffOn3Mode = cfg.fallback_off_on_3mode
                            if (typeof cfg.settle_ms === "number" && cfg.settle_ms >= 200) cfgSettleMs = cfg.settle_ms
                            if (typeof cfg.max_retries === "number" && cfg.max_retries >= 1 && cfg.max_retries <= 5) cfgMaxRetries = cfg.max_retries
                            if (typeof cfg.retry_interval_ms === "number" && cfg.retry_interval_ms >= 1500) cfgRetryIntervalMs = cfg.retry_interval_ms
                            if (typeof cfg.seq === "number") newSeq = cfg.seq
                        } catch (pe) {}
                    }
                    var manualBump = (configLoaded && newSeq > lastHandledSeq)
                    lastHandledSeq = newSeq
                    configLoaded = true
                    if (onDone) onDone(manualBump)
                }
                xhr.open("GET", "file:///run/ioniqapp/sli.json", true)
                xhr.send()
            } catch (e) {
                configLoaded = true
                if (onDone) onDone(false)
            }
        }

        function evaluate(sourceTag) {
            if (!configLoaded) return
            if (fsmState === "DONE_CONFIRMED" || fsmState === "DONE_SKIPPED") return
            if (cfgTarget === "disabled") {
                disarm("DONE_SKIPPED", "config_disabled")
                return
            }
            if (typeof modelUsm === "undefined" || modelUsm === null) return

            var cur = modelUsm.usmSpeedLimit
            if (cur < 0) {
                if (fsmState === "IGN_REARM_WAIT") {
                    ioniqSliIgnWindowTimer.stop()
                    fsmState = "WAIT_FEEDBACK"
                } else if (fsmState === "SETTLING") {
                    ioniqSliSettleTimer.stop()
                    fsmState = "WAIT_FEEDBACK"
                }
                return
            }

            var desired = resolveDesiredTarget()
            if (desired === -2) {
                if (isOptionReady(0) || isOptionReady(1) || isOptionReady(3)) {
                    disarm("DONE_SKIPPED", "target_option_unavailable")
                }
                return
            }
            activeTargetVal = desired

            if (isAlreadySatisfied(cur, desired)) {
                if (fsmState === "IGN_REARM_WAIT") return
                disarm("DONE_CONFIRMED", "confirmed_via_" + sourceTag)
                return
            }

            if (fsmState === "WAIT_FEEDBACK" || fsmState === "IGN_REARM_WAIT") {
                ioniqSliIgnWindowTimer.stop()
                fsmState = "SETTLING"
                ioniqSliSettleTimer.interval = (sourceTag === "manualSeq") ? 200 : cfgSettleMs
                ioniqSliSettleTimer.restart()
                logMsg("armed settle src=" + sourceTag + " cur=" + cur + " -> target=" + desired)
            }
        }

        function performWrite() {
            if (fsmState !== "SETTLING" && fsmState !== "APPLYING") return
            if (cfgTarget === "disabled") {
                disarm("DONE_SKIPPED", "config_disabled")
                return
            }
            if (typeof modelUsm === "undefined" || modelUsm === null) return

            var cur = modelUsm.usmSpeedLimit
            if (cur < 0) {
                fsmState = "WAIT_FEEDBACK"
                return
            }

            var desired = resolveDesiredTarget()
            if (desired < 0) {
                disarm("DONE_SKIPPED", "target_option_unavailable")
                return
            }
            activeTargetVal = desired

            if (isAlreadySatisfied(cur, desired)) {
                disarm("DONE_CONFIRMED", "already_satisfied_before_write")
                return
            }

            if (typeof modelUsm.isSettingTimerRunning === "function" && modelUsm.isSettingTimerRunning()) {
                if (attempts < cfgMaxRetries) {
                    ioniqSliRetryTimer.interval = 600
                    ioniqSliRetryTimer.restart()
                }
                return
            }

            if (attempts >= cfgMaxRetries) {
                disarm("DONE_SKIPPED", "max_retries_exhausted")
                return
            }

            attempts++
            fsmState = "APPLYING"
            logMsg("writing modelUsm.usmSpeedLimit=" + desired + " (was " + cur + ", attempt " + attempts + "/" + cfgMaxRetries + ")")
            modelUsm.usmSpeedLimit = desired
            if (isOptionReady(5) && modelUsm.usmDASpeedLimitWarningSound === true) {
                modelUsm.usmDASpeedLimitWarningSound = false
            }

            ioniqSliRetryTimer.interval = cfgRetryIntervalMs
            ioniqSliRetryTimer.restart()
        }

        Timer {
            id: ioniqSliSettleTimer
            interval: 1500
            repeat: false
            running: false
            onTriggered: ioniqSliBridge.performWrite()
        }

        Timer {
            id: ioniqSliRetryTimer
            interval: 2500
            repeat: false
            running: false
            onTriggered: {
                if (ioniqSliBridge.fsmState !== "APPLYING" && ioniqSliBridge.fsmState !== "SETTLING") return
                if (typeof modelUsm !== "undefined" && modelUsm !== null &&
                    ioniqSliBridge.isAlreadySatisfied(modelUsm.usmSpeedLimit, ioniqSliBridge.activeTargetVal)) {
                    ioniqSliBridge.disarm("DONE_CONFIRMED", "confirmed_at_retry_check")
                    return
                }
                if (ioniqSliBridge.attempts >= ioniqSliBridge.cfgMaxRetries) {
                    ioniqSliBridge.disarm("DONE_SKIPPED", "no_feedback_after_max_retries")
                    return
                }
                ioniqSliBridge.performWrite()
            }
        }

        Timer {
            id: ioniqSliIgnWindowTimer
            interval: 20000
            repeat: false
            running: false
            onTriggered: {
                if (ioniqSliBridge.fsmState === "IGN_REARM_WAIT") {
                    ioniqSliBridge.disarm("DONE_CONFIRMED", "ign_window_elapsed_already_muted")
                }
            }
        }

        Connections {
            target: modelUsm
            onUsmSpeedLimitChanged: {
                ioniqSliBridge.evaluate("usmSpeedLimitChanged")
            }
            onListModelUsmDriveAssistSpeedLimitChanged: {
                if (ioniqSliBridge.fsmState === "DONE_CONFIRMED" || ioniqSliBridge.fsmState === "DONE_SKIPPED") {
                    ioniqSliBridge.loadConfig(function(manualBump) {
                        if (manualBump && ioniqSliBridge.cfgTarget !== "disabled") {
                            ioniqSliBridge.stopTimers()
                            ioniqSliBridge.attempts = 0
                            ioniqSliBridge.activeTargetVal = -1
                            ioniqSliBridge.fsmState = "WAIT_FEEDBACK"
                            ioniqSliBridge.evaluate("manualSeq")
                        }
                    })
                    return
                }
                ioniqSliBridge.evaluate("listModelChanged")
            }
            onIgnOnChanged: {
                if (typeof modelUsm === "undefined" || modelUsm === null) return
                var nowIgn = !!modelUsm.ignOn
                if (nowIgn === ioniqSliBridge.lastIgnOn) return
                ioniqSliBridge.lastIgnOn = nowIgn
                if (!nowIgn) {
                    ioniqSliBridge.sawIgnOff = true
                    ioniqSliBridge.stopTimers()
                } else if (ioniqSliBridge.sawIgnOff) {
                    ioniqSliBridge.sawIgnOff = false
                    ioniqSliBridge.stopTimers()
                    ioniqSliBridge.attempts = 0
                    ioniqSliBridge.activeTargetVal = -1
                    ioniqSliBridge.fsmState = "IGN_REARM_WAIT"
                    ioniqSliBridge.loadConfig(function() {
                        if (ioniqSliBridge.fsmState === "IGN_REARM_WAIT") {
                            ioniqSliIgnWindowTimer.restart()
                            ioniqSliBridge.evaluate("ignOn")
                        }
                    })
                }
            }
        }

        Component.onCompleted: {
            try {
                if (rootTopBar.parent && rootTopBar.parent.parent &&
                    rootTopBar.parent.parent.isChangedLang === true) {
                    fsmState = "DONE_SKIPPED"
                    return
                }
            } catch (e) {}

            if (typeof modelUsm !== "undefined" && modelUsm !== null) {
                lastIgnOn = !!modelUsm.ignOn
            }
            loadConfig(function() {
                evaluate("init")
            })
        }
    }
    /* === GEN5W_IONIQ_SLI_BRIDGE_END === */
EOF_SNIPPET
}

sli_topbar_is_live() {
    [ -f "$TOPBAR_LIVE_FLAG" ] && grep -q 'Q_Appsetting_TopBar_New.qml' /proc/mounts 2>/dev/null
}

mount_sli_topbar() {
    [ "${IONIQAPP_MOCK:-0}" = "1" ] && return 0
    _m_now=$(get_mode)
    case "$_m_now" in
        oem|can4ae) ;;
        *) return 0 ;;
    esac

    write_sli_json "$_m_now" 0 || true
    _snip="$RUNDIR/.sli_bridge.snippet.qml"
    write_sli_snippet "$_snip"
    smack_open "$_snip"

    _any_mounted=0
    _appsetup_running=0
    pidof AppSetup >/dev/null 2>&1 && _appsetup_running=1

    for _theme in qml_eco3.0 qml_new2.0 qml_genesis; do
        _tb="/app/share/AppSetup/$_theme/components/mainComponents/Q_Appsetting_TopBar_New.qml"
        [ -f "$_tb" ] || continue
        if grep -qE 'GEN5W_IONIQ_SLI_BRIDGE_START|GEN5W_ISA_MUTE_BRIDGE_START' "$_tb" 2>/dev/null; then
            _any_mounted=1
            continue
        fi
        if ! grep -q 'id: rootTopBar' "$_tb" 2>/dev/null || ! grep -q 'import AppSetting_Enum 1.0' "$_tb" 2>/dev/null; then
            log_sli "WARN: TopBar anchor mismatch in $_tb (skipping overlay)"
            continue
        fi
        _last_brace=$(grep -n '^[[:space:]]*}[[:space:]]*$' "$_tb" 2>/dev/null | tail -n 1 | cut -d: -f1)
        case "$_last_brace" in ''|*[!0-9]*) continue ;; esac
        [ "$_last_brace" -gt 1 ] || continue
        _head_lines=$((_last_brace - 1))
        _staged="$RUNDIR/Q_Appsetting_TopBar_New_${_theme}.qml"
        {
            head -n "$_head_lines" "$_tb"
            cat "$_snip"
            tail -n +"$_last_brace" "$_tb"
        } > "$_staged" 2>/dev/null || continue
        if ! grep -q 'GEN5W_IONIQ_SLI_BRIDGE_START' "$_staged" 2>/dev/null || ! grep -q 'id: rootTopBar' "$_staged" 2>/dev/null; then
            rm -f "$_staged" 2>/dev/null || true
            continue
        fi
        chmod 644 "$_staged" 2>/dev/null || true
        smack_open "$_staged"
        if mount --bind "$_staged" "$_tb" 2>/dev/null; then
            _any_mounted=1
            log_sli "mounted native 3/4-mode ISLA QML bridge on $_tb"
        fi
    done
    rm -f "$_snip" 2>/dev/null || true

    if [ "$_any_mounted" = "1" ] && [ "$_appsetup_running" = "0" ]; then
        printf '1\n' > "$TOPBAR_LIVE_FLAG" 2>/dev/null || true
        smack_open "$TOPBAR_LIVE_FLAG"
    fi
    return 0
}

unmount_sli_topbar() {
    rm -f "$TOPBAR_LIVE_FLAG" 2>/dev/null || true
    for _theme in qml_eco3.0 qml_new2.0 qml_genesis; do
        _tb="/app/share/AppSetup/$_theme/components/mainComponents/Q_Appsetting_TopBar_New.qml"
        if [ -f "$_tb" ] && grep -q 'GEN5W_IONIQ_SLI_BRIDGE_START' "$_tb" 2>/dev/null; then
            umount -l "$_tb" 2>/dev/null || umount "$_tb" 2>/dev/null || true
            log_sli "unmounted native ISLA QML bridge from $_tb"
        fi
        rm -f "$RUNDIR/Q_Appsetting_TopBar_New_${_theme}.qml" 2>/dev/null || true
    done
}

load_session_bus() {
    DBUS_SESSION_BUS_ADDRESS=""
    if [ -f /tmp/session_appmgr.env ]; then
        . /tmp/session_appmgr.env 2>/dev/null || true
    fi
    if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -f /tmp/session_appmgr ]; then
        DBUS_SESSION_BUS_ADDRESS=$(head -n 1 /tmp/session_appmgr 2>/dev/null | tr -d '\r\n')
    fi
    if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
        for _sp in $(pidof ApplicationManager AppSetup AppHomeScreen 2>/dev/null || true); do
            [ -r "/proc/$_sp/environ" ] || continue
            DBUS_SESSION_BUS_ADDRESS=$(tr '\0' '\n' < "/proc/$_sp/environ" 2>/dev/null | sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p' | head -n 1)
            [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] && break
        done
    fi
    [ -n "${DBUS_SESSION_BUS_ADDRESS:-}" ] || return 1
    export DBUS_SESSION_BUS_ADDRESS
    return 0
}

query_ign_status() {
    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        echo 1
        return 0
    fi
    load_session_bus || { echo -1; return 1; }
    command -v dbus-send >/dev/null 2>&1 || { echo -1; return 1; }
    _out=$(dbus-send --session --print-reply --reply-timeout=2000 \
        --dest=com.lge.hyundai.avn.appmanager /Information \
        com.lge.avn.appmanager.info.ask_ign_status 2>/dev/null | awk '/int32/{print $2; exit}')
    case "$_out" in
        0|1) echo "$_out"; return 0 ;;
        *)   echo -1; return 1 ;;
    esac
}

ensure_busctl_stage() {
    [ -x "$BUSCTL_STAGE" ] && return 0
    [ -x /usr/bin/busctl ] || return 1
    mkdir -p "$RUNDIR" 2>/dev/null || return 1
    cp -f /usr/bin/busctl "$BUSCTL_STAGE.tmp" 2>/dev/null || return 1
    chmod 755 "$BUSCTL_STAGE.tmp" 2>/dev/null || true
    smack_open "$RUNDIR" "$BUSCTL_STAGE.tmp"
    mv -f "$BUSCTL_STAGE.tmp" "$BUSCTL_STAGE" 2>/dev/null || return 1
    smack_open "$BUSCTL_STAGE"
    return 0
}

pause_ms() {
    _ms=${1:-120}
    if command -v usleep >/dev/null 2>&1; then
        usleep "${_ms}000" 2>/dev/null && return 0
    fi
    case "$_ms" in
        120) sleep 0.12 2>/dev/null || sleep 1 ;;
        150) sleep 0.15 2>/dev/null || sleep 1 ;;
        450) sleep 0.45 2>/dev/null || sleep 1 ;;
        *)   sleep 1 ;;
    esac
}

detect_usm_can_family() {
    if [ -f "$BASE/sli_3mode" ]; then
        printf '04ae:sli_3mode'
        return 0
    fi
    _ver=""
    for _vf in /app/share/version/* /etc/version.txt; do
        [ -f "$_vf" ] || continue
        _cand=$(head -n 1 "$_vf" 2>/dev/null | tr -d '\r\n ')
        case "$_cand" in
            CE_E.*|CE.*|NE_E.*|NE.*|AX_E.*|AX.*|OS_E.*|SX2*|CV_E.*|CV.*|SG2*|NQ5*|CN7*)
                _ver="$_cand"
                break
                ;;
            ?*)
                [ -z "$_ver" ] && _ver="$_cand"
                ;;
        esac
    done
    case "$_ver" in
        CE_E.*|CE.*)
            # IONIQ 6 uses 3DHigh USM (AppSetup 0x545cc0 -> CAN 0x00C2 d5=0x04 Info / 0x02 Off)
            printf '00c2:%s' "$_ver"
            return 0
            ;;
        NE_E.*|NE.*|AX_E.*|AX.*|OS_E.*|SX2*)
            # IONIQ 5 / Inster / Kona use 3DLow/2D USM (AppSetup 0x539e80 -> CAN 0x0013 d5=0x20)
            printf '0013:%s' "$_ver"
            return 0
            ;;
    esac
    _hint=""
    if [ -f /app/data/vbt/VBTConfig.json ]; then
        _hint=$(grep -i 'Default Device Name' /app/data/vbt/VBTConfig.json 2>/dev/null | head -n 1)
    fi
    for _cf in /run/iap2bt/iap2bt.conf /rw_data/om/b/iap2bt.conf; do
        if [ -f "$_cf" ]; then
            _hint="$_hint $(grep -i '^ssid=' "$_cf" 2>/dev/null | head -n 1)"
        fi
    done
    _hup=$(printf '%s' "$_hint" | tr 'a-z' 'A-Z')
    case "$_hup" in
        *"IONIQ 6"*|*"IONIQ6"*|*"IONIQ-6"*)
            printf '00c2:%s' "${_ver:-IONI6}"
            return 0
            ;;
        *"IONIQ 5"*|*"IONIQ5"*|*"IONIQ-5"*|*"INSTER"*|*"CASPER"*|*"KONA"*)
            printf '0013:%s' "${_ver:-IONI5}"
            return 0
            ;;
    esac
    # Unknown vehicle USM family (require explicit $BASE/sli_3mode for 0x04AE)
    printf 'unknown:%s' "${_ver:-unknown}"
}

prime_usm_initial_request() {
    if ensure_busctl_stage; then
        "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetUSMInitialRequest >/dev/null 2>&1
        _prc=$?
        pause_ms 450
        return "$_prc"
    fi
    return 127
}

apply_sli() {
    _reason=${1:-manual}
    _mode=$(normalize_mode "${2:-$(get_mode)}")
    [ "$_mode" = "off" ] && _mode="can4ae"

    if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        write_sli_json "$_mode" 1 || true
        log_sli "MOCK apply SLI mode=$_mode reason=$_reason -> ok"
        set_last "$_reason"
        echo "ok:$_mode"
        return 0
    fi

    # When manual Test / Star button is pressed and the native AppSetup QML bridge is active in RAM,
    # bump seq in /run/ioniqapp/sli.json BEFORE SetUSMInitialRequest so AppSetup's own 3/4-mode FSM
    # handles both 4-option (`-> Info`) and 3-option (`-> Off`) cars natively!
    _bump=0
    case "$_reason" in
        manual_test|enable) _bump=1 ;;
    esac
    write_sli_json "$_mode" "$_bump" || true

    # Prime AppSetup's m_usmSupportMap, usmSpeedLimit (0x2e0), and usmDASpeedLimitWarningSound (0x202)
    prime_usm_initial_request
    _prime_rc=$?

    if sli_topbar_is_live && [ "$_mode" != "mute2s" ]; then
        log_sli "applied SLI via native AppSetup 3/4-mode QML bridge (mode=$_mode reason=$_reason prime=$_prime_rc)"
        set_last "$_reason"
        echo "ok:$_mode"
        return 0
    fi

    _vr0_rc="-"
    _vr3_rc="-"
    _mute_rc="-"
    if load_session_bus && command -v dbus-send >/dev/null 2>&1; then
        if [ "$_mode" = "mute2s" ]; then
            dbus-send --session --type=signal /Information \
                com.lge.avn.appmanager.info.mute_2s_press >/dev/null 2>&1
            _mute_rc=$?
        else
            dbus-send --session --type=signal /com/lge/avn/appmanager/info \
                com.lge.avn.appmanager.info.vrSetISLA int32:0 >/dev/null 2>&1
            _vr0_rc=$?
            pause_ms 150
            dbus-send --session --type=signal /com/lge/avn/appmanager/info \
                com.lge.avn.appmanager.info.vrSetISLA int32:3 >/dev/null 2>&1
            _vr3_rc=$?
        fi
    fi

    _can_rc="-"
    _can_tag="-"
    if [ "$_mode" = "can4ae" ]; then
        _fam_ver=$(detect_usm_can_family)
        _fam=${_fam_ver%%:*}
        _can_tag="$_fam"
        if [ "$_fam" = "unknown" ] && [ ! -f "$BASE/sli_3mode" ]; then
            log_sli "REFUSED can4ae TX: unknown vehicle USM CAN family ($_fam_ver) and $BASE/sli_3mode not set"
            return 1
        fi
        if ensure_busctl_stage; then
            case "$_fam" in
                00c2)
                    # AppSetup 3DHigh 4-mode ISLA_OptUsm2Sta -> Info (2): 00 c2 08 00 00 00 00 00 04 00 00
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 0 194 8 0 0 0 0 0 4 0 0 >/dev/null 2>&1
                    _rc1=$?
                    pause_ms 120
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 0 194 8 0 0 0 0 0 0 0 0 >/dev/null 2>&1
                    _rc2=$?
                    ;;
                0013)
                    # AppSetup 2D/3DLow 4-mode ISLA_OptUsm2Sta -> Info (2): 00 13 08 00 00 00 00 00 20 00 00
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 0 19 8 0 0 0 0 0 32 0 0 >/dev/null 2>&1
                    _rc1=$?
                    pause_ms 120
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 0 19 8 0 0 0 0 0 0 0 0 >/dev/null 2>&1
                    _rc2=$?
                    ;;
                04ae)
                    # AppSetup 3DHigh 3-mode ISLA_OptUsmSta -> Off (3, raw=1): 04 ae 08 00 02 08 20 00 00 00 01
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 4 174 8 0 2 8 32 0 0 0 1 >/dev/null 2>&1
                    _rc1=$?
                    pause_ms 120
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 4 174 8 0 2 8 32 0 0 0 0 >/dev/null 2>&1
                    _rc2=$?
                    ;;
                *)
                    log_sli "REFUSED can4ae TX: unsupported vehicle USM CAN family ($_fam_ver)"
                    return 1
                    ;;
            esac
            _can_rc="${_rc1}/${_rc2}"
        else
            _can_rc="no_busctl"
        fi
    fi

    log_sli "applied SLI mode=$_mode reason=$_reason prime=$_prime_rc vr0=$_vr0_rc vr3=$_vr3_rc mute2s=$_mute_rc can($_can_tag)=$_can_rc"
    set_last "$_reason"
    echo "ok:$_mode"
    return 0
}

start_watcher() {
    mount_sli_topbar
    is_running && return 0
    if command -v setsid >/dev/null 2>&1; then
        setsid /bin/sh "$0" watch </dev/null >/dev/null 2>&1 &
    else
        nohup /bin/sh "$0" watch </dev/null >/dev/null 2>&1 &
    fi
}

stop_watcher() {
    if [ -f "$PGF" ]; then
        _p=$(cat "$PGF" 2>/dev/null || echo "")
        [ -n "$_p" ] && is_running && { kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true; }
        rm -f "$PGF" 2>/dev/null || true
    fi
}

case "${1:-state}" in
    oem|mute2s|can4ae|can)
        _nm=$(normalize_mode "$1")
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_nm" > "$FLAG"
        chmod 644 "$FLAG" 2>/dev/null || true
        smack_open "$FLAG"
        write_sli_json "$_nm" 0 || true
        if [ "$_nm" = "mute2s" ]; then
            unmount_sli_topbar
        else
            mount_sli_topbar
        fi
        sync 2>/dev/null || true
        start_watcher
        log_sli "mode set to: $_nm"
        if [ "$(query_ign_status)" = "1" ] && [ "$_nm" != "mute2s" ]; then
            apply_sli "enable" "$_nm" >/dev/null 2>&1 || true
        fi
        echo "$_nm"
        ;;
    off)
        rm -f "$FLAG" 2>/dev/null || true
        write_sli_json "off" 0 || true
        stop_watcher
        unmount_sli_topbar
        rm -f "$BUSCTL_STAGE" 2>/dev/null || true
        sync 2>/dev/null || true
        log_sli "mode set to: off (watcher stopped, overlay unmounted)"
        echo "off"
        ;;
    stop)
        write_sli_json "off" 0 || true
        stop_watcher
        unmount_sli_topbar
        rm -f "$BUSCTL_STAGE" 2>/dev/null || true
        ;;
    state)
        get_mode
        ;;
    watcher_state)
        is_running && echo "running" || echo "stopped"
        ;;
    last_event)
        if [ -f "$LASTF" ]; then
            head -n 1 "$LASTF" 2>/dev/null | tr -d '\r\n'
        else
            printf 'none'
        fi
        echo ""
        ;;
    trigger)
        _force=0
        _arg_mode=""
        shift
        for _a in "$@"; do
            case "$_a" in
                --force) _force=1 ;;
                *) [ -z "$_arg_mode" ] && _arg_mode="$_a" ;;
            esac
        done
        _cfg_mode=$(get_mode)
        if [ "$_cfg_mode" = "off" ] && [ "$_force" != "1" ]; then
            log_sli "trigger refused: SLI mode is off (pass --force to override)"
            echo "off"
            exit 0
        fi
        _tm=$(normalize_mode "${_arg_mode:-$_cfg_mode}")
        [ "$_tm" = "off" ] && _tm="can4ae"
        apply_sli "manual_test" "$_tm"
        ;;
    restart)
        stop_watcher
        _rm=$(get_mode)
        if [ "$_rm" != "off" ]; then
            write_sli_json "$_rm" 0 || true
            start_watcher
        else
            unmount_sli_topbar
        fi
        ;;
    watch)
        is_running && exit 0
        echo $$ > "$PGF"
        smack_open "$PGF"
        trap 'rm -f "$PGF"; kill 0 2>/dev/null || true; exit 0' TERM INT
        log_sli "==== SLI ignition watcher started (mode=$(get_mode), topbar_live=$(sli_topbar_is_live && echo 1 || echo 0), can_family=$(detect_usm_can_family)) ===="

        if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
            apply_sli "mock_boot" "$(get_mode)" >/dev/null 2>&1 || true
            while [ "$(get_mode)" != "off" ]; do sleep 10; done
            rm -f "$PGF" 2>/dev/null || true
            exit 0
        fi

        _w=0
        while [ "$_w" -lt 75 ]; do
            if load_session_bus && pidof ApplicationManager >/dev/null 2>&1 && pidof AppSetup >/dev/null 2>&1 && pidof AppHomeScreen >/dev/null 2>&1; then
                break
            fi
            sleep 1
            _w=$((_w + 1))
        done

        _last_ign=$(query_ign_status)
        if [ "$_last_ign" = "1" ] && [ "$(get_mode)" != "off" ]; then
            (
                sleep 7
                _cm=$(get_mode)
                if [ "$_cm" != "off" ] && [ "$(query_ign_status)" = "1" ]; then
                    apply_sli "boot_ign_on" "$_cm" >/dev/null 2>&1 || true
                fi
                sleep 14
                _cm2=$(get_mode)
                if ! sli_topbar_is_live && { [ "$_cm2" = "oem" ] || [ "$_cm2" = "can4ae" ]; }; then
                    if [ "$(query_ign_status)" = "1" ]; then
                        apply_sli "boot_confirm" "$_cm2" >/dev/null 2>&1 || true
                    fi
                fi
            ) </dev/null >/dev/null 2>&1 &
        fi

        if ! command -v dbus-monitor >/dev/null 2>&1; then
            log_sli "WARN: dbus-monitor unavailable - falling back to lightweight 5s ign_status edge check"
            while [ "$(get_mode)" != "off" ]; do
                _cur=$(query_ign_status)
                if [ "$_cur" = "1" ] && [ "$_last_ign" != "1" ]; then
                    _last_ign=1
                    (
                        sleep 6
                        _cm=$(get_mode)
                        [ "$_cm" != "off" ] && [ "$(query_ign_status)" = "1" ] && apply_sli "ign_on" "$_cm" >/dev/null 2>&1 || true
                    ) </dev/null >/dev/null 2>&1 &
                elif [ "$_cur" = "0" ]; then
                    _last_ign=0
                fi
                sleep 5
            done
            rm -f "$PGF" 2>/dev/null || true
            exit 0
        fi

        while [ "$(get_mode)" != "off" ]; do
            if ! load_session_bus; then
                sleep 3
                continue
            fi
            _stf="$RUNDIR/sli.ign.$$"
            printf '%s\n' "${_last_ign:-0}" > "$_stf" 2>/dev/null || true
            dbus-monitor --session "type='signal',interface='com.lge.avn.appmanager.info',member='ign_status'" 2>>"$LOG" |
            while read -r _t1 _t2 _rest; do
                case "$_t1" in
                    signal)
                        case "$_t2 $_rest" in
                            *member=ign_status*) _expect=1 ;;
                            *) _expect=0 ;;
                        esac
                        ;;
                    int32)
                        [ "${_expect:-0}" = "1" ] || continue
                        _expect=0
                        _prev=$(cat "$_stf" 2>/dev/null || echo 0)
                        if [ "$_t2" = "1" ] && [ "$_prev" != "1" ]; then
                            printf '1\n' > "$_stf" 2>/dev/null || true
                            log_sli "ign_status transition 0 -> 1 detected; scheduling SLI in 6s"
                            (
                                sleep 6
                                _cm=$(get_mode)
                                if [ "$_cm" != "off" ] && [ "$(query_ign_status)" = "1" ]; then
                                    apply_sli "ign_on" "$_cm" >/dev/null 2>&1 || true
                                fi
                            ) </dev/null >/dev/null 2>&1 &
                        elif [ "$_t2" = "0" ]; then
                            printf '0\n' > "$_stf" 2>/dev/null || true
                            log_sli "ign_status -> 0 (armed for next ignition ON)"
                        fi
                        ;;
                esac
            done
            _last_ign=$(cat "$_stf" 2>/dev/null || echo 0)
            rm -f "$_stf" 2>/dev/null || true
            [ "$(get_mode)" != "off" ] && sleep 3
        done

        rm -f "$PGF" 2>/dev/null || true
        log_sli "watcher ended"
        ;;
    *)
        echo "Usage: $0 {off|oem|mute2s|can4ae|can|state|watcher_state|last_event|trigger|watch|restart|stop}" >&2
        exit 2
        ;;
esac
