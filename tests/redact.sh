#!/bin/sh
# Shared reports must not hold Wi-Fi passwords, saved network names, the phone name or a VIN.
# All values are made up.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/iq" "$tmp/om/iap2"
hex(){ printf '%s' "$1" | od -An -v -tx1 | tr -d ' \n'; }
PSK='MadeUp-Pass42'; OLD='Older pass 77'; HOME_PSK='HomePass-99'; NET='Teststreet 12'
echo "$PSK" > "$tmp/om/iap2/ap.psk"
printf 'ssid=IONIQ6-CarPlay\npassphrase=%s\n' "$OLD" > "$tmp/om/iap2/boot.conf"
printf '%s\t%s\tWPA2\n' "$NET" "$HOME_PSK" > "$tmp/iq/wifi_saved.tsv"
cat > "$tmp/in" <<LOG
[    1.000] TX len=96 ff5a00604001010100404000405703$(hex "MadeUp-Pa")..
bplist-hex: 62706c6973743030$(hex "Testers iPhone")
dump $(hex "$HOME_PSK") $(hex "$OLD" | tr a-f A-F) $PSK
wifi_connect: ssid=[Unsaved Net] psk_len=11 ap_was_running=1
wifi_connect: connected to [Unsaved Net] ip=[192.168.1.5]
wpa_supplicant: Trying to associate with SSID '$NET'
ssid=Unsaved Net
nav road[Secret Oak St]
vin KM8ABCDEFGH123456 U5YABCDEFGH123456
12:42:35.2917  TX   0x34  fd ff ff ff ff ff ff ff
12:42:35.2952  RX   0x131  17 3d 4d 00 10 38 48 00
12:43:10.0001  TX   0x6e7  10 14 53 65 63 72 65 74
12:43:10.0002  TX   0x49b  10 14 53 65 63 72 65 74
12:43:10.0003  MCU> aa 04 00 0b 04 9b 08 10 14 53 65 63 72 65 74
12:43:39  MARK sync_on KM8ABCDEFGH123456 $PSK
addr=0x7f1234567890 bt_mac=280feb123456 Device ID is 0x280feb123456
RemBdAddr: a1b2c3d4e5f6 bd_addr=0x112233445566 BD_ADDRESS = AABBCCDDEEFF
inet6 fe80::2a0f:ebff:fe12:3456/64 scope link
  1: 000080FE00000000FFEB0F2A563412FE:1B58 000080FE00000000FFEB0F2A563412FE:C001 01
ap_vendor_elements=6b03000a01dd2200a040000200210606280feb1234560706a1b2c3d4e5f6
fw=CE_E.EUR.S5W_L.001.001.260128 ref=123e4567-e89b-12d3-a456-426614174000
LOG
bad="$PSK|$OLD|$HOME_PSK|$(hex MadeUp)|$(hex Older)|$(hex HomePass)|$(hex Testers)|$NET|Unsaved Net|Secret Oak|53 65 63 72 65 74|(KM8|U5Y)ABC|280feb123456|a1b2c3d4e5f6|112233445566|AABBCCDDEEFF"
grep -qiE "$bad" "$tmp/in"
COLLECT_RW_IQ="$tmp/iq" COLLECT_RW_OM="$tmp/om" COLLECT_RUN_OM="$tmp/run" COLLECT_TMP_DIR="$tmp" \
    sh backend/collect_logs.sh --redact-stdin < "$tmp/in" > "$tmp/out"
if grep -iE "$bad" "$tmp/out"; then exit 1; fi
grep -q 'ap_vendor_elements=<CARPLAY-IE-REDACTED>' "$tmp/out"
grep -q 'TX len=96 ff5a00604001010100404000405703<HEX-REDACTED>' "$tmp/out"
grep -q 'psk_len=11 ap_was_running=1' "$tmp/out"
grep -q 'ip=\[192.168.1.5\]' "$tmp/out"
grep -q '12:42:35.2917  TX   0x34  fd ff ff ff ff ff ff ff' "$tmp/out"
grep -q '12:42:35.2952  RX   0x131  17 3d 4d 00 10 38 48 00' "$tmp/out"
grep -q '12:43:10.0001  TX   0x6e7  <CANTP-ROAD-REDACTED>' "$tmp/out"
grep -q '12:43:10.0002  TX   0x49b  <CANTP-ROAD-REDACTED>' "$tmp/out"
grep -q '04 9b <CANTP-ROAD-REDACTED>' "$tmp/out"
grep -q '12:43:39  MARK sync_on <VIN-REDACTED> <PSK-REDACTED>' "$tmp/out"
grep -q 'addr=0x7f1234567890 ' "$tmp/out"
grep -q 'bt_mac=280febxxxx56 ' "$tmp/out"
grep -q 'Device ID is 0x280febxxxx56' "$tmp/out"
grep -q 'RemBdAddr: a1b2c3xxxxf6 bd_addr=0x112233xxxx66 BD_ADDRESS = AABBCCxxxxFF' "$tmp/out"
grep -q 'inet6 fe80::2a0f:ebff:fexx:xxxx/64 scope link' "$tmp/out"
grep -q '  1: 000080FE00000000xxxxxxxxxxxxxxxx:1B58 000080FE00000000xxxxxxxxxxxxxxxx:C001 01' "$tmp/out"
grep -q 'fw=CE_E.EUR.S5W_L.001.001.260128 ref=123e4567-e89b-12d3-a456-426614174000' "$tmp/out"
echo "redact: ok"
