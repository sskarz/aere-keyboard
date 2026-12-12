# Hex (anomalyco/hex) study + on-device STT for Keyfold — research report (2026-11-21)

Clone: `/tmp/scratchpad/hex` (depth 1, nothing built or run). Hex is MIT licensed (`LICENSE`, © 2026 Christopher Langton), so code can be borrowed with attribution.

## TL;DR

- **Hex has already built what Keyfold is building.** Besides the desktop app, the repo has a full iOS app (`ios/HEXMobile`), a **custom keyboard extension** (`ios/HEXKeyboard`) and widgets. Its in-keyboard dictation uses **the same trick Keyfold uses**: a hidden `WKWebView` with `getUserMedia`. The difference is what runs after capture. Hex hands the audio to **Apple `SpeechAnalyzer` (iOS 26+) inside the keyboard process**, and gates each start on `os_proc_available_memory()`. When memory is short, or the language model isn't installed, it "bounces" to the app.
- **Engine recommendation:** use `SpeechAnalyzer` + `SpeechTranscriber` **in the extension** as the default on iOS 26+. Fall back to `DictationTranscriber` for languages `SpeechTranscriber` lacks, and keep your current `SFSpeechRecognizer` path for iOS < 26. The model runs outside your process, so it doesn't count toward the keyboard's jetsam limit. Treat Parakeet (FluidAudio) as an optional **container-app** engine for a "max accuracy" mode. It needs about 1.4 GB to load, so it can never run in the keyboard.
- **Foundation Models:** Hex only calls it from the app, never from the keyboard. Apple's engineers have said extensions and background processes get rate-limited on battery. If you add LLM cleanup, make it optional and best-effort: a 2 s budget, an output guard, and silent fallback. Verify on a device.

---

## 1. What Hex is

### Platforms and architecture
- **Desktop (macOS, Windows, Linux):** a Rust app (`src/*.rs`, its own "Rune" UI and wgpu HUD). Speech runs through **transcribe.cpp/ggml GGUF models**, using Metal on macOS and Vulkan elsewhere (`Cargo.toml`, patched `anomalyco/transcribe.cpp`), plus Apple Speech on macOS (`src/apple_speech.swift`). You hold a hotkey, speak and release, and it pastes at the cursor (`README.md`).
- **iOS (Swift, deployment target iOS 18, FluidAudio 0.15.5 pinned):** `ios/project.yml`, `ios/Package.resolved`. It has four targets:
  - `HEXMobile`: the container app. It owns recording, Parakeet, Foundation Models cleanup, the warm session, Live Activity and App Intents.
  - `HEXKeyboard`: the keyboard extension. It has a full QWERTY, spatial autocorrect, swipe and emoji, plus in-keyboard dictation (`KeyboardLocalDictation.swift`).
  - `HEXShared`: code shared by both. This includes the dictation pipeline, transcript formatting, vocabulary, the App Group bridge, and the language and asset logic.
  - `HEXWidgets`: a Control Center control and the Live Activity.
- **Android:** a parallel app exists (`android/`). Not relevant here.

### How the iOS keyboard captures audio and where the model runs (`ios/README.md` lines 1–33, `HEXKeyboard/KeyboardLocalDictation.swift`)
1. **In-keyboard path (iOS 26+, Full Access).**
   - A hidden `WKWebView` page calls `getUserMedia` with echoCancellation, noiseSuppression and AGC all turned off. It feeds a `ScriptProcessor(4096)`, converts to Int16, base64-encodes, and posts the PCM to Swift. Swift writes a temporary WAV (`KeyboardPCMFile`).
   - On stop, it builds a `SpeechAnalyzer(modules: [SpeechTranscriber(preset: .transcription)], options: .init(priority: .userInitiated, modelRetention: .whileInUse))` and calls `analyzer.start(inputAudioFile:finishAfterFile: true)`. That is **batch**, not streaming.
   - Custom vocabulary and learned fixes are passed as `AnalysisContext.contextualStrings[.general]`.
   - The web view preloads **without the mic** when the keyboard appears, so no orange dot shows until you dictate.
   - Capture **starts on touch-down** of the Hex key. A slide to the style menu drops it.
2. **Memory gating.** In the README's words, iOS ends a keyboard that passes its memory limit, "about 60–90 MB depending on the model".
   - Hex needs **32 MB of headroom for the first dictation and 24 MB for later ones** (`startHeadroomNeeded` / `restartHeadroomNeeded`, via `os_proc_available_memory()`).
   - Measured in the simulator: the keyboard rests at about 18.5 MB. The first dictation peaks around **32 MB, about 13 MB more**, and later dictations add 1–5 MB (README "In-keyboard dictation memory").
   - That small delta is the empirical proof that the SpeechAnalyzer model does not live in the extension's footprint.
3. **Warm session (any iOS).**
   - The container app keeps an `AVAudioEngine` input tap alive in the background (`UIBackgroundModes: audio`) for Off/5m/15m/1h (default 15 m).
   - The keyboard sends commands through the App Group `group.anomaly.hex.mobile` (UserDefaults keys such as `keyboard.command` and `keyboard.snapshot`) and Darwin notifications (`KeyboardBridge.swift`).
   - The app records, transcribes and heartbeats the snapshot every ≤0.6 s. The keyboard treats a heartbeat older than 6 s as an orphaned job.
4. **Cold start (before iOS 26, low memory, or a missing model).**
   - The keyboard opens `hex-dictation://keyboard/record?...`. `extensionContext.open` doesn't work from keyboards, so it walks the responder chain to `UIApplication` (`ContainingAppOpener.swift`).
   - The app opens a 10 s handoff window and starts recording, and shows a "Swipe bar to return" cue. iOS 26.4 broke automatic return to the host app; see §3.
5. **Engines in the app.**
   - Apple `SpeechTranscriber`/`DictationTranscriber` on iOS 26+.
   - **FluidAudio Parakeet TDT v2** (English, iOS 18+, only on iPhones with ≥6 GB RAM).
   - Experimental **Parakeet Ultra** (multilingual, 632 MB).
   - `SFSpeechRecognizer` on-device before iOS 26 (`SpeechEngineChoice`).

### Hex STT stack
| Where | Models | Runtime | Size / RAM | License |
|---|---|---|---|---|
| iOS app | Parakeet TDT 0.6B **v2** (English) | FluidAudio 0.15.5 → Core ML/ANE | Encoder 425 MB on disk (6-bit palettized); compiled to 1.19 GB of fp16; Hex reserves **1.4 GB** to load (`ParakeetTranscriber.swift`); only on ≥5 GB `physicalMemory` | Model CC-BY-4.0; FluidInference Core ML conversion CC-BY-4.0 |
| iOS app (experimental) | **Parakeet Ultra** (Moondream's post-train of TDT v3, 25 languages) | Hex's own loader on FluidAudio v3 `AsrModels` | **632 MB** download, SHA-256 checked, resumable `.partial`, needs 1.5 GB free; Mac-measured 7.5% WER on mixed Dutch-English vs 26.9% for Apple Speech | CC-BY-4.0 |
| iOS app + keyboard | Apple `SpeechTranscriber` / `DictationTranscriber` | Speech framework, system-managed assets (`AssetInventory`) | 0 MB in the app bundle; system download per locale | Apple |
| iOS keyboard (optional) | BERT L-4/H-512 filler/self-correction **tagger** | Core ML int8 | 28.5 MB, 150 ms budget | Apache-2.0 base |
| Desktop | Parakeet Unified English (default, streams while you talk), Parakeet v2/v3, Cohere Transcribe, Whisper large-v3-turbo, Qwen3-ASR 0.6B, SenseVoice Small, Nemotron 3.5 ASR, Granite Speech 5.0, language-specific Whispers, user GGUF | transcribe.cpp (ggml) | first-run download from Hugging Face | various |

**Model download flow (iOS).**
- Apple assets go through `AssetInventory`, with reservations kept under `maximumReservedLocales`.
- A download whose progress hasn't moved for 60 s is abandoned. If `SpeechTranscriber`'s asset never arrives ("asset not found"), Hex installs the same language on `DictationTranscriber` and stays on it for 3 days.
- If the keyboard can't install a model itself, it says "Open Hex to download English" and bounces (`SpeechModelInstall.swift`, `SpeechModelNeedsHex`).
- Parakeet downloads through FluidAudio's `ModelHub.download`, with a 90 s stall limit, then a Core ML compile that reports no progress. `ParakeetLoadGuard` stops Hex reloading Parakeet after a launch that was killed mid-load.

---

## 2. Hex's user-facing features, with a verdict for Keyfold

Keyfold file names refer to `AereKeyboard/`, `Aere/` and `Shared/`.

| # | Hex feature (source) | Adopt? | Why | Implementation sketch for Keyfold |
|---|---|---|---|---|
| 1 | **In-keyboard SpeechAnalyzer engine with memory gating** (`KeyboardLocalDictation.swift`) | **Yes (top)** | Better accuracy and punctuation than `SFSpeechRecognizer`, and no per-app Speech permission prompt on iOS 26 (Hex notes SpeechAnalyzer runs without Speech Recognition authorization). The model is out of process. | Add `SpeechAnalyzerDictationEngine` beside `WebViewDictationEngine.swift`, keeping the web-view capture. Two options. **Streaming:** push 16 kHz `AVAudioPCMBuffer`s into `AsyncStream<AnalyzerInput>`, call `analyzer.start(inputSequence:)` with `SpeechTranscriber(locale:, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])`, and render volatile text in the suggestion bar. **Batch:** like Hex, which is simpler and more robust. Check `os_proc_available_memory()` against 32/24 MB before starting. Keep the `SFSpeechRecognizer` path behind `if #unavailable(iOS 26)`. |
| 2 | **Touch-down pre-arm + push-to-talk** (Hex key: tap toggles, a still 0.35 s hold is PTT and release commits; `HexKeyGesture`) | **Yes** | Removes start latency (the first words aren't clipped) and gives one-gesture dictation. | In `KeyboardViewModel.startDictation()` and the suggestion-bar mic: on touch-down call `engine.arm()` (start `getUserMedia` silently). Tap keeps it and opens the waveform UI. Hold ≥0.35 s gives a haptic and PTT mode; release equals ✓. Cancel or slide-off calls `discard()`. Add a 3 s armed timeout so a lost touch never leaves the mic open. |
| 3 | **Preload web view at keyboard show, without the mic** | Yes (if not already) | First dictation starts much faster, and no orange dot appears. | `KeyboardViewController.viewWillAppear` → `WebViewDictationEngine.preload()` only when Full Access is on and memory headroom > 32 MB. |
| 4 | **Held dictation + "Paste dictation" recovery** (`keyboard.heldDictation`, 30 s same-field and 10 min chip) | **Yes** | iOS kills or hides keyboards mid-dictation. Without this, users lose speech. | On `viewWillDisappear` during recording: stop capture, finish transcription, write `{text, documentIdentifier, ts}` to the App Group (`Shared/AppGroupConfig.swift`). On the next appear, insert it if it's the same field within 30 s; otherwise show a "Paste dictation" suggestion chip for 10 min. |
| 5 | **Job watchdogs**: 6 s of silence finishes; 2 min stuck transcription gives up; resume a suspended `AudioContext` every 250 ms | **Yes** | Robustness against calls, alerts and suspended WebAudio. | JS side: `setInterval(resume)` in the page inside `WebViewDictationEngine.swift`. Swift: a `lastProgressAt` watchdog in the engine. |
| 6 | **Transcript pipeline / styles** (`TranscriptFormatter`, `DictationPipeline`, `SpokenPunctuation`, `SpokenLists`, `SpokenCleanupRules`): Polished / Casual / Notes / Verbatim; spoken punctuation ("comma", "new line"), list formatting, spoken "@" emails, counts, filler trimming, End with a period, Lowercase | **Yes (high)** | This is where most perceived quality comes from, it is pure Swift with no memory cost, and Hex's guard lists (62–141 prose sentences that must not change) are good test fixtures. | New `Shared/DictationPipeline.swift`, run after the final transcript and before `insertTextHandler`. Start with Polished and Verbatim, spoken punctuation for English, filler removal (um/uh) and list markers. Port Hex's test sentences into `AereKeyboardTests` (MIT). |
| 7 | **Cursor-aware insertion** (mid-sentence: lowercase the first word unless it's "I", an acronym, or a name per `UITextChecker`; smart leading space) | **Yes** | Dictating into the middle of a sentence looks native. | Keyfold already adds a leading space (`KeyboardViewModel.swift` around line 1175). Extend it with `documentContextBeforeInput` checks for `.!?…\n`, and lowercase the first token using `UITextChecker` for name detection. |
| 8 | **Custom vocabulary** (≤100 terms): passed as recognition hints, a post-transcription spelling rewrite across case, spaces and hyphens, never autocorrected away, completions in the bar, "Add to vocabulary" by long-pressing a bar word | **Yes (high)** | One list improves dictation, autocorrect and swipe together. Keyfold already has the language model and autocorrect to plug it into. | App Group list (`Shared/`). Engine: `AnalysisContext().contextualStrings[.general] = terms` (or `SFSpeechRecognitionRequest.contextualStrings` before iOS 26). Pipeline: a `VocabularySpelling` rewrite before and after formatting. Autocorrect: treat terms as protected and boosted in `AutocorrectDecoder.swift` / `LanguageModel.swift`. UI: a long-press on the bar word in `KeyboardView.swift`. App editor in `Aere/SettingsPages.swift`. |
| 9 | **Learn from dictation edits** (`DictationEditTracker`, `DictationEditInference`): diff what was inserted against what the user ended up with; a substitution seen twice and never contradicted is applied automatically and also added to hints | Yes (medium) | Personalised fixes for names and jargon, and it stays on device. | Track the inserted span by surrounding context. On `textDidChange` and keyboard hide, diff word by word. Store pairs with counts in the App Group and apply them in the pipeline before vocabulary. Settings shows each learned fix with a toggle plus "Delete what Keyfold learned". |
| 10 | **Dictation language picker + asset handling** (Automatic = first preferred language Apple supports; chips in the bar; `DictationTranscriber` fallback; "model not installed → open app to download") | Yes | Keyfold uses `Locale.current` only, which fails for bilingual users and for uninstalled assets. | A language chip next to the waveform in the bar. `AssetInventory.assetInstallationRequest(supporting:)` in the **app** during onboarding (the keyboard can also install, but large downloads are better done in the app). Persist `settings.dictationLanguage` in the App Group. |
| 11 | **Filler / self-correction cleanup** (rules; optional BERT tagger 28.5 MB; optional Foundation Models with a 2 s budget and a guard that rejects outputs dropping negations or adding words) | Partly | Rules are free. The 28.5 MB tagger is too heavy for a ~60 MB keyboard alongside the UI (Hex loads it on demand). The LLM pass is risky in an extension (§4). | Phase 1: rule-based ums and "X, actually Y" in the pipeline. Phase 2 (optional): a Foundation Models "clean up" toggle that runs only when `SystemLanguageModel.default.availability == .available`, with a timeout and the `TranscriptCleanupGuard`-style negation check. |
| 12 | **Audio-session hygiene**: `setAllowHapticsAndSystemSoundsDuringRecording(true)`; after WebKit's `videoChat` capture ends, activate and deactivate a session with `.notifyOthersOnDeactivation` so music resumes; Bluetooth/wired mic choice via `getUserMedia({deviceId})` | **Yes** | WebKit pauses the user's music and never resumes it. Key haptics go silent while recording. | In `WebViewDictationEngine.stop()`: after a 0.5 s delay, `AVAudioSession.setActive(true)` then `setActive(false, options: .notifyOthersOnDeactivation)`. Set the haptics flag once on a background queue (not on the main thread at first frame). |
| 13 | **Warm session in the container app** (background `AVAudioEngine` keepalive, App Group commands, heartbeat snapshot) | Later / optional | Only needed to run models that can't live in the extension (Parakeet), or before iOS 26. It costs battery, shows the orange dot all the time, and is fragile. | `Aere/`: an `AudioKeepalive` service with `UIBackgroundModes=audio`. Commands and results go through `AppGroupConfig` plus `CFNotificationCenterGetDarwinNotifyCenter`. The keyboard polls the snapshot with a heartbeat and treats >6 s as dead. |
| 14 | **Action Button / Control Center / Live Activity** (`AudioRecordingIntent` + `ControlWidget`: dictate, then copy to clipboard) | Nice-to-have | Lets people dictate without the keyboard, using a public API. | A new widget extension target plus `AppIntents` in the app. |
| 15 | **History / paste last** (desktop: searchable 7-day history and ⌥⇧V paste-last; iOS: the 10 min "Paste dictation" chip) | Yes (light) | Recovering a dictation the host app dropped is a frequent need. | A ring buffer of the last 20 transcripts in the App Group (auto-expire after 7 days, opt-out). A "Recent dictations" list in the app; long-press the mic in the keyboard for "Paste last". |
| 16 | **Sound feedback** (desktop start/stop/done/error tones) | **No, use haptics** | Tones in a keyboard get recorded, and they fight host audio. | Light haptic on start/PTT; success haptic on commit. `UIDevice.playInputClick()` only for keys. |
| 17 | **Auto-start on keyboard switch** (`KeyboardSwitchGuess`) | Maybe | Useful for a dictation-first mode. Hex itself marks the heuristic unproven on device. | Behind a setting, start 0.8 s after appear only if the same `documentIdentifier` came back within a short time. |
| 18 | **Translate what I say** (Apple Translation framework) | Later | On-device, but extra scope and language-pack downloads. | `TranslationSession` in the app; pass results through the App Group. |
| 19 | **Full Access state reporting** (the keyboard writes `fullAccessOn/Off` to the App Group plus a Darwin notification; the app's setup shows live status) | Yes | Keyfold has `KeyboardStatusMonitor.swift`. Hex's "only trust off if reported since foreground" rule avoids stale state. | Extend `Shared/KeyboardSetupStatus.swift`. |
| 20 | **GPU "Dot Scope" visualiser** | No | Keyfold already has its own streak view, and Metal in the keyboard costs about 3.5 MB of GPU memory (Hex only mounts it while recording). | Keep `DictationStreakView`, but mount it only while recording, as Hex does. |
| Not applicable | Desktop hotkeys/chords, Caps Lock dictation, Annotate, Meetings, local API/SDK, OpenCode rewrite, GGUF own models, paste-target logic, Hinglish | No | Desktop-only, or out of scope for on-device App Store keyboards. | — |

---

## 3. On-device STT landscape (late 2026)

| Engine | Accuracy (published) | Speed | Download / RAM | Streaming | License | Swift | In a keyboard extension? |
|---|---|---|---|---|---|---|---|
| **Apple SpeechAnalyzer + SpeechTranscriber** (iOS 26+) | LibriSpeech clean 2.12% / other 4.56% WER (Inscribe, M2 Pro) [gigazine](https://www.gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/). Argmax's long-form conversational test: 14.0 vs WhisperKit small.en 12.8 [argmax](https://www.argmaxinc.com/blog/apple-and-argmax). 9to5Mac: more accurate than Parakeet v2 on its clip, but slower [9to5mac](https://9to5mac.com/2025/07/03/how-accurate-is-apples-new-transcription-ai-we-tested-it-against-whisper-and-parakeet/) | About 2× faster than Whisper large-v3-turbo on a Mac [MacRumors](https://www.macrumors.com/2025/06/18/apple-transcription-api-faster-than-whisper/). Finalization lag about 1.5–2 s after speech ends without `prepareToAnalyze` [forum](https://developer.apple.com/forums/thread/794720) | **0 MB in the app.** System asset per locale. Apple: the model "operates outside of your application's memory space" ([WWDC25 session 277](https://nonstrict.eu/wwdcindex/wwdc2025/277/), [AssetInventory](https://developer.apple.com/documentation/speech/assetinventory)) | Yes (`.volatileResults`) | Apple OS | Built in | **Yes.** Hex ships it in-keyboard: about 13 MB delta on first dictation, iOS 26+, Full Access |
| Apple **DictationTranscriber** (iOS 26+) | Same models as system dictation; covers more locales (nb, da, sv, he, pl, cs, el, uk); less or no punctuation in some locales (Hex) | Similar | System asset | Yes | Apple | Built in | Yes (Hex fallback) |
| **Parakeet TDT 0.6B v2** (English) via FluidAudio | Open ASR average **6.05%**; LS clean 1.69 / other 3.19 [HF](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2) | About 110–150× real time on M-series ANE [FluidAudio benchmarks](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md). iPhone compile: encoder 3.4 s cold, 0.16 s warm (16 Pro Max); 4.4 s cold (iPhone 13) | About 450–480 MB download; **≈1.2–1.4 GB resident** while loading (Hex measurement) | Batch (chunked); FluidAudio also offers streaming variants | Model CC-BY-4.0; FluidAudio Apache-2.0 (verify at the [repo](https://github.com/FluidInference/FluidAudio)) | SPM `FluidAudio` | **No.** Container app only, ≥6 GB iPhones |
| **Parakeet TDT 0.6B v3** (25 European languages) | Open ASR average **6.34%**; LS 1.93 / 3.59 [HF](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3). FluidAudio Core ML: LS 2.27 / 4.12 | 149× (M5 Pro) | About 480 MB (Ultra about 630 MB, LS 2.13 / 3.81) | Batch | CC-BY-4.0 | FluidAudio | **No.** The A16 int8-encoder load failure ([#828](https://github.com/FluidInference/FluidAudio/issues/828)) is reported for Parakeet Unified; use the fp16 encoder on iOS |
| **Parakeet Unified EN 0.6B** (FluidAudio) | LS clean 2.15% batch / 2.21% streaming, with punctuation | 123× batch / 29× streaming (M5 Pro) | About 0.6B parameters, int8 or fp16 encoder | **Yes** | CC-BY-4.0 | FluidAudio | No |
| **Nemotron Speech Streaming 0.6B / Nemotron 3.5 ASR** | LS clean 2.46–2.71% across 560–2240 ms chunks | 40–94× (M5 Pro). One Core AI port reports about 53 ms per chunk on an iPhone 17 Pro GPU [HF](https://huggingface.co/mlboydaisuke/Nemotron-3.5-ASR-Streaming-CoreAI) | 422–564 MB encoder | **Yes, true cache-aware streaming** | OpenMDW-1.1 [HF](https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b) | FluidAudio | No |
| Parakeet EOU 120M (FluidAudio) | LS clean 4.88% at 320 ms chunks | 19× (M2) | Smaller, but still well over 100 MB once loaded (estimate) | Yes, with end-of-utterance detection | CC-BY-4.0 | FluidAudio | Unlikely (the budget is about 30–40 MB after UI) |
| **WhisperKit large-v3-turbo** (632 MB compressed) | LS clean 1.96%, Earnings22 12.35% after compression; paper headline 2.2% WER, 0.46 s hypothesis latency (M3 Max) [arXiv](https://arxiv.org/html/2507.10860v1) | One iPhone 15 Pro Max benchmark entry: "speed 8.71" (metric unclear) [dashboard](https://huggingface.co/spaces/argmaxinc/whisperkit-benchmarks) | 600–950 MB; RAM under 1–2 GB | Yes (LocalAgreement) | MIT ([repo](https://github.com/argmaxinc/WhisperKit)) | SPM `WhisperKit` | **No** |
| WhisperKit distil / small / base / tiny | small.en 12.8 vs base.en 15.2 on Argmax's long-form test | Fast | Tiny ~40–75 MB, base ~150 MB, small ~460 MB | Yes | MIT | WhisperKit | Tiny is borderline at best; not worth it, since Apple's engine beats it at 0 MB |
| **Moonshine v2 streaming** (Tiny 34M / Small 123M / Medium 245M) | Open ASR average 12.01 / 7.84 / **6.65%** [HF](https://huggingface.co/moonshine-ai/moonshine-streaming-tiny), [arXiv 2602.12241](https://arxiv.org/html/2602.12241) | Built for edge latency (sliding-window encoder, 80 ms lookahead) | Tiny about 34–44M parameters | **Yes** | MIT (English models; check non-English terms) | SPM [`moonshine-swift`](https://github.com/moonshine-ai/moonshine-swift) (`MoonshineVoice`, v0.0.49) | Tiny might fit, but it is less accurate than Apple's engine; no reason to pick it over SpeechAnalyzer |
| Leaderboard leaders (server-class) | Nemotron 3.5 Transcribe 5.33%, Cohere Transcribe 2B, Canary-Qwen 2.5B 5.63% ([Open ASR](https://github.com/huggingface/open_asr_leaderboard), [paper](https://arxiv.org/html/2510.06961v1)) | — | 1–2.5B parameters | — | various | — | No (too large for iPhone dictation) |

Caveat: almost every published RTFx is measured on M-series Macs. Real iPhone numbers for Parakeet, WhisperKit and SpeechTranscriber are scarce. Hex's README also lists on-device Parakeet latency as "requires a physical iPhone".

---

## 4. Memory limit, architecture options, and Foundation Models

### Keyboard extension memory
- Apple doesn't document the number.
  - Community figures for keyboards range from 30 to 48 MB ([forum 826851](https://developer.apple.com/forums/thread/826851)); older reports say about 30 MB.
  - Hex's tester data says the limit is "about 60–90 MB depending on the model" (4 GB iPhones hit it).
- Design for **≤ ~45 MB peak**, and gate on `os_proc_available_memory()` rather than a constant, as Hex does.
- Log `phys_footprint` and `ledger_phys_footprint_peak` (Hex's `KeyboardProbeLog.memory()` is a drop-in helper).

### Which engines can run inside the extension
- **SpeechAnalyzer: yes.** The model runs out of process (Apple WWDC25 277), and Hex measured only about 13 MB of growth. This needs iOS 26+ and Full Access (microphone via WebKit, plus App Group).
- **SFSpeechRecognizer on-device: yes.** Keyfold does this today; it also runs out of process.
- **Parakeet, WhisperKit (any useful size), Nemotron, Moonshine Small/Medium: no.** Their Core ML weights are mapped into your process and are tens to hundreds of times over budget.

### App-Store-safe architectures for heavy models
1. **Container-app warm session** (Wispr Flow "Flow sessions", Hex "Keep mic warm", Superwhisper).
   - The keyboard taps the mic. If no session is alive, it opens the app by URL scheme (via the responder chain to `UIApplication`).
   - The app starts `AVAudioEngine` with `UIBackgroundModes: audio` and stays alive in the background for N minutes.
   - The keyboard sends start, stop and cancel through App Group UserDefaults plus Darwin notifications. The app transcribes and writes the result plus a heartbeat snapshot. The keyboard inserts it with `textDocumentProxy.insertText`.
   - Since **iOS 26.4 there is no public way to return to the host app automatically**. DTS answered "No" to host-app identification APIs ([forum 826851](https://developer.apple.com/forums/thread/826851)). Wispr and Superwhisper now show "swipe back" instructions ([Wispr](https://docs.wisprflow.ai/articles/6269634092-adapting-to-ios-26-4), [Superwhisper](https://superwhisper.com/docs/common-issues/ios-26-keyboard-changes)).
   - Downsides: an app hop on cold start, a persistent orange dot, battery cost, and iOS suspending the background app (see [forum 800500](https://developer.apple.com/forums/thread/800500)).
2. **In-keyboard capture via a WKWebView `getUserMedia` stream, plus an out-of-process OS model** (Hex iOS 26, Keyfold today). No app hop and no persistent mic. This is the best UX available. Hex ships it on TestFlight; whether App Review accepts it at scale is not proven by that alone.
3. **Action Button / Control Center `AudioRecordingIntent` + Live Activity → clipboard** (Hex). Has no keyboard memory problem, but requires pasting by hand.

### Foundation Models (`LanguageModelSession`) from a keyboard extension
- **Availability check:** `SystemLanguageModel.default.availability`, with cases `.available` and `.unavailable(.deviceNotEligible | .appleIntelligenceNotEnabled | .modelNotReady)`, plus `supportsLocale(_:)`. Hex wraps these in `HEXMobile/TranscriptCleanup.swift` and weak-links the framework (`-weak_framework FoundationModels` in `project.yml`).
- **Hex deliberately doesn't run it in the keyboard.** The keyboard pipeline comment reads "The app's steps (but Apple Intelligence's cleanup)" (`KeyboardLocalDictation.swift` line 570, `DictationPipeline.swift` line 89).
- **No official extension restriction exists.** Share extensions are shown using it ([Kodeco](https://www.kodeco.com/49841134-using-apple-foundation-models-to-summarize-text)).
- **But rate limiting applies.** An Apple engineer said it applies to background processes on battery. A Safari app extension hit limits after 4 requests 30 s apart, and Apple called on-power limiting a known bug ([forum 789788](https://developer.apple.com/forums/thread/789788)). Foreground UI apps have no rate limit ([forum 787737](https://developer.apple.com/forums/thread/787737)). iOS 27 documents `LanguageModelError.rateLimited` ([docs](https://developer.apple.com/documentation/foundationmodels/languagemodelerror/ratelimited(_:))).
- **Whether a keyboard counts as "foreground" is unverified.** Test it on a device, on battery, with repeated calls.
- **Memory:** inference happens in a system process, so the extension mainly pays for framework and session overhead. This is not documented; measure it.
- **Context window:** 4,096 tokens shared between input and output on the iOS 26 model. WWDC26 shows `model.contextSize` (iOS 26.4+ API) returning 8,192 on the newer model ([WWDC26 241](https://developer.apple.com/videos/play/wwdc2026/241/)). Read `contextSize` at runtime.
- **Latency:** Hex's budget is **2 s** with `temperature: 0.2` and `maximumResponseTokens: 1024`, and it drops late answers. Use `respond`, not streaming, in a background-ish process (Apple's advice).
- **Recommendation:** optional "AI cleanup" in the keyboard. Run it only when available, with a 2 s timeout, a guard that rejects outputs dropping negations or changing too many words, and silent fallback to the rule pipeline. If rate-limited, back off for 60 s.

---

## 5. Recommendation

**STT engine.**
- Adopt **Apple SpeechAnalyzer + SpeechTranscriber** (with `DictationTranscriber` fallback per locale) as Keyfold's default on iOS 26+.
- Keep the current `SFSpeechRecognizer` on-device path for iOS < 26.
- Add **FluidAudio Parakeet TDT v2/v3** only later, as an opt-in "Max accuracy" engine on ≥6 GB iPhones. It would run in the **container app** through a warm session with App Group and Darwin IPC, accepting the cold-start app hop and the manual swipe back since iOS 26.4.
- Skip WhisperKit and Moonshine. They are no better than Apple's engine at a size an extension can hold, and too large otherwise.

**Where it runs.** Inside the keyboard extension. Keep Keyfold's WKWebView capture and swap the recognizer. Gate on `os_proc_available_memory()` (32 MB first, 24 MB later). When memory is short or the locale asset is missing, fall back to opening the app.

**Ranked Hex features to integrate.**
1. SpeechAnalyzer engine with memory gating, `AnalysisContext` hints, `prepareToAnalyze` pre-warm, and asset install handling (`WebViewDictationEngine.swift` → new engine, `KeyboardViewModel.startDictation`).
2. Transcript pipeline: styles (Polished/Verbatim first), spoken punctuation, lists, filler trim, cursor-aware casing and spacing (new `Shared/DictationPipeline.swift`; port Hex's guard sentences as tests).
3. Touch-down pre-arm plus push-to-talk hold on the mic button, with haptics.
4. Held-dictation recovery and a "Paste dictation" chip, plus silence and stuck-job watchdogs and `AudioContext` auto-resume.
5. Custom vocabulary shared across dictation, autocorrect and swipe, with "Add to vocabulary" by long-pressing a bar word.
6. Audio-session hygiene: resume other apps' audio after capture, keep haptics on while recording, mic routing by `deviceId`.
7. Dictation language chips and Automatic language resolution with `DictationTranscriber` fallback.
8. Learn from dictation edits: learned substitutions applied and added to hints.
9. Light history / paste-last ring buffer in the App Group.
10. Optional Foundation Models cleanup (2 s budget, guard, availability and rate-limit fallback). Verify on a device in the keyboard first.
11. Container-app warm session plus the Parakeet "max accuracy" engine.
12. Action Button / Control Center `AudioRecordingIntent` + Live Activity.

Skip: sound tones (use haptics), the Metal visualiser, desktop hotkeys, meetings, annotate, local API, and cloud/OpenCode rewrite.

## Sources
- Hex repo: https://github.com/anomalyco/hex (`README.md`, `ios/README.md`, `ios/HEXKeyboard/KeyboardLocalDictation.swift`, `ios/HEXMobile/AppleSpeechTranscriber.swift`, `ios/HEXMobile/ParakeetTranscriber.swift`, `ios/HEXMobile/TranscriptCleanup.swift`, `ios/HEXShared/KeyboardBridge.swift`, `docs/features/dictation.md`, `docs/features/vocabulary.md`)
- FluidAudio benchmarks: https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Benchmarks.md ; issue #828: https://github.com/FluidInference/FluidAudio/issues/828
- Parakeet v2: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v2 ; v3: https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3 ; Core ML conversion: https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml
- Nemotron 3.5 ASR streaming: https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b ; iPhone port: https://huggingface.co/mlboydaisuke/Nemotron-3.5-ASR-Streaming-CoreAI
- WhisperKit paper: https://arxiv.org/html/2507.10860v1 ; benchmarks: https://huggingface.co/spaces/argmaxinc/whisperkit-benchmarks ; Argmax on SpeechAnalyzer: https://www.argmaxinc.com/blog/apple-and-argmax
- SpeechAnalyzer benchmarks: https://www.gigazine.net/gsc_news/en/20260714-apple-speech-analyzer-benchmark/ ; https://9to5mac.com/2025/07/03/how-accurate-is-apples-new-transcription-ai-we-tested-it-against-whisper-and-parakeet/ ; https://www.macrumors.com/2025/06/18/apple-transcription-api-faster-than-whisper/ ; https://heise.de/-10475273 ; latency: https://developer.apple.com/forums/thread/794720
- SpeechAnalyzer out-of-process: WWDC25 session 277 https://nonstrict.eu/wwdcindex/wwdc2025/277/ ; https://developer.apple.com/documentation/speech/assetinventory
- Moonshine v2: https://arxiv.org/html/2602.12241 ; https://huggingface.co/moonshine-ai/moonshine-streaming-tiny ; https://github.com/moonshine-ai/moonshine-swift
- Open ASR Leaderboard: https://github.com/huggingface/open_asr_leaderboard ; https://arxiv.org/html/2510.06961v1
- Keyboard memory / dictation architecture / iOS 26.4: https://developer.apple.com/forums/thread/826851 ; https://developer.apple.com/forums/thread/800500 ; https://docs.wisprflow.ai/articles/6269634092-adapting-to-ios-26-4 ; https://superwhisper.com/docs/common-issues/ios-26-keyboard-changes ; https://9to5mac.com/2025/06/30/wispr-flow-is-an-ai-that-transcribes-what-you-say-right-from-the-iphone-keyboard/
- Foundation Models: https://developer.apple.com/forums/thread/789788 ; https://developer.apple.com/forums/thread/787737 ; https://developer.apple.com/documentation/foundationmodels/languagemodelerror/ratelimited(_:) ; https://developer.apple.com/videos/play/wwdc2026/241/ ; https://www.kodeco.com/49841134-using-apple-foundation-models-to-summarize-text

## Status in Keyfold (2026-11-21)

| Hex feature / recommendation | Status |
|---|---|
| SpeechAnalyzer + SpeechTranscriber in the keyboard (DictationTranscriber fallback, memory gate, contextual strings) | Done: `AereKeyboard/SpeechRecognitionBackends.swift`, `Shared/OnDeviceSpeechModel.swift`; the app downloads the model at launch |
| Silence watchdog, resume a suspended AudioContext | Done: `SilenceWatch` + revive timer in `WebViewDictationEngine.swift` |
| Filler trimming / styles / Foundation Models cleanup | Dictation cleanup (Apple Intelligence, with undo); see `DictationCleaner` |
| Spoken punctuation, mid-sentence lowercase | Done: `DictationTextFormatter` (list formatting comes from the Bullet List cleanup style) |
| Push-to-talk (hold the mic), Paste Dictation recovery chip | Done |
| Shared vocabulary, language chips, learning from edits | Next |
| Parakeet / Whisper in the container app | Not planned: needs 0.5–1 GB RAM and an app switch the keyboard can't return from (iOS 26.4+) |
