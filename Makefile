SIM ?= iPhone 17 Pro
.PHONY: project test build app-test open clean

project:            ## Generate Moriarty.xcodeproj from project.yml
	xcodegen generate

test:               ## Run MoriartyKit tests on macOS (real C2PA signing)
	cd Packages/MoriartyKit && swift test

build: project      ## Build the app for the iOS Simulator
	xcodebuild -project Moriarty.xcodeproj -scheme Moriarty -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO | xcbeautify 2>/dev/null || xcodebuild -project Moriarty.xcodeproj -scheme Moriarty -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO -quiet

open: project
	open Moriarty.xcodeproj

clean:
	rm -rf Moriarty.xcodeproj Packages/MoriartyKit/.build
