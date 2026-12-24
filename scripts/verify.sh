#!/usr/bin/env bash
# The gate before a change is done: the unit tests once, the UI suite on a regular iPhone and on the iPhone Duo
# closed AND unfolded (the inner display: everything on the full keyboard, the tests that touch keys again on the
# split one), and the device build.
#
#   scripts/verify.sh <duo udid> <iphone udid>        (or DUO_SIM_ID=… IPHONE_SIM_ID=… scripts/verify.sh)
#
# Use your own simulators (several agents share this Mac), each prepared once with scripts/prepare-sim.sh, e.g.
#   xcrun simctl create "Me-Duo" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo com.apple.CoreSimulator.SimRuntime.iOS-27-3
#   xcrun simctl create "Me-17Pro" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-3
#   scripts/prepare-sim.sh <udid> build/verify     (for each)
# ONLY=unfolded|closed|iphone|unit runs one step (the build always runs); JOBS=8 builds with more than 4 jobs. One
# simulator runs at a time and the other is shut down. Logs and results: build/verify/logs.
set -uo pipefail
cd "$(dirname "$0")/.."

DUO="${1:-${DUO_SIM_ID:-}}"
IPHONE="${2:-${IPHONE_SIM_ID:-}}"
if [[ -z "$DUO" || -z "$IPHONE" ]]; then
  sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//' >&2
  exit 2
fi
DD="${DERIVED_DATA:-build/verify}"
LOGS="$DD/logs"
mkdir -p "$LOGS"
ONLY="${ONLY:-}"
JOBS="${JOBS:-4}"
FAILED=()

want() { [[ -z "$ONLY" || "$ONLY" == "$1" ]]; }

# run <label> <udid> [ENV=value ...] -- <xcodebuild test-without-building args>
run_tests() {
  local label="$1" udid="$2"; shift 2
  local envs=()
  while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
  shift
  echo "==> $label"
  rm -rf "$LOGS/$label.xcresult"
  if env ${envs[@]+"${envs[@]}"} xcodebuild test-without-building -project Aere.xcodeproj -scheme Aere \
      -destination "id=$udid" -derivedDataPath "$DD" -test-timeouts-enabled YES \
      -default-test-execution-time-allowance 120 -collect-test-diagnostics never -resultBundlePath "$LOGS/$label.xcresult" "$@" \
      > "$LOGS/$label.log" 2>&1; then
    echo "    ok: $(grep -E 'Executed [0-9]+ tests?' "$LOGS/$label.log" | tail -1 | sed 's/^[[:space:]]*//')"
  else
    FAILED+=("$label")
    echo "    FAILED: $(grep -E 'Executed [0-9]+ tests?' "$LOGS/$label.log" | tail -1 | sed 's/^[[:space:]]*//') (log: $LOGS/$label.log)"
    grep -E ': error: ' "$LOGS/$label.log" | sed 's#^.*/AereKeyboard[A-Za-z]*Tests/##' | sort -u | head -15 | sed 's/^/      /'
  fi
}

# The fake dictation session (Debug builds) that the dictation bar test needs, set in the App Group from here.
group_prefs() {
  echo "$(xcrun simctl get_app_container "$1" com.sanskarthapa.aere group.com.sanskarthapa.aere)/Library/Preferences/group.com.sanskarthapa.aere"
}
fake_dictation() { # <udid> on|off
  local prefs; prefs="$(group_prefs "$1")"
  if [[ "$2" == on ]]; then
    xcrun simctl spawn "$1" defaults write "$prefs" debug.syntheticDictationStyle -string scribble
    xcrun simctl spawn "$1" defaults write "$prefs" debug.syntheticCaption -string "the scribble note across the whole keyboard"
    xcrun simctl spawn "$1" defaults write "$prefs" debug.syntheticInsertCaption -bool true # ✓ inserts the caption (MyWordsUITests)
  else
    xcrun simctl spawn "$1" defaults delete "$prefs" debug.syntheticDictationStyle 2>/dev/null || true
    xcrun simctl spawn "$1" defaults delete "$prefs" debug.syntheticCaption 2>/dev/null || true
    xcrun simctl spawn "$1" defaults delete "$prefs" debug.syntheticInsertCaption 2>/dev/null || true
  fi
}
# Split Keyboard for both orientations of the unfolded display; off = never set, the old single setting included (the
# keyboard opens full).
split_keys() { # <udid> on|off
  local prefs key; prefs="$(group_prefs "$1")"
  xcrun simctl spawn "$1" defaults delete "$prefs" keyboard.splitKeyboardEnabled 2>/dev/null || true
  for key in keyboard.splitKeyboardLandscape keyboard.splitKeyboardPortrait; do
    if [[ "$2" == on ]]; then
      xcrun simctl spawn "$1" defaults write "$prefs" "$key" -bool true
    else
      xcrun simctl spawn "$1" defaults delete "$prefs" "$key" 2>/dev/null || true
    fi
  done
}
trap 'split_keys "$DUO" off 2>/dev/null; fake_dictation "$DUO" off 2>/dev/null; fake_dictation "$IPHONE" off 2>/dev/null' EXIT

# One simulator at a time, and none beside a build: the Mac is shared.
use_sim() { # <udid>, or nothing for none
  local udid
  for udid in "$DUO" "$IPHONE"; do
    [[ "$udid" == "${1:-}" ]] || xcrun simctl shutdown "$udid" 2>/dev/null || true
  done
  [[ -n "${1:-}" ]] || return 0
  xcrun simctl boot "$1" 2>/dev/null || true
  xcrun simctl bootstatus "$1" -b > /dev/null
  xcrun simctl spawn "$1" defaults write com.apple.preferences.sounds keyboard-audio -bool false
}

use_sim
echo "==> Build for testing (signed: the App Group needs it)"
if ! nice xcodebuild build-for-testing -project Aere.xcodeproj -scheme Aere -destination "id=$DUO" -derivedDataPath "$DD" -jobs "$JOBS" \
    > "$LOGS/build.log" 2>&1; then
  echo "    FAILED (log: $LOGS/build.log)"; grep -E 'error:' "$LOGS/build.log" | sort -u | head; exit 1
fi

DICTATION_TEST="-only-testing:AereKeyboardUITests/DuoUnfoldedKeyboardTests/testDictationBarSpansTheFullWidth"
WORDS_TEST="-only-testing:AereKeyboardUITests/MyWordsUITests/testAFixMadeTwiceIsAppliedToTheNextDictation"
# The tests that type on, or measure, the live keys.
SPLIT_TESTS=()
for name in DuoUnfoldedKeyboardTests KeyboardHeightConsistencyTests KeyLookUITests KeysUITests TypingLanguagesUITests \
    KeyboardEndToEndTests/testLiveKeyboardSpacebarAutocorrectsInTestField \
    KeyboardEndToEndTests/testLiveKeyboardBackspaceDeletesWithoutTypingM \
    KeyboardEndToEndTests/testLiveTrackpadMovesTheCursorBetweenLines \
    KeyboardEndToEndTests/testLiveKeyboardTapsInGapsBetweenKeysAreNeverDropped \
    KeyboardEndToEndTests/testLiveKeyboardRedrawsAfterDismissAndReshow \
    KeyboardEndToEndTests/testLiveKeyboardFixesSeveralTyposInARow; do
  SPLIT_TESTS+=("-only-testing:AereKeyboardUITests/$name")
done
if want unfolded || want closed; then
  use_sim "$DUO"
  split_keys "$DUO" off # whatever earlier runs left
fi
for posture in open closed; do
  label=$([[ $posture == open ]] && echo unfolded || echo closed)
  want "$label" || continue
  layout=(TEST_RUNNER_DUO_POSTURE=$posture TEST_RUNNER_DUO_LAYOUT=full)
  run_tests "ui-duo-$label" "$DUO" "${layout[@]}" -- -only-testing:AereKeyboardUITests
  fake_dictation "$DUO" on
  run_tests "ui-duo-$label-dictation-bar" "$DUO" "${layout[@]}" -- "$DICTATION_TEST" "$WORDS_TEST"
  fake_dictation "$DUO" off
  if [[ $posture == open ]]; then
    layout=(TEST_RUNNER_DUO_POSTURE=open TEST_RUNNER_DUO_LAYOUT=split)
    split_keys "$DUO" on
    run_tests "ui-duo-unfolded-split" "$DUO" "${layout[@]}" -- "${SPLIT_TESTS[@]}"
    fake_dictation "$DUO" on
    run_tests "ui-duo-unfolded-split-dictation-bar" "$DUO" "${layout[@]}" -- "$DICTATION_TEST"
    fake_dictation "$DUO" off
    split_keys "$DUO" off
  fi
done
if want iphone || want unit; then use_sim "$IPHONE"; fi
if want iphone; then
  run_tests ui-iphone "$IPHONE" -- -only-testing:AereKeyboardUITests
fi
if want unit; then
  run_tests unit "$IPHONE" -- -only-testing:AereKeyboardTests
fi

echo "==> Device (iphoneos) build"
use_sim
if nice xcodebuild build -project Aere.xcodeproj -scheme Aere -configuration Debug -sdk iphoneos -jobs "$JOBS" \
    -destination 'generic/platform=iOS' -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO > "$LOGS/device-build.log" 2>&1; then
  echo "    ok"
else
  FAILED+=(device-build); echo "    FAILED (log: $LOGS/device-build.log)"
fi

echo ""
if (( ${#FAILED[@]} )); then
  echo "FAILED: ${FAILED[*]}"
  exit 1
fi
echo "ALL CHECKS PASSED (unit tests, UI tests on the iPhone and the iPhone Duo closed + unfolded, device build)."
