# Typing on real human input: Aere vs Hex vs Apple's keyboard (2026-12-13)

Earlier comparisons used Aere's own synthetic finger model, which favours Aere. This one replays **recorded human touches from
public datasets** through each keyboard and scores them with one script. Everything ran on iOS 27.3 simulators (iPhone Duo
layout) on the Mac mini; nothing needed a device.

## Taps: Vertanen & Kristensson "Noisy Typing" (CC BY 4.0)

- **Data:** `vt_exp2` test, space condition: 24 people typing Enron-mobile email sentences on a Nexus 4 portrait keyboard
  (real touch-down coordinates). `tools/typing-bench/vertanen_to_taps.py` maps each tap onto the unit grid the earlier Hex
  head-to-head used (q's left edge to p's right edge, three letter rows, space bar below). 330 sentences / 2,128 words / 10,195 taps.
  150 sentences with backspace taps were dropped (they need a delete replay), so the set favours cleaner typists. A final space tap is added
  (the study's sentences end without one). A tap between row 3 and the space bar goes to the nearer of the two.
- **Replay:** Aere: `TypingReplayTests/testReplaysAHexTapRecording`. Hex 3acd4fb: its own `TypingReplayTests` (`HEX_TAP_REPLAY`).
  Apple: `AereKeyboardUITests/AppleKeyboardTapReplayUITests`, which injects each tap with XCUITest at the same relative spot on Apple's
  keyboard (key frames read from its accessibility tree), in a simulator where Aere isn't enabled. Scorer: `tools/hex-head-to-head/score.py`
  (letters only, lowercase, word-level edit distance).

| Keyboard | WER | Sentences exact |
|---|---|---|
| **Aere** | **5.17%** | 79.1% |
| Apple (iOS 27.3) | 6.02% | 76.4% |
| Hex | 13.11% | 57.0% |
| Raw nearest key, no autocorrect | 19.31% | — |

Bootstrap over sentences (95% CI of the WER difference, points): Apple minus Aere -0.3 to +2.1, so **Aere and Apple are not
distinguishable on this set**. Hex minus Aere +6.0 to +10.0, Hex minus Apple +5.3 to +9.0: **Hex is clearly worse on real taps**.

Caveats: one dataset, one phone model's keyboard geometry (mapped onto each keyboard's own key grid), sentences typed without
a backspace, and a first version of the conversion treated taps in the gap under row 3 as spaces, which made every keyboard look worse
(Aere 11.0%, Hex 17.3%); that is fixed here and is a reminder that the mapping matters. Apple's run injects taps with XCUITest
(about 0.4 s apart), not fingers.

## Swipes: FUTO swipe dataset (MIT), Hex's own evaluation slice

5,000 real swipes from the `test` split, prepared by Hex's `ios/scripts/eval-futo-swipes.py` and read by Hex's
`SwipeHumanEvalTests` and by Aere's new `SwipeReplayTests/testFutoRealHumanSwipes` with the same unit-grid mapping and the
previous word as context (Aere's second word of context isn't in that file).

| Keyboard | Top-1 | Top-3 | Decode p50 / p95 (Debug simulator build) |
|---|---|---|---|
| **Hex** | **90.84%** | **96.48%** | 6.7 / 18.6 ms |
| Aere | 85.96% | 92.26% | **2.0 / 5.5 ms** |

**Hex wins on real swipes** by about 5 points. Our earlier synthetic result (Aere 97.99% vs Hex 90.9% on Aere's own recording) was
the home-field effect. Caveats: Hex's project built this slice and may have tuned on this dataset's other splits; Apple isn't
included (injecting curved swipes into its keyboard isn't practical); times are Debug builds on one simulator.

## Not done

- **Next-word suggestions** (top-3, keystroke savings) on held-out mobile emails: the Aere test (`PredictionReplayTests/testPredictionFromFile`) is
  written and a 538-sentence file was built from the same dataset's references, but it hasn't been run, and reading Apple's and Hex's
  suggestion bars needs more harness work. Key and suggestion latency: see the existing `PerformanceBenchmarks`.
- **In-keyboard dictation across keyboards:** can't run in the simulator (Apple's speech models are unavailable there); dropped by request.
- Apple's keyboard was run once (330 sentences, about 75 minutes); no repeat.

Reproduce: `tools/typing-bench/README.md`.
