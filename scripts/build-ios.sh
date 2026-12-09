#!/usr/bin/env bash
# Builds and tests the Toish iOS app.
#
# This is the only step that cannot run on Windows or Linux: the iOS SDK,
# the simulator runtimes and `xcodebuild` ship with Xcode, which exists only
# on macOS. Everything else in this repository (the whole TermuxCore engine,
# the CLI and its 144 tests) builds and runs anywhere Swift does.
#
# Usage, on a Mac:
#   ./scripts/build-ios.sh            # build for a simulator
#   ./scripts/build-ios.sh test       # build and run the unit tests
#   ./scripts/build-ios.sh device     # build a signed archive for a device
#
# Requirements:
#   - Xcode 16 or later, with the iOS 17 SDK
#   - XcodeGen:  brew install xcodegen
set -euo pipefail

cd "$(dirname "$0")/.."

command -v xcodebuild >/dev/null || {
    echo "[error] xcodebuild not found. Install Xcode from the App Store." >&2
    exit 1
}
command -v xcodegen >/dev/null || {
    echo "[error] xcodegen not found. Run: brew install xcodegen" >&2
    exit 1
}

echo "==> Generating the Xcode project from project.yml"
xcodegen generate

# Pick a simulator that actually exists on this machine instead of assuming a
# device name, which changes with every Xcode release.
DEVICE_ID=$(xcrun simctl list devices available \
    | grep -Eo 'iPhone [0-9]+[^(]*\(([0-9A-F-]{36})\)' \
    | head -1 | grep -Eo '[0-9A-F-]{36}' || true)

if [ -z "${DEVICE_ID:-}" ]; then
    echo "[error] No available iPhone simulator. Open Xcode once and install a runtime." >&2
    exit 1
fi

echo "==> Using simulator $DEVICE_ID"

case "${1:-build}" in
    test)
        xcodebuild \
            -project Toish.xcodeproj \
            -scheme Toish \
            -destination "id=$DEVICE_ID" \
            CODE_SIGNING_ALLOWED=NO \
            test
        ;;
    device)
        # An archive needs a development team in project.yml (DEVELOPMENT_TEAM)
        # and a signed provisioning profile. Nothing here does that for you.
        xcodebuild \
            -project Toish.xcodeproj \
            -scheme Toish \
            -configuration Release \
            -destination 'generic/platform=iOS' \
            -archivePath build/Toish.xcarchive \
            archive
        echo "==> Archive written to build/Toish.xcarchive"
        ;;
    *)
        xcodebuild \
            -project Toish.xcodeproj \
            -scheme Toish \
            -destination "id=$DEVICE_ID" \
            -configuration Debug \
            CODE_SIGNING_ALLOWED=NO \
            build
        ;;
esac
