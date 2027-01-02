# Contributing to IONIQ Tools

This project targets Hyundai, Kia, and Genesis Linux Gen5W_L head units running
software builds `260128` and `260820`. Pull requests, bug reports, and vehicle
compatibility data are welcome.

## Local Build Setup

Building from source requires no proprietary Hyundai, Kia, or LG firmware files:

- `zig` (`0.14.0` or compatible) for static `x86_64-linux-musl` C binaries
- `llvm` / `binutils` (`llvm-objdump` or `objdump`) for the target ABI check
- `python3` for icon generation and QML/i18n verification

Build the release bundle and run the checks locally:

```sh
make release
python3 scripts/check_qml.py
python3 scripts/check_i18n.py
for t in tests/*.sh; do sh "$t"; done
```

## Target Constraints

All changes must respect the head unit's runtime environment:

- **CPU / ABI (Intel Atom E3940, Silvermont):** Static C binaries in `backend/`
  are compiled with `-march=silvermont -mno-avx -mno-avx2 -mno-fma -mno-bmi
  -mno-bmi2 -mno-lzcnt`. Do not use instructions outside this ISA.
- **Shell & BusyBox 1.23.2:** Scripts run under BusyBox `1.23.2` `/bin/sh` on
  the car. Write strict POSIX `/bin/sh`. Do not use `awk -v var=val` (crashes
  BusyBox `1.23.2` `awk`; pass values via `ENVIRON["VAR"]`), do not put a space
  before `(` in `awk` function calls, and do not use `grep -a` (unsupported by
  BusyBox `1.23.2` `grep`).
- **Qt 5.4 QML:** All `.qml` and `.js` files under `ui/` must use ES5 JavaScript
  (`var`, `function()`). Do not use `let`, `const`, arrow functions, or template
  literals. Verify with `python3 scripts/check_qml.py` and Qt 5 `qmllint`.
- **No HTTP inside Split-Screen panels:** `IoniqSplitPanel.qml` and
  `IoniqFuelPanel.qml` load inside `AppNavi`, which links OpenSSL 1.1.x against
  Qt 5.4's `libssl.so.1.0.2`. Use `file://` reads and `Canvas.save()` dropbox
  files only; never make HTTP `XMLHttpRequest` calls from split-screen widgets.
- **Translations:** Keep all 11 languages (`da, de, en, es, fr, it, pl, sk, sv, tr, zh`)
  complete in `ui/lang_*.js` and `backend/lang_*.txt`, verified by
  `python3 scripts/check_i18n.py`.
- **QML patcher parity:** Changes to `backend/ioniq-qmlpatch.c` must keep
  byte-identical output with `patch/patch_qml.py` and bump `QMLPATCH_VER` when
  the patched QML changes.

## Repository Hygiene

- Never commit proprietary Hyundai/Kia/LG firmware files, rootfs dumps, or QML
  sources extracted from a head unit.
- Never commit Wi-Fi credentials, `AP.txt`, private keys, or unredacted user
  logs.
- Add or update a regression test under `tests/` for bug fixes and new features.
