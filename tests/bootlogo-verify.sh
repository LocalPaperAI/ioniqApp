#!/bin/sh
# tests/bootlogo-verify.sh - Regression tests for boot logo self-heal (verify/boot_watch, atomic /tmp/ani.mp4)
set -eu

REPO=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)

cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

export IONIQAPP_BASE="$TMP/base"
export IONIQAPP_RUNDIR="$TMP/run"
export IONIQAPP_MOUNTS_FILE="$TMP/mounts"
export IONIQAPP_MOCK=1
RUNDIR="$IONIQAPP_RUNDIR"
mkdir -p "$IONIQAPP_BASE" "$RUNDIR"
: > "$IONIQAPP_MOUNTS_FILE"

# Mock umount: only edits the mounts list, never touches real paths
cat > "$TMP/mock-umount" <<EOF
#!/bin/sh
[ "\$1" = "-l" ] && shift
dst="\$1"
grep -vF " \$dst " "$IONIQAPP_MOUNTS_FILE" > "$IONIQAPP_MOUNTS_FILE.n" 2>/dev/null || : > "$IONIQAPP_MOUNTS_FILE.n"
mv -f "$IONIQAPP_MOUNTS_FILE.n" "$IONIQAPP_MOUNTS_FILE"
EOF
chmod 755 "$TMP/mock-umount"
export IONIQAPP_UMOUNT_CMD="$TMP/mock-umount"

BL="$REPO/backend/ioniq-bootlogo.sh"

# Fake valid MP4 (ISO BMFF ftyp header + >= 1 KB payload) for the usb preset cache
fake_mp4() { # <file>
    printf '\000\000\000\030ftypmp42\000\000\000\000mp42isom' > "$1"
    dd if=/dev/zero bs=1024 count=2 >> "$1" 2>/dev/null || true
}

# Source the helper with a harmless command so its functions become callable
. "$BL" state >/dev/null

# 1. stock + no mount -> clean, nothing touched
OUT=$(do_verify)
[ "$OUT" = "clean" ] || fail "verify with stock state should be clean, got: $OUT"

# 2. stock + stale bind recorded -> verify unmounts it (healed:unbound_stock)
echo "tmpfs /app/bin/hyundaiENew.mp4 tmpfs ro,bind 0 0" >> "$IONIQAPP_MOUNTS_FILE"
OUT=$(do_verify)
[ "$OUT" = "healed:unbound_stock" ] || fail "expected stale bind heal, got: $OUT"
grep -qF " /app/bin/hyundaiENew.mp4 " "$IONIQAPP_MOUNTS_FILE" && fail "stale bind not removed from mounts list"

# 3. custom preset selected but not mounted (mock apply cannot mount) -> verify retries and reports
printf 'hyundaiN\n' > "$IONIQAPP_BASE/boot_logo"
OUT=$(do_verify)
[ "$OUT" = "healed:retry_failed" ] || fail "expected retry_failed for unmountable preset, got: $OUT"
# state stays (boot semantics: choice kept for the next boot)
[ "$(cat "$IONIQAPP_BASE/boot_logo")" = "hyundaiN" ] || fail "state was reset by a failed boot retry"

# 4. usb preset: /tmp/ani.mp4 clobbered after apply -> verify refreshes it atomically
fake_mp4 "$IONIQAPP_BASE/custom_boot.mp4"
printf 'usb\n' > "$IONIQAPP_BASE/boot_logo"
# stage the cache where stage_custom_to_tmpfs puts it (RUNDIR preferred in tests)
stage_custom_to_tmpfs "$IONIQAPP_BASE/custom_boot.mp4" >/dev/null
STAGED="$RUNDIR/custom_boot.mp4"
[ -f "$STAGED" ] || fail "staging the custom mp4 failed"
# simulate the unit overwriting /tmp/ani.mp4 with something else AFTER our apply
printf 'clobbered-by-early-boot-copy' > /tmp/ani.mp4
OUT=$(do_verify)
case "$OUT" in
    healed:usb|clean) ;;
    *) fail "expected usb verify outcome, got: $OUT" ;;
esac
cmp -s "$STAGED" /tmp/ani.mp4 || fail "/tmp/ani.mp4 was not refreshed to the staged content"
[ ! -e /tmp/ani.mp4.new ] || fail "atomic rename left /tmp/ani.mp4.new behind"
rm -f /tmp/ani.mp4 2>/dev/null || true

# 5. boot_watch exits on its own when clean twice (bounded, no infinite loop)
printf 'hyundaiENew\n' > "$IONIQAPP_BASE/boot_logo"   # stock
IONIQ_BOOTLOGO_WATCH_ROUNDS=6 do_boot_watch
# reached here without hanging -> pass

echo "bootlogo-verify: OK"
