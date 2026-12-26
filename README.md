<div align="center">

# IONIQ Tools (`ioniqApp`)

**Native OOTB Control Suite & Terminal for Hyundai, Kia & Genesis Gen5W_L (`1920×720`)**

*Seamless Home Grid apps for Wireless CarPlay & Android Auto, Live Split-Screen EV Power & Efficiency telemetry, Ignition Auto-Heated/Cooled Seats, Bluelink Smart Summer Vent-Only & 24h Climate, EU Speed Limit Info (SLI), Auto-Confirm & Fast Boot, SSH/Wi-Fi, and a real PTY terminal — works across Hyundai (`eco3.0` & `new2.0`), Kia (`new2.0`), and Genesis (`qml_genesis`) with zero firmware binary modifications.*

[![Target](https://img.shields.io/badge/Target-Hyundai%20%7C%20Kia%20%7C%20Genesis%20Gen5W__L%20(260128%20%7C%20260820)-00A4E4?style=flat-square)](docs/ARCHITECTURE.md)
[![UI](https://img.shields.io/badge/UI-Qt%205.4%20QML%20(eco3.0%20%7C%20new2.0%20%7C%20genesis)-14D4B6?style=flat-square)](#screenshots)
[![Backend](https://img.shields.io/badge/Daemons-Static%20C%20(x86__64%20musl)-334155?style=flat-square)](#architecture)
[![Security](https://img.shields.io/badge/Smack-UNECE%3D1%20Enforcing-22C55E?style=flat-square)](#safety--reversibility)
[![Releases](https://img.shields.io/badge/USB%20Packages-Ready--to--Unzip%20(No%20Reboot)-F59E0B?style=flat-square)](https://github.com/LocalPaperAI/ioniqApp/releases/latest)
[![Ko-fi](https://img.shields.io/badge/Ko--fi-Support%20Development-FF5E5B?style=flat-square&logo=ko-fi&logoColor=white)](https://ko-fi.com/iannedev)

[Highlights](#highlights) · [Screenshots](#screenshots) · [3-Step USB Install](#installation) · [How to Report a Bug](#troubleshooting--reporting-an-issue) · [Architecture](#architecture) · [Build From Source](#building-from-source) · [Support](#support-the-project)

<br>

<img src="docs/screenshots/control-dark.jpg" alt="IONIQ Control — Night Theme on Hyundai Gen5W" width="100%">

</div>

---

## Highlights

Two native Home Grid applications styled with genuine Hyundai `eco3.0` tokens, official `HKMC_FONT_R` / `HKMC_FONT_B` typography, automatic **Day / Night** theme switching (`AppHomeModel.dayLightSuffix`), and OEM haptic beep feedback:

### 1. IONIQ Control (`v2.8`)
- **Live EV Power & Efficiency Split-Screen Dashboard** — Non-destructive `tmpfs` QML upgrade for the right-hand Split Screen card (**Energy**, **Compass**, **Clock**, or **EV**) across all host apps (`Home`, `Navigation`, `CarPlay / Android Auto`, `Media`, `Radio`) with a 1-tap toggle in **Vehicle & Controls** (`POST /api/evpanel/{enable,disable,slot}`). Top half displays live battery power (`kW` drawn / regenerated / charging) with a 5-minute 5 s bar graph, or efficiency (`kWh/100 km`, `km/kWh`, `Wh/km`, `mi/kWh`) with a 30-km per-km bar graph and average line (tap graph, unit, or period pill to cycle). Bottom half shows **6 customizable telemetry tiles** cycling through **15 live EV metrics** (Charge %, Range, Efficiency, Battery min/max temp, Outside temp, Climate kW, Energy left kWh, Climate-off range gain, Trip km, Trip kWh, Regen kWh, Electronics kW, Time left / Fast charge to target %, Range at target %, and 12V battery V/%), localized in **English**, **Italiano**, **Français**, **Deutsch**, **Svenska**, **Türkçe**, **Polski**, and **Español** using local file dropbox IPC (`/tmp/ioniq_panel`, zero HTTP/`libssl` conflict inside `AppNavi`, 0% CPU when hidden).
- **Electric, Petrol & Hybrid Cars** — Reads the car's powertrain from Hyundai's own launch arguments (`-et:8` = electric, the same signal `addioCable` uses) and leaves out battery pre-conditioning, EV routing and the EV dashboard on cars that are not electric. **Settings → Vehicle Type** (`Auto` | `Electric` | `Petrol / Hybrid`) overrides it; a car that cannot be identified keeps every feature.
- **Add-ons** — A separate app can have its own Home tile without being part of this project ([docs/ADDONS.md](docs/ADDONS.md)).
- **10.25" and 12.3" Screens** — Both screens are 1920x720, so the menus read the pixel size from the same launch arguments (`-pitch`) and use larger small print on 10.25" screens.
- **Hyundai, Kia & Genesis Multi-Theme Support** — Automatically patches and stages all present Gen5W_L QML theme trees (`qml_eco3.0` for IONIQ 5/6/Inster, `qml_new2.0` / `new_qml` for Kia Niro/Sportage/EV6/Ceed/Sorento & Hyundai `new2.0`, and `qml_genesis` for Genesis), including Kia's always-dark status bar palette and automatic Home page expansion when the last page is full.
- **Wireless CarPlay, Android Auto, Climate Style (`Classic` / `Apps` / `Ultra`), Auto-Open, Dock, Corners & 1-Tap EV Routing (Live)** — Pause/resume `addioCable` (`ap_keeper`, 5 GHz AP, `iap2bt`) on the fly without rebooting while keeping the `libcpaac.so` shim loaded, switch wireless modes (`Both`, `CarPlay`, `Android Auto`), enable **Auto-open CarPlay / Android Auto** once wireless projection connects, configure **CarPlay Climate & Car Page** (`Off` | `View` | `Temp` | `Full`) and **CarPlay Climate Style** (`Classic` bottom bar | `Apps` | `Ultra` full theme with guided setup checklist), **CarPlay Dock Position** (`Auto` | `Bottom` | `Side`), and **CarPlay Display Corners** (`Rounded` | `Square`), and pick your exact **EV Routing Battery** (`Auto` | `42` | `49` | `53` | `58` | `64` | `72.6` | `77.4` | `84 kWh` | `Off`) and **EV Charging Plugs** (`Auto (CCS2)` | `CCS1` | `NACS` | `CHAdeMO`) for Apple Maps & Google Maps with live `iap2bt` hot-reload.
- **EU Speed Limit Information (`SLI`) on Ignition** — Event-driven switcher (**`Off` | `OEM` | `Mute 2s` | `CAN`** + live **`Test`** button) that listens for `ApplicationManager` `ign_status` (`0 → 1`) signals and fires **once per ignition cycle** (both cold starts and warm standby restarts) to mute UNECE acoustic Speed Limit Warning (`SLW`) into visual Speed Limit Information (`SLI`) — supporting OEM `vrSetISLA`, the 2023+ steering-wheel 2 s Mute shortcut (`Mute 2s`), and vehicle-aware direct CAN frames (`0x00C2` / `0x0013` / `0x04AE`), with zero 15-second CAN polling loops and zero `/` writes.
- **Zero-Flash Auto-Confirm Disclaimer (`v11`) & Optional Fast Boot ("Navigation later")** — Hides both the cold-boot preloaded Confirm frame (`isComingAppID === 0`) and active disclaimer (`10`) behind a zero-CPU 5%-stepped startup progress bar (`Home · Media · Radio · Bluetooth · Settings · Navigation`), while preserving PIN profiles, Valet Mode, active calls, and **Change User**. Optional **Fast Boot** defers OEM `AppNavi` startup via safe RAM bind-mounts and prioritizes `AppHomeScreen` so the Home screen becomes interactive ~10–18 s sooner on cold start, then launches Navigation quietly in the background 2 s later.
- **Block OTA Updates (Keep Bluelink & SOS)** — Sets `AppDMClient` offline over session D-Bus (`setOFFlineMode(1)`) with a persistent 10 s watcher so Hyundai cannot push an OTA that wipes root/mods — Bluelink, modem, eCall/SOS, and USB updates stay untouched.
- **Manual Battery Pre-conditioning** — Trigger or cancel E-GMP battery heating on demand via native nav-to-charger CAN frames (`0x4ED` / `0x0C7` to `/dev/ttyS1`, 30 min auto-stop) without entering a charger in stock Navigation.
- **Top Status Bar Quick-Action Buttons** — Native Day/Night `ColorOverlay` **CarPlay** & **Battery Pre-conditioning** shortcuts bound into `Statusbar/qml_eco3.0/main.qml` via `tmpfs`, visible across all apps with native Hyundai system toast notifications (`NotificationManager`).
- **Console & Steering-Wheel Star (`★`) Button Mapper** — Independently map both the center-console `★` key (`NotifyKeyFrontPannelEvent` `0x17`) and the steering-wheel `★` key (`NotifyKeySWRCEvent` `0x02`) to launch **IONIQ Control**, jump to **Apple CarPlay / Android Auto**, toggle **Battery Pre-conditioning**, send **Speed Limit Info (`SLI / ISLA`)**, or run a custom **`star.sh`** script from `/rw_data/ioniqapp` or USB.
- **Auto-Heated & Auto-Ventilated Seats + Steering Wheel on Ignition (`Climate → Ignition & °C`)** — Event-driven year-round cabin comfort controller (**`Off` | `Driver + Wheel` | `All Doors`** presets, individual **Driver / Wheel / Passenger / Rear L / Rear R** modes with **`Door`** boarding detection, **Auto-Ventilated Front Seats** in warm weather, **Driver-Only HVAC**, customizable **`°C`** thresholds for **Low / Med / High / Wheel / Seat Cool**, and live **`Test`** button) that reads live outside temperature (`0x31C` / `0x226`), seat heater/cooler states, and steering-wheel heat (`0x418`) once per ignition cycle without overriding Bluelink or manual controls.
- **Bluelink Remote Climate — `Smart` Summer Vent-Only, Auto Front Seats & Up to 24 h Runtime (`Climate → Bluelink Climate`)** — Flush trapped hot cabin air using fresh outside air (**`Smart`** or **`Always`** Vent-Only with A/C & PTC heater off, while keeping Max Cooling A/C intact), control **Air Intake / Recirculation** (`Stock` | `Fresh Air` | `Recirculate`), automatically warm or ventilate front seats using **`Auto °C`** temperature thresholds (or fixed `Low` / `Med` / `High`), and configure **Min / Max Climatization Time** from **15 min up to 24 h** (auto-stopping safely on door open, `READY` mode, or HV battery `< 20%`).
- **SSH Access (Dropbear `:2222`) & Wi-Fi Manager** — One-tap Dropbear SSH, live `wlan0` telemetry, network scan, saved networks, static `udhcpc`, and full-width OOTB **Touch Keyboard**.
- **Tools & Diagnostics** — In-app **Log Viewer + 1-Tap USB Export**, **CAN Bus Logger** (DLT `TX`/`RX`/`SIG`/`MCU` capture with 40 MB cap & quick/custom event markers), **Run Script from USB** as root (auto-stages off `noexec` FAT sticks with native completion pop-up), and **Custom Boot Logo & Splash Animation** (switch between built-in Hyundai/N/Genesis/Kia firmware `.mp4` presets or import a custom USB `.mp4` `< 50 MB`, staged on `tmpfs` and bind-mounted read-only onto `/app/bin/hyundaiENew.mp4` before `ApplicationLauncher` with zero `/` writes).
- **Multilingual Settings (`English` / `Italiano` / `Français` / `Deutsch` / `Svenska` / `Türkçe` / `Polski` / `Español`, English default)** — Instant UI, Split-Screen EV Dashboard, keyboard, and system pop-up translation persisted in `/rw_data/ioniqapp/settings.conf` (and automatically shared with `addioCable` CarPlay Car Page & notices).

### 2. Terminal
- **Real Linux PTY + VT100/ANSI TrueColor** — Interactive `bash` shell running via `forkpty()`, rendering 16/256/24-bit colors and alt-screen TUIs with `Liberation Mono`.
- **Car-Friendly Touch Input** — Live-keystroke slide-up keyboard with Shift/Sym Lock, sticky `Ctrl`, and one-tap quick keys (`Ctrl+C`, `Tab`, `Esc`, arrows, `ls -la`, `df -h`, `ps`, `ip a`).

---

## Screenshots

<table>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/home-grid.jpg" alt="Home Grid & Status Bar Shortcuts" width="100%">
      <p align="center"><sub><b>Home Grid & Status Bar</b> — Native Home tiles + persistent top-bar CarPlay & Battery Pre-conditioning icons</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/04_split_ev_power.jpg" alt="Split-Screen EV Dashboard — Live Power" width="100%">
      <p align="center"><sub><b>Split-Screen EV Dashboard (Power)</b> — Live kW draw & green regen 5-min bar graph + 6 customizable EV tiles</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/05_split_ev_efficiency.jpg" alt="Split-Screen EV Dashboard — Consumption" width="100%">
      <p align="center"><sub><b>Split-Screen EV Dashboard (Efficiency)</b> — 30-km per-km consumption graph, average line & Night theme</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/02_carplay_ssh.jpg" alt="CarPlay Climate Style & EV Routing" width="100%">
      <p align="center"><sub><b>CarPlay Climate Style & EV Routing</b> — 1-tap EV battery/plug presets & Classic / Apps / Ultra CarPlay styles</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/03_carplay_boot_ota.jpg" alt="Auto-Confirm, Auto-Open CarPlay, Fast Boot & OTA Guard" width="100%">
      <p align="center"><sub><b>Boot, Auto-Open & OTA Guard</b> — Dock, Square Corners, Auto-Confirm, Auto-Open CarPlay, Fast Boot & OTA Blocker</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/06_climate_ignition.jpg" alt="Climate — Ignition Auto-Heat & Seat Cool" width="100%">
      <p align="center"><sub><b>Climate (Ignition & °C)</b> — Per-seat & wheel auto-heat, door boarding detection, seat cooling & °C thresholds</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/07_climate_bluelink.jpg" alt="Climate — Bluelink Smart Vent-Only & 24h Runtime" width="100%">
      <p align="center"><sub><b>Climate (Bluelink)</b> — Smart Summer Vent-Only, Fresh Air intake, Auto °C seat heat/cool & 15m–24h runtime</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/09_vehicle_controls.jpg" alt="Vehicle & Controls" width="100%">
      <p align="center"><sub><b>Vehicle & Controls</b> — Manual Battery Pre-conditioning, Console & Wheel ★ Mapper, EU SLI & Split-Screen slot</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/10_logs_viewer.jpg" alt="Logs & USB Export" width="100%">
      <p align="center"><sub><b>Logs & USB Export</b> — Monospace log viewer & 1-tap privacy-redacted export to FAT/exFAT USB</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/11_can_logger.jpg" alt="CAN Bus Logger" width="100%">
      <p align="center"><sub><b>CAN Bus Logger</b> — Live DLT CAN capture with quick & custom keyboard event markers</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/12_run_usb.jpg" alt="Run Script from USB" width="100%">
      <p align="center"><sub><b>Run from USB</b> — Execute `.sh` scripts off USB as root with live output & native pop-ups</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/13_boot_logo.jpg" alt="Custom Boot Logo" width="100%">
      <p align="center"><sub><b>Custom Boot Logo</b> — Built-in Hyundai / N / Genesis / Kia `.mp4` presets & custom USB `.mp4` (`tmpfs` ro bind)</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/wifi-scan.jpg" alt="Wi-Fi Scan" width="100%">
      <p align="center"><sub><b>Wi-Fi Networks</b> — Live scan, saved networks, and manual SSID join</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/touch-keyboard.jpg" alt="OOTB Touch Keyboard" width="100%">
      <p align="center"><sub><b>OOTB Touch Keyboard</b> — Full-width car-sized keys with Show/Hide password</sub></p>
    </td>
  </tr>
  <tr>
    <td width="50%">
      <img src="docs/screenshots/terminal.jpg" alt="Terminal App" width="100%">
      <p align="center"><sub><b>Standalone Terminal</b> — Real PTY shell with quick keys & live touch input</sub></p>
    </td>
    <td width="50%">
      <img src="docs/screenshots/settings.jpg" alt="Settings Tab" width="100%">
      <p align="center"><sub><b>Settings</b> — Instant 6-language switch (EN / IT / FR / DE / SV / TR), Vehicle Type & system info</sub></p>
    </td>
  </tr>
</table>

---

## Architecture

All files live under `/rw_data/ioniqapp`. At boot (`Before=ApplicationLauncher.service`), `ioniqapp.service` stages the anchor-patched QML files onto `tmpfs` (`/run/ioniqapp/qml`, avoiding systemd's `dm-crypt` auto-unmount behavior on `/rw_data`), verifies stock firmware SHA-256 hashes fail-closed, bind-mounts them, and launches two static localhost C daemons:

```mermaid
flowchart LR
    subgraph HMI["Gen5W HMI (Qt 5.4 QML · Smack App::home / App::standbyclock)"]
        HOME["AppHomeScreen<br/>IoniqControlApp.qml<br/>IoniqTerminalApp.qml"]
        STBY["AppStandbyClock<br/>Confirm_Profile.qml<br/>(guarded auto-confirm)"]
    end

    subgraph LOCAL["Localhost Static Daemons (127.0.0.1 only · x86_64 musl)"]
        APPD["ioniqappd :8787<br/>HTTP/1.0 · POST/GET · No CORS"]
        TERMD["ioniqtermd :8788<br/>PTY + VT100/ANSI Grid"]
    end

    subgraph SYS["Head Unit System (/rw_data/ioniqapp)"]
        CTL["ioniqapp-ctl.sh<br/>CarPlay · Dropbear · wlan0 · udhcpc"]
        BASH["/bin/bash PTY"]
        TMPFS["/run/ioniqapp/qml (tmpfs)<br/>SHA-256 verified bind-mounts"]
    end

    HOME -- "XMLHttpRequest" --> APPD
    HOME -- "XMLHttpRequest" --> TERMD
    APPD -- "env vars only (no shell interp)" --> CTL
    TERMD -- "forkpty()" --> BASH
    TMPFS -. "mount --bind (Smack _)" .-> HOME
    TMPFS -. "mount --bind (if skip_confirm)" .-> STBY
```

See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for deep technical details (Smack `UNECE=1` policy, `tmpfs` staging for `dev-mapper-rw_data_enc.device`, Auto-Confirm DLT sequence, BusyBox `awk` workarounds, and `ioniq6-carplay` coexistence).

---

## Safety & Reversibility

- **Read-only `/` & zero proprietary files** — Proprietary binaries (`/app/bin/*`) are never modified, and release packages contain **zero Hyundai/LG files**. Static `ioniq-qmlpatch` patches your car's own stock QML files on-unit into `/rw_data/ioniqapp/qml` with exact anchor checks and stages them via `tmpfs`.
- **Fail-closed firmware & self-heal guard** — If an OTA firmware update changes stock QML incompatibly (or if 2 consecutive boots fail to keep `AppHomeScreen` alive), `ioniqapp-boot.sh` refuses to bind-mount stale QML so the head unit boots cleanly to 100% stock UI.
- **Localhost-only & hardened daemons** — `ioniqappd` (`:8787`) and `ioniqtermd` (`:8788`) bind strictly to `127.0.0.1`, reject cross-origin `Origin:` headers (`403`), enforce `GET`/`POST` methods (`405`), close all inherited FDs across `fork`/`exec`, and pass Wi-Fi credentials strictly via environment variables.
- **Enforcing Smack (`UNECE=1`) clean** — Zero Smack denials; `KillMode=none` on `ioniqapp.service` ensures restarting the service never drops active SSH, Wi-Fi, or CarPlay sessions.
- **One-step rollback** — Remove cleanly via **`IONIQ-Tools-USB-Uninstall.zip`**, `./uninstall.sh`, `uninstall-ioniqapp.txt`, or `./deploy/install_ssh.sh --uninstall` with zero reboot.

---

## Repository Layout

```text
ioniqApp/
├── install.sh                # Guided USB installer / updater / log collector / uninstaller
├── uninstall.sh              # 1-step guided USB uninstaller (live rollback, zero reboot)
├── Makefile                  # Build static musl binaries, icons & zero-proprietary bundle
├── scripts/
│   └── make-release.sh       # Builds release tarball + ready-to-unzip USB .zip packages
├── backend/
│   ├── ioniqappd.c           # Static localhost HTTP/1.0 control daemon (:8787)
│   ├── ioniqtermd.c          # Static localhost PTY + VT100/ANSI terminal daemon (:8788)
│   ├── ioniq-qmlpatch.c      # Static on-car anchor-verified QML patcher + SHA-256 generator
│   ├── collect_logs.sh       # Privacy-redacted diagnostic collector (ioniqApp-bugreport.txt)
│   ├── ioniqapp-ctl.sh       # Root controller (CarPlay, SSH, Wi-Fi, Confirm, Vehicle, Tools)
│   ├── ioniq-*.sh            # Helpers (precond, ota, starkey, rclimate, canlog, bootlogo, popup)
│   └── udhcpc.script         # Minimal BusyBox udhcpc hook (preserves IPv6 link-local)
├── ui/
│   ├── IoniqControlApp.qml   # OOTB eco3.0 Control UI (Day/Night, EN/IT/FR/DE/SV/TR, 7 tabs)
│   ├── IoniqSplitPanel.qml   # Live EV Power & Efficiency Split-Screen Dashboard
│   ├── IoniqTerminalApp.qml  # OOTB eco3.0 Terminal UI (PTY grid, quick keys)
│   ├── TouchKeyboard.qml     # Full-width car touch keyboard
│   └── gen_*.py              # Pure-Python generators for Home & Status Bar icons
├── systemd/
│   ├── ioniqapp.service      # Oneshot boot unit (Before=ApplicationLauncher.service)
│   └── ioniqapp-boot.sh      # On-car QML refresh, tmpfs staging & daemon launcher
├── deploy/
│   ├── payload.sh            # USB installer / live updater / log collector / uninstaller
│   ├── make_usb.sh           # CLI wrapper around ./install.sh
│   ├── install_ssh.sh        # Live SSH deploy & rollback (~3s, no reboot)
│   └── deploy_vm.sh          # Fast deploy to remote Gen5W QEMU/KVM test bench
└── docs/
    ├── INSTALL.md            # End-user USB zip & CLI install/update/uninstall guide
    ├── REPORTING-ISSUES.md   # 10-second privacy-redacted bug report guide
    ├── ADDONS.md             # Separate apps with their own Home tile
    ├── ARCHITECTURE.md       # Technical deep dive & hardware/firmware notes
    └── screenshots/          # Verified 1920×720 Gen5W screenshots
```

---

## Installation

### Option A — Ready-to-Use USB Zip *(Recommended · No Building or Terminal Needed)*
Works on **Windows, macOS, Linux, Chromebook, Android, and iPhone/iPad**, and coexists cleanly with `addioCable` (`ioniq6-carplay`):

1. Download **`IONIQ-Tools-USB-Install.zip`** from [**GitHub Releases (Latest)**](https://github.com/LocalPaperAI/ioniqApp/releases/latest).
   - *(With `addioCable v1.1.9+` and `IONIQ Tools v2.2.0+`, you can unzip both packages onto the same USB stick root in **either order** — click Replace on `payload.sh`, no renaming needed!)*
2. Unzip and copy all files inside (`payload.sh`, `ioniqapp/`, `deploy-ioniqapp`, `SHA256SUMS`) directly onto the **top folder** of your FAT32/exFAT jailbreak USB stick.
3. With your car **ON** (`READY` mode, parked, Home screen loaded), plug in the USB stick and wait **~5–10 seconds** — **"IONIQ Tools - Installed"** pops up and the Home screen reloads **live without rebooting**!
4. Unplug the USB stick, swipe to the last Home page, and open **IONIQ Control** or **Terminal**.

**Uninstall anytime (live, ~5 seconds, no reboot):**
Download **`IONIQ-Tools-USB-Uninstall.zip`** from [**Releases**](https://github.com/LocalPaperAI/ioniqApp/releases/latest) (or create an empty **`uninstall-ioniqapp.txt`** file on your USB stick) and plug it into the car. See [docs/INSTALL.md](docs/INSTALL.md) for the full guide.

### Option B — Guided CLI / Build From Source (`macOS` / `Linux`)
Zero proprietary car firmware files are needed to build from source (`zig` + `llvm`/`binutils` + `python3`):

```sh
./install.sh                     # Guided: auto-detects USB stick, builds if needed, coexists cleanly with addioCable
./install.sh --collect           # Arm 1-step privacy-redacted log collector on USB stick
./uninstall.sh                   # Arm 1-step live factory rollback on USB stick
./scripts/make-release.sh        # Build release tarball + all 3 IONIQ-Tools-USB-*.zip packages in dist/
```

### Option C — Live SSH Update (~3 seconds, No Reboot)
```sh
make update-ssh HOST=sinon@192.168.68.150
./deploy/install_ssh.sh --uninstall sinon@192.168.68.150
```

### Option D — Test on Gen5W QEMU/KVM VM
```sh
make vm
```
See [AGENTS.md](AGENTS.md) for the `gen5w-vm` MCP workflow and visual/touch verification bench.

---

## Troubleshooting & Reporting an Issue

Need help or testing a new Hyundai/Kia/Genesis `eco3.0` software version? Grab a **privacy-redacted `ioniqApp-bugreport.txt`** in **~10 seconds (no reboot)**:

1. **From the screen:** Plug in a USB stick and tap **IONIQ Control → Tools & Logs → Export All to USB**, **or**
2. **Via USB stick:** Unzip **`IONIQ-Tools-USB-Collect-Logs.zip`** from [**Releases**](https://github.com/LocalPaperAI/ioniqApp/releases/latest) *(or create an empty **`collect-ioniqapp.txt`** file on your existing stick)* and plug it into the car for ~10 seconds until **"IONIQ Tools - Logs Ready"** pops up.
3. Open a [**New GitHub Issue**](https://github.com/LocalPaperAI/ioniqApp/issues/new/choose) and drag **`ioniqApp-bugreport.txt`** straight from your USB stick into the form!

*(Saved Wi-Fi passwords, CarPlay PSKs, SSH keys, VINs, phone numbers, and middle MAC bytes are automatically scrubbed on the car before writing to USB. Full details: [**docs/REPORTING-ISSUES.md**](docs/REPORTING-ISSUES.md).)*

---

## API Reference

<details>
<summary><b><code>ioniqappd</code> (127.0.0.1:8787) & <code>ioniqtermd</code> (127.0.0.1:8788) Endpoints</b></summary>

| Service | Method | Endpoint | Purpose |
| :--- | :---: | :--- | :--- |
| `ioniqappd` | `GET` | `/health` | Daemon health check |
| `ioniqappd` | `GET` | `/api/status` | Full live state (CarPlay, SSH, Wi-Fi, Auto-Confirm, OTA, Pre-cond., Remote Climate, `★`, Status Bar, CAN, uptime) |
| `ioniqappd` | `GET` | `/api/starkey/poll` | Zero-fork C poll of `/run/ioniqapp/starkey.n` for `★` → IONIQ Control launch |
| `ioniqappd` | `GET` | `/api/wifi/scan` | Scan nearby Wi-Fi networks (`iw` + `wpa_cli` fallback) |
| `ioniqappd` | `GET` | `/api/wifi/saved` | List saved Wi-Fi networks |
| `ioniqappd` | `GET` | `/api/logs/list` / `read` | List or read (last 24 KB) allowlisted system, app, CAN, and CarPlay logs |
| `ioniqappd` | `GET` | `/api/usb/list` | List `.sh` scripts on mounted USB drives |
| `ioniqappd` | `POST` | `/api/carplay/live-on` / `live-off` | Start or pause Wireless CarPlay AP live (zero reboot) |
| `ioniqappd` | `POST` | `/api/carplay/autostart-on` / `autostart-off` | Toggle `om-iap2-boot.service` autostart on boot |
| `ioniqappd` | `POST` | `/api/carplay/hudshim-on` / `hudshim-off` | Toggle `libhudshim.so` cluster/HUD TBT filter |
| `ioniqappd` | `POST` | `/api/carplay/front` | Bring CarPlay (`AppProjection`, app 110) to foreground via AppManager D-Bus |
| `ioniqappd` | `POST` | `/api/confirm/enable` / `disable` | Toggle Auto-Confirm boot disclaimer (live bind/unbind) |
| `ioniqappd` | `POST` | `/api/ota/enable` / `disable` | Toggle `AppDMClient` offline OTA guard (keeps Bluelink & SOS working) |
| `ioniqappd` | `POST` | `/api/precond/start` / `stop` / `toggle` | Start, stop, or toggle manual battery pre-conditioning (`0x4ED`/`0x0C7`) |
| `ioniqappd` | `POST` | `/api/rclimate/seats` / `log` | Set Bluelink remote climate front seat heat (`off`\|`6`\|`7`\|`8`) & DLT log |
| `ioniqappd` | `POST` | `/api/starkey/mode` | Set physical `★` button mode (`off`\|`control`\|`precond`) |
| `ioniqappd` | `POST` | `/api/statusbar/enable` / `disable` | Bind or unbind top Status Bar quick-action icons |
| `ioniqappd` | `POST` | `/api/popup/test` | Send a native Hyundai `NotificationManager` toast notification |
| `ioniqappd` | `POST` | `/api/canlog/start` / `stop` / `mark` | Start/stop DLT CAN bus capture or stamp a `MARK` event |
| `ioniqappd` | `POST` | `/api/logs/export` / `delete` | Export privacy-redacted `ioniqApp-bugreport.txt` + `ioniqApp-logs.tar.gz` to USB or delete a log |
| `ioniqappd` | `POST` | `/api/usb/run` | Stage & execute a selected USB script as root (`usb-run.log` + pop-up) |
| `ioniqappd` | `POST` | `/api/bootlogo/set` / `restore` | Apply built-in or USB custom `.mp4` boot logo (`extra`/`preset=...`) or restore stock |
| `ioniqappd` | `POST` | `/api/ssh/enable` / `disable` | Start/stop Dropbear SSH on port `2222` |
| `ioniqappd` | `POST` | `/api/wifi/connect` | Connect to Wi-Fi (`ssid`, `psk`, `use_saved`) + DHCP |
| `ioniqappd` | `POST` | `/api/wifi/disconnect` / `forget` | Disconnect client Wi-Fi or forget saved SSID |
| `ioniqappd` | `POST` | `/api/settings/lang` | Set UI language (`lang=en` \| `it` \| `fr` \| `de` \| `sv` \| `tr` \| `pl` \| `es`; default `en`) |
| `ioniqappd` | `POST` | `/api/settings/vehicle` | Set vehicle type (`extra=auto` \| `ev` \| `other`; default `auto`) |
| `ioniqappd` | `POST` | `/api/system/reboot` | Cleanly reboot head unit |
| `ioniqtermd` | `GET` | `/health` | Terminal daemon health & PTY dimensions |
| `ioniqtermd` | `GET` | `/api/term/screen?since=<seq>` | Rich-text HTML cell grid snapshot (deduplicated by `seq`) |
| `ioniqtermd` | `POST` | `/api/term/input` | Send raw/escaped keystrokes (`data=...`) to PTY |
| `ioniqtermd` | `POST` | `/api/term/resize` | Resize PTY (`cols`, `rows`) |
| `ioniqtermd` | `POST` | `/api/term/reset` | Kill shell process group & respawn clean `bash` PTY |

</details>

---

## Real-Car Notes

- **iPhone Personal Hotspot**: Stock `wpa_supplicant v2.5` + `bcmdhd` requires WPA2 / 2.4 GHz compatibility — enable **Settings → Personal Hotspot → Maximize Compatibility** on iOS.
- **Windows `.txt` USB Markers**: Creating `collect-ioniqapp.txt`, `uninstall-ioniqapp.txt`, `deploy-ioniqapp.txt`, or `diag-ioniqapp.txt` via Windows *New → Text Document* works automatically in any letter case.

---

## Support the Project

**IONIQ Tools** is 100% free and open-source. If it made your daily drives better, you can support development on Ko-fi:

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/iannedev)

- Every € donated goes straight to active development (AI subscriptions, test hardware, and devices).
- Once the project reaches stable, donations go directly to an **Italian Diabetes Research Lab**.

---

## Credits & Acknowledgments

- **cloudpapi (`ioniq5-mods`)** — Huge thanks for sharing the Gen5W_L research, D-Bus/micom UART reverse engineering, and original mod implementations adapted into v2.0:
  - Manual battery pre-conditioning over micom UART (`0x4ED` / `0x0C7`)
  - `AppDMClient` offline OTA update blocker (preserving Bluelink & SOS)
  - Persistent `Statusbar/qml_eco3.0/main.qml` quick-action buttons (CarPlay & Battery Pre-conditioning)
  - Physical Star (`★`) button D-Bus listener (`NotifyKeyFrontPannelEvent`)
  - Bluelink remote climate auto-heated front seats (`0x4A2` via `TmsRemoteApp` DLT watch)
  - Native `NotificationManager` system pop-ups (`NotifySystemPopupRequest`)
  - DLT-based CAN bus logger (`dlt-convert` + event markers), on-device log export to USB, and root USB script runner
- **[paytondevs/gen5w-preconditioning](https://github.com/paytondevs/gen5w-preconditioning)** & **[tylerharvey/Ioniq5_CAN](https://github.com/tylerharvey/Ioniq5_CAN)** — Original E-GMP M-CAN battery pre-conditioning frame documentation.
- **[LocalPaperAI/gen5w-n-studio](https://github.com/LocalPaperAI/gen5w-n-studio)** — Safe volatile custom boot logo / splash animation switching (`/app/bin/hyundaiENew.mp4` preset & USB `.mp4` bind-mount design, extended here with `tmpfs` staging for `dm-crypt` stability).
- **addioCable-HyundaiCarplay (`ioniq6-carplay`)** & **[LIVI](https://github.com/f-io/LIVI)** — Wireless CarPlay bridge, `libcpaac.so` audio shim, and `libhudshim.so` cluster/HUD TBT filter.
