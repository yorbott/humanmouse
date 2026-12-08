PREFIX ?= /usr/local
ARCH ?= $(shell uname -m)
APP := dist/HumanMouse.app
APP_SOURCES := Sources/HumanMotion/*.swift App/*.swift
UNIVERSAL := .build/apple/Products/Release/humanmouse

.PHONY: build build-swiftc universal app app-universal icon test install clean demo-svg

# Native build for the machine you are on (Intel or Apple Silicon).
build:
	swift build -c release
	@echo "binary: $$(swift build -c release --show-bin-path)/humanmouse"

# Fallback that bypasses SwiftPM (Package.swift) and calls the compiler directly.
# Use this when 'make build' fails with "no such module 'PackageDescription'".
build-swiftc:
	mkdir -p .build/swiftc
	swiftc -O -module-name humanmouse Sources/HumanMotion/*.swift Sources/humanmouse/*.swift -o .build/swiftc/humanmouse
	@echo "binary: .build/swiftc/humanmouse"

# One binary that runs on both Intel (x86_64) and Apple Silicon (arm64).
universal:
	swift build -c release --arch arm64 --arch x86_64
	@lipo -info $(UNIVERSAL)
	@mkdir -p dist && cp $(UNIVERSAL) dist/humanmouse
	@echo "binary: dist/humanmouse"

# The SwiftUI app (macOS 12+), built with plain swiftc so it works without SwiftPM.
app:
	mkdir -p $(APP)/Contents/MacOS
	swiftc -O -parse-as-library -module-name HumanMouse -target $(ARCH)-apple-macos12.0 \
		$(APP_SOURCES) -o $(APP)/Contents/MacOS/HumanMouse
	mkdir -p $(APP)/Contents/Resources
	cp App/Info.plist $(APP)/Contents/Info.plist
	cp App/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	codesign --force --sign - $(APP)
	@echo "app: $(APP)  (open with: open $(APP))"

# The app as one binary for Intel and Apple Silicon.
app-universal:
	mkdir -p $(APP)/Contents/MacOS .build/app
	swiftc -O -parse-as-library -module-name HumanMouse -target x86_64-apple-macos12.0 $(APP_SOURCES) -o .build/app/HumanMouse-x86_64
	swiftc -O -parse-as-library -module-name HumanMouse -target arm64-apple-macos12.0 $(APP_SOURCES) -o .build/app/HumanMouse-arm64
	lipo -create .build/app/HumanMouse-x86_64 .build/app/HumanMouse-arm64 -output $(APP)/Contents/MacOS/HumanMouse
	mkdir -p $(APP)/Contents/Resources
	cp App/Info.plist $(APP)/Contents/Info.plist
	cp App/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	codesign --force --sign - $(APP)
	@lipo -info $(APP)/Contents/MacOS/HumanMouse

# Regenerates App/AppIcon.icns and docs/icon.png (needs Python with Pillow).
icon:
	python3 scripts/make_icon.py

test:
	swift test

install: build
	install -d $(PREFIX)/bin
	install "$$(swift build -c release --show-bin-path)/humanmouse" $(PREFIX)/bin/humanmouse

demo-svg: build
	"$$(swift build -c release --show-bin-path)/humanmouse" simulate 120 620 1100 180 --runs 8 --seed 42 --svg docs/example.svg

clean:
	swift package clean
