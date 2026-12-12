# Aere vs Hex on the same recordings

Hex (anomalyco/hex, MIT) replays recorded fingers in a unit grid (`ios/HEXMobileTests/TypingReplayTests.swift` header:
x 0...1 from q's left edge to p's right edge, y 0...1 over the three letter rows, y above 1 the space bar). These pieces
put one recording through both keyboards and score both with one script. Results: `docs/benchmarks/2026-12-11-hex-head-to-head.md`.

Setup once: clone Hex, `brew install xcodegen`, `xcodebuild -downloadComponent MetalToolchain`, then `xcodegen generate` in `ios/`.

| Direction | Recording | Aere | Hex |
| --- | --- | --- | --- |
| Aere's held-out thumb taps | `TAP_EXPORT=<dir>` with `AereKeyboardTests/TypingReplayTests/testExportCommonTapRecording` writes `taps.json` and `aere-typed.json` | (same test) | `TEST_RUNNER_HEX_TAP_REPLAY=<dir>/taps.json TEST_RUNNER_HEX_REPLAY_OUT=<dir>/hex-typed.json`, `-only-testing:HEXMobileTests/TypingReplayTests` |
| Aere's held-out thumb swipes | `SWIPE_EXPORT=<file>` with `SwipeReplayTests/testExportCommonSwipeRecording` | prints `SWIPE-COMMON` | `TEST_RUNNER_HEX_SWIPE_REPLAY=<file>` |
| Hex's own typo and clean-word cases | `gen_cases.py <Hex AutocorrectBenchmarkTests.swift> hex-cases.json` | `TAP_REPLAY=hex-cases.json TAP_REPLAY_OUT=out.json` with `TypingReplayTests/testReplaysAHexTapRecording` | Hex's own `HEX-BENCH-TAP` line |
| Hex's noisy sentences | apply `hex-dump-taps.patch` to Hex's benchmark, run with `TEST_RUNNER_HEX_DUMP_DIR=<dir>` | `testReplaysAHexTapRecording` on `hex-taps.json` | `hex-own-typed.json` |

`score.py` (run in the folder with `aere-typed.json` / `hex-typed.json`) prints word-error rate, sentences exact and
positional accuracy, letters only, lowercased. Prefix xcodebuild environment variables with `TEST_RUNNER_`.
