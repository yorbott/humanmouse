PREFIX ?= /usr/local
UNIVERSAL := .build/apple/Products/Release/humanmouse

.PHONY: build build-swiftc universal test install clean demo-svg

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

test:
	swift test

install: build
	install -d $(PREFIX)/bin
	install "$$(swift build -c release --show-bin-path)/humanmouse" $(PREFIX)/bin/humanmouse

demo-svg: build
	"$$(swift build -c release --show-bin-path)/humanmouse" simulate 120 620 1100 180 --runs 8 --seed 42 --svg docs/example.svg

clean:
	swift package clean
