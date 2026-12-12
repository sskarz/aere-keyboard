# Dictation speed: Keyfold vs Hex (2026-11-21)

The question: "Does Hex really use the Apple speech model? Ours is quite a bit slower than Hex feels."

**Short answer.**

- **Yes.** Hex's keyboard uses the same Apple model we do: `SpeechAnalyzer` + `SpeechTranscriber`, falling back to
  `DictationTranscriber`. Parakeet is only linked into Hex's containing app.
- **Our speech recognition is not slower.** On the same audio and the same Mac, our streaming path returns the
  final text after ✓ in 35–180 ms. Hex's approach takes 70–250 ms.
- **What makes us slower is the Apple Intelligence cleanup step.** It is on by default ("Remove Fillers") and runs
  after every dictation. It took 0.6–1.25 s per dictation on an M4 Pro, even with nothing to remove. It can take
  up to 4 s before our cap gives up.
- **Hex never runs that step in the keyboard.** Its Apple Intelligence cleanup is an app-only experiment and off
  by default.

Hex paths are relative to the Hex clone (`.../scratchpad/hex`). Measurements were made on an M4 Pro Mac
(macOS 27.3) with the real framework, using `say` clips at 48 kHz Int16 streamed in real time in 2048-sample
chunks (how our page delivers audio). Each clip has 0.3 s of silence before the speech and 0.4 s after. The
simulator can't run `SpeechTranscriber`, and Hex's README says the same. iPhone numbers will be slower.

## 1. Which engines Hex uses

| Where | Engine | Evidence |
|---|---|---|
| Keyboard (iOS 26+, Full Access, enough memory, no warm session) | Apple `SpeechAnalyzer` + `SpeechTranscriber(preset: .transcription)`; `DictationTranscriber(preset: .longDictation)` for languages `SpeechTranscriber` lacks | `ios/HEXKeyboard/KeyboardLocalDictation.swift:1080-1096`, `ios/HEXShared/AppleSpeechModule.swift:185-192` |
| How the keyboard transcribes | **Batch, not streaming.** PCM from the hidden `WKWebView` is written to a WAV. On Done, a **new** analyzer (`modelRetention: .whileInUse`, no `prepareToAnalyze`) runs `start(inputAudioFile:finishAfterFile: true)` and keeps only the final results. No live text is shown. | `KeyboardLocalDictation.swift:769-801` (WAV writer), `:539-565` (finishRecording → transcribe), `:1082-1096`; `AppleSpeechModule.swift:210-223` (`where result.isFinal`) |
| Keyboard post-processing | Rules only: "The app's steps (but Apple Intelligence's cleanup)" | `KeyboardLocalDictation.swift:570-583` |
| Containing app, iOS 26+ | Apple Speech. **Parakeet V2 instead** if a Parakeet model was downloaded earlier, or for English on iPhones without `SpeechTranscriber` (A13) when Parakeet fits. | `ios/HEXMobile/DictationController+Engine.swift:19-35, 88-104`; `ios/HEXMobile/SpeechEngineChoice.swift:64-70`; `ios/HEXMobile/AppleSpeechTranscriber.swift:144-149` |
| Containing app, Apple Speech | Batch on a WAV recorded by `AVAudioRecorder`. The analyzer is **prepared ahead** (`prepareToAnalyze`) with `modelRetention: .lingering`. | `AppleSpeechTranscriber.swift:178-183, 200-234, 236-243`; `ios/HEXMobile/AudioBackend.swift:216-232` |
| Containing app, before iOS 26 | Parakeet V2 (English, more than 3 GB RAM), else `SFSpeechRecognizer` on device | `SpeechEngineChoice.swift:64-70`, `DictationController+Engine.swift:106-122` |
| Experiment | Parakeet Ultra (25 languages, 632 MB), app only | `ios/README.md` "Multilingual model" bullet; `ios/HEXMobile/ParakeetUltraTranscriber.swift` |
| Parakeet / FluidAudio | Linked only into `HEXMobile`. `HEXKeyboard` has no package dependency. Only `HEXMobile` files `import FluidAudio`. | `ios/project.yml:8-11, 29-30` vs `:78-113`; `ios/Package.resolved` (FluidAudio 0.15.5) |
| Whisper / Core ML in the keyboard | None for speech. The only Core ML model in the keyboard is the optional 28.5 MB cleanup tagger. | `ios/HEXShared/CleanupTagger.swift` |
| Streaming / volatile results | **Nowhere in `ios/`.** No `volatileResults`, `progressiveTranscription` or `AnalyzerInput` streams. | `grep -rn "volatileResults\|progressiveTranscription\|inputSequence" ios` finds nothing |
| Model per locale | Settings › Dictation language. Otherwise Automatic, which takes the first preferred language `SpeechTranscriber` supports, else `DictationTranscriber`. A language whose `SpeechTranscriber` asset failed to install stays on `DictationTranscriber`. | `AppleSpeechModule.swift:12-53, 96-126` |

**How the keyboard routes a dictation:**

- **Warm session.** If the containing app's session is alive (`isWarmAvailable`), the Hex key dictates through
  the app. See `ios/HEXShared/KeyboardSurface+ViewModel.swift:40-48` (`dictatesThroughHex`) and
  `ios/HEXKeyboard/KeyboardViewController.swift:215-219`.
  - The app keeps an `AVAudioEngine` input tap running in the background (`UIBackgroundModes: audio`,
    `ios/project.yml:51-52`; `AudioBackend.swift:166-197`).
  - The session lasts 5 min, 15 min (the default) or 1 h (`ios/HEXShared/KeyboardBridge.swift:14-39, 529-533`;
    README:138-143).
  - Commands go through the App Group. The keyboard polls the app's snapshot at 25–30 Hz
    (`KeyboardViewController.swift:753-761`).
- **In-keyboard dictation.** Used when there's no warm session but there is a speech model and memory headroom
  (`KeyboardViewController.swift:1085-1116`).
- **Cold start.** Otherwise the keyboard opens the app with `coldStartURL` (`KeyboardViewController.swift:1231-1241`).

## 2. Where Hex's speed comes from

1. **No LLM pass after a keyboard dictation.** This is the big one (see §3). README:300-306 calls Apple
   Intelligence cleanup "Off by default", app-only, "within a 2 s budget".
2. **Capture starts on touch-down.** The key arms the microphone as the finger lands; a slide or cancel drops it
   (`KeyboardLocalDictation.swift:236-247`, `KeyboardViewController.swift:1274-1283`). **Keyfold already does
   this**: `micPressBegan` runs on `touchesBegan`.
3. **Capture page preloaded without the mic** after the first frame (`KeyboardLocalDictation.swift:168-183`).
   **Keyfold does this too**: `scheduleDeferredWarmup`, +0.35 s.
4. **Audio-session calls off the main thread** (`KeyboardLocalDictation.swift:312-333`). Keyfold makes none: it
   lets WebKit own the session.
5. **Batch finalize on a complete file.** This is not a speed trick. On the same Mac it is slower than our
   streaming finalize (§3). It does give the model the whole clip; see the accuracy note below.
6. **Warm session in the app.** The app's microphone is already open, so it skips WebKit's getUserMedia start.
   The app's analyzer is prepared ahead with `.lingering`.
7. **Measured latencies:** Hex publishes **no** on-device dictation latency. README:1545-1561 lists "on-device
   `SpeechTranscriber` / Neural Engine Parakeet latency" and "In-keyboard dictation's start time" as needing a
   physical iPhone. It logs `first audio +N ms after touch-down` and `transcribed in X s` lines to an App Group
   probe log (`KeyboardLocalDictation.swift:586, 705-745`).

## 3. Where our time goes (measured)

### ✓ → final transcript (speech only)

From ✓ until `finish()` returns. Three runs per clip; both builds run alternately in the same session.

| Clip (incl. silence) | Keyfold before | Keyfold after | Hex keyboard (batch `.transcription`, fresh analyzer) |
|---|---|---|---|
| 3.5 s | 35–72 ms; **117–138 ms for the first dictation in a process** | 37–47 ms (first in process 46 ms) | 70–73 ms |
| 7.9 s | 98–169 ms | 86–118 ms | 148–152 ms |
| 15.4 s | 145–161 ms | 147–182 ms | 234–249 ms |

- **First live text:** 1.08–1.10 s after the mic press, which is about 0.8 s after speech begins, before and after.
  - Without `fastResults` it is 3.6–8 s. Keep `.progressiveTranscription`.
  - Hex shows no live text.
- **Analyzer cold start in a fresh process (Mac):**
  - `bestAvailableAudioFormat` takes 74–89 ms the first time, then 1–4 ms.
  - `prepareToAnalyze` takes 29–72 ms the first time, then 3–10 ms.
  - On an iPhone, loading the model is reported to add up to 1.5–2 s when `prepareToAnalyze` isn't used
    (developer forums thread 794720). That is unverified here.
- **Is the analyzer re-created each dictation?** Yes, before and after: one analyzer serves one session.
  - Before: it was made at mic press with `.whileInUse`, so the model could unload between dictations.
  - After: one is prepared in advance with `.lingering`.
- **Do we wait for a final result after stop?** Yes, for `finalizeAndFinishThroughEndOfInput` plus the end of the
  results stream, with a 2.5 s deadline. Measured at 35–180 ms; the two finish within 5 ms of each other.
- **Classic `SFSpeechRecognizer` fallback:** it always slept 450 ms after ✓.
- **Accuracy note (not changed):** on the 3.5 s clip, streaming with `fastResults` finalized "Main Street a tree"
  where batch and non-fast streaming gave "at 3". The two longer clips were identical in every mode.

### Cleanup after the transcript (Apple Intelligence, Remove Fillers, the default)

Our `DictationCleaner`, prewarmed the way recording does it, run on the final transcripts above:

| Transcript | Before | After |
|---|---|---|
| 50 chars, clean | 619–711 ms | **0.3–1.2 ms** (model skipped) |
| 131 chars, clean | 751–766 ms (and it dropped "just": "I just finished" became "I finished") | **0.8–1.7 ms** (model skipped; "just" kept) |
| 276 chars, clean | 1224–1249 ms | **0.7–2.1 ms** (model skipped) |
| 61 chars, "Um, so I I think we should, uh, …" | — | 583–831 ms (model still runs) |

- **Cap:** `cleanupTimeout` is 4 s, so a slow model on a phone can add up to 4 s.
- **Unguided generation:** plain `respond(to:)` was about 20% faster than guided generation (~600 vs ~750 ms).
  It kept "just", but it gives no format guarantee. Not changed.

### Mic press → capturing

- This can't be measured in the simulator, where WebKit captures from a mock microphone.
- Keyfold already starts on touch-down and preloads the page.
- A new **`Capture timeline`** log line now gives the stages on a device (see below).

### Total, ✓ → text inserted, clean dictation (Mac)

| | Before | After | Hex keyboard |
|---|---|---|---|
| Speech finalize | 35–180 ms | 37–182 ms (cold first: 46 ms instead of 117–138 ms) | 70–250 ms |
| Cleanup (default on) | 620–1250 ms (cap 4 s) | ~0–2 ms | none |
| **Total** | **~0.7–1.4 s** | **~0.04–0.19 s** | ~0.07–0.25 s |

Expect an iPhone to be several times slower in absolute terms. The cleanup share should stay dominant, because it
is a generative model call.

## 4. What changed

| File | Function | Change |
|---|---|---|
| `AereKeyboard/DictationCleaner.swift` | `DictationCleanupFastPath.canSkipModel`, `DictationCleaner.immediateResult`, `process` | **Remove Fillers skips the model when the transcript has nothing for it to fix.** The check is conservative and goes to the model for: filler tokens; any word or 2–3-word phrase said twice in a row; stutters and cut-off words; dashes and ellipses; self-correction cues ("sorry", "I mean", "actually", "wait", …); 6+ words with no sentence end; any run of 25+ words without punctuation. English only, Remove Fillers only. A skipped transcript gets the rule-based pass (`FillerWordCleaner.clean`), which every model answer also gets. Turn it off with `DictationCleanupFastPath.isEnabled = false`. The app's Try It (`cleanOrFallback`) reports a skipped model as "built-in rules", not Apple Intelligence. |
| `AereKeyboard/KeyboardViewModel.swift` | `finishDictation(with:)` | If the post-processor has an `immediateResult`, the text is inserted in the same turn. There is no "Cleaning up…" step. Undo Cleanup still works. |
| `AereKeyboard/SpeechRecognitionBackends.swift` | `OnDeviceSpeechRuntime.prewarm`, `releasePrewarmed`, `makeBackend`, `makeAnalyzer`; `PreparedSpeechAnalyzer`; `AnalyzerSpeechBackend.init` | **The model is prewarmed while the keyboard is up.** 0.3 s after `prepare()` (after the first frame), an analyzer is made and `prepareToAnalyze(in:)` runs, gated on the 32 MB headroom rule, Full Access and not a password field. The next dictation takes it. After each dictation a new one is prepared. It is released on `viewDidDisappear` and on a memory warning, and no new one is warmed until the keyboard appears again (`keepWarm`). All analyzers use `.lingering`. The audio format is cached per model, so the first chunk is converted at once instead of queueing until `start` returns. In-process cost on the Mac is +1.6–1.7 MB; the model itself is in Apple's speech service. |
| `AereKeyboard/SpeechRecognitionBackends.swift` | `ClassicSpeechBackend.finish`, `OneShotSignal` | The classic fallback returns as soon as the recognizer reports `isFinal` (or an error), capped at the old 0.45 s, instead of always sleeping 0.45 s. |
| `AereKeyboard/WebViewDictationEngine.swift` | `stopAndTranscribe`, `userContentController(_:didReceive:)` | `stopAndTranscribe` now finishes the recognizer it started with, so a ✕ and a new start while the page stops can't finish the next dictation's recognizer (an old race). **Tail audio is kept.** Before, `isRecording` was cleared before the page was told to stop, so chunks already posted but not yet delivered (the last ~40–100 ms, often the end of the last word) were dropped. They now go to the recognizer until `stopCapture` returns. This is a small accuracy change, not a speed change. The `Transcribe` signpost now starts at ✓, so it includes the page stop. |
| `AereKeyboard/WebViewDictationEngine.swift` | `webViewWebContentProcessDidTerminate` | If iOS kills the capture page's WebContent process, the web view is dropped and the next start makes a new one. Before, the next start called into a dead page and failed. |
| `AereKeyboard/WebViewDictationEngine.swift` | `CaptureTimeline`, `start`, `evaluateStartJS`, page JS | One App Group log line per start, for device numbers: `Capture timeline: first audio +N ms after mic press (web view -…, page -…, start +…, getUserMedia N ms, started +…, first chunk +…)`. |
| `AereKeyboard/KeyboardViewController.swift` | `viewWillAppear`, `viewDidDisappear`, `didReceiveMemoryWarning` | `prepareRecognizer(warmUp:)` warms up only with Full Access and outside password fields. It is released on hide and on a memory warning. |

**Behaviour changes, stated plainly:**

- **Clean English transcripts with Remove Fillers no longer go to the model.** Any rewording the model used to
  make on clean text is gone; on our test clip that was dropping "just", which the prompt forbids. Everything
  the prompt asks it to fix still goes to the model.
- **The last ~40–100 ms of audio before ✓ is now transcribed.**

**Tests (new):**

- `AereKeyboardTests/DictationCleanupTests.swift`:
  - `DictationCleanupFastPathTests` (5 tests);
  - `DictationImmediateResultTests` (the view model inserts in the same turn without calling `process`).
- `AereKeyboardTests/KeyboardFeaturesUnitTests.swift`: `DictationSpeedTests` covers the one-shot wait
  (signal, early return, timeout), the classic cap, the prewarm policy, format-cache keys and the capture-timeline
  line.

**Reproducing the Mac numbers:**

- The harness is in the scratchpad (`speechbench/`). It compiles the real `SpeechRecognitionBackends.swift`,
  `OnDeviceSpeechModel.swift` and `DictationCleaner.swift` for macOS with small shims.
- `bench_baseline` and `bench_after` cover the speech path, `llmbench` and `llmbench_after` cover cleanup, and
  `microbench`, `variants` and `membench` cover analyzer phases, reporting options and memory.

## 5. Bigger options (not built)

| Option | How it works in Hex | Expected gain | Memory / disk | App Store risk | Effort | Recommendation |
|---|---|---|---|---|---|---|
| **Warm session in the containing app** ("Keep mic warm") | The app keeps an `AVAudioEngine` input tap alive in the background (`UIBackgroundModes: audio`) for 5 min–1 h. The keyboard sends start/stop through the App Group and polls the app's snapshot at 25–30 Hz. The app records with `AVAudioRecorder`, transcribes the WAV with a prepared `.lingering` analyzer, and returns the text. | Start only: it skips WebKit's getUserMedia and AudioContext start. That cost is unmeasured on device (Hex doesn't publish it either), probably 0.1–0.4 s. No finalize gain: our streaming finalize is already faster than Hex's batch. | Nothing in the keyboard. The app stays resident in the background. | Background audio for an idle open mic is a 2.5.4 grey area. The orange dot shows the whole time. The keyboard opens its containing app on a cold start (allowed through the responder chain, but fragile). Since iOS 26.4 the user must swipe back by hand. | Large (2–3 weeks: IPC, heartbeats, orphaned jobs, interruptions, routes) | **No, for now.** Measure the new `Capture timeline` on a device first. If getUserMedia start dominates, try the cheap options below first. |
| **Parakeet (FluidAudio / Core ML) in the app** | Opt-in engine in Hex's app. English Parakeet V2, or Ultra as an experiment. | Accuracy, not speed. RTFx is about 100× on a Mac, unmeasured on an iPhone. It still needs the warm session to reach the keyboard. | About 450–630 MB download, 1.2–1.4 GB to load. The keyboard can never hold it. | Same as the warm session, plus a large download | Large | No. Apple's model is the one Hex's keyboard uses too. |
| **Batch re-pass on stop** (keep streaming for live text, re-transcribe the WAV with `.transcription` on ✓) | Hex's keyboard is batch-only | Slower by 70–250 ms (Mac). It might fix fast-results mistakes like "a tree" vs "at 3". | Temporary WAV | None | Small–medium | Consider for accuracy, behind a setting, after a WER comparison |
| **Lower the cleanup cap** from 4 s to 2–2.5 s (Hex uses 2 s) | Hex: 2 s budget, app only | Caps the worst case of dictations that still go to the model | — | — | Trivial | Yes, after device `[Perf]` data shows the `Cleanup` p95 |
| **Unguided cleanup generation** | — | About 20% off each model call | — | — | Small, but needs an output guard against preambles | Maybe, with tests |
| **getUserMedia without voice processing** (`noiseSuppression`/`autoGainControl` false, as in Hex) | Hex turns all three off | Possibly a faster mic start (no voice-processing unit) and the raw audio the model is trained on. Changes the audio. | — | — | Trivial to try | A/B it on a device with the `Capture timeline` line |
| **16 kHz AudioContext** | — | Skips our resample and sends 3× less base64 over IPC (small CPU gain) | — | — | Small | Low priority |

## 6. Not verified

- **iPhone numbers.**
  - The simulator can't run `SpeechTranscriber` or a real microphone.
  - Look at the `[Perf]` line (p50/p95 of `DictationStart`, `FirstPartial`, `Transcribe`, `Cleanup`) and the new
    `Capture timeline` and `SpeechAnalyzer prewarmed in N ms` lines in the app's Developer log.
- **Whether `prepareToAnalyze` in a keyboard extension saves the 1.5–2 s reported for cold iPhone model loads.**
- **Whether keeping one prepared analyzer while the keyboard is visible costs noticeable system memory or battery.**
  It is released when the keyboard hides.

## 7. Live text (2026-11-22)

The question: "The live dictation pops up slowly. Make it as fast as possible, and make it flow into the Scribble
animation."

**What was slow.**

- **SpeechTranscriber delivers live words in bursts.** With `.progressiveTranscription` (volatile + fast
  results) it runs about once every 0.94 s and then reports 4–6 words within a few milliseconds. A spoken word
  reached the note 653–811 ms later at p50, and 1.07–1.14 s later at p90. That cadence comes from the model, not
  from us:
  - Audio chunk size changes nothing. 2048, 1024 and 512 samples were all within 20 ms of each other.
  - Contextual strings change nothing. 0, 50 and 100 strings were within 10 ms.
  - Without `fastResults` it is much worse (2–3.5 s).
- **The bar showed each burst at once.** The caption was a plain `Text`, centred on the note, so a burst of words
  popped in.
- Not slow: the main-actor path. The results task, engine, `@Published partialText` and SwiftUI all run in the
  same turn. An update cost 0.7 ms to reach layout. Nothing throttled or debounced it.

**Measured.** This uses a new harness, `partialbench`, in the session scratchpad. It compiles the real
`SpeechRecognitionBackends.swift` and streams `say` clips in real time in 48 kHz chunks. It times each word's
first appearance in the partial transcript against the word's end time, which comes from a time-indexed batch
pass.

| Clip | Main model only: word lag p50 / p90 | With the live companion | Update gap | ✓ → text (only / with) |
|---|---|---|---|---|
| 3.7 s, 11 words | 811 / 1111 ms | **432 / 529 ms** | 0.94 s → 0.25 s | 61 / 62 ms |
| 8.1 s, 24 words | 653 / 1144 ms | **526 / 649 ms** | 0.94 s → 0.25 s | 114 / 116 ms |
| 15.6 s, 51 words | 691 / 1068 ms | **324 / 536 ms** | 0.94 s → 0.25 s | 21 / 106 ms |

- The final text was identical with and without the companion on all three clips.
- On the 3.7 s clip, the first word appeared 474 ms → 175 ms after it ended. On the others, the first word is a
  short "I" and moved 650 → 615 ms.
- `DictationTranscriber` on its own would be just as fast. But its final text is worse: no punctuation, "needs more
  detailed", "on boarding".

**What changed.**

| File | Change |
|---|---|
| `Shared/OnDeviceSpeechModel.swift` | `liveCompanion(for:)`: `DictationTranscriber` in the same language when the main model is `SpeechTranscriber`. `install` also fetches it, quietly, in the background and separately, so it never blocks or fails the main install. |
| `AereKeyboard/SpeechRecognitionBackends.swift` | **One analyzer, two modules.** `AnalyzerSpeechBackend` runs the companion on the same audio stream: one capture, one conversion, one `prepareToAnalyze`, and a format that suits both. Its results drive `onPartial`; `SpeechTranscriber`'s results are still what `finish` returns. The live text falls back to `SpeechTranscriber` until the companion has text, or once it fails (`LiveTranscriptChoice`). `onPartial` now fires only when the shown text changes. The prewarm, format cache and `takePrewarmed` include the companion. The companion is used only if its model is already installed, and if it is downloadable the keyboard starts the download once, the same way it does for the main model. If the two-model analyzer fails to start, the companion is dropped for the rest of the process. Turn it off with `OnDeviceSpeechRuntime.usesLiveCompanion = false`. |
| `AereKeyboard/ScribbleInkGeometry.swift` | `LiveCaptionReveal` (pure, time-driven). New characters are written on left to right with a 2.5-character soft edge. Writing starts on the next frame. Any backlog is finished within 0.16 s of the latest update, at no less than 55 characters per second. Written characters never dim. A revision swaps them in place, and only text beyond them is written. A long transcript lays out only its last ~160 characters. |
| `AereKeyboard/KeyboardView.swift` | `ScribbleLiveCaption`. The Scribble caption is trailing-aligned, so the words end under the pen's cursor and flow left as new ones are written. An explicit ~60 Hz `TimelineView` schedule runs only while something is being written. Reduce Motion shows the text at once. The caption is built from plain `Text` runs: an `AttributedString` version cost ~14 ms on the first caption's frame. The other styles' captions are unchanged. |

**Not verified on an iPhone.**

- **The companion's cost.** Two models run in Apple's speech service during a dictation. That doesn't count
  against the keyboard's jetsam limit (the process footprint was +0.1–0.3 MB on the Mac), but battery, thermals
  and contention on a phone are unmeasured. If it shows up, set `usesLiveCompanion = false`.
- **Whether `DictationTranscriber`'s asset is on most iPhones.** It downloads once, on demand. Until then the main
  model drives the live text, written on smoothly as above.
- **Kept as is:** the capture chunk (2048 samples) and the order of `setContext` / `start`. Neither moved the
  numbers.
