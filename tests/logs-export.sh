#!/bin/sh
# A log export that is stopped or fails must not replace a good report or claim that logs are ready.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/usb" "$tmp/iq/logs" "$tmp/run" "$tmp/log" "$tmp/etc"
echo "keepalive 1 to port 5020: sent" > "$tmp/run/cpaac-ultra.log"

# dmesg is the last slow step; hold it there so the signal arrives in the middle of a collection.
cat > "$tmp/bin/dmesg" <<EOF
#!/bin/sh
if [ -f "$tmp/slow" ]; then : > "$tmp/in-dmesg"; sleep 2; fi
echo "fake dmesg"
EOF
chmod 755 "$tmp/bin/dmesg"
export COLLECT_RW_IQ="$tmp/iq" COLLECT_RUN_IQ="$tmp/iqrun" COLLECT_RW_OM="$tmp/om" COLLECT_RUN_OM="$tmp/run" \
    COLLECT_LOG_DATA="$tmp/log" COLLECT_ETC_DIR="$tmp/etc" COLLECT_APP_DIR="$tmp/app" COLLECT_TMP_DIR="$tmp" \
    COLLECT_NO_POPUP=1
# collect_logs.sh puts the system folders first in PATH, so the copy under test looks in ours before them.
sed "s#^PATH=/usr/sbin#PATH=$tmp/bin:/usr/sbin#" backend/collect_logs.sh > "$tmp/collect_logs.sh"
chmod 755 "$tmp/collect_logs.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }
no_temp_files() { [ -z "$(find "$tmp/usb" -name '.ioniqApp-*')" ] || fail "temporary files left on the stick"; }

# 1. A normal run writes all three files.
sh "$tmp/collect_logs.sh" "$tmp/usb" > /dev/null 2>&1 || fail "normal run"
grep -q '=== IONIQ Tools (ioniqApp) Diagnostic Summary ===' "$tmp/usb/ioniqApp-bugreport.txt" || fail "no summary"
grep -q 'keepalive 1 to port 5020' "$tmp/usb/ioniqApp-bugreport.txt" || fail "no cpaac-ultra.log"
tar -tzf "$tmp/usb/ioniqApp-logs.tar.gz" | grep -q '01-summary.txt' || fail "archive has no summary"
[ -s "$tmp/usb/IONIQAPP-LOGS-READY.txt" ] || fail "no READY file"
no_temp_files

# 2. SIGTERM (ioniqappd's timeout) ends the run and leaves the earlier report alone.
rm -f "$tmp/usb/IONIQAPP-LOGS-READY.txt"
cp "$tmp/usb/ioniqApp-bugreport.txt" "$tmp/good.txt"
cp "$tmp/usb/ioniqApp-logs.tar.gz" "$tmp/good.tar.gz"
: > "$tmp/slow"
sh "$tmp/collect_logs.sh" "$tmp/usb" > /dev/null 2>&1 &
pid=$!
i=0
while [ ! -f "$tmp/in-dmesg" ]; do
    i=$((i + 1)); [ "$i" -le 60 ] || fail "collector never reached dmesg"
    sleep 1
done
kill -TERM "$pid"
rc=0; wait "$pid" || rc=$?
rm -f "$tmp/slow"
[ "$rc" -eq 143 ] || fail "stopped run returned $rc, not 143"
cmp -s "$tmp/good.txt" "$tmp/usb/ioniqApp-bugreport.txt" || fail "stopped run replaced the good report"
cmp -s "$tmp/good.tar.gz" "$tmp/usb/ioniqApp-logs.tar.gz" || fail "stopped run replaced the good archive"
[ ! -e "$tmp/usb/IONIQAPP-LOGS-READY.txt" ] || fail "stopped run said the logs are ready"
no_temp_files

# 3. Files are filtered in the background: the report must hold the same as one after another, and of
#    two sources with one name (/tmp and the logs folder) the later one wins even when it is done first.
i=0
while [ "$i" -lt 3000 ]; do i=$((i + 1)); echo "[ $i.000] iAP2 <- 0x5200 (24 bytes)"; done > "$tmp/ioniqapp.log"
echo "later copy, mac=280feb123456" > "$tmp/iq/logs/ioniqapp.log"
mkdir -p "$tmp/om"
{ cat "$tmp/ioniqapp.log"; echo "[ 1.000] tunnel iAP2 <- 0x5201 (7 bytes)"; echo "[ 1.000] iAP2 <- 0x5200 (24 bytes) psk=MadeUp-Pass42"; } > "$tmp/om/iap2bt.log"
for jobs in 1 3; do
    COLLECT_JOBS=$jobs sh "$tmp/collect_logs.sh" "$tmp/usb" > /dev/null 2>&1 || fail "run with $jobs jobs"
    mkdir -p "$tmp/out$jobs"
    tar -xzf "$tmp/usb/ioniqApp-logs.tar.gz" -C "$tmp/out$jobs"
done
diff -r "$tmp/out1/logs" "$tmp/out3/logs" > /dev/null || fail "background filtering changed the logs"
[ "$(cat "$tmp/out3/logs/ioniqapp.log")" = "later copy, mac=280febxxxx56" ] || fail "wrong ioniqapp.log kept"
[ "$(sed '$d' "$tmp/om/iap2bt.log")" = "$(sed '$d' "$tmp/out3/logs/iap2bt.log" | tail -n 3001)" ] || fail "plain iAP2 lines changed"
grep -q 'psk=<PSK-REDACTED>' "$tmp/out3/logs/iap2bt.log" || fail "no redacted line"
if grep -rq 'MadeUp-Pass42' "$tmp/out1" "$tmp/out3"; then fail "password in the logs"; fi

# 4. The app's export passes a collector failure on instead of reporting success.
mkdir -p "$tmp/ctl"
cp backend/*.sh backend/lang_*.txt "$tmp/ctl/"
# Only the export function is under test: give it a stick, no CAN helper, and a collector that fails.
sed -n '/^cmd_logs_export() {/,/^}/p' backend/ioniqapp-ctl.sh > "$tmp/export.sh"
for want in 1 0; do
    printf '#!/bin/sh\n[ %s = 0 ] && echo report > "$1/ioniqApp-bugreport.txt"\nexit %s\n' "$want" "$want" > "$tmp/ctl/collect_logs.sh"
    out=$(
        LOG_DIR="$tmp/iq/logs"; IQ_EXTRA=""
        find_writable_usb() { echo "$tmp/usb"; }
        helper_path() { case "$1" in (collect_logs.sh) echo "$tmp/ctl/$1" ;; (*) echo /nonexistent ;; esac; }
        msg() { echo "$1"; }
        log() { :; }
        . "$tmp/export.sh"
        cmd_logs_export
    )
    case "$want:$out" in
        1:*'"ok":false'*'"error":"export_failed"'*) ;;
        0:*'"ok":true'*) ;;
        *) fail "collector exit $want gave: $out" ;;
    esac
done
echo "logs-export: ok"
