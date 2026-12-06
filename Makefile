APP := build/CV211 KVM.app
# make splits target names on spaces; this escaped copy is for rules only.
APP_TARGET := build/CV211\ KVM.app
CC := cc -O2 -Wall -fobjc-arc
FW := -framework Foundation -framework IOKit -framework IOUSBHost
SWIFT := $(wildcard app/*.swift)

all: $(APP_TARGET)

build/kvmbridge: bridge/kvmbridge.m
	@mkdir -p build
	$(CC) -o $@ $< $(FW)

build/usbhelper: bridge/usbhelper.m
	@mkdir -p build
	$(CC) -o $@ $< $(FW)

build/CV211KVM: $(SWIFT)
	@mkdir -p build
	swiftc -O -o $@ $(SWIFT)

build/AppIcon.icns: scripts/make-icon.swift
	@mkdir -p build/AppIcon.iconset
	swift scripts/make-icon.swift build/icon.png
	for s in 16 32 128 256 512; do \
	  sips -z $$s $$s build/icon.png --out build/AppIcon.iconset/icon_$${s}x$${s}.png >/dev/null; \
	  sips -z $$((s*2)) $$((s*2)) build/icon.png --out build/AppIcon.iconset/icon_$${s}x$${s}@2x.png >/dev/null; \
	done
	iconutil -c icns -o $@ build/AppIcon.iconset

$(APP_TARGET): build/CV211KVM build/kvmbridge build/usbhelper build/AppIcon.icns app/Info.plist bridge/install-helper.sh bridge/io.github.tak-55.cv211.usbhelper.plist $(wildcard app/*.lproj/*)
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp app/Info.plist "$(APP)/Contents/"
	cp build/CV211KVM build/kvmbridge "$(APP)/Contents/MacOS/"
	cp build/usbhelper bridge/install-helper.sh bridge/io.github.tak-55.cv211.usbhelper.plist "$(APP)/Contents/Resources/"
	cp build/AppIcon.icns "$(APP)/Contents/Resources/"
	cp -R app/en.lproj app/ja.lproj "$(APP)/Contents/Resources/"
	codesign --force --sign - "$(APP)/Contents/MacOS/kvmbridge" "$(APP)/Contents/Resources/usbhelper"
	codesign --force --sign - "$(APP)"
	touch "$(APP)"

# ponytail: plain copy; use INSTALL_DIR=~/Applications without admin rights
INSTALL_DIR ?= /Applications

install: $(APP_TARGET)
	rm -rf "$(INSTALL_DIR)/CV211 KVM.app"
	ditto "$(APP)" "$(INSTALL_DIR)/CV211 KVM.app"

test: app/DeviceInfo.swift tests/main.swift
	@mkdir -p build
	swiftc -o build/selftest $^
	build/selftest

clean:
	rm -rf build

.PHONY: all install test clean
