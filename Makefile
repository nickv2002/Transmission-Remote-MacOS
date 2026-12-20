.PHONY: help screenshots release release-quiet build notarize install test generate dev run clean fixture-up fixture-down fixture-test rpc-matrix

VERSION ?= $(shell scripts/next_version.sh)

# Optional, untracked per-developer build settings (e.g. Debug signing with your
# own Apple Development certificate). Without the file this expands to nothing.
LOCAL_XCCONFIG := $(if $(wildcard Local.xcconfig),-xcconfig Local.xcconfig)

# Default target: show available commands
help:
	@echo "Transmission Remote — available make targets:"
	@echo ""
	@echo "  Development"
	@echo "    dev        Debug build, then open the app"
	@echo "    run        Open the most recent debug build (no rebuild)"
	@echo "    test       Run unit tests"
	@echo "    generate   Regenerate the Xcode project from project.yml"
	@echo "    clean      Remove DerivedData for this project"
	@echo "    screenshots   Regenerate README/docs screenshots (Docker fixture + Debug build)"
	@echo "    fixture-up    Bring up the disposable Docker Transmission fixture (port 19091)"
	@echo "    fixture-down  Tear down the fixture and wipe its scratch data"
	@echo "    fixture-test  Up, run FixtureTransmissionTests, then down (always, even on failure)"
	@echo "    rpc-matrix    Ad hoc: RPC dialect tests against pinned Transmission images (Docker)"
	@echo ""
	@echo "  Release pipeline"
	@echo "    release-quiet  Same as release, logs to build/release.log, prints progress only (for agents)"
	@echo "    release    Full pipeline: build → sign → notarize → changelog → tag → push → GitHub release → install"
	@echo "    build      Archive and export a Developer-ID-signed Release build"
	@echo "    notarize   Notarize, staple, and zip (pass VERSION=x.y.z to override)"
	@echo "    install    Copy the exported .app to /Applications"
	@echo ""
	@echo "  Override defaults with: make <target> VERSION=2026.06.23.1"

# Full release pipeline: build → sign → notarize → changelog → tag → push → GitHub release → install
release:
	scripts/release.sh

# Same pipeline, agent-friendly: full output goes to build/release.log, only the
# "==>" progress lines print, and the last 40 log lines print on failure.
release-quiet:
	@mkdir -p build
	@scripts/release.sh </dev/null >build/release.log 2>&1 \
	  && grep -E '^(==>|error:)' build/release.log \
	  || { grep -E '^(==>|error:)' build/release.log; echo '--- last 40 lines of build/release.log ---'; tail -40 build/release.log; exit 1; }

# Archive and export a Developer-ID-signed Release build
build:
	scripts/build_release.sh

# Notarize, staple, and zip (requires VERSION, e.g. make notarize VERSION=2026.06.23.1)
notarize:
	scripts/notarize.sh "$(VERSION)"

# Install the exported .app to /Applications
install:
	scripts/install_local.sh

# Run unit tests
test:
	xcodebuild $(LOCAL_XCCONFIG) -project TransmissionRemote.xcodeproj -scheme TransmissionRemote \
		-configuration Debug test

# Regenerate the Xcode project from project.yml
generate:
	xcodegen generate

# Directory the currently-configured Debug build actually lands in (avoids
# opening stale copies when multiple DerivedData/TransmissionRemote-* dirs exist)
BUILT_PRODUCTS_DIR = $(shell xcodebuild $(LOCAL_XCCONFIG) -project TransmissionRemote.xcodeproj -scheme TransmissionRemote \
	-configuration Debug -showBuildSettings 2>/dev/null | \
	awk -F'= ' '/ BUILT_PRODUCTS_DIR =/ { print $$2 }')

# Debug build, then open the app
dev: generate
	xcodebuild $(LOCAL_XCCONFIG) -project TransmissionRemote.xcodeproj -scheme TransmissionRemote \
		-configuration Debug build
	open "$(BUILT_PRODUCTS_DIR)/Transmission Remote.app"

# Open the most recent debug build without rebuilding
run:
	open "$(BUILT_PRODUCTS_DIR)/Transmission Remote.app"

# Remove DerivedData for this project
clean:
	rm -rf ~/Library/Developer/Xcode/DerivedData/TransmissionRemote-*

# Bring up the disposable Docker Transmission fixture used by FixtureTransmissionTests
fixture-up:
	scripts/fixture/up.sh

# Tear down the fixture and wipe its scratch data
fixture-down:
	scripts/fixture/down.sh

# Ad hoc: both RPC dialects against pinned Transmission images (needs Docker)
rpc-matrix:
	scripts/fixture/run-tests.sh 3.00=docker 4.0.6=docker 4.1.0=docker 4.1.2=docker 4.1.3=docker

# Up, run FixtureTransmissionTests, then down — unconditionally, even on failure
fixture-test:
	scripts/fixture/run-tests.sh

# README and docs screenshots: seed the Docker fixture with Linux distro torrents, then capture the Debug app.
screenshots:
	scripts/fixture/up.sh
	scripts/screenshots/seed.sh
	@echo "Letting the downloads progress for 90 seconds..." && sleep 90
	scripts/screenshots/capture.sh
	scripts/fixture/down.sh
