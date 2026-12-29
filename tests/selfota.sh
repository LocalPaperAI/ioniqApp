#!/bin/sh
# tests/selfota.sh - Regression tests for the IONIQ Tools self-update helper (version compare,
# release parsing, download verification, install pre-flight refusals, daily auto-check gating).
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)

cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export IONIQAPP_BASE="$TMP/base"
export IONIQAPP_RUNDIR="$TMP/run"
export IONIQAPP_OTA_MIN_FREE_KB=1
RUNDIR="$IONIQAPP_RUNDIR"
mkdir -p "$IONIQAPP_BASE/bin" "$RUNDIR"
printf 'v2.8.63\n' > "$IONIQAPP_BASE/bin/version.txt"

SF="$REPO/backend/ioniq-selfota.sh"

# Fetcher stub: JSON fixture for the API URL, tar.gz fixture for asset URLs
FIXTURES="$TMP/fixtures"
mkdir -p "$FIXTURES/bundle/bin" "$FIXTURES/bundle/ui" "$FIXTURES/bundle/systemd"
printf 'v2.9.0\n' > "$FIXTURES/bundle/bin/version.txt"
printf '#!/bin/sh\necho payload-ok\n' > "$FIXTURES/bundle/payload.sh"
printf 'placeholder\n' > "$FIXTURES/bundle/ui/IoniqControlApp.qml"
printf 'placeholder\n' > "$FIXTURES/bundle/systemd/ioniqapp.service"
( cd "$FIXTURES/bundle" && find bin ui systemd payload.sh -type f | sort | xargs sha256sum > SHA256SUMS )
( cd "$FIXTURES" && tar -czf bundle.tar.gz bundle )
RELEASE_JSON="$FIXTURES/release.json"
cat > "$RELEASE_JSON" <<'EOF'
{
  "url": "https://api.github.com/repos/LocalPaperAI/ioniqApp/releases/1",
  "tag_name": "v2.9.0",
  "name": "v2.9.0",
  "assets": [
    { "name": "IONIQ-Tools-USB-Install.zip", "browser_download_url": "https://github.com/LocalPaperAI/ioniqApp/releases/download/v2.9.0/IONIQ-Tools-USB-Install.zip" },
    { "name": "ioniqApp-v2.9.0.tar.gz", "browser_download_url": "https://github.com/LocalPaperAI/ioniqApp/releases/download/v2.9.0/ioniqApp-v2.9.0.tar.gz" }
  ]
}
EOF
cat > "$TMP/fetch-stub" <<EOF
#!/bin/sh
# \$1 = url, \$2 = outfile
case "\$1" in
    *api.github.com*) cp "$RELEASE_JSON" "\$2" ;;
    *.tar.gz*) cp "$FIXTURES/bundle.tar.gz" "\$2" ;;
    *) printf 'stub-probe' > "\$2" ;;
esac
EOF
chmod 755 "$TMP/fetch-stub"
export IONIQAPP_FETCH_CMD="$TMP/fetch-stub"

# Source the helper with a harmless command so its functions become callable
. "$SF" state >/dev/null

# 1. version reading
[ "$(read_version)" = "v2.8.63" ] || fail "read_version got: $(read_version)"

# 2. version compare: newer / equal / suffix / unknown local
ver_is_newer "v2.8.64" "v2.8.63" || fail "v2.8.64 should be newer than v2.8.63"
ver_is_newer "v2.8.63" "v2.8.64" && fail "v2.8.63 must not be newer than v2.8.64"
ver_is_newer "v2.8.63" "v2.8.63" && fail "equal versions must not be newer"
ver_is_newer "v2.8.63" "v2.8.63-2-gabc1234" && fail "local -N-gsha must count as newer than its base tag"
ver_is_newer "v2.8.63-5-gfff" "v2.8.63" || fail "remote -N-gsha must be newer than base tag"
ver_is_newer "v2.9.0" "v2.8.99" || fail "v2.9.0 should be newer than v2.8.99"
ver_is_newer "v2.8.64" "unknown" || fail "any tag should be newer than unknown"

# 3. release parsing: picks the tag and the ioniqApp-*.tar.gz asset, not the USB zip
parse_release "$RELEASE_JSON" || fail "parse_release failed"
[ "$RELEASE_TAG" = "v2.9.0" ] || fail "RELEASE_TAG wrong: $RELEASE_TAG"
case "$RELEASE_ASSET_URL" in
    *ioniqApp-v2.9.0.tar.gz) ;;
    *) fail "RELEASE_ASSET_URL wrong: $RELEASE_ASSET_URL" ;;
esac

# 4. check: available update lands in the state file
OUT=$(do_check)
[ "$OUT" = "ok:available:v2.9.0" ] || fail "check returned: $OUT"
grep -q '"state":"available"' "$RUNDIR/selfota.json" || fail "state not available"
grep -q '"latest":"v2.9.0"' "$RUNDIR/selfota.json" || fail "latest tag missing in state"
[ -f "$RUNDIR/selfota.lastcheck" ] || fail "lastcheck stamp missing"

# 5. download: extracts, verifies SHA256SUMS and stages the bundle
OUT=$(do_download)
[ "$OUT" = "ok:ready" ] || fail "download returned: $OUT"
[ -x "$IONIQAPP_BASE/ota/extract/payload.sh" ] || fail "staged bundle has no payload.sh"
grep -q '"state":"ready"' "$RUNDIR/selfota.json" || fail "state not ready after download"

# 6. install pre-flight: tampered bundle is refused BEFORE payload.sh runs
printf 'tampered\n' > "$IONIQAPP_BASE/ota/extract/ui/IoniqControlApp.qml"
OUT=$(do_install) && fail "install accepted a tampered bundle"
[ "$OUT" = "err:checksum" ] || fail "expected err:checksum, got: $OUT"

# 7. install without a staged bundle is refused
rm -rf "$IONIQAPP_BASE/ota/extract"
OUT=$(do_install) && fail "install accepted a missing bundle"
[ "$OUT" = "err:not_downloaded" ] || fail "expected err:not_downloaded, got: $OUT"

# 8. maybe-auto: first run checks, second run inside the cooldown is a no-op
# (simulate an up-to-date car: after the earlier steps the state says an update waits for the user,
#  which maybe-auto must not override)
printf 'v2.9.0\n' > "$IONIQAPP_BASE/bin/version.txt"
rm -f "$RUNDIR/selfota.json" "$RUNDIR/selfota.lastcheck"
printf '1\n' > "$IONIQAPP_BASE/ota_autocheck"
OUT=$(do_maybe_auto)
grep -q '"state":"up_to_date"' "$RUNDIR/selfota.json" || fail "auto check did not store up_to_date"
LOG1="$IONIQAPP_BASE/logs/selfota.log"
N1=$(grep -c "auto: daily check starting" "$LOG1" 2>/dev/null || echo 0)
do_maybe_auto
N2=$(grep -c "auto: daily check starting" "$LOG1" 2>/dev/null || echo 0)
[ "$N1" = "$N2" ] || fail "cooldown not respected ($N1 -> $N2 checks)"

# 9. disabled marker: maybe-auto does nothing
rm -f "$IONIQAPP_BASE/ota_autocheck" "$RUNDIR/selfota.lastcheck"
rm -f "$LOG1"
do_maybe_auto
[ ! -f "$LOG1" ] || fail "maybe-auto ran without the ota_autocheck marker"

# 10. ctl JSON wiring: check is a background op that answers immediately
CTL="$REPO/backend/ioniqapp-ctl.sh"
OUT=$(sh "$CTL" selfota_check)
case "$OUT" in
    *'"ok":true'*) ;;
    *) fail "ctl selfota_check returned: $OUT" ;;
esac

echo "selfota: OK"
