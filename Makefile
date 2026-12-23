APP = build/Build/Products/Release/Wavelight.app
# Where `make install` puts the app: make install APPLICATIONS="$$HOME/Applications"
APPLICATIONS = /Applications

.PHONY: build run install icon test

# Release, as the analysis is many times slower without optimisation.
build:
	xcodegen generate --quiet
	xcodebuild -project Wavelight.xcodeproj -scheme Wavelight -configuration Release \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath build -quiet build

run: build
	open $(APP)

install: build
	scripts/install.sh "$(APP)" "$(APPLICATIONS)"

# Redraws the app icon.
icon:
	swift scripts/make-icon.swift App/Assets.xcassets/AppIcon.appiconset

test:
	swift test --package-path WaveKit
