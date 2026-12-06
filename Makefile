SIM ?= iPhone 17 Pro
.PHONY: project test build app-test open clean

project:            ## Generate Jackdaw.xcodeproj from project.yml
	xcodegen generate

test:               ## Run JackdawKit tests on macOS (real C2PA signing)
	cd Packages/JackdawKit && swift test

build: project      ## Build the app for the iOS Simulator
	xcodebuild -project Jackdaw.xcodeproj -scheme Jackdaw -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO | xcbeautify 2>/dev/null || xcodebuild -project Jackdaw.xcodeproj -scheme Jackdaw -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO -quiet

open: project
	open Jackdaw.xcodeproj

clean:
	rm -rf Jackdaw.xcodeproj Packages/JackdawKit/.build
