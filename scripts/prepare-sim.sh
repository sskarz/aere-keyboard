#!/bin/bash
# Gets a fresh simulator ready for the live keyboard UI tests: clicks muted, Aere added with Full Access, and Aere
# the ACTIVE keyboard (adding it in Settings doesn't switch to it; that is what the live tests trip on).
#
#   scripts/prepare-sim.sh <udid> [derivedDataPath]
#
# Create your own simulator first (several agents share this Mac), e.g.
#   xcrun simctl create "Aere-Duo" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo com.apple.CoreSimulator.SimRuntime.iOS-27-3
# The derived data path defaults to build/prepare-sim; pass the one your tests use to reuse its build.
set -euo pipefail
cd "$(dirname "$0")/.."

UDID="${1:?usage: scripts/prepare-sim.sh <udid> [derivedDataPath]}"
DD="${2:-build/prepare-sim}"
run_test() { # <test name> [ENV=value ...]
  local name="$1"; shift
  env "$@" xcodebuild test-without-building -project Aere.xcodeproj -scheme Aere -destination "id=$UDID" \
    -derivedDataPath "$DD" -only-testing:"AereKeyboardUITests/KeyboardEndToEndTests/$name" > "$DD/$name.log" 2>&1 \
    || { echo "FAILED: $name (log: $DD/$name.log)"; exit 1; }
  echo "ok: $name"
}

echo "1. Boot and mute keyboard clicks"
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b > /dev/null
xcrun simctl spawn "$UDID" defaults write com.apple.preferences.sounds keyboard-audio -bool false

echo "2. Build (signed: the App Group needs it)"
mkdir -p "$DD"
xcodebuild build-for-testing -project Aere.xcodeproj -scheme Aere -destination "id=$UDID" \
  -derivedDataPath "$DD" > "$DD/build.log" 2>&1 || { echo "FAILED: build (log: $DD/build.log)"; exit 1; }

echo "3. Install and launch the app once, so iOS registers the keyboard extension"
xcrun simctl install "$UDID" "$DD/Build/Products/Debug-iphonesimulator/Aere.app"
xcrun simctl launch "$UDID" com.sanskarthapa.aere --skip-onboarding > /dev/null
sleep 4
xcrun simctl terminate "$UDID" com.sanskarthapa.aere 2>/dev/null || true

echo "4. Add Aere in Settings and turn on Full Access"
run_test testZZEnableAereFullAccessHelper TEST_RUNNER_AERE_ENABLE_FULL_ACCESS=1

echo "5. Make Aere the active keyboard"
run_test testZZSelectAereKeyboardHelper TEST_RUNNER_AERE_SELECT_KEYBOARD=1

echo "Ready. Run the UI tests on the unfolded iPhone Duo with TEST_RUNNER_DUO_POSTURE=open (closed: =closed);"
echo "scripts/verify.sh <duo udid> <iphone udid> runs the whole gate (iPhone, Duo closed and unfolded)."
