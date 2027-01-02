# Changelog

Notable changes to IONIQ Tools (`ioniqApp`), newest first.

## Unreleased

- Traditional Chinese (`繁體中文`, `zh`) language for Taiwan: adds `ui/lang_zh.js` and `backend/lang_zh.txt` (complete, `check_i18n.py` clean), lists it under **Settings -> Language**, localizes the `%1 Control` Home tile / app name (`HomeControl.js`, `brand_app_name`, `QMLPATCH_VER=16`), and detects a Chinese head unit for **Auto (Vehicle)** via `STR_HOME_SETUP` (`設定`) and `zh*` locales / `translation_zh*.qm`.

## v2.9.0-beta20 (2027-01-01)

- Fix IONIQ 5 11-bit DC charging monitor regression (`#182`): prevents 11-bit `0x326` (`d[0] = 0x01` while VCMS DC charging is active) from clearing `dc` / `chg` set by `0x25C`, while still clearing cleanly when charging stops (`#62`).
- Fix `"Since charge"` and `"Last drive"` cluster economy unit conversion and IONIQ 6 29-bit decoding (`#182`, `#222`): decodes `CLU_AvgFuelCnsmptnUnitSta` (`au`: `km/kWh`, `kWh/100km`, `mi/kWh`) from `0x226` / `0x08822501`, digit scale flags (`ad` / `ld`) from `0x227` / `0x08822502` and `0x2FF` / `0x0BC2FF01`, adds `0x0BC2FF01` to the 29-bit alias map, and converts both in `IoniqSplitPanel.qml` via `cluWhPerKm()`.
- Fix mid-drive `Trip distance` and `Trip energy` drops and stationary charger `kw` jitter (`#222`, `#223`): unwraps `0x397` 16-bit signed motor Wh wrap-around above `32.8 kWh`, anchors `os` / `ws` / `drvs` cleanly on mid-drive keeper resume, and guards the `kw` charging clear against small stationary inverter/chiller ripple while plugged in or charging.
- Full 2D EV Split-Screen Dashboard support for Hyundai Inster and Kona EV (`#222`): decodes `0x56E` odometer, `0x56F` cumulative motor/regen/climate/LDC Wh counters, `0x57E` battery heater Wh sum, and `0x50C` average economy (all guarded by `!is3d`), adds `/run/iap2bt/ev-temp-min` bridge fallback and a cached 12 s passive `ioniq-autoheat ev2d` `can1` BMS probe (`0x5D6` cell min/max temperature and `0x595` pack voltage/current), and includes `/tmp/ioniq_evstats/line` and `/tmp/ioniq_panel/line` in `collect_logs.sh`.

## v2.9.0-beta19 (2027-01-01)

- Eliminate cold-boot 100% CPU DLT scan storm and speed up USB log export under 15 s (`#201`): runs `ioniq-evpanel.sh` `keeper()` at `nice -n 19`, defers initial historical `.dlt` scanning until `/proc/uptime` reaches `75` s (or `/tmp/ioniq_evstats/want_now`), pauses while `/tmp/ioniq-usb-export.lock` is active, persists the processed `.dlt` watermark to `/rw_data/ioniqapp/evstats_state` (writing only when changed), and caps cold-boot scanning without prior state to the 3 newest `.dlt` files with inter-file yields; updates `collect_logs.sh` to `renice -n 5`, targeted `du -sk`, single-pass `/proc/[0-9]*/stat` process & top-15 CPU reporting, and `0A` (`LISTEN`) TCP filtering.
- Fix local EV Start and Stop Charging on 3D / E-GMP vehicles (`#171`): switches `ioniq-charge.sh` 3D mode to `TmsRemoteApp`'s disassembly-verified `TestCrypto`-staged `busctl` sequence (`SetTMUOBCWakeUp(1)` + `SetCANFixedMicomRecv` `0x04F1` IG3 ON for both start and stop, `SetCCANMicomRecv` `0x039B` on C-CAN held `6 s` with re-asserts for start and `0.8 s` for stop, followed by IG3 OFF and neutral C-CAN release) while preserving the 2D / PHEV (`0x0174`, `0x0587`, `0x0014`) fallback.
- Remote Climate HV battery preconditioning toggle and duration sync (`#206`): exposes **Remote Battery Preconditioning** in `IONIQ Control -> Remote Climate` across all 10 languages (`/api/rclimate/precond`, `rclimate.precond` in `/api/status`) and syncs `ioniq-precond.sh` session duration with `rclimate.conf` `max_min` so remote preconditioning is not capped at 30 min during longer `IG3` sessions.
- 12V battery discharge warning OSD mute v2 (`#211`): bumps `QMLPATCH_VER=15`, checks `AppOSDEngine.getMode() === 120` (with string fallback) across `onOsdData`, `onOsdUpdate`, and `onOsdBaseData` in `mainOSD.qml`, and bakes `ioniqMuteBattOsd` directly into the `/run` tmpfs patched file at bind time and on toggle (`sync-osd`) with zero `file://` XHR dependency.
- Fix Wi-Fi Info AP active detection (`#216`): requires `wpa_state=COMPLETED`, `mode=AP` or `P2P GO`, and `freq > 0` before reporting `ap_active=true` / `wifi_mode="ap"`.
- Hyundai i30 (`PDe_PE2`) and IONIQ PHEV (`AE_P_PE`) improvements (`#217`, `#218`): adds `0x316` byte 6 vehicle speed fallback in `ioniq-drivedata.h` whenever `0x386` is absent (`0x386` always takes priority when present), and fixes `ioniq-bootlogo.sh` `detect_target_from_vehicle_meta()` to select `hyundai.mp4` for `-ke:na` non-EV Hyundai models consistently with `detect_target_from_cmdline()`.
- Fail-closed post-uninstall verification (`#248`): stops `ioniqapp.service` and verifies `/etc/systemd/system/ioniqapp.service`, its `multi-user.target.wants` symlink, and `/rw_data/ioniqapp` are actually removed before logging `OK` or writing `IONIQAPP-UNINSTALLED.txt`.

## v2.9.0-beta18 (2026-12-31)

- Fix `"Service offline"` during USB log export and instant collection pop-up (`#201`, `#205`): dispatches `--collect-start-popup` and `--popup-only` at the top of `collect_logs.sh` before secret discovery or `renice` (and runs the start pop-up synchronously in `deploy/payload.sh`), records `/tmp/ioniqapp-combined-collect.ts` after combined AIO collection, serves stale-while-revalidate `/api/status` in `ioniqappd` with live C-parsed `/tmp/ioniq-usb-export.lock` status and zero extra shell forks while busy, aborts stale status polls in `startAction()` with 3-failure hysteresis and 3 s offline retry in `IoniqControlApp.qml`, and includes `du -xh -d 2 /rw_data` in diagnostic summaries.
- Built-in DHCPv4 client and bundled Dropbear SSH for modern Rust SINON `v1.0+` (`#208`): adds a static Silvermont RFC 2131 DHCPv4 client (`ioniq-dhcpc`, automatic fallback when `udhcpc` is absent), opens `UDP 67 -> 68` in `ensure_firewall_wlan`, seeds `busybox` from either `sinon-busybox` or `busybox`, and builds static MIT-licensed `dropbearmulti` (`2024.86`, `scripts/build-dropbear.sh`, `NOTICE.md`) for out-of-the-box Wi-Fi DHCP and SSH without external BusyBox or Dropbear binaries.
- Cold-boot Lane Keep Assist (`LKA`) and manual `Test` trigger fix (`#212`): initializes `sawIgnOff = !lastIgnOn` across `ioniqSliBridge`, `ioniqFawBridge`, and `ioniqLkaBridge`, raises `ioniqLkaReadyTimer` (`20 s`), `cfgMaxBusyRetries` (`12`), and `cfgMaxRetries` (`5`), wires `apply_lka "boot_confirm"` into the `+21 s` boot pass, and adds a lightweight `lka_seq` poll timer while ignition is on so `Test` and mode changes always re-arm from any `DONE_SKIPPED` state.
- Experimental opt-in CLI and USB markers (off by default): adds `precond=on|off` in `ioniq-rclimate.sh` (`rclimate-precond-on` / `rclimate-precond-off`, `#206`) to start and stop `ioniq-precond.sh` around active `IG3` Remote Climate sessions on EVs, and extends `patch_osd_main()` (`QMLPATCH_VER=14`, `mute-batt-osd-on` / `mute-batt-osd-off`, `#211`) to suppress the periodic 12V battery discharge warning OSD when opted in.
- Swedish localization (`#210`): restores trailing newline at EOF of `backend/lang_sv.txt`.

## v2.9.0-beta17 (2026-12-31)

- USB drive opt-out marker (`#199`, requested by `@biuklija`): skips any mounted USB drive containing `.ioniqapp-ignore`, `ioniqapp-ignore`, `.ioniqapp-ignore.txt`, or `ioniqapp-ignore.txt` in its root before remounting or probing, so permanent music drives on USB hubs are never touched during USB insert or `Export to USB`.
- USB log-collection start pop-up and live status (`#201`, requested by `@biuklija`): shows an immediate localized start pop-up (~20 to 45 s estimate) as soon as USB-stick log collection begins and exposes `/tmp/ioniq-usb-export.lock` in `/api/status` so `IONIQ Control` displays a live collection banner and top-bar pill across app switches.
- Pause on Mute for wireless Android Auto (`#58`, `addioCable#238`, contributed by `@Kobe-Wulteputte`): updates **Pause music while muted** labels, Option Guide notes, and notifications across all 10 languages to cover both wireless CarPlay and wireless Android Auto.
- Danish UI refinements (`#200`, contributed by `@The-Exterminator`): applies 35 native Danish wording refinements across `ui/lang_da.js` (including the `beta16` Console Tune Switch strings) and clarifies `/etc/systemd/system` boot unit placement in `README.md`.

## v2.9.0-beta16 (2026-12-31)

- Console Tune switch in CarPlay and Android Auto (`#128`, requested by `@acn128` with live faceplate key capture from `@blfarkas`): adds an opt-in **Console Tune Switch** selector (`Off` / `Up = Next` / `Up = Previous`, with `Press = Play/Pause`) under **Controls** across all 10 languages, plus `ioniq-starkey tunekey` / `ioniqapp-ctl.sh tunekey` CLI and `/api/tunekey_mode` daemon support (`tunekey_mode` mirrored to `/rw_data/om/iap2/tunekey_mode` for `libcpaac.so`).
- Danish UI refinements (`#196`, contributed by `@The-Exterminator`): applies native Danish wording refinements across `ui/lang_da.js`.

## v2.9.0-beta15 (2026-12-31)

- Complete localization of Terminal, TouchKeyboard, and remaining Control labels (`#195`, reported with Danish strings by `@The-Exterminator`): localizes `TouchKeyboard.qml` (`Wi-Fi Password`, `Connect`, placeholders), `IoniqTerminalApp.qml` (`Home`, `Reset`, `Terminal`, `Bottom`, `PgUp`, `PgDn`, `Hide Keys`, `Keyboard`, `Space`, `Backspace`, `Enter`, and daemon status text), and the remaining unwrapped labels in `IoniqControlApp.qml` (`< Home`, `CarPlay Wireless`, `Password`, `Stock - Hyundai E New`) across all 10 languages.
- Home polling resilience and idle terminal CPU (`#193`, `#194`, contributed by `@Adrixop95`): keeps at most one `/api/starkey/poll` request in flight from `AppHomeScreen` (`QMLPATCH_VER=13`, aborting after 4.5 s if unanswered) and blocks `select()` without a 100 ms periodic timeout in `ioniqtermd` so the idle terminal daemon generates zero wakeups.

## v2.9.0-beta14 (2026-12-31)

- Faster `ioniqapp.service` startup (`#188`, `#189`, contributed by `@Adrixop95`): skips spawning the nine watcher scripts while `AppLauncher` waits whenever their options are off and no runtime state exists (~92 fewer processes at boot), and bind-mounts `mainOSD.qml` over `AppOSDManager` only when `mute_ims_osd` (`#175`) is enabled so cars with the option off skip both the mount and its 5 s background poll.
- Faster CarPlay connecting overlay localization (`#191`, contributed by `@Adrixop95`): reads all ten connecting-page strings in a single `awk` pass (`msgs_json`, `420 -> 13` processes on `/api/carplay/wait?extra=100`) and skips brand token expansion in `msg` when no `@` token is present.

## v2.9.0-beta13 (2026-12-31)

- Kia EV6 heated steering wheel fallback (`#183`): when the standard `AppHomeScreen` `0x04CA` toggle leaves `0x418` (`d[1] & 0x04`) off on vehicles with a physical console steering-wheel heater switch, `ioniq-autoheat` falls back to `AppVH` voice-control `0x04A1` (`d[1]=0xDF` / `0xF7` ON and `0xCF` / `0xF3` OFF for Auto-Off `#167`, strictly whitelisted with all window bytes `0xFF`) and then `TmsRemoteApp` `0x04A2` wheel-only (`d[2]=0xDF`), verifying live `0x418` readback after each stage.

## v2.9.0-beta12 (2026-12-31)

- Terminal scrollback & ERIS Dropbear SSH (`#136`): adds a 300-row scrollback ring buffer to `ioniqtermd` (`POST /api/term/scroll`) with vertical touch-drag scrolling and `PgUp` / `PgDn` / `Bottom` controls in `IoniqTerminalApp.qml`, and probes `dropbear -h` before passing `-e` or `-m` (plus ERIS `authorized_keys` paths) so SSH starts cleanly on ERIS as well as SINON.
- Switch CarPlay Phone friendly Bluetooth name (`#121`): resolves the paired phone's friendly Bluetooth label via `vbtd` `org.bluez.Device.Device.v2_0.getAliasAttribute` in `ioniq-starkey.sh` when `getNameAttribute` is absent.
- Localized header text layout (`#153`): fixes a Qt 5.4 `implicitWidth` + `fontSizeMode: Text.HorizontalFit` binding loop that clipped the top-right `"WLAN getrennt"` Wi-Fi status label in German and adds a static lint check in `scripts/check_qml.py`.

## v2.9.0-beta11 (2026-12-30)

- Localized app title (`#178`): translates `"%1 Control"` across the Home screen tile (`HomeControl.js` and `QMenuPageNoDrag`, `QMLPATCH_VER=12`), the Home icon arrangement editor, the `IoniqControlApp` top bar, and backend toast notifications across all 10 supported languages (for example `IONIQ Kontrol` in Danish, `IONIQ Steuerung` in German, `Controllo IONIQ` in Italian, `Contrôle Kia` in French).
- Danish backend text polish (`#173`): refines `backend/lang_da.txt` notifications with native Danish phrasing contributed by `@The-Exterminator`.

## v2.9.0-beta10 (2026-12-30)

- Danish (`da`) language support (`#173`, contributed by `@The-Exterminator`): adds complete Danish UI and backend localization across `IONIQ Control`, split-screen EV and fuel dashboards, status bar pop-ups, and automatic `AppHomeScreen` language detection.
- Ignition Auto-Heat auto-off timer (`#167`): adds an optional `Off / 5 / 10 / 15 / 20 min` countdown in **Climate** that automatically turns off seats and steering wheel warmed at cold start while respecting any manual changes made during the drive.
- Custom EV Routing battery capacity (`#168`): adds a `38.3 kWh` preset (IONIQ Electric) and a `Custom...` kWh input (`20.0-200.0 kWh`) in **CarPlay & SSH** without overwriting custom `ev_battery_kwh` values when changing plug types.
- Vehicle & Controls additions (`#171`, `#175`, `#176`, `addioCable#217`): adds experimental local **Start / Stop Charge** actions (CLI `ioniqapp-ctl.sh charge start|stop` and confirmed UI controls using `TmsRemoteApp` `0x04F1`/`0x0174` and `0x039B`/`0x0587`), an opt-in switch to mute the seat-memory `"Not available while driving"` OSD toast (`AppOSDManager` `id=61, info=24, event=50`), an optional **Kia EV6 Home screen graphic** override on `eco3.0` units, and fixes `Open IONIQ Tools` from CarPlay Ultra's Car Page (`open_control`).

## v2.9.0-beta9 (2026-12-30)

- Restart button and USB installer (`#166`, `#146`): request the native Micom hardware reset (`com.lge.car.micom.ihu.SetHWPeripheralReset`) after flushing storage with `sync`, keeping `systemctl reboot` as fallback, so the head unit boots cleanly once after restarting from IONIQ Control.

## v2.9.0-beta8 (2026-12-30)

- Fast Boot (`#129`): when reversing right after startup, the rear/front camera (`APP_CAMERA` / `APP_CAMERAFRONT`) no longer counts as the Home screen being drawn and extends the Home paint wait cap (up to +30 s), preventing `AppNavi` from launching during the Confirm-to-Home transition.
- Split-screen EV dashboard on 2D M-CAN vehicles (`#132`, Hyundai Kona Electric `OS_E_PE` and Hyundai Inster): ignores `ElectricityUseWidgetModel.consumptionPwr === 0` on 2D `E_CAN_2` (`canType === 0`) so live M-CAN climate power (`o.clw`) is no longer shadowed by `0.0 kW`.
- Control UI & System Information (`#163`, `#164`): adds an experimental **Parked apps (Android Auto)** switch in `CarPlay & SSH` (`aa_dhu`), displays the installed `addioCable` version next to `IONIQ Tools` in System Information, prevents `"Auto-detected: ..."` label overlap in Settings, and asks before disruptive actions (disconnecting CarPlay/Wi-Fi, disabling auto-start, allowing OTA, deleting logs/networks, or running USB scripts as root).
- CPU & USB boot performance (`#158`, `#161`, `#162`): answers Home's 5 Hz `/api/starkey/poll` and `/api/carplay/opening` queries in-process without forking, replaces external processes in USB marker scanning with pure shell, skips cold-boot log collection when an install stick stays plugged in, and masks colon-delimited USB `SerialNumber:` kernel lines in log reports.

## v2.9.0-beta7 (2026-12-30)

- Split-screen EV dashboard on 2D M-CAN vehicles (`#132`, Hyundai Kona Electric `OS_E_PE` and Hyundai Inster): decodes signed traction/regen power (`0x57D`), PTC cabin heater (`0x56B`), A/C compressor and extra climate-off range (`0x56A`), and battery heater/chiller care power (`0x57E` + `0x135`).
- Control UI polish (`#153`, `#154`, `#156`): auto-sizes the busy modal card (`640..1360 px`) so long German/localized labels never clip, debounces HUD brightness `+/-` steppers silently (`800 ms`) without flashing a blocking modal on every tap, and retries loading localized words on the Home connecting overlay if the first fetch arrives early.
- USB install & log collection: arms persistent `collect-ioniqapp-keep` after deploy so re-inserting the install USB stick after a drive exports logs automatically every time while skipping redundant cold-boot exports (`< 75 s` uptime) when the stick is left plugged in across the install reboot.
- Diagnostics privacy (`#156`): masks signed-char `bcmdhd` peer MAC addresses (`for peer ffffffde:...`) in collected log bundles and updates the European 40 MHz `Automatic` hotspot note in `docs/SETTINGS-GUIDE.md`.

## v2.9.0-beta6 (2026-12-29)

- Split-screen EV charging dashboard (`#62`): unified the `evchg` `CAN_RAW_FILTER` whitelist with a single `kEvchgIds[]` table so live BMS charging demand (`0x0C832003` / `0x323`), EVSE current and power limits (`0x0CC33A01` / `0x33B`), and plug status (`0x0C030A01` / `0x30B`) reach user space instead of being filtered out in kernel space.
- `v2.9.0` Control UI fixes: restored full-row tap navigation on **Wi-Fi Connections** (`>`), moved Option Guide triggers to dedicated `i` buttons on USM checkbox rows, added horizontal auto-fit / elision across translated row titles, gated `addioCable`-only rows when standalone, kept toast banners inside Column 2, and suppressed false AAC shim warnings on Wi-Fi-less Kia EV6 (`vbtd-63`) units.
- End-to-end **Genesis** Copper theme support (`QMLPATCH_VER=10`): detects `JW*` / `JX*` / `JK*` / `RG3*` / `IK*` and `-gui:2` across `ioniq-lang.sh`, `ioniq-bootlogo.sh`, `ioniqapp-ctl.sh`, `ioniqappd`, `ioniq-qmlpatch`, and the Control UI, and adds a manual **Genesis** theme option in **Settings**.
- Home screen custom tile layout (`HomeTiles`): reloads automatically on late Micom D-Bus `ecoTypeChanged` / `isWideScrChanged` transitions without recursion (`AppHomeScreen`) and sets Smack `*` labels on `/rw_data/eco-home-tiles` JSON files.
- Auto-Heat & diagnostics: added a 120 s post-ignition passenger seatbelt/occupancy watch on `can1`, removed remaining Italian UI fallback strings, fixed BusyBox `ps` PGID lookup in `ioniq-radiolog.sh`, and added a 10-vehicle CI regression matrix (`tests/vehicle-matrix.sh`).

## v2.9.0-beta4 (2026-12-29)

- Custom Boot Logo (`#146`): resolves the vehicle's active `/app/bin/*.mp4` boot animation dynamically instead of hardcoding `/app/bin/hyundaiENew.mp4`, fixing custom and preset boot videos on Kia EV6 (`kiaE.mp4`), Kia non-EV (`kia.mp4` / `kiaN.mp4` / `kia8.mp4`), and Genesis (`genesis.mp4` / `genesisN.mp4`) units while normalizing the unit's own default preset back to `stock` without self-bind-mounting.
- HUD Auto-Brightness, **Follow Cluster**: at night the HUD follows the 1-100 value of the cluster menu evenly; before, it was at full brightness from about 47 on (#104). By day nothing changes.

## v2.9.0-beta3 (2026-12-29)

- **Car Hotspot Wi-Fi** has **5 GHz, 40 MHz** as a test, the same as the USB marker `ht40-on`, without a stick (addioCable#115).
- Collecting and exporting logs is much faster: the privacy filter no longer runs its slow rules on lines that cannot need them (28 s to 0.3 s for one file, same result), and the radio is asked for its interfaces once per version instead of every time.
- **Export All to USB** writes CAN captures to one folder, `ioniq-can`, and skips those that are on the stick already.
- `ioniqApp-logs.tar.gz` has `00-index.txt`: what each file is, where it comes from and whether it is whole. All logs in it end in `.log`.
- Split-screen EV charging dashboard: fixed false charging screen triggers in Park when unplugged by clearing sticky `V["dc"]` / `V["st"]` latches and gating active charging on OEM `0x0C030A01` (`VCMS_PDStatus` / `VCMS_EvseRdyStat`), replaced the estimated BMS curve with real BMS target demand (`0x0C832003`) plus live EVSE current/power limits (`0x0CC33A01` / `0x0CC33A03`, tracking dynamic Alpitronic step-downs), moved target SoC to the top-right (`"XX min to YY%"`), and widened the Pack/Aux power row to prevent text truncation (#62).

## v2.9.0-beta2 (2026-12-29)

- Fast Boot & Auto-Confirm: raised Fast Boot's Home-paint cap from 35 s to 60 s, deferred `AppNavi` background launch until Home finishes its 3rd paint (instead of launching 3 s after an early `preloadcomplete` and delaying Home by ~10 s), published `home3` in `/tmp/om_bootstat`, and updated `fastconfirm` (`v12`, `QMLPATCH_VER=9`) to wait for `home3` (bounded 18 s fail-safe) before pressing Confirm so `ApplicationManager` never hits its 10 s rollback timeout (#129).
- Switch Phone & CarPlay bridge HTTP client: added built-in loopback HTTP GET (`ioniqappd --http-get`) and wired it into `ioniq-starkey.sh` (`switch-next` / `/switch?addr=`) and `ioniqapp-ctl.sh` (`/connect` / `/switch?addr=`), plus a stock `/bin/busybox udhcpc` DHCP fallback, fixing false "Wireless bridge is not running." popups on ERIS and clean-USB units without `sinon-busybox` (#121).
- Split-screen EV dashboard: decodes 2D M-CAN outside temperature (`0x1DF`), 12V auxiliary battery SoC (`0x19F` / `0x169`), and 2D LDC power plus climate-off extra range (`0x56A`) on 2023 Hyundai Kona Electric (`OS_E_PE`) and Hyundai Inster (#132).
- CarPlay that breaks off a second time in one drive is opened again as well, also when the pill of the first break had closed by itself (#134).
- The CarPlay Home button is no longer lost when CarPlay opens late, for example behind the reversing camera (#134).
- `install.sh --collect` removes an unused `uninstall` / `uninstall-all` from the stick so log collection never triggers an uninstall (#134).
- **Reverse steering-wheel track rocker** (`swrc_swap`) and **Directions source** (`tbt_onboard`): switches set via `addioCable` USB markers stay synchronized with the UI (#134).
- An interrupted update no longer leaves a half-copied page, and "Installed" is only shown when IONIQ Tools will also start with the car (#134).
- No request to restart the screen while CarPlay startup is stopped, no "Waiting for the picture" after stopping the bridge, and no false "saved" banner when a language, brand, vehicle type, or forgotten network failed to persist (#134).
- **Tools & Logs → Logs & Export** has **Delete all**: removes every stored log and CAN recording of IONIQ Tools and addioCable, so the next report only has new ones. Drives, settings and the car's own logs stay.
- **Wi-Fi scan** finds networks again after the CarPlay hotspot has run: `addioCable` sets `scansuppress 1` on the built-in Broadcom radio, which kept it after the hotspot stopped.

## v2.9.0-beta1 (2026-12-29)

- Redesigned the Control interface (`ui/IoniqControlApp.qml`, `ui/Theme.js`) around the native Gen5W_L USM 3-column layout with a seamless obsidian Night palette (`#0A0B0D` canvas, `#0D0E12` title bar), single-line bottom-glow navigation rail, flush `1 px` hairline rows, `40x40` rounded-square left checkboxes, a new `GENESIS` brushed-copper palette, and safer `Reboot` placement (moved manual `Reboot` to `Settings`, showing `Reboot (required)` in the header only when a restart is pending).
- Added live 3D studio preview stages with reactive `Canvas` overlays in Column 3 for **CarPlay & SSH** (calibrated dual-12.3" display projection and cluster turn-by-turn), **Climate** (5-seat thermal and dash airflow light-maps), and **Vehicle & Controls** (frameless windshield AR-HUD and illuminated physical switchgear callouts).
- Persisted the vehicle's active GUI theme (`-gui` `1=new2.0`, `2=genesis`, `3=eco3.0`) to `/rw_data/ioniqapp/vehicle_gui` so subsequent cold boots patch and bind-mount only the active theme (~3.3 s faster startup) (#127).
- Reloaded `HomeTiles` automatically on late D-Bus `regionChanged` and `vehicleVariantChanged` signals and included `/rw_data/eco-home-tiles/` layout diagnostics in `Collect-Logs`.

## v2.8.66 (2026-12-29)

- Fixed HUD Auto-Brightness in Day / Night mode resetting HUD vertical position and rotation to the lowest level on startup on 3DHigh (EV6, IONIQ 6) and 2D/3DLow (IONIQ 5, Kona) vehicles by preserving the `AppSetup` no-change sentinels in the `+120 ms` CAN release frame (`0x04AA`: `00 c0 00 00 3e ff 03 00`, `0x0067`: `00 03 00 00 7c ff c0 00`) instead of transmitting all zeros (#119).
- Delegated Day / Night HUD brightness updates to the native `AppSetup` TopBar bridge when live instead of sending redundant raw CAN frames on startup, keeping the corrected CAN path as the pre-reboot fallback (#119).
- Added a **Switch Phone** (`carplay_next`) physical button action across all 6 remappable buttons (Console Star, Steering-Wheel Star, MAP, NAV, MEDIA, MODE) that cycles wireless CarPlay / Android Auto to the next paired phone via `iap2bt` (`127.0.0.1:7099/switch-next`, with automatic `vbtd` D-Bus + `/switch?addr=` fallback on older `addioCable` builds) and shows a localized native toast notification across all 9 languages (#121).
- Expanded `tests/sli-faw.sh` and `tests/starkey.sh` to cover HUD sentinel release frames, live-bridge delegation, and `carplay_next` (`OK`, `ONLY_ONE`, `NO_PHONE`, 404/legacy fallback, and bridge-offline handling).

## v2.8.65 (2026-12-28)

- Fixed a battery preconditioning regression on Hyundai E-GMP models (IONIQ 5, IONIQ 6) introduced in `v2.8.56` where `is_inster()` in `ioniq-vehicle.sh` matched the shared Gen5W_L Bluetooth hardware code `SWN05LGH` in `VBTConfig.json` and transmitted Inster `0x558 + 0x227` frames instead of E-GMP `0x4ED + 0x0C7` frames (#118).

## v2.8.64 (2026-12-28)

- Added **Lane Safety on Ignition** (`Stock`, `Warning Only`, `Off`) in `Vehicle & Controls` via the native `AppSetup` TopBar `modelUsm` bridge (`sli_bridge_v4`), automatically supporting both multi-option (`usmDALaneSafety`) and GSR2 2-state (`usmDADSLaneSafety`) layouts while respecting the GSR2 vehicle-motion guard (`usmADASInhbtOffDispSta`), shared `m_settingTimer` arbitration, manual mid-drive steering-wheel overrides, and automatic restart prompts (`lka.boot`) across all 9 languages (#116).
- Hardened automatic CarPlay foreground opening to respect the `x` dismiss button and active backup/front camera screens (`12` and `25`), refresh `cpaac.requi` on slow CarPlay launches, fix quick double-press toggling when keys are intercepted by the UART shim, and add a tmpfs-only helper watchdog (`keep_running`) for `ioniqappd`, `ioniq-starkey.sh`, and `ioniq-autoproj.sh` with BusyBox `1.23.2` empty-PID protection (#117).

## v2.8.63 (2026-12-28)

- Flagged `reboot_pending` (`hud.boot`) when enabling **HUD Auto-Brightness** on HUD-equipped vehicles before the `AppSetup` TopBar bridge is live, without prompting on HUD-less cars or when adjusting only the brightness offset or day/night levels (#113, #104).
- Opened the restart confirmation dialog automatically whenever changing **HUD Auto-Brightness**, **Speed Limit Info (ISLA/SLI)**, or **Car Hotspot Wi-Fi** requires a screen reboot, offering **Undo change** (restoring the active boot value), **Later**, and **Reboot now** in all 9 languages (#113).
- Added a read-only **Battery conditioning** kW metric tile (#16) to the split-screen EV panel and used live net battery charging power (`pnet` from `evchg.cache` when fresh) in the charging view and 5-second power bars (#114).

## v2.8.62 (2026-12-28)

- Added passive **Drive data (beta)** page in `Vehicle & Controls` (off by default) showing a live G meter, 0-100 and 80-120 km/h timers, peak acceleration/braking/cornering, hard braking and acceleration counters, and estimated fuel flow/trip cost on petrol cars via read-only `can1` SocketCAN frames and tmpfs `/run/ioniqapp/drive-data` (#112, addioCable#172).
- Fixed ISLA / Speed Limit Info cold-boot reliability in `ioniq-sli.sh` by replacing immediate `DONE_SKIPPED` self-disarm during staggered `AppSetup` option population with an 8-second `ioniqSliReadyTimer` (plus safe recovery when options arrive late), removing the invalid `isOptionReady(5)` / `usmDASpeedLimitWarningSound` write that collided with `m_settingTimer`, and refreshing existing TopBar mounts via `sli_bridge_v3`.
- Flagged `reboot_pending` (`sli.boot`) when SLI `OEM` or `CAN` mode is enabled while `AppSetup` is already running without the TopBar overlay so the header shows when a one-time reboot is needed.

## v2.8.61 (2026-12-28)

- Added **HUD Auto-Brightness** (`Off`, `Follow Cluster` with `-5..+5` offset, and `Day / Night` presets `1..20`) in `Vehicle & Controls` via the native `AppSetup` TopBar bridge and `0x0067` / `0x04AA` CAN fallback (safely skipped on HUD-less vehicles such as Inster), and hardened `ioniq-sli.sh` watcher start/stop PID-file handling on Linux (#104).
- Added selectable **Manual Battery Preconditioning Max Duration** (`30` / `45` / `60 min`) in `Vehicle & Controls` with an automatic 30-minute VCU re-arm pulse for 45/60-minute runs while preserving the 30-minute contract for automatic Maps preconditioning (#109).
- Added **Car Hotspot Wi-Fi** channel selector (`Automatic`, `5 GHz narrow`, `2.4 GHz`) in `CarPlay & SSH` and included redacted phone Wi-Fi RSSI and radio diagnostics in exported bug reports (#105, addioCable#34).
- Added **Pause music while muted** toggle in `CarPlay & SSH` so muting the car pauses wireless CarPlay media and unmuting resumes playback (#108, #58).
- Added experimental **CarPlay & CarPlay Ultra Display Scale** controls in `CarPlay & SSH` allowing separate UI scaling for Classic CarPlay and CarPlay Ultra (#110, addioCable#171).
- Preserved the driver's selected split-screen card by `pluginName` when projection or media cards appear and disappear, including real-car swipe ordering where `onCurrentIndexChanged` updates `AWModel.awListCurrentIndex` mid-swipe (#106, #26).

## v2.8.60 (2026-12-28)

- Fixed Forward Attention Warning (FAW) Auto-Disable and manual Test button in `ioniq-sli.sh` by always transmitting the idempotent `SetCANMicomRecv` OFF pulse (`0x00DB` on Inster / IONIQ 5 / Kona, `0x04C2` on IONIQ 6 / EV6) even when the `AppSetup` TopBar overlay is active, and running follow-up `boot_confirm` (+21 s) and `ign_confirm` (+16 s) pulses for slower-waking ADAS camera ECUs while preserving manual mid-drive re-enable (#96).
- Fixed `ioniqFawBridge` in `Q_Appsetting_TopBar_New.qml` not to self-disarm at `init` when `usmGazeOnTheRoadWarning` starts at its default `false` or DAW items start hidden before CAN `0x02E7` arrives, corrected the `E_DA_DAW_GAZE_ON_THE_ROAD_WARING` fallback index to `2`, and checked `faw_seq` manual triggers on `usmGazeOnTheRoadWarningChanged` as well.
- Expanded `tests/sli-faw.sh` and `tests/qml-load.sh` to verify `topbar_live=1` direct CAN transmission and realistic cold-boot `usmGazeOnTheRoadWarning=false` initialization.

## v2.8.59 (2026-12-28)

- Added a live **Day / Night Mode** 5-pill selector (`Hyundai UI` / `Light Sensor` / `Dark if Either` / `Dark` / `Light`) in `IONIQ Control` (`CarPlay & SSH` tab) backed by `POST /api/carplay/theme`, `/rw_data/om/iap2/theme.conf`, and `/run/iap2bt/cpaac.theme` with checked `keep`/`gone` error reporting and zero reboot (#166).
- Added Option Guide help text (noting Apple CarPlay's **Settings -> Appearance -> Automatic** requirement), `docs/SETTINGS-GUIDE.md` documentation, and complete 9-language backend and UI translations.
- Added `tests/carplay-theme.sh` covering all five Day / Night modes, `/api/status` reporting, invalid-mode rejection, and read-only storage `save_failed` handling.

## v2.8.58 (2026-12-28)

- Updated `ioniqapp-ctl.sh` with atomic `keep()` writes and verified `gone()` removals so CarPlay radio, Ultra, EV, wireless mode, and 30+ other toggles report `save_failed` instead of `ok:true` when persistent storage cannot be modified, while keeping live safety stops (`vs-cmd`, `hudshim.off`, SSH) immediate and preserving `extra.conf` and previous Ultra styles on write errors (#101).
- Unified Auto-Heat temperature threshold and Remote Climate duration saving in `IoniqControlApp.qml` (`flushEdited()` / `sendEdited()`) so presets, zones, Test, ventilation mode, and Home exit wait for a confirmed save, mark unsaved edits with a warning border instead of discarding them, guard edits until live car values load, and avoid late-XHR `ReferenceError` on page close (#102).
- Expanded `tests/save-errors.sh`, `tests/radio-mode.sh`, `tests/start-fuse.sh`, and `tests/qml-load.sh` (34 Qt 5 runtime checks covering failed saves, retries, timeouts, and close behavior).

## v2.8.57 (2026-12-28)

- Fixed blank button labels on native Hyundai/Kia system notification popups in `ioniq-popup.sh` by passing `btnA=1` (`STR_HOME_OK`, localized `"OK"` across all head-unit languages) in the `NotifySystemPopupRequest` payload while keeping `keyID=2001` high-priority tap-outside dismissal and `closePopupbyclick` active (#59).
- Added `tests/popup.sh` to verify the exact 40-byte `NotificationManager` binary header (`popupType=0`, `keyID=2001`, `btnA=1`) and UTF-8 title/body encoding under POSIX `sh` and BusyBox `1.23.2`.
- Documented the community `ngrin-sim` procedural engine sound add-on (`addons/enginesound`, port `8789`) in `docs/ADDONS.md` (#82).

## v2.8.56 (2026-12-28)

- Added native Hyundai Inster (`car_type=85` / `SWN05LGH` / `AX_E`) battery preconditioning in `ioniq-precond.sh` using the verified `0x0558` + `0x0227` navigation-to-charger sequence, strictly gated to Inster so E-GMP cars remain on `0x04ED` + `0x00C7` (#17).
- Added a live DC / HPC fast-charging diagnostic hero view to `IoniqSplitPanel.qml` backed by passive `can1` decoding (`ioniq-autoheat evchg` and `ioniq-evpanel.sh`), showing live charging kW, charger max kW/V, estimated BMS ceiling, bottleneck reason (charger limited, 400V booster limited, cold battery, or SoC taper), net pack vs aux draw, SoC target, and remaining minutes (#62).
- Fixed Home screen `Phone Projection` -> `Apple CarPlay` / `Android Auto` icon and label updates when `HomeTiles` is active by subscribing to `AllMenuPage{1,2,3}Display.onDataChanged` and syncing stock tile icon/label properties in `HomeTiles.qml` (#59).
- Extended `/run/iap2bt/nav-eta` staleness timeout in `ioniq-evpanel.sh` from 25 s to 300 s with local ETA countdown so ABRP's ~52 s update intervals stay visible on the split screen, and simplified Auto Preconditioning Min SoC UI presets to `17%` / `20%` (#59).
- Hardened `ioniq-fastboot.sh` to restore `AppHomeScreen` priority back to `0` immediately when `AppProjection` or `AppSetup` spawns or at `20 s` uptime, preventing `AppLauncher` 10 s watchdog restarts and boot-time CarPlay drops (#59).
- Merged honest SLI/FAW/OTA/USB status messages, late-boarding passenger auto-heat fixes, and `ioniqtermd` soft-keyboard row preservation (#100), and updated `collect_logs.sh` to bundle recent `< 3 days` full CAN captures (`latest-can-capture.txt` and `-can1.txt`, up to 12 MB each) inside `ioniqApp-logs.tar.gz`.

## v2.8.55 (2026-12-28)

- Parked physical key `precond` mode files to `*.ev` on non-EV vehicles (`ioniq-starkey.sh`, `cmd_set_vehicle`) so remapped keys are not silently eaten by `libhudshim.so`, and restored them automatically when switched back to EV (#99).
- Anchored the `settings.conf` language regex in `IoniqFuelPanel.qml` and `IoniqSplitPanel.qml` to `(^|\n)LANG=` so `DETECTED_LANG=` no longer overrides the selected UI language before the first telemetry line (#99).
- Updated `cmd_carplay_live_on()` and `IoniqControlApp.qml` to report a localized `"still starting"` status across all 9 languages when `bootrun` is still bringing up the hotspot after 22 s instead of claiming CarPlay is already active (#99).
- Added `CONTRIBUTING.md`, added a concise Safety & Architecture summary to `README.md`, and archived pre-`v2.8.45` release history into `docs/CHANGELOG-ARCHIVE.md`.

## v2.8.54 (2026-12-28)

- Added auto-disable for Forward Attention Warning (FAW) on ignition with a live Test button under Vehicle & Controls, sharing the `Q_Appsetting_TopBar_New.qml` bind mount with SLI and falling back to vehicle-matched `0x00DB` / `0x04C2` CAN pulses before first reboot (#96).
- Fixed `/api/starkey/poll` (`ioniqappd.c`) and `ioniqCheckStarKey()` (`ioniq-qmlpatch.c`, `patch_qml.py`, `QMLPATCH_VER=8`) so selecting Kia Blue (`kia_blue`) keeps the `"Kia Control"` Home tile label instead of reverting to `"IONIQ Control"` (#95).
- Added CarPlay native FM/DAB radio mode controls (`Off`, `View`, `Full`) and the `ioniq-radiolog.sh` diagnostic recorder (`#97`), with BusyBox `1.23.2` `grep -a` removal in `radio_ready_into()`.
- Updated `ioniq-starkey.sh` to restart `dbus-monitor` with backoff if it exits while keeping `/run/iap2bt/hwkey.fifo` active (#98).

## v2.8.53 (2026-12-28)

- Added a Next Stop & Preconditioning upper view (`hd=2`) to `IoniqSplitPanel.qml` reading live CarPlay/Android Auto route ETA and distance from `/run/iap2bt/nav-eta` (#59).
- Added a just-in-time battery preconditioning advisor (`Start in X min`, `Start now`, `No preconditioning needed`, or BMS cutoff status) using live pack temperature, SoC, configured minimum SoC floor, and E-GMP charging curves.
- Added a one-tap Start/Stop Preconditioning button inside Split-Screen backed by `/tmp/ioniq_panel/pc_toggle.png` file-dropbox IPC (zero HTTP calls inside `AppNavi`), plus `Power / Consumption / Next Stop` selector pills in IONIQ Control (`POST /api/evpanel/hero`).

## v2.8.52 (2026-12-28)

- Added a Kia Blue (`kia_blue`) theme option under Settings -> Vehicle Brand & Theme alongside Auto, Hyundai, and Kia Neon, keeping Kia Control and Kia Connect branding while using the Kia Eco cobalt-blue palette across all views (#95).
- Auto-detected `kia_blue` in Auto mode on Kia units running `qml_eco3.0` (such as Kia EV6 `CV_E`), keeping `kia` (Neon) on `qml_new2.0` units.
- Bumped `QMLPATCH_VER` to 7 across C and Python QML patchers so upgraded units refresh Home tile branding automatically.

## v2.8.51 (2026-12-28)

- Added native drag-and-drop Home screen rearrangement (`HomeTiles`) for Control, Terminal, and installed add-ons with automatic 3rd-page expansion and layout persistence in `/rw_data/eco-home-tiles/layout-*.json` (#94).
- Added redesigned Hyundai, Kia Day/Night, and Genesis Home tile icons plus Genesis Control branding (`-gui:2`).
- Hardened upgrade and uninstall teardown to run `HomeTiles.sh stop` unconditionally with lazy `umount -l` across all 6 bind-mounted Home QML files and bumped `QMLPATCH_VER` to 6.

## v2.8.50 (2026-12-28)

- Detected no-built-in-Wi-Fi units waiting for a USB Wi-Fi adapter (`waiting_adapter` in `/api/status`) so Kia EV6 and similar trims no longer show a false Reboot Required warning while wired projection is active.
- Displayed a localized `"Waiting for 5 GHz USB Wi-Fi adapter"` status note across all 9 languages when `waiting_adapter` is true.
- Added regression coverage in `tests/no-wifi-adapter.sh`.

## v2.8.49 (2026-12-28)

- Added configurable Auto-Preconditioning minimum SoC presets (`15%`, `17%`, `20%`, `25%`, `30%`) via `POST /api/precond/min-soc`, mirrored to `/rw_data/om/aa-precond-min-soc` at runtime and boot.
- Added pre-write `can_save()` checks across settings endpoints so full or read-only `/rw_data` storage surfaces a localized error instead of reporting success (#90).
- Exposed `addioCable`'s start-at-boot fuse state (`start_stopped`) in CarPlay & SSH with one-tap retry reset (#91), and extended log redaction to mask `+CLCC`, `+CCWA`, `+CNUM`, and `+COLP` phone numbers (#92).

## v2.8.48 (2026-12-28)

- Fixed a `SIGSEGV` crash in built-in Navigation (`AppNavi`) caused by Status Bar `XMLHttpRequest` calls mixing `AppNavi`'s OpenSSL 1.1.x symbols with `libQt5Network`'s `libssl.so.1.0.2`, gating Status Bar buttons and timers on `iqBarSafeHost` (`QMLPATCH_VER=5`).
- Prevented stale background status polls from overwriting recent toggle or threshold edits in `IoniqControlApp.qml` and flushed pending edits on close (#88).
- Ignored stale Star-button presses older than 10 s after closing IONIQ Control and re-synced vehicle language cleanly when `AppHomeModel` updates mid-request (#89).

## v2.8.47 (2026-12-28)

- Fixed physical buttons mapped to IONIQ Control when pressed outside the Home screen by bringing Home forward first while safely ignoring presses during active reverse/surround cameras (#86).
- Updated home Wi-Fi connection retries to stop in-flight `addioCable` hotspot restores (`ap-restore` / `bootrun`) before associating and restore the hotspot cleanly afterward if the retry fails (#87).

## v2.8.46 (2026-12-28)

- Preserved CarPlay/Android Auto button and tile presses made during cold-boot disclaimer screens, bridge startup, or active reverse/surround cameras (`open_when_ready`), opening projection once the transient screen clears without covering cameras or overriding manual app switches (#85).
- Fixed Linux CI `PATH` mock precedence in `tests/home-wait.sh`.

## v2.8.45 (2026-12-28)

- Added `panel` and `wheel` Star-button dispatch over `/run/iap2bt/hwkey.fifo` when `libhudshim.so` suppresses UART frames, preventing races with the car's stock Star action (#81).
- Suppressed duplicate Home screen transitions in `back_home()` when Hyundai's stock Star action already switched to the Home grid, avoiding a bounce back to the Page 0 widget screen.

Older releases (`v2.8.44` and earlier) are archived in [docs/CHANGELOG-ARCHIVE.md](docs/CHANGELOG-ARCHIVE.md).
