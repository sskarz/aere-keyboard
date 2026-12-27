#!/usr/bin/env bash
# Builds bench/ (the keyboard's own decoder as a command-line tool, optimised) and runs it. Everything after the two files is
# passed on; see bench/main.swift.
#
#   tools/train_swipe/bench.sh ~/aere-swipe-data/replay/test-slice.json [--network <Swipe.kbswipe>] [options]
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="${SWIPE_BENCH_DIR:-$HOME/aere-swipe-data/bench}"
mkdir -p "$OUT"
SOURCES=(tools/train_swipe/bench/main.swift tools/train_swipe/bench/AppGroupConfig.swift
         AereKeyboard/SwipeDecoder.swift AereKeyboard/SwipePlane.swift AereKeyboard/SwipeNetwork.swift AereKeyboard/SwipeWords.swift
         AereKeyboard/LanguageModel.swift AereKeyboard/LanguageFolding.swift Shared/KeyboardLanguages.swift)
if [[ ! -x "$OUT/bench" ]] || [[ -n "$(find "${SOURCES[@]}" -newer "$OUT/bench")" ]]; then
  xcrun swiftc -O -swift-version 5 "${SOURCES[@]}" -o "$OUT/bench"
fi
exec "$OUT/bench" AereKeyboard/Resources/en_US.kbdict "$@"
