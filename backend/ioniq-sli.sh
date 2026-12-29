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
# Usage: ioniq-sli.sh {off|oem|mute2s|can4ae|can|3mode_on|3mode_off|state|watcher_state|last_event|trigger|faw_on|faw_off|faw_state|faw_last_event|faw_trigger|lka_config|lka_state|lka_last_event|lka_trigger|hud_config|hud_apply|hud_state|hud_last_event|hud_trigger|watch|restart|stop}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
LOGDIR="$BASE/logs"
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
mkdir -p "$LOGDIR" "$RUNDIR" 2>/dev/null || { LOGDIR=/tmp; RUNDIR=/tmp; }

APPSETUP_SHARE=${IONIQAPP_APPSETUP_SHARE:-/app/share/AppSetup}
VER_DIR=${IONIQAPP_VER_DIR:-/app/share/version}
ETC_VER=${IONIQAPP_ETC_VER:-/etc/version.txt}
BUSCTL_BIN=${IONIQAPP_BUSCTL_BIN:-/usr/bin/busctl}
MOUNT_CMD=${IONIQAPP_MOUNT_CMD:-mount}
UMOUNT_CMD=${IONIQAPP_UMOUNT_CMD:-umount}
MOUNTS_FILE=${IONIQAPP_MOUNTS_FILE:-/proc/mounts}
GUI_THEME_NIGHT_FILE=${IONIQAPP_GUI_THEME_NIGHT_FILE:-/tmp/GUI_THEME_NIGHT}
GUI_THEME_DAY_FILE=${IONIQAPP_GUI_THEME_DAY_FILE:-/tmp/GUI_THEME_DAY}

LOG="$LOGDIR/sli.log"
FLAG="$BASE/sli_mode"
FAW_FLAG="$BASE/faw_off"
LKA_MODE_FLAG="$BASE/lka_mode"
HUD_MODE_FLAG="$BASE/hud_mode"
HUD_OFFSET_FLAG="$BASE/hud_offset"
HUD_DAY_FLAG="$BASE/hud_day"
HUD_NIGHT_FLAG="$BASE/hud_night"
PGF="$RUNDIR/sli.pgid"
LASTF="$RUNDIR/sli.last"
FAW_LASTF="$RUNDIR/faw.last"
LKA_LASTF="$RUNDIR/lka.last"
HUD_LASTF="$RUNDIR/hud.last"
BUSCTL_STAGE="$RUNDIR/AppHomeScreen"
SLI_JSON="$RUNDIR/sli.json"
SLI_SEQF="$RUNDIR/sli.seq"
FAW_SEQF="$RUNDIR/faw.seq"
LKA_SEQF="$RUNDIR/lka.seq"
HUD_SEQF="$RUNDIR/hud.seq"
TOPBAR_LIVE_FLAG="$RUNDIR/sli.topbar_live"
SLI_BOOT_FLAG="$RUNDIR/sli.boot"
LKA_BOOT_FLAG="$RUNDIR/lka.boot"
HUD_BOOT_FLAG="$RUNDIR/hud.boot"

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

set_faw_last() {
    _stamp="$(date '+%H:%M:%S' 2>/dev/null || echo now) ($1)"
    printf '%s\n' "$_stamp" > "$FAW_LASTF.tmp" 2>/dev/null && mv -f "$FAW_LASTF.tmp" "$FAW_LASTF" 2>/dev/null || true
    chmod 644 "$FAW_LASTF" 2>/dev/null || true
    smack_open "$FAW_LASTF"
}

set_lka_last() {
    _stamp="$(date '+%H:%M:%S' 2>/dev/null || echo now) ($1)"
    printf '%s\n' "$_stamp" > "$LKA_LASTF.tmp" 2>/dev/null && mv -f "$LKA_LASTF.tmp" "$LKA_LASTF" 2>/dev/null || true
    chmod 644 "$LKA_LASTF" 2>/dev/null || true
    smack_open "$LKA_LASTF"
}

set_hud_last() {
    _stamp="$(date '+%H:%M:%S' 2>/dev/null || echo now) ($1)"
    printf '%s\n' "$_stamp" > "$HUD_LASTF.tmp" 2>/dev/null && mv -f "$HUD_LASTF.tmp" "$HUD_LASTF" 2>/dev/null || true
    chmod 644 "$HUD_LASTF" 2>/dev/null || true
    smack_open "$HUD_LASTF"
}

faw_enabled() {
    [ -f "$FAW_FLAG" ]
}

get_faw_state() {
    faw_enabled && echo "on" || echo "off"
}

normalize_lka_mode() {
    case "${1:-off}" in
        warn)    echo "warn" ;;
        disable) echo "disable" ;;
        *)       echo "off" ;;
    esac
}

get_lka_mode() {
    [ -f "$LKA_MODE_FLAG" ] || { echo "off"; return; }
    _lm=$(tr -d '\r\n ' < "$LKA_MODE_FLAG" 2>/dev/null)
    normalize_lka_mode "$_lm"
}

lka_enabled() {
    [ "$(get_lka_mode)" != "off" ]
}

normalize_hud_mode() {
    case "${1:-off}" in
        cluster)  echo "cluster" ;;
        daynight) echo "daynight" ;;
        *)        echo "off" ;;
    esac
}

get_hud_mode() {
    [ -f "$HUD_MODE_FLAG" ] || { echo "off"; return; }
    _hm=$(tr -d '\r\n ' < "$HUD_MODE_FLAG" 2>/dev/null)
    normalize_hud_mode "$_hm"
}

normalize_hud_offset() {
    _ho=$(printf '%s' "${1:-0}" | tr -d '\r\n +')
    case "$_ho" in
        ''|'-'|*[!0-9-]*) echo 0; return ;;
        -*[-]*) echo 0; return ;;
        *[0-9]-*) echo 0; return ;;
    esac
    [ "$_ho" -lt -5 ] && _ho=-5
    [ "$_ho" -gt 5 ] && _ho=5
    echo "$_ho"
}

get_hud_offset() {
    [ -f "$HUD_OFFSET_FLAG" ] || { echo 0; return; }
    normalize_hud_offset "$(cat "$HUD_OFFSET_FLAG" 2>/dev/null)"
}

normalize_hud_level() {
    _hl=$(printf '%s' "${1:-}" | tr -d '\r\n ')
    _hd=${2:-16}
    case "$_hl" in
        ''|*[!0-9]*) echo "$_hd"; return ;;
    esac
    [ "$_hl" -lt 1 ] && _hl=1
    [ "$_hl" -gt 20 ] && _hl=20
    echo "$_hl"
}

get_hud_day() {
    [ -f "$HUD_DAY_FLAG" ] || { echo 16; return; }
    normalize_hud_level "$(cat "$HUD_DAY_FLAG" 2>/dev/null)" 16
}

get_hud_night() {
    [ -f "$HUD_NIGHT_FLAG" ] || { echo 6; return; }
    normalize_hud_level "$(cat "$HUD_NIGHT_FLAG" 2>/dev/null)" 6
}

hud_enabled() {
    [ "$(get_hud_mode)" != "off" ]
}

topbar_needed() {
    case "$(get_mode)" in
        oem|can4ae) return 0 ;;
    esac
    faw_enabled && return 0
    lka_enabled && return 0
    hud_enabled && return 0
    return 1
}

watcher_needed() {
    [ "$(get_mode)" != "off" ] && return 0
    faw_enabled && return 0
    lka_enabled && return 0
    hud_enabled && return 0
    return 1
}

is_running() {
    [ -f "$PGF" ] || return 1
    _p=$(cat "$PGF" 2>/dev/null || echo "")
    case "$_p" in ''|*[!0-9]*) return 1 ;; esac
    kill -0 "$_p" 2>/dev/null || return 1
    if [ -r "/proc/$_p/cmdline" ]; then
        tr '\0' ' ' < "/proc/$_p/cmdline" 2>/dev/null | grep -q 'ioniq-sli' || return 1
    fi
    return 0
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

next_faw_seq() {
    _s=0
    if [ -f "$FAW_SEQF" ]; then
        _s=$(tr -d '\r\n ' < "$FAW_SEQF" 2>/dev/null || echo 0)
    fi
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    if [ "${1:-0}" = "1" ]; then
        _s=$((_s + 1))
        printf '%s\n' "$_s" > "$FAW_SEQF" 2>/dev/null || true
        smack_open "$FAW_SEQF"
    fi
    echo "$_s"
}

next_hud_seq() {
    _s=0
    if [ -f "$HUD_SEQF" ]; then
        _s=$(tr -d '\r\n ' < "$HUD_SEQF" 2>/dev/null || echo 0)
    fi
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    if [ "${1:-0}" = "1" ]; then
        _s=$((_s + 1))
        printf '%s\n' "$_s" > "$HUD_SEQF" 2>/dev/null || true
        smack_open "$HUD_SEQF"
    fi
    echo "$_s"
}

next_lka_seq() {
    _s=0
    if [ -f "$LKA_SEQF" ]; then
        _s=$(tr -d '\r\n ' < "$LKA_SEQF" 2>/dev/null || echo 0)
    fi
    case "$_s" in ''|*[!0-9]*) _s=0 ;; esac
    if [ "${1:-0}" = "1" ]; then
        _s=$((_s + 1))
        printf '%s\n' "$_s" > "$LKA_SEQF" 2>/dev/null || true
        smack_open "$LKA_SEQF"
    fi
    echo "$_s"
}

write_sli_json() {
    _jm=$(normalize_mode "${1:-$(get_mode)}")
    _jbump=${2:-0}
    _fbump=${3:-0}
    _hbump=${4:-0}
    _lbump=${5:-0}
    _jseq=$(next_seq "$_jbump")
    _fseq=$(next_faw_seq "$_fbump")
    _hseq=$(next_hud_seq "$_hbump")
    _lseq=$(next_lka_seq "$_lbump")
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
    if faw_enabled; then
        _jfaw="true"
    else
        _jfaw="false"
    fi
    _jlmode=$(get_lka_mode)
    _jhmode=$(get_hud_mode)
    _jhoff=$(get_hud_offset)
    _jhday=$(get_hud_day)
    _jhnight=$(get_hud_night)
    _jtmp="$RUNDIR/.sli.json.tmp"
    printf '{"target":"%s","mode":"%s","fallback_off_on_3mode":%s,"settle_ms":1500,"max_retries":3,"retry_interval_ms":2500,"seq":%s,"faw_off":%s,"faw_seq":%s,"lka_mode":"%s","lka_seq":%s,"hud_mode":"%s","hud_offset":%s,"hud_day":%s,"hud_night":%s,"hud_seq":%s}\n' \
        "$_jtarget" "$_jm" "$_jfb" "$_jseq" "$_jfaw" "$_fseq" "$_jlmode" "$_lseq" "$_jhmode" "$_jhoff" "$_jhday" "$_jhnight" "$_hseq" > "$_jtmp" 2>/dev/null || return 1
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
    /* sli_bridge_v4 */
    Item {
        id: ioniqSliBridge
        visible: false

        property string cfgPath: "file:///run/ioniqapp/sli.json"
        property string cfgTarget: "auto"
        property bool cfgFallbackOffOn3Mode: true
        property int cfgSettleMs: 1500
        property int cfgMaxRetries: 3
        property int cfgRetryIntervalMs: 2500
        property int lastHandledSeq: 0
        property bool configLoaded: false

        property string fsmState: "WAIT_FEEDBACK"
        property string skipReason: ""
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
            ioniqSliReadyTimer.stop()
        }

        function disarm(newState, reason) {
            stopTimers()
            fsmState = newState
            skipReason = (newState === "DONE_SKIPPED") ? reason : ""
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
                xhr.open("GET", cfgPath, true)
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
                ioniqSliReadyTimer.stop()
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
                // Cold boot populates listModelUsmDriveAssistSpeedLimit item-by-item; wait up to 8s before skipping
                if ((isOptionReady(0) || isOptionReady(1) || isOptionReady(3)) && !ioniqSliReadyTimer.running) {
                    ioniqSliReadyTimer.restart()
                }
                return
            }
            ioniqSliReadyTimer.stop()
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

        // IONIQ Tools may have switched this off since the config was read
        function writeIfStillOn() {
            loadConfig(function() { performWrite() })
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

            ioniqSliRetryTimer.interval = cfgRetryIntervalMs
            ioniqSliRetryTimer.restart()
        }

        Timer {
            id: ioniqSliReadyTimer
            interval: 8000
            repeat: false
            running: false
            onTriggered: {
                if (ioniqSliBridge.fsmState === "WAIT_FEEDBACK" || ioniqSliBridge.fsmState === "IGN_REARM_WAIT") {
                    if (ioniqSliBridge.resolveDesiredTarget() === -2) {
                        ioniqSliBridge.disarm("DONE_SKIPPED", "target_option_unavailable")
                    }
                }
            }
        }

        Timer {
            id: ioniqSliSettleTimer
            interval: 1500
            repeat: false
            running: false
            onTriggered: ioniqSliBridge.writeIfStillOn()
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
                ioniqSliBridge.writeIfStillOn()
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

        function tryRearmIfSkipped(sourceTag) {
            if (fsmState === "DONE_SKIPPED" && skipReason === "target_option_unavailable" &&
                cfgTarget !== "disabled" && resolveDesiredTarget() >= 0) {
                stopTimers()
                attempts = 0
                activeTargetVal = -1
                skipReason = ""
                fsmState = "WAIT_FEEDBACK"
                evaluate(sourceTag)
                return true
            }
            return false
        }

        Connections {
            target: modelUsm
            onUsmSpeedLimitChanged: {
                if (ioniqSliBridge.tryRearmIfSkipped("usmSpeedLimitChanged")) return
                ioniqSliBridge.evaluate("usmSpeedLimitChanged")
            }
            onListModelUsmDriveAssistSpeedLimitChanged: {
                if (ioniqSliBridge.tryRearmIfSkipped("listModelChanged")) return
                if (ioniqSliBridge.fsmState === "DONE_CONFIRMED" || ioniqSliBridge.fsmState === "DONE_SKIPPED") {
                    ioniqSliBridge.loadConfig(function(manualBump) {
                        if (manualBump && ioniqSliBridge.cfgTarget !== "disabled") {
                            ioniqSliBridge.stopTimers()
                            ioniqSliBridge.attempts = 0
                            ioniqSliBridge.activeTargetVal = -1
                            ioniqSliBridge.skipReason = ""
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
                    ioniqSliBridge.skipReason = ""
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

    Item {
        id: ioniqFawBridge
        visible: false

        property string cfgPath: "file:///run/ioniqapp/sli.json"
        property bool cfgFawOff: false
        property int cfgSettleMs: 1500
        property int cfgMaxRetries: 3
        property int cfgRetryIntervalMs: 2500
        property int lastHandledSeq: 0
        property bool configLoaded: false

        property string fsmState: "WAIT_FEEDBACK"
        property int attempts: 0
        property bool sawIgnOff: false
        property bool lastIgnOn: false

        function logMsg(msg) {
            console.log("[ioniq_faw] " + msg)
        }

        function fawEnumIdx() {
            if (typeof AppSetting_Enum !== "undefined" &&
                typeof AppSetting_Enum.E_DA_DAW_GAZE_ON_THE_ROAD_WARING === "number") {
                return AppSetting_Enum.E_DA_DAW_GAZE_ON_THE_ROAD_WARING
            }
            return 2
        }

        function fawItemState() {
            if (typeof modelUsm === "undefined" || modelUsm === null) return "unknown"
            var list = modelUsm.listModelUsmDriveAssistDAW
            if (!list || typeof list.length === "undefined") return "unknown"
            var wantedIdx = fawEnumIdx()
            for (var i = 0; i < list.length; i++) {
                var item = list[i]
                if (item && item.idx === wantedIdx) {
                    if (!item.itemVisible) return "hidden"
                    if (!item.itemEnabled) return "disabled"
                    return "ready"
                }
            }
            return list.length > 0 ? "hidden" : "unknown"
        }

        function stopTimers() {
            ioniqFawSettleTimer.stop()
            ioniqFawRetryTimer.stop()
            ioniqFawIgnWindowTimer.stop()
        }

        function disarm(newState, reason) {
            stopTimers()
            fsmState = newState
            logMsg("disarmed state=" + newState + " reason=" + reason +
                   " cur=" + (typeof modelUsm !== "undefined" && modelUsm ? modelUsm.usmGazeOnTheRoadWarning : "?") +
                   " attempts=" + attempts)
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
                            if (typeof cfg.faw_off === "boolean") cfgFawOff = cfg.faw_off
                            if (typeof cfg.settle_ms === "number" && cfg.settle_ms >= 200) cfgSettleMs = cfg.settle_ms
                            if (typeof cfg.max_retries === "number" && cfg.max_retries >= 1 && cfg.max_retries <= 5) cfgMaxRetries = cfg.max_retries
                            if (typeof cfg.retry_interval_ms === "number" && cfg.retry_interval_ms >= 1500) cfgRetryIntervalMs = cfg.retry_interval_ms
                            if (typeof cfg.faw_seq === "number") newSeq = cfg.faw_seq
                        } catch (pe) {}
                    }
                    var manualBump = (configLoaded && newSeq > lastHandledSeq)
                    lastHandledSeq = newSeq
                    configLoaded = true
                    if (onDone) onDone(manualBump)
                }
                xhr.open("GET", cfgPath, true)
                xhr.send()
            } catch (e) {
                configLoaded = true
                if (onDone) onDone(false)
            }
        }

        function evaluate(sourceTag) {
            if (!configLoaded) return
            if (fsmState === "DONE_CONFIRMED" || fsmState === "DONE_SKIPPED") return
            if (!cfgFawOff) {
                disarm("DONE_SKIPPED", "config_disabled")
                return
            }
            if (typeof modelUsm === "undefined" || modelUsm === null) return

            var st = fawItemState()
            if (st === "hidden") {
                // Before SetUSMInitialRequest / 0x02E7 arrives at boot, DAW items can start hidden.
                if (sourceTag === "init") return
                disarm("DONE_SKIPPED", "faw_unequipped")
                return
            }
            if (st !== "ready") {
                if (fsmState === "SETTLING") {
                    ioniqFawSettleTimer.stop()
                    fsmState = "WAIT_FEEDBACK"
                }
                return
            }

            if (modelUsm.usmGazeOnTheRoadWarning === false) {
                // Unlike usmSpeedLimit (-1), usmGazeOnTheRoadWarning is a bool defaulting to false
                // before CAN 0x02E7 arrives. Only confirm OFF when usmGazeOnTheRoadWarningChanged
                // actually fired (or after we wrote false in APPLYING), never on init/listModelChanged.
                if (fsmState === "IGN_REARM_WAIT") return
                if (sourceTag === "usmGazeOnTheRoadWarningChanged" || fsmState === "APPLYING") {
                    disarm("DONE_CONFIRMED", "confirmed_via_" + sourceTag)
                }
                return
            }

            if (fsmState === "WAIT_FEEDBACK" || fsmState === "IGN_REARM_WAIT") {
                ioniqFawIgnWindowTimer.stop()
                fsmState = "SETTLING"
                ioniqFawSettleTimer.interval = (sourceTag === "manualSeq") ? 200 : cfgSettleMs
                ioniqFawSettleTimer.restart()
                logMsg("armed settle src=" + sourceTag + " cur=true -> false")
            }
        }

        // IONIQ Tools may have switched this off since the config was read
        function writeIfStillOn() {
            loadConfig(function() { performWrite() })
        }

        function performWrite() {
            if (fsmState !== "SETTLING" && fsmState !== "APPLYING") return
            if (!cfgFawOff) {
                disarm("DONE_SKIPPED", "config_disabled")
                return
            }
            if (typeof modelUsm === "undefined" || modelUsm === null) return

            var st = fawItemState()
            if (st === "hidden") {
                disarm("DONE_SKIPPED", "faw_unequipped")
                return
            }
            if (st !== "ready") {
                fsmState = "WAIT_FEEDBACK"
                return
            }

            if (modelUsm.usmGazeOnTheRoadWarning === false) {
                disarm("DONE_CONFIRMED", "already_off_before_write")
                return
            }

            if (typeof modelUsm.isSettingTimerRunning === "function" && modelUsm.isSettingTimerRunning()) {
                if (attempts < cfgMaxRetries) {
                    ioniqFawRetryTimer.interval = 600
                    ioniqFawRetryTimer.restart()
                }
                return
            }

            if (attempts >= cfgMaxRetries) {
                disarm("DONE_SKIPPED", "max_retries_exhausted")
                return
            }

            attempts++
            fsmState = "APPLYING"
            logMsg("writing modelUsm.usmGazeOnTheRoadWarning=false (attempt " + attempts + "/" + cfgMaxRetries + ")")
            modelUsm.usmGazeOnTheRoadWarning = false

            ioniqFawRetryTimer.interval = cfgRetryIntervalMs
            ioniqFawRetryTimer.restart()
        }

        Timer {
            id: ioniqFawSettleTimer
            interval: 1500
            repeat: false
            running: false
            onTriggered: ioniqFawBridge.writeIfStillOn()
        }

        Timer {
            id: ioniqFawRetryTimer
            interval: 2500
            repeat: false
            running: false
            onTriggered: {
                if (ioniqFawBridge.fsmState !== "APPLYING" && ioniqFawBridge.fsmState !== "SETTLING") return
                if (typeof modelUsm !== "undefined" && modelUsm !== null &&
                    modelUsm.usmGazeOnTheRoadWarning === false) {
                    ioniqFawBridge.disarm("DONE_CONFIRMED", "confirmed_at_retry_check")
                    return
                }
                if (ioniqFawBridge.attempts >= ioniqFawBridge.cfgMaxRetries) {
                    ioniqFawBridge.disarm("DONE_SKIPPED", "no_feedback_after_max_retries")
                    return
                }
                ioniqFawBridge.writeIfStillOn()
            }
        }

        Timer {
            id: ioniqFawIgnWindowTimer
            interval: 20000
            repeat: false
            running: false
            onTriggered: {
                if (ioniqFawBridge.fsmState === "IGN_REARM_WAIT") {
                    ioniqFawBridge.disarm("DONE_CONFIRMED", "ign_window_elapsed_already_off")
                }
            }
        }

        function checkManualOrEvaluate(sourceTag) {
            if (fsmState === "DONE_CONFIRMED" || fsmState === "DONE_SKIPPED") {
                loadConfig(function(manualBump) {
                    if (manualBump && cfgFawOff) {
                        stopTimers()
                        attempts = 0
                        fsmState = "WAIT_FEEDBACK"
                        evaluate("manualSeq")
                    }
                })
                return
            }
            evaluate(sourceTag)
        }

        Connections {
            target: modelUsm
            onUsmGazeOnTheRoadWarningChanged: {
                ioniqFawBridge.checkManualOrEvaluate("usmGazeOnTheRoadWarningChanged")
            }
            onListModelUsmDriveAssistDAWChanged: {
                ioniqFawBridge.checkManualOrEvaluate("listModelChanged")
            }
            onIgnOnChanged: {
                if (typeof modelUsm === "undefined" || modelUsm === null) return
                var nowIgn = !!modelUsm.ignOn
                if (nowIgn === ioniqFawBridge.lastIgnOn) return
                ioniqFawBridge.lastIgnOn = nowIgn
                if (!nowIgn) {
                    ioniqFawBridge.sawIgnOff = true
                    ioniqFawBridge.stopTimers()
                } else if (ioniqFawBridge.sawIgnOff) {
                    ioniqFawBridge.sawIgnOff = false
                    ioniqFawBridge.stopTimers()
                    ioniqFawBridge.attempts = 0
                    ioniqFawBridge.fsmState = "IGN_REARM_WAIT"
                    ioniqFawBridge.loadConfig(function() {
                        if (ioniqFawBridge.fsmState === "IGN_REARM_WAIT") {
                            ioniqFawIgnWindowTimer.restart()
                            ioniqFawBridge.evaluate("ignOn")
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

    Item {
        id: ioniqHudBridge
        visible: false

        property string cfgPath: "file:///run/ioniqapp/sli.json"
        property string cfgHudMode: "off"
        property int cfgHudOffset: 0
        property int cfgHudDay: 16
        property int cfgHudNight: 6
        property int lastHandledSeq: 0
        property bool configLoaded: false

        property string pendingReason: ""
        property int busyRetries: 0
        property int bootRetries: 0
        property bool lastIgnOn: false

        function logMsg(msg) {
            console.log("[ioniq_hud] " + msg)
        }

        function hudEnumIdx() {
            if (typeof AppSetting_Enum !== "undefined" &&
                typeof AppSetting_Enum.E_USM_SIG_CF_Hud_Brightness === "number") {
                return AppSetting_Enum.E_USM_SIG_CF_Hud_Brightness
            }
            return 261
        }

        function isHudEquipped() {
            if (typeof modelUsm === "undefined" || modelUsm === null) return false
            if (typeof modelUsm._RUNTIME_MENU_VISIBLE === "function") {
                return !!modelUsm._RUNTIME_MENU_VISIBLE(hudEnumIdx())
            }
            return (typeof modelUsm.usmDispCtrlBrightness === "number")
        }

        function clampLevel(v) {
            if (v < 1) return 1
            if (v > 20) return 20
            return v
        }

        function computeTarget() {
            if (cfgHudMode === "cluster") {
                if (typeof AppSettingModel === "undefined" || !AppSettingModel || !AppSettingModel.modelDisplay) {
                    return -1
                }
                var lv = AppSettingModel.modelDisplay.clusterIlluminationLv
                if (typeof lv !== "number" || lv < 1 || lv > 20) return -1
                return clampLevel(lv + cfgHudOffset)
            }
            if (cfgHudMode === "daynight") {
                var isNight = null
                if (typeof AppSettingModel !== "undefined" && AppSettingModel) {
                    if (AppSettingModel.modelDisplay &&
                        typeof AppSettingModel.modelDisplay.lightSensordayNightMode === "number") {
                        var lsm = AppSettingModel.modelDisplay.lightSensordayNightMode
                        if (lsm === 2) isNight = true
                        else if (lsm === 1) isNight = false
                    }
                    if (isNight === null && typeof AppSettingModel.dayNightMode === "number") {
                        isNight = (AppSettingModel.dayNightMode === 0)
                    }
                }
                if (isNight === null) return -1
                return clampLevel(isNight ? cfgHudNight : cfgHudDay)
            }
            return -1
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
                            if (typeof cfg.hud_mode === "string") cfgHudMode = cfg.hud_mode
                            if (typeof cfg.hud_offset === "number") cfgHudOffset = cfg.hud_offset
                            if (typeof cfg.hud_day === "number") cfgHudDay = clampLevel(cfg.hud_day)
                            if (typeof cfg.hud_night === "number") cfgHudNight = clampLevel(cfg.hud_night)
                            if (typeof cfg.hud_seq === "number") newSeq = cfg.hud_seq
                        } catch (pe) {}
                    }
                    var manualBump = (configLoaded && newSeq > lastHandledSeq)
                    lastHandledSeq = newSeq
                    configLoaded = true
                    if (onDone) onDone(manualBump)
                }
                xhr.open("GET", cfgPath, true)
                xhr.send()
            } catch (e) {
                configLoaded = true
                if (onDone) onDone(false)
            }
        }

        function scheduleApply(reason, delayMs) {
            pendingReason = reason
            busyRetries = 0
            ioniqHudDebounceTimer.interval = (typeof delayMs === "number" && delayMs > 0) ? delayMs : 250
            ioniqHudDebounceTimer.restart()
        }

        function performApply() {
            if (cfgHudMode === "off") return
            if (typeof modelUsm === "undefined" || modelUsm === null) return
            if (!isHudEquipped()) {
                if (pendingReason === "init" && bootRetries < 1) {
                    bootRetries++
                    ioniqHudDebounceTimer.interval = 2000
                    ioniqHudDebounceTimer.restart()
                }
                return
            }

            var target = computeTarget()
            if (target < 1 || target > 20) return

            if (typeof modelUsm.usmDispCtrlBrightness === "number" &&
                modelUsm.usmDispCtrlBrightness === target) {
                return
            }

            if (typeof modelUsm.isSettingTimerRunning === "function" && modelUsm.isSettingTimerRunning()) {
                if (busyRetries < 3) {
                    busyRetries++
                    ioniqHudDebounceTimer.interval = 600
                    ioniqHudDebounceTimer.restart()
                }
                return
            }

            busyRetries = 0
            logMsg("writing modelUsm.usmDispCtrlBrightness=" + target +
                   " (was " + modelUsm.usmDispCtrlBrightness +
                   ", mode=" + cfgHudMode + ", reason=" + pendingReason + ")")
            modelUsm.usmDispCtrlBrightness = target
        }

        function checkManualBump(sourceTag) {
            loadConfig(function(manualBump) {
                if (manualBump && cfgHudMode !== "off") {
                    scheduleApply("manualSeq_" + sourceTag, 150)
                }
            })
        }

        Timer {
            id: ioniqHudDebounceTimer
            interval: 250
            repeat: false
            running: false
            onTriggered: ioniqHudBridge.loadConfig(function() { ioniqHudBridge.performApply() })
        }

        Connections {
            target: (typeof AppSettingModel !== "undefined" && AppSettingModel && AppSettingModel.modelDisplay)
                ? AppSettingModel.modelDisplay : null
            ignoreUnknownSignals: true
            onClusterIlluminationLvChanged: {
                ioniqHudBridge.loadConfig(function() {
                    if (ioniqHudBridge.cfgHudMode === "cluster") {
                        ioniqHudBridge.scheduleApply("clusterLvChanged", 250)
                    }
                })
            }
            onLightSensordayNightModeChanged: {
                ioniqHudBridge.loadConfig(function() {
                    if (ioniqHudBridge.cfgHudMode === "daynight") {
                        ioniqHudBridge.scheduleApply("lightSensorChanged", 250)
                    }
                })
            }
        }

        Connections {
            target: (typeof AppSettingModel !== "undefined" && AppSettingModel)
                ? AppSettingModel : null
            ignoreUnknownSignals: true
            onDayNightModeChanged: {
                ioniqHudBridge.loadConfig(function() {
                    if (ioniqHudBridge.cfgHudMode === "daynight") {
                        ioniqHudBridge.scheduleApply("dayNightChanged", 250)
                    }
                })
            }
        }

        Connections {
            target: modelUsm
            ignoreUnknownSignals: true
            onUsmDispCtrlBrightnessChanged: {
                ioniqHudBridge.checkManualBump("hudChanged")
            }
            onListModelUsmDriveAssistSpeedLimitChanged: {
                ioniqHudBridge.checkManualBump("usmSync")
            }
            onIgnOnChanged: {
                if (typeof modelUsm === "undefined" || modelUsm === null) return
                var nowIgn = !!modelUsm.ignOn
                if (nowIgn === ioniqHudBridge.lastIgnOn) return
                ioniqHudBridge.lastIgnOn = nowIgn
                if (nowIgn) {
                    ioniqHudBridge.loadConfig(function() {
                        if (ioniqHudBridge.cfgHudMode !== "off") {
                            ioniqHudBridge.scheduleApply("ignOn", 500)
                        }
                    })
                }
            }
        }

        Component.onCompleted: {
            try {
                if (rootTopBar.parent && rootTopBar.parent.parent &&
                    rootTopBar.parent.parent.isChangedLang === true) {
                    return
                }
            } catch (e) {}

            if (typeof modelUsm !== "undefined" && modelUsm !== null) {
                lastIgnOn = !!modelUsm.ignOn
            }
            loadConfig(function() {
                if (cfgHudMode !== "off") {
                    scheduleApply("init", 500)
                }
            })
        }
    }

    Item {
        id: ioniqLkaBridge
        visible: false

        property string cfgPath: "file:///run/ioniqapp/sli.json"
        property string cfgLkaMode: "off"
        property int cfgSettleMs: 2300
        property int cfgMaxRetries: 3
        property int cfgMaxBusyRetries: 6
        property int cfgRetryIntervalMs: 2500
        property int lastHandledSeq: 0
        property bool configLoaded: false

        property string fsmState: "WAIT_FEEDBACK"
        property string skipReason: ""
        property int attempts: 0
        property int busyRetries: 0
        property string activeLayout: ""
        property int activeTargetVal: -1
        property bool sawIgnOff: false
        property bool lastIgnOn: false

        function logMsg(msg) {
            console.log("[ioniq_lka] " + msg)
        }

        function gsr2EnumIdx() {
            if (typeof AppSetting_Enum !== "undefined" &&
                typeof AppSetting_Enum.E_DA_DS_LANE_SAFETY === "number") {
                return AppSetting_Enum.E_DA_DS_LANE_SAFETY
            }
            return 4
        }

        function isMultiOptionReady(val) {
            if (typeof modelUsm === "undefined" || modelUsm === null) return false
            var list = modelUsm.listModelUsmDriveAssistLaneSafety
            if (!list || typeof list.length === "undefined") return false
            for (var i = 0; i < list.length; i++) {
                var item = list[i]
                if (item && item.idx === val) {
                    return !!(item.itemVisible && item.itemEnabled)
                }
            }
            return false
        }

        function anyMultiOptionReady() {
            return isMultiOptionReady(0) || isMultiOptionReady(1) || isMultiOptionReady(2) || isMultiOptionReady(3)
        }

        function gsr2ItemState() {
            if (typeof modelUsm === "undefined" || modelUsm === null) return "unknown"
            var list = modelUsm.listModelUsmDriveAssistDrivingSafety
            if (!list || typeof list.length === "undefined") return "unknown"
            var wantedIdx = gsr2EnumIdx()
            for (var i = 0; i < list.length; i++) {
                var item = list[i]
                if (item && item.idx === wantedIdx) {
                    if (!item.itemVisible) return "hidden"
                    if (!item.itemEnabled) return "disabled"
                    return "ready"
                }
            }
            return list.length > 0 ? "hidden" : "unknown"
        }

        function isInhibited() {
            if (typeof modelUsm === "undefined" || modelUsm === null) return false
            return (typeof modelUsm.usmADASInhbtOffDispSta === "number" &&
                    modelUsm.usmADASInhbtOffDispSta === 2)
        }

        function resolveMultiTarget() {
            if (cfgLkaMode === "off") return -1
            if (cfgLkaMode === "warn") {
                if (isMultiOptionReady(2)) return 2
                if (isMultiOptionReady(3) && (isMultiOptionReady(0) || isMultiOptionReady(1))) return 3
                return -2
            }
            if (cfgLkaMode === "disable") {
                return isMultiOptionReady(3) ? 3 : -2
            }
            return -1
        }

        function isMultiSatisfied(curVal, desiredVal) {
            if (curVal < 0) return false
            if (curVal === desiredVal) return true
            if (desiredVal === 2 && curVal === 3) return true
            return false
        }

        function stopTimers() {
            ioniqLkaSettleTimer.stop()
            ioniqLkaRetryTimer.stop()
            ioniqLkaIgnWindowTimer.stop()
            ioniqLkaReadyTimer.stop()
        }

        function disarm(newState, reason) {
            stopTimers()
            fsmState = newState
            skipReason = (newState === "DONE_SKIPPED") ? reason : ""
            logMsg("disarmed state=" + newState + " reason=" + reason +
                   " layout=" + (activeLayout || "none") +
                   " target=" + activeTargetVal + " attempts=" + attempts +
                   " busy=" + busyRetries)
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
                            if (typeof cfg.lka_mode === "string") cfgLkaMode = cfg.lka_mode
                            if (typeof cfg.lka_settle_ms === "number" && cfg.lka_settle_ms >= 100) {
                                cfgSettleMs = cfg.lka_settle_ms
                            } else if (typeof cfg.settle_ms === "number" && cfg.settle_ms >= 200) {
                                cfgSettleMs = (cfg.settle_ms < 1000) ? (cfg.settle_ms + 80) : (cfg.settle_ms + 800)
                            }
                            if (typeof cfg.max_retries === "number" && cfg.max_retries >= 1 && cfg.max_retries <= 5) cfgMaxRetries = cfg.max_retries
                            if (typeof cfg.retry_interval_ms === "number" && cfg.retry_interval_ms >= 1500) cfgRetryIntervalMs = cfg.retry_interval_ms
                            if (typeof cfg.lka_seq === "number") newSeq = cfg.lka_seq
                        } catch (pe) {}
                    }
                    var manualBump = (configLoaded && newSeq > lastHandledSeq)
                    lastHandledSeq = newSeq
                    configLoaded = true
                    if (onDone) onDone(manualBump)
                }
                xhr.open("GET", cfgPath, true)
                xhr.send()
            } catch (e) {
                configLoaded = true
                if (onDone) onDone(false)
            }
        }

        function evaluate(sourceTag) {
            if (!configLoaded) return
            if (fsmState === "DONE_CONFIRMED" || fsmState === "DONE_SKIPPED") return
            if (cfgLkaMode === "off") {
                disarm("DONE_SKIPPED", "config_disabled")
                return
            }
            if (typeof modelUsm === "undefined" || modelUsm === null) return

            // Layout A: Multi-option listModelUsmDriveAssistLaneSafety + usmDALaneSafety (0..3)
            var multiCur = (typeof modelUsm.usmDALaneSafety === "number") ? modelUsm.usmDALaneSafety : -1
            if (multiCur >= 0 && anyMultiOptionReady()) {
                activeLayout = "multi"
                var desired = resolveMultiTarget()
                if (desired === -2) {
                    if (!ioniqLkaReadyTimer.running) ioniqLkaReadyTimer.restart()
                    return
                }
                ioniqLkaReadyTimer.stop()
                activeTargetVal = desired

                if (isMultiSatisfied(multiCur, desired)) {
                    if (fsmState === "IGN_REARM_WAIT") return
                    disarm("DONE_CONFIRMED", "confirmed_via_" + sourceTag)
                    return
                }

                if (isInhibited()) {
                    logMsg("skipping arm while moving (usmADASInhbtOffDispSta=2)")
                    if (fsmState === "SETTLING") {
                        ioniqLkaSettleTimer.stop()
                        fsmState = "WAIT_FEEDBACK"
                    }
                    return
                }

                if (fsmState === "WAIT_FEEDBACK" || fsmState === "IGN_REARM_WAIT") {
                    ioniqLkaIgnWindowTimer.stop()
                    fsmState = "SETTLING"
                    busyRetries = 0
                    ioniqLkaSettleTimer.interval = (sourceTag === "manualSeq") ? 200 : cfgSettleMs
                    ioniqLkaSettleTimer.restart()
                    logMsg("armed multi settle src=" + sourceTag + " cur=" + multiCur + " -> target=" + desired)
                }
                return
            }

            // Layout B: EU GSR2 2-state checkbox listModelUsmDriveAssistDrivingSafety[4] + usmDADSLaneSafety (bool)
            var gst = gsr2ItemState()
            if (gst === "ready") {
                activeLayout = "gsr2"
                activeTargetVal = 0
                ioniqLkaReadyTimer.stop()

                if (modelUsm.usmDADSLaneSafety === false) {
                    // Bool defaults to false before CAN 0x12C/0x1EF arrives; only confirm on actual change or APPLYING
                    if (fsmState === "IGN_REARM_WAIT") return
                    if (sourceTag === "usmDADSLaneSafetyChanged" || fsmState === "APPLYING") {
                        disarm("DONE_CONFIRMED", "confirmed_via_" + sourceTag)
                    }
                    return
                }

                if (isInhibited()) {
                    logMsg("skipping gsr2 arm while moving (usmADASInhbtOffDispSta=2)")
                    if (fsmState === "SETTLING") {
                        ioniqLkaSettleTimer.stop()
                        fsmState = "WAIT_FEEDBACK"
                    }
                    return
                }

                if (fsmState === "WAIT_FEEDBACK" || fsmState === "IGN_REARM_WAIT") {
                    ioniqLkaIgnWindowTimer.stop()
                    fsmState = "SETTLING"
                    busyRetries = 0
                    ioniqLkaSettleTimer.interval = (sourceTag === "manualSeq") ? 200 : cfgSettleMs
                    ioniqLkaSettleTimer.restart()
                    logMsg("armed gsr2 settle src=" + sourceTag + " cur=true -> false")
                }
                return
            }

            if (gst === "hidden" && sourceTag !== "init" && !anyMultiOptionReady()) {
                if (!ioniqLkaReadyTimer.running) ioniqLkaReadyTimer.restart()
                return
            }

            if (fsmState === "SETTLING") {
                ioniqLkaSettleTimer.stop()
                fsmState = "WAIT_FEEDBACK"
            }
        }

        function writeIfStillOn() {
            loadConfig(function() { performWrite() })
        }

        function performWrite() {
            if (fsmState !== "SETTLING" && fsmState !== "APPLYING") return
            if (cfgLkaMode === "off") {
                disarm("DONE_SKIPPED", "config_disabled")
                return
            }
            if (typeof modelUsm === "undefined" || modelUsm === null) return

            if (isInhibited()) {
                disarm("DONE_SKIPPED", "driving_inhibited")
                return
            }

            if (activeLayout === "multi") {
                var cur = (typeof modelUsm.usmDALaneSafety === "number") ? modelUsm.usmDALaneSafety : -1
                if (cur < 0) {
                    fsmState = "WAIT_FEEDBACK"
                    return
                }
                var desired = resolveMultiTarget()
                if (desired < 0) {
                    disarm("DONE_SKIPPED", "target_option_unavailable")
                    return
                }
                activeTargetVal = desired
                if (isMultiSatisfied(cur, desired)) {
                    disarm("DONE_CONFIRMED", "already_satisfied_before_write")
                    return
                }
            } else if (activeLayout === "gsr2") {
                var gst = gsr2ItemState()
                if (gst === "hidden") {
                    disarm("DONE_SKIPPED", "lka_unequipped")
                    return
                }
                if (gst !== "ready") {
                    fsmState = "WAIT_FEEDBACK"
                    return
                }
                if (modelUsm.usmDADSLaneSafety === false) {
                    disarm("DONE_CONFIRMED", "already_off_before_write")
                    return
                }
            } else {
                fsmState = "WAIT_FEEDBACK"
                return
            }

            if (typeof modelUsm.isSettingTimerRunning === "function" && modelUsm.isSettingTimerRunning()) {
                busyRetries++
                if (busyRetries <= cfgMaxBusyRetries) {
                    logMsg("m_settingTimer busy (busy " + busyRetries + "/" + cfgMaxBusyRetries + "), deferring 650ms")
                    ioniqLkaRetryTimer.interval = 650
                    ioniqLkaRetryTimer.restart()
                } else {
                    disarm("DONE_SKIPPED", "setting_timer_busy")
                }
                return
            }

            busyRetries = 0
            if (attempts >= cfgMaxRetries) {
                disarm("DONE_SKIPPED", "max_retries_exhausted")
                return
            }

            attempts++
            fsmState = "APPLYING"
            if (activeLayout === "multi") {
                logMsg("writing modelUsm.usmDALaneSafety=" + activeTargetVal +
                       " (was " + modelUsm.usmDALaneSafety + ", attempt " + attempts + "/" + cfgMaxRetries + ")")
                modelUsm.usmDALaneSafety = activeTargetVal
            } else {
                logMsg("writing modelUsm.usmDADSLaneSafety=false (attempt " + attempts + "/" + cfgMaxRetries + ")")
                modelUsm.usmDADSLaneSafety = false
            }

            ioniqLkaRetryTimer.interval = cfgRetryIntervalMs
            ioniqLkaRetryTimer.restart()
        }

        Timer {
            id: ioniqLkaReadyTimer
            interval: 8000
            repeat: false
            running: false
            onTriggered: {
                if (ioniqLkaBridge.fsmState === "WAIT_FEEDBACK" || ioniqLkaBridge.fsmState === "IGN_REARM_WAIT") {
                    if (ioniqLkaBridge.anyMultiOptionReady() && ioniqLkaBridge.resolveMultiTarget() === -2) {
                        ioniqLkaBridge.disarm("DONE_SKIPPED", "target_option_unavailable")
                    } else if (!ioniqLkaBridge.anyMultiOptionReady() && ioniqLkaBridge.gsr2ItemState() !== "ready") {
                        ioniqLkaBridge.disarm("DONE_SKIPPED", "lka_unequipped")
                    }
                }
            }
        }

        Timer {
            id: ioniqLkaSettleTimer
            interval: 2300
            repeat: false
            running: false
            onTriggered: ioniqLkaBridge.writeIfStillOn()
        }

        Timer {
            id: ioniqLkaRetryTimer
            interval: 2500
            repeat: false
            running: false
            onTriggered: {
                if (ioniqLkaBridge.fsmState !== "APPLYING" && ioniqLkaBridge.fsmState !== "SETTLING") return
                if (typeof modelUsm !== "undefined" && modelUsm !== null) {
                    if (ioniqLkaBridge.activeLayout === "multi" &&
                        ioniqLkaBridge.isMultiSatisfied(modelUsm.usmDALaneSafety, ioniqLkaBridge.activeTargetVal)) {
                        ioniqLkaBridge.disarm("DONE_CONFIRMED", "confirmed_at_retry_check")
                        return
                    }
                    if (ioniqLkaBridge.activeLayout === "gsr2" &&
                        ioniqLkaBridge.fsmState === "APPLYING" &&
                        modelUsm.usmDADSLaneSafety === false) {
                        ioniqLkaBridge.disarm("DONE_CONFIRMED", "confirmed_at_retry_check")
                        return
                    }
                }
                if (ioniqLkaBridge.attempts >= ioniqLkaBridge.cfgMaxRetries) {
                    ioniqLkaBridge.disarm("DONE_SKIPPED", "no_feedback_after_max_retries")
                    return
                }
                ioniqLkaBridge.writeIfStillOn()
            }
        }

        Timer {
            id: ioniqLkaIgnWindowTimer
            interval: 20000
            repeat: false
            running: false
            onTriggered: {
                if (ioniqLkaBridge.fsmState === "IGN_REARM_WAIT") {
                    ioniqLkaBridge.disarm("DONE_CONFIRMED", "ign_window_elapsed_already_satisfied")
                }
            }
        }

        function tryRearmIfSkipped(sourceTag) {
            if (fsmState !== "DONE_SKIPPED" || cfgLkaMode === "off") return false
            var canRecover = false
            if (skipReason === "target_option_unavailable" || skipReason === "lka_unequipped") {
                if ((anyMultiOptionReady() && resolveMultiTarget() >= 0) || gsr2ItemState() === "ready") {
                    canRecover = true
                }
            } else if (skipReason === "driving_inhibited" && !isInhibited()) {
                canRecover = true
            }
            if (!canRecover) return false
            stopTimers()
            attempts = 0
            busyRetries = 0
            activeLayout = ""
            activeTargetVal = -1
            skipReason = ""
            fsmState = "WAIT_FEEDBACK"
            evaluate(sourceTag)
            return true
        }

        function checkManualOrEvaluate(sourceTag) {
            if (tryRearmIfSkipped(sourceTag)) return
            if (fsmState === "DONE_CONFIRMED" || fsmState === "DONE_SKIPPED") {
                loadConfig(function(manualBump) {
                    if (manualBump && cfgLkaMode !== "off") {
                        stopTimers()
                        attempts = 0
                        busyRetries = 0
                        activeLayout = ""
                        activeTargetVal = -1
                        skipReason = ""
                        fsmState = "WAIT_FEEDBACK"
                        evaluate("manualSeq")
                    }
                })
                return
            }
            evaluate(sourceTag)
        }

        Connections {
            target: modelUsm
            ignoreUnknownSignals: true
            onUsmDALaneSafetyChanged: {
                ioniqLkaBridge.checkManualOrEvaluate("usmDALaneSafetyChanged")
            }
            onListModelUsmDriveAssistLaneSafetyChanged: {
                ioniqLkaBridge.checkManualOrEvaluate("listModelLaneSafetyChanged")
            }
            onUsmDADSLaneSafetyChanged: {
                ioniqLkaBridge.checkManualOrEvaluate("usmDADSLaneSafetyChanged")
            }
            onListModelUsmDriveAssistDrivingSafetyChanged: {
                ioniqLkaBridge.checkManualOrEvaluate("listModelDrivingSafetyChanged")
            }
            onUsmADASInhbtOffDispStaChanged: {
                ioniqLkaBridge.checkManualOrEvaluate("inhibitChanged")
            }
            onIgnOnChanged: {
                if (typeof modelUsm === "undefined" || modelUsm === null) return
                var nowIgn = !!modelUsm.ignOn
                if (nowIgn === ioniqLkaBridge.lastIgnOn) return
                ioniqLkaBridge.lastIgnOn = nowIgn
                if (!nowIgn) {
                    ioniqLkaBridge.sawIgnOff = true
                    ioniqLkaBridge.stopTimers()
                } else if (ioniqLkaBridge.sawIgnOff) {
                    ioniqLkaBridge.sawIgnOff = false
                    ioniqLkaBridge.stopTimers()
                    ioniqLkaBridge.attempts = 0
                    ioniqLkaBridge.busyRetries = 0
                    ioniqLkaBridge.activeLayout = ""
                    ioniqLkaBridge.activeTargetVal = -1
                    ioniqLkaBridge.skipReason = ""
                    ioniqLkaBridge.fsmState = "IGN_REARM_WAIT"
                    ioniqLkaBridge.loadConfig(function() {
                        if (ioniqLkaBridge.fsmState === "IGN_REARM_WAIT") {
                            ioniqLkaIgnWindowTimer.restart()
                            ioniqLkaBridge.evaluate("ignOn")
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
    [ -f "$TOPBAR_LIVE_FLAG" ] && grep -q 'Q_Appsetting_TopBar_New.qml' "$MOUNTS_FILE" 2>/dev/null
}

mount_sli_topbar() {
    [ "${IONIQAPP_MOCK:-0}" = "1" ] && [ "${IONIQAPP_ALLOW_MOCK_MOUNT:-0}" != "1" ] && return 0
    topbar_needed || return 0

    write_sli_json "$(get_mode)" 0 0 || true
    _snip="$RUNDIR/.sli_bridge.snippet.qml"
    write_sli_snippet "$_snip"
    smack_open "$_snip"

    _any_mounted=0
    _appsetup_running=0
    pidof AppSetup >/dev/null 2>&1 && _appsetup_running=1

    for _theme in qml_eco3.0 qml_new2.0 qml_genesis; do
        _tb="$APPSETUP_SHARE/$_theme/components/mainComponents/Q_Appsetting_TopBar_New.qml"
        [ -f "$_tb" ] || continue
        if grep -q 'GEN5W_IONIQ_SLI_BRIDGE_START' "$_tb" 2>/dev/null && grep -q 'sli_bridge_v4' "$_tb" 2>/dev/null && grep -q 'id: ioniqFawBridge' "$_tb" 2>/dev/null && grep -q 'id: ioniqHudBridge' "$_tb" 2>/dev/null && grep -q 'id: ioniqLkaBridge' "$_tb" 2>/dev/null; then
            _any_mounted=1
            continue
        fi
        if grep -qE 'GEN5W_IONIQ_SLI_BRIDGE_START|GEN5W_ISA_MUTE_BRIDGE_START' "$_tb" 2>/dev/null; then
            "$UMOUNT_CMD" -l "$_tb" 2>/dev/null || "$UMOUNT_CMD" "$_tb" 2>/dev/null || true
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
        if ! grep -q 'GEN5W_IONIQ_SLI_BRIDGE_START' "$_staged" 2>/dev/null || ! grep -q 'sli_bridge_v4' "$_staged" 2>/dev/null || ! grep -q 'id: ioniqFawBridge' "$_staged" 2>/dev/null || ! grep -q 'id: ioniqHudBridge' "$_staged" 2>/dev/null || ! grep -q 'id: ioniqLkaBridge' "$_staged" 2>/dev/null || ! grep -q 'id: rootTopBar' "$_staged" 2>/dev/null; then
            rm -f "$_staged" 2>/dev/null || true
            continue
        fi
        chmod 644 "$_staged" 2>/dev/null || true
        smack_open "$_staged"
        if "$MOUNT_CMD" --bind "$_staged" "$_tb" 2>/dev/null; then
            _any_mounted=1
            log_sli "mounted native ISLA/FAW/LKA/HUD USM QML bridge on $_tb"
        fi
    done
    rm -f "$_snip" 2>/dev/null || true

    if [ "$_any_mounted" = "1" ] && [ "$_appsetup_running" = "0" ]; then
        printf '1\n' > "$TOPBAR_LIVE_FLAG" 2>/dev/null || true
        smack_open "$TOPBAR_LIVE_FLAG"
        rm -f "$SLI_BOOT_FLAG" "$LKA_BOOT_FLAG" "$HUD_BOOT_FLAG" 2>/dev/null || true
    fi
    return 0
}

unmount_sli_topbar() {
    rm -f "$TOPBAR_LIVE_FLAG" 2>/dev/null || true
    for _theme in qml_eco3.0 qml_new2.0 qml_genesis; do
        _tb="$APPSETUP_SHARE/$_theme/components/mainComponents/Q_Appsetting_TopBar_New.qml"
        if [ -f "$_tb" ] && grep -q 'GEN5W_IONIQ_SLI_BRIDGE_START' "$_tb" 2>/dev/null; then
            "$UMOUNT_CMD" -l "$_tb" 2>/dev/null || "$UMOUNT_CMD" "$_tb" 2>/dev/null || true
            log_sli "unmounted native ISLA/FAW USM QML bridge from $_tb"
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
    [ -x "$BUSCTL_BIN" ] || return 1
    mkdir -p "$RUNDIR" 2>/dev/null || return 1
    cp -f "$BUSCTL_BIN" "$BUSCTL_STAGE.tmp" 2>/dev/null || return 1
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
        50)  sleep 0.05 2>/dev/null || sleep 1 ;;
        100) sleep 0.1 2>/dev/null || sleep 1 ;;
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
    for _vf in "$VER_DIR"/* "$ETC_VER"; do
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
    if [ "$_vr3_rc" != 0 ] && [ "$_mute_rc" != 0 ] && [ "$_can_rc" != "0/0" ]; then
        echo "err:not_sent"
        return 1
    fi
    set_last "$_reason"
    echo "ok:$_mode"
    return 0
}

# Pre-reboot FAW CAN TX family (only used when native AppSetup TopBar QML bridge isn't live yet):
#   2D/3DLow (Inster AX_E, IONIQ 5 NE_E, Kona OS_E/SX2): 0x00DB byte 3 bits 6..7 -> 0x40 (OFF) -> 120ms -> 0x00
#   3DHigh/H3rd (IONIQ 6 CE_E, EV6 CV_E):                0x04C2 byte 3 bits 0..1 -> 0x01 (OFF) -> 120ms -> 0x00
detect_faw_can_family() {
    _ver=""
    for _vf in "$VER_DIR"/* "$ETC_VER"; do
        [ -f "$_vf" ] || continue
        _cand=$(head -n 1 "$_vf" 2>/dev/null | tr -d '\r\n ')
        case "$_cand" in
            CE_E.*|CE.*|CV_E.*|CV.*|NE_E.*|NE.*|AX_E.*|AX.*|OS_E.*|SX2*|SG2*|NQ5*|CN7*)
                _ver="$_cand"
                break
                ;;
            ?*)
                [ -z "$_ver" ] && _ver="$_cand"
                ;;
        esac
    done
    case "$_ver" in
        NE_E.*|NE.*|AX_E.*|AX.*|OS_E.*|SX2*)
            printf '00db:%s' "$_ver"
            return 0
            ;;
        CE_E.*|CE.*|CV_E.*|CV.*)
            printf '04c2:%s' "$_ver"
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
        *"IONIQ 5"*|*"IONIQ5"*|*"IONIQ-5"*|*"INSTER"*|*"CASPER"*|*"KONA"*)
            printf '00db:%s' "${_ver:-IONI5}"
            return 0
            ;;
        *"IONIQ 6"*|*"IONIQ6"*|*"IONIQ-6"*|*"EV6"*|*"EV-6"*)
            printf '04c2:%s' "${_ver:-IONI6}"
            return 0
            ;;
    esac
    printf 'unknown:%s' "${_ver:-unknown}"
}

apply_faw() {
    _reason=${1:-manual}

    if [ "${IONIQAPP_MOCK:-0}" = "1" ] && [ "${IONIQAPP_ALLOW_MOCK_CAN:-0}" != "1" ]; then
        write_sli_json "$(get_mode)" 0 1 || true
        log_sli "MOCK apply FAW reason=$_reason -> ok"
        set_faw_last "$_reason"
        echo "ok:mock"
        return 0
    fi

    _fbump=0
    case "$_reason" in
        manual_test|enable) _fbump=1 ;;
    esac
    write_sli_json "$(get_mode)" 0 "$_fbump" || true

    prime_usm_initial_request
    _prime_rc=$?

    _tb_live=0
    sli_topbar_is_live && _tb_live=1

    _fam_ver=$(detect_faw_can_family)
    _fam=${_fam_ver%%:*}
    _can_rc="skip"
    if [ "$_fam" = "00db" ] || [ "$_fam" = "04c2" ]; then
        if ensure_busctl_stage; then
            case "$_fam" in
                00db)
                    # 2D/3DLow (Inster / IONIQ 5 / Kona): 0x00DB d3=0x40 (val=1 OFF) -> 120 ms -> 00..00
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 0 219 8 0 0 0 64 0 0 0 0 >/dev/null 2>&1
                    _rc1=$?
                    pause_ms 120
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 0 219 8 0 0 0 0 0 0 0 0 >/dev/null 2>&1
                    _rc2=$?
                    _can_rc="${_rc1}/${_rc2}"
                    ;;
                04c2)
                    # 3DHigh/H3rd (IONIQ 6 / EV6): 0x04C2 d3=0x01 (val=1 OFF) -> 120 ms -> 00..00
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 4 194 8 0 0 0 1 0 0 0 0 >/dev/null 2>&1
                    _rc1=$?
                    pause_ms 120
                    "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                        ay 11 4 194 8 0 0 0 0 0 0 0 0 >/dev/null 2>&1
                    _rc2=$?
                    _can_rc="${_rc1}/${_rc2}"
                    ;;
            esac
        else
            _can_rc="no_busctl"
        fi

        log_sli "applied FAW CAN (reason=$_reason prime=$_prime_rc topbar_live=$_tb_live can($_fam)=$_can_rc)"
        if [ "$_can_rc" = "0/0" ]; then
            set_faw_last "$_reason"
            echo "ok:can_${_fam}"
            return 0
        fi
        if [ "$_tb_live" = "1" ]; then
            set_faw_last "$_reason"
            echo "ok:oem_bridge"
            return 0
        fi
        echo "err:not_sent"
        return 1
    fi

    if [ "$_tb_live" = "1" ]; then
        log_sli "applied FAW via native AppSetup QML bridge (reason=$_reason prime=$_prime_rc fam=$_fam_ver)"
        set_faw_last "$_reason"
        echo "ok:oem_bridge"
        return 0
    fi

    log_sli "FAW CAN skipped: unknown vehicle family ($_fam_ver); reboot once for AppSetup native QML bridge"
    echo "ok:needs_reboot"
    return 0
}

apply_lka() {
    _reason=${1:-manual}
    _lm=$(get_lka_mode)
    if [ "$_lm" = "off" ]; then
        echo "off"
        return 0
    fi

    if [ "${IONIQAPP_MOCK:-0}" = "1" ] && [ "${IONIQAPP_ALLOW_MOCK_CAN:-0}" != "1" ]; then
        write_sli_json "$(get_mode)" 0 0 0 1 || true
        log_sli "MOCK apply LKA mode=$_lm reason=$_reason -> ok"
        set_lka_last "$_reason"
        echo "ok:$_lm"
        return 0
    fi

    _lbump=0
    case "$_reason" in
        manual_test|enable) _lbump=1 ;;
    esac
    write_sli_json "$(get_mode)" 0 0 0 "$_lbump" || true

    prime_usm_initial_request
    _prime_rc=$?

    if sli_topbar_is_live; then
        log_sli "applied LKA via native AppSetup QML bridge (mode=$_lm reason=$_reason prime=$_prime_rc)"
        set_lka_last "$_reason"
        echo "ok:oem_bridge"
        return 0
    fi

    log_sli "LKA pending reboot: AppSetup TopBar QML bridge not yet live (mode=$_lm reason=$_reason)"
    echo "ok:needs_reboot"
    return 0
}

# HUD Brightness CAN TX family (AppSetup 0x53afb5/0x53b7f0 and 0x546f84/0x544990):
#   0x0067 and 0x04AA pack HUD Height, Brightness, and Rotation into one 8-byte frame where
#   all-1s (0x1F/0xFF/0x03/0xC0) is the no-change sentinel and 0x00 commands level 1 (lowest).
#   The +120ms release frame MUST preserve the no-change sentinels or HUD height resets to 0.
#   2D/3DLow (IONIQ 5 NE_E, Kona OS_E/SX2): 0x0067 [00 03 00 00 7c ((raw<<3)|7) c0 00] -> 120ms -> [00 03 00 00 7c ff c0 00]
#   3DHigh/H3rd (IONIQ 6 CE_E, EV6 CV_E):   0x04AA [00 c0 00 00 3e (raw|0xe0) 03 00]    -> 120ms -> [00 c0 00 00 3e ff 03 00]
#   Inster (AX_E): no HUD equipped (skip CAN TX)
detect_hud_can_family() {
    _ver=""
    for _vf in "$VER_DIR"/* "$ETC_VER"; do
        [ -f "$_vf" ] || continue
        _cand=$(head -n 1 "$_vf" 2>/dev/null | tr -d '\r\n ')
        case "$_cand" in
            CE_E.*|CE.*|CV_E.*|CV.*|NE_E.*|NE.*|AX_E.*|AX.*|OS_E.*|SX2*|SG2*|NQ5*|CN7*)
                _ver="$_cand"
                break
                ;;
            ?*)
                [ -z "$_ver" ] && _ver="$_cand"
                ;;
        esac
    done
    case "$_ver" in
        AX_E.*|AX.*)
            printf 'no_hud:%s' "$_ver"
            return 0
            ;;
        NE_E.*|NE.*|OS_E.*|SX2*)
            printf '0067:%s' "$_ver"
            return 0
            ;;
        CE_E.*|CE.*|CV_E.*|CV.*)
            printf '04aa:%s' "$_ver"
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
        *"INSTER"*|*"CASPER"*)
            printf 'no_hud:%s' "${_ver:-AX_E}"
            return 0
            ;;
        *"IONIQ 5"*|*"IONIQ5"*|*"IONIQ-5"*|*"KONA"*)
            printf '0067:%s' "${_ver:-IONI5}"
            return 0
            ;;
        *"IONIQ 6"*|*"IONIQ6"*|*"IONIQ-6"*|*"EV6"*|*"EV-6"*)
            printf '04aa:%s' "${_ver:-IONI6}"
            return 0
            ;;
    esac
    printf 'unknown:%s' "${_ver:-unknown}"
}

send_hud_can_level() {
    _fam="$1"
    _lvl=$(normalize_hud_level "${2:-}" 10)
    _raw=$((_lvl - 1))
    ensure_busctl_stage || { echo "no_busctl"; return 1; }
    case "$_fam" in
        0067)
            _b5=$((_raw * 8 + 7))
            "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                ay 11 0 103 8 0 3 0 0 124 "$_b5" 192 0 >/dev/null 2>&1
            _rc1=$?
            pause_ms 120
            "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                ay 11 0 103 8 0 3 0 0 124 255 192 0 >/dev/null 2>&1
            _rc2=$?
            ;;
        04aa)
            _b5=$((_raw + 224))
            "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                ay 11 4 170 8 0 192 0 0 62 "$_b5" 3 0 >/dev/null 2>&1
            _rc1=$?
            pause_ms 120
            "$BUSCTL_STAGE" call com.lge.car.micom /Can com.lge.car.micom.can SetCANMicomRecv \
                ay 11 4 170 8 0 192 0 0 62 255 3 0 >/dev/null 2>&1
            _rc2=$?
            ;;
        *)
            echo "skip"
            return 1
            ;;
    esac
    echo "${_rc1}/${_rc2}"
    [ "$_rc1" = 0 ] && [ "$_rc2" = 0 ]
}

apply_hud() {
    _reason=${1:-manual}
    _hm=$(get_hud_mode)
    if [ "$_hm" = "off" ]; then
        echo "off"
        return 0
    fi

    if [ "${IONIQAPP_MOCK:-0}" = "1" ] && [ "${IONIQAPP_ALLOW_MOCK_CAN:-0}" != "1" ]; then
        write_sli_json "$(get_mode)" 0 0 1 || true
        log_sli "MOCK apply HUD mode=$_hm reason=$_reason -> ok"
        set_hud_last "$_reason"
        echo "ok:mock"
        return 0
    fi

    write_sli_json "$(get_mode)" 0 0 1 || true
    prime_usm_initial_request
    _prime_rc=$?

    _tb_live=0
    sli_topbar_is_live && _tb_live=1

    if [ "$_tb_live" = "1" ]; then
        log_sli "applied HUD via native AppSetup QML bridge (mode=$_hm reason=$_reason prime=$_prime_rc)"
        set_hud_last "$_reason"
        echo "ok:oem_bridge"
        return 0
    fi

    if [ "$_hm" = "daynight" ]; then
        _target=""
        if [ -f "$GUI_THEME_NIGHT_FILE" ]; then
            _target=$(get_hud_night)
        elif [ -f "$GUI_THEME_DAY_FILE" ]; then
            _target=$(get_hud_day)
        fi
        if [ -n "$_target" ]; then
            _fam_ver=$(detect_hud_can_family)
            _fam=${_fam_ver%%:*}
            if [ "$_fam" = "no_hud" ]; then
                log_sli "HUD CAN skipped: vehicle has no HUD ($_fam_ver)"
                echo "ok:no_hud"
                return 0
            fi
            if [ "$_fam" = "0067" ] || [ "$_fam" = "04aa" ]; then
                _can_rc=$(send_hud_can_level "$_fam" "$_target")
                log_sli "applied HUD pre-reboot CAN fallback level=$_target (mode=$_hm reason=$_reason prime=$_prime_rc can($_fam)=$_can_rc)"
                if [ "$_can_rc" = "0/0" ]; then
                    set_hud_last "$_reason"
                    echo "ok:can_${_fam}_${_target}"
                    return 0
                fi
            fi
        fi
    fi

    log_sli "HUD pending reboot: AppSetup TopBar QML bridge not yet live (mode=$_hm reason=$_reason)"
    echo "ok:needs_reboot"
    return 0
}

start_watcher() {
    mount_sli_topbar
    is_running && return 0
    if command -v setsid >/dev/null 2>&1; then
        IONIQ_SLI_PG=1 setsid /bin/sh "$0" watch </dev/null >/dev/null 2>&1 &
    else
        IONIQ_SLI_PG=0 nohup /bin/sh "$0" watch </dev/null >/dev/null 2>&1 &
    fi
    _sw=0
    while [ "$_sw" -lt 10 ]; do
        is_running && return 0
        pause_ms 50
        _sw=$((_sw + 1))
    done
    return 0
}

stop_watcher() {
    if [ -f "$PGF" ]; then
        _p=$(cat "$PGF" 2>/dev/null || echo "")
        if [ -n "$_p" ] && is_running; then
            kill -TERM "-$_p" 2>/dev/null || kill "$_p" 2>/dev/null || true
            _st=0
            while [ "$_st" -lt 6 ] && kill -0 "$_p" 2>/dev/null; do
                pause_ms 50
                _st=$((_st + 1))
            done
        fi
        rm -f "$PGF" 2>/dev/null || true
    fi
}

case "${1:-state}" in
    3mode_on|3mode_off)
        # Force the 3-mode ISLA 0x04AE CAN fallback on cars whose USM family detection is unknown
        # (e.g. Tucson NX4). Frame meaning confirmed on a 2024 Elantra (CN7); the owner verifies the
        # cluster behavior. Taking the marker away returns to auto-detection (refuses TX when unknown).
        mkdir -p "$BASE" 2>/dev/null || true
        if [ "$1" = "3mode_on" ]; then
            : > "$BASE/sli_3mode" 2>/dev/null || true
            chmod 644 "$BASE/sli_3mode" 2>/dev/null || true
            smack_open "$BASE/sli_3mode"
        else
            rm -f "$BASE/sli_3mode" 2>/dev/null || true
        fi
        sync 2>/dev/null || true
        log_sli "3-mode 0x04AE fallback set to: $([ "$1" = "3mode_on" ] && echo on || echo off) (family now: $(detect_usm_can_family))"
        [ "$(get_mode)" = "off" ] || {
            write_sli_json "$(get_mode)" 0 0 || true
            start_watcher
            [ "$(query_ign_status)" = "1" ] && apply_sli "enable" "$(get_mode)" >/dev/null 2>&1 || true
        }
        [ "$1" = "3mode_on" ] && echo "on" || echo "off"
        ;;
    oem|mute2s|can4ae|can)
        _nm=$(normalize_mode "$1")
        mkdir -p "$BASE" 2>/dev/null || true
        printf '%s\n' "$_nm" > "$FLAG"
        chmod 644 "$FLAG" 2>/dev/null || true
        smack_open "$FLAG"
        write_sli_json "$_nm" 0 0 || true
        if topbar_needed; then
            mount_sli_topbar
        else
            unmount_sli_topbar
        fi
        if { [ "$_nm" = "oem" ] || [ "$_nm" = "can4ae" ]; } && ! sli_topbar_is_live; then
            : > "$SLI_BOOT_FLAG" 2>/dev/null || true
            chmod 644 "$SLI_BOOT_FLAG" 2>/dev/null || true
            smack_open "$SLI_BOOT_FLAG"
        else
            rm -f "$SLI_BOOT_FLAG" 2>/dev/null || true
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
        rm -f "$FLAG" "$SLI_BOOT_FLAG" 2>/dev/null || true
        write_sli_json "off" 0 0 || true
        if ! topbar_needed; then
            unmount_sli_topbar
        fi
        if ! watcher_needed; then
            stop_watcher
            rm -f "$BUSCTL_STAGE" 2>/dev/null || true
        fi
        sync 2>/dev/null || true
        log_sli "mode set to: off (faw=$(get_faw_state))"
        echo "off"
        ;;
    faw_on)
        mkdir -p "$BASE" 2>/dev/null || true
        printf '1\n' > "$FAW_FLAG"
        chmod 644 "$FAW_FLAG" 2>/dev/null || true
        smack_open "$FAW_FLAG"
        write_sli_json "$(get_mode)" 0 0 || true
        mount_sli_topbar
        sync 2>/dev/null || true
        start_watcher
        log_sli "FAW auto-disable set to: on"
        if [ "$(query_ign_status)" = "1" ]; then
            apply_faw "enable" >/dev/null 2>&1 || true
        fi
        echo "on"
        ;;
    faw_off)
        rm -f "$FAW_FLAG" 2>/dev/null || true
        write_sli_json "$(get_mode)" 0 0 || true
        if ! topbar_needed; then
            unmount_sli_topbar
        fi
        if ! watcher_needed; then
            stop_watcher
            rm -f "$BUSCTL_STAGE" 2>/dev/null || true
        fi
        sync 2>/dev/null || true
        log_sli "FAW auto-disable set to: off (sli=$(get_mode))"
        echo "off"
        ;;
    faw_state)
        get_faw_state
        ;;
    faw_last_event)
        if [ -f "$FAW_LASTF" ]; then
            head -n 1 "$FAW_LASTF" 2>/dev/null | tr -d '\r\n'
        else
            printf 'none'
        fi
        echo ""
        ;;
    faw_trigger)
        _force=0
        shift
        for _a in "$@"; do
            [ "$_a" = "--force" ] && _force=1
        done
        if ! faw_enabled && [ "$_force" != "1" ]; then
            log_sli "faw_trigger refused: FAW auto-disable is off (pass --force to override)"
            echo "off"
            exit 0
        fi
        apply_faw "manual_test"
        ;;
    lka_config)
        _lm=$(normalize_lka_mode "${2:-off}")
        mkdir -p "$BASE" 2>/dev/null || true
        if [ "$_lm" = "off" ]; then
            rm -f "$LKA_MODE_FLAG" "$LKA_BOOT_FLAG" 2>/dev/null || true
        else
            printf '%s\n' "$_lm" > "$LKA_MODE_FLAG"
            chmod 644 "$LKA_MODE_FLAG" 2>/dev/null || true
            smack_open "$LKA_MODE_FLAG"
        fi
        write_sli_json "$(get_mode)" 0 0 0 1 || true
        if topbar_needed; then
            mount_sli_topbar
        else
            unmount_sli_topbar
        fi
        if watcher_needed; then
            start_watcher
        else
            stop_watcher
            rm -f "$BUSCTL_STAGE" 2>/dev/null || true
        fi
        if [ "$_lm" = "off" ]; then
            rm -f "$LKA_BOOT_FLAG" 2>/dev/null || true
        elif [ "${3:-}" = "new" ] && ! sli_topbar_is_live; then
            : > "$LKA_BOOT_FLAG" 2>/dev/null || true
            chmod 644 "$LKA_BOOT_FLAG" 2>/dev/null || true
            smack_open "$LKA_BOOT_FLAG"
        fi
        sync 2>/dev/null || true
        log_sli "LKA on ignition set to: mode=$_lm"
        if [ "$_lm" != "off" ] && [ "$(query_ign_status)" = "1" ]; then
            apply_lka "enable" >/dev/null 2>&1 || true
        fi
        echo "$_lm"
        ;;
    lka_state)
        get_lka_mode
        ;;
    lka_last_event)
        if [ -f "$LKA_LASTF" ]; then
            head -n 1 "$LKA_LASTF" 2>/dev/null | tr -d '\r\n'
        else
            printf 'none'
        fi
        echo ""
        ;;
    lka_trigger)
        _force=0
        shift
        for _a in "$@"; do
            [ "$_a" = "--force" ] && _force=1
        done
        if ! lka_enabled && [ "$_force" != "1" ]; then
            log_sli "lka_trigger refused: LKA on ignition is off (pass --force to override)"
            echo "off"
            exit 0
        fi
        apply_lka "manual_test"
        ;;
    hud_config)
        _hm=$(normalize_hud_mode "${2:-off}")
        mkdir -p "$BASE" 2>/dev/null || true
        if [ "$_hm" = "off" ]; then
            rm -f "$HUD_MODE_FLAG" 2>/dev/null || true
        else
            printf '%s\n' "$_hm" > "$HUD_MODE_FLAG"
            chmod 644 "$HUD_MODE_FLAG" 2>/dev/null || true
            smack_open "$HUD_MODE_FLAG"
        fi
        if [ -n "${3:-}" ]; then
            _ho=$(normalize_hud_offset "$3")
            printf '%s\n' "$_ho" > "$HUD_OFFSET_FLAG"
            chmod 644 "$HUD_OFFSET_FLAG" 2>/dev/null || true
            smack_open "$HUD_OFFSET_FLAG"
        fi
        if [ -n "${4:-}" ]; then
            _hd=$(normalize_hud_level "$4" 16)
            printf '%s\n' "$_hd" > "$HUD_DAY_FLAG"
            chmod 644 "$HUD_DAY_FLAG" 2>/dev/null || true
            smack_open "$HUD_DAY_FLAG"
        fi
        if [ -n "${5:-}" ]; then
            _hn=$(normalize_hud_level "$5" 6)
            printf '%s\n' "$_hn" > "$HUD_NIGHT_FLAG"
            chmod 644 "$HUD_NIGHT_FLAG" 2>/dev/null || true
            smack_open "$HUD_NIGHT_FLAG"
        fi
        write_sli_json "$(get_mode)" 0 0 1 || true
        if topbar_needed; then
            mount_sli_topbar
        else
            unmount_sli_topbar
        fi
        if watcher_needed; then
            start_watcher
        else
            stop_watcher
            rm -f "$BUSCTL_STAGE" 2>/dev/null || true
        fi
        sync 2>/dev/null || true
        log_sli "HUD auto-brightness set to: mode=$_hm offset=$(get_hud_offset) day=$(get_hud_day) night=$(get_hud_night)"
        if [ "$_hm" != "off" ] && [ "$(query_ign_status)" = "1" ]; then
            apply_hud "enable" >/dev/null 2>&1 || true
        fi
        echo "$_hm"
        ;;
    hud_apply)
        _hm=$(get_hud_mode)
        write_sli_json "$(get_mode)" 0 0 1 || true
        if topbar_needed; then
            mount_sli_topbar
        else
            unmount_sli_topbar
        fi
        if watcher_needed; then
            start_watcher
        else
            stop_watcher
            rm -f "$BUSCTL_STAGE" 2>/dev/null || true
        fi
        # AppSetup reads the bridge only when it starts. "new" = it was off until now: only then can a restart help,
        # not when the bridge did not load with the option already on.
        if [ "$_hm" = "off" ]; then
            rm -f "$HUD_BOOT_FLAG" 2>/dev/null || true
        elif [ "${2:-}" = "new" ] && ! sli_topbar_is_live; then
            case "$(detect_hud_can_family)" in
                no_hud:*) ;;
                *)
                    : > "$HUD_BOOT_FLAG" 2>/dev/null || true
                    chmod 644 "$HUD_BOOT_FLAG" 2>/dev/null || true
                    smack_open "$HUD_BOOT_FLAG"
                    ;;
            esac
        fi
        sync 2>/dev/null || true
        log_sli "HUD auto-brightness applied: mode=$_hm offset=$(get_hud_offset) day=$(get_hud_day) night=$(get_hud_night)"
        if [ "$_hm" != "off" ] && [ "$(query_ign_status)" = "1" ]; then
            apply_hud "enable" >/dev/null 2>&1 || true
        fi
        echo "$_hm"
        ;;
    hud_state)
        get_hud_mode
        ;;
    hud_last_event)
        if [ -f "$HUD_LASTF" ]; then
            head -n 1 "$HUD_LASTF" 2>/dev/null | tr -d '\r\n'
        else
            printf 'none'
        fi
        echo ""
        ;;
    hud_trigger)
        apply_hud "manual_test"
        ;;
    stop)
        write_sli_json "off" 0 0 || true
        stop_watcher
        unmount_sli_topbar
        rm -f "$BUSCTL_STAGE" "$SLI_BOOT_FLAG" "$LKA_BOOT_FLAG" "$HUD_BOOT_FLAG" 2>/dev/null || true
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
        if watcher_needed; then
            write_sli_json "$(get_mode)" 0 0 || true
            start_watcher
        else
            unmount_sli_topbar
        fi
        ;;
    watch)
        is_running && exit 0
        echo $$ > "$PGF"
        smack_open "$PGF"
        # kill 0 reaches this shell too: ignore TERM/INT first, stop any sleep child, and only kill 0 in our own setsid group
        _sp=""
        trap 'trap "" TERM INT; [ -n "${_sp:-}" ] && kill "$_sp" 2>/dev/null || true; [ "$(cat "$PGF" 2>/dev/null || true)" = "$$" ] && rm -f "$PGF" 2>/dev/null || true; [ "${IONIQ_SLI_PG:-0}" = "1" ] && kill 0 2>/dev/null || true; exit 0' TERM INT
        log_sli "==== SLI/FAW/LKA/HUD ignition watcher started (sli=$(get_mode), faw=$(get_faw_state), lka=$(get_lka_mode), hud=$(get_hud_mode), topbar_live=$(sli_topbar_is_live && echo 1 || echo 0), can_family=$(detect_usm_can_family), faw_family=$(detect_faw_can_family), hud_family=$(detect_hud_can_family)) ===="

        if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
            [ "$(get_mode)" != "off" ] && apply_sli "mock_boot" "$(get_mode)" >/dev/null 2>&1 || true
            faw_enabled && apply_faw "mock_boot" >/dev/null 2>&1 || true
            lka_enabled && apply_lka "mock_boot" >/dev/null 2>&1 || true
            hud_enabled && apply_hud "mock_boot" >/dev/null 2>&1 || true
            while watcher_needed; do
                sleep 10 &
                _sp=$!
                wait "$_sp" 2>/dev/null || true
                _sp=""
            done
            [ "$(cat "$PGF" 2>/dev/null || true)" = "$$" ] && rm -f "$PGF" 2>/dev/null || true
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
        if [ "$_last_ign" = "1" ] && watcher_needed; then
            (
                sleep 7
                if [ "$(query_ign_status)" = "1" ]; then
                    _cm=$(get_mode)
                    [ "$_cm" != "off" ] && apply_sli "boot_ign_on" "$_cm" >/dev/null 2>&1 || true
                    faw_enabled && apply_faw "boot_ign_on" >/dev/null 2>&1 || true
                    lka_enabled && apply_lka "boot_ign_on" >/dev/null 2>&1 || true
                    hud_enabled && apply_hud "boot_ign_on" >/dev/null 2>&1 || true
                fi
                sleep 14
                if [ "$(query_ign_status)" = "1" ]; then
                    if ! sli_topbar_is_live; then
                        _cm2=$(get_mode)
                        if [ "$_cm2" = "oem" ] || [ "$_cm2" = "can4ae" ]; then
                            apply_sli "boot_confirm" "$_cm2" >/dev/null 2>&1 || true
                        fi
                    fi
                    faw_enabled && apply_faw "boot_confirm" >/dev/null 2>&1 || true
                    hud_enabled && apply_hud "boot_confirm" >/dev/null 2>&1 || true
                fi
            ) </dev/null >/dev/null 2>&1 &
        fi

        if ! command -v dbus-monitor >/dev/null 2>&1; then
            log_sli "WARN: dbus-monitor unavailable - falling back to lightweight 5s ign_status edge check"
            while watcher_needed; do
                _cur=$(query_ign_status)
                if [ "$_cur" = "1" ] && [ "$_last_ign" != "1" ]; then
                    _last_ign=1
                    (
                        sleep 6
                        if [ "$(query_ign_status)" = "1" ]; then
                            _cm=$(get_mode)
                            [ "$_cm" != "off" ] && apply_sli "ign_on" "$_cm" >/dev/null 2>&1 || true
                            faw_enabled && apply_faw "ign_on" >/dev/null 2>&1 || true
                            lka_enabled && apply_lka "ign_on" >/dev/null 2>&1 || true
                            hud_enabled && apply_hud "ign_on" >/dev/null 2>&1 || true
                        fi
                        sleep 10
                        if [ "$(query_ign_status)" = "1" ]; then
                            faw_enabled && apply_faw "ign_confirm" >/dev/null 2>&1 || true
                        fi
                    ) </dev/null >/dev/null 2>&1 &
                elif [ "$_cur" = "0" ]; then
                    _last_ign=0
                fi
                sleep 5
            done
            [ "$(cat "$PGF" 2>/dev/null || true)" = "$$" ] && rm -f "$PGF" 2>/dev/null || true
            exit 0
        fi

        while watcher_needed; do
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
                            log_sli "ign_status transition 0 -> 1 detected; scheduling SLI/FAW/HUD in 6s"
                            (
                                sleep 6
                                if [ "$(query_ign_status)" = "1" ]; then
                                    _cm=$(get_mode)
                                    [ "$_cm" != "off" ] && apply_sli "ign_on" "$_cm" >/dev/null 2>&1 || true
                                    faw_enabled && apply_faw "ign_on" >/dev/null 2>&1 || true
                                    lka_enabled && apply_lka "ign_on" >/dev/null 2>&1 || true
                                    hud_enabled && apply_hud "ign_on" >/dev/null 2>&1 || true
                                fi
                                sleep 10
                                if [ "$(query_ign_status)" = "1" ]; then
                                    faw_enabled && apply_faw "ign_confirm" >/dev/null 2>&1 || true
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
            watcher_needed && sleep 3
        done

        [ "$(cat "$PGF" 2>/dev/null || true)" = "$$" ] && rm -f "$PGF" 2>/dev/null || true
        log_sli "watcher ended"
        ;;
    *)
        echo "Usage: $0 {off|oem|mute2s|can4ae|can|3mode_on|3mode_off|state|watcher_state|last_event|trigger|faw_on|faw_off|faw_state|faw_last_event|faw_trigger|lka_config|lka_state|lka_last_event|lka_trigger|hud_config|hud_apply|hud_state|hud_last_event|hud_trigger|watch|restart|stop}" >&2
        exit 2
        ;;
esac
