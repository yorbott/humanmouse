PREFIX ?= /usr/local
ARCH ?= $(shell uname -m)
APP := dist/HumanMouse.app
APP_SOURCES := Sources/HumanMotion/*.swift App/*.swift
# Signing identity. With a self-signed certificate named "HumanMouse Development" in your
# keychain, the app keeps the same identity across rebuilds and macOS keeps its
# Accessibility permission. Without it, an ad-hoc signature ("-") is used, which changes
# with every build.
SIGN_ID ?= $(shell security find-identity -v -p codesigning 2>/dev/null | grep -q '"HumanMouse Development"' && echo "HumanMouse Development" || echo "-")
UNIVERSAL := .build/apple/Products/Release/humanmouse
# macOS caches app icons. Touching the bundle and re-registering it makes Finder and the
# Dock pick up a new or changed icon.
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# Records where the app was built from, so it can update itself (Instellingen › Updates).
PLISTBUDDY := /usr/libexec/PlistBuddy
STAMP_PLIST = $(PLISTBUDDY) -c "Add :HMSourceDirectory string $(CURDIR)" \
	-c "Add :HMSourceCommit string $$(git rev-parse --short HEAD 2>/dev/null || echo onbekend)" \
	-c "Add :HMSignIdentity string $(SIGN_ID)" $(APP)/Contents/Info.plist
# The binary is built next to the bundle and renamed into place: a running copy of the
# app keeps its own file, so the app can rebuild itself while it runs.
INSTALL_BINARY = cp .build/app/HumanMouse $(APP)/Contents/MacOS/HumanMouse.new && \
	mv -f $(APP)/Contents/MacOS/HumanMouse.new $(APP)/Contents/MacOS/HumanMouse
REFRESH_ICON = touch $(APP); if [ -x $(LSREGISTER) ]; then $(LSREGISTER) -f $(APP); fi

.PHONY: build build-swiftc universal app app-universal update install-app icon reset-permission test install clean demo-svg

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
	mkdir -p $(APP)/Contents/MacOS .build/app
	swiftc -O -parse-as-library -module-name HumanMouse -target $(ARCH)-apple-macos12.0 \
		$(APP_SOURCES) -o .build/app/HumanMouse
	$(INSTALL_BINARY)
	mkdir -p $(APP)/Contents/Resources
	cp App/Info.plist $(APP)/Contents/Info.plist
	$(STAMP_PLIST)
	cp App/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	cp scripts/detect_tells.py $(APP)/Contents/Resources/detect_tells.py
	codesign --force --sign "$(SIGN_ID)" $(APP)
	@$(REFRESH_ICON)
	@echo "signed with: $(SIGN_ID)"
	@echo "app: $(APP)  (open with: open $(APP))"

# Fetches the latest version and rebuilds the app (what the update button in the app does).
update:
	git pull --ff-only
	$(MAKE) app

# Puts the app in /Applications (Launchpad, Spotlight, Dock). Updates from the app keep
# that copy up to date. A running copy is quit first and opened again afterwards.
install-app: app
	@if pgrep -xq HumanMouse; then osascript -e 'quit app "HumanMouse"'; sleep 1; fi
	ditto $(APP) /Applications/HumanMouse.app
	@if [ -x $(LSREGISTER) ]; then $(LSREGISTER) -f /Applications/HumanMouse.app; fi
	open /Applications/HumanMouse.app
	@echo "installed: /Applications/HumanMouse.app"

# The app as one binary for Intel and Apple Silicon.
app-universal:
	mkdir -p $(APP)/Contents/MacOS .build/app
	swiftc -O -parse-as-library -module-name HumanMouse -target x86_64-apple-macos12.0 $(APP_SOURCES) -o .build/app/HumanMouse-x86_64
	swiftc -O -parse-as-library -module-name HumanMouse -target arm64-apple-macos12.0 $(APP_SOURCES) -o .build/app/HumanMouse-arm64
	lipo -create .build/app/HumanMouse-x86_64 .build/app/HumanMouse-arm64 -output .build/app/HumanMouse
	$(INSTALL_BINARY)
	mkdir -p $(APP)/Contents/Resources
	cp App/Info.plist $(APP)/Contents/Info.plist
	$(STAMP_PLIST)
	cp App/AppIcon.icns $(APP)/Contents/Resources/AppIcon.icns
	cp scripts/detect_tells.py $(APP)/Contents/Resources/detect_tells.py
	codesign --force --sign "$(SIGN_ID)" $(APP)
	@$(REFRESH_ICON)
	@echo "signed with: $(SIGN_ID)"
	@lipo -info $(APP)/Contents/MacOS/HumanMouse

# Regenerates App/AppIcon.icns and docs/icon.png (needs Python with Pillow).
icon:
	python3 scripts/make_icon.py

# Forgets the Accessibility permission of the app, so it can be granted afresh.
reset-permission:
	tccutil reset Accessibility com.github.yorbott.humanmouse

test:
	swift test

install: build
	install -d $(PREFIX)/bin
	install "$$(swift build -c release --show-bin-path)/humanmouse" $(PREFIX)/bin/humanmouse

demo-svg: build
	"$$(swift build -c release --show-bin-path)/humanmouse" simulate 120 620 1100 180 --runs 8 --seed 42 --svg docs/example.svg

clean:
	swift package clean
