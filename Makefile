APP = build/Build/Products/Release/Wavelight.app

.PHONY: build run test

# Release, as the analysis is many times slower without optimisation.
build:
	xcodegen generate --quiet
	xcodebuild -project Wavelight.xcodeproj -scheme Wavelight -configuration Release \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath build -quiet build

run: build
	open $(APP)

test:
	swift test --package-path WaveKit
