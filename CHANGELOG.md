# Changelog

All notable updates to **IONIQ Tools (`ioniqApp`)** are listed below in plain language, newest first. Technical implementation notes are tucked into expandable **Technical details** sections under each release.

---

## [v2.8.31] — 2026-12-26 — Short-Drive Boot Guard Resilience, Kia EV6 Wi-Fi Hardware Detection & Smart Vent-Only A/C Hold Escalation (`#37`, `#36`, `#24`)

- **Short drives and quick power cycles never disable IONIQ Tools (`#37`, contributed by `@Adrixop95`):**
  - If the car shuts off during a brief ignition toggle or quick move before the head unit reaches its 60-second settled mark, **IONIQ Tools** no longer counts that interrupted boot as a crash — so your custom Home tiles, Boot Logo, and auto-start settings stay active even after three short power cuts in a row.
  - Clearer time-limit labels (`None`, `30 min`, `60 min`, `90 min`) and translated summary labels across all 8 languages.
- **Instant, clean Wi-Fi status on Kia EV6 & Gen5W units without built-in Wi-Fi (`#36`, reported by `@zako-devops`):**
  - On head units shipped without an internal Broadcom Wi-Fi chip (such as certain Kia EV6 trims), **IONIQ Control** no longer attempts to load the internal `bcmdhd.ko` driver (`Operation not permitted`) or wait 10 seconds during status checks and scans.
  - If an `addioCable` 5 GHz USB Wi-Fi adapter is plugged in, its driver is loaded automatically; otherwise the **Wi-Fi** tab immediately displays a localized notice across all 8 languages explaining that no built-in Wi-Fi module is installed and a supported 5 GHz USB Wi-Fi adapter can be used.
- **Smart Vent-Only Climatization keeps the A/C compressor OFF when parked cabin temperature exceeds `17.5 °C` (`#24`, reported with car logs by `@MMMZZZZ`):**
  - When a parked car's cabin is warmer than `17.5 °C`, dropping the remote `TMU11` temperature request to `17.5 °C` to shut off PTC heating could cause `DATC` to turn on the A/C compressor (`0x382` `ac: true`). When live `0x382` readback detects `ac: true` after the initial Vent-Only sequence, `ioniq-rclimate.sh` now raises the `TMU11` + `0x04A0` setpoint hold to `26.5 °C` (maximum non-`HI`) before re-pulsing `AUTO OFF`, `A/C OFF`, and `HEAT OFF`, keeping both PTC heating and the A/C compressor off.
  - Adds post-command `SEATS READBACK` (`0x496`/`0x475`) logging for seat ventilation/heating diagnostics.
- **Atomic CarPlay Ultra / Apps mode switching (`addioCable#90`):**
  - Stages `/run/iap2bt/cpaac.vspi` atomically and clears any stale `cpaac.ultra.backoff` flag whenever you change **Climate & Car Page** or **CarPlay Style** in **IONIQ Control**.

<details>
<summary>Technical details</summary>

- `backend/boot_guard.sh`, `tests/boot-guard.sh`, `ui/IoniqControlApp.qml`, `ui/lang_*.js` (`#37`):
  - Distinguishes clean power-offs/short drives (`unsettled` marker cleared or rotated cleanly once a boot settles) from genuine early crashes (`boot_attempts` counter), updates time-limit labels, and translates `"Off"` on the **Split-screen EV** summary row (`IoniqControlApp.qml:5625`).
- `backend/ioniqapp-ctl.sh`, `ui/IoniqControlApp.qml`, `backend/lang_*.txt`, `ui/lang_*.js` (`#36`):
  - Adds `has_internal_brcm_wifi()` (pure-shell check of `/sys/bus/pci/devices/*/vendor` for `0x14e4` and non-empty `/sys/bus/sdio/devices/*`); `ensure_wifi_driver()` delegates to `$OM_IAP2_DIR/usb-wifi/usb-wifi.sh load` when no internal Broadcom chip is present and returns `1` in `0 ms` without invoking `insmod /lib/modules/bcmdhd.ko`.
  - Exposes `"has_hw":true|false` in `cmd_status` `"wifi"` JSON, localizes `wifi_no_radio`, `wifi_ap_busy`, and `wifi_op_busy` across all 8 locales (`de`, `en`, `es`, `fr`, `it`, `pl`, `sv`, `tr`), and renders a localized warning empty-state in Tab 3 when `!wifiHasHw`.
- `backend/ioniq-rclimate.sh`, `tests/rclimate.sh` (`#24`):
  - In `verify_vent_only_hvac_readback()`, when `0x382` reports `"ac_seen":true,"ac":true`, updates `TMU11` hold frames to `d1=25` (`26.5 °C`), transmits `$EXT_HOLD_FRAME` on C-CAN + `0x04A0 d0=25, d6=25` on M-CAN, and re-pulses `0x049F d4=63` (`AUTO OFF`), `0x049F d5=63` (`A/C OFF`), and `0x04A0 d2=247` (`HEAT OFF`). Logs `SEATS READBACK` after `seats_apply_state()`.
- `backend/ioniqapp-ctl.sh` (`addioCable#90`):
  - Writes `$IAP2_RUN/cpaac.vspi.tmp` (`chmod 644` + `chsmack -a '*'`) and atomically renames to `$IAP2_RUN/cpaac.vspi`, clearing `$IAP2_RUN/cpaac.ultra.backoff` in `cmd_carplay_ultra()` and `cmd_carplay_ultra_style()`.
</details>

---

## [v2.8.30] — 2026-12-26 — Spanish (`Español`) Language Support (`#34`)

- **Spanish (`Español`) language support (`#34`, contributed by `@zako-devops`):**
  - **IONIQ Control**, the **Live EV Split-Screen Dashboard**, the on-screen touch keyboard, and native Hyundai system pop-ups can now be switched instantly to **Español** (`Settings → Language`, persisted across reboots and automatically shared with `addioCable` CarPlay's **Vehicle / Car Page** and **Car Notices**).
  - With 8 languages now available (`English`, `Italiano`, `Français`, `Deutsch`, `Svenska`, `Türkçe`, `Polski`, `Español`), the 3-column Settings language grid displays every language cleanly on screen with zero scrolling.

<details>
<summary>Technical details</summary>

- `ui/lang_es.js`, `backend/lang_es.txt`, `ui/I18n.js`, `README.md` (`#34`):
  - Adds `618` Spanish UI strings and `131` Spanish backend/D-Bus toast strings (`i18n OK: de, en, es, fr, it, pl, sv, tr` via `scripts/check_i18n.py`) and registers `es` (`Español`) in `I18n.js`.
</details>

---

## [v2.8.29] — 2026-12-26 — Polish (`Polski`) Language Support & Faster Multi-Core Log Export (`#32`, `#33`)

- **Polish (`Polski`) language support (`#32`, contributed by `@Adrixop95`):**
  - **IONIQ Control**, the **Live EV Split-Screen Dashboard**, the on-screen touch keyboard, and native Hyundai system pop-ups can now be switched instantly to **Polski** (`Settings → Language`, persisted across reboots and automatically shared with `addioCable` CarPlay's **Vehicle / Car Page** and **Car Notices**).
  - The Settings language selector automatically switches to a clean 3-column grid now that 7 languages (`English`, `Italiano`, `Français`, `Deutsch`, `Svenska`, `Türkçe`, `Polski`) are available, so every language stays visible on screen without scrolling.
- **Faster "Export All to USB" diagnostic exports (`#33`, contributed by `@Adrixop95`):**
  - **Multi-core privacy filtering:** Log files are now privacy-redacted in parallel across available CPU cores while always leaving one core free for wireless CarPlay / Android Auto audio and video.
  - **Fast-path for repetitive CarPlay telemetry lines:** High-volume `iAP2 <- 0x5200` status lines skip redundant regex passes after checking for literal Wi-Fi passwords, cutting export time substantially on long drives while producing byte-identical redacted output.

<details>
<summary>Technical details</summary>

- `ui/lang_pl.js`, `backend/lang_pl.txt`, `ui/I18n.js`, `ui/IoniqControlApp.qml`, `README.md` (`#32`):
  - Adds `618` Polish UI strings and `131` Polish backend/D-Bus toast strings (`i18n OK: de, en, fr, it, pl, sv, tr` via `scripts/check_i18n.py`), registers `pl` (`Polski`) in `I18n.js`, and adapts `langGrid` in `IoniqControlApp.qml` to `columns: I18n.languages.length > 6 ? 3 : 2` with per-column divider margins.
- `backend/collect_logs.sh`, `tests/logs-export.sh` (`#33`):
  - Adds `redact_bg` / `redact_wait` bounded to `min(max(cpus - 1, 1), 3)` workers (overridable via `COLLECT_JOBS`), preserves deterministic overwrite order via `[ ! -e "$2" ] || redact_wait` when `/tmp/ioniqapp.log` and `$RW_IQ/logs/ioniqapp.log` share a basename, terminates background jobs in the `EXIT` trap, fast-paths secret-free `iAP2 <- 0xXXXX (N bytes)` lines in `redact_stream()`, and verifies 1-job vs 3-job byte-for-byte archive equivalence in `tests/logs-export.sh`.
</details>

---

## [v2.8.28] — 2026-12-26 — Safer USB Bug-Report Exports on Slow USB Sticks & CarPlay Beacon IE Redaction (`#31`)

- **Prevents slow USB sticks from producing an empty `ioniqApp-bugreport.txt` or overwriting a valid report if an export times out (`#31`, contributed by `@Adrixop95`):**
  - **Atomic USB export & longer timeout:** **Export Logs to USB** now builds and privacy-redacts the entire bug report into an internal temporary file first and moves it into place as `ioniqApp-bugreport.txt` only once the export finishes cleanly — so unplugging early or hitting a timeout on a slow USB drive never leaves behind a 0-byte report or overwrites an existing report on your stick.
  - **Generous export budget + clearer message:** The UI and daemon timeout for **Export Logs to USB** has been raised from 25 seconds to 75 seconds to comfortably accommodate large multi-thousand-line CAN/DLT logs on slower FAT32/exFAT flash drives, and shows a clear localized timeout message across all 6 languages (`EN`, `IT`, `DE`, `FR`, `SV`, `TR`) if an export ever exceeds that window.
  - **Accurate USB stick feedback:** Re-inserting an already-installed **IONIQ Tools** USB stick with the `logs` marker now preserves any previous report when a diagnostic collection fails and only displays the *"Diagnostics saved to USB"* popup when a non-empty `ioniqApp-bugreport.txt` was actually written.
- **Privacy redaction for CarPlay Wi-Fi Beacon Vendor Elements (`addioCable#34`):**
  - Redacts raw hex `ap_vendor_elements=` / `add_ie` CarPlay beacon configuration lines (`<CARPLAY-IE-REDACTED>`) so embedded Bluetooth/Wi-Fi MAC sub-TLVs are never exposed if an AP configuration snippet appears in a shared bug report.

<details>
<summary>Technical details</summary>

- `backend/collect_logs.sh`, `backend/ioniqapp-ctl.sh`, `backend/ioniqappd.c`, `ui/IoniqControlApp.qml`, `deploy/payload.sh`, `backend/lang_*.txt`, `tests/logs-export.sh`, `tests/redact.sh`:
  - Stages `collect_logs.sh` output into `$USB/.ioniqApp-bugreport.txt.$$.tmp` (`trap cleanup_report_tmp EXIT INT TERM`), validates `[ -s "$OUT_TMP" ]`, `usb_fsync`s the staged file, atomically `mv -f`s it to `$OUT`, and `usb_fsync`s `$USB`; adds `--popup-only` mode so `ioniqapp-ctl.sh` triggers the HMI toast only after confirming `[ -s "$u/ioniqApp-bugreport.txt" ]`, while `deploy/payload.sh` checks `[ "$rc" -eq 0 ] && [ -s "$USB/ioniqApp-bugreport.txt" ]`.
  - Raises `ioniqappd.c` child command timeout for `logs_export` (`25 s` -> `75 s`) and `IoniqControlApp.qml` `xhr.timeout` (`30000 ms` -> `80000 ms`), maps `rc == 124` to HTTP `500 {"ok":false,"error":"export_timeout","rc":124}` (`status_logs_timeout` in all 6 locales), and adds `tests/logs-export.sh` to CI (`.github/workflows/release.yml`).
  - Adds `ap_vendor_elements=` and `add_ie <idx> 00a040 <hex>` redaction rules to `redact_stream()` in `backend/collect_logs.sh` + regression assertion in `tests/redact.sh`.
</details>

---

## [v2.8.27] — 2026-12-26 — Reliable Cold-Boot Auto-Open CarPlay / Android Auto Across Initial Session Resets & Split-View Profile Loads (`addioCable#76`)

- **Fixes "Auto-Open CarPlay / Android Auto" occasionally staying on the Home Screen after a cold boot when wireless CarPlay connects in two stages (`addioCable#76`, reported with cold-boot logs by `@laserranger3000`):**
  - **What happened on cold boot:**
    1. `iap2bt` appends timestamped milestone lines (`0.0 start`, …, `40.3 carplay_start_sent`, `45.4 tunnel_carplay_start_sent`) to `/run/iap2bt/state`, whereas `ioniq-autoproj.sh` previously read the first line (`head -n 1`) instead of the latest line (`tail -n 1`), allowing the first foreground request to fire before the Wi-Fi CarPlay tunnel had finished settling.
    2. Even more importantly, on a cold boot (`~60–64 s` uptime), `AppProjection` and `UserProfileManager` finish loading your driver profile (including Split-View display geometry sync `#78`), which briefly tears down the initial CarPlay tunnel (`48.3 tunnel_end` → `ApplicationManager` returns to the Home Screen) before Session #2 reconnects cleanly ~8 seconds later (`~71.7 s` uptime). Because the watcher exited immediately after its first `screentransition.request`, it did not re-open Session #2 once it stabilized.
  - **How it is fixed:** `ioniq-autoproj.sh` now parses the latest timestamped stage in `/run/iap2bt/state`, widens the cold-boot window to ~120 s, and watches for ~15 s after opening CarPlay/Android Auto: if the session resets during cold-boot initialization and drops the display back to the Home Screen, it automatically opens Session #2 once the tunnel stabilizes — while standing down immediately if you manually tap **Home** while CarPlay/Android Auto is still active or switch to any other app.

<details>
<summary>Technical details</summary>

- `backend/ioniq-autoproj.sh`, `tests/autoproj.sh`:
  - `latest_iap2_stage()` reads `tail -n 1 "$IAP2_STATE"` and strips the leading `<elapsed_s> ` timestamp emitted by `iap2bt`'s append-mode `state()` logger (`src/main.rs:110`), and `cp_session_ready()` whitelists active Wi-Fi tunnel stages (`tunnel_*`, excluding `tunnel_end*` / `tunnel_session_closed*`) alongside wired-USB idle stages (`start`, `mfi_ok`, `adapter_found`, `listen_ok*`, `receiver_info_*`, `waiting_for_phone`).
  - Re-verifies `cp_session_ready` / `aa_session_ready` after `sleep_settle`, widens `MAX_STEPS` to `80` (`~120 s`), and adds `stabilize_after_open()` (`STABILIZE_STEPS=10` / `~15 s`, bounded by `MAX_ATTEMPTS=3`) distinguishing a cold-boot session teardown (`_s_rdy=0` or unapplied transition `_reached=0`) from a deliberate user return to `APP_HOME (11)` while `_s_rdy=1` and `_reached=1`.
  - Adds regression cases `case5` (multi-line timestamped `/run/iap2bt/state` + Session #1 `48.3 tunnel_session_closed` teardown → Session #2 `57.2 tunnel_carplay_start_sent` re-open) and `case6` (manual user return to `APP_HOME` while tunnel stays active → no second force-open) in `tests/autoproj.sh`.
</details>

---

## [v2.8.26] — 2026-12-26 — Non-Bluelink IONIQ 6 `can0` 12V Battery Fallback (`%`) & Built-In Raw SocketCAN Bus Inventory (`#28`)

- **Adds automatic `can0` 12V battery (`%`) fallback on non-Bluelink IONIQ 6 trims where `can1` is unwired (`#28`, reported with CAN captures by `@formalistanbul`):**
  - On non-Bluelink IONIQ 6 trims (such as Turkey), `can1` carries `0` packets and MICOM zeroes the `12V` voltage byte (`data[1]`) of `0x09425502` on `can0`.
  - Firmware disassembly of `260820` `AppHomeScreen` (`onCAN_data_received3DHigh`) revealed that on 29-bit CAN-FD IONIQ 6 units, `AppHomeScreen` decodes 12V auxiliary battery charge (`%`) from 11-bit **`0x410` (`ICU_BS2SoC`)** without printing a `CAN ID: 0x410` line in DLT (instead logging `AppHomeModel::slotICU_BS2SoC(int)`).
  - The Split-Screen EV Dashboard (`ioniq-evpanel.sh`) now parses `slotICU_BS2SoC(int)` directly from DLT and also accepts `/run/iap2bt/ev-12v-soc` from `addioCable v1.2.52+` raw SocketCAN `can0` (as well as any non-zero `0x0BC2FA02` byte 6 voltage), while continuing to show `12V` voltage in `V` whenever `can1` is active.
- **Adds built-in Raw SocketCAN ID Inventory (`ioniq-autoheat candump`) to CAN Bus Logger & USB Bug Reports (`#28`):**
  - Because Gen5W_L Linux does not include `candump`, **IONIQ Tools' CAN Bus Logger** previously only recorded the ~16 CAN IDs logged by Hyundai's UI in DLT.
  - Stopping **CAN Bus Logger** or tapping **Export Logs to USB** now automatically appends a privacy-redacted 3-second **Raw SocketCAN ID Inventory** across `can0`/`can1`/`can2` (and you can also run `/rw_data/ioniqapp/bin/ioniq-autoheat candump 10` directly in **IONIQ Terminal**), listing every raw arbitration ID and per-byte `min..max` range on the physical bus.

<details>
<summary>Technical details</summary>

- `backend/ioniq-evpanel.sh`, `tests/rclimate.sh`:
  - `one()` and `digest()` now extract `slotICU_BS2SoC(int)` lines emitted by `AppHomeScreen::onCAN_data_received3DHigh` (`0x9432d9` -> `0x719195`, validating `1..100 %` into `b12`), clamp raw `0x410` `b[3]` to `1..100`, extract non-zero `v12` (`6.0..16.0 V`) from `0x257` / `0x09425502` `b[2]` or `0x0bc2fa02` `b[7]`, and read `b12:ev-12v-soc` in `bridge_vals()`.
- `backend/ioniq-autoheat.c`, `backend/ioniq-canlog.sh`, `backend/collect_logs.sh`:
  - Adds `cmd_candump(int secs)` (`1..30 s`, default `3 s`) using `PF_CAN` / `SOCK_RAW` (`CAN_RAW_FD_FRAMES` enabled, `ifindex=0`) with per-`(ifindex, raw_id)` `first`/`last`/`min..max` byte aggregation and automatic payload redaction on CAN-TP street-name (`0x6E7`, `0x49B`) and OBD/UDS (`0x7DF`, `0x7E0..0x7EF`) IDs.
  - Appends `ioniq-autoheat candump 3` to `collect_logs.sh` (`ioniqApp-bugreport.txt`) and `ioniq-canlog.sh off`, plus `SIG  ICU_BS2SoC=<pct>%` decoding in `ioniq-canlog.sh`.
</details>

---

## [v2.8.25] — 2026-12-26 — Fix `IONIQ Control` Showing "Service Offline" / All Switches Appearing Off When `addioCable` Is Installed (`#20`, `#29`)

- **Fixes `IONIQ Control` displaying *"Service offline"* and showing all toggles in their default OFF state on `v2.8.22`–`v2.8.24` (`#20`, `#29`, reported with screenshots and logs by `@blfarkas` and `@laserranger3000`):**
  - **What happened:** On head units where `addioCable` (Wireless CarPlay / Android Auto) is installed alongside **IONIQ Tools** (`v2.8.22`–`v2.8.24`, bundled in `addioCable v1.2.49`–`v1.2.50`), all saved background features (Auto-Open CarPlay / Android Auto, Auto-Heated & Ventilated Seats, Remote Climate, Fast Boot, Star Button, Speed-Limit Assist, EV Split-Screen Dashboard) continued running normally in the background, and changing settings still saved on disk — **but** the live status check (`GET /api/status`) aborted before returning the current settings to the screen. As a result, **IONIQ Control** showed *"Service offline"*, displayed every toggle as OFF, and did not visually update switches when tapped.
  - **How it is fixed:** The status controller now uses the initialized `/run/ioniqapp` cache directory properly when caching CarPlay Ultra readiness and Hyundai Split-Screen state, restoring instant live status updates and switch feedback in **IONIQ Control** without losing any of your existing saved settings.

<details>
<summary>Technical details</summary>

- `backend/ioniqapp-ctl.sh`, `tests/rclimate.sh`:
  - `ioniqapp-ctl.sh` runs under `set -u` and defines `RUN_IQ=${IONIQAPP_RUNDIR:-/run/ioniqapp}` (line 19). `check_carplay_ultra_ready_into()` and `check_carplay_split_screen_into()` (introduced in `v2.8.22` for `addioCable#74` pre-flight checks) referenced `$RUNDIR/cp_ultra_ready.cache` and `$RUNDIR/cp_wt_split.cache` instead of `$RUN_IQ`, which went uncaught in mock-only tests (`IONIQAPP_MOCK=1` returned early before touching `$RUNDIR`) and caused `/bin/sh` to abort `cmd_status` with `RUNDIR: unbound variable` (`rc=1` -> `HTTP 500 {"ok":false,"error":"ctl_failed","rc":1}`) whenever `/rw_data/om/iap2/libcpaac.so` + `vspi.bplist` or `/Data/mnt-wt/shared/public/wt.itz` existed on a real unit.
  - Replaces `$RUNDIR` with `$RUN_IQ` in `check_carplay_ultra_ready_into()` and `check_carplay_split_screen_into()`, defines `RUNDIR="$RUN_IQ"` at initialization so both variable names remain valid under `set -u`, makes `IAP2_RUN`, `OM_IAP2_DIR`, and `WT_ITZ_PATH` overridable for automated host/CI testing, and adds a full non-mock (`IONIQAPP_MOCK=0`) `cmd_status` + `carplay_ultra_style` JSON validation regression test in `tests/rclimate.sh`.
</details>

---

## [v2.8.24] — 2026-12-26 — Keep Split-Screen EV Dashboard Selected & Fix Fast Boot on `/navi2` OTA Navigation Partitions (`#26`, `#27`)

- **Keeps the Split-Screen EV Dashboard selected instead of unexpectedly jumping back to Map / Media / another widget (`#26`, reported with logs by `@MMMZZZZ`):**
  - On 4 GB Gen5W_L head units (`QHMI_RingList4G.qml`), swiping Split-Screen with your finger cleared QtQuick's live index binding on the widget carousel, and every time CarPlay started or stopped audio or Turn-by-Turn navigation (`AssistantWindow` dynamically showing/hiding the Media or Map card via `isListReady`), QtQuick reset the Split-Screen carousel to card `0` instead of staying on your **IONIQ Tools EV Dashboard**.
  - In addition, when the EV Dashboard was placed on a stock C++ widget slot such as **`EV` (`PHEVWidget`)**, tapping the dashboard's bottom tiles or controls still forwarded ghost touch coordinates to the hidden stock widget underneath (triggering its invisible *"View More"* / *"Nearby Station"* buttons).
  - Both issues are now fixed (`SPLITPATCH_VER=3`, refreshed automatically on boot): Split-Screen stays locked onto the EV Dashboard across CarPlay audio/navigation changes, screen switches, and reboots, and taps on the EV Dashboard are never forwarded to the replaced stock widget underneath.
- **Fixes Fast Boot ("Navigation in background") on cars running the `/navi2` OTA navigation partition (`#27`, reported with logs by `@MMMZZZZ`):**
  - Gen5W_L stores two A/B navigation partitions (`/navi` and `/navi2`) and switches `/update/activeNaviPath` to **`/navi2/Bin/AppNavi`** after an OTA map/firmware update. Previously, Fast Boot only deferred `/navi/Bin/AppNavi*`, so on `/navi2` cars the 144 MB navigation binary still loaded synchronously during cold boot (`~54 s` hardware Hyundai logo before jumping straight to 100% with **Navigation** already lit, while soft reboots showed the progress screen early with **Navigation** dimmed).
  - `ioniq-fastboot.sh` now reads `/update/activeNaviPath`, defers both `/navi` and `/navi2` cleanly during cold boot, restores the ~15–20 s faster cold-boot transition to the progress/Home screen with **Navigation** dimmed until background launch completes, and launches the active `/navi` or `/navi2` binary afterwards.

<details>
<summary>Technical details</summary>

- `backend/ioniq-qmlpatch.c`, `patch/patch_qml.py`, `systemd/ioniqapp-boot.sh` (`SPLITPATCH_VER=3`):
  - `patch_ringlist()` (`QHMI_RingList.qml` and `QHMI_RingList4G.qml`) guards `idMouseArea`'s `onClicked`, `onPressed`, `onReleased`, `onPositionChanged`, `onPressAndHold`, and `onCanceled` handlers whenever `load.item && load.item.omPanel` is true so `currentPluginCliched`, `currentPluginPosPressed`, `currentPluginPosReleased`, `currentPluginPosChanged`, and `KEY_EVT_WIDGET_RELEASED` are never dispatched to the replaced C++ widget (`PHEVWidget::sendEventToWidgets` `y >= 534..624` hit-boxes), forwarding only clean non-moving taps to `load.item.omTap(mouseX, mouseY)`.
  - `patch_ringlist4g()` (`QHMI_RingList4G.qml`) re-establishes `myList.currentIndex = Qt.binding(function(){return AWModel.awListCurrentIndex})` at the end of interactive flicks (`onMovingChanged`), restores `positionViewAtIndex(_omIdx, PathView.Center)` + `Qt.binding` inside `onModelChanged` when `ListAWPluginData::setValue` toggles `AWModel.isListReady` (`false -> true`, which otherwise resets `QQuickPathView::currentIndex` to `0` even when `newIdx == oldIdx` and `currentAWListIndexChanged` is not emitted), and adds `Connections(AWModel).onCurrentAWListIndexChanged` for programmatic `AssistantWindowModel4G::setAWListCurrentIndex(..., jumpDirect=false)` updates.
- `backend/ioniq-fastboot.sh`, `tests/fastboot.sh`, `backend/collect_logs.sh`, `.github/workflows/release.yml`:
  - `active_navi_bin()` resolves the active binary from `/update/activeNaviPath` (supporting `/navi/Bin/AppNavi` and `/navi2/Bin/AppNavi`, keeping the configured OTA target across early boot before `/navi2` mounts, and falling back to whichever slot exists on disk).
  - `hide_navi()` and `unmount_navi_binds()` bind-hide and unmount all mounted slots in `$NAVI_SLOTS`, holding `/run/om_navlate.held` once `active_sign_bound` succeeds, and `release_navi_and_launch()` passes `string:$_nbin` to `com.lge.avn.applauncher.request.launch`.
  - Adds `tests/fastboot.sh` to CI and logs `/update/activeNaviPath` + `/navi*/Bin/AppNavi*` in `collect_logs.sh`.
</details>

---

## [v2.8.23] — 2026-12-26 — Fix Auto-Open CarPlay / Android Auto on Boot & Ignition Wake (`addioCable#76`)

- **Fixes "Auto-Open CarPlay / Android Auto" staying on the Home Screen after head-unit boot (`addioCable#76`, reported with logs by `@laserranger3000`):**
  - On Gen5W_L firmware (`260128` / `260820`), querying which screen is currently visible on the infotainment display requires passing the front-display plane (`1`) to `ApplicationManager`. Without that argument, the watcher never saw that the head unit had reached the Home Screen and stood down without opening CarPlay or Android Auto even after wireless projection connected.
  - The watcher now queries the front display plane properly, waits until a wireless CarPlay session has completed its initial stream startup (`startSession` / `tunnel_start`) so it never switches prematurely onto a blank screen mid-handshake, and continues standing down immediately if you have already opened Radio, Media, Map, Setup, or any other screen yourself.
- **Includes CarPlay Ultra keepalive & backoff markers in 1-step USB diagnostic bundles:**
  - `collect_logs.sh` now captures `cpaac-ultra.log`, `cpaac.ultra.backoff`, `cpaac.split`, and `/run/iap2bt/state` when `addioCable` is installed alongside **IONIQ Tools**.

<details>
<summary>Technical details</summary>

- `backend/ioniq-autoproj.sh`, `tests/autoproj.sh`, `.github/workflows/release.yml`:
  - `ask_appmgr_i32()` now forwards method arguments (`"$@"`) to `dbus-send`, and all calls to `com.lge.avn.appmanager.info.ask_drawing_application` and `ask_appmanager_application` pass `int32:1` (verified against `/app/bin/ApplicationManager`'s embedded QtDBus XML introspection `<arg direction="in" type="i" name="plane"/>`, where zero-arg calls fail with `org.freedesktop.DBus.Error.UnknownMethod`).
  - Adds `cp_session_ready()`, gating wireless CarPlay foreground transition (`com.lge.avn.appmanager.screentransition.request int32:304 int32:110 int32:41 int32:1 int32:0`) while `/run/iap2bt/state` indicates an in-flight Bluetooth/RTSP `SETUP` stage prior to `tunnel_start` (leaving wired USB CarPlay `waiting_for_phone` / no `iap2bt` immediate), and widens `MAX_STEPS` from `50` (`~75 s`) to `60` (`~90 s`).
  - Adds `tests/autoproj.sh` with a strict QtDBus signature mock covering `int32:1` plane enforcement, `APP_STANDBY (10)` → `APP_HOME (11)` → `tunnel_start` CarPlay transition, `ask_appmanager_application` fallback, non-Home stand-down invariant, and Wireless Android Auto `:5288` (`:14A8`) socket verification.
- `backend/collect_logs.sh`: Collects `/run/iap2bt/cpaac.ultra.log` (`cpaac-ultra.log`) and records `/run/iap2bt/{cpaac.ultra.backoff,cpaac.ultra.split_force,cpaac.split,state}` in `01-summary.txt`.
</details>

---

## [v2.8.22] — 2026-12-26 — Explicit `AUTO OFF + A/C OFF` & Live `0x382` CAN Readback for Hot-Weather Summer Vent-Only (`#24`), plus CarPlay `Ultra` Pre-Flight Checks & Setup Dialog (`addioCable#74`)

- **Explicitly exits `AUTO` mode (`0x049F d4=0x3F`) and verifies live `A/C` status on CAN (`0x382`) during Summer Vent-Only — including `27 – 35+ °C` summer days (`#24`, feedback from `@MMMZZZZ`):**
  - Clarifies and strengthens how Vent-Only keeps the A/C compressor off on hot days (`> 26 °C`): the C-CAN `0x039B` temperature byte (`17.5 – 26.5 °C`, now raised to the full non-`HI` ceiling `26.5 °C` / `0x19`) is **only** used to clear `LO` / `HI` / `Front Defrost` on C-CAN (since Hyundai's `0x039B` protocol has no `A/C OFF` bit), **not** as the way to keep A/C off.
  - **Remote Climate** now explicitly sends **`AUTO OFF` (`0x049F d4=0x3F`)** right before manual blower, **`A/C OFF` (`0x049F d5=0x3F`)**, and **`PTC HEAT OFF` (`0x04A0 d2=0xF7`)**, then reads back live `DATC` status (`0x382` `DATC_AcDisp` & `DATC_AutoDisp`, `0x384` blower, `0x380` target) via `ioniq-autoheat probe`, logs the decoded readback to `remote-climate.log`, and automatically retries `AUTO OFF + A/C OFF + HEAT OFF` if `DATC` still reports `A/C = ON`.
- **Adds CarPlay `Ultra` pre-flight compatibility checks, live Split-Screen detection, and a first-time setup checklist popup (`addioCable#74`, suggested by `@MMMZZZZ`):**
  - Before enabling **`Ultra`** under **CarPlay Climate Style**, **IONIQ Control** now checks that **`addioCable v1.2.48+`** is installed (preventing users on older versions from hitting `#74` pairing or Split-Screen layout issues) and detects live whether Hyundai's **Use Split Screen** (`1280×720`) is currently turned ON.
  - Tapping **`Ultra`** opens an OEM-styled **`Enable CarPlay Ultra?`** confirmation dialog showing live full-screen (`1920×720`) vs Split-Screen (`1280×720` `Apps` adaptation) status alongside the 3-step one-time iPhone **Forget This Car** + Bluetooth re-pairing checklist, and displays an amber reminder on the style row whenever `Ultra` is active while Hyundai Split Screen is ON.

<details>
<summary>Technical details</summary>

- `backend/ioniq-autoheat.c`: Captures `d382[8]` on `0x382` / `0x0E038201` and decodes `DATC_AutoDisp` (`d[5] bits 3:2`), `DATC_AcDisp` (`d[6] bits 1:0`), `intake` (`d[6] bits 3:2`), `DATC_MainBlowerDisp` (`0x384 d[3] bits 3:0`), and `driver_target_c` (`0x380 d[3]`), exposing `ac_seen`, `ac`, `auto_seen`, `auto`, `recirc_seen`, `recirc`, `blower_seen`, `blower`, `target_seen`, and `target_c` inside `cmd_probe()`'s `"hvac"` JSON object. Covered in `--selftest`.
- `backend/ioniq-rclimate.sh`, `tests/rclimate.sh`: Raises `vent_only_target_d1()`'s upper non-`HI` clamp from `24` (`26.0 °C`) to `25` (`26.5 °C`, `0x19`, highest non-`HI` value below `0x1A` `HI` on EU Type-B `DATC`); adds explicit `0x049F d4=0x3F` (`AUTO OFF`) pulse before blower + `A/C OFF` (`0x049F d5=0x3F`) + `HEAT OFF` (`0x04A0 d2=0xF7`); adds `verify_vent_only_hvac_readback()` to log decoded `0x382`/`0x384`/`0x380` state after `2 s` and execute 1 bounded `AUTO OFF + A/C OFF + HEAT OFF` retry when `"ac_seen":true,"ac":true`.
- `backend/ioniqapp-ctl.sh`, `ui/IoniqControlApp.qml`, `ui/lang_{de,fr,it,sv,tr}.js`, `backend/lang_{en,de,fr,it,sv,tr}.txt`: Adds zero-fork tmpfs-cached `check_carplay_ultra_ready_into()` (`libcpaac.so` `cpaac.split` symbol/string check) and `check_carplay_split_screen_into()` (`/run/iap2bt/cpaac.split` → `/rw_data/om/iap2/vs_split` → `/Data/mnt-wt/shared/public/wt.itz` `/node/APP_SETTING_CONNECTIVITY_APPLE_CARPLAY_SS`), exposes `"ultra_ready"` and `"split_screen"` in `/api/status`, gates `cmd_carplay_ultra_style` (`extra=ultra`) on `ultra_ready`, and adds `ultraModalVisible` in QML across all 6 languages.
</details>

---

## [v2.8.21] — 2026-12-26 — Latched C-CAN `0x039B` Replacement for Summer Vent-Only, Ignition Seat-Cooling Handoff Fix, and Extended-Cycle OBC Wakeup Fix (`#24`)

- **Keeps `Smart` / `Always` Summer Vent-Only latched in the HVAC controller instead of reverting to `27 °C (HI) + Front Defrost` (`#24`, tested in-car & root-caused with `@MMMZZZZ`):**
  - During a Bluelink remote climate session, the head unit's Micom keeps repeating Bluelink's periodic C-CAN climate request (`0x039B`, every `200 ms`) for the entire parked session, which previously overrode M-CAN panel commands and kept Max Heating (`27.0 °C / HI` + front windshield defrost) active.
  - **Remote Climate** now waits until `TmsRemoteApp` finishes sending its own `0x039B` hold frame (`3 – 11 s` after remote start), then replaces the latched `0x039B` C-CAN target with an **ambient-matched temperature** (matching the outside temperature clamped to **`17.5 °C – 26.0 °C`**, with `defrost = 0`) and carries that replacement across **all extended climatization cycles** (`Cycle 2+`), while also turning off the rear defogger and heated steering wheel.
- **Fixes Remote Climate turning off driver/passenger seat heating or cooling just set by Ignition Auto-Comfort when starting the car (`#24`):**
  - Previously, switching the car ON after a remote climate session could cause **Remote Climate**'s cleanup pulse (`0x04A2` `0x22` = both front seats OFF) to arrive `1 – 2 s` *after* **Ignition Auto-Comfort** (`ioniq-autoheat`) had already turned your driver or passenger seat ON.
  - `ioniq-autoheat` and `ioniq-rclimate.sh` now coordinate per-ignition front-seat ownership (`/run/ioniqapp/autoheat.ign_seats`): when you start the car, **Remote Climate** leaves untouched (`0xF` nibble, e.g. `0xF2` or `0xFF`) any front seat that **Ignition Auto-Comfort** activated or preserved for your drive, while still turning off unoccupied remote-warmed/cooled seats.
- **Fixes GEN3 `SetCANFixedMicomRecv` D-Bus signature during `> 15 min` extended remote climate cycles (`#24`):**
  - Fixes the `SetCANFixedMicomRecv` Micom D-Bus call (`0x04F1` `MCAN_3GEN_HU_IG3_REQUEST`) from `ayii` to the verified `ayiii` signature (`canid=[0x04,0xF1], startbit=12, size=2, data=1/0`), eliminating the `rc=1` warning in `remote-climate.log`.

<details>
<summary>Technical details</summary>

- `backend/ioniq-rclimate.sh`, `tests/rclimate.sh`:
  - `parse_tmu11_line()` / `process_line()` track `EXT_B0`, `P_D5`, `P_D6`, `TMU11_START_SEEN`, and `TMU11_HOLD_SEEN`, deferring `DoorState[0]` execution to `run_doorstate_actions()` after `drain_new_lines()`. When `HVAC_OVERRIDE_WANT="vent_only"` on GEN3 (`0x039B`), `run_doorstate_actions()` polls `scan_dlt` up to `13 s` until `TmsRemoteApp`'s `signalName[30], signalMode[0]` hold frame (`d5 == 0 && d6 == 0`) is observed in DLT, then `apply_vent_only_hvac()` computes `vent_only_target_d1()` (`d1 = round((temp_C - 14.0) * 2)`, clamped to `7..24` = `17.5..26.0 °C`, avoiding `0x06` `LO` and `0x1A` `HI`), transmits replacement `0x039B` start (`d5=3, d6=16`) + `3 s` + hold (`d5=0, d6=0`) via `SetCCANMicomRecv`, and stores those frames in `EXT_START_FRAME` / `EXT_HOLD_FRAME` (with ambient re-probe on `extend_launch()` Cycle 2+ and protection against late `TMU11` log lines).
  - `tmu_obc_wakeup()` updates `SetCANFixedMicomRecv` to `ayiii 2 4 241 12 2 "$_on"` (verified against `micommanager_userspace` introspection XML at `0x66199` and `TmsRemoteApp::EV_MMCanOBCWakeup` at `0x151bd7` / `0x16436f`).
  - `sleep_seat_pulse()` widens `0x04A2` pulses to `0.35 s` (matching `TmsRemoteApp::RemoteServiceSendSeatHeating`'s `0.3 s` `MakeThreadTimer`), and `seats_neutral_vehicle_on()` (called on both Cycle-1 Vehicle ON and `extend_cancel(..., 1)`) waits for `autoheat.ign_seats` `pending=0` and sends `0xFF` (skip), `0xF2`, `0x2F`, or `0x22` per front seat.
- `backend/ioniq-autoheat.c`: Publishes `/run/ioniqapp/autoheat.ign_seats` (`pending=1` on `IGN 0 -> 1`, `pending=0 drv=<0|1> pas=<0|1>` after `run_autoheat_pass()`, unlinked on `IGN 1 -> 0` or exit), counting both newly transmitted and actively preserved front seats. Covered in `--selftest`.
</details>

---

## [v2.8.20] — 2026-12-26 — Cluster-Matched Outside Temperature & Post-Startup Override Timing for `Smart` Summer Vent-Only (`#24`)

- **Matches instrument-cluster outside temperature (`15 °C` on dashboard vs `14.0 °C` raw HVAC thermistor) for `Smart` Vent-Only and `Auto °C` Seat Heating/Cooling (`#24`, reported with logs by `@MMMZZZZ`):**
  - On E-GMP vehicles (`IONIQ 5`, `IONIQ 6`, `EV6`), the instrument cluster displays rounded/damped integer outside temperature (`CLU_02` `0x226` / `0x08822501`), while the HVAC controller's raw bumper thermistor (`DATC_04` `0x31C` / `0x0C431A02`) often reads `0.5 °C – 1.0 °C` lower (for example **`15 °C`** on the cluster while `DATC` reports **`14.0 °C`**).
  - **IONIQ Tools** now prefers the cluster's displayed integer `°C` whenever it agrees within `2 °C` of the live HVAC sensor — and caches the last live cluster reading in RAM for 30 minutes across `IGN OFF → Bluelink Remote Start` when the cluster screen is dark — so setting a threshold to match the `°C` shown on your dashboard works as expected both on ignition and over Bluelink.
- **Waits for Bluelink's 4-second Max-Heating startup sequence & sleeping-car CAN wakeup before applying `Smart` Vent-Only (`#24`):**
  - If Bluelink's command arrives while the car's CAN bus is still waking up (`IGN3 = 0`), **Remote Climate** now automatically re-probes live outside temperature once `IGN3` closes (`DoorState[0]`).
  - Increases the post-wakeup settle before `Smart` Vent-Only cancels Max Heating from `2 s` to **`5 s`** so `TmsRemoteApp`'s `+4 s` C-CAN hold frame (`0x039B`), rear defogger relay, and steering wheel heater have completely finished latching before Vent-Only cancels defrost/defogger/wheel heat and switches to fresh-air cabin ventilation + seat cooling.
- **Preserves `Auto` Split-View-aware CarPlay dock when toggling CarPlay Ultra climate permissions (`addioCable#74`):**
  - Tapping **View / Temp Only / Full Control** while **CarPlay Dock Position** is set to **Auto** now writes `0` (Split-View-aware Auto dock) instead of forcing `1` (Bottom dock).

<details>
<summary>Technical details</summary>

- `backend/ioniq-autoheat.c`: `can_snapshot_finalize()` prefers `CLU_02` (`0x226` / `0x08822501`) over `DATC_04` (`0x31C` / `0x0C431A02`) when `|temp_226 - temp_31c| <= 2.0` (falling back to live `0x31C` if `0x226` is absent or diverges `> 2.0 °C`); `prime_and_read_can_snapshot()` waits up to `850 ms` for `0x226` and saves/applies `/run/ioniqapp/autoheat.clu_temp` (`CLU_CACHE_EXPIRE_MS = 1800000 ms`); `cmd_watch()` attaches a non-blocking kernel-filtered `PF_CAN` socket (`CAN_RAW_FILTER` on `0x226` / `0x08822501`, matching both standard and MICOM SPI `CAN_EFF_FLAG` frames) to keep `autoheat.clu_temp` fresh during drives; `cmd_probe()` appends `has_31c`, `temp_31c`, `has_226`, `temp_226`, and `clu_cached`. Covered in `--selftest`.
- `backend/ioniq-rclimate.sh`, `tests/rclimate.sh`: Extracts `evaluate_remote_request()`, re-probes outside temperature on `DoorState[0]` whenever `Center Receive Data` ran before `IGN3[1]` woke CAN (`HAS_TEMP=0`), logs explicit `Smart Vent-Only` trigger/skip reasons with raw probe metadata in `remote-climate.log`, and waits `5 s` after `DoorState[0]` before `apply_vent_only_hvac 1` so `TmsRemoteApp`'s `+4 s` `MakeThreadTimer(4)` `TMU11 [3 9b]` hold frame (`10 1a 00 01 00 00 00 00`) never overwrites the Vent-Only M-CAN pulses.
- `backend/ioniqapp-ctl.sh`: `cmd_carplay_ultra()` writes `0` to `/run/iap2bt/cpaac.dock` when `/rw_data/om/iap2/dock.conf` is unset/`0`/`auto`.
</details>

---

## [v2.8.19] — 2026-12-26 — Corrected `Smart` Summer Vent-Only Trigger (`#24`), CarPlay Square Corners Handshake Fix (`addioCable#74`), and Rear Seat `Med °C` Threshold Fix

- **Fixes `Smart` mode in Summer Vent-Only Climatization to repurpose Bluelink "Max Heating" only in warm weather (`#24`, clarified by `@MMMZZZZ`):**
  - **Normal Bluelink Climate starts** → run normal A/C cooling or heating completely unchanged.
  - **Max Cooling over Bluelink (`LO`)** → runs full Max Cooling unchanged.
  - **Max Heating over Bluelink** → runs **Vent-Only** (fresh-air cabin blower with A/C compressor, PTC heater, front defrost, rear defogger, and heated steering wheel all turned OFF, plus optional Front Seat Ventilation) whenever outside temperature is **at or above your `Seat Cool → Low (≥ °C)` threshold** (under **Climate → Ignition & °C**), and runs normal **Max Heating** whenever outside temperature is colder!
- **Fixes CarPlay Square Corners handshake compatibility (`addioCable#74`):**
  - Selecting **Square Corners** in **IONIQ Control** now writes `masks=1` + `viewarea=1` without `feature=1` (avoiding the unsupported AirPlay `cornerMasks` PNG upload negotiation on stock Gen5W_L `libAirPlay.so` `320.17.6`) and clears any stale CarPlay Ultra backoff marker.
- **Fixes Rear Left / Rear Right `Med °C` threshold saving (`Ignition & °C`):**
  - Fixes a typo where adjusting per-seat `Rear L` or `Rear R` thresholds saved `High °C` into `Med °C`.

<details>
<summary>Technical details</summary>

- `backend/ioniq-rclimate.sh`, `tests/rclimate.sh`: In `vent_only=smart`, normal starts (`_is_heat_req=0, tv_num > 6`) and Max Cooling (`tv_num <= 6`) no longer trigger `vent_only`; instead, Max Heating (`_is_heat_req=1`) probes live outside temperature via `ioniq-autoheat.sh probe` (`0x31C` / `0x226`) and triggers `vent_only` (`SMART_FROM_MAX_HEAT=1`) when `TEMP_X10 >= AH_VT1 * 10`. After a 2 s settle post-`DoorState[0]` (allowing `TmsRemoteApp::RemoteServiceSendHeating(1)` `0x04A2 d2=0x5f` to finish), `apply_vent_only_hvac` cancels Front Defrost (`0x049F d3=0x2F`), lowers Driver/Passenger setpoints to neutral `20.0 °C` (`0x04A0 d0=12, d6=12`), turns Rear Defogger OFF (`0x04A1 d1=0x3F`, whitelisted strictly with `d0=d2..d7=0xFF`), toggles Heated Steering Wheel OFF (`0x04CA d6=127 -> 63` on Cycle 1 when `heating1` is `3|4` or `strg_whlheat=1`), sets manual blower + A/C OFF + PTC Heat OFF + Fresh Air, and arms Front Seat Ventilation (`seats_vent=auto` or `3..5`).
- `backend/ioniqapp-ctl.sh`: `cmd_carplay_corners` `square)` writes `masks=1\nviewarea=1\n` and removes `/run/iap2bt/cpaac.ultra.backoff`.
- `ui/IoniqControlApp.qml`, `ui/lang_{de,fr,it,sv,tr}.js`: Updates `Smart` subtitle and `getHelpSpec("rc_vent_only")` across all 6 languages and fixes `rl_t2` / `rr_t2` payload serialization in `flushAhThresholds()`.
</details>

---

## [v2.8.18] — 2026-12-26 — 24-Hour Instant Bluelink Climatization Timer (`#24`), Unified Temperature-Based Seat Heating & Cooling (`#24`), and App-Wide Tap-Any-Line Option Guide (`#24`)

- **24-hour Bluelink Climatization Time (`15 min – 24 h`) with smart steps, wrap-around & instant `0 ms` buttons (`#24`, feedback by `@MMMZZZZ`):**
  - Increased the maximum Bluelink remote climatization limit from `45 min` to **`24 hours`** (`1440 min`), stepping cleanly by **15 min** up to `1.5 h`, **30 min** up to `5 h`, **1 h** up to `12 h`, and **3 h** up to `24 h` — with wrap-around in both directions (`24 h` ↔ `15 min`), while maintaining the automatic HV battery `≥ 20%` and locked-door safety cutoffs on every cycle.
  - Tapping **`−`** or **`+`** on **Min** or **Max** now updates the displayed duration **instantly (`0 ms`)** with zero modal delay and saves silently in the background (`1.2 s` debounce).
  - *Tip:* To run for a fixed time without stopping early when the cabin settles, simply set **`Min = Max = your desired time`** (for example `2 h / 2 h`).
- **Unified temperature-dependent Seat Heating & Cooling across Ignition and Bluelink (`#24`, feedback by `@MMMZZZZ`):**
  - Added **`Seat Cool`** outside-temperature thresholds (`≥ Low / Med / High °C`, plus optional Ignition Seat Cooling `Off / Driver / Door / Both`) under **`Climate → Ignition & °C`**, automatically clamped above your cold seat-heating thresholds (`≥ Heat Low + 2 °C`) so heating and cooling can never overlap or conflict.
  - Added **`Auto °C`** to both **`Front Seat Heating (Cold)`** and **`Front Seat Ventilation (Summer)`** under **`Bluelink Climate`**: both read live outside temperature from CAN (`0x31C` / `0x226`) and reuse the exact same temperature thresholds from **`Ignition & °C`** (plus Steering Wheel heat when `Wheel = Auto`) — zero duplicated settings, and both can stay on **`Auto °C`** year-round.
- **App-wide tap-any-line detailed Option Guide & clearer Summer Vent-Only descriptions (`#24`, feedback by `@MMMZZZZ`):**
  - Tapping any setting name/description across **`CarPlay & SSH`**, **`Climate`**, **`Vehicle & Controls`**, and **`Settings`** now opens a detailed **Setting & Options Guide** in the right-hand panel explaining every choice in plain language (including exact **`Off` / `Smart` / `Always`** behavior for **Summer Vent-Only Mode**).
- **Privacy & CarPlay Auto-Dock polish:**
  - Selecting **`Auto`** for CarPlay Dock Position now immediately writes viewport-aware `0` (`Bottom` in `1920×720` Full-Screen, `Side` in `1280×720` Split-Screen), and `collect_logs.sh` now redacts separator-free 12-hex-digit Bluetooth addresses (`RemBdAddr`).

<details>
<summary>Technical details</summary>

- `backend/ioniq-rclimate.sh`, `backend/ioniqapp-ctl.sh`, `tests/rclimate.sh`: Expands `min_min` / `max_min` to `5..1440` with `derived_extend_cycles = (RC_MAX_MIN - 1) / 15` (`0..95` cycles, guarded by `hv_soc_ok >= 20%` and `DOOR_OPEN == 0 && CAR_UNLOCKED == 0`); adds `seats_heat=auto` and `seats_vent=auto` reading `$BASE/autoheat.conf` and `ioniq-autoheat.sh probe` (`0x31C`/`0x226`), emitting split Driver/Passenger `0x04A2` nibbles (`(drv<<4)|pas`) plus `0x04CA` (`127 -> 63`) steering-wheel pulse when `wheel=auto` and `temp_c < t_wheel`.
- `backend/ioniq-autoheat.c`, `backend/ioniq-autoheat.sh`: Adds `VentIgnMode` (`off|driver|door|always`) and `vent_t1..3` (`22/26/30 °C`, clamped `max(10, max(drv_t1, pas_t1) + 2)..40`), `seat_vent_steps()`, `desired_vent_can_state()` (`0x04A2` states `3..5` with CAN readback ACK retry), and `--selftest` coverage.
- `ui/IoniqControlApp.qml`, `ui/lang_{de,fr,it,sv,tr}.js`: Implements 23-step `rcDurationSteps` (`15..1440`) with wrap-around and non-blocking `1200 ms` debounced `flushRcDuration()`, `Seat Cool` threshold scope & `Auto °C` Bluelink modes, and app-wide `helpTopic` / `HelpDetailPanel` right-pane option inspector passing `scripts/check_i18n.py` across all 6 languages (`de`, `en`, `fr`, `it`, `sv`, `tr`).
</details>

---

## [v2.8.17] — 2026-12-25 — Reliable Auto-Heat Watcher & Passenger Door Tracking (`#20`), Auto-Open CarPlay / Android Auto on Boot (`#20`), Dedicated Climate Menu with Summer Vent-Only & Seat Ventilation (`#24`), and Full Square Corners (`addioCable#68`)

- **Fixed Auto-Heat stopping after lock/unlock or ~45 seconds after boot (`#20`, reported by `@blfarkas`):**
  - Stock Hyundai Navigation (`AppNavi`) periodically terminates processes named `CANService` during startup, which was silently killing the background Auto-Heat watcher ~45 seconds after boot (so subsequent lock/unlock + ignition cycles and `"Driver Only"` solo-climate passenger door switching no longer triggered).
  - The Auto-Heat watcher now runs under an isolated `micommanager` D-Bus sender identity (`TestCrypto`) with an exclusive process lock so `AppNavi` never terminates it, persists live passenger/rear door openings across restarts so both automatic startup and the **`Test`** button accurately detect a boarded passenger and disable `"Driver Only"`, and verifies/retries CAN acknowledgements on **`Test`** runs too.
- **New optional "Auto-open CarPlay / Android Auto" toggle (`#20`, suggested by `@blfarkas`):**
  - Added **`Auto-open CarPlay / Android Auto`** under **`CarPlay & SSH`** (off by default). When enabled, **IONIQ Control** automatically switches from the Hyundai Home screen to **Apple CarPlay** or **Android Auto** once per ignition cycle as soon as wireless projection connects, without interrupting you if you already opened another screen (such as Cameras, Radio, Navigation, or Settings).
- **Dedicated `Climate` page + Bluelink Summer Vent-Only, Seat Ventilation, Air-Intake & Min/Max Time (`#24`, requested with DLT captures by `@MMMZZZZ`):**
  - Moved **Ignition Auto-Heat** and **Bluelink Climate** onto their own dedicated **`Climate`** tab in the left navigation rail (keeping **`Vehicle & Controls`** clean and uncluttered).
  - **Summer Vent-Only Mode (`Off | Smart | Always`):** Flushes a hot parked cabin using outside fresh air with the **A/C compressor and PTC heater turned OFF** (`Smart` runs fresh-air ventilation on normal non-heating Bluelink starts while automatically preserving full A/C when you tap **Max Cooling (`LO`)** and full heat on **Max Heating / Defrost**).
  - **Front Seat Ventilation (`Off | Low | Med | High`):** Automatically turns on front ventilated seats during summer cooling and Vent-Only remote starts (releasing the `0x04A2` CAN button cleanly and turning seats off when climatization ends).
  - **Air Intake / Recirculation (`Stock | Fresh Air | Recirculate`):** Optionally forces outside fresh air or closed recirculation during Bluelink remote climate.
  - **Climatization Time (`Min / Max`, `5–45 min`):** Enforces a minimum and maximum remote-climate runtime (`5–45 min` in 5-minute steps), stopping early once the cabin's `AUTO` blower settles after `Min` minutes or stopping cleanly at `Max` minutes.
- **Complete CarPlay Square Corners configuration (`addioCable#68`, reported by `@MMMZZZZ`):**
  - Selecting **`Square`** for CarPlay display corners now writes `masks=1`, `viewarea=1`, and `feature=1` together so iOS negotiates full edge-to-edge rectangular rendering without black corner triangles.

<details>
<summary>Technical details</summary>

- `backend/ioniq-autoheat.sh`, `backend/ioniq-autoheat.c`: Stages the watcher binary at `/run/ioniqapp/TestCrypto` (satisfying `micommanager_userspace` `0xa627` D-Bus sender basename check without colliding with `AppNavi`'s `/navi/Bin/CANService` lifecycle), acquires an exclusive non-blocking `flock()` on `/run/ioniqapp/autoheat.lock`, persists live door-open bitmasks to `/run/ioniqapp/autoheat.doors` (`door_tracker_save()` / `door_tracker_load()`, covered by `--selftest`), and enables the 850 ms CAN feedback readback + retry on `manual_test`.
- `backend/ioniq-autoproj.sh`, `systemd/ioniqapp-boot.sh`: Polls `/run/iap2bt/state` (`tunnel_carplay_start_sent` / `aa_projection_active`), `/run/iap2bt/aa.active`, and `/proc/net/tcp*` (`:7000` / `:5288`) once per ignition cycle and invokes `com.lge.car.appmgr` `ShowFullScreen` (`110`/`41` CarPlay or `111`/`42` Android Auto) strictly while `/dev/shm/ask_drawing_application` is `APP_HOME` (`11`).
- `backend/ioniq-rclimate.sh`: Implements `/rw_data/ioniqapp/rclimate.conf` (with legacy `rclimate_seats`/`rclimate_extend` sync), stages `busctl` at `/run/ioniqapp/rcbus/TestCrypto`, drives verified 3DHigh `AppHomeScreen` M-CAN frames (`0x049F` manual blower `((step+1)<<4)|0x0F`, A/C OFF `d5=0x3F`, Fresh/Recirc `d4=0xF3/0xF7`; `0x04A0` PTC HEAT OFF `d2=0xF7`; `0x04A2` Seat Vent `0x33/0x44/0x55` & Seat Heat `0x66/0x77/0x88` + `0xFF` release), monitors DATC `0x384` blower taper (`<= 2`) between `min_min` and `max_min`, and executes `TmsRemoteApp`'s `0x039B` stop sequence at `max_min`.
- `backend/ioniqappd.c`, `backend/ioniqapp-ctl.sh`, `ui/IoniqControlApp.qml`, `ui/lang_*.js`, `backend/lang_*.txt`: Adds `/api/autoproj/{enable,disable}` and `/api/rclimate/set`, fixes `/run/ioniqapp/autoheat.last` lookup in `fast_build_autoheat_json()`, splits **Climate** into Tab 1 (`Ignition Auto-Heat` + `Bluelink Climate`), updates `cmd_carplay_corners()` (`masks=1\nviewarea=1\nfeature=1`), and passes `check_i18n.py` across all 6 languages (`de`, `en`, `fr`, `it`, `sv`, `tr`).
</details>

---

## [v2.8.16] — 2026-12-25 — Context-Aware Per-Seat Auto-Heat Controls & Instant Zero-Popup Temperature Stepping (`#20`)

- **Seat-accurate threshold controls (`#20`, reported by `@blfarkas`):**
  - Selecting **`Rear L`** or **`Rear R`** now displays only **`Low`** and **`High`** temperature thresholds (matching the 2-stage rear seat heaters, with no `Med` or `Wheel` controls).
  - Selecting **`Passenger`** now displays only **`Low`**, **`Med`**, and **`High`** seat thresholds (hiding the driver's **`Wheel`** threshold).
  - Selecting **`All Seats`** or **`Driver`** continues to show all four **`Low`**, **`Med`**, **`High`**, and **`Wheel`** steppers.
- **Instant temperature stepping without blocking `"Updating auto-heat settings..."` popups (`#20`):**
  - Tapping **`−`** or **`+`** on any Auto-Heat temperature threshold now updates the displayed `< X°C` value immediately on screen so you can tap through multiple degrees rapidly, then saves all updated thresholds silently in the background after **5 seconds** of idle input (or immediately if you press **`Test`**, switch tabs, or return to **Home**).

<details>
<summary>Technical details</summary>

- `ui/IoniqControlApp.qml`: Replaces per-tap modal `runAction()` calls on temperature steppers with immediate local monotonic clamping (`adjustAhThreshold()`), a 5000 ms debounce timer (`ahSaveTimer`), and a non-blocking `flushAhThresholds()` batch `POST /api/autoheat/set` (guarded against poll overwrites via `ahThreshDirty` / `ahThreshSaving` / `ahThreshEditGen`, and flushed on `onCurrentTabChanged`, `ahTestMa`, and `backMa`); renders 2 (`Low`/`High`), 3 (`Low`/`Med`/`High`), or 4 (`Low`/`Med`/`High`/`Wheel`) steppers according to `ahThreshZone`.
- `backend/ioniq-autoheat.c`, `backend/ioniq-autoheat.sh`: Adds `desired_seat_level_for_opt()` so 2-step rear heaters (`seat_heat_steps(opt) == 2`) transition directly between `Low` (`seat_t1`) and `High` (`seat_t3`), syncs `rl_t2`/`rr_t2` with `rl_t3`/`rr_t3`, and covers 2-step vs 3-step threshold selection in `--selftest`.
</details>

---

## [v2.8.15] — 2026-12-25 — French EV Power Telemetry Label Polish (`#23`)

- **Clearer French EV battery power labels in the Split-Screen EV Panel (`#23`, thanks `@kelyaenn`!):**
  - Replaces the literal translations `"vers batterie"` / `"hors batterie"` with natural French EV terminology: **`"régénération"`** (power flowing into the battery) and **`"consommation"`** (power drawn from the battery).

<details>
<summary>Technical details</summary>

- `ui/lang_fr.js`: Updates `"into battery"` → `"régénération"` and `"from battery"` → `"consommation"` (`check_i18n.py` verified across all 6 languages).
</details>

---

## [v2.8.14] — 2026-12-25 — Reliable HV Battery Pre-conditioning, CarPlay Ultra Side-Dock Fix, Wired-Only AIO Install Support & Security Hardening

- **Manual HV Battery Pre-conditioning stays active reliably (`addioCable#66`):**
  - Tightens the battery-conditioning keep-alive cadence (`2 s` instead of `5 s`), signals `libhudshim.so` (`/run/om_precond_own`) while manual heating is active so stock Navigation cannot cancel it mid-cycle when no EV charger route is set, sends a clean cancel frame if the service stops, and verifies an electric vehicle powertrain before transmitting on CAN.
- **CarPlay Ultra / Apps "Side" dock preference respected (`addioCable#62`):**
  - Selecting **Side** for the CarPlay status bar in **IONIQ Control** now explicitly stages `viewAreaStatusBarEdge = 2` whenever Vehicle State / CarPlay Ultra is active so iOS places the dock on the side with accurate safe-area geometry.
- **All-in-One USB stick installs IONIQ Tools cleanly even on wired-only cars:**
  - If an All-in-One USB stick is plugged into a Linux Gen5W_L car without supported wireless hardware/firmware (for example an EV6 without an external USB Wi-Fi adapter), **IONIQ Tools** now starts live immediately, finishes the USB marker cleanly, and writes an accurate summary to `INSTALL.log` instead of leaving `deploy-all` unconsumed.
- **Safety, SSH, firewall, uninstall & privacy hardening:**
  - **SSH & Wi-Fi security:** Dropbear SSH now enforces public-key-only logins (`-s`), opens only the configured SSH TCP port instead of all `wlan0` ports, removes its firewall rule cleanly when disabled or uninstalled, and automatically restores the Wireless CarPlay/Android Auto hotspot if a client Wi-Fi connection attempt fails.
  - **Vehicle CAN & safety fuses:** Speed-limit warning mute (`SLI`) refuses blind CAN frames on unrecognized vehicle families, Bluelink Remote Climate seat heating adds a `3DHigh` platform check and a 16-minute Cycle-1 safety cutoff, normal toggles preserve tripped `boot.trial` / `hudshim.trial` safety fuses, USB verification fails closed if `sha256sum` is missing or the stick is read-only, and uninstall restores OTA/Fast-Boot/Boot-Logo/SSH cleanly.
  - **Crash-log pointer preservation & licensing:** Log redaction no longer mangles 48-bit `0x7f...` memory addresses in crash backtraces while still masking MACs and VINs, adds USB Wi-Fi `wpa_cli` log collection, ships the full GNU `GPL-3.0` `LICENSE`, and pins CI/Release GitHub Actions by commit SHA.

<details>
<summary>Technical details</summary>

- `backend/ioniq-precond.sh`: Maintains `/run/om_precond_own` (`0644`, Smack `*`) across a `2 s` (`900`-tick) `0x4ED` refresh loop so `libhudshim.so` drops `AppNavi`'s idle `0x04ED`/`0x00C7` cancel frames while manual preconditioning is active; traps `TERM`/`INT` via `on_term()` to emit `send_cancel` once and clean state files; requires positive `is_positive_ev()` (`ev` or `auto:ev`) before CAN TX.
- `backend/ioniqapp-ctl.sh`:
  - Stages `2` into `/run/iap2bt/cpaac.dock` when `dock.conf=stock` (`Side`) and `vs_listen` is active (`addioCable#62`).
  - Splits `ensure_ssh_fw_open()` / `close_ssh_fw()` (port-scoped `tcp --dport $SSH_PORT`) from `ensure_firewall_wlan()` (`ESTABLISHED,RELATED`), passes `-s` to `dropbear`, tracks `$BASE/ssh_enabled`, preserves tripped `>= 3` `boot.trial` / `hudshim.trial` counters (`reset_trial_if_untripped`), and restores `iap2_bridge.sh` SoftAP if `cmd_wifi_connect` fails.
- `backend/ioniq-sli.sh`, `backend/ioniq-rclimate.sh`: Refuses `trigger` when mode is `off` (unless `--force`) and refuses `can4ae` on `unknown` USM CAN family unless `$BASE/sli_3mode` is present; adds `is_3dhigh_platform()` (`CANService` `argv[2]` `2|3` or `-dt:4`) and a 960 s `ST_SENT_TS` Cycle-1 neutral-frame deadline in `ioniq-rclimate.sh`.
- `deploy/payload.sh`: Adds early Gen5W_L platform sanity check, fail-closed `sha256sum` enforcement, read-only USB `consume_marker` reboot-loop guard (`MARKER_RO=1`), live `ioniqapp-boot.sh start` + `deploy-all` consumption when chained `iap2/payload.sh` preflight refuses, and full `ioniq-ota.sh off` / `ioniq-fastboot.sh release` / `ioniq-bootlogo.sh restore` / Dropbear + firewall cleanup on `uninstall`.
- `backend/collect_logs.sh`, `tests/redact.sh`: Removes bare `|0x` from `mask_hex12_macs` (preserving `0x7f1234567890` pointers), adds `/run/iap2bt/usb-wpa` fallback, and adds regression tests.
- `LICENSE`, `README.md`, `.github/workflows/release.yml`: Adds verbatim GNU GPL-3.0 `LICENSE`, clarifies single reversible `systemd` unit in `README.md`, splits `build-usb-packages` (`contents: read`) from `publish-release` (`contents: write`, `refs/tags/v*` only, no `--clobber`), pins all actions to 40-char commit SHAs, and fixes prefix tag boundary matching in changelog extraction.
</details>

---

## [v2.8.13] — 2026-12-25 — Instant Backend Startup & Status Loading When Opening IONIQ Control

- **Instant backend loading when opening IONIQ Control (~1–2 ms instead of 2–4 seconds):**
  - **Pre-warmed in-memory status & saved-Wi-Fi cache (`ioniqappd`):** The local backend service now starts earlier during head-unit boot and pre-warms the full vehicle, CarPlay/Android Auto, Auto-Heat, and Wi-Fi status snapshot in memory before you tap the **IONIQ Control** icon — so every toggle and status card populates immediately on open instead of sitting on *"Service offline"* while waiting for background scripts to finish.
  - **~10× faster live status refreshes & button toggles (`ioniqapp-ctl.sh`):** Replaced ~250+ per-poll sub-script and helper process spawns (`systemctl`, 25 separate `ioniq-*.sh` invocations, 27 `awk` JSON escapes, repeated `/proc/mounts` scans, full `DMClient.log` scans, 40 MB CAN log `wc -l` counts, and idle USB `.mp4` probes) with direct in-process readers — making live refreshes and toggle updates dramatically snappier while keeping background CPU usage minimal.
  - **Clean startup indicator & fast boot reconnect:** Shows a neutral **`Loading...`** badge during the initial millisecond handshake (never flashing a false red **`Service offline`** error on open) and retries every `0.6 s` instead of `3.5 s` if opened immediately during cold boot.

<details>
<summary>Technical details</summary>

- `backend/ioniqappd.c`:
  - Adds a `MAP_SHARED | MAP_ANONYMOUS` `SharedCache` (`status_json` + `saved_json`) synchronized across forked HTTP workers via a kernel-released POSIX `fcntl(F_SETLKW)` lock and monotonic generation counter (`gen`).
  - Pre-warms `status` and `wifi_saved` asynchronously (`trigger_async_warm()`, double-forked with inherited listen/client sockets closed immediately) right after `listen()` on `127.0.0.1:8787`.
  - Serves `GET /api/status?fast=1` in `< 1 ms` (`X-Cache-Age-Ms` header) with background stale-while-revalidate whenever `age > 1000 ms`, serves `GET /api/status` within `1200 ms` and `GET /api/wifi/saved` within `120 s` directly from `SharedCache`, and atomically invalidates + re-warms `SharedCache` on every mutating `POST` so post-toggle reads never observe stale state.
- `backend/ioniqapp-ctl.sh`, `backend/ioniq-canlog.sh`, `backend/ioniq-autoheat.sh`:
  - Inlines Tier-1/2 status collection (`build_tier12_status_json` + `fast_read_carplay_settings`) directly inside `ioniqapp-ctl.sh` with zero `/bin/sh ioniq-*.sh` child script forks, single-pass `/proc/mounts` loading (`PROC_MOUNTS`), zero-fork `jesc_var` fast path, direct `/etc/systemd/system/multi-user.target.wants/om-iap2-boot.service` check (replacing `systemctl is-enabled`), cached `AppHomeScreen` `-et:`/`-pitch:` args (`/run/ioniqapp/home_args.cache`), `stat`-gated `DMClient.log` `last_check` cache (`/run/ioniqapp/ota.last_cache`), `/run/ioniqapp/canlog.lines` counter + `stat -c %s`, mount-gated USB `.mp4` lookup, single-pass `wpa_cli status` parsing, and skipping `iw dev wlan0 link` while SoftAP is active.
  - Benchmarked live on `260128` `gen5w-vm` (`UNECE=1`, 0 Smack denials, 100% byte-identical JSON output): uncached `ioniqapp-ctl.sh status` dropped from `1,108 ms` to `192 ms` (`5.8×` faster on KVM, `~10–15×` on Atom Silvermont), and `GET /api/status?fast=1` dropped to `~1–2 ms`.
- `systemd/ioniqapp-boot.sh`, `ui/IoniqControlApp.qml`:
  - Batches `chsmack -a '_'` calls in `label_floor()` and launches `ioniqappd` / `ioniqtermd` early in `do_start()` ahead of QML bind-mounts and background watcher startups.
  - Uses `GET /api/status?fast=1` on `Component.onCompleted` with `150 ms` silent background revalidation when `X-Cache-Age-Ms > 1200`, adds `initialLoadPending` (`tr("Loading...")`), and shortens offline `pollTimer.interval` from `3500 ms` to `600 ms`.
</details>

---

## [v2.8.12] — 2026-12-25 — Per-Seat Auto-Heat Temperature Thresholds, Full-Trip Passenger Pickup & `can1` Seat-Sensor Support

- **Independent temperature thresholds for every seat (`All Seats` | `Driver` | `Passenger` | `Rear L` | `Rear R`)** *(requested by `@blfarkas` in `#20`)*:
  - Everyone in the car can now have their own outside-temperature thresholds for **Low (1 bar)**, **Med (2 bars)**, and **High (3 bars)** seat heating in **IONIQ Control → Vehicle & Controls → Auto-Heat on Ignition**:
    - Tap **`All Seats`** above the temperature steppers to adjust all 4 seats together (same quick workflow as before), or tap **`Driver`**, **`Passenger`**, **`Rear L`**, or **`Rear R`** to customize that seat individually — for example:
      - **Driver:** Low `< 10°C`, Med `< 5°C`, High `< 0°C`
      - **Passenger:** Low `< 7°C`, Med `< 3°C`, High `< -2°C`
      - **Rear Left & Rear Right:** independent thresholds per rear seat, plus a separate **Wheel** threshold.
  - Existing `autoheat.conf` settings migrate automatically with zero reconfiguration, and all 6 languages (**English**, **Deutsch**, **Français**, **Italiano**, **Svenska**, **Türkçe**) are updated.
- **Full-trip passenger pickup (no more 60-second limit after starting)** *(requested by `@blfarkas` in `#20`)*:
  - Previously, **`Door`** seat heating and **`Driver Only` (`Solo`)** cabin climate checked for passenger doors opened before starting or within the first **60 seconds** after ignition.
  - Now, passenger pickup works **across the entire drive** at **0% idle CPU**: if you pick up a passenger 15 minutes into a cold trip, opening their door automatically heats their **`Door`**-mode seat to that seat's configured level and turns **`Driver Only`** back **OFF** so they get cabin airflow right away.
- **Hardware seat-occupancy (`SBR`) & seatbelt support on wired-`can1` vehicles** *(investigated in `#20`)*:
  - On Gen5W_L models where the direct vehicle CAN bus (`can1`) is wired to the head unit, Auto-Heat now also reads the car's seat-pressure-mat (`SBR`) and seatbelt-buckle signals (`0x411` / `0x412` / `0x418` / `0x541`), matching stock Valet Mode's occupancy logic alongside per-door events (`0x834B` and `can0` `0x411` door switches). *(Note: on 2021–2023 IONIQ 5 where `can1` is unwired at the factory, the MICOM gateway on `can0` only forwards the 4 door switches, so full-trip door tracking handles occupancy automatically.)*

<details>
<summary>Technical details</summary>

- `backend/ioniq-autoheat.c`, `backend/ioniq-autoheat.sh`:
  - Replaces single global `t_lvl1..3` evaluation with per-zone `seat_t1[4]`, `seat_t2[4]`, `seat_t3[4]` (`drv_t1..3`, `pas_t1..3`, `rl_t1..3`, `rr_t1..3` in `autoheat.conf` and JSON output, backward-compatible with `t_lvl1..3` and monotonically clamped per seat `t3 <= t2 <= t1` across `-25..25 °C`) via `desired_seat_level_zone()`.
  - Removes the `60 s` `BOARDING_WINDOW_MS` cutoff on `0x834B` (`NotifyTMUBCANCARIFEvent`) while `ign_on == 1`: any mid-trip passenger/rear door event updates `door_boarded` and triggers `run_ignition_pass(..., boarding_only=1)`, turning **`Driver Only`** OFF (`0x041D` `0xFC -> 0xFF`) and heating newly-occupied **`Door`**-mode seats without re-overriding seats already settled earlier in the drive.
  - Uses `recvfrom(..., &caddr, ...)` + `if_nametoindex("can1")` (`parse_can_frame_bus()`) to distinguish `can0` (MICOM SPI gateway, where `3M` `0x411` `ICU_02_200ms_3M` carries the 4 door switches `d[3]&3`, `(d[4]>>2)&3`, `(d[6]>>4)&3`, `d[7]&3`) from `can1` (direct vehicle CAN, decoding `TmsFgApp` `ValetModeCommon::checkBeltAndSeatStatus()` signals: `0x411` `Warn_PassStOccSta` / `Warn_AsstStBltSwSta` / `Warn_DrvStBltSwSta`, `0x412` `Warn_DrvStOccSta`, `0x418` `Warn_RrLftSBRMATSwSta` / `Warn_RrRhtSBRMATSwSta`, and `0x541` `CGW1` belt switches into `snap.sbr_occ_mask`).
  - Expands `--selftest` to cover per-seat differential thresholds (`10/5/0 °C` vs `7/3/-2 °C` vs `6/2/-4 °C` / `8/4/-1 °C`), mid-trip boarding at `t = 1010 s`, real 2021 IONIQ 5 `can0` `0x411` door frames, and `can1` `0x411`/`0x418` SBR occupancy frames.
- `ui/IoniqControlApp.qml`, `backend/ioniqapp-ctl.sh`, `ui/lang_{de,fr,it,sv,tr}.js`: Adds the 5-pill threshold scope selector (`All Seats` | `Driver` | `Passenger` | `Rear L` | `Rear R`), auto-selects `Driver` on load when per-seat thresholds differ, and computes `ahMaxActiveT1` across active zones for the status subtitle.
</details>

---

## [v2.8.11] — 2026-12-25 — Auto-Heat Fix on IONIQ 5 / EV6, Solo-Driver `"Driver Only"` Climate, Battery Heater Power While Parked & Fast Boot Android Auto Fix

- **Fixes Auto-Heat on Ignition (`"no outside temp"` / `"SHVU frame not present"`) on IONIQ 5, EV6 & 11-bit CAN cars** *(reported & captured on 2021 Hyundai IONIQ 5 `260128` by `@blfarkas` in `#20`)*:
  - **Why Auto-Heat skipped on IONIQ 5:** On standard 11-bit CAN vehicles (such as 2021–2024 IONIQ 5 and Kia EV6), the head unit's internal CAN bridge tags incoming 11-bit frames with an extended-frame flag. Previously, Auto-Heat ignored 11-bit outside-temperature (`0x31C` / `0x226`), seat-heater (`0x496` / `0x475` / `0x438` / `0x453`), and steering-wheel (`0x418`) messages when that flag was set, and opened its CAN listener slightly after requesting initial status from the car.
  - Auto-Heat now decodes both flagged and unflagged 11-bit and 29-bit CAN frames and opens its CAN listener *before* requesting initial climate, seat, and cluster status — so outside temperature, seat heaters, and steering wheel heating read reliably on the first try.
- **New `"Driver Only"` Solo-Driver Climate mode (`Off` | `Solo`)** *(requested by `@blfarkas` in `#20`)*:
  - **IONIQ Control → Vehicle & Controls → Auto-Heat on Ignition** now includes a **`Driver Only` (`Off` | `Solo`)** tile right alongside the seat and steering-wheel zones (works year-round for both winter heating and summer A/C):
    - **Driving alone (`Solo`):** When cabin climate is **ON** and no passenger or rear door was opened for this trip, automatically enables the car's **Driver Only** airflow mode to save battery energy. (If cabin climate is **OFF**, it stays off.)
    - **Driving with passengers:** If a passenger or rear door was opened before starting — or if a passenger hops in within **60 seconds** after ignition — automatically turns **Driver Only** back **OFF** so passengers get full cabin airflow.
    - Translated across all 6 languages (**English**, **Deutsch**, **Français**, **Italiano**, **Svenska**, **Türkçe**).
- **Shows HV Battery Heater power in `Power now` while parked** *(contributed by `@Kobe-Wulteputte` in PR `#22`, paired with `addioCable` PR `#59`)*:
  - When paired with **`addioCable v1.2.37+`**, the Split-Screen EV Dashboard's **Power now** view now displays live HV battery heater draw while parked or pre-conditioning before driving, not only once underway.
- **Fixes cold-boot Wireless Android Auto closing `"Starting"` back to the Home screen when Fast Boot is ON** *(reported & captured on 2021 Hyundai IONIQ 5 `260128` by `@blfarkas` in `addioCable#42`)*:
  - Previously, Fast Boot's 45-second fallback timer could launch the heavy built-in Navigation engine (`AppNavi`) at the exact moment `AppProjection` was initializing Wireless Android Auto, causing the head unit's 10-second app-startup timer to restart `AppProjection` mid-connection. Fast Boot now restores the 68-second fallback cap, waits for `AppProjection` to finish its startup/handover window before launching `AppNavi`, and uses gentler early priority tuning.
- **Instant CAN Logger `MARK` buttons:**
  - Tapping **`MARK`** buttons in **Tools & Logs → CAN Logger** now stamps markers immediately over a dedicated non-blocking request (even while a background status refresh is running) with atomic file locking.

<details>
<summary>Technical details</summary>

- `backend/ioniq-evpanel.sh`, `ui/IoniqSplitPanel.qml` (PR `#22` by `@Kobe-Wulteputte`): Reads `htw` fallback from `/run/iap2bt/ev-heater-w` in `bridge_vals()` so battery heater watts from `can1` are shown in **Power now** while parked.
- `backend/ioniq-autoheat.c`, `backend/ioniq-autoheat.sh`, `ui/IoniqControlApp.qml`, `ui/lang_*.js`: Masks `raw_id & 0x1FFFFFFFu` in `parse_can_frame()` without gating 11-bit IDs (`<= 0x7FF`) on `!is_eff` (fixing Gen5W_L MICOM SPI `can0` frames tagged with `CAN_EFF_FLAG`), decodes `3DHigh` `0x380`/`0x382`/`0x383`/`0x384` (and `0x0E038001..0x0E038401`) for `hvac_active` and `driver_only_on` (`0x384` `d[4]` bits `5:4`), binds `PF_CAN` (`SO_RCVBUF = 256 KB`) *before* calling `SetDATCInitialRequest` + `SetUSMInitialRequest` + `SetClusterInitialRequest` (with a mid-window re-prime at `750 ms` if needed), and adds `driver_only=off|solo` using `AppHomeScreen`'s firmware-verified `0x041D` (`HU_DATC_PE_02`) `SetCANMicomRecv` pulse (`d[4] = 0xFD` ON / `0xFC` OFF, followed 150 ms later by neutral `0xFF`, plus 60 s post-ignition passenger-door restore and expanded `--selftest`).
- `backend/ioniq-fastboot.sh`: Restores fallback `AppNavi` uptime cap from `45 s` to `68 s`, softens `HOMEPRIO=-5` / `LOWPRIO=3` (`< 22 s`), and adds `proj_starting_window()` (`/proc/<pid>/stat` starttime vs `/proc/uptime` `< 13 s` or `/run/iap2bt/aa.handover`) in `release_navi_and_launch()` so `AppNavi` never launches during `AppProjection`'s 10 s `AppLauncher` `appLoadTimeoutSlot` deadline.
- `backend/ioniq-canlog.sh`, `ui/IoniqControlApp.qml`: Guards `ioniq-canlog.sh mark` with `acquire_pass_lock` + `sync` and uses a dedicated non-blocking `sendCanMarker()` XHR in QML.
</details>

---

## [v2.8.10] — 2026-12-25 — Reliable CAN Capture & Bug-Report USB Export (No False `HTTP 0` or `0-Byte` Files)

- **Fixes `Export CAN Captures & Logs to USB` showing a false `"Backend unreachable (HTTP 0)"` toast or leaving a `0-byte` `can-*.txt` file on USB** *(reported & captured on 2024 EU Hyundai Elantra `CN7_PE` `260820` by `@Adrixop95` in `addioCable#2`)*:
  - **Why `"Backend unreachable (HTTP 0)"` appeared:** Exporting a full bug report plus multi-thousand-line CAN captures takes around 35–45 seconds on the head unit's processor. Previously, the UI's 35-second request timer fired slightly earlier than the backend's 45-second export limit and aborted the HTTP request before marking it timed out — which Qt QML immediately reported as **`HTTP 0` (`Backend unreachable`)** even while the export was still finishing in the background.
  - **Why a second CAN capture could appear as `0 bytes` on USB:** Previously, CAN capture `.txt` files were redacted and written to USB *after* the full DLT diagnostic collection, running 30+ full-text privacy regexes on every hex CAN line. If the 45-second backend limit expired mid-redaction, the newly opened file on USB was cut off at `0 bytes`.
  - **Instant, atomic CAN capture export:**
    - Active CAN captures are now **flushed immediately** when you tap **Export**, and all `ioniq-can-<timestamp>/can-*.txt` files are exported **first** and **atomically** (via a temporary file renamed into place only once complete, so an interrupted export can never leave a `0-byte` file).
    - Privacy redaction now fast-paths pure hex `CAN / MCU` trace lines (while still scrubbing any secrets, `0x6E7` / `0x49B` CAN-TP street-name frames, `SIG`, and `MARK` lines), making multi-thousand-line CAN capture exports over **100× faster** (`< 0.1 s`), alongside expanded `120 s` / `130 s` export timeouts and clean timeout reporting in the UI.

<details>
<summary>Technical details</summary>

- `ui/IoniqControlApp.qml`: Settles `statusCbRef` / `actionCbRef` / `scanCbRef` *before* calling `xhr.abort()` in `statusWatchdog`, `actionWatchdog`, and `scanWatchdog` so Qt 5.6 QML's synchronous `onreadystatechange(DONE, status=0)` on `abort()` never misreports a timeout as `"Backend unreachable (HTTP 0)"`, and raises `runAction` timeout for `/api/logs/export` to `130000 ms`.
- `backend/ioniqappd.c`: Raises `run_ctl` `logs_export` timeout from `45000 ms` to `120000 ms`.
- `backend/ioniq-canlog.sh`: Adds atomic directory pass locking (`$RUNDIR/canlog.lock`) around `do_pass`, initializes `: > "$IDX"` synchronously in `on`, and adds `ioniq-canlog.sh flush` so active DLT frames recorded within the 5 s keeper interval are flushed immediately before export.
- `backend/collect_logs.sh`, `backend/ioniqapp-ctl.sh`, `tests/redact.sh`: Fast-paths pure spaced-hex `RX` / `TX` / `MCU<` / `MCU>` lines in `redact_stream()` after `index()` secret checks (preserving CAN-TP `0x6E7` and `0x49B` road-name redaction and full redaction on `SIG`/`MARK` lines), flushes `ioniq-canlog.sh` at the start of `cmd_logs_export`, and writes exported `can-*.txt` and single-log files atomically via `.tmp.$$` + `mv -f` prior to full bugreport generation.
</details>

---

## [v2.8.9] — 2026-12-25 — Coldest & Warmest HV Battery Pack Temperatures in Split-Screen EV Panel

- **See both the coldest and warmest parts of your HV battery pack (`18 / 25 °C`) on IONIQ 6** *(contributed & motorway-verified on Hyundai IONIQ 6 by `@Kobe-Wulteputte` in PR #21, paired with `addioCable` PR #55)*:
  - During highway driving, fast charging, or winter battery pre-conditioning, one part of the battery pack warms up faster than the rest — and DC fast-charging speed depends heavily on that temperature spread.
  - When paired with **`addioCable v1.2.33+`**, the **Battery temp** tile in the Split-Screen EV Dashboard now displays **`coldest / warmest °C`** (for example **`18 / 25 °C`**) whenever there is a temperature difference across the pack, and automatically collapses back to a single **`°C`** reading when the pack is uniform or when running without the bridge.

<details>
<summary>Technical details</summary>

- `backend/ioniq-evpanel.sh`, `ui/IoniqSplitPanel.qml`: Replaces `aux_volt()` with `bridge_vals()` (`BR=${IONIQAPP_BRIDGE_RUN:-/run/iap2bt}`), reading both `v12` (`ev-12v`) and signed `tmax` (`ev-temp-max`, published from `can1` 29-bit `0x0BC2_FA02` byte 3 on IONIQ 6 where the `can0` DLT trace copy zeroes byte 3), and adds `packTemp(o)` (`o.tmax > o.temp ? [o.temp + " / " + o.tmax, "°C"] : root.deg(o.temp)`).
</details>

---

## [v2.8.8] — 2026-12-25 — Auto-Heated Seats & Steering Wheel on Ignition (Outside Temperature + Per-Door Occupancy)

- **Automatically warm your seats and steering wheel when you start the car in cold weather** *(requested by `@blfarkas` in `#20` on 2021 Hyundai IONIQ 5 `260128`)*:
  - **IONIQ Control → Vehicle & Controls → Auto-Heat on Ignition** turns on your heated seats and heated steering wheel automatically once per cold startup based on the car's live outside temperature — without ever fighting your manual adjustments during the drive.
  - **Quick 1-tap presets or individual zone control:**
    - **Presets:** **`Off`** (factory behavior), **`Driver + Wheel`**, or **`All Doors`** (Driver + Steering Wheel + any passenger/rear seat whose door was opened for this trip).
    - **Per-zone choices:** **Driver** (`Off` | `Auto`), **Steering Wheel** (`Off` | `Auto`), and **Passenger**, **Rear Left**, **Rear Right** (`Off` | `Door` | `Always`).
    - **Smart door-based passenger detection (`Door`):** Passenger and rear seats set to **`Door`** only heat up when someone actually opened that door to get in (including passengers who hop in up to 60 seconds after you start the car). Locking the car at the end of a drive — or turning the car off before passengers open their doors to exit — automatically resets door tracking so empty seats aren't heated the next morning.
  - **Customizable outside-temperature thresholds (`−` / `+` °C steppers):**
    - Choose the exact outside temperatures where seats step through **Low** (default **`< 10 °C`**), **Med** (default **`< 5 °C`**), and **High** (default **`< 0 °C`**), plus an independent threshold for the **Steering Wheel** (default **`< 10 °C`**). Cars with 2-stage seat heaters are detected automatically so **Med**/**High** map cleanly to their highest heat setting.
  - **Preserves Bluelink Remote Climate & manual controls:** Only turns on a seat or steering wheel that is currently **Off** (never lowers or toggles off a heater already started by Bluelink or by hand), and includes a live **`Test`** button right in the menu.
  - Translated across all 6 languages (**English**, **Deutsch**, **Français**, **Italiano**, **Svenska**, **Türkçe**).

<details>
<summary>Technical details</summary>

- `backend/ioniq-autoheat.c`, `backend/ioniq-autoheat.sh`, `Makefile`: Static Silvermont-clean C daemon (`build/ioniq-autoheat`, staged to `/run/ioniqapp/CANService` only while at least one zone is enabled so `/proc/<pid>/exe` satisfies `micommanager_userspace`'s D-Bus sender whitelist without colliding with `/tmp/CANService` from `iap2vs` or `pidof AppHomeScreen`). Subscribes directly over raw Unix D-Bus sockets to `com.lge.car.micom.tmu` `NotifyTMUPowerConditionEvent` (`0x8340`, `(b[0] >> 1) & 1` vehicle `IGN`, distinct from Bluelink `IGN3` bit 5) and `NotifyTMUBCANCARIFEvent` (`0x834B`, `b[0] & 0x0F` door unlock bits + `(b[0] >> 4) & 0x0F` `DD`/`AD`/`RL`/`RR` door open bits, resetting pre-ignition history on `b[0] == 0x00` all-locked, ignoring exit openings within 90 s after `IGN 1 -> 0` if unlocked, expiring stale pre-ignition openings after 10 min, and watching a 60 s post-ignition boarding window), plus Session D-Bus `ApplicationManager` `ask_ign_status` / `ign_status`.
- At `IGN ON + 5 s`, primes read-only `SetDATCInitialRequest` + `SetUSMInitialRequest` on `com.lge.car.micom` `/Can`, reads SocketCAN (`AF_CAN` `ifindex = 0`) for outside temperature (`0x31C` / `0x0C431A02` `d[0]*0.5 - 41.0 °C` for `d[0] = 3..202`, fallback `0x226` / `0x08822501` `d[3] - 40.0 °C` for `d[3] = 1..140`, rejecting uninitialized `0x00`/`0xFF`), all 4 SHVU status frames (`0x496` Drv, `0x475` Pas, `0x438` RL, `0x453` RR: `opt = d[0] & 0x07` for 2-step vs 3-step heat, `state = (d[0] >> 3) & 0x0F` requiring `state == 2` Off), and `0x418` (`(d[1] & 0x04) == 0` wheel Off), refuses `2D` CAN platforms (`CANService` gen `0` / `0x131..0x135`), and pulses `AppHomeScreen`'s exact 3DHigh `SetCANMicomRecv` commands (`0x04A2` `d4`/`d5` + 120 ms neutral `FF..FF`, and `0x04CA` `d6 = 0x7F` + 300 ms `0x3F`) with at most 1 bounded readback retry before disarming until `IGN OFF`. Includes deterministic `--selftest`.
- `systemd/ioniqapp-boot.sh`, `backend/ioniqappd.c`, `backend/ioniqapp-ctl.sh`, `backend/collect_logs.sh`, `ui/IoniqControlApp.qml`, `ui/lang_*.js`, `backend/lang_*.txt`: Added `POST /api/autoheat/set`, `POST /api/autoheat/trigger`, `autoheat` status object in `GET /api/status`, `autoheat.conf` / `autoheat.log` in USB diagnostic bug reports, Tab 1 presets + per-zone grid + `°C` threshold steppers + Vehicle Services Status summary, and 6-language i18n coverage.
</details>

---

## [v2.8.7] — 2026-12-25 — Stronger Privacy Protection in Exported Bug Reports (Hex Passwords, Wi-Fi Network Names & VINs)

- **Keeps hex-encoded passwords, phone names, and home Wi-Fi network names out of exported bug reports** *(contributed by `@Kobe-Wulteputte` in PR #19, paired with `addioCable` PR #52)*:
  - **Hex password & raw message protection:** Previously, `ioniqApp-bugreport.txt` removed Wi-Fi and CarPlay passwords when they appeared as plain text, but bundled `addioCable` diagnostic logs could also include raw iAP2 / AirPlay hex dumps containing part of the CarPlay Wi-Fi password or your phone's name. Known passwords are now scrubbed in both plain text and hex, and raw packet dumps keep only the message ID (`<HEX-REDACTED>`).
  - **Home & hotspot Wi-Fi network names hidden:** Saved and connected Wi-Fi network names (SSIDs) are now replaced with `<SSID-REDACTED>` in exported logs, and the saved-network summary counts your saved networks (`network 1: sec=WPA2 has_psk=yes`) instead of listing their names.
  - **Broader Hyundai & Kia VIN coverage:** Recognizes additional regional Hyundai/Kia VIN prefixes (including `KM8`, `KND`, `U5Y`, `U6Y`, `NLH`, `NLJ`, `3KP`, `7YA`, `LBE`, `Z94`, and more).

<details>
<summary>Technical details</summary>

- `backend/collect_logs.sh`, `docs/REPORTING-ISSUES.md`, `tests/redact.sh`, `.github/workflows/release.yml`: Discovers additional PSKs from `boot.conf` / `boot-ap.conf` using portable POSIX BRE `sed` rules, encodes every discovered secret in lower- and upper-case hex (`to_hex`) into `sec[]`, scrubs saved SSIDs (`IONIQ_SSIDS`) and `wifi_connect:` / `wpa_cli` / `iw` / `wl` SSID lines using Gen5W_L `BusyBox v1.23.2` `awk`-compatible POSIX ERE bracket expressions (`"\\[[^]]*\\]"`), truncates raw iAP2 / `iap2sock` / `bplist-hex` dumps via `mask_hex_dump()` (keeping at most 15-byte `FF5A`/`FF55` iAP2 headers), drops partial leading lines after `tail -c` (`sed 1d`), expands `vin_re`, and adds `tests/redact.sh` to CI (verified against Gen5W_L `BusyBox v1.23.2` `awk`, `gawk --posix`, `mawk`, and BSD `awk`).
</details>

---

## [v2.8.6] — 2026-12-25 — Remote Climate Duration Auto-Extend (`1x` | `2x` | `3x` Cycles)

- **Extend Bluelink / Kia Connect Remote Climate beyond a single 10–15 minute cycle (`1x` | `2x` | `3x`)** *(requested & captured on 2023 Hyundai IONIQ 6 `260820` by `@rsingh1987` in `addioCable#51`)*:
  - Hyundai and Kia cap each remote cabin-climate session to a single cycle in the vehicle controller (**10 minutes** in North America / some regions, or **15 minutes** in UK / Europe). On frosty winter mornings or hot summer days, one cycle often finishes before the cabin and windshield have fully warmed up or cooled down.
  - **IONIQ Control → Vehicle & Controls → Remote Climate: Duration** now adds a **`1x` | `2x` | `3x`** selector right below **Remote Climate: Front Seats**:
    - **`1x` (default):** Standard single Bluelink cycle (10–15 min).
    - **`2x`:** Automatically runs **1 extra cycle** (~20–30 min total) using the exact temperature, defrost, and heating settings you just started in Bluelink — and re-applies front seat heating too if **Remote Climate: Front Seats** is enabled.
    - **`3x`:** Automatically runs **up to 2 extra cycles** (~30–45 min total).
  - **Built-in safety stops:** Auto-extend only starts a follow-up cycle while the car remains **parked and locked** with HV battery charge **≥ 20%**, and immediately cancels any extended cycle the moment you **stop climate in Bluelink**, **open any door, trunk, or hood**, or **turn the car ON (`ACC` / `IGN` / `READY`)**.
  - Translated across all 6 languages (**English**, **Deutsch**, **Français**, **Italiano**, **Svenska**, **Türkçe**).

<details>
<summary>Technical details</summary>

- `backend/ioniq-rclimate.sh`: Verified via disassembly of Gen5W_L `/app/bin/TmsRemoteApp` (`EVRemoteServiceSendIG3Rly` at `0x14b650`, `EVRemoteServiceSendIG3RlyTMU_01_200MS` at `0x144780`, `SetTMUServiceControl` at `0x158600`, `RemoteServiceSendCtrlCommand` `cmd=40` at `0x163c20` / `0x145fa0`) and live `260820` IONIQ 6 DLT capture that remote cabin HVAC sends C-CAN `TMU11` `0x039B` (`0x0596` on 2GEN) via `com.lge.car.micom` (`SetTMUServiceControl`, `SetTMUOBCWakeUp`, `SetCANFixedMicomRecv` `0x04F1` `12`, `SetCCANMicomRecv`). Captures `TmsRemoteApp`'s own Cycle-1 non-zero `TMU11` start & hold frames verbatim (zero byte guessing), stages `/usr/bin/busctl` once in tmpfs as `/run/ioniqapp/TmsRemoteApp`, replays the exact wakeup + hold sequence 3 s after natural `IGN3: 1 -> 0` expiry (`>= 120 s` preceding runtime, `Open[0000]`, `Unlock[0000]`, `ACC[0]`, `IGN[0]`, `EvRdy[0]`, `SoC >= 20%`), and cancels with `0x039B` `d6=0x04` -> `00..00` + `0x4A2` seat neutral on `/evc/startFATC/stop`, door/trunk/hood open, `ACC`/`IGN`/`EvRdy`/`Moving`, 30 s VCU `IGN3` refusal, or 16-minute per-cycle deadline.
- `backend/ioniqappd.c`, `backend/ioniqapp-ctl.sh`, `backend/collect_logs.sh`, `ui/IoniqControlApp.qml`, `backend/lang_*.txt`, `ui/lang_*.js`: Added `/rw_data/ioniqapp/rclimate_extend` (`0|1|2`), `POST /api/rclimate/extend`, `rclimate.extend` in `/api/status`, bugreport diagnostics entry, EV-gated `1x | 2x | 3x` segmented row, and full 6-language translations.
</details>

---

## [v2.8.5] — 2026-12-24 — Fix Split-Screen EV Dashboard Not Loading Since `v2.8.3` (Black Panel / Loading Spinner)

- **Fixes the Split-Screen EV Dashboard staying black on `Energy` or stuck on the Hyundai loading spinner on `Compass`, `Clock`, and `EV`** *(diagnosed & reported by `@MMMZZZZ` in `#18` on 2021 Hyundai IONIQ 5 `260820`)*:
  - In `v2.8.3`, adding the card selector (`Energy` | `Compass` | `Clock` | `EV`) removed the `ElectricityUseWidget`-specific `components` import so the dashboard wouldn't depend on a single widget folder, but 9 text labels inside `IoniqSplitPanel.qml` still referenced Hyundai's `QHMI_PHEVText` helper from that folder (`QHMI_PHEVText is not a type`).
  - Because QML stopped compiling the panel, the **Energy** slot rendered an empty black panel while **Compass**, **Clock**, and **EV** stayed on Hyundai's loading spinner without ever polling vehicle data.
  - All 9 labels now use self-contained Qt Quick `Text` items with `AssistantWindow`'s universal brand font (`AW_FONT_R_NORMAL`, falling back to `HKMC_FONT_R` when previewed standalone), restoring the dashboard across every Split-Screen host app (`Home`, `Navigation`, `Radio`, `Media`, `EV`, `Phone Projection`) and every card slot.
- **Fixes live power & vertical centering when the EV Dashboard is placed on `Compass`, `Clock`, or `EV`** *(caught by `@MMMZZZZ` in `#18`)*:
  - Guards the two remaining `ElectricityUseWidgetModelAW` lookups (`tick()` live power calculation and `area.y` full-height vertical offset) when `ElectricityUseWidgetModelAW` is absent on non-**Energy** cards, falling back cleanly to the live CAN values (`kw`, `clw`, `elw`, `htw`, `bcw`) and each host card's `fullSize` / `AssistantWindow` height.

<details>
<summary>Technical details</summary>

- `ui/IoniqSplitPanel.qml`: Replaced all 9 `QHMI_PHEVText` instances (`fontSize:`) with plain `Text` (`font.family: root.fontR; font.pixelSize:`), where `fontR` selects `"AW_FONT_R_NORMAL"` whenever hosted inside `AssistantWindow` (`libAssistantWindow.so.1` `AssistantWindowEngine::aw_initFont()` registers `AW_FONT_R_NORMAL` in every Split-Screen host process including `AppNavi`) and `"HKMC_FONT_R"` outside `AssistantWindow`. Added guarded `property bool fullSize` (checking `AWModel` + `parent.height`, `ElectricityUseWidgetModelAW`, `CompassWidgetModelAW`, `ClockWidgetModelAW`, and `PHEVWidgetModelAW`) for `area.y`, guarded `ElectricityUseWidgetModelAW` with `typeof` in `tick()` plus strict numeric check in `kw(v, w)` and immediate `root.tick()` on `read()`, and live-verified rendering, tile taps, and `n=1 -> n=8` polling on the Gen5W_L VM across `Compass` and `Clock`.
</details>

---

## [v2.8.4] — 2026-12-24 — Instant CarPlay Opening & Stable Bluetooth with Fast Boot Enabled

- **Fixes a 5–10 second delay opening Wireless CarPlay right after boot and prevents background Bluetooth restarts when Fast Boot is ON** *(reported by `@Fikatje` in `addioCable#34` on 2021 Kia EV6 `260128`)*:
  - Previously, **Fast Boot** lowered background head-unit apps (`Bluetooth`, `Setup`, `Bluelink/Kia Connect`, and `Voice Recognition`) too aggressively (`nice +18`) during the first minute after starting the car. On busy cold boots, the head unit's 10-second watchdog mistook those slowed-down apps for frozen apps and repeatedly restarted them in the background.
  - That background restart loop made the head unit wait 5–10 seconds before switching the screen to CarPlay on first connect, and restarting `BluetoothHMI` ~70 seconds after boot could re-trigger a classic Bluetooth phonebook/messages sync in the middle of Wireless CarPlay.
  - **Fast Boot** now uses a gentle priority nudge (`nice +5`) and restores normal priority immediately as soon as the Home Screen finishes drawing (~20 seconds after ignition), keeping the fast Home Screen startup while letting CarPlay open right away without restarting `BluetoothHMI`.
- **Richer CAN & battery pre-conditioning diagnostics in `IONIQ-Tools-USB-Collect-Logs`** *(`#17`, `@sarukeevy` on 2025 Hyundai Inster)*:
  - `ioniqApp-bugreport.txt` now automatically includes the latest SocketCAN capture tail and decoded DLT pre-conditioning / micom CAN TX traces (`dlt-can-precond.txt`) to make adding new vehicle CAN profiles (`2D` Inster / Kona EV / Niro EV) effortless from a single USB log report.

<details>
<summary>Technical details</summary>

- `backend/ioniq-fastboot.sh`: Reduced `LOWPRIO` from `18` to `5`, limited `$LATER` (`AppSetup`, `TmsGuiApp`, `TmsFgApp`, `AppVH`, `TmsVcrmApp`, `BluetoothHMI`) deferral strictly to the pre-`home_painted_3` window (`< 28 s`), added immediate `restore_later_prios` when `home_painted_3` completes so `ApplicationManager`'s 10 s registration/heartbeat watchdog never `SIGTERM`-cycles `$LATER`, allowed `front_app_drawn()` to match `front_drawing_application` regardless of signal ordering relative to `preloadcomplete`, and tightened post-`preloadcomplete` fallback release from `12 s` / `68 s` cap to `3 s` / `45 s` cap.
- `backend/collect_logs.sh`: Decodes the newest 3 `.dlt` traces once into a temporary file, extracts `dlt-can-precond.txt` (`NavigationTxMessage`, `BatteryCondition`, `WinterMode`, `WRITE Data`, `0x04ed`, `0x00c7`, `0x0227`), and appends both `latest-can-capture-tail.txt` and `dlt-can-precond.txt` (privacy-redacted) into `ioniqApp-bugreport.txt`.
</details>

---

## [v2.8.3] — 2026-12-24 — Choose Which Split-Screen Card Hosts the EV Dashboard (`Energy` | `Compass` | `Clock` | `EV`)

- **Host the Split-Screen EV Dashboard on `Compass`, `Clock`, or `EV` as well as `Electricity Use`** *(reported by `@formalistanbul` in `#16` on Hyundai IONIQ 6 `260820`)*:
  - On certain regional Gen5W_L trims (including Turkish-market **IONIQ 6** `260820`), Hyundai omits the **`Electricity use` (`Enerji tüketimi`)** option from **Setup → Layout → Split screen**, showing only **EV**, **Map**, **Radio/Media**, **Compass**, and **Clock**.
  - **IONIQ Control → Vehicle & Controls → Split-Screen EV Dashboard** now includes a 5-way card selector (**`Off` | `Energy` | `Compass` | `Clock` | `EV`**) so you can place the 15-tile EV Dashboard on **`Compass`** (`Pusula`), **`Clock`** (`Saat`), or **`EV`** (`Elektrikli araç`) on any Gen5W_L EV — or keep the default **`Energy`** (`Electricity use`) slot on cars that have it.
  - Translated across all 6 languages (**English**, **Deutsch**, **Français**, **Italiano**, **Svenska**, **Türkçe**).

<details>
<summary>Technical details</summary>

- `backend/ioniq-qmlpatch.c` & `patch/patch_qml.py` (`SPLITPATCH_VER=2`): Updated `patch_ringlist` (`QHMI_RingList.qml` / `QHMI_RingList4G.qml`) to forward `omShown`, `omDay` (`AWModel.dayNightSuffix === "#GUI_DAY"`), and `omTap` dynamically to any `load.item` with `omPanel === true` rather than hardcoding `pluginName === "ElectricityUsePlugin"`.
- `ui/IoniqSplitPanel.qml` & `backend/ioniq-evpanel.sh`: Removed unused `ElectricityUseWidgetEnums` / `"components"` imports so `IoniqSplitPanel.qml` loads cleanly inside `CompassPlugin` (`QHMI_CompassWidget_Main_AW.qml`), `ClockPlugin` (`QHMI_ClockWidget_ScreenMain_AW.qml`), `PHEVPlugin` (`PHEVWidget/qml/main_AW.qml`), and `ElectricityUsePlugin`, and emits `/PhevInterface` `com.lge.hkmc.avn.appfunc.appphev.phevinterface.requestSetPowerConsumpTimer` via `busctl` while visible.
- `systemd/ioniqapp-boot.sh`, `backend/ioniqappd.c`, `backend/ioniqapp-ctl.sh`, `backend/collect_logs.sh`: Added `/rw_data/ioniqapp/evpanel_slot` (`electricity|compass|clock|ev`), `POST /api/evpanel/slot`, `"slot"` in `/api/status`, and clean per-slot tmpfs bind/unbind.
</details>

---

## [v2.8.2] — 2026-12-24 — Populate Split-Screen EV Dashboard Tiles & Live 12V Voltage on Hyundai IONIQ 6

- **Fills in the Split-Screen EV Dashboard tiles on the Hyundai IONIQ 6** *(contributed & car-verified by `@Kobe-Wulteputte` in PR #15)*:
  - Previously, most tiles on the IONIQ 6 Split-Screen EV Dashboard stayed at `--` because the IONIQ 6 broadcasts its EV telemetry under 29-bit CAN-FD sub-frame IDs rather than the 11-bit IDs used by the IONIQ 5.
  - The dashboard now decodes the IONIQ 6's 29-bit frames for **Battery temperature**, **Motor power & live power graph**, **Energy left (`kWh`)**, **Climate power**, **Electronics power**, **Trip distance (`km`) & Trip energy (`kWh`)**, **Regen braking**, **Range at target charge `%`**, **Estimated DC fast-charge time**, and **Climate-off range gain (`+km`)**.
- **Live 12V system voltage (`V`) on the `12V battery` tile** *(`#15`, paired with `addioCable v1.2.25+`)*:
  - When paired with `addioCable v1.2.25+`, the **12V battery** tile displays live 12V DC/DC system voltage in Volts (e.g. `14.2 V`) on cars that report it on `can1` (`IONIQ 6`), while keeping the existing `%` reading on cars without `/run/iap2bt/ev-12v` (`IONIQ 5`).
- **Smarter parked charging detection & trip-start capture** *(`#15`)*:
  - Prevents BMS pack-energy rebound while parked after spirited driving on the IONIQ 6 from falsely showing a charging state.
  - Starts the trip counter cleanly even when the first odometer frame arrives several seconds after the initial trip energy counters (benefiting both `IONIQ 6` and `IONIQ 5`).

<details>
<summary>Technical details</summary>

- `backend/ioniq-evpanel.sh`: Maps verified 29-bit CAN-FD sub-frames (`0x08822502 -> 0x227`, `0x09425003 -> 0x253`, `0x0E439502 -> 0x397`, `0x02409001 -> 0x091`, `0x09425503 -> 0x258`, `0x02409002 -> 0x092`, `0x09425502 -> 0x257`, `0x0AC2B503 -> 0x2B8`, `0x0CC33003 -> 0x333`, `0x0CC33004 -> 0x334`) into `SAME`, decodes `0x0BC2FA02` byte 2 battery temperature (ignoring zeroed `can0` gateway copies unless temperature was already within `-2..+2 °C`), decodes `0x09425A02` remaining energy & fast-charge minutes while setting `V["est"] = 1` to suppress false stationary energy-rise charging detection, decodes `more` on `0x0AC2B502`, defers `begin()` via `V["wait"] = 1` until `0x227` odometer arrives, avoids AWK array auto-vivification in `rest()` via `got(k)`, and reads `/run/iap2bt/ev-12v` in `aux_volt()`.
- `ui/IoniqSplitPanel.qml`: Shows `[tr("12V battery"), root.num(o.v12, 1), "V"]` when `o.v12 > 0`, falling back to `o.b12` (`%`).
</details>

---

## [v2.8.1] — 2026-12-24 — Add "Apps" ("Ultra Light") CarPlay Climate Style (`Classic` | `Apps` | `Ultra`)

- **New middle CarPlay Climate Style option: `Apps` ("Ultra Light")** *(requested by `@Th0masDB` in `addioCable#40`, requires `addioCable v1.2.23+`)*:
  - **IONIQ Control → CarPlay & SSH → CarPlay Climate Style** now offers all three CarPlay climate layouts:
    1. **`Classic`** *(default)* — Standard CarPlay Home Screen with climate temperatures in the bottom dock and no re-pairing needed.
    2. **`Apps`** *(new)* — Standard CarPlay Home Screen **with your custom CarPlay wallpapers & widgets**, **no persistent right-hand climate sidebar** (leaving the full widescreen width for Maps and media), and dedicated **`Climate`** (including airflow direction buttons) & **`Vehicle`** apps right on the Home Screen.
    3. **`Ultra`** — Full CarPlay Ultra multi-panel shell with persistent right-hand climate sidebar and Ultra Light/Dark theme.
  - Switching between **`Apps`** and **`Ultra`** works immediately on the next CarPlay reconnect without forgetting or re-pairing your iPhone (only switching away from **`Classic`** for the very first time requires a one-time *Forget This Car* re-pair so iOS downloads the app icons).
  - Translated across all 6 supported languages (**English**, **Deutsch**, **Français**, **Italiano**, **Svenska**, **Türkçe**).

<details>
<summary>Technical details</summary>

- `ui/IoniqControlApp.qml`, `backend/ioniqapp-ctl.sh` (`get_carplay_ultra_style`, `cmd_carplay_ultra_style`, `cmd_carplay_ultra`), `backend/collect_logs.sh`: Added 3-way `classic|apps|ultra` support. Selecting `apps` writes `/rw_data/om/iap2/vs_apps`, clears `vs_classic` / `vs_ultra` / `/run/iap2bt/cpaac.ultra`, strips `,altScreen` / `,uiSync` from `/run/iap2bt/cpaac.ids`, stages `/run/iap2bt/cpaac.apps` (`0644`, Smack `*`) so `addioCable` (`iap2bt`) advertises the iAP2 theme `44C9FA31EC:985:19.0` while `libcpaac.so` & `iap2vs` keep single-display `vehicleStateProtocol`, and refreshes `iap2vs` via `iap2_bridge.sh vs-start`.
- `ui/lang_{de,fr,it,sv,tr}.js` & `backend/lang_{de,en,fr,it,sv,tr}.txt`: Added UI and backend strings (`393` UI texts, `111` backend texts, verified via `make check-i18n`).
</details>

---

## [v2.8.0] — 2026-12-24 — Petrol & Hybrid Car Support, 10.25" Screen Scaling & Home-Screen Add-ons

- **Petrol and hybrid cars no longer show electric-only features** *(contributed by `@baiileyp` in PR #14)*: IONIQ Control now detects the car's powertrain by itself. On cars that are not electric it leaves out **Battery Pre-conditioning** (menu row, status bar icon and `★` button option), **EV Routing Battery / Charging Plugs** and the **Split-Screen EV Dashboard**. Nothing changes on electric cars.
- **Pre-conditioning commands are blocked on cars that are not electric** *(`#14`)*: previously any car could send them.
- **Settings → Vehicle Type** (`Auto` | `Electric` | `Petrol / Hybrid`) if the detection ever gets it wrong. A car that cannot be identified keeps every feature.
- **`★` button pop-ups now follow your language** instead of always being in English.
- **Settings fits on one screen**: the six languages are now shown in two columns, so **System Information** is no longer cut off at the bottom.
- **Larger text on 10.25" screens** *(`#14`)*: IONIQ Control, the touch keyboard and the terminal keys detect the screen size and use larger small print on 10.25" screens. Text sizes on 12.3" screens stay the same.
- **No more cut-off or overlapping texts**: fixed on both screen sizes and in all six languages, for example the note behind **Open CarPlay** / **Test Pop-up** in **Vehicle & Controls**. Some long descriptions are shorter now.
- **Add-ons** *(`#14`)*: a separate app can now have its own tile on the Home screen, next to **IONIQ Control** and **Terminal**. See `docs/ADDONS.md`. Without add-ons, nothing changes.

<details>
<summary>Technical details</summary>

- `ioniq-qmlpatch` / `patch_qml.py`: Read `/rw_data/ioniqapp/addons/*/addon.conf` and add the tiles as a last step. Without add-ons the patched files are byte-identical to before. `ioniqapp-boot.sh` patches again when the add-ons change and calls their `run.sh`; `payload.sh` installs `ioniqapp/addons/*` from the stick after checking `SHA256SUMS`.
- `ui/Vehicle.js`: `isSmallScreen()` reads the pixel size in `-pitch:` (`0.1269` mm = 10.25", `0.1521` mm = 12.3"; both screens are 1920x720). Texts below 28 px use `font.pixelSize: fs(N)`, which adds 3–4 px on the small screen. `/api/status` also reports `vehicle.pitch`.
- Qt 5.4.1 on the head unit gives the Hyundai fonts taller lines than desktop Qt, so single-line texts now have an explicit `height` and long ones shrink to fit (`Text.HorizontalFit`).
- `backend/ioniq-vehicle.sh` & `ui/Vehicle.js`: Read `-et:` from the `AppHomeScreen` / `ApplicationManager` launch arguments (`8` = electric, `0` = petrol / diesel, `16` / `24` = hybrid; same rule as `addioCable`). The last value seen is kept in `/rw_data/ioniqapp/vehicle_et`, because `ioniqapp.service` starts before those apps at boot.
- `ioniqapp-ctl.sh`: `"vehicle":{"setting","type","ev"}` in `/api/status`, new `POST /api/settings/vehicle`, and `not_electric` replies from `precond/start`, `precond/toggle`, `starkey/*` (`precond`) and `evpanel/enable`. `ioniq-precond.sh` refuses by itself too. `settings.conf` now holds more than one key, so saving the language keeps the others.
- `ioniq-qmlpatch` / `patch_qml.py` (`QMLPATCH_VER=4`): Also write `Statusbar_main_noev.qml` (CarPlay button only); `ioniqapp-boot.sh` binds the one that fits the car. The other patched files are unchanged.
- `ioniq-starkey.sh`: `SETTINGS_FILE` was never set, so `msg` always fell back to English.
- `collect_logs.sh`: Adds `car_type`, `eco_type`, `lcd_type` and `optNSport` to the bug report.
</details>

---

## [v2.7.7] — 2026-12-24 — Fix Top-Bar Android Auto Foreground Switch on Built-In Broadcom Wi-Fi

- **Fixes the top-bar / `★` button falsely treating an active Wireless Android Auto session as disconnected on built-in Wi-Fi cars** *(reported by `@blfarkas` & `@AragornZH` in `addioCable#42`)*:
  - On head units with built-in Broadcom Wi-Fi (`IONIQ 5`, `IONIQ 6`, `Inster`, `Elantra`, `Kona`), Linux's generic `iw station dump` returns an empty list in hotspot mode even while an Android phone is actively connected.
  - `IONIQ Tools` now queries Broadcom's native `wl assoclist` first (falling back to `iw station dump` on external USB Wi-Fi adapters), so tapping the top-bar projection shortcut switches straight to your active Wireless Android Auto screen.

<details>
<summary>Technical details</summary>

- `backend/ioniqapp-ctl.sh` (`cmd_carplay_front`): Gen5W_L's Broadcom `bcmdhd` `1.363.68-bp16` driver does not populate `cfg80211_ops.dump_station` in SoftAP mode (`iw dev wlan0 station dump` exits `0` with empty stdout while `wl -i wlan0 assoclist` returns `assoclist <MAC>`). Query `wl -i "$_wl" assoclist` first when supported, falling back to `iw dev "$_wl" station dump` only when `wl` exits non-zero (`cfg80211` USB Wi-Fi modules).
</details>

---

## [v2.7.6] — 2026-12-24 — Turkish (`Türkçe`) Language Support

- **Full Turkish (`Türkçe`) translation** *(requested by `@formalistanbul` in `#13`)*:
  - All **IONIQ Control** tabs, the **Split-Screen EV Dashboard**, the on-screen touch keyboard, and native head-unit pop-up notifications are now available in **Türkçe** (`Settings → Language → Türkçe`).
  - Also syncs your `Türkçe` preference automatically with `addioCable` (`/rw_data/om/iap2/lang.conf`) for CarPlay Car Page & system notices.
- **6-language Settings picker without scrolling**: Adjusted row spacing in **Settings → Language** so all 6 supported languages (**Italiano**, **English**, **Français**, **Deutsch**, **Svenska**, **Türkçe**) fit on screen at once.

<details>
<summary>Technical details</summary>

- Added `ui/lang_tr.js` (`374` UI strings) and `backend/lang_tr.txt` (`108` backend & D-Bus notification strings), wired into `ui/I18n.js` (`{ code: "tr", name: "Türkçe", hint: "Turkish" }`), and verified 100% key and placeholder parity via `make check-i18n`.
- Updated `ui/IoniqControlApp.qml` language list row height (`78 -> 66 px`, list `396 px`) so 6 entries fit within the `606 px` left Settings pane without scrolling.
</details>

---

## [v2.7.5] — 2026-12-24 — Reliable USB Diagnostic Log Saving on exFAT Drives

- **Fixes empty / zero-filled diagnostic log files when unplugging an exFAT USB stick** *(reported by `@Adrixop95` in `addioCable#2`)*:
  - Previously, on exFAT-formatted USB sticks, the head unit could show the **"Logs Ready — You can unplug the USB stick now"** notification before finishing its internal USB flash write-out, leaving `ioniqApp-bugreport.txt` and `ioniqApp-logs.tar.gz` filled with zeroes if unplugged right away.
  - Log collection now forces a full per-file and USB-controller flash flush (`fsync`) and finishes all marker renames **before** showing the *"Logs Ready"* message, so your report is always 100% written to the stick as soon as the pop-up appears.

<details>
<summary>Technical details</summary>

- Gen5W_L mounts exFAT drives via Tuxera `texfat.ko`, where `sync(2)` (`exfat_sync_filesystem`) neither commits per-inode exFAT `ValidDataLength` under `truncate_lock` nor calls `exfat_io_barrier` (`blkdev_issue_flush` / USB SCSI `SYNCHRONIZE CACHE`), whereas `fsync(2)` (`exfat_fsync`) does both.
- Added `ioniq-qmlpatch --fsync <path>...` plus a `dd conv=notrunc,fsync` fallback (`usb_fsync`) in `backend/collect_logs.sh` and `deploy/payload.sh`, deferred the `"Logs Ready"` pop-up (`COLLECT_DEFER_POPUP=1` / `--popup-only`) until after `IONIQAPP-INSTALL.log` and `*.done` markers are `fsync`'d, and updated `collect_logs.sh`'s fallback D-Bus toast to touch-dismissible `keyID 2001`.
</details>

---

## [v2.7.4] — 2026-12-24 — Fix Brief Screen Freeze on Top-Bar Projection Button & Add 1-Tap Wireless Connect

- **No more screen touch freeze when tapping the top-bar CarPlay / Android Auto button while disconnected** *(reported by `@blfarkas` in `addioCable#42`)*:
  - Fixed two issues when tapping the top status-bar (or `★` button) projection shortcut while no phone was actively projecting:
    1. **Touch-dismissible system notifications**: On-screen pop-up notifications no longer block touches outside the pop-up while visible — tapping anywhere on the screen dismisses them immediately, and disconnected notices now clear in 2.5 seconds instead of 6 seconds.
    2. **No transition stall after a dropped Wi-Fi session**: Prevents asking the head unit to switch to a dead wireless Android Auto window right after turning off Wi-Fi/Bluetooth on your phone.
- **1-tap wireless reconnect from the top bar** *(requires `addioCable v1.2.18+`)*: Tapping the top-bar or `★` CarPlay / Android Auto shortcut while disconnected now automatically asks `addioCable` to start Wireless CarPlay or Android Auto on your paired phone!

<details>
<summary>Technical details</summary>

- `backend/ioniq-popup.sh`: Switched `NotifySystemPopupRequest` `keyID` from `1028` (absent from `noti_popup.xml`, falling back to `notiNormalPriority = 200 <= 89999` where `typeD.qml` sets `closePopupWhenPressOut = false` and swallows touches) to `2001` (`ENUMS::E_Type_D`, `keyNormalPriority = 200000 > 89999`, `closePopupWhenPressOut = true`).
- `backend/ioniqapp-ctl.sh` (`cmd_carplay_front`): Requires an `ESTABLISHED` `:5288` (`:14A8`) TCP socket and associated `wlan0` station when `/run/iap2bt/aa.active` is set, and triggers `GET http://127.0.0.1:7099/connect` when idle (with 5-language `projection_connecting_*` strings).
</details>

---

## [v2.7.3] — 2026-12-23 — Switch CarPlay Climate Style on Screen (`Classic` vs. `Ultra`)

- **On-screen CarPlay Climate Style switch** *(suggested by `@Th0masDB` in `addioCable#40`)*: When **CarPlay Climate & Car Page** is enabled (`View`, `Temp`, or `Full`), a new **CarPlay Climate Style** row appears right below it in **IONIQ Control → CarPlay & SSH** — no USB marker files needed:
  - **`Classic`** *(default)* — Shows climate controls along the CarPlay dock plus vehicle info, and works immediately on existing CarPlay pairings without re-pairing your iPhone.
  - **`Ultra`** — Unlocks dedicated **`Climate`** and **`Vehicle`** apps inside CarPlay (requires a one-time *Forget This Car* re-pair on your iPhone the first time you turn it on).
- Translated in all 5 supported languages (**English**, **Deutsch**, **Français**, **Italiano**, **Svenska**).

<details>
<summary>Technical details</summary>

- Added `POST /api/carplay/ultra-style` across `ui/IoniqControlApp.qml`, `backend/ioniqappd.c`, `backend/ioniqapp-ctl.sh`, `ui/lang_*.js`, and `backend/lang_*.txt`.
- Updates `/rw_data/om/iap2/vs_ultra` / `vs_classic`, stages or clears `/run/iap2bt/cpaac.ultra`, refreshes `/run/iap2bt/cpaac.vspi`, and restarts `iap2vs` via `iap2_bridge.sh vs-start`.
</details>

---

## [v2.7.2] — 2026-12-23 — Automatic Speed-Limit Chime Mute on Both 3-Option & 4-Option Cars

- **Works automatically across newer and older speed-limit menus**: Different Hyundai/Kia model years have either **4 speed-limit options** (including *Speed limit information*) or **3 options** (only *Assist*, *Warning*, and *Off*). IONIQ Tools now detects which menu your car has automatically:
  - **4-option cars (EU ISA2):** Selects *Speed limit information* at startup — keeping the speed-limit sign visible on the dashboard/HUD while muting the warning chimes.
  - **3-option cars:** Automatically selects *Off* at startup since *Speed limit information* does not exist on those cars.
- Never overwrites manual changes you make mid-drive, and works with both automatic startup muting and the physical `★` button shortcut.

<details>
<summary>Technical details</summary>

- Stages a read-only `tmpfs` QML USM bridge on `AppSetup`'s `Q_Appsetting_TopBar_New.qml` before `ApplicationLauncher` starts (`backend/ioniq-sli.sh`, `systemd/ioniqapp-boot.sh`; zero `/` writes, zero Smack denials), inspecting `modelUsm.listModelUsmDriveAssistSpeedLimit` and stopping immediately on cluster CAN RX confirmation (max 3 retries; 3-mode opt-out via `/rw_data/ioniqapp/sli_3mode_skip`).
- Fixed direct M-CAN fallback frames (`0x00C2` on 3DHigh and `0x04AE` for 3-mode *Off*).
</details>

---

## [v2.7.1] — 2026-12-23 — Swedish (`Svenska`) Language Support

- **Full Swedish translation** *(contributed by `@Gust3n` in PR #12)*: All **IONIQ Control** tabs, the **Split-Screen EV Dashboard**, the on-screen keyboard, and head-unit pop-up notifications are now available in **Svenska**.
- **Cleaner language picker**: All 5 languages (**Italiano**, **English**, **Français**, **Deutsch**, **Svenska**) fit on screen at once without scrolling.

<details>
<summary>Technical details</summary>

- Added `ui/lang_sv.js` and `backend/lang_sv.txt` (`375` UI strings and `103` backend messages across 5 languages verified by `make check-i18n`).
</details>

---

## [v2.7.0] — 2026-12-23 — Live EV Power & Efficiency Split-Screen Dashboard

- **Upgraded Split-Screen EV widget** *(researched by Hurty / `ioniq5-mods`)*: Turn on **Split-Screen EV Dashboard** in **IONIQ Control → Vehicle & Controls** to replace the stock right-hand *Electricity Use* split-screen panel across Home, Navigation, CarPlay/Android Auto, Media, and Radio with a live EV dashboard:
  - **Interactive live power & consumption charts**: Tap the chart to switch between **real-time power (`kW` used vs. regenerated/charging over the last 5 minutes)** and **driving efficiency over the last 30 km** (`kWh/100 km`, `km/kWh`, `Wh/km`, or `mi/kWh`). Tap the unit or trip period pill (*This drive*, *Last drive*, *Since charge*, *Last N km*) to cycle options.
  - **6 customizable live tiles (15 EV metrics)**: Tap any tile to cycle between Battery `%`, Range, Efficiency, Battery temp, Outside temp, Climate power (`kW`), Remaining energy (`kWh`), Climate-off range gain (`+km`), Trip distance, Trip energy, Regen energy, Electronics power (`kW`), Fast-charge time to target, Range at target, and 12 V battery `%`. Your tile layout and units are saved across reboots.
  - **Safe & lightweight**: Modifies nothing on the system partition (runs purely from RAM) and uses 0% CPU whenever the split-screen panel is closed. Works on **IONIQ 5**, **IONIQ 6**, **Kia EV6**, **Kia Niro**, **Hyundai Kona**, and **Hyundai Inster**.

<details>
<summary>Technical details</summary>

- `ioniq-qmlpatch --split` stages SHA-256-verified `tmpfs` bind-mounts over `ElectricityUseWidget` and `AssistantWindow` QML (`ui/IoniqSplitPanel.qml`, `patch/patch_qml.py`).
- `backend/ioniq-evpanel.sh` decodes 11-bit CAN, 29-bit CAN-FD, and 2D cluster frames via a local `/tmp/ioniq_panel/line` file dropbox + FIFO trigger (avoiding `AppNavi` `libssl` XHR conflicts).
</details>

---

## [v2.6.5] — 2026-12-23 — German (`Deutsch`) Language Support & Automatic CarPlay Sync

- **Full German translation**: All **IONIQ Control** screens, keyboard, and pop-up messages are now available in **Deutsch**.
- **Automatic CarPlay language sync**: Changing your language in **IONIQ Control → Settings** automatically applies the same language to `addioCable`'s CarPlay **Vehicle / Car Page** and notifications on your next connection.

<details>
<summary>Technical details</summary>

- Added `ui/lang_de.js` and `backend/lang_de.txt` (`332` UI strings, `101` backend messages), synced selected language to `/rw_data/om/iap2/lang.conf`, and updated `README.md`.
</details>

---

## [v2.6.4] — 2026-12-23 — More Reliable Speed-Limit Mute, Smoother App Overlay & Faster EV6 Boot

- **Reliable speed-limit warning mute on `260820` & IONIQ 6** *(Issue #9)*: Fixed speed-limit chime muting when *Settings → Vehicle* had not been opened yet after starting the car, added a new **`Mute 2s`** mode (simulating a 2-second press of the steering-wheel Mute button once per drive), and improved **`CAN`** mode across IONIQ 6, IONIQ 5, Inster, Kona, and Kia models.
- **IONIQ Control stays open while CarPlay/Android Auto connects** *(Issue #10)*: Background wireless connection updates no longer close **IONIQ Control** or **Terminal** unexpectedly (pressing the physical `HOME` button still closes them normally).
- **Safer CarPlay Climate default & cleaner Square Corners** *(Issue #10)*: **CarPlay Climate & Car Page** now defaults to **Classic** mode so existing iPhone pairings connect immediately without reconnect loops, and **Square** display corners keep normal side/bottom dock proportions.
- **Smoother Fast Boot on Kia EV6** *(contributed by `@arvkmr` in PR #11)*: Fixed an issue where **Fast Boot** could cause background apps and wireless projection to restart once shortly after first boot on `260128` EV6 units.
- **Stronger privacy masking in exported logs**: Masks additional device IDs, Wi-Fi frames, and serial numbers in diagnostic reports.

<details>
<summary>Technical details</summary>

- `backend/ioniq-sli.sh`: Primes `AppSetup` via `SetUSMInitialRequest`, emits dual `vrSetISLA(0)` + `vrSetISLA(3)` in `OEM` mode, adds single-shot `mute_2s_press`, and selects `0x00C2` / `0x0013` / `0x04AE` per USM family.
- `patch/patch_qml.py` (`QMLPATCH_VER=3`): Filters `onRequestUpdatePageIndexChanged` in `QHMI_HomeScreenMain_Advanced.qml`; `cmd_carplay_corners` writes `masks=1` without forcing `viewarea=1`.
- `backend/ioniq-fastboot.sh`: Announces `launched` only for `AppNavi` (`30`).
</details>

---

## [v2.6.3] — 2026-12-23 — 1-Tap Square Display Corners for CarPlay

- **Remove black corner triangles in CarPlay**: Added **CarPlay Display Corners (`Rounded` | `Square`)** under **IONIQ Control → CarPlay & SSH** (requires `addioCable v1.2.1+`). Choosing **Square** fills all four corners of rectangular 12.3" screens cleanly on your next CarPlay connection — no reboot needed.

<details>
<summary>Technical details</summary>

- Added `POST /api/carplay/corners` (`backend/ioniqapp-ctl.sh`, `backend/ioniqappd.c`, `ui/IoniqControlApp.qml`), updating `/rw_data/om/iap2/corners.conf` and `/run/iap2bt/cpaac.corners`.
</details>

---

## [v2.6.2] — 2026-12-23 — CarPlay Ultra Integration & Diagnostics

- **Support for `addioCable v1.2.2+` CarPlay Ultra**: Updated the **CarPlay Climate & Car Page** selector (`Off` | `View` | `Temp` | `Full`) to work seamlessly with CarPlay Ultra's `Climate` and `Vehicle` apps, including helpful on-screen instructions when re-pairing for the first time.
- **Better troubleshooting logs**: Diagnostic exports now include CarPlay Vehicle State (`iap2vs`) status and configuration summaries (with personal data redacted).

<details>
<summary>Technical details</summary>

- `POST /api/carplay/ultra` delegates dynamic `cpaac.vspi` generation to `iap2_bridge.sh vs-start`, keeps `/tmp/CANService` available in `View` mode for read-only initial queries, and collects redacted `/run/iap2bt/iap2vs.log` in `collect_logs.sh`.
</details>

---

## [v2.6.1] — 2026-12-23 — 1-Tap CarPlay Dock Position (`Auto` / `Bottom` / `Side`)

- **Choose where the CarPlay dock sits**: Added **CarPlay Dock Position (`Auto` | `Bottom` | `Side`)** in **IONIQ Control → CarPlay & SSH**. Leave it on **Auto** (side dock normally, bottom dock with CarPlay Climate), or pin the dock to the **Bottom** or classic **Side** rail. Applies on the next CarPlay connection without rebooting.

<details>
<summary>Technical details</summary>

- Added `POST /api/carplay/dock` updating `/rw_data/om/iap2/dock.conf` and `/run/iap2bt/cpaac.dock`.
</details>

---

## [v2.6.0] — 2026-12-23 — Instant Boot Disclaimer Skip, Faster Startup & CarPlay Climate Controls

- **No more boot "Confirm" screen flash + clean startup progress bar** *(researched by Hurty / `ioniq5-mods`)*: Hides the startup safety disclaimer before its first frame appears across Hyundai, Kia, and Genesis themes, shows a lightweight `"Starting up" → "Ready"` progress bar, and automatically confirms as soon as the system is ready (safely falling back to normal behavior during phone calls or system alerts).
- **Optional "Fast Boot (Navigation later)" toggle** *(researched by Hurty / `ioniq5-mods`)*: Turn this on in **IONIQ Control → CarPlay & SSH** to reach a responsive Home screen **~10–18 seconds faster** on cold starts by loading built-in Navigation quietly in the background 2 seconds after Home appears.
- **1-tap CarPlay Climate & Car Page selector**: Configure `addioCable v1.2.0+`'s CarPlay climate bar, Car Page telemetry, and Car Volume sliders (`Off` | `View` | `Temp` | `Full`) directly from the touchscreen. Pressing a physical `★` shortcut for Battery Pre-conditioning or Speed-Limit Mute now also shows a native banner inside CarPlay.

<details>
<summary>Technical details</summary>

- `patch/patch_qml.py` (`QMLPATCH_VER=2`) & `backend/ioniq-fastboot.sh`: Masks `Screen_AppStandbyClock_Confirm_Profile.qml` during `isComingAppID === 0` & `10`, feeds `/tmp/om_bootstat` at 1 Hz, and optionally defers `/navi/Bin/AppNavi.sign` preload via temporary RAM bind-mounts + priority boost until `GET /api/homeup?n=3`.
- Added `POST /api/carplay/ultra` and `/run/iap2bt/vs.notice` banner integration in `ioniq-precond.sh` / `ioniq-starkey.sh`.
</details>

---

## [v2.5.0] — 2026-12-23 — EV Routing Battery/Plug Picker & Separate Steering-Wheel `★` Button

- **Touchscreen EV Routing setup**: Choose your **EV Battery size** (`Auto`, `42` to `84 kWh`, or `Off`) and **Charging Plug type** (`CCS2`, `CCS1`, `NACS / Tesla`, `CHAdeMO`) directly in **IONIQ Control → CarPlay & SSH** — applies live without rebooting.
- **Separate Console `★` and Steering-Wheel `★` shortcuts**: Map the dashboard `★` button and steering-wheel `★` button independently to **`Off`**, **`Open IONIQ Control`**, **`Open CarPlay / Android Auto`** (without interrupting music), **`Toggle Battery Pre-conditioning`**, **`Mute Speed-Limit Warning`**, or **`Run Custom USB Script`**.

<details>
<summary>Technical details</summary>

- `POST /api/carplay/ev` updates `/rw_data/om/iap2/extra.conf`, `iap2bt.conf`, and `no_aa_ev`, hot-reloading `iap2bt` when idle.
- `backend/ioniq-starkey.sh` listens to both `NotifyKeyFrontPannelEvent` (`0x17`) and `NotifyKeySWRCEvent` (`0x02`) in a single event-driven `dbus-monitor` process.
</details>

---

## [v2.4.4] — 2026-12-22 — Fix CarPlay / Android Auto Shortcut Switching Audio to DAB Radio

- **Music stays on CarPlay / Android Auto when using shortcuts** *(`#7`, reported by `@laserranger3000`)*: Fixed an issue where tapping the top-bar or `★` button shortcut to open Wireless CarPlay or Android Auto could switch the car's audio over to DAB/FM radio.

<details>
<summary>Technical details</summary>

- Restored `AppHomeScreen`'s screen-only `UI_BASE` transition reasons (`reason=41` for CarPlay `110`, `reason=42` for Android Auto `111`) in `backend/ioniqapp-ctl.sh` instead of MediaGate source-switching `reason=97`/`98`.
</details>

---

## [v2.4.3] — 2026-12-22 — Stronger Privacy Protection in Diagnostic Logs

- **Redacts navigation addresses & extra device IDs** *(reported by `@Adrixop95` in `addioCable#2`)*: Exported bug reports now automatically scrub street names, route destinations, turn instructions, and additional Bluetooth MAC address formats before writing logs to your USB stick.

<details>
<summary>Technical details</summary>

- Extended `redact_stream` in `backend/collect_logs.sh` for BlueZ D-Bus `/dev_XX_...` paths, hyphenated/decimal MACs, and navigation/CAN-TP (`0x6E7` / `0x49B`) UTF-16LE strings.
</details>

---

## [v2.4.2] — 2026-12-22 — Fix Black-Screen Hang on USB Reboot & Android Auto Shortcut

- **Reliable automatic reboot after USB install or UI reboot** *(`#8`, reported by `@laserranger3000`)*: Fixed a bug where the screen could turn black and stay stuck until a pinhole reset when rebooting at the end of a USB installation.
- **Android Auto shortcut improvements** *(`#7`, reported by `@laserranger3000`)*: Fixed the shortcut targeting the wrong internal app ID for Android Auto so active Android Auto sessions open reliably.

<details>
<summary>Technical details</summary>

- `reboot_hu()` in `deploy/payload.sh` now detaches `/tmp/.iq-reboot.sh`, exits `payload.sh` immediately so `usbautomount` releases the mount, lazy-unmounts USB, and enforces `systemctl --force reboot` after 3 s.
- Updated Android Auto foreground target from `appid=109` to `appid=111` (`APP_ANDROIDAUTO`) and added SocketCAN interface counters to `collect_logs.sh`.
</details>

---

## [v2.4.1] — 2026-12-22 — Fix CarPlay / AA Shortcut Detection, Auto-Confirm on Cold Boot & Faster AIO Install

- **Top-bar & `★` shortcuts recognize active CarPlay / Android Auto** *(`#5`, reported by `@laserranger3000`)*: Fixed false `"Projection not connected"` pop-ups when CarPlay or Android Auto was already running.
- **Reliable Auto-Confirm on cold start** *(`#6`, reported by `@laserranger3000`)*: Fixed the boot safety-disclaimer auto-confirm turning itself off right at power-on while still pausing safely whenever a real system pop-up appears.
- **Faster All-in-One USB installation** *(`#5`)*: Removed an unnecessary 60-second log export pause during combined `IONIQ-AIO-USB-Install.zip` installs.

<details>
<summary>Technical details</summary>

- Fixed leading-whitespace D-Bus output parsing and `ask_android_auto_play_enable_status` in `backend/ioniqapp-ctl.sh`.
- Updated `m_currentPopupID` / `m_appIDFromAppMainFront` guards in `patch_qml.py` / `ioniq-qmlpatch.c` from `!== 0` to `> 0` (stock `AppStandbyClock` initializes them to `-1`).
</details>

---

## [v2.4.0] — 2026-12-22 — French (`Français`) Language Support

- **Full French translation** *(contributed by `@kelyaenn` in PR #4)*: Choose between **English**, **Français**, and **Italiano** in **Settings → Language** across the entire app, keyboard, and system notifications.
- **Resilient All-in-One installer**: If an unrecognized custom UI theme prevents IONIQ Tools from patching the Home screen during a combined `IONIQ-AIO` install, it now saves a diagnostic log and still completes the `addioCable` wireless projection install cleanly.

<details>
<summary>Technical details</summary>

- Added 1-file-per-language `ui/lang_<code>.js` and `backend/lang_<code>.txt` verified at build time by `scripts/check_i18n.py` (`make check-i18n`), plus graceful `chain_next` handoff in `deploy/payload.sh`.
</details>

---

## [v2.3.0] — 2026-12-22 — Kia & Genesis Theme Support, EU Speed-Limit Mute on Ignition & English Default

- **Works on Kia & Genesis Gen5W_L themes too** *(`#3`, reported by `@skinkie`)*: Automatically supports Hyundai EV (`eco3.0`), Kia / Hyundai standard (`new2.0` — EV6, Niro, Sportage, Ceed, Sorento), and Genesis (`genesis`) interfaces, including high-contrast icons on Kia's dark status bar and automatic Home-screen page expansion when the last page is full.
- **Automatic EU Speed-Limit Warning adjustment at startup** *(`#1`, requested by `@prat89`)*: Added **Speed Limit Info (`SLI`)** controls under **Vehicle & Controls** to automatically adjust EU speed-limit chimes once each time you start the car.
- **English by default** *(`#2`, `@thewillwilson`)*: Fresh installations now start in English instead of Italian.

<details>
<summary>Technical details</summary>

- Extended `ioniq-qmlpatch.c` across `qml_eco3.0`, `qml_new2.0` / `new_qml`, and `qml_genesis`, and added event-driven `backend/ioniq-sli.sh` triggered on `ApplicationManager` `ign_status` (`0 → 1`).
</details>

---

## [v2.2.1] — 2026-12-22 — Safer Upgrades on Reused USB Sticks

- **Clean upgrades without reformatting your USB stick**: Upgrading an existing dual-install USB stick to the new All-in-One package now automatically prefers the latest `addioCable` installer and cleans up leftover older files.

<details>
<summary>Technical details</summary>

- `deploy/payload.sh` prioritizes `iap2/payload.sh` and removes stale `payload.carplay.sh` before legacy fallback.
</details>

---

## [v2.2.0] — 2026-12-22 — Easy Single-Stick Coexistence with `addioCable` & Wireless Mode Picker

- **Combine `IONIQ Tools` and `addioCable` on one USB stick with zero file renaming**: You can now unzip both packages onto the same USB stick in any order (simply click *Replace* on `payload.sh`), or use the single All-in-One `IONIQ-AIO-USB-Install.zip` package.
- **Touchscreen Wireless Mode selector**: Switch `addioCable v1.1.8+` between **Both (CarPlay & Android Auto)**, **CarPlay Only**, and **Android Auto Only** directly inside **IONIQ Control**.

<details>
<summary>Technical details</summary>

- Added self-contained `ioniqapp/payload.sh` + `ioniqapp/SHA256SUMS` bidirectional chaining (`IONIQAIO_NO_CHAIN` / `IONIQAIO_FROM_IQ`) and `POST /api/carplay/mode` syncing `/rw_data/om/iap2/mode.conf` & `/run/iap2bt/mode`.
</details>

---

## [v2.1.0] — 2026-12-22 — Ready-to-Unzip USB Packages, 1-Tap Bug Reports & Custom Boot Videos

- **Ready-to-use USB zip downloads (no building or terminal required)**: Releases now publish ready-to-unzip **`IONIQ-Tools-USB-Install.zip`**, **`IONIQ-Tools-USB-Collect-Logs.zip`**, and **`IONIQ-Tools-USB-Uninstall.zip`** packages containing zero proprietary car files.
- **1-step privacy-safe log export**: Export `ioniqApp-bugreport.txt` to USB directly from **Tools & Logs → Export All to USB** or with `IONIQ-Tools-USB-Collect-Logs.zip` — Wi-Fi passwords, VINs, phone numbers, SSH keys, and middle MAC digits are scrubbed automatically.
- **Custom Boot Logo & Splash Animation**: Switch between all 8 built-in Hyundai, N, Kia, and Genesis startup animations or load your own `.mp4` video from USB (safely mounted in RAM without modifying system storage).

<details>
<summary>Technical details</summary>

- Added static Silvermont C on-car QML patcher (`backend/ioniq-qmlpatch.c` with built-in SHA-256 verification), `backend/collect_logs.sh`, `backend/ioniq-bootlogo.sh`, and `.github/workflows/release.yml`.
</details>

---

## [v2.0.0] — 2026-12-21 — Initial Release of IONIQ Control & Terminal

- **Native touchscreen control center (`IONIQ Control`) & on-screen `Terminal`** for rooted Gen5W_L (`1920×720`) head units, featuring Day/Night themes and live zero-reboot installation:
  - **Vehicle & winter tools**: Manual Battery Pre-conditioning, Bluelink Remote Climate auto-heated front seats, and offline OTA Update Blocker (while keeping Bluelink & SOS active).
  - **Shortcuts & convenience**: Auto-Confirm startup safety disclaimer, Top Status Bar quick-action icons, physical `★` button remapping, and native on-screen pop-up confirmations.
  - **Connectivity & power tools**: Live Wireless CarPlay toggle, Wi-Fi client manager, Dropbear SSH (`:2222`), in-app Log Viewer + USB export, CAN Bus Logger, USB Script Runner, and full local `Terminal`.
