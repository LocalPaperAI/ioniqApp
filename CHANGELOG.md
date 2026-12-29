# Changelog

Notable changes to IONIQ Tools (`ioniqApp`), newest first.

## Unreleased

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
