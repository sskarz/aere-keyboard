# Keyboard performance

How Keyfold is measured, the current numbers, and what was optimized (2026-11-21).

## How to measure

- **Benchmarks:** `AereKeyboardTests/PerformanceBenchmarks.swift`. Run them on their own with
  `xcodebuild test … -only-testing:AereKeyboardTests/PerformanceBenchmarks`.
  - Each benchmark prints `PERF <name> median=… p95=…` and appends the line to `perf-results.txt` in the test
    tmp dir.
  - Each one also asserts a generous median budget, so a large regression fails `verify.sh`.
- **On a device:** the keyboard emits `os_signpost` intervals (subsystem `com.sanskarthapa.aere`,
  category `Performance`; see `AereKeyboard/KeyboardSignpost.swift`).
  - The intervals are `Launch`, `Keystroke`, `Suggestions`, `SwipeDecode`, `PageSwitch`, `EmojiOpen`,
    `WebViewSetup`, `DictationStart` (mic press to first audio), `FirstPartial`, `Transcribe` (✓ to final
    transcript, including the page stop) and `Cleanup`.
  - Each dictation start also logs a `Capture timeline` line to the App Group log (web view, page, getUserMedia and
    first-chunk times relative to the mic press), and each analyzer warm-up logs `SpeechAnalyzer prewarmed in N ms`.
  - Profile the host app with Instruments' os_signpost / Points of Interest.
- **Without Instruments:** `KeyboardPerfStats` keeps the last 256 samples per interval.
  - Every time the keyboard hides, it writes one `[Perf]` line to the App Group log: p50/p95/max per
    interval, plus footprint, peak and headroom.
  - Read it in the app's Developer menu (long-press Version).
- **Memory:** `footprint <pid>` on the simulator's `AereKeyboard` process.
  - Add `--sample 0.5` to record a timeline while you type, swipe and scroll emoji.
  - The simulator has no jetsam limit, so read `os_proc_available_memory()` from the `[Perf]` line on a device.

## Memory limit for a change

iOS gives a keyboard far less memory than an app: 77 MB on an iPhone 12 Pro Max, about 177 MB on an iPhone 16 or 17 Pro
(measured; other models aren't). Over that it ends the keyboard at once and shows Apple's. The limits are in
`KeyboardMemoryBudget` (`Shared/ProcessMemory.swift`):

| | At rest | Peak |
|---|---|---|
| The whole keyboard, without the speech model | 60 MB | 65 MB |
| What one change adds | 1 MB | 4 MB |

The keyboard itself uses up to 55 MB at rest and 58 MB at its highest in the simulator (the table's Debug build). The limits
leave 12 MB below 77 MB at the peak, because megabytes in the simulator aren't exactly an iPhone's.

A change also:
- loads nothing before the first frame;
- gives back what it loaded at a memory warning and when the keyboard hides.

To measure one change, add a test. It prints a `MEMORY` line and fails over the limit:

```swift
extension KeyboardMemoryTests {
    func testMemoryMyPanel() async throws {
        try await KeyboardMemoryMeter.measure("my panel", warmUp: { /* what is there anyway */ },
                                              giveBack: { /* memory warning or hide */ }) {
            // open it, use it, close it
        }
    }
}
```

To measure the whole keyboard, use a simulator of your own, prepared with `scripts/prepare-sim.sh`:

```bash
scripts/keyboard-memory.sh <udid> <derivedDataPath> --changes
```

It prints one table for the real `AereKeyboard` process: warmed up, typing, swiping, emoji, each ••• panel, dictation, 25 times
away and back, and a memory warning. `--languages en,fr` measures it with two typing languages. A new ••• panel gets a line in `KeyboardMemoryUITests`. The simulator has no limit and
runs Core ML differently, so the speech model and the Neural Engine can only be measured on an iPhone.

What the footprint is made of (iPhone 17 Pro simulator, iOS 27.3, Debug build, December 2026):

- About 37 MB once warm, 45–46 MB after typing and swiping, 50–57 MB after emoji, panels and a dictation.
- **The hidden page that records** is the largest optional part. About 8 MB arrive in one step some time after it was made, at a
  different moment in every run. Without the page the same typing and swiping stays at 33 MB. Closing it gives back next to
  nothing, so it isn't made ahead of the first dictation when less than 48 MB is free (`KeyboardMemoryGuard.captureHeadroom`), as
  in a keyboard with a 77 MB limit. That dictation then waits for the page to load.
- **Leaving emoji doesn't give everything back:** the keyboard stays 2–6 MB higher. The hidden emoji view is 0.5 MB of that.
- **A memory warning gives back 3.5–4 MB:** 2.2 MB the swipe network, 1.3 MB the next-word model. What stays is about 18 MB of
  memory without a label (probably the system frameworks' own), about 22 MB of live objects and 5 MB of freed heap.

## Numbers (iPhone Duo simulator, Debug build, M-series Mac)

| Path | Before | After |
|---|---|---|
| Keyboard `viewDidLoad` + first layout | 10.0 ms | **3.1–3.6 ms** (capture WKWebView deferred until after first frame) |
| Suggestions appear after a keystroke | 85 ms coalesce + compute | **16 ms** coalesce + compute (compute p50 0.02 ms, p95 ~1 ms) |
| Swipe decode (off main) | p50 3.5 ms, p95 19.7 ms | **p50 2.1 ms, p95 10.3 ms** (no per-candidate String, bounded top-K with exact pruning) |
| Emoji catalog parse | 15.6 ms on main at first open | prewarmed on a background queue after appear |
| Keyboard footprint, idle (then; for now, see above) | 23 MB | 23 MB |
| Peak footprint while scrolling all emoji | 36 MB | **~27 MB** (glyph cache 12 MB → 6 MB) |
| Footprint after leaving emoji (then) | 27 MB | 23 MB (hidden emoji view released on disappear / memory warning) |
| Key-down haptic / click | touch-down | touch-down (unchanged) |
| Per-keystroke view-model work | p50 0.002 ms | unchanged |
| `nextLetterPrior` + `wordEnd` per tap | 0.008 ms | unchanged |
| Autocorrect on space | 0.02 ms | unchanged |
| 123 / ABC page switch (key rebuild) | 2.1 ms | unchanged (well under one 120 Hz frame) |
| Language model open (mmap) | 0.07 ms | unchanged |

## Audit (Nov 2026)

A second pass, after smart chips, privacy mode, the Hex-style autocorrect changes, space-bar edge taps,
learned touch offsets and the personal language model landed. Same setup as above (iPhone Duo simulator,
Debug build). New benchmarks for these paths are in `PerformanceBenchmarks.swift` (the "Features added after
the first perf pass" section).

| Hot path | Budget (median) | Before | After |
|---|---|---|---|
| Space tap, end to end, full personal model (4,000 pairs), off-main work given time to finish | 4 ms | 1.00 ms, **p95 5.25 ms** | 0.84 ms, **p95 1.48 ms** |
| Space tap, same, nothing allowed to run off main first (worst case) | 4 ms | 1.13 ms, p95 5.25 ms | unchanged (same path) |
| Between-word suggestions after a space, full personal model | 4 ms | 0.079 ms | **0.022 ms** |
| `PersonalLanguage.frequentNext`, 4,000 pairs | 2 ms | 0.058 ms | **< 0.001 ms** |
| Personal model save every 20 changes while typing (main thread) | 15 ms | 1.54 ms (68 KB JSON) | **0.002 ms** (encoded on a background queue) |
| Personal model save on hide | 15 ms | 1.54 ms | 1.60 ms (unchanged, still synchronous) |
| Personal model load (once per process, at launch) | 15 ms | 1.69 ms | 1.85 ms (unchanged; noise) |
| First next-word lookup per process (builds the pair index) | — | — | +1.8 ms once (Debug), not at launch |
| Letter tap through the grid, learned offsets on | 1 ms | 0.065 ms | **0.042 ms** |
| Letter tap through the grid, nothing learned | 1 ms | 0.052 ms | **0.026 ms** |
| Tap on the space bar's top edge | 1 ms | 0.042 ms | 0.033 ms |
| Smart-chip decoration per suggestion refresh | 1 ms | 0.011 ms (0.039 ms with 600 chars before the cursor) | unchanged |
| App Group setting read | — | 1.1 µs | 0.47 µs |
| `UIPasteboard.changeCount` check per `textDidChange` | 2 ms | 0.002 ms | unchanged |
| Keyboard `viewDidLoad` + first layout | 120 ms | 3.5–4.2 ms | 3.6–4.0 ms |
| Typing replay, held-out set | WER < 13% | 12.35%, 56 false corrections | **identical** (12.35%, 56) |
| Swipe decode, `SwipeReplayTests` held-out swipes (Hex-style decoder, see docs/research/swipe-typing.md) | p95 < 40 ms (gate) | p50 1.69 ms, p95 12.7 ms; top-1 87.5% | p50 1.71 ms, **p95 5.6 ms**; **top-1 95.1%**, top-3 99.2% |
| Swipe decode, `testPerfSwipeDecode` (8 long words on exact key-centre paths) | 40 ms | p50 2.2 ms, p95 10.6 ms | p50 4.5 ms, **p95 6.6 ms** (more candidate keys and words per swipe; transient arrays only, no resident memory) |

**Slide to Type since 2026-12-24** (`SwipePlane`, `SwipeNetwork`; design and accuracy in `docs/research/swipe-typing.md`):

- 5,000 recorded test swipes, optimised build on the Mac mini: decode p50 0.56 ms, p95 1.41 ms. Real-swipe numbers always come from
  this recorded slice (`tools/train_swipe/bench.sh`), not from the synthetic finger in `SwipeReplayTests`. Not timed on an iPhone yet.
- Debug build in the simulator, synthetic finger: p50 4.5–5.2 ms, p95 14.8–19.1 ms by layout.
- The bundled common names (`SwipeWords.swift`, 179 KB, mapped) add 7 to 12% to the median decode on the Mac mini, 5% to p95. A
  person's own words take about 13 bytes each.
- `SwipePlane` flattens a split keyboard's swipe first; on one-piece keyboards it passes the swipe through.
- The network's weights take about 2.3 MB (a fresh keyboard process in the simulator: 30.0 MB with, 27.6 MB without). They load off the main thread after the keyboard appears, only with 40 MB free, never
  while dictating, and go at a memory warning. Each refusal logs the free memory (`[Swipe]`), and the `[Perf]` line has its state.

Everything else in the table above was re-measured and is unchanged: suggestions per keystroke p50 0.03 ms,
p95 ~1 ms; swipe decode p50 2.0 ms, p95 9.8 ms; autocorrect decision 0.02 ms; page switch 2.1 ms; emoji
catalog parse 15 ms off main; LM open 0.03 ms.

What changed:

- **Retroactive check on space** (`TextPredictionEngine.retroactiveCorrection`). This was the one real
  hot spot: on every space it ran a trie search for the *previous* word on the main thread (about 1 ms
  median and 6 ms p95 on the simulator, so likely a dropped frame on a device). That search only depends on
  the previous word, its taps and its context, which are all known as soon as that word is committed. So the
  space now starts it on a background queue (`prefetchRetroactiveCandidates`). The next space uses the result
  only if its inputs match exactly. Otherwise it runs the search itself, as before. Corrections are therefore
  identical, and the replay numbers don't move.
- **Personal word pairs.** These are now indexed by previous word, so a lookup no longer filters and sorts all
  4,000 pairs on every space. The index is built on first use, not at launch. Saves made while typing encode
  the JSON on a serial background queue. Saves on hide and on reset still run synchronously and in order.
- **`AppGroupConfig.defaults`** is created once per process. Before, every settings read built a new
  `UserDefaults(suiteName:)`. A letter tap with learned offsets made about 80 such reads (one per letter key,
  several times), and each suggestion refresh made about 6.
- **Touch model.** The per-touch check is now `hasLearnedKeys` (stops at the first learned key) instead of
  `learnedKeyCount > 0` (which built an array). `offset()` looks at the stats before it reads the setting.

Checked, and fine as is:

- Smart chips: the regexes are compiled on each call, but the whole decoration costs about 0.01 ms.
- `FieldRole.classify`, and the clipboard check on `textDidChange`.
- `EmojiSuggester`: built once, after the catalog's background prewarm.
- `notePair` pruning: this sorts 4,000 entries, but only once every 2,000 new pairs.
- `TouchModelStore` saves: under 10 KB, every 25 labelled taps.
- Speech: `OnDeviceSpeechRuntime.prepare()` is async and out of process. Speech backends and
  `LanguageModelSession` are created only when dictation starts or finishes.

Not measurable in the simulator:

- Real-device latency (expect 1–3× the numbers above).
- Jetsam headroom. The `[Perf]` line has `os_proc_available_memory()`.
- Launch time in a cold extension process. `PersonalLanguage.shared` adds its load time to the first
  `viewDidLoad` of a process: about 1.8 ms in Debug with a full model.

## Dictation speed (Nov 2026)

See `docs/research/dictation-speed.md`. Measured on an M4 Pro Mac with the real Speech and FoundationModels
frameworks (the simulator can't run `SpeechTranscriber`):

| Path | Before | After |
|---|---|---|
| ✓ → final transcript, SpeechAnalyzer streaming (3.5–15 s clips) | 35–180 ms; first dictation in a process 117–138 ms | 37–182 ms; first in a process 46 ms (analyzer prewarmed) |
| Remove Fillers cleanup, clean transcript (default setting) | 0.62–1.25 s (cap 4 s) | 0.3–2 ms (model skipped) |
| Remove Fillers cleanup, transcript with fillers / repeats | 0.58–0.83 s | unchanged |
| Classic recognizer finalize | always 450 ms | until the final result, at most 450 ms |
| ✓ → text inserted, clean dictation | ~0.7–1.4 s | ~0.04–0.19 s |

**Live text (2026-11-22).** See §7 of `docs/research/dictation-speed.md`. Speech numbers are from the same Mac harness
(3.7 / 8.1 / 15.6 s clips, 3 runs each); bar numbers are from the iPhone Duo simulator.

| Path | Before | After |
|---|---|---|
| Spoken word → on the note, p50 (recognizer) | 653–811 ms | **322–532 ms** (DictationTranscriber live companion) |
| Spoken word → on the note, p90 | 1.07–1.14 s | **0.53–0.65 s** |
| Live text cadence | a burst of 4–6 words about every 0.94 s | about one word every 0.25 s |
| A burst on the note | popped in all at once | written on from the pen within 0.16 s (starts on the next frame) |
| ✓ → final transcript, final text | 21–117 ms | 62–116 ms, same text (SpeechTranscriber still finalizes) |
| Partial → bar, main thread, steady state | 0.72 ms | 1.4 ms (+ ~10 write-on frames per update) |
| Partial → bar, first caption | 1.4 ms | 4.3 ms |
| Keyboard process footprint after prewarm / after a dictation | 4.0 / 8.6 MB (Mac harness) | 4.1 / 8.9 MB |

## Haptics on Core Haptics (2026-11-29, `fix/haptics-fast-typing`)

Why and how: `docs/research/keyboard-haptics.md`. `testPerfHapticsPerTap`, iPhone 18 Pro simulator (iOS 27.3), Debug,
bf61bed and the branch on one simulator, 3 rounds each, the range of the medians. The simulator has no haptics, so it
keeps UIKit's generators (the first three rows, the same code on both); the Core Haptics rows time the device path on a
real serial queue with a no-op engine (the main thread's whole cost: the play is only enqueued).

| | bf61bed | branch |
|---|---|---|
| `grid.tapDownUp(haptics)` (UIKit) | 0.094–0.248 ms | 0.140–0.252 ms |
| `feedback.keyTap` (UIKit) | 0.029–0.030 ms | 0.027–0.034 ms |
| `feedback.selectionTick` (UIKit) | 0.103–0.144 ms | 0.108–0.113 ms |
| `grid.tapDownUp(coreHaptics)` | — | 0.252–0.283 ms |
| `feedback.keyTap(coreHaptics)` | — | 0.015–0.016 ms |
| `feedback.selectionTick(coreHaptics)` | — | 0.015 ms |

Not measurable here: Core Haptics' own latency from enqueue to the Taptic Engine, and the engine's memory on a device.

## Dictation start (2026-11-29)

The question: "the speech model takes longer to get ready; I can't start talking as soon as I press the mic."

**What decides when the first words are kept.** Audio is kept from the moment WebKit's capture runs: the page's
getUserMedia, then its `AudioContext`. Everything after that is buffered: SpeechAnalyzer's input stream holds audio until
the analyzer starts, and Parakeet's copy starts with the first chunk, so a slow recognizer or model delays the caption,
not the words. Before the capture runs, three things can hold it:

- **The capture page.** It is made 0.35 s after `viewDidAppear` and released at every hide. A press before it has
  loaded waits for it: 300–650 ms in the simulator (`WebViewSetup` → "Hidden WKWebView ready").
  Until its first audio the dictation line is pale and still (`WaitingForSound`), because what is said then is lost.
- **The keyboard's main thread.** getUserMedia asks the keyboard for the microphone (`requestMediaCapturePermissionFor`)
  on the main thread, so it waits until the press's turn and the redraw of the bar are done. Measured: the question
  arrives exactly when the main queue is next free.
- **WebKit's GPU process**, which opens the microphone. The simulator's test host has no microphone, so this is device
  only: read the `Capture timeline` line.

**What changed in Hex parity.** The press's own work grew from 1.1 ms (3ad7c31) to 4.0–4.5 ms (main, ba37102), view
model alone, simulator. The largest part is the text field's words (58c296b, about 2 ms per press, 1,500 characters
before the cursor), then App Group log lines (about 0.5 ms each, several per press), the audio-route query (85ed7d7,
off the main thread but at every press and appearance, and unused since 4ef9335), and the haptics rearm (5efb014,
under 0.1 ms in the simulator). Microphone Automatic and Voice Isolation off ask getUserMedia for exactly the
constraints from before (no device listing, no second getUserMedia). Parakeet loads off the main thread after the
keyboard appears and is never on the press path.

**What changed now** (`perf/dictation-start`):

| Change | File |
|---|---|
| The press asks the page for the microphone first, before the field's words, the recognizer, the haptic and the bar | `WebViewDictationEngine.requestMicrophone`, `KeyboardViewModel.startDictation` |
| No audio-route query at a press or an appearance (`CaptureRoute` removed) | `HeldDictationRecovery.swift` |
| App Group log lines are written on a serial queue, not on the caller's thread | `AppGroupConfig.appendLog` |
| Field words ask the dictionary only about words that can be terms, once per word; the same words (1,526-text comparison with the original) | `FieldVocabulary.extract`, `termShape` |
| The voice hook reads the document identifier without the getter that traps without a host connection | `KeyboardViewController.wireVoiceCallbacks` |

iPhone 18 Pro simulator (iOS 27.3), Debug, `DictationStartBenchmarks`, main and the branch alternated on one simulator,
the range of the rounds' medians (4 rounds of 15 presses for the first three rows, 3 rounds for the rest):

| Benchmark | main (ba37102) | branch |
|---|---|---|
| Press → WebKit asks for the microphone, whole keyboard controller | 15.8–19.1 ms | **12.2–15.3 ms** |
| The press's main-thread turn, whole controller | 13.3–13.8 ms | **8.9–10.2 ms** |
| `micPressBegan`, view model alone | 4.0–4.5 ms | **2.3–2.4 ms** |
| `appendLog`, on the caller | 0.55–0.62 ms | **0.001 ms** |
| `FieldVocabulary.extract`, 1,500 characters of chat / of names | 1.86–1.96 / 2.02–2.11 ms | **1.56–1.66 / 1.25–1.37 ms** |
| Recognizer creation at the press (`makeBackend`, 0 / 100 strings) | 0.08–0.09 / 0.16–0.18 ms | 0.10–0.12 / 0.14–0.18 ms (noise) |

**Not measurable in the simulator:** getUserMedia and the `AudioContext` start in WebKit's GPU process, Apple's model
load and `setContext`, the haptic engine, and contention with a Parakeet load. On a device, read the App Group log:
`Capture timeline: first audio +N ms after mic press (… start +…, getUserMedia N ms …)` ("start" is now about 0 ms),
`SpeechAnalyzer prewarmed in N ms` and `Parakeet loaded … (cold|warm)`.

## Parakeet download and review of 4578718..e0f6f0b (Nov 2026)

Reviewed through e0f6f0b (2026-11-23); see the newer review below.

**Joining and hashing the model.** `ParakeetDownloadLayout.join` and `.sha256` read the file in 4 MB chunks, but
`FileHandle.read(upToCount:)` returns an autoreleased buffer, and both loops run inside one block on the download's
file queue. So every chunk stayed in memory until the block ended: the app held the whole 445 MB encoder while joining
it and a second copy while hashing it. Each chunk now gets its own autorelease pool. Same output, same speed.

| Path | Before | After |
|---|---|---|
| Join + SHA-256 of a 424 MB file on a serial utility queue (Mac, same loops) | footprint peak **854 MB** | **8.3 MB** |
| `assembleReady` of a 64 MB file in 16 MB pieces (`testJoiningAndHashingABigFileKeepsMemoryFlat`, simulator) | footprint +**128.6 MB** | **+0.0 MB** |
| Join, then hash, of the 424 MB file (Mac) | 0.24 s + 0.20 s | 0.12 s + 0.17 s |

**Benchmarks, baseline 4578718 vs e0f6f0b**, three runs each on the same iPhone Duo simulator (iOS 27.3), same Mac,
one after the other (medians, range over runs):

| Benchmark | 4578718 | e0f6f0b |
|---|---|---|
| `controller.loadView+viewDidLoad` | 3.9–4.7 ms; alternated: 3.57–4.39 ms | 4.8–6.1 ms; alternated: 3.59–4.16 ms (see below) |
| `grid.pageSwitch` | 2.32–2.36 ms | 2.48–2.65 ms |
| `swipe.decode` | 4.42–4.47 ms (p95 ~6.0) | 4.57–4.72 ms (p95 ~6.4) |
| `emoji.catalogParse` (off main) | 15.0–15.2 ms | 16.2–16.5 ms |
| `engine.suggestions/keystroke` | 0.026–0.028 ms (p95 ~1.0) | 0.025–0.028 ms (p95 ~1.0) |
| `viewModel.spaceTap(personal 4000, warm)` | 0.31–0.88 ms | 0.29–0.32 ms |
| `grid.tap(learned offsets)` | 0.042–0.044 ms | 0.043–0.044 ms |
| `personal.load(full)` | 1.86–1.93 ms | 2.02–2.08 ms |

Code that didn't change in this range (the grid, swipe decoding, the emoji parser) ran 5–8% slower in the second set.
So the difference is the Mac, which had other simulators running. `viewDidLoad` looked about 1 ms slower in the
sets above. Run on its own, alternating the two builds four times each, it measured the same (medians in the table).

**Keyboard show/hide, 25 cycles** (`footprint` once a second on the `DictationKeyboard` process, typing 5 letters per
cycle, iPhone Duo simulator):

| | 4578718 | e0f6f0b |
|---|---|---|
| Footprint, shown / hidden, cycles 1–25 | 28–30 MB, flat | 28–30 MB, flat (repeat run) |

The first e0f6f0b run stepped once from 29 MB to 35 MB at cycle 10, then stayed flat. The repeat run didn't, so
that wasn't growth per cycle. There's no leak across show/hide.

## Accessibility tree and tap → text measurement (Nov 2026)

The simulator benchmark's tap → text gap to Apple's keyboard was mostly *before* the touch was injected: XCUITest
takes several accessibility snapshots per tap, and each took longer with Aere up. What changed:

- **Hidden from accessibility:** the 1×1 capture `WKWebView` (and its scroll view; never `isHidden`), the audio
  click helper, every keycap's labels and icon, the key popup, and the bar's dividers, empty slots and ink
  decoration.
- **One container for the key grid:** `NativeKeyboardGridView.accessibilityElements` is one `KeyAccessibilityElement`
  per key (`.keyboardKey`, Apple's names: "q" / "capital Q", "shift", "delete", "space", the return key's title,
  "more, numbers", "next keyboard", "emoji", "comma", "period"; identifiers `keyboard.key.<name>`). Built lazily,
  dropped by `rebuildKeys`; labels, values and traits are read live, so shift and return-key changes rebuild nothing.
  VoiceOver activates a key by tapping its centre, the same path as a finger.
- **Bar:** suggestion slots are buttons `keyboard.suggestion.0…2`; the mic, chips and dictation controls are labelled
  buttons.
- **Bench stamp (Debug only):** App Group `diagnostics.benchStampTouchUp` = true records each key's touch-up
  (`UITouch.timestamp` as mach ticks) and the tick it was handled into `diagnostics.benchTouchUpStamps` (ring of 256,
  written 0.25 s after the last touch-up). The simulator shares the Mac's mach clock, so a benchmark can measure
  touch-up → host text exactly, without XCUITest's pre-injection time. See `KeyboardBenchStamp`.

Per-tap XCUITest phases on one closed-Duo simulator (Debug build, 424 taps each, same tap plan, a busy Mac: relative
only; the real A/B is run separately):

| mean ms | Aere before | Aere after | Apple |
|---|---|---|---|
| 3 bare `Find` snapshots per tap | 84.1 | 69.3 | 46.3 |
| Pre-injection (tap → last `Find`) | 165.0 | 150.2 | 106.8 |
| `app.snapshot()` with the keyboard up (median of 40) | – | 39.8 | 32.5 |

## Review of 3ad7c31..3f6adba, Hex parity (Nov 2026)

Last perf review: 3f6adba (2026-11-28).

The range is `feat/hex-parity`: four typing languages and bilingual typing, Parakeet v3, key colours and flicks, field
words, emoji by meaning, dictation outside the keyboard, the microphone setting, the globe change, the haptics pairs,
Apple's geometry and the height tracker. iPhone 17 Pro simulator (iOS 27.3), Debug, the two commits alternated, 3 rounds,
medians (range over rounds).

**Fixed: every appearance decoded the other language's personal model again.** English's personal model is
`PersonalLanguage.shared`, loaded once per process. The other languages' (`PersonalLanguage.forLanguage`) were made per
`TypingLanguageEngine`, so per view model, and iOS makes a new controller for almost every presentation. A bilingual
user's keyboard therefore decoded the partner language's model (about 60 KB of JSON when full) on the main thread in
every `viewWillAppear` (`refreshState` → the first `engine(for:)`): 1.7 ms of the 2.7 ms. The stores are now one per
language for the whole process, like English's; a language that is no longer enabled saves and drops its store.
`testPerfViewModelAppearanceBilingual` and `testOtherLanguagesPersonalModelsAreLoadedOncePerProcess` guard it.

| Benchmark | before | after |
|---|---|---|
| `viewModel.appearance(bilingual en+es, full es model)` (budget 2 ms) | 2.63–2.73 ms (p95 3.1–4.1) | **0.85–0.94 ms** (p95 1.0–1.2) |
| `refreshState`, English alone, same harness | 0.48–0.82 ms | unchanged |

**Benchmarks, 3ad7c31 vs 3f6adba** (everything in `PerformanceBenchmarks`; unlisted ones are the same within noise):

| Benchmark | 3ad7c31 | 3f6adba |
|---|---|---|
| `engine.suggestions/keystroke` | 0.044–0.045 ms | 0.042–0.045 ms |
| `viewModel.characterTap` | 0.004–0.005 ms | 0.007–0.008 ms (the language routing; 3 µs) |
| `viewModel.spaceTap(personal 4000, cold)` | 0.76–0.90 ms | 0.79–0.84 ms |
| `grid.relayout(fold/unfold)` | 2.49–2.72 ms | 3.33–3.36 ms: key flicks' labels, then on by default unfolded (flicks off: 2.36–2.49 ms) |
| `controller.loadView+viewDidLoad` | 4.3–5.5 ms | 4.6–5.9 ms (noise; overlapping) |
| `feedback.keyTap` / `selectionTick` (same harness on both) | 0.076–0.087 / 0.213–0.224 ms | 0.076–0.112 / 0.239–0.241 ms |
| `dictation.format` | 1.24–1.30 ms | 1.35–1.37 ms (per-language routing) |

`testPerfHapticsPerTap`'s 0.2 ms budget for `feedback.selectionTick` is under what the pre-branch engine already costs
in the same harness (0.21–0.22 ms: it is UIKit's `selectionChanged` + `prepare`, which the simulator still runs with
haptics off), so it fails on a busy Mac whatever the code; the handover adds about 0.015 ms.

New paths (3f6adba only), main thread: bilingual keystroke + bar, all synchronous 0.83–0.88 ms (English 0.30 ms), the
bar's warm main-thread part 0.09 ms (English 0.024), next-letter prior 0.072 ms (English 0.012); Spanish alone as
English. `EmojiMeaning.entry` 3.5 µs, `KeyFlicks.character` 0.1 µs, `FieldVocabulary.extract` over 2,200 characters
1.6 ms once per dictation start.

**Memory and lifetimes, no regression:**
- 25 live show/hide cycles with typing (`footprint` every 0.5 s on `AereKeyboard`): flat on both, shown 42 / hidden
  41 MB once warm (the base reached the same level after a few cycles in one run, stayed at 33–34 MB in the other).
- A fresh keyboard 3 s after it is shown: 34–35 MB on both (3 runs each).
- 30 `KeyboardViewController`s through appear, typing, a synthetic dictation, the host's resign / become-active
  notifications and disappear: every controller and view model freed on both; the test process grows about 0.05 MB
  a cycle on both alike.
- Languages (`testMemoryFootprintLanguagesProbe`, docs/research/typing-languages-and-bilingual.md): about 1 MB per
  language, the models mmapped.

Not measurable here: Parakeet v3 on the Neural Engine (the Mac and CPU-simulator numbers in
docs/research/multilingual-dictation.md show it no heavier than v2), and a haptic's latency on the first play after
each 1 s handover (the idle generator isn't prepared; the simulator has no Taptic Engine).

## Review of cc60e59..3fae2fd (Nov 2026)

Reviewed through 3fae2fd (2026-11-25); see the newer review above. Nothing to fix, and no code changed.

The range is the release in sskarz/aere#3: autocorrect wave 2, the "." edge rule, the fine-tuned next-word model, the
after-space neural prefetch, the kbdict without Leipzig, the emoji glide fix and the vertical space-bar trackpad. It ran on
an iPhone Duo simulator with a Debug build: 3 rounds alternating the two commits, medians.

| Benchmark | cc60e59 | 3fae2fd |
|---|---|---|
| `viewModel.spaceTap(personal 4000, cold)` | 0.42–0.49 ms | 0.81–0.82 ms (autocorrect wave 2, budget 4 ms) |
| `viewModel.spaceTap(personal 4000, warm)` | 0.24–1.27 ms | 1.10–1.18 ms |
| `viewModel.spaceTap(adjacent typos, warm)` | 0.62–0.96 ms | 0.95–0.99 ms |
| `engine.suggestions/keystroke(neural)` | 0.32 ms | 0.38 ms (budget 8 ms) |
| `engine.suggestions/keystroke` | 0.040–0.042 ms | 0.039–0.042 ms |
| `neural.step/boundary` (off main) | 7.4–7.5 ms | 7.4–7.7 ms |
| `controller.loadView+viewDidLoad` | 3.6–4.0 ms | 3.7–4.1 ms |
| `spaceMerge.decision` (new) | – | 0.145 ms prefetched, 1.67 ms cold |

- **After-space prefetch:**
  - The call costs 0.009 ms on main.
  - Each space makes at most 1 model pass and 2 bar updates, so there is no loop.
  - With the model loaded the space tap is +0.3–0.8 ms, because the next word's correction and bar now use a model result that is ready in time. Under budget; taking it out would cost quality.
- **Trackpad:**
  - `TrackpadDragTracker.move` takes 0.24 µs and allocates nothing.
  - A vertical step takes 1.9 ms median (p95 3.2) on about 1,000-character paragraphs, and 12 ms if a host showed a whole 43,000-character document. UIKit hosts don't.
  - The 40 ms retries are cancelled on every step, sideways move and drag end.
- **Memory:** the keyboard's `footprint` over 25 cycles of typing and trackpad drags was flat: 33 MB before, 34–35 MB now.
- **Resources:** NextWord.mlmodelc weights are the same size. en_US.kbdict is +6 B.

## Review of 331ad09..1426753 (Nov 2026)

Reviewed through 1426753 (2026-11-24); see the newer review above.

The range added the Kneser-Ney 4-gram model (kbdict v2), space-aware decoding with split readings, the neural
next-word model, the key grid's accessibility container, the Bottom Row editor and the dictation freeze fixes (Scribble
timer fallback, capture watchdog, `MainThreadStallWatch`). Same setup as above (iPhone Duo simulator, Debug, a shared
Mac); medians over 3 runs each, base and head alternated.

**Fixed: `NeuralPredictor.isEnabled` copied the process environment on every read.** It read
`ProcessInfo.processInfo.environment["NEURAL_PREDICTOR"]`, and every `environment` read builds a new dictionary of
the whole environment (37 µs with the test host's 77 variables; the simulator keyboard process has 44, a device
fewer). `TextPredictionEngine.activeNeural` reads the switch several times in every suggestion refresh and space tap,
on the main thread. The override is now read once per process; the App Group flag is still read live.
`testPerfNeuralSwitchRead` guards it.

| Benchmark (median, ms) | 331ad09 | 1426753 | with the fix |
|---|---|---|---|
| `engine.suggestions/keystroke` | 0.025–0.026 | 0.078–0.083 | **0.042–0.043** |
| `engine.pendingAutocorrect/space` | 0.021–0.022 | 0.059–0.061 | **0.020–0.021** |
| `engine.suggestions/afterSpace(personal 4000)` | 0.022 | 0.069–0.074 | **0.033–0.034** |
| `viewModel.spaceTap(personal 4000, warm)` | 0.34–0.73 | 1.01–1.68 | **1.08–1.13** |
| `viewModel.spaceTap(adjacent typos, warm)` | 0.54–0.99 | 0.72–1.25 | **0.85–0.88** |
| `viewModel.spaceTap(personal 4000, cold)` | 3.27–3.71 | 0.47–0.57 | **0.40–0.44** |
| `neural.isEnabled x100` (new) | – | 3.7 (100 reads × the 37 µs measured per read) | **0.007** |

What is left of the space tap's increase (about +0.4 ms warm) is the new work itself: 4-gram rows, split readings in
the joint decision, the n-gram next-word ranking. The cold space tap got 7× faster (the retro search cap).

**Checked, no regression or leak:**

| | Result |
|---|---|
| Keyboard `footprint`, 25 show/hide cycles with typing (neural model loaded, +2.0 MB on the CPU) | 38–41 MB, flat from cycle 6 to 25 |
| Keyboard `footprint` with Parakeet (CPU) and the neural model loaded, idle | 29 MB |
| 150 dictation start / ✕ / ✓ cycles through `KeyboardViewController` (fake recognizer) | controller, view model and engine all deallocated; capture watchdog off after each; `leaks`: 27 leaks, 864 bytes, all system (not per cycle) |
| Neural model load (simulator CPU) | 67–107 ms off main, +0.5 MB in the benchmark, +1.6–2.0 MB in the keyboard |
| `neural.step/boundary` (off main, simulator CPU) | 7.8 ms median |
| `decoder.splits/token` (inside the space's analysis, normally prefetched off main) | 1.4 ms median, p95 2.5 |
| Grid, swipe, emoji, personal model, `viewDidLoad` | unchanged within noise |
| Scribble frame timer, link check, capture watchdog, `MainThreadStallWatch` | all stop with the session (unit tests cover it); closures hold `self` weakly |

## What else is already in place

- **Touches:** the touch-delay flags are off on ancestor gesture recognizers. Haptics and clicks fire in
  `touchesBegan`.
- **Main thread:** suggestion analysis and `UITextChecker` run off main. Swipe decoding runs on
  `SwipeDecoder.queue`, and stale results are dropped.
- **Models:** the language model is a read-only `mmap`. Dictation uses SpeechAnalyzer, which runs out of
  process and starts only with 32 MB of headroom. Apple Intelligence cleanup also runs out of process.
- **Emoji:** glyphs are rasterised off main into a capped `NSCache`, and the font is released when idle.
- **Memory warning:** purges the glyph cache and the prediction caches, unloads the models, stops a running load of the speech
  model, and drops the hidden emoji view, the closed ••• panel, the swipe's glass, the looks' caches and an idle recording page.
- **Short of memory:** `KeyboardMemoryGuard` lets go of the same things in order before iOS warns.
- **The field:** every read and edit goes through `FieldProxy`. iOS replaces the state behind `textDocumentProxy` on another thread
  between `textWillChange` and `textDidChange`, and a keyboard that uses the proxy meanwhile can crash. Until `textDidChange`, 0.1 s at
  most, edits wait in order and reads get the text from before with those edits. Then each main-loop turn's edits are made in a turn of
  their own, because an app gets one turn's edits as one change. They aren't made in another field, or after the keyboard has gone
  from one it can't tell. In a text the app has clearly emptied or replaced, nothing is deleted or moved, and a correction leaves only the
  key after it. The view model then starts afresh from the field's text, without a selection. When in doubt they are made, as without
  the guard. A dictation's final text waits until nothing else does.
- **How the last keyboard ended:** `KeyboardRunRecord` logs when it ended while shown, with its last memory reading and what was
  loading. After a second end in a row in the middle of loading the speech model, the next load waits 10 minutes, then 1 hour, then 6 hours.
  A hidden keyboard, one frozen with its app, a restart of the phone and an update don't count.

## Ideas not done yet (see docs/research/hex-performance.md)

- **Single drawing view for all keys** (as Hex does) instead of one view per key. This would mostly matter
  for the 2 ms page-switch rebuild.
- **Replay of real recorded typing sessions** (swipes have one: `testFutoRealHumanSwipes`) as an accuracy and latency regression test.
- **A CADisplayLink frame-hitch probe** in a host-app test scene.
- **TestFlight device numbers:** collect the `[Perf]` lines from real devices.
