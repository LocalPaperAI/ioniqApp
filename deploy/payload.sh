#!/bin/sh
# payload.sh - Offline USB installer / live updater / log collector / uninstaller for IONIQ Tools.
# Coexists cleanly with addioCable (ioniq6-carplay): if no ioniqapp-only marker terminates early,
# hands over to payload.carplay.sh (and collects BOTH reports when generic collect/collect.txt is used!).
#
# Markers at USB stick root (also accepts .txt in any letter case, e.g. Windows "New -> Text Document"):
#   deploy-ioniqapp         patch QML on-car, install/update /rw_data/ioniqapp + service, reload Home live (NO reboot!)
#   deploy-ioniqapp-reboot  same as above, then cleanly reboot the head unit
#   collect-ioniqapp        1-step privacy-redacted diagnostic dump -> ioniqApp-bugreport.txt (NO reboot!)
#   diag-ioniqapp           alias for collect-ioniqapp (+ optional lan.sh recovery if present on stick)
#   uninstall-ioniqapp      stop service, remove unit & /rw_data/ioniqapp, reload Home live (NO reboot!)
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

usb_root=${1:-}
if [ -z "$usb_root" ] || [ ! -d "$usb_root" ]; then
    case "$0" in */*) usb_root=${0%/*} ;; *) usb_root=. ;; esac
fi
if [ ! -f "$usb_root/payload.sh" ]; then
    for d in /media/usb/*/* /media/usb/* /mnt/*; do
        [ -f "$d/payload.sh" ] && { usb_root=$d; break; }
    done
fi

# Stage static busybox if available on stick (exFAT has no execute bit)
if [ -f "$usb_root/sinon-busybox" ]; then BB="$usb_root/sinon-busybox"
elif [ -f "$usb_root/busybox" ]; then BB="$usb_root/busybox"
else BB=/bin/busybox; fi
if [ -f "$BB" ]; then
    cp "$BB" /tmp/.iqbb 2>/dev/null && chmod 755 /tmp/.iqbb && BB=/tmp/.iqbb
fi

LOG="$usb_root/IONIQAPP-INSTALL.log"
BASE=/rw_data/ioniqapp
MARKER_RO=0
usb_fsync() {
    "$BB" sync 2>/dev/null || sync 2>/dev/null || true
    for _p in "$@"; do
        [ -f "$_p" ] && dd if=/dev/null of="$_p" conv=notrunc,fsync >/dev/null 2>&1 || true
    done
    if [ -x /rw_data/ioniqapp/bin/ioniq-qmlpatch ]; then
        /rw_data/ioniqapp/bin/ioniq-qmlpatch --fsync "$@" 2>/dev/null || true
    fi
    "$BB" sync 2>/dev/null || sync 2>/dev/null || true
}
log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 0)" "$*" >> "$LOG"
    "$BB" sync 2>/dev/null || sync 2>/dev/null || true
}
reboot_hu() {
    if [ "${MARKER_RO:-0}" = "1" ]; then
        log "WARN: reboot skipped because USB marker could not be consumed (read-only stick; /run/ioniqapp_usb_done set)"
        return 0
    fi
    "$BB" sync 2>/dev/null || sync 2>/dev/null || true
    # Detach reboot into /tmp and exit payload.sh immediately so synchronous USB listeners
    # (SINON usbautomount / ERIS) release open handles on $usb_root and never deadlock
    # systemd's umount.target -> systemd-reboot.service on a black screen.
    cat > /tmp/.iq-reboot.sh <<'EOF'
#!/bin/sh
cd /tmp || exit 0
BB_BIN=${1:-/bin/busybox}
USB_MNT=${2:-}
sleep 1
"$BB_BIN" sync 2>/dev/null || sync 2>/dev/null || true
if [ -n "$USB_MNT" ]; then
    umount -l "$USB_MNT" 2>/dev/null || "$BB_BIN" umount -l "$USB_MNT" 2>/dev/null || true
fi
/bin/systemctl --no-block reboot 2>/dev/null || systemctl --no-block reboot 2>/dev/null || true
sleep 3
"$BB_BIN" sync 2>/dev/null || sync 2>/dev/null || true
/bin/systemctl --force reboot 2>/dev/null || /sbin/reboot -f 2>/dev/null || "$BB_BIN" reboot -f 2>/dev/null || reboot -f 2>/dev/null
EOF
    chmod 755 /tmp/.iq-reboot.sh 2>/dev/null || true
    if command -v setsid >/dev/null 2>&1; then
        ( cd /tmp && setsid /bin/sh /tmp/.iq-reboot.sh "$BB" "$usb_root" </dev/null >/dev/null 2>&1 & )
    elif "$BB" setsid true >/dev/null 2>&1; then
        ( cd /tmp && "$BB" setsid /bin/sh /tmp/.iq-reboot.sh "$BB" "$usb_root" </dev/null >/dev/null 2>&1 & )
    else
        ( cd /tmp && nohup /bin/sh /tmp/.iq-reboot.sh "$BB" "$usb_root" </dev/null >/dev/null 2>&1 & )
    fi
    exit 0
}

# Case-insensitive marker helpers (supports Windows 'New -> Text Document' saving <marker>.txt)
find_marker() {
    _fm_want=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    for _fm_f in "$usb_root"/*; do
        [ -f "$_fm_f" ] || continue
        _fm_b=$(basename "$_fm_f" | tr 'A-Z' 'a-z')
        if [ "$_fm_b" = "$_fm_want" ] || [ "$_fm_b" = "${_fm_want}.txt" ]; then
            printf '%s\n' "$_fm_f"
            return 0
        fi
    done
    return 1
}
has_marker() { [ -n "$(find_marker "$1")" ]; }
consume_marker() {
    _cm_want=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    for _cm_f in "$usb_root"/*; do
        [ -f "$_cm_f" ] || continue
        _cm_b=$(basename "$_cm_f" | tr 'A-Z' 'a-z')
        if [ "$_cm_b" = "$_cm_want" ] || [ "$_cm_b" = "${_cm_want}.txt" ]; then
            mv -f "$_cm_f" "$usb_root/$1.done" 2>/dev/null || rm -f "$_cm_f" 2>/dev/null || true
            if [ -f "$_cm_f" ]; then
                MARKER_RO=1
                log "WARN: failed to consume marker $_cm_f (read-only USB stick?) - writing /run/ioniqapp_usb_done and skipping reboot"
                : > /run/ioniqapp_usb_done 2>/dev/null || true
            fi
        fi
    done
}

notify_popup() {
    _t=$1; _b=$2
    if [ -x /rw_data/ioniqapp/bin/ioniq-popup.sh ]; then
        /bin/sh /rw_data/ioniqapp/bin/ioniq-popup.sh "$_t" "$_b" 9000 >/dev/null 2>&1 || true
    elif [ -f "$usb_root/ioniqapp/bin/ioniq-popup.sh" ]; then
        /bin/sh "$usb_root/ioniqapp/bin/ioniq-popup.sh" "$_t" "$_b" 9000 >/dev/null 2>&1 || true
    fi
}

chain_next() {
    [ "${IONIQAIO_NO_CHAIN:-0}" = "1" ] && return 0
    if [ -f "$usb_root/iap2/payload.sh" ]; then
        rm -f "$usb_root/payload.carplay.sh" 2>/dev/null || true
        IONIQAIO_FROM_IQ=1 /bin/sh "$usb_root/iap2/payload.sh" "$usb_root"
        return $?
    fi
    if [ -f "$usb_root/payload.carplay.sh" ]; then
        IONIQAIO_FROM_IQ=1 /bin/sh "$usb_root/payload.carplay.sh" "$usb_root"
        return $?
    fi
    if [ -f "$usb_root/payload.wifi.sh" ]; then
        /bin/sh "$usb_root/payload.wifi.sh" "$usb_root"
        return $?
    fi
    return 0
}

has_carplay_payload() {
    [ -f "$usb_root/payload.carplay.sh" ] || [ -f "$usb_root/iap2/payload.sh" ]
}

# ---- 1. UNINSTALL (top priority: live, instant rollback, zero reboot) ------------------------
if has_marker uninstall-ioniqapp || has_marker uninstall-all || has_marker uninstall; then
    COMBINED_UNINSTALL=0
    if { has_marker uninstall-all || has_marker uninstall; } && { [ "${IONIQAIO_NO_CHAIN:-0}" = "1" ] || has_carplay_payload; }; then
        COMBINED_UNINSTALL=1
    fi
    log "=== uninstall-ioniqapp start usb_root=$usb_root combined=$COMBINED_UNINSTALL ==="
    [ -x "$BASE/bin/ioniq-ota.sh" ] && /bin/sh "$BASE/bin/ioniq-ota.sh" off >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-fastboot.sh" ] && /bin/sh "$BASE/bin/ioniq-fastboot.sh" release >/dev/null 2>&1 || true
    [ -x "$BASE/bin/ioniq-bootlogo.sh" ] && /bin/sh "$BASE/bin/ioniq-bootlogo.sh" restore >/dev/null 2>&1 || true
    for _dpf in "$BASE/ssh/db.pid" /rw_data/lan/db.pid; do
        if [ -f "$_dpf" ]; then
            _dp=$(cat "$_dpf" 2>/dev/null || echo "")
            [ -n "$_dp" ] && kill "$_dp" 2>/dev/null || true
            rm -f "$_dpf" 2>/dev/null || true
        fi
    done
    pkill -f 'dropbearmulti dropbear' 2>/dev/null || true
    pkill -x dropbear 2>/dev/null || true
    if command -v iptables >/dev/null 2>&1; then
        while iptables -D INPUT -p tcp --dport 2222 -j ACCEPT 2>/dev/null; do :; done
        while iptables -D OUTPUT -p tcp --sport 2222 -j ACCEPT 2>/dev/null; do :; done
    fi
    if command -v ip6tables >/dev/null 2>&1; then
        while ip6tables -D INPUT -p tcp --dport 2222 -j ACCEPT 2>/dev/null; do :; done
        while ip6tables -D OUTPUT -p tcp --sport 2222 -j ACCEPT 2>/dev/null; do :; done
    fi
    [ -x "$BASE/bin/ioniqapp-boot.sh" ] && /bin/sh "$BASE/bin/ioniqapp-boot.sh" stop 2>/dev/null || true
    pkill -x ioniqappd 2>/dev/null || true
    pkill -x ioniqtermd 2>/dev/null || true
    for _m in \
        /app/share/AppHomeScreen/qml_eco3.0/HomeScreen/QHMI_HomeScreenMain_Advanced.qml \
        /app/share/AppHomeScreen/qml_eco3.0/component/QMenuPageNoDrag.qml \
        /app/share/AppStandbyClock/qml_eco3.0/Screen_AppStandbyClock_Confirm_Profile.qml \
        /app/share/AppStandbyClock/qml_eco3.0/Screen_AppStandbyClock_Confirm.qml \
        /app/share/Statusbar/qml_eco3.0/main.qml \
        /app/share/AppHomeScreen/qml_new2.0/HomeScreen/QHMI_HomeScreenMain_Advanced.qml \
        /app/share/AppHomeScreen/qml_new2.0/component/QMenuPageNoDrag.qml \
        /app/share/AppStandbyClock/new_qml/Screen_AppStandbyClock_Confirm_Profile.qml \
        /app/share/AppStandbyClock/new_qml/Screen_AppStandbyClock_Confirm.qml \
        /app/share/Statusbar/qml_new2.0/main.qml \
        /app/share/AppHomeScreen/qml_genesis/HomeScreen/QHMI_HomeScreenMain_Advanced.qml \
        /app/share/AppHomeScreen/qml_genesis/component/QMenuPageNoDrag.qml \
        /app/share/AppStandbyClock/qml_genesis/Screen_AppStandbyClock_Confirm_Profile.qml \
        /app/share/AppStandbyClock/qml_genesis/Screen_AppStandbyClock_Confirm.qml \
        /app/share/Statusbar/qml_genesis/main.qml \
        /app/bin/hyundaiENew.mp4; do
        while grep -qF " $_m " /proc/mounts 2>/dev/null; do umount -l "$_m" 2>/dev/null || break; done
    done
    rm -rf /run/ioniqapp /tmp/ioniqapp-qml /tmp/ioniqapp-boot.mp4 2>/dev/null || true
    if [ -f /etc/systemd/system/ioniqapp.service ] || [ -L /etc/systemd/system/multi-user.target.wants/ioniqapp.service ]; then
        mount -o remount,rw / 2>/dev/null || true
        rm -f /etc/systemd/system/multi-user.target.wants/ioniqapp.service /etc/systemd/system/ioniqapp.service
        systemctl daemon-reload 2>/dev/null || true
        "$BB" sync 2>/dev/null || sync 2>/dev/null || true
        mount -o remount,ro / 2>/dev/null || true
    fi
    if [ "$COMBINED_UNINSTALL" != "1" ]; then
        notify_popup "IONIQ Tools - Uninstalled" "IONIQ Control & Terminal removed cleanly (100% factory stock, no reboot needed)."
    fi
    rm -rf /rw_data/ioniqapp
    if [ "$COMBINED_UNINSTALL" != "1" ]; then
        pkill -x AppHomeScreen 2>/dev/null || true
    fi
    consume_marker deploy-ioniqapp
    consume_marker deploy-ioniqapp-reboot
    consume_marker collect-ioniqapp
    consume_marker uninstall-ioniqapp
    if [ "$COMBINED_UNINSTALL" != "1" ]; then
        consume_marker uninstall-all
        consume_marker uninstall
    fi
    echo "IONIQ Tools (ioniqApp) uninstalled cleanly at $(date 2>/dev/null || echo 0)." > "$usb_root/IONIQAPP-UNINSTALLED.txt" 2>/dev/null || true
    log "uninstalled cleanly (combined=$COMBINED_UNINSTALL, IONIQAPP-UNINSTALLED.txt written)"
    chain_next
    exit $?
fi

# ---- 2. PRIVACY-REDACTED LOG & BUG-REPORT COLLECTOR (no reboot) ------------------------------
WANT_IQ_COLLECT=0
GENERIC_COLLECT=0
if has_marker collect-ioniqapp || has_marker diag-ioniqapp || has_marker collect-ioniqapp-keep; then
    WANT_IQ_COLLECT=1
elif has_marker collect || has_marker logs || has_marker collect-keep; then
    WANT_IQ_COLLECT=1
    GENERIC_COLLECT=1
fi

if [ "$WANT_IQ_COLLECT" = "1" ]; then
    COLLECTOR=""
    for _c in \
        "$usb_root/ioniqapp/bin/collect_logs.sh" \
        "$usb_root/scripts/collect_ioniqapp_logs.sh" \
        /rw_data/ioniqapp/bin/collect_logs.sh; do
        [ -f "$_c" ] && { COLLECTOR="$_c"; break; }
    done
    COLLECT_OK=0
    COMBINED_COLLECT=0
    if [ "$GENERIC_COLLECT" = "1" ] && { [ "${IONIQAIO_NO_CHAIN:-0}" = "1" ] || has_carplay_payload; }; then
        COMBINED_COLLECT=1
    fi
    if [ -n "$COLLECTOR" ]; then
        if [ "$COMBINED_COLLECT" = "1" ]; then
            COLLECT_NO_POPUP=1 /bin/sh "$COLLECTOR" "$usb_root" >> "$LOG" 2>&1 && COLLECT_OK=1
        else
            COLLECT_DEFER_POPUP=1 /bin/sh "$COLLECTOR" "$usb_root" >> "$LOG" 2>&1 && COLLECT_OK=1
        fi
        if [ "$COLLECT_OK" = "1" ]; then
            log "collect: generated privacy-redacted ioniqApp-bugreport.txt + ioniqApp-logs.tar.gz + IONIQAPP-LOGS-READY.txt (combined=$COMBINED_COLLECT)"
        else
            log "collect: FAILED - no new report was written (combined=$COMBINED_COLLECT)"
        fi
    else
        log "collect: collect_logs.sh not found on stick or unit"
    fi
    if has_marker diag-ioniqapp && [ -f "$usb_root/lan.sh" ]; then
        /bin/sh "$usb_root/lan.sh" "$usb_root" >> "$LOG" 2>&1 || true
    fi
    if ! has_marker collect-ioniqapp-keep; then
        consume_marker collect-ioniqapp
        consume_marker diag-ioniqapp
    fi
    # If generic collect/logs was used on a standalone IONIQ Tools stick (no chained CarPlay), consume it here;
    # if addioCable is also present, leave generic collect intact so addioCable collects its report too!
    if [ "$GENERIC_COLLECT" = "1" ] && [ "$COMBINED_COLLECT" != "1" ]; then
        if ! has_marker collect-keep; then
            consume_marker collect
            consume_marker logs
        fi
    fi
    usb_fsync "$usb_root/ioniqApp-bugreport.txt" "$usb_root/ioniqApp-logs.tar.gz" "$usb_root/IONIQAPP-LOGS-READY.txt" "$LOG" "$usb_root/collect-ioniqapp.done" "$usb_root/collect.done" "$usb_root"
    if [ "$COLLECT_OK" = "1" ] && [ "$COMBINED_COLLECT" != "1" ]; then
        /bin/sh "$COLLECTOR" --popup-only "$usb_root" >/dev/null 2>&1 || true
    fi
    if ! has_marker deploy-ioniqapp && ! has_marker deploy-ioniqapp-reboot && ! has_marker deploy-all; then
        chain_next
        exit $?
    fi
fi

# ---- 3. INSTALL / LIVE UPDATE (zero-proprietary-input on-car QML patch + SHA check) ----------
DO_DEPLOY=0
DO_REBOOT=0
MARKER=""
if has_marker deploy-ioniqapp-reboot; then
    DO_DEPLOY=1; DO_REBOOT=1; MARKER="deploy-ioniqapp-reboot"
elif has_marker deploy-ioniqapp; then
    DO_DEPLOY=1; DO_REBOOT=0; MARKER="deploy-ioniqapp"
elif has_marker deploy-all; then
    DO_DEPLOY=1; DO_REBOOT=0; MARKER="deploy-all"
fi

if [ "$DO_DEPLOY" = "1" ]; then
    log "=== $MARKER start usb_root=$usb_root ==="

    # Early platform gate: refuse before touching /rw_data if not a writable Linux Gen5W_L unit
    if [ ! -d /app/share/AppHomeScreen ] || [ ! -w /rw_data ]; then
        log "REFUSED: unsupported or read-only target (require /app/share/AppHomeScreen and writable /rw_data) - unit untouched"
        exit 1
    fi

    if [ ! -d "$usb_root/ioniqapp" ]; then
        log "ERROR: missing ioniqapp/ directory on stick - unit untouched"
        exit 1
    fi

    # Fail-closed bundle integrity check
    if [ ! -f "$usb_root/ioniqapp/SHA256SUMS" ]; then
        log "ERROR: missing ioniqapp/SHA256SUMS on stick (fail-closed) - unit untouched"
        exit 1
    fi
    SHA256_BIN=""
    if command -v sha256sum >/dev/null 2>&1; then
        SHA256_BIN="sha256sum"
    elif "$BB" sha256sum </dev/null >/dev/null 2>&1; then
        SHA256_BIN="$BB sha256sum"
    fi
    if [ -z "$SHA256_BIN" ]; then
        log "FAIL: sha256sum missing - refusing unverified install"
        exit 1
    fi
    if ! ( cd "$usb_root/ioniqapp" && $SHA256_BIN -c SHA256SUMS >> "$LOG" 2>&1 ); then
        log "ERROR: ioniqapp/SHA256SUMS check FAILED - unit untouched"
        exit 1
    fi
    log "ioniqapp/SHA256SUMS verified OK"

    if [ ! -f "$usb_root/ioniqapp/bin/ioniq-qmlpatch" ]; then
        log "ERROR: missing ioniqapp/bin/ioniq-qmlpatch on stick - unit untouched"
        exit 1
    fi

    # Stage static ioniq-qmlpatch into /tmp (exFAT mounts have no execute permission)
    PATCHER=/tmp/.iq-qmlpatch.$$
    if ! cp -f "$usb_root/ioniqapp/bin/ioniq-qmlpatch" "$PATCHER" || ! chmod 755 "$PATCHER"; then
        rm -f "$PATCHER" 2>/dev/null || true
        log "ERROR: failed to stage ioniq-qmlpatch in /tmp - unit untouched"
        exit 1
    fi
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$PATCHER" 2>/dev/null || true

    if [ ! -f /app/share/AppHomeScreen/qml_eco3.0/HomeScreen/QHMI_HomeScreenMain_Advanced.qml ] && \
       [ ! -f /app/share/AppHomeScreen/qml_new2.0/HomeScreen/QHMI_HomeScreenMain_Advanced.qml ] && \
       [ ! -f /app/share/AppHomeScreen/qml_genesis/HomeScreen/QHMI_HomeScreenMain_Advanced.qml ]; then
        rm -f "$PATCHER" 2>/dev/null || true
        log "REFUSED: unsupported head unit (missing /app/share/AppHomeScreen/qml_{eco3.0,new2.0,genesis}) - unit untouched"
        exit 1
    fi

    WAS_INSTALLED=0
    [ -x /rw_data/ioniqapp/bin/ioniqapp-boot.sh ] && WAS_INSTALLED=1

    # Unmount any existing QML overlays across all 3 themes so ioniq-qmlpatch inspects genuine stock QML on '/'
    for _m in \
        /app/share/AppHomeScreen/qml_eco3.0/HomeScreen/QHMI_HomeScreenMain_Advanced.qml \
        /app/share/AppHomeScreen/qml_eco3.0/component/QMenuPageNoDrag.qml \
        /app/share/AppStandbyClock/qml_eco3.0/Screen_AppStandbyClock_Confirm_Profile.qml \
        /app/share/AppStandbyClock/qml_eco3.0/Screen_AppStandbyClock_Confirm.qml \
        /app/share/Statusbar/qml_eco3.0/main.qml \
        /app/share/AppHomeScreen/qml_new2.0/HomeScreen/QHMI_HomeScreenMain_Advanced.qml \
        /app/share/AppHomeScreen/qml_new2.0/component/QMenuPageNoDrag.qml \
        /app/share/AppStandbyClock/new_qml/Screen_AppStandbyClock_Confirm_Profile.qml \
        /app/share/AppStandbyClock/new_qml/Screen_AppStandbyClock_Confirm.qml \
        /app/share/Statusbar/qml_new2.0/main.qml \
        /app/share/AppHomeScreen/qml_genesis/HomeScreen/QHMI_HomeScreenMain_Advanced.qml \
        /app/share/AppHomeScreen/qml_genesis/component/QMenuPageNoDrag.qml \
        /app/share/AppStandbyClock/qml_genesis/Screen_AppStandbyClock_Confirm_Profile.qml \
        /app/share/AppStandbyClock/qml_genesis/Screen_AppStandbyClock_Confirm.qml \
        /app/share/Statusbar/qml_genesis/main.qml; do
        while grep -qF " $_m " /proc/mounts 2>/dev/null; do umount -l "$_m" 2>/dev/null || break; done
    done

    QML_TMP=/tmp/.iq-patched-qml.$$
    rm -rf "$QML_TMP"
    mkdir -p "$QML_TMP"
    PATCHED_THEMES=0
    PATCH_FAILED=0

    for _t in eco3.0 new2.0 genesis; do
        case "$_t" in
            eco3.0)
                _hd=/app/share/AppHomeScreen/qml_eco3.0
                _sd=/app/share/AppStandbyClock/qml_eco3.0
                _bd=/app/share/Statusbar/qml_eco3.0
                ;;
            new2.0)
                _hd=/app/share/AppHomeScreen/qml_new2.0
                _sd=/app/share/AppStandbyClock/new_qml
                _bd=/app/share/Statusbar/qml_new2.0
                ;;
            genesis)
                _hd=/app/share/AppHomeScreen/qml_genesis
                _sd=/app/share/AppStandbyClock/qml_genesis
                _bd=/app/share/Statusbar/qml_genesis
                ;;
        esac
        [ -f "$_hd/component/QMenuPageNoDrag.qml" ] && [ -f "$_hd/HomeScreen/QHMI_HomeScreenMain_Advanced.qml" ] || continue
        [ -d "$_sd" ] || _sd=""
        [ -d "$_bd" ] || _bd=""
        if "$PATCHER" "$_hd" "$QML_TMP/$_t" "$_sd" "$_bd" >> "$LOG" 2>&1; then
            PATCHED_THEMES=$((PATCHED_THEMES + 1))
            log "patched theme $_t OK"
        else
            PATCH_FAILED=$((PATCH_FAILED + 1))
            log "WARN: theme $_t anchor check failed"
        fi
    done

    rm -f "$PATCHER" 2>/dev/null || true
    if [ "$PATCHED_THEMES" -eq 0 ]; then
        rm -rf "$QML_TMP" 2>/dev/null || true
        log "REFUSED: stock QML anchor verification failed on this firmware (0 themes matched) - unit untouched"
        [ "$WAS_INSTALLED" = "1" ] && /bin/sh /rw_data/ioniqapp/bin/ioniqapp-boot.sh start 2>/dev/null || true
        notify_popup "IONIQ Tools - Unsupported Firmware" "Stock QML anchors did not match. No changes were made (see IONIQAPP-INSTALL.log)."
        printf '1\n' > "$usb_root/collect-ioniqapp" 2>/dev/null || true
        if { has_marker deploy || has_marker deploy-all; } && { [ "${IONIQAIO_NO_CHAIN:-0}" = "1" ] || has_carplay_payload; }; then
            consume_marker deploy-ioniqapp
            printf '1\n' > "$usb_root/collect" 2>/dev/null || true
            log "handing over to addioCable deploy despite IONIQ Tools QML refusal (collect armed)"
            "$BB" sync 2>/dev/null || sync 2>/dev/null || true
            chain_next
            exit $?
        fi
        exit 1
    fi
    log "preflight & on-car QML anchor patch OK (themes=$PATCHED_THEMES failed=$PATCH_FAILED)"

    # Stop previous daemons cleanly (waits for exit + SIGKILL) before replacing files
    [ -x /rw_data/ioniqapp/bin/ioniqapp-boot.sh ] && /bin/sh /rw_data/ioniqapp/bin/ioniqapp-boot.sh stop 2>/dev/null || true

    mkdir -p /rw_data/ioniqapp/bin /rw_data/ioniqapp/ui /rw_data/ioniqapp/qml /rw_data/ioniqapp/home
    rm -rf /rw_data/ioniqapp/omp /rw_data/ioniqapp/bin/omp /rw_data/ioniqapp/qml.new 2>/dev/null || true

    # Atomic binary copy (avoids ETXTBSY even if an old binary inode is still mapped)
    COPY_OK=1
    for f in "$usb_root/ioniqapp/bin/"*; do
        [ -f "$f" ] || continue
        bn=${f##*/}
        if ! cp -f "$f" "/rw_data/ioniqapp/bin/$bn.new" || ! chmod 755 "/rw_data/ioniqapp/bin/$bn.new" || ! mv -f "/rw_data/ioniqapp/bin/$bn.new" "/rw_data/ioniqapp/bin/$bn"; then
            log "ERROR: failed to install bin/$bn"
            COPY_OK=0
        fi
    done
    cp -f "$usb_root/ioniqapp/ui/"* /rw_data/ioniqapp/ui/ || COPY_OK=0
    # The patched Home screen: complete on the flash before it replaces the old one. A power cut must not leave
    # a half-copied QML file, which the next boot would show in place of the Home screen.
    if mkdir -p /rw_data/ioniqapp/qml.new && cp -rf "$QML_TMP/"* /rw_data/ioniqapp/qml.new/ && sync; then
        rm -rf /rw_data/ioniqapp/qml && mv /rw_data/ioniqapp/qml.new /rw_data/ioniqapp/qml || COPY_OK=0
    else
        rm -rf /rw_data/ioniqapp/qml.new 2>/dev/null
        COPY_OK=0
    fi
    # Add-ons on the stick (docs/ADDONS.md). One that is damaged or incomplete is left out; the rest still installs.
    for _a in "$usb_root/ioniqapp/addons/"*/; do
        [ -f "${_a}addon.conf" ] || continue
        _id=${_a%/}; _id=${_id##*/}; _new="/rw_data/ioniqapp/addons/.$_id.new"
        rm -rf "$_new"; mkdir -p "$_new"
        if ( cd "$_a" && $SHA256_BIN -c SHA256SUMS ) >> "$LOG" 2>&1 && cp -f "$_a"* "$_new/" && chmod 755 "$_new"/*; then
            rm -rf "/rw_data/ioniqapp/addons/$_id"
            mv "$_new" "/rw_data/ioniqapp/addons/$_id"
            log "add-on installed: $_id"
        else
            rm -rf "$_new"
            log "WARN: add-on $_id not installed (checksum or copy failed)"
        fi
    done
    rm -rf "$QML_TMP" 2>/dev/null || true
    if [ "$COPY_OK" != "1" ]; then
        log "ERROR: file copy failed - keeping marker intact"
        [ "$WAS_INSTALLED" = "1" ] && /bin/sh /rw_data/ioniqapp/bin/ioniqapp-boot.sh start 2>/dev/null || true
        exit 1
    fi

    chmod 755 /rw_data/ioniqapp/bin/* /rw_data/ioniqapp/qml/* 2>/dev/null || true
    chmod 644 /rw_data/ioniqapp/ui/* /rw_data/ioniqapp/qml/*/* 2>/dev/null || true
    printf '0\n' > /rw_data/ioniqapp/boot_attempts 2>/dev/null || true
    rm -f /rw_data/ioniqapp/boot_retries 2>/dev/null || true
    chmod 644 /rw_data/ioniqapp/boot_attempts 2>/dev/null || true
    if command -v chsmack >/dev/null 2>&1; then
        for _p in /rw_data/ioniqapp /rw_data/ioniqapp/bin /rw_data/ioniqapp/ui /rw_data/ioniqapp/qml /rw_data/ioniqapp/home /rw_data/ioniqapp/boot_attempts /rw_data/ioniqapp/bin/* /rw_data/ioniqapp/ui/* /rw_data/ioniqapp/qml/* /rw_data/ioniqapp/qml/*/*; do
            [ -e "$_p" ] && chsmack -a '_' "$_p" 2>/dev/null || true
        done
    fi

    # Seed sinon-busybox (for udhcpc/wget) into /rw_data/ioniqapp/bin/busybox if present on stick
    if [ ! -x /rw_data/ioniqapp/bin/busybox ] && [ -f "$usb_root/sinon-busybox" ]; then
        cp -f "$usb_root/sinon-busybox" /rw_data/ioniqapp/bin/busybox.new 2>/dev/null && \
        chmod 755 /rw_data/ioniqapp/bin/busybox.new 2>/dev/null && \
        mv -f /rw_data/ioniqapp/bin/busybox.new /rw_data/ioniqapp/bin/busybox 2>/dev/null && \
        { command -v chsmack >/dev/null 2>&1 && chsmack -a '_' /rw_data/ioniqapp/bin/busybox 2>/dev/null || true; } && \
        log "seeded /rw_data/ioniqapp/bin/busybox from stick"
    fi

    # Seed dropbearmulti & authorized_keys into /rw_data/lan if present on stick and missing on unit
    mkdir -p /rw_data/lan 2>/dev/null || true
    if [ ! -x /rw_data/lan/dropbearmulti ] && [ -f "$usb_root/dropbearmulti" ]; then
        cp -f "$usb_root/dropbearmulti" /rw_data/lan/dropbearmulti 2>/dev/null && chmod 700 /rw_data/lan/dropbearmulti 2>/dev/null
        log "seeded /rw_data/lan/dropbearmulti from stick"
    fi
    if [ ! -s /rw_data/lan/authorized_keys ] && [ -s "$usb_root/authorized_keys" ]; then
        cp -f "$usb_root/authorized_keys" /rw_data/lan/authorized_keys 2>/dev/null && chmod 600 /rw_data/lan/authorized_keys 2>/dev/null
        log "seeded /rw_data/lan/authorized_keys from stick"
    fi

    # Install systemd boot unit only if missing or changed (remounts / back to ro right after!)
    NEED_SVC=0
    if [ ! -f /etc/systemd/system/ioniqapp.service ] || [ ! -L /etc/systemd/system/multi-user.target.wants/ioniqapp.service ]; then
        NEED_SVC=1
    elif ! cmp -s "$usb_root/ioniqapp/systemd/ioniqapp.service" /etc/systemd/system/ioniqapp.service 2>/dev/null; then
        NEED_SVC=1
    fi
    if [ "$NEED_SVC" = "1" ]; then
        mount -o remount,rw / 2>/dev/null || true
        mkdir -p /etc/systemd/system/multi-user.target.wants
        cp -f "$usb_root/ioniqapp/systemd/ioniqapp.service" /etc/systemd/system/ioniqapp.service
        chmod 644 /etc/systemd/system/ioniqapp.service 2>/dev/null || true
        command -v chsmack >/dev/null 2>&1 && chsmack -a '_' /etc/systemd/system/ioniqapp.service 2>/dev/null || true
        ln -sf ../ioniqapp.service /etc/systemd/system/multi-user.target.wants/ioniqapp.service
        systemctl daemon-reload 2>/dev/null || true
        "$BB" sync 2>/dev/null || sync 2>/dev/null || true
        mount -o remount,ro / 2>/dev/null || true
        log "installed/updated ioniqapp.service"
    else
        log "ioniqapp.service already up to date"
    fi

    CARPLAY_DEPLOYING=0
    if { has_marker deploy || has_marker deploy-all; } && { [ "${IONIQAIO_NO_CHAIN:-0}" = "1" ] || has_carplay_payload; }; then
        CARPLAY_DEPLOYING=1
    fi

    if [ "$MARKER" != "deploy-all" ] || [ "$CARPLAY_DEPLOYING" = "0" ]; then
        consume_marker "$MARKER"
    else
        consume_marker deploy-ioniqapp
    fi

    if [ "$CARPLAY_DEPLOYING" = "1" ]; then
        # Hand over to addioCable deploy + reboot (addioCable arms unified `collect` after deploy completes).
        log "DONE: IONIQ Tools staged & ioniqapp.service enabled; handing over to addioCable deploy + reboot"
        "$BB" sync 2>/dev/null || sync 2>/dev/null || true
        if chain_next; then
            exit 0
        fi
        log "WARN: addioCable wireless deploy refused/failed - starting IONIQ Tools live instead"
        /bin/sh "$BASE/bin/ioniqapp-boot.sh" start >> "$LOG" 2>&1 || true
        pkill -x AppHomeScreen 2>/dev/null || true
        pkill -x Statusbar 2>/dev/null || true
        consume_marker deploy-all
        _skip_msg="IONIQ Tools installed and started live; wireless CarPlay/AA skipped because wireless preflight refused this unit (see INSTALL.log above)."
        log "$_skip_msg"
        printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 0)" "$_skip_msg" >> "$usb_root/INSTALL.log" 2>/dev/null || true
        usb_fsync "$LOG" "$usb_root/INSTALL.log" "$usb_root/deploy-all.done" "$usb_root"
        notify_popup "IONIQ Tools - Installed" "IONIQ Tools started live; wireless CarPlay/AA skipped (preflight refused — see INSTALL.log)."
        exit 0
    fi

    # Auto-arm collect-ioniqapp (non-empty 2B file) so next USB insert collects diagnostic logs in 1 step!
    printf '1\n' > "$usb_root/collect-ioniqapp" 2>/dev/null || true

    if [ "$DO_REBOOT" = "1" ] && [ "${MARKER_RO:-0}" != "1" ]; then
        log "installed /rw_data/ioniqapp -> rebooting as requested (collect-ioniqapp armed for next insert)"
        reboot_hu
        exit 0
    elif [ "$DO_REBOOT" = "1" ]; then
        log "WARN: reboot skipped due to read-only USB marker - starting IONIQ Tools live instead"
    fi

    # Start daemon + bind-mount QML live and reload AppHomeScreen (~3s, zero reboot!)
    /bin/sh /rw_data/ioniqapp/bin/ioniqapp-boot.sh start
    sleep 1
    health=$("$BB" wget -qO- http://127.0.0.1:8787/health 2>/dev/null || echo "no-wget")
    log "daemon health: $health"
    pkill -x AppHomeScreen 2>/dev/null || true
    pkill -x Statusbar 2>/dev/null || true
    notify_popup "IONIQ Tools - Installed" "IONIQ Control & Terminal installed live! Unplug USB stick and swipe to last Home page."
    log "DONE: IONIQ Tools installed & Home Screen reloaded (no reboot needed; collect-ioniqapp armed)"
    cat /tmp/ioniqapp-boot.log >> "$LOG" 2>/dev/null || true
    "$BB" sync 2>/dev/null || sync 2>/dev/null || true
    chain_next
    exit $?
fi

# ---- 4. Hand over to existing CarPlay / Wi-Fi payload if present -----------------------------
chain_next
exit $?
