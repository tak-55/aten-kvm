APP := build/CV211 KVM.app
CC := cc -O2 -Wall -fobjc-arc
FW := -framework Foundation -framework IOKit -framework IOUSBHost
SWIFT := $(wildcard app/*.swift)

all: $(APP)

build/kvmbridge: bridge/kvmbridge.m
	@mkdir -p build
	$(CC) -o $@ $< $(FW)

build/usbhelper: bridge/usbhelper.m
	@mkdir -p build
	$(CC) -o $@ $< $(FW)

build/CV211KVM: $(SWIFT)
	@mkdir -p build
	swiftc -O -o $@ $(SWIFT)

$(APP): build/CV211KVM build/kvmbridge build/usbhelper app/Info.plist bridge/install-helper.sh bridge/io.github.tak-55.cv211.usbhelper.plist $(wildcard app/*.lproj/*)
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp app/Info.plist "$(APP)/Contents/"
	cp build/CV211KVM build/kvmbridge "$(APP)/Contents/MacOS/"
	cp build/usbhelper bridge/install-helper.sh bridge/io.github.tak-55.cv211.usbhelper.plist "$(APP)/Contents/Resources/"
	cp -R app/en.lproj app/ja.lproj "$(APP)/Contents/Resources/"
	codesign --force --sign - "$(APP)/Contents/MacOS/kvmbridge" "$(APP)/Contents/Resources/usbhelper"
	codesign --force --sign - "$(APP)"

clean:
	rm -rf build

.PHONY: all clean
