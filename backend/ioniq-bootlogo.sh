#!/bin/sh
# ioniq-bootlogo.sh - Safe, reversible boot animation/logo switcher for Hyundai Gen5W_L.
# Adapted from LocalPaperAI/gen5w-n-studio (zero rootfs '/' writes, volatile ro bind-mount).
# Presets: stock (hyundaiENew), hyundaiN, hyundaiE, hyundaiNew, genesis, genesisN, kiaN, kiaE, usb
#
# For USB custom .mp4: copies to /rw_data/ioniqapp/custom_boot.mp4 (persistent) and stages onto
# tmpfs (/run/ioniqapp/custom_boot.mp4, fallback /tmp/ioniqapp-boot.mp4) before bind-mounting onto
# /app/bin/hyundaiENew.mp4 so systemd's dm-crypt auto-unmount bug on /rw_data never tears it down.
# Usage: ioniq-bootlogo.sh {apply <preset>|boot_apply|boot_watch|verify|restore|state|mounted|cached_size|usb_find}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
LOGDIR="$BASE/logs"
MOUNT_CMD=${IONIQAPP_MOUNT_CMD:-mount}
UMOUNT_CMD=${IONIQAPP_UMOUNT_CMD:-umount}
MOUNTS_FILE=${IONIQAPP_MOUNTS_FILE:-/proc/mounts}
BOOT_TARGET="/app/bin/hyundaiENew.mp4"
STATE_FILE="$BASE/boot_logo"
CUSTOM_CACHE="$BASE/custom_boot.mp4"
TMPFS_MP4="$RUNDIR/custom_boot.mp4"
ALT_TMPFS_MP4="/tmp/ioniqapp-boot.mp4"
MAX_USB_BYTES=52428800

mkdir -p "$BASE" "$LOGDIR" "$RUNDIR" 2>/dev/null || true
LOG="$LOGDIR/bootlogo.log"

log_bl() {
    printf '[%s] %s\n' "$(date '+%H:%M:%S' 2>/dev/null || echo 00:00:00)" "$*" >> "$LOG" 2>/dev/null || true
    chsmack -a '_' "$LOG" 2>/dev/null || true
}

label_floor() {
    command -v chsmack >/dev/null 2>&1 || return 0
    for _p in "$@"; do
        [ -e "$_p" ] && chsmack -a '_' "$_p" 2>/dev/null || true
    done
}

is_mounted() {
    grep -qF " $1 " "$MOUNTS_FILE" 2>/dev/null
}

unmount_all() {
    _t=$1
    _i=0
    while [ "$_i" -lt 8 ] && is_mounted "$_t"; do
        "$UMOUNT_CMD" "$_t" 2>/dev/null || "$UMOUNT_CMD" -l "$_t" 2>/dev/null || break
        _i=$((_i + 1))
    done
}

valid_preset() {
    case "$1" in
        stock|hyundaiENew|hyundaiN|hyundaiE|hyundaiNew|genesis|genesisN|kiaN|kiaE|usb) return 0 ;;
        *) return 1 ;;
    esac
}

get_state() {
    if [ -f "$STATE_FILE" ]; then
        _v=$(cat "$STATE_FILE" 2>/dev/null | tr -d '\r\n')
        if valid_preset "$_v"; then
            [ "$_v" = "hyundaiENew" ] && echo "stock" || echo "$_v"
            return
        fi
    fi
    echo "stock"
}

save_state() {
    _s=$1
    [ "$_s" = "hyundaiENew" ] && _s="stock"
    printf '%s\n' "$_s" > "$STATE_FILE"
    chmod 644 "$STATE_FILE" 2>/dev/null || true
    label_floor "$STATE_FILE"
    sync 2>/dev/null || true
}

is_valid_mp4() {
    _f=$1
    [ -f "$_f" ] && [ -r "$_f" ] || return 1
    _sz=$(wc -c < "$_f" 2>/dev/null | tr -d ' ' || echo 0)
    case "$_sz" in ''|*[!0-9]*) return 1 ;; esac
    [ "$_sz" -ge 1024 ] && [ "$_sz" -le "$MAX_USB_BYTES" ] || return 1
    # Check ISO BMFF 'ftyp' marker in bytes 4..7 (standard MP4 header)
    _magic=$(dd if="$_f" bs=1 skip=4 count=4 2>/dev/null | tr -cd 'A-Za-z')
    [ "$_magic" = "ftyp" ]
}

find_usb_mp4() {
    _mounts=$(awk '$2 ~ "^/media/usb" || $2 ~ "^/run/media" || $2 ~ "^/mnt/usb" {print $2}' /proc/mounts 2>/dev/null)
    if [ -z "$_mounts" ] && [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
        mkdir -p /tmp/mock-usb 2>/dev/null || true
        if [ ! -f /tmp/mock-usb/custom_intro.mp4 ]; then
            # Minimal valid-header 2 KB dummy MP4 for VM mock testing
            printf '\000\000\000\030ftypmp42\000\000\000\000mp42isom' > /tmp/mock-usb/custom_intro.mp4
            dd if=/dev/zero bs=1024 count=2 >> /tmp/mock-usb/custom_intro.mp4 2>/dev/null || true
        fi
        _mounts="/tmp/mock-usb"
    fi
    for _m in $_mounts; do
        [ -d "$_m" ] || continue
        for _f in "$_m"/*.mp4 "$_m"/*.MP4 "$_m"/*/*.mp4 "$_m"/*/*.MP4; do
            [ -f "$_f" ] || continue
            _bn=${_f##*/}
            case "$_bn" in ._*) continue ;; esac
            if is_valid_mp4 "$_f"; then
                printf '%s\n' "$_f"
                return 0
            fi
        done
    done
    return 1
}

# Atomic /tmp/ani.mp4 update: copy beside it, then rename over the name. An in-place `cp -f`
# truncates the file while the boot animation player may still be reading it -> glitchy or stuck
# splash ("boot logo does not load correctly"). Rename swaps the name in one step; a player that
# already opened the old file keeps its inode and simply reopens the new one next boot.
update_tmp_ani() { # <src>
    _src=$1
    [ -r "$_src" ] || return 1
    cp -f "$_src" /tmp/ani.mp4.new 2>/dev/null || return 1
    chmod 644 /tmp/ani.mp4.new 2>/dev/null || true
    label_floor /tmp/ani.mp4.new
    mv -f /tmp/ani.mp4.new /tmp/ani.mp4 2>/dev/null || { rm -f /tmp/ani.mp4.new 2>/dev/null || true; return 1; }
    label_floor /tmp/ani.mp4
    return 0
}

restore_tmp_ani() {
    [ -e /tmp/ani.mp4 ] || return 0
    unmount_all /tmp/ani.mp4
    if [ -r "$BOOT_TARGET" ]; then
        update_tmp_ani "$BOOT_TARGET" || true
    fi
}

stage_custom_to_tmpfs() {
    _src=$1
    # Check free KB on /run (tmpfs) vs file size; fallback to /tmp if /run is tight
    _fkb=$(($(wc -c < "$_src" 2>/dev/null | tr -d ' ' || echo 0) / 1024 + 2048))
    _rfree=$(df -k "$RUNDIR" 2>/dev/null | awk 'NR==2{print $4}')
    case "$_rfree" in ''|*[!0-9]*) _rfree=0 ;; esac
    if [ "$_rfree" -gt "$_fkb" ]; then
        _dst="$TMPFS_MP4"
    else
        _dst="$ALT_TMPFS_MP4"
    fi
    cp -f "$_src" "$_dst.new" 2>/dev/null || return 1
    chmod 644 "$_dst.new" 2>/dev/null || true
    mv -f "$_dst.new" "$_dst" 2>/dev/null || return 1
    label_floor "$(dirname "$_dst")" "$_dst"
    printf '%s' "$_dst"
}

do_restore() {
    if [ "${IONIQAPP_MOCK:-0}" != "1" ]; then
        unmount_all "$BOOT_TARGET"
        if is_mounted "$BOOT_TARGET"; then
            log_bl "ERROR: could not unmount $BOOT_TARGET - the custom animation stays"
            echo "err:unmount_failed"
            return 1
        fi
        restore_tmp_ani
    fi
    save_state "stock"
    rm -f "$TMPFS_MP4" "$ALT_TMPFS_MP4" 2>/dev/null || true
    log_bl "restored stock boot animation ($BOOT_TARGET)"
    echo "ok:stock"
}

do_apply() {
    _preset=$1
    _is_boot=${2:-0}
    valid_preset "$_preset" || { echo "err:invalid_preset"; return 1; }
    if [ "$_preset" = "stock" ] || [ "$_preset" = "hyundaiENew" ]; then
        do_restore
        return
    fi

    if [ "$_preset" = "usb" ]; then
        # At boot, use cached custom_boot.mp4 directly; interactively, import newer USB .mp4 if present
        if [ "$_is_boot" != "1" ]; then
            _usb_src=$(find_usb_mp4 2>/dev/null || echo "")
            if [ -n "$_usb_src" ]; then
                cp -f "$_usb_src" "$CUSTOM_CACHE.tmp" 2>/dev/null || { echo "err:copy_failed"; return 1; }
                chmod 644 "$CUSTOM_CACHE.tmp" 2>/dev/null || true
                label_floor "$CUSTOM_CACHE.tmp"
                mv -f "$CUSTOM_CACHE.tmp" "$CUSTOM_CACHE" 2>/dev/null || { echo "err:copy_failed"; return 1; }
                label_floor "$CUSTOM_CACHE"
                sync 2>/dev/null || true
                log_bl "imported USB custom boot video: $_usb_src -> $CUSTOM_CACHE"
            fi
        fi
        if ! is_valid_mp4 "$CUSTOM_CACHE"; then
            echo "err:no_usb_mp4"
            return 1
        fi
        if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
            save_state "usb"
            log_bl "MOCK applied preset=usb ($CUSTOM_CACHE)"
            echo "ok:usb"
            return 0
        fi
        _staged=$(stage_custom_to_tmpfs "$CUSTOM_CACHE" || echo "")
        if [ -z "$_staged" ] || [ ! -s "$_staged" ]; then
            echo "err:stage_failed"
            return 1
        fi
        SRC_MP4="$_staged"
    else
        SRC_MP4="/app/bin/${_preset}.mp4"
        if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
            save_state "$_preset"
            log_bl "MOCK applied preset=$_preset ($SRC_MP4)"
            echo "ok:$_preset"
            return 0
        fi
        if [ ! -f "$SRC_MP4" ] || [ ! -s "$SRC_MP4" ]; then
            echo "err:missing_preset"
            return 1
        fi
    fi

    if [ ! -f "$BOOT_TARGET" ]; then
        echo "err:missing_target"
        return 1
    fi
    unmount_all "$BOOT_TARGET"
    if [ "$_preset" != "usb" ]; then
        rm -f "$TMPFS_MP4" "$ALT_TMPFS_MP4" 2>/dev/null || true
    fi
    if ! "$MOUNT_CMD" --bind "$SRC_MP4" "$BOOT_TARGET" 2>>"$LOG"; then
        log_bl "ERROR: mount --bind $SRC_MP4 -> $BOOT_TARGET failed - the stock animation plays"
        # the old one is unmounted already: the app must show what is there (at boot the choice stays, for the next)
        [ "$_is_boot" = "1" ] || save_state "stock"
        echo "err:mount_failed"
        return 1
    fi
    "$MOUNT_CMD" -o remount,ro,bind "$BOOT_TARGET" 2>/dev/null || true
    if [ -e /tmp/ani.mp4 ]; then
        unmount_all /tmp/ani.mp4
        update_tmp_ani "$SRC_MP4" || true
    fi
    save_state "$_preset"
    log_bl "applied boot video preset=$_preset (src=$SRC_MP4 -> $BOOT_TARGET)"
    echo "ok:$_preset"
}

# Boot-time self-heal: the head unit stages /tmp/ani.mp4 (and can tear mounts down) in its own
# early-boot window that races us. verify re-asserts our choice a few times instead of hoping.
# The /tmp/ani.mp4 copy is refreshed even when the bind cannot be re-applied: the player reads
# that copy, so content wins there too. Prints "clean" when everything matches, else a heal note.
do_verify() {
    _st=$(get_state)
    if [ "$_st" = "stock" ]; then
        if is_mounted "$BOOT_TARGET"; then
            unmount_all "$BOOT_TARGET"
            log_bl "verify: state=stock but a boot-logo bind was still present - removed"
            echo "healed:unbound_stock"
            return 0
        fi
        echo "clean"
        return 0
    fi
    _healed=0
    _mounted_ok=1
    if ! is_mounted "$BOOT_TARGET"; then
        log_bl "verify: state=$_st but $BOOT_TARGET is not mounted - re-applying"
        do_apply "$_st" 1 >/dev/null 2>&1 || true
        if is_mounted "$BOOT_TARGET"; then
            _healed=1
        else
            _mounted_ok=0
            log_bl "verify: re-apply of $_st failed (see apply errors above)"
        fi
    fi
    # Keep /tmp/ani.mp4 in sync when the unit maintains a copy there (content compare, atomic refresh)
    if [ -e /tmp/ani.mp4 ]; then
        _src=""
        if [ "$_st" = "usb" ]; then
            if is_valid_mp4 "$TMPFS_MP4"; then _src="$TMPFS_MP4"
            elif is_valid_mp4 "$ALT_TMPFS_MP4"; then _src="$ALT_TMPFS_MP4"
            elif is_valid_mp4 "$CUSTOM_CACHE"; then _src=$(stage_custom_to_tmpfs "$CUSTOM_CACHE" 2>/dev/null || echo "") ; fi
        else
            [ -r "/app/bin/${_st}.mp4" ] && _src="/app/bin/${_st}.mp4"
        fi
        if [ -n "$_src" ] && [ -r "$_src" ] && ! cmp -s "$_src" /tmp/ani.mp4 2>/dev/null; then
            unmount_all /tmp/ani.mp4
            if update_tmp_ani "$_src"; then
                log_bl "verify: /tmp/ani.mp4 was clobbered after apply - refreshed from $_src"
                _healed=1
            fi
        fi
    fi
    [ "$_healed" = "1" ] && { echo "healed:$_st"; return 0; }
    [ "$_mounted_ok" = "0" ] && { echo "healed:retry_failed"; return 0; }
    echo "clean"
}

# Bounded post-boot watch: re-verify every few seconds until clean twice in a row or the window ends.
# Zero cost in the steady state (a cmp + one grep per round); always exits on its own.
do_boot_watch() {
    _rounds=${IONIQ_BOOTLOGO_WATCH_ROUNDS:-14}
    _clean=0
    _i=0
    while [ "$_i" -lt "$_rounds" ]; do
        _r=$(do_verify)
        case "$_r" in
            clean)
                _clean=$((_clean + 1))
                [ "$_clean" -ge 2 ] && return 0
                ;;
            *) _clean=0 ;;
        esac
        _i=$((_i + 1))
        sleep 3 2>/dev/null || sleep 2
    done
    log_bl "boot_watch: gave up after $_rounds rounds (state=$(get_state), mounted=$(is_mounted "$BOOT_TARGET" && echo 1 || echo 0))"
}

case "${1:-state}" in
    apply)
        do_apply "${2:-stock}" 0
        ;;
    boot_apply)
        _cur=$(get_state)
        if [ "$_cur" != "stock" ]; then
            do_apply "$_cur" 1
        else
            echo "ok:stock"
        fi
        ;;
    verify)
        do_verify
        ;;
    boot_watch)
        do_boot_watch
        ;;
    restore)
        do_restore
        ;;
    state)
        get_state
        ;;
    mounted)
        if [ "${IONIQAPP_MOCK:-0}" = "1" ]; then
            [ "$(get_state)" != "stock" ] && echo "1" || echo "0"
        else
            is_mounted "$BOOT_TARGET" && echo "1" || echo "0"
        fi
        ;;
    cached_size)
        if [ -f "$CUSTOM_CACHE" ]; then
            wc -c < "$CUSTOM_CACHE" 2>/dev/null | tr -d ' ' || echo 0
        else
            echo 0
        fi
        ;;
    usb_find)
        find_usb_mp4 2>/dev/null || echo ""
        ;;
    *)
        echo "Usage: $0 {apply <preset>|boot_apply|restore|state|mounted|cached_size|usb_find}" >&2
        exit 2
        ;;
esac
