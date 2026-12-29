# Makefile for IONIQ Tools — IONIQ Control + Terminal (Gen5W_L eco3.0, zero proprietary inputs)
ROOTFS ?= $(HOME)/dev/ioniq6/hu-rootfs
QML_DIR ?= $(ROOTFS)/app/share/AppHomeScreen/qml_eco3.0
STANDBY_QML_DIR ?= $(ROOTFS)/app/share/AppStandbyClock/qml_eco3.0
STATUSBAR_QML_DIR ?= $(ROOTFS)/app/share/Statusbar/qml_eco3.0
STICK ?= /Volumes/IONIQ6
HOST ?= sinon@192.168.68.150
BUILD := build
STAGE := $(BUILD)/release/ioniqapp
SILVERMONT_FLAGS := -march=silvermont -mcpu=silvermont -mno-avx -mno-avx2 -mno-fma -mno-bmi -mno-bmi2 -mno-lzcnt
OBJDUMP := $(shell command -v /opt/homebrew/opt/llvm/bin/llvm-objdump || command -v llvm-objdump || command -v objdump || xcrun -f llvm-objdump 2>/dev/null || true)
SHA256_CMD := $(shell command -v shasum >/dev/null 2>&1 && echo "shasum -a 256" || echo "sha256sum")
.PHONY: all daemon termd qmlpatch autoheat carinfo avatar check-abi check-i18n icons qml release packages usb usb-collect usb-uninstall update-ssh vm clean

all: release

$(BUILD):
	mkdir -p $(BUILD)

daemon: $(BUILD)
	zig cc -target x86_64-linux-musl $(SILVERMONT_FLAGS) -O2 -s -Wall -Wextra -static backend/ioniqappd.c -o $(BUILD)/ioniqappd

termd: $(BUILD)
	zig cc -target x86_64-linux-musl $(SILVERMONT_FLAGS) -O2 -s -Wall -Wextra -static backend/ioniqtermd.c -o $(BUILD)/ioniqtermd

qmlpatch: $(BUILD)
	zig cc -target x86_64-linux-musl $(SILVERMONT_FLAGS) -O2 -s -Wall -Wextra -static backend/ioniq-qmlpatch.c -o $(BUILD)/ioniq-qmlpatch

autoheat: $(BUILD)
	zig cc -target x86_64-linux-musl $(SILVERMONT_FLAGS) -O2 -s -Wall -Wextra -static backend/ioniq-autoheat.c -o $(BUILD)/ioniq-autoheat

carinfo: $(BUILD)
	zig cc -target x86_64-linux-musl $(SILVERMONT_FLAGS) -O2 -s -Wall -Wextra -static backend/ioniq-carinfo.c -o $(BUILD)/ioniq-carinfo

avatar: $(BUILD)
	zig cc -target x86_64-linux-musl $(SILVERMONT_FLAGS) -O2 -s -Wall -Wextra -static backend/ioniq-avatar.c -o $(BUILD)/ioniq-avatar

check-abi: daemon termd qmlpatch autoheat carinfo avatar
	@if [ -z "$(OBJDUMP)" ]; then \
		echo "ERROR: llvm-objdump/objdump not found for Silvermont ABI check" >&2; exit 1; \
	fi
	@for bin in $(BUILD)/ioniqappd $(BUILD)/ioniqtermd $(BUILD)/ioniq-qmlpatch $(BUILD)/ioniq-autoheat $(BUILD)/ioniq-carinfo $(BUILD)/ioniq-avatar; do \
		bad=$$("$(OBJDUMP)" -d -M intel "$$bin" | grep -E '\b(ymm[0-9]+|zmm[0-9]+|v[a-z0-9]+pd|v[a-z0-9]+ps|v[a-z0-9]+sd|v[a-z0-9]+ss|vmov|vpxor|vpadd|vpbroadcast|vzeroupper|vfmadd|vfmsub|vfnmadd|andn|bextr|blsi|blsmsk|blsr|lzcnt|bzhi|mulx|pdep|pext|rorx|sarx|shlx|shrx|adcx|adox)\b' | head -n 10 || true); \
		if [ -n "$$bad" ]; then \
			echo "FAIL: Forbidden non-Silvermont ISA in $$bin:" >&2; \
			echo "$$bad" >&2; exit 1; \
		fi; \
		echo "ABI OK (Silvermont clean): $$bin"; \
	done

icons: $(BUILD)
	set -e; for theme in hyundai kia kia_day kia_night genesis; do \
		python3 ui/gen_icon.py --brand $$theme $(BUILD)/icon_ioniq_control_$$theme.png; \
		python3 ui/gen_term_icon.py --brand $$theme $(BUILD)/icon_ioniq_terminal_$$theme.png; \
	done
	cp $(BUILD)/icon_ioniq_control_hyundai.png $(BUILD)/icon_ioniq_control.png
	cp $(BUILD)/icon_ioniq_terminal_hyundai.png $(BUILD)/icon_ioniq_terminal.png
	python3 ui/gen_new2_icons.py control $(BUILD)/icon_ioniq_control_new2.png
	python3 ui/gen_new2_icons.py control-elantra $(BUILD)/icon_ioniq_control_new2_elantra.png
	python3 ui/gen_new2_icons.py terminal $(BUILD)/icon_ioniq_terminal_new2.png
	python3 ui/gen_bar_icons.py $(BUILD)/bar_precond.png $(BUILD)/bar_carplay.png

# Optional offline QML patch test when an extracted rootfs is available locally
qml: $(BUILD)
	python3 patch/patch_qml.py "$(QML_DIR)" "$(BUILD)/qml_patched" "$(STANDBY_QML_DIR)" "$(STATUSBAR_QML_DIR)"

# Zero-proprietary-input release bundle: patches stock QML on-car via static ioniq-qmlpatch
# Every text must be translated in every language
check-i18n:
	python3 scripts/check_i18n.py

release: daemon termd qmlpatch autoheat carinfo avatar check-abi check-i18n icons
	rm -rf $(STAGE)
	mkdir -p $(STAGE)/bin $(STAGE)/ui $(STAGE)/systemd
	cp $(BUILD)/ioniqappd $(STAGE)/bin/ioniqappd
	cp $(BUILD)/ioniqtermd $(STAGE)/bin/ioniqtermd
	cp $(BUILD)/ioniq-qmlpatch $(STAGE)/bin/ioniq-qmlpatch
	cp $(BUILD)/ioniq-autoheat $(STAGE)/bin/ioniq-autoheat
	cp $(BUILD)/ioniq-carinfo $(STAGE)/bin/ioniq-carinfo
	cp $(BUILD)/ioniq-avatar $(STAGE)/bin/ioniq-avatar
	cp backend/ioniqapp-ctl.sh $(STAGE)/bin/ioniqapp-ctl.sh
	cp backend/collect_logs.sh $(STAGE)/bin/collect_logs.sh
	cp backend/ioniq-popup.sh $(STAGE)/bin/ioniq-popup.sh
	cp backend/ioniq-lang.sh backend/lang_*.txt $(STAGE)/bin/
	cp backend/ioniq-vehicle.sh $(STAGE)/bin/ioniq-vehicle.sh
	cp backend/ioniq-precond.sh $(STAGE)/bin/ioniq-precond.sh
	cp backend/ioniq-ota.sh $(STAGE)/bin/ioniq-ota.sh
	cp backend/ioniq-starkey.sh $(STAGE)/bin/ioniq-starkey.sh
	cp backend/ioniq-sli.sh $(STAGE)/bin/ioniq-sli.sh
	cp backend/ioniq-autoheat.sh $(STAGE)/bin/ioniq-autoheat.sh
	cp backend/ioniq-rclimate.sh $(STAGE)/bin/ioniq-rclimate.sh
	cp backend/ioniq-canlog.sh $(STAGE)/bin/ioniq-canlog.sh
	cp backend/ioniq-radiolog.sh $(STAGE)/bin/ioniq-radiolog.sh
	cp backend/ioniq-bootlogo.sh $(STAGE)/bin/ioniq-bootlogo.sh
	cp backend/ioniq-camnav.sh $(STAGE)/bin/ioniq-camnav.sh
	cp backend/ioniq-selfota.sh $(STAGE)/bin/ioniq-selfota.sh
	cp backend/ioniq-avatar.sh $(STAGE)/bin/ioniq-avatar.sh
	cp backend/ioniq-fastboot.sh $(STAGE)/bin/ioniq-fastboot.sh
	cp backend/ioniq-autoproj.sh $(STAGE)/bin/ioniq-autoproj.sh
	cp backend/ioniq-evpanel.sh $(STAGE)/bin/ioniq-evpanel.sh
	cp backend/ioniq-carinfo.sh $(STAGE)/bin/ioniq-carinfo.sh
	cp backend/ioniq-drivedata.sh $(STAGE)/bin/ioniq-drivedata.sh
	cp backend/udhcpc.script $(STAGE)/bin/udhcpc.script
	cp systemd/ioniqapp-boot.sh $(STAGE)/bin/ioniqapp-boot.sh
	chmod 755 $(STAGE)/bin/*
	cp ui/HomeTiles.sh ui/HomeTiles.awk ui/HomeLayout.js ui/HomeControl.js ui/HomeTilePage.qml ui/HomeTiles.qml $(STAGE)/ui/
	cp ui/IoniqControlApp.qml $(STAGE)/ui/
	cp ui/IoniqTerminalApp.qml $(STAGE)/ui/
	cp ui/IoniqOpening.qml $(STAGE)/ui/
	cp ui/IoniqSplitPanel.qml $(STAGE)/ui/
	cp ui/IoniqFuelPanel.qml $(STAGE)/ui/
	cp ui/TouchKeyboard.qml $(STAGE)/ui/
	cp ui/I18n.js ui/Theme.js ui/lang_*.js ui/Vehicle.js $(STAGE)/ui/
	cp $(BUILD)/icon_ioniq_control*.png $(STAGE)/ui/
	cp $(BUILD)/icon_ioniq_terminal*.png $(STAGE)/ui/
	cp $(BUILD)/bar_precond.png $(STAGE)/ui/
	cp $(BUILD)/bar_carplay.png $(STAGE)/ui/
	cp systemd/ioniqapp.service $(STAGE)/systemd/
	{ git describe --tags --always --dirty 2>/dev/null || echo unknown; } > $(STAGE)/bin/version.txt
	cp deploy/payload.sh $(STAGE)/payload.sh && chmod 755 $(STAGE)/payload.sh
	( cd $(STAGE) && find bin ui systemd payload.sh -type f | sort | xargs $(SHA256_CMD) > SHA256SUMS )
	@echo "Release bundle ready in $(STAGE) (zero proprietary firmware files)"

packages: release
	./scripts/make-release.sh

usb: release
	./install.sh "$(STICK)"

usb-collect: release
	./install.sh --collect "$(STICK)"

usb-uninstall:
	./install.sh --uninstall "$(STICK)"

update-ssh: release
	./deploy/install_ssh.sh "$(HOST)"

vm: release
	./deploy/deploy_vm.sh --mock

clean:
	rm -rf $(BUILD)/ioniqappd $(BUILD)/ioniqtermd $(BUILD)/ioniq-qmlpatch $(BUILD)/ioniq-autoheat $(BUILD)/ioniq-carinfo $(BUILD)/ioniq-avatar $(BUILD)/icon_*.png $(BUILD)/bar_*.png $(BUILD)/qml_patched $(BUILD)/release
