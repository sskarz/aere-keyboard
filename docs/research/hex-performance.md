# Hex (anomalyco/hex): performance measurement, testing and optimizations, read for Keyfold

Repo snapshot: shallow clone at `045f75a`. All paths below are relative to the clone root
(`.../scratchpad/hex`). `ios/` = iOS app + keyboard; `src/`, `perf/`, `docs/` = Rust desktop.

**Headline.** Hex's iOS side has **no** `os_signpost`/`OSSignposter`, **no** MetricKit, **no**
XCTest `measure {}` / `XCT*Metric`, no Instruments templates, and **no iOS CI**
(`ios/README.md:1660-1662`: "No CI job compiles or tests the iOS targets"). What it does
instead is low-tech and disciplined:

- one `task_vm_info` footprint/peak/headroom probe, used everywhere;
- `os_proc_available_memory()` headroom gates in front of every heavy allocation;
- wall-clock timelines written to a bounded probe log in the App Group;
- XCTests that print `TAG key=value` measurement lines and assert loose budgets;
- a `CADisplayLink` frame probe driven from the host app's `--snap-state` scenes;
- every number written down in the README, with device, build config and run count.

The desktop side has a real A/B benchmark harness (strobe, an external tool) plus a
fixed-corpus transcription benchmark that reports RTF and WER. No Rust `criterion`.

---

## 1. What Hex measures and how

### 1.1 Memory: footprint, peak, headroom (iOS)

The same `task_vm_info` probe is copied into five places. The keyboard's version is the most
useful one because it also reads the **lifetime peak**, which is the number the jetsam limit
actually sees:

`ios/HEXKeyboard/KeyboardLocalDictation.swift:1144-1157`
```swift
static func memory() -> String {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    let footprint = result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    // The highest footprint this keyboard process has reached, for what iOS's limit saw.
    let peak = result == KERN_SUCCESS ? Double(info.ledger_phys_footprint_peak) / 1_048_576 : -1
    let available = Double(os_proc_available_memory()) / 1_048_576
    return String(format: "[footprint %.1f MB, peak %.1f MB, headroom %.1f MB]", footprint, peak, available)
}
```
The other copies are in `ios/HEXMobile/FullKeyboardSnapshotStage.swift:424-433`,
`ios/HEXMobileTests/CleanupTaggerTests.swift:422-431` and
`ios/HEXMobileTests/EmojiSuggesterTests.swift:378-387`.

**Headroom gates.** `os_proc_available_memory()` returns 0 in the simulator, where iOS sets no
limit, so every gate treats 0 as "allowed":

| Gate | Threshold | Where |
|---|---|---|
| Optional launch work (language lists, capture page) | 32 MB | `ios/HEXShared/FullKeyboard/KeyboardLaunchWork.swift:19-26` |
| First in-keyboard dictation (WKWebView + Metal scope) | 32 MB | `ios/HEXKeyboard/KeyboardLocalDictation.swift:91-108` |
| Later dictations (web view already loaded) | 24 MB | same file, lines 99-101 |
| Preloading the capture web view | 32 MB | same file, lines 173-183 |
| Loading the Core ML cleanup tagger in the extension | 80 MB, else skip cleanup | `ios/HEXShared/CleanupTagger.swift:63-66, 232-237` |
| Loading the Parakeet model in the app | 1.5 GB | `ios/HEXMobile/ParakeetTranscriber.swift:66-70, 113-118`; README `ios/README.md:318-320` |

When a gate fails, the feature degrades instead of crashing. Dictate opens the containing app
(`ios/README.md:24-29`), and cleanup returns the raw transcript.

**Measured numbers** (simulator, Release, three runs each, method stated):
- Keyboard at rest is 18.4-18.6 MB. The first dictation reaches 30.8-31.8 MB, peak 32-33 MB
  (`ios/README.md:1599-1608`).
- With two languages, a typed sentence comes to 28.7-29.9 MB; at rest 18.7-19.1 MB; peaks
  37-41 MB (`ios/README.md:1535-1539`).
- The cleanup tagger adds about 3 MB on CPU vs 30 MB on GPU (`ios/README.md:1591-1596`).

### 1.2 Latency timelines (iOS)

There are no signposts. Each timeline is a set of wall-clock stamps, formatted as one probe-log
line relative to the finger's touch-down.

- **Dictation start, from touch-down to first audio.** `CaptureTimeline` in
  `ios/HEXKeyboard/KeyboardLocalDictation.swift:705-745` stamps each stage: start, web view,
  page, script, devices, getUserMedia, microphone, audio, started, first buffer. The first
  buffer's time is corrected backwards by the 4096-sample buffer length (lines 712, 721,
  736-744). Output looks like `first audio +312 ms after touch-down (start +0, web view -900,
  page -400, …)`. Negative values show that preloading paid off.
- **Warm-session start.** `WarmStartTimeline` (`KeyboardLocalDictation.swift:747-765`) logs
  touch-down → command sent → recorder running → keyboard saw it.
- **Per-step durations** in the same log:
  - capture prepared and page loaded, in ms (`:182`, `:198`);
  - speech assets ready, in s (`:1078`);
  - `transcribed in X s` (`:586`);
  - `stopped after X s, frames=N` (`:550`).

  Each line has `KeyboardProbeLog.memory()` appended.
- **Emoji panel open latency** is stored on the view for probes
  (`ios/HEXShared/FullKeyboard/FullKeyboardView+Emoji.swift:52-81`, `lastEmojiPanelLatency`).
- **Swipe decode time** is kept for logs and probes (`ios/HEXShared/FullKeyboard/SwipeTyping.swift:50-51`).
- **Emoji renderer counters**: renders, font copies, total and slowest render, slowest font
  copy (`ios/HEXShared/FullKeyboard/Emoji/EmojiGlyphs.swift:42-48, 105-110, 244-253`).

### 1.3 The probe log sink

`KeyboardProbeLog` (`ios/HEXKeyboard/KeyboardLocalDictation.swift:1102-1142`) writes each line
to two places:
- unified logging, as `Logger(subsystem: "anomaly.hex.mobile.keyboard", category: "capture-probe").notice(…, privacy: .public)`;
- an App Group file, `keyboard-capture-probe.log`, which is trimmed to the newest 256 KB once
  it passes 512 KB (lines 1111-1142).

The host app can read this file, so on-device numbers from TestFlight users are recoverable
without Xcode attached.

### 1.4 Frame and hitch measurement (iOS)

`FrameProbe` (`ios/HEXMobile/FullKeyboardSnapshotStage.swift:540-576`):
- a 60 fps `CADisplayLink` calls a `step` closure once per frame;
- it times each call;
- it counts late frames (gap > 1.5/60 s).

`EmojiFixture.probe` (`:435-536`) is a scripted scenario run from the host app with
`--snap-state full-keyboard-emoji-probe`:
1. open the panel;
2. tap through categories and record the longest frame after each tap;
3. page through every emoji, then fling at 40 pt per frame and print work p50/p95/max plus the
   count of frames over 16.7 ms;
4. search;
5. close;
6. reopen 10 times and print the median warm-open latency.

Every step prints `EMOJI_PROBE … footprint=XMB`. Results are in `ios/README.md:1655-1659`:
- scroll work p50 1.6-1.8 ms, p95 2.5-6 ms;
- panel open 24-29 ms cold, 15-17 ms warm.

### 1.5 Desktop

- **strobe A/B benches** (`docs/perf.md`, `perf/*.bench.ts`, `strobe.json`).
  - **How it runs:** strobe builds base and head, then launches each in a private home with
    seeded settings, updates disabled and guards on the user's own files. Base and head runs
    alternate.
  - **What it measures:** `cpu.work`, `cpu.wakes`, `memory.app.private`, `gpu.vram`,
    `launch.ready`, named `phase.*` timings and `ui.cpu` (the case table is at
    `docs/perf.md:110-124`).
  - **Dictation cases:** these swap the microphone for a TTS fixture (`HEX_AUDIO_FIXTURE`)
    played in real time (`docs/perf.md:167-186`). The `start` and `finish` phases time the
    microphone opening to the first chunk, and release to text
    (`perf/dictation.bench.ts:181-210`).
  - **Launch cases:** these end at "first painted window" or at a log milestone
    (`perf/launch.bench.ts:19-50`).
  - **Shader cache:** GPU shader caches are kept warm on purpose. A cold cache had made each
    dictation spend 4.6-5.3 s in the driver compiler (`docs/perf.md:55-63`).
- **Transcription benchmark** (`src/transcription/benchmark.rs:193-366`, `hex benchmark-transcription`).
  It reads a fixed corpus manifest, requires at least one warmup run, and emits NDJSON with:
  - `load_ms`, `first_inference_ms`, `first_warmup_ms`;
  - per-clip `rtf`;
  - `median_rtf` and `median_x_realtime`;
  - `p95_clip_ms`, `max_clip_ms`;
  - WER.
- **Live vitals endpoint.** `GET /profile/vitals` returns process footprint and CPU from Rune's
  `procwatch` (`src/local_api.rs:759-767`; described in `AGENTS.md:241-243`).
- **Memory-anatomy notes.** `docs/plans/engine-service.md:72-74, 131` records that a 731 MB GGUF
  costs only about 250 MiB dirty `phys_footprint`. The rest is clean `mmap` pages wrapped
  zero-copy in an `MTLBuffer` (`bytesNoCopy`), and unloading takes 0.84 ms.

## 2. Tests, benchmarks, CI and budgets

| What | Where | Asserts / prints |
|---|---|---|
| Cleanup tagger latency + footprint | `ios/HEXMobileTests/CleanupTaggerTests.swift:366-401` | Asserts median and first-after-load < `CleanupTagger.timeBudget` (150 ms, `CleanupTagger.swift:49`). Prints load/first/median/p95/max and footprint before, loaded, after runs, after unload. |
| Memory warning frees the model | `CleanupTaggerTests.swift:354-361` | Posts `didReceiveMemoryWarningNotification`, asserts `!isLoaded`, then asserts it reloads. |
| Emoji renderer memory bound | `ios/HEXMobileTests/EmojiSuggesterTests.swift:233-252` | `cachedBytes <= 1 MB` throughout. Footprint grows < 12 MB after drawing every emoji (it was about 90 MB drawn as text). Asserts the cache hit is the identical object and nothing is re-rendered. |
| Typing-log overhead | `ios/HEXMobileTests/TypingLogTests.swift:456-489` | Warmup of 200 taps, then 3000 taps with logging off vs on. Prints µs/tap overhead, endSession ms, writer drain ms, bytes/tap, MB/hour. |
| Launch-work policy | `ios/HEXMobileTests/KeyboardBridgeTests.swift:700-713` | Locks in `afterFirstFrame > 0`, ordering of the delays, and the headroom and memory-warned rules. |
| Real-typing replay | `ios/HEXMobileTests/TypingReplayTests.swift` (percentiles at `:880-920`), `ios/benchmark/typing-replay/` | Replays FUTO swipe / tap datasets through the live keyboard (`TEST_RUNNER_HEX_SWIPE_REPLAY=…`). Reports accuracy plus `decode-ms-median` and `decode-ms-p90`. |
| Accuracy benchmarks with perf side-numbers | `ios/README.md:620-627, 913-923, 1573-1574` | Swipe decode 0.91 ms median / 2.85 ms p99 on an M5 Max. Per-letter engine p95 is 2.2 ms with one language and 4.1-5.4 ms with a second. Adaptive touch moved p95 by ±0.1 ms and peak memory by +0.25 MB. |
| Desktop strobe benches | `perf/idle`, `launch`, `listening`, `dictation`, `interaction.bench.ts` | Base vs head comparison. `strobe report experiment … --update-pr <n>` writes a generated results block into the PR (`docs/perf.md:17-36`). |
| Desktop routing latency | `perf/annotate-routing.md` | One warmup plus 7 measured pairs; prints medians and ranges (866 → 648 ms). |
| Android | `android/benchmark/README.md` | On-device speech engine table: load time, warm p50/p95, process CPU, peak RSS, WER. |

**CI and policy:**
- No perf gate runs in CI on either side.
- The enforced policy is social: `AGENTS.md:1704-1705` says "Add a case beside each
  performance change, in the same PR".
- The only automated "budgets" are loose XCTest asserts: 150 ms cleanup, 12 MB emoji growth,
  the headroom constants.
- There is no XCTest baseline and no `XCTMemoryMetric` or `XCTClockMetric`.
- Benches must run "on a quiet machine" (`docs/perf.md:38`).

## 3. Keyboard-extension techniques worth copying

1. **Defer everything non-visual until after the first frame, staggered and cancellable.**
   - iOS falls back to the previous keyboard if yours is slow to draw (TestFlight bug:
     "a strange rectangle").
   - Timings: text checker and lexicon at +0.3 s, optional work at +0.6 s (only with ≥32 MB
     headroom and no prior memory warning), auto-start at +0.8 s.
   - All three are `DispatchWorkItem`s, cancelled in `viewWillDisappear`.
   - Code: `ios/HEXShared/FullKeyboard/KeyboardLaunchWork.swift:3-27`,
     `ios/HEXKeyboard/KeyboardViewController.swift:145-171, 209`.
   - `UITextChecker` is warmed off the open path "so cold open stays < 12 ms"
     (`ios/HEXShared/FullKeyboard/TextChecking.swift:30-42`).
2. **Remove the edge-touch delay.**
   - The fix is one line: `view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }`
     in `viewDidAppear` (`KeyboardViewController.swift:128-133`).
   - Their typing logs showed touches on q/a/p/l/shift/delete arriving about 80 ms late
     (`ios/README.md:1125-1129`).
3. **Fire haptic and click on touch-down, before engine work.**
   - Autocorrect and suggestions used to run first and delayed the feedback by tens of ms
     (`ios/HEXShared/FullKeyboard/KeyboardKeyPlaneView.swift:492-497`).
   - Generators are `prepare()`d during warm-up (`FullKeyboardView.swift:346-349`).
4. **One `UIView.draw(_:)` for all keys.**
   - The key plane draws every keycap and label in a single `draw(_:)`, skipping keys outside
     the dirty rect (`KeyboardKeyPlaneView.swift:91-110`).
   - There is no per-key `UIView` and no SwiftUI. The suggestion strip is plain UIKit too
     (`KeyboardStripView.swift:11`).
   - SwiftUI (`UIHostingController`) is used only for the separate dictation-bar surface
     (`KeyboardViewController.swift:698-706`).
5. **Emoji panel: private font copy + bounded LRU bitmap cache.** This is the biggest memory
   win.
   - **Problem:** drawing emoji with `UILabel` leaves each glyph (about 48 KB) in the shared
     Apple Color Emoji font cache, which nothing public empties. Scrolling every emoji reached
     137.7 MB.
   - **Fix:**
     - load a private `CGFont` from the mmap'd font file;
     - draw each emoji to a `CGImage` with CoreText;
     - replace the font copy every 32 renders or after 0.3 s idle;
     - keep finished bitmaps in a 2 MB LRU cache;
     - purge it all on memory warning.
   - **Result:** 40-43 MB (`ios/HEXShared/FullKeyboard/Emoji/EmojiGlyphs.swift:19-28, 88-128, 201-206, 237-291`;
     `ios/README.md:1636-1659`).
6. **mmap read-only models, so their pages are clean and evictable.**
   - The typing LM is opened with `mmap(PROT_READ, MAP_PRIVATE)` and read in place
     (`ios/HEXShared/FullKeyboard/TypingDecoder.swift:5-7, 27-34`).
   - The emoji index uses `Data(contentsOf:options:.alwaysMapped)`, is binary-searched in place
     (about 0.7 MB heap) and is loaded on the first emoji key press
     (`EmojiLibrary.swift:139-144`, `ios/README.md:1225-1230`).
   - The swipe decoder takes candidate ranges straight from the mapped model, "so nothing is
     built or kept between swipes" (`ios/README.md:604-607`).
7. **Core ML in the extension runs CPU-only.**
   - With `.cpuOnly` the int8 weights stay memory-mapped (+3 MB). GPU took 0.8 s and +30 MB.
   - The model loads lazily on a serial queue when recording starts and unloads on memory
     warning (`ios/HEXShared/CleanupTagger.swift:72-91, 104-109, 228-248`).
8. **Metal and animation only when needed.**
   - The dictation bar shows a static resting view until the stage is active
     (`defersDotScopeUntilActive`, `ios/HEXShared/KeyboardSurface.swift:512-515, 1076-1092`).
   - The DotScope display link pauses once the simulation settles
     (`ios/HEXShared/DotScope.swift:1490-1506`).
   - The recording panel is allocated lazily and torn down after its fade-out, which also
     shrinks the drawable to 1×1 (`FullKeyboardView.swift:945-955`, `DotScope.swift:1283-1288`).
   - Both are freed on memory warning (`FullKeyboardView.swift:601-613`).
9. **Off-main, throttled, generation-checked work.**
   - Swipe preview decodes run on a `.userInitiated` queue at most every 70 ms, one in flight.
     A stale generation's result is dropped (`ios/HEXShared/FullKeyboard/SwipeTyping.swift:41-45, 244-262`).
   - Typing-log events are buffered on main, flushed every 2 s or at 1500 events, and
     encoded on a `.utility` queue (`TypingLogger.swift:10-11, 153-163, 455`; `TypingLogStore.swift:30`).
   - Adaptive-touch stats are written in batches off main (`ios/README.md:546-547`).
10. **Small memo caches on the hot path.**
    - The decoder decision is cached by `(textBefore, taps, partnerWord)`
      (`AutocorrectEngine.swift:275, 1199, 1226`).
    - The next-letter continuation mass is cached by prefix, and the word-start mass is kept
      apart (`FullKeyboardEngine.swift:124-126, 500-516`).
11. **Adaptive polling of the App Group bridge:** 4 Hz idle on the full keyboard, 30 Hz while
    recording, 25 Hz on the bar (`KeyboardViewController.swift:723-736`).
12. **Hide dictation start latency.**
    - The capture `WKWebView` and its page are preloaded after the first frame, without
      opening the mic (`KeyboardLocalDictation.swift:167-183`).
    - Capture is armed on the Hex key's touch-down, before the touch counts as a tap. It is
      discarded on a slide or cancel, or after 3 s (`:79, 239-265`).
    - Each start is timed by `CaptureTimeline`.
13. **Crash-loop (likely jetsam) guard.**
    - A "load started" timestamp is written to `UserDefaults` before a heavy model load and
      cleared when the load ends.
    - On the next launch, a leftover marker means the process died mid-load. The app then
      picks a lighter engine until the user retries (`ios/HEXMobile/ParakeetTranscriber.swift:364-412`).
14. **Self-healing watchdog.**
    - On each poll, a capture with no progress finishes with what it has.
    - A stuck transcription is cancelled.
    - A WebKit content-process termination drops the capture (`KeyboardLocalDictation.swift:199-200, 505-522`).
15. **Memory-warning discipline.** The view controller sets `memoryWarned` (which disables
    optional work for the rest of the process), purges glyphs, the emoji library, the style
    menu and the recording panel, and flushes logs (`KeyboardViewController.swift:219-226`).

## 4. Ranked adoption list for Keyfold

1. **Footprint, peak and headroom probe, plus headroom gates.** Add a `MemoryProbe.snapshot()`
   using the `task_vm_info` code in 1.1, reading `phys_footprint`, `ledger_phys_footprint_peak`
   and `os_proc_available_memory()`. Gate the WKWebView mic page, Apple Intelligence cleanup and
   the emoji panel behind thresholds measured from your own probe, falling back to "open app"
   or "insert raw".
2. **Staggered post-first-frame launch work.** In `viewDidAppear`, schedule cancellable
   `DispatchWorkItem`s:
   - +0.3 s: LM page-touch / `UITextChecker` warm-up and `requestSupplementaryLexicon`;
   - +0.6 s: WKWebView preload, only if headroom is enough and there has been no memory warning.

   Cancel them in `viewWillDisappear`, and lock the ordering in with a unit test, as
   `KeyboardBridgeTests.swift:700-713` does.
3. **`delaysTouchesBegan = false` on `view.window?.gestureRecognizers`** in `viewDidAppear`.
   This is one line that can remove about 80 ms of lag on edge keys.
4. **Emit haptic/click on touch-down before any decoder work** in `NativeKeyboardGridView`'s
   `touchesBegan`, with generators `prepare()`d during warm-up. Also make sure the root
   `inputView` (not a subview) adopts `UIInputViewAudioFeedback`
   (`ios/HEXKeyboard/KeyboardInputView.swift:3-10`).
5. **OSSignposter intervals on the hot paths.** Hex lacks this; it is the cheap upgrade over
   its wall-clock timelines. Use one `OSSignposter(subsystem:"…keyboard", category:.pointsOfInterest)`
   with these intervals:
   - `keyDown→insertText`, from `touchesBegan` to `textDocumentProxy.insertText`;
   - `suggestions` (decoder plus SwiftUI bar update);
   - `swipeDecode`;
   - `emojiOpen`;
   - `dictationStart→firstAudio→firstPartial→final`.

   These then show up in Instruments and feed `XCTOSSignpostMetric`.
6. **A touch-down → first-audio → first-partial timeline in a bounded App Group log.** Port
   `CaptureTimeline` and `KeyboardProbeLog` (trim at 512 KB to 256 KB, `Logger.notice` with
   `.public`). Add a `firstPartial` stage from SpeechAnalyzer's first result and an RTF line
   (transcribe ms / audio ms), then surface the log in the host app's debug screen.
7. **Emoji panel renderer.** If Keyfold draws emoji with `UILabel`/`Text`, measure footprint
   after scrolling every emoji. If it grows tens of MB, port `EmojiGlyphRenderer`: private
   `CGFont` from the mmap'd AppleColorEmoji file, `CTFontDrawGlyphs` into a `CGImage`, font
   copy replaced every 32 renders or after 0.3 s idle, 2 MB LRU cache, `purge()` on memory
   warning.
8. **Footprint- and latency-bounded XCTests.** Copy Hex's pattern (footprint before/after,
   assert delta < N MB; median and first < budget; print a `TAG k=v` line). Then go further
   with `measure(metrics: [XCTClockMetric(), XCTMemoryMetric(), XCTCPUMetric()])` and
   baselines for:
   - LM load;
   - per-key decode;
   - swipe decode;
   - suggestion compute;
   - emoji index load.
9. **CADisplayLink frame probe in the host app.** Port `FrameProbe` and a `--probe` launch
   argument that mounts your keyboard view in the host app. Script grid flings, emoji scroll
   and suggestion-bar churn, and print p50/p95 work, frames over 16.7 ms and footprint.
   Optionally add an `XCTOSSignpostMetric` UI test around it.
10. **Real-typing replay tests with decode percentiles.** Feed the FUTO swipe dataset through
    `ios/benchmark/typing-replay/convert.py` into a `TEST_RUNNER_…` env-driven XCTest that
    drives your grid and decoders. Report accuracy plus `decode-ms-median` and `p90`, so
    quality and latency regressions show up together.
11. **Keep every model clean and mapped.** Verify that the LM `mmap` is `PROT_READ`/`MAP_PRIVATE`
    and that nothing copies it into `[UInt8]`. Load the emoji index with `.alwaysMapped` on
    first use. Run any Core ML in the extension with `.cpuOnly`, load it lazily on a serial
    queue, and unload on memory warning.
12. **Throttle swipe preview off-main with a generation counter.** Use a `.userInitiated`
    queue, at most one decode in flight, at most every 70 ms, and drop results from an older
    gesture.
13. **Memoize decoder outputs.** Cache the last `(contextBefore, taps)` → decision and the
    prefix → next-letter mass. Invalidate on user-dictionary change.
14. **Defer and pause animation and Metal.** Show a static placeholder until dictation starts,
    pause `CADisplayLink`s when settled, and tear down the mic WKWebView, Metal layers and the
    emoji library on hide or memory warning. Set a `memoryWarned` flag that disables
    optional work for the rest of the process.
15. **Crash-loop guard and stall watchdog.** Write a `UserDefaults` "loading X since t" marker
    around WKWebView, speech-asset and AI-cleanup setup. A leftover marker on the next
    `viewDidLoad` means the keyboard was likely jetsammed, so skip that feature. Also add a
    per-poll watchdog that finishes or cancels dictation with no progress.
16. **Batch logging off-main.** Buffer telemetry on main, flush every 2 s or at N events to a
    `.utility` queue, and measure the overhead per tap with an off-vs-on XCTest
    (`TypingLogTests.swift:456-489`).
17. **Process policy: perf evidence in the PR.** Adopt "add a perf case beside each perf
    change". For an A/B in the spirit of strobe, a script that runs the XCTest perf suite on
    `main` and on `HEAD` in the same simulator and diffs the printed `TAG` lines is enough.
    MetricKit: check that `MXMetricManager` payloads arrive for the containing app (and for the
    extension, if your iOS version delivers them) before you rely on it. Hex itself does not
    use it.

**Hex's own stated caveats:** most numbers are simulator-only, which enforces no memory limit
and does not count GPU memory. Hardware start latency and memory are listed as unverified
(`ios/README.md:1474-1477, 1526, 1599-1601`). Keyfold should put the probe log on TestFlight
builds early, to get real-device numbers.
