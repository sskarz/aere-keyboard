#!/bin/bash
# What the whole keyboard uses, as one table: the real AereKeyboard process in the simulator, in a new process, warmed up, after typing,
# swiping, scrolling the emoji, each ••• panel, the dictation bar, 25 times away and back, and a memory warning.
#
#   scripts/keyboard-memory.sh <simulator udid> <derivedDataPath> [--no-build] [--changes] [--languages en,fr]
#
#   --no-build         use the build already in <derivedDataPath>
#   --changes          also run the unit tests that measure single features (KeyboardMemoryTests)
#   --languages en,fr  the typing languages (English alone without it)
#
# Use your own simulator, prepared once with scripts/prepare-sim.sh <udid> <derivedDataPath> (Full Access, Aere active).
# Limits and rules: "Memory limit for a change" in docs/performance.md. Fails when a step is over them.
set -euo pipefail
cd "$(dirname "$0")/.."

USAGE="usage: scripts/keyboard-memory.sh <udid> <derivedDataPath> [--no-build] [--changes] [--languages en,fr]"
UDID="${1:?$USAGE}"
DD="${2:?$USAGE}"
shift 2
BUILD=1
CHANGES=0
LANGUAGES=en
while (( $# )); do
  case "$1" in
    --no-build) BUILD=0 ;;
    --changes) CHANGES=1 ;;
    --languages) LANGUAGES="${2:?$USAGE}"; shift ;;
    *) echo "$USAGE" >&2; exit 2 ;;
  esac
  shift
done
mkdir -p "$DD"
LOG="$DD/keyboard-memory.log"
BASE=(-project Aere.xcodeproj -scheme Aere -destination "id=$UDID" -derivedDataPath "$DD")

if (( BUILD )); then
  nice xcodebuild build-for-testing "${BASE[@]}" -jobs "${JOBS:-4}" > "$DD/keyboard-memory-build.log" 2>&1 \
    || { echo "build FAILED (log: $DD/keyboard-memory-build.log)"; exit 1; }
fi

STATUS=0
TEST_RUNNER_KEYBOARD_MEMORY=1 TEST_RUNNER_KEYBOARD_MEMORY_LANGUAGES="$LANGUAGES" xcodebuild test-without-building "${BASE[@]}" -collect-test-diagnostics never \
  -only-testing:AereKeyboardUITests/KeyboardMemoryUITests > "$LOG" 2>&1 || STATUS=1

echo "| AereKeyboard process, Debug, simulator, $LANGUAGES | at rest, MB | peak, MB |"
echo "|---|---|---|"
grep '^KBMEM | ' "$LOG" | sed 's/^KBMEM //' || { echo "no numbers (log: $LOG)"; exit 1; }
grep '^KBMEM-LIMIT ' "$LOG" | sed -E 's/KBMEM-LIMIT rest ([0-9]+) peak ([0-9]+)/| limit | \1 | \2 |/' || true
echo ""
grep '^KBMEM-RETURNS ' "$LOG" | sed 's/^KBMEM-RETURNS \(.*\)/Aere came back \1 times/' || true

if (( CHANGES )); then
  echo ""
  xcodebuild test-without-building "${BASE[@]}" -collect-test-diagnostics never -only-testing:AereKeyboardTests/KeyboardMemoryTests \
    > "$DD/keyboard-memory-changes.log" 2>&1 || true
  grep '^MEMORY ' "$DD/keyboard-memory-changes.log" || echo "no feature measures itself"
fi

if (( STATUS )); then
  echo ""
  echo "FAILED (log: $LOG)"
  grep -E ': error: ' "$LOG" | sed -E 's/^.*: error: //' | sort -u | head -20
fi
exit $STATUS
