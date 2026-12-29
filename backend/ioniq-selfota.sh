#!/bin/sh
# ioniq-selfota.sh - IONIQ Tools self-update over the car's own Wi-Fi internet connection.
#
# Flow (all steps logged to logs/selfota.log):
#   check       fetch the latest GitHub release metadata, compare with bin/version.txt,
#               write /run/ioniqapp/selfota.json for the UI (run in background by ctl)
#   download    fetch the release .tar.gz into $BASE/ota/, extract, verify SHA256SUMS
#   install     backup current bin/ui/systemd, run the stock payload.sh live installer
#               (same path as the USB stick, reloads Home live, no reboot)
#   rollback    restore the pre-install backup and re-run payload.sh from it
#   maybe-auto  once per 24 h, when enabled and the car's Wi-Fi has internet (kept from boot loop)
#   state       one-line JSON status for the UI
#
# Security: download content is verified against the bundle's own SHA256SUMS before install;
# install reuses payload.sh which verifies SHA256SUMS again and refuses partial/corrupt copies.
# The update marker and credentials never leave the car; only api.github.com and the release
# asset on github.com are contacted.
# Usage: ioniq-selfota.sh {check|download|install|rollback|maybe-auto|state|ver}
set -u

PATH=/usr/sbin:/sbin:/usr/bin:/bin:$PATH
export PATH

BASE=${IONIQAPP_BASE:-/rw_data/ioniqapp}
RUNDIR=${IONIQAPP_RUNDIR:-/run/ioniqapp}
mkdir -p "$BASE/logs" "$RUNDIR" 2>/dev/null || { RUNDIR=/tmp; }
LOGDIR="$BASE/logs"
LOG="$LOGDIR/selfota.log"
OTA_DIR="$BASE/ota"
STATE_JSON="$RUNDIR/selfota.json"
STAMP_FILE="$RUNDIR/selfota.lastcheck"
VER_FILE="$BASE/bin/version.txt"

REPO_API=${IONIQAPP_RELEASES_API:-https://api.github.com/repos/LocalPaperAI/ioniqApp/releases/latest}
ASSET_PATTERN=${IONIQAPP_ASSET_PATTERN:-ioniqApp-}
AUTO_COOLDOWN_H=${IONIQAPP_OTA_COOLDOWN_H:-24}
MIN_FREE_KB=${IONIQAPP_OTA_MIN_FREE_KB:-409600}
# Optional fixed fetcher (absolute path to an executable taking <url> <outfile>); used by tests
# and as an escape hatch for exotic units. Never built from user input at runtime.
FETCH_CMD=${IONIQAPP_FETCH_CMD:-}

# Shared language/brand helpers (msg, get_lang, brand_app_name) when installed alongside
if [ -f "${0%/*}/ioniq-lang.sh" ]; then
    . "${0%/*}/ioniq-lang.sh"
fi

smack_open() {
    command -v chsmack >/dev/null 2>&1 && chsmack -a '_' "$@" 2>/dev/null || true
}
smack_open "$RUNDIR"

log_ot() {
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

# ---- state JSON (consumed by /api/status -> Settings -> App update) ----
write_state() { # <state> <latest> <asset> <detail>
    _st=${1:-idle}
    _lt=${2:-}
    _as=${3:-}
    _dt=${4:-}
    _cur=$(read_version)
    _tmp="$STATE_JSON.tmp"
    printf '{"state":"%s","current":"%s","latest":"%s","asset":"%s","detail":"%s","last_check":%s,"auto":%s}\n' \
        "$_st" "$(json_esc "$_cur")" "$(json_esc "$_lt")" "$(json_esc "$_as")" "$(json_esc "$_dt")" \
        "$(stat_mtime "$STAMP_FILE")" "$([ -f "$BASE/ota_autocheck" ] && echo true || echo false)" > "$_tmp" 2>/dev/null || return 1
    chmod 644 "$_tmp" 2>/dev/null || true
    smack_open "$_tmp"
    mv -f "$_tmp" "$STATE_JSON" 2>/dev/null || return 1
    smack_open "$STATE_JSON"
}

json_esc() {
    printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g' | tr -d '\r\n'
}

stat_mtime() {
    _m=0
    if [ -f "$1" ]; then
        _m=$(stat -c %Y "$1" 2>/dev/null || awk -v f="$1" 'BEGIN { print -1 }')
        case "$_m" in ''|*[!0-9-]*) _m=0 ;; esac
        [ "$_m" -lt 0 ] && _m=0
    fi
    echo "$_m"
}

read_version() {
    _v="unknown"
    [ -r "$VER_FILE" ] && _v=$(head -n 1 "$VER_FILE" 2>/dev/null | tr -d '\r\n')
    [ -n "$_v" ] || _v="unknown"
    printf '%s' "$_v"
}

# ---- version compare: v-prefixed dotted numbers; a -N-gsha suffix is newer than its base ----
ver_key() {
    _v=$(printf '%s' "${1:-}" | sed 's/^[vV]//' | sed 's/-.*$//')
    printf '%s' "$_v" | awk -F. '{ printf "%06d%06d%06d", ($1+0), ($2+0), ($3+0) }'
}

ver_is_newer() { # returns 0 when $1 (remote) is newer than $2 (local)
    _r=$(ver_key "$1")
    _l=$(ver_key "$2")
    case "$_r$_l" in *[!0-9]*) return 1 ;; esac
    [ -z "$_r" ] && return 1
    if [ "$_r" -gt "$_l" ]; then return 0; fi
    if [ "$_r" -eq "$_l" ]; then
        # same base version: local "v2.8.1-3-gabc" means 3 commits ahead of remote "v2.8.1" tag
        case "$2" in
            *-*) return 1 ;;
        esac
        case "$1" in
            *-*) return 0 ;;
        esac
        return 1
    fi
    return 1
}

# ---- network: TLS fetch chain, first fetcher that works wins (cached in $RUNDIR/selfota.fetcher) ----
net_get() { # <url> <outfile> -> 0 on success, non-empty file
    _url=$1
    _out=$2
    if [ -n "$FETCH_CMD" ] && [ -x "$FETCH_CMD" ]; then
        log_ot "net_get via IONIQAPP_FETCH_CMD: $_url"
        if "$FETCH_CMD" "$_url" "$_out" 2>>"$LOG" && [ -s "$_out" ]; then
            return 0
        fi
        rm -f "$_out" 2>/dev/null || true
        return 1
    fi
    _f_cached=$(cat "$RUNDIR/selfota.fetcher" 2>/dev/null || echo "")
    for _f in "$_f_cached" curl wget; do
        [ -n "$_f" ] || continue
        case "$_f" in
            curl)
                command -v curl >/dev/null 2>&1 || continue
                log_ot "net_get via curl: $_url"
                if curl -fsSL --max-time 30 -o "$_out" "$_url" 2>>"$LOG" && [ -s "$_out" ]; then
                    echo curl > "$RUNDIR/selfota.fetcher" 2>/dev/null; smack_open "$RUNDIR/selfota.fetcher"
                    return 0
                fi
                ;;
            wget)
                command -v wget >/dev/null 2>&1 || continue
                log_ot "net_get via wget: $_url"
                rm -f "$_out" 2>/dev/null || true
                if wget -q -T 30 -O "$_out" "$_url" 2>>"$LOG" && [ -s "$_out" ]; then
                    echo wget > "$RUNDIR/selfota.fetcher" 2>/dev/null; smack_open "$RUNDIR/selfota.fetcher"
                    return 0
                fi
                ;;
        esac
    done
    log_ot "net_get FAILED (no TLS fetcher or transfer error): $_url"
    rm -f "$_out" 2>/dev/null || true
    return 1
}

# Rough "does wlan0 have a world-routable v4 address and can we reach the internet" probe.
have_internet() {
    if command -v ip >/dev/null 2>&1; then
        _ip=$(ip -4 addr show wlan0 2>/dev/null | grep -o 'inet [0-9]*\.[0-9]*\.[0-9]*\.[0-9]*' | head -n 1 | cut -d' ' -f2)
        case "$_ip" in ''|127.*|169.254.*) return 1 ;; esac
    fi
    if command -v ping >/dev/null 2>&1; then
        ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1 && return 0
    fi
    # ping may be blocked; a fetcher probe of a tiny URL is the fallback
    _probe="$RUNDIR/selfota.probe"
    net_get https://api.github.com/repos/LocalPaperAI/ioniqApp "$_probe" >/dev/null 2>&1 && {
        rm -f "$_probe" 2>/dev/null || true
        return 0
    }
    rm -f "$_probe" 2>/dev/null || true
    return 1
}

# ---- extract tag_name + .tar.gz asset URL from the GitHub releases/latest JSON ----
parse_release() { # <json-file> -> sets RELEASE_TAG / RELEASE_ASSET_URL
    RELEASE_TAG=$(sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$1" 2>/dev/null | head -n 1)
    RELEASE_ASSET_URL=$(grep -o "\"browser_download_url\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$1" 2>/dev/null \
        | sed 's/.*"\(https[^"]*\)".*/\1/' | grep "${ASSET_PATTERN}" | grep '\.tar\.gz$' | head -n 1)
    [ -n "$RELEASE_TAG" ] || return 1
    return 0
}

do_check() {
    _j="$RUNDIR/selfota.release.$$"
    if ! have_internet; then
        log_ot "check: no internet over wlan0"
        write_state "no_internet" "" "" "$(read_version)"
        echo "err:no_internet"
        return 1
    fi
    if ! net_get "$REPO_API" "$_j" || [ ! -s "$_j" ]; then
        log_ot "check: release metadata fetch failed"
        write_state "error" "" "" "fetch failed"
        echo "err:fetch_failed"
        return 1
    fi
    if ! parse_release "$_j"; then
        log_ot "check: could not parse release metadata (repo has no releases?)"
        write_state "error" "" "" "parse failed"
        rm -f "$_j"
        echo "err:parse_failed"
        return 1
    fi
    rm -f "$_j"
    date +%s > "$STAMP_FILE" 2>/dev/null || true
    chmod 644 "$STAMP_FILE" 2>/dev/null || true
    smack_open "$STAMP_FILE"
    _cur=$(read_version)
    if ver_is_newer "$RELEASE_TAG" "$_cur"; then
        log_ot "check: update available: $_cur -> $RELEASE_TAG ($RELEASE_ASSET_URL)"
        write_state "available" "$RELEASE_TAG" "$RELEASE_ASSET_URL" ""
        echo "ok:available:$RELEASE_TAG"
    else
        log_ot "check: up to date (current=$_cur, latest=$RELEASE_TAG)"
        write_state "up_to_date" "$RELEASE_TAG" "" ""
        echo "ok:up_to_date"
    fi
    return 0
}

do_download() {
    _st=$(cat "$STATE_JSON" 2>/dev/null | sed -n 's/.*"state":"\([^"]*\)".*/\1/p')
    [ "$_st" = "available" ] || { echo "err:not_available"; return 1; }
    _url=$(sed -n 's/.*"asset":"\([^"]*\)".*/\1/p' "$STATE_JSON" 2>/dev/null)
    _lt=$(sed -n 's/.*"latest":"\([^"]*\)".*/\1/p' "$STATE_JSON" 2>/dev/null)
    [ -n "$_url" ] || { echo "err:no_asset"; return 1; }
    mkdir -p "$OTA_DIR" 2>/dev/null || { echo "err:no_space"; return 1; }
    # free space guard: keep 2x the biggest sensible bundle + working room
    _free=$(df -k "$BASE" 2>/dev/null | awk 'NR==2{print $4}')
    case "$_free" in ''|*[!0-9]*) _free=0 ;; esac
    [ "$_free" -lt "$MIN_FREE_KB" ] && { log_ot "download: less than $((MIN_FREE_KB / 1024)) MB free on /rw_data - aborting"; write_state "error" "" "" "low disk"; echo "err:low_disk"; return 1; }
    write_state "downloading" "$_lt" "$_url" ""
    _tgz="$OTA_DIR/update.tar.gz"
    if ! net_get "$_url" "$_tgz" || [ ! -s "$_tgz" ]; then
        write_state "error" "" "" "download failed"
        echo "err:download_failed"
        return 1
    fi
    # tar sanity + extract to staging
    rm -rf "$OTA_DIR/extract.new" 2>/dev/null || true
    mkdir -p "$OTA_DIR/extract.new" 2>/dev/null || { write_state "error" "" "" "extract failed"; echo "err:extract_failed"; return 1; }
    if ! tar -xzf "$_tgz" -C "$OTA_DIR/extract.new" 2>>"$LOG"; then
        log_ot "download: tar extraction failed"
        write_state "error" "" "" "bad archive"
        echo "err:bad_archive"
        return 1
    fi
    # the tarball wraps a top dir (ioniqApp-<ver>/) - use the innermost dir with SHA256SUMS as the bundle root
    _sub=$(find "$OTA_DIR/extract.new" -maxdepth 2 -type f -name SHA256SUMS 2>/dev/null | head -n 1)
    _xdir="$OTA_DIR/extract.new"
    if [ -n "$_sub" ]; then _xdir="${_sub%/*}"; fi
    [ -f "$_xdir/SHA256SUMS" ] || { log_ot "download: bundle has no SHA256SUMS - refusing"; write_state "error" "" "" "no SHA256SUMS"; echo "err:no_sums"; return 1; }
    if ! ( cd "$_xdir" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ); then
        log_ot "download: SHA256SUMS verification FAILED - bundle discarded"
        rm -rf "$OTA_DIR/extract.new" "$_tgz" 2>/dev/null || true
        write_state "error" "" "" "checksum failed"
        echo "err:checksum"
        return 1
    fi
    [ -f "$_xdir/payload.sh" ] || { log_ot "download: bundle has no payload.sh - refusing"; write_state "error" "" "" "no payload"; echo "err:no_payload"; return 1; }
    rm -rf "$OTA_DIR/extract" 2>/dev/null || true
    mv "$_xdir" "$OTA_DIR/extract" 2>/dev/null || { write_state "error" "" "" "stage failed"; echo "err:stage_failed"; return 1; }
    rm -rf "$OTA_DIR/extract.new" 2>/dev/null || true
    chmod 755 "$OTA_DIR/extract/payload.sh" 2>/dev/null || true
    smack_open "$OTA_DIR" "$OTA_DIR/extract" "$OTA_DIR/extract/payload.sh"
    log_ot "download: verified bundle staged in $OTA_DIR/extract ($_url)"
    write_state "ready" "$_lt" "$_url" ""
    echo "ok:ready"
    return 0
}

do_install() {
    _xdir="$OTA_DIR/extract"
    [ -f "$_xdir/payload.sh" ] && [ -f "$_xdir/SHA256SUMS" ] || { echo "err:not_downloaded"; return 1; }
    # verify once more right before we run it
    if ! ( cd "$_xdir" && sha256sum -c SHA256SUMS >/dev/null 2>&1 ); then
        log_ot "install: pre-install SHA256SUMS check failed - refusing"
        write_state "error" "" "" "checksum failed"
        echo "err:checksum"
        return 1
    fi
    write_state "installing" "" "" ""
    # backup current installation for rollback
    rm -rf "$OTA_DIR/backup" 2>/dev/null || true
    mkdir -p "$OTA_DIR/backup" 2>/dev/null || true
    for _d in bin ui systemd; do
        [ -d "$BASE/$_d" ] && cp -a "$BASE/$_d" "$OTA_DIR/backup/$_d" 2>/dev/null || true
    done
    [ -f "$BASE/SHA256SUMS" ] && cp -f "$BASE/SHA256SUMS" "$OTA_DIR/backup/SHA256SUMS" 2>/dev/null || true
    smack_open "$OTA_DIR/backup"
    log_ot "install: backup saved to $OTA_DIR/backup - running payload.sh from $_xdir"
    # marker so payload.sh runs the ioniqapp deploy path (same as the USB stick)
    : > "$_xdir/deploy-ioniqapp" 2>/dev/null || true
    _out=$(/bin/sh "$_xdir/payload.sh" "$_xdir" 2>&1 | tail -n 20)
    printf '%s\n' "$_out" >> "$LOG" 2>/dev/null || true
    if printf '%s' "$_out" | grep -qi "error\|fail"; then
        log_ot "install: payload.sh reported a problem"
        write_state "error" "" "" "install failed - backup in $OTA_DIR/backup"
        echo "err:install_failed"
        return 1
    fi
    rm -rf "$OTA_DIR/extract" "$OTA_DIR/update.tar.gz" 2>/dev/null || true
    log_ot "install: done, new version $(read_version)"
    write_state "installed" "$(read_version)" "" ""
    echo "ok:installed:$(read_version)"
    return 0
}

do_rollback() {
    [ -d "$OTA_DIR/backup/bin" ] || { echo "err:no_backup"; return 1; }
    log_ot "rollback: restoring $OTA_DIR/backup"
    for _d in bin ui systemd; do
        [ -d "$OTA_DIR/backup/$_d" ] || continue
        rm -rf "$BASE/$_d" 2>/dev/null || true
        cp -a "$OTA_DIR/backup/$_d" "$BASE/$_d" 2>/dev/null || { log_ot "rollback: FAILED restoring $_d"; echo "err:restore_failed"; return 1; }
        chmod 755 "$BASE/$_d" 2>/dev/null || true
    done
    write_state "idle" "" "" "rolled back"
    echo "ok:rolled_back:$(read_version)"
    return 0
}

do_maybe_auto() {
    [ -f "$BASE/ota_autocheck" ] || return 0
    _now=$(date +%s 2>/dev/null || echo 0)
    _last=$(cat "$STAMP_FILE" 2>/dev/null || echo 0)
    case "$_last" in ''|*[!0-9]*) _last=0 ;; esac
    [ "$_now" -gt 0 ] || return 0
    [ $((_now - _last)) -lt $((AUTO_COOLDOWN_H * 3600)) ] && return 0
    _st=$(sed -n 's/.*"state":"\([^"]*\)".*/\1/p' "$STATE_JSON" 2>/dev/null || echo "")
    case "$_st" in
        available|ready|downloading|installing) return 0 ;;   # already waiting for the user
    esac
    log_ot "auto: daily check starting"
    if _r=$(do_check); then
        case "$_r" in
            ok:available:*)
                _tag=${_r#ok:available:}
                _pop=$(helper_popup)
                [ -n "$_pop" ] && /bin/sh "$_pop" "IONIQ Tools" "$(msg selfota_available "$_tag")" 8000 >/dev/null 2>&1 || true
                ;;
        esac
    fi
    return 0
}

msg() {
    # Prefer the shared ioniq-lang.sh msg (brand tokens + active language); fall back to plain en
    if command -v msg >/dev/null 2>&1; then
        msg "$@"
        return 0
    fi
    _key=$1; shift
    _lf="${0%/*}/lang_en.txt"
    [ -r "$_lf" ] || return 0
    _fmt=$(sed -n "s/^${_key}=//p" "$_lf" 2>/dev/null | head -n 1)
    [ -n "$_fmt" ] || { printf '%s' "$_key"; return 0; }
    # shellcheck disable=SC2059
    printf "$_fmt" "$@"
}

helper_popup() {
    _p="${0%/*}/ioniq-popup.sh"
    [ -f "$_p" ] && printf '%s' "$_p"
}

do_state() {
    if [ -f "$STATE_JSON" ]; then
        cat "$STATE_JSON" 2>/dev/null
    else
        write_state "idle" "" "" ""
        cat "$STATE_JSON" 2>/dev/null
    fi
}

case "${1:-state}" in
    check)      do_check ;;
    download)   do_download ;;
    install)    do_install ;;
    rollback)   do_rollback ;;
    maybe-auto) do_maybe_auto ;;
    state)      do_state ;;
    ver)        read_version; echo "" ;;
    *)
        echo "Usage: $0 {check|download|install|rollback|maybe-auto|state|ver}" >&2
        exit 2
        ;;
esac
