# Letting Aere users pick a speech model: how Hex does Parakeet, and what Aere can offer (2026-11-22)

Hex clone: `/tmp/scratchpad/hex`. All `file:line` paths below are relative to it. Nothing was built or run. This builds on `docs/research/hex-and-on-device-stt.md` and `dictation-speed.md` and does not repeat them.

## TL;DR

- **Yes, Hex uses Parakeet, on both desktop and iOS, but in different ways.**
  - Desktop: Parakeet is the default and one of about a dozen models. It runs as a GGUF through transcribe.cpp (ggml).
  - iOS: Parakeet runs only in the container app, through FluidAudio 0.15.5 (Core ML / Neural Engine). It is never in the keyboard.
- **On iOS, Hex has no general model picker.** Engine choice is automatic, driven by iOS version, RAM, and whether a previous Parakeet load crashed (`ios/HEXMobile/SpeechEngineChoice.swift:25-79`). The only user switch is one experimental toggle, "Multilingual model (Parakeet)" (`ios/HEXMobile/SettingsPages.swift:725-734`). The real multi-model picker is desktop-only.
- **iOS Parakeet variants:**
  - V2 (English): about 425 MB encoder, 1.4 GB reserved to load.
  - "Ultra" (Moondream's post-train of v3, 25 European languages): 632 MB download, 1.5 GB to load.
  - Both are batch (whole file after recording), not streaming.
  - Both are only offered on iPhones with 5 GB or more.
- **The keyboard extension can't hold these models.** Hex's keyboard defaults to Apple `SpeechAnalyzer`. It needs only about 24-32 MB of headroom to start. Parakeet users get a handoff to the app: a warm background session, or opening Hex.
- **Aere's realistic menu:**
  1. Apple `SpeechTranscriber` (default).
  2. Apple `DictationTranscriber` (language fallback).
  3. Parakeet v2 (English) or v3 (25 languages) via FluidAudio, as an opt-in "Max accuracy" engine that runs in the container app.
  4. WhisperKit, optional and later.
- **Recommended first step:** add an engine abstraction and a Settings row. Then ship a single downloadable Parakeet v3 (or v2) engine in the container app, behind the same warm-session handoff Hex uses. Don't try to run any of these in the keyboard process.
- **Licenses:** Parakeet v2/v3 weights are CC-BY-4.0, so attribution is needed. FluidAudio is Apache-2.0. WhisperKit is MIT.

## 1. How Hex uses Parakeet

### iOS: library, variants, files

| Item | Evidence |
|---|---|
| FluidAudio is pinned to exactly **0.15.5** | `ios/project.yml:9-11`, `ios/Package.resolved:5-10` |
| Linked into the container app only; the keyboard target has no package dependency | `ios/project.yml:29-30` |
| Variant 1: **Parakeet TDT 0.6B v2**, English only | `ios/HEXMobile/ParakeetTranscriber.swift:82-86, 125-130` (`AsrModels ... version: .v2`) |
| Download uses FluidAudio's `ModelHub.download(.parakeetV2, ...)`, with a 90 s stall limit | `ParakeetTranscriber.swift:74, 153` |
| Variant 2: **Parakeet Ultra**, Moondream's post-training of Parakeet TDT 0.6B v3, 25 languages, handed to FluidAudio as v3 `AsrModels` | `ios/HEXMobile/ParakeetUltraModel.swift:6-11, 139-146` |
| Ultra repo is `FluidInference/parakeet-ultra-coreml`, pinned to one revision; every file is SHA-256-checked and resumes from `.partial` | `ParakeetUltraModel.swift:24-25, 27-64, 87-115` |
| Hex loads Ultra itself because FluidAudio 0.15.5 has no `.ultra` (added in 0.17.7), and because FluidAudio's own loader deletes a folder it can't load | `ParakeetUltraModel.swift:8-11`, `ios/README.md:319-321` |
| Ultra languages: bg cs da de el en es et fi fr hr hu it lt lv mt nl pl pt ro ru sk sl sv uk | `ios/HEXShared/MultilingualParakeetSettings.swift:12-16` |

There are no CTC or EOU variants on iOS. Those exist in FluidAudio but Hex doesn't use them.

### iOS: size, memory, latency

- **Disk (V2):** the encoder is 425 MB, 6-bit palettized. It compiles to 1.19 GB of fp16 weights, which an iPhone's Neural Engine holds unpacked before the A17 (`ParakeetTranscriber.swift:60-64`).
- **RAM to load (V2):** Hex reserves **1,400 MB** (`loadMemory`, `ParakeetTranscriber.swift:64`). It checks `os_proc_available_memory()` before loading (`:68-70, :115`).
- **Disk and RAM (Ultra):** 632.2 MB download (`ParakeetUltraModel.swift:67-68`, `ios/README.md:313-316`). It needs 1.5 GB free to load (`ios/README.md:321-322`). Files go in Application Support, excluded from backup. Turning the toggle off deletes them (`README.md:314-318`, `SettingsPages.swift:763-772`).
- **Device gate:**
  - `physicalMemory >= 5 GB` for Parakeet beside Apple Speech (`SpeechEngineChoice.swift:56-60`).
  - The same limit for Ultra (`MultilingualParakeetSettings.swift:21`).
  - 3 GB phones are excluded: iOS killed Hex while Parakeet loaded on an iPhone XR (`SpeechEngineChoice.swift:20-24`).
- **Crash guard:** `ParakeetLoadGuard` records a load that was killed and stops Hex trying again until the user resets it (`SpeechEngineChoice.swift:32-33`, `ios/README.md:323-324`).
- **First-load cost:** a Core ML compile with no progress callback. Hex fakes a progress bar over time (`ParakeetTranscriber.swift:198-290`). The earlier study measured 3.4 s cold on an iPhone 16 Pro Max and 4.4 s on an iPhone 13 for the encoder; Hex's own comments say a first compile can take "a minute or more".
- **Latency:** Hex publishes no on-device iPhone numbers. Its README says Ultra's "load memory, compile time and speed on an iPhone are unmeasured" (`ios/README.md:326-328`). The Mac figure it does give is accuracy only: 7.5% WER on mixed Dutch-English, against 26.9% for Apple Speech.
- **Streaming vs batch:** batch only. `transcribe(audioURL)` takes a recorded WAV file (`ParakeetTranscriber.swift:179-190`). Final text arrives after you stop speaking.

### iOS: how the engine is chosen

`SpeechEngineChoice` (`ios/HEXMobile/SpeechEngineChoice.swift:25-79`) chooses without asking the user:
- **iOS 26+:** Apple Speech wins whenever it supports the language. Parakeet is used only when Apple has no model and 6 GB or more RAM is free (`:64-67`, `DictationController+Engine.swift:19-35, 88-104`).
- **Before iOS 26:** Parakeet V2 for English if it fits; otherwise `SFSpeechRecognizer` (`:68-69`).
- **Ultra toggle on:** Ultra takes any language it covers, ahead of everything else (`DictationController+Engine.swift:89-92`).
- **Keyboard side:** while Ultra is active, the Dictate and Hex keys open the app, because the keyboard can't load the model (`MultilingualParakeetSettings.swift:1-6`, `ios/README.md:324-326`).

### Desktop

- **Runtime:** Hex's own `transcribe-cpp` crate (ggml, GGUF files), at 0.4.1 (`Cargo.toml:55, 100`). No FluidAudio or Core ML on desktop.
- **Catalog:** `src/transcription/models.rs:36-53, 431-470, 503`. It includes Parakeet Unified English (default, streams, 163x real time, 1.60 WER), Parakeet v2 (55x, English), Parakeet v3 (33x, 25 languages with auto-detect), Parakeet Ultra, Orukeet, Whisper large-v3-turbo, and more.
- **Parakeet v3 `languages`** comes from `PARAKEET_V3_LANGUAGES` (`models.rs:459`).
- **One model downloads on first run**, and the README lists the rest (`README.md:39-60`).
- **Custom models:** the user can import any compatible GGUF with "Add model file...". Hex checks the header, hashes the file, and shows a model card (`docs/features/own-models.md:1-60`).

## 2. What else Hex supports, and how users pick

- **Desktop (`README.md:39-60`):** Parakeet Unified English, v2, v3 and Ultra; Cohere Transcribe; Whisper large-v3-turbo; Qwen3-ASR 0.6B; SenseVoice Small; Nemotron 3.5 ASR; Granite Speech 5.0; and language-specific Whispers (Hebrew, Norwegian, Swedish, others). The picker shows each model's languages, size, and speed, with a recommended default per language.
- **iOS:** only these engines exist.
  - Apple `SpeechAnalyzer` (`SpeechTranscriber`, falling back to `DictationTranscriber`).
  - Parakeet V2.
  - Parakeet Ultra (experimental).
  - `SFSpeechRecognizer` before iOS 26 (`SpeechEngineChoice.swift:4-12`).
- **iOS has no Whisper.** Whisper and the other families are desktop only.
- **How the user picks on iOS:** there is no per-model list. The user switches between modes with indirect controls (language, the Ultra toggle). Hex's design is "we pick the safe engine for your phone", with one opt-in experiment. That is a deliberate response to Parakeet load crashes.

## 3. Plan for Aere

### The hard constraint, and how Hex gets around it

The keyboard extension's memory limit is roughly 60-90 MB on current iPhones, and iOS kills it past that. Parakeet needs about 1.2-1.5 GB. WhisperKit large-v3-turbo needs 600-950 MB. Even small models don't fit. So anything bigger than a few tens of MB must run in the container app.

Hex's keyboard dictation does not run these models either. It does this:
1. **Capture** audio in the keyboard with the hidden WKWebView (the same trick Aere uses).
2. **Gate each start** on `os_proc_available_memory()`, with 32 MB needed for a cold start and 24 MB for a restart (`ios/HEXKeyboard/KeyboardLocalDictation.swift:97-110`).
3. **Transcribe in the keyboard** with Apple `SpeechAnalyzer`, whose model runs outside the process.
4. **If the model is missing or memory is short**, throw `SpeechModelNeedsHex.handOff` (`KeyboardLocalDictation.swift:1064`, `ios/HEXShared/SpeechModelInstall.swift`) and bounce to the app.

For models that can't live in the keyboard (Parakeet), Hex uses the container app:
- **Warm session.** The user picks "Keep mic warm" (Off, 5m, 15m, 1h) (`ios/README.md:138-142`, `ios/HEXShared/KeyboardBridge.swift:12-40`). The app starts a background `AVAudioEngine` (`UIBackgroundModes = audio`, `ios/HEXMobile/Info.plist:46-49`), records inside the keyboard's session with no app switch, transcribes in the app, and returns text.
- **Messaging.** App Group `group.anomaly.hex.mobile` (`KeyboardBridge.swift:464`) carries commands (`start`, `stop`, `cancel`, `:46-48`) and a `KeyboardSnapshot` with a heartbeat. The keyboard treats a heartbeat older than about 3 s as offline (`:182-260`). A job whose heartbeat stops is treated as orphaned (`:283-300`).
- **Cold start.** With no warm session, the keyboard opens the app by URL through an Objective-C-runtime `openURL` trick, because extensions have no working opener (`ios/HEXKeyboard/ContainingAppOpener.swift:5-26`). Since iOS 26.4 there is no public way to return to the host app automatically, so the user swipes back (earlier study).

### Realistic menu for Aere

| Engine | Where it runs | Size / RAM | Languages | Streaming | License | Verdict |
|---|---|---|---|---|---|---|
| Apple `SpeechTranscriber` (iOS 26+) | Keyboard (model is system-side) | 0 MB in your process; per-locale system asset | Many | Yes | Apple OS | Default. Already what Aere uses. |
| Apple `DictationTranscriber` | Keyboard | Same | More locales than `SpeechTranscriber` | Yes | Apple OS | Language fallback, as Hex does. |
| Parakeet TDT v2 via FluidAudio | **Container app only** | About 450 MB download, 1.2-1.4 GB to load | English | Batch | Weights CC-BY-4.0; FluidAudio Apache-2.0 | Best first alternative for English. |
| Parakeet TDT v3 via FluidAudio | **Container app only** | Roughly 480 MB (v3), Ultra 632 MB | 25 European | Batch | CC-BY-4.0 | Best first alternative for multilingual. |
| Parakeet EOU 120M / Nemotron streaming (FluidAudio) | Container app | EOU is smaller but still over 100 MB loaded | English / multi | Yes | Check each card | Later, if you want live text from the app engine. |
| WhisperKit (large-v3-turbo, small, base) | Container app | 600-950 MB for turbo; small about 460 MB; base about 150 MB | About 99 | Yes | MIT | Optional. Broad language reach, but no better than Apple's engine for English. |
| GGUF/transcribe.cpp (Hex desktop) | Not on iOS | | | | | Skip. Hex doesn't use it on iOS either. |

### License check

- **Parakeet v2/v3 weights:** CC-BY-4.0, so you must show attribution. Hex lists it in `THIRD_PARTY_NOTICES.md` and an in-app acknowledgements view (`ios/HEXMobile/AcknowledgementsView.swift`). Retrieved just now: the FluidInference v3 Core ML card tags `cc-by-4.0` in its metadata but its License section says "Apache 2.0", so the card is inconsistent. Cite NVIDIA's original cards as the weights' license.
- **FluidAudio:** Apache-2.0 (GitHub README, fetched today). Latest tag I could see is 0.17.7, which needs Swift 6.2 / Xcode 26. Hex pins 0.15.5.
- **WhisperKit:** MIT.
- **Parakeet Ultra:** CC-BY-4.0 derivative of v3, but it is a third-party fine-tune. Check its card before shipping it.
- I could not independently confirm exact FluidAudio per-model byte sizes from its README; use Hex's measured numbers above and re-check the Hugging Face repo pages when you pin a version.

### App Store and download-size implications

- **Don't bundle models.** Download on demand from Hugging Face into Application Support, excluded from iCloud backup, as Hex does. The App Store binary stays small. FluidAudio's code adds only a few MB.
- **Apple review:** downloading ML model weights (not executable code) at runtime is fine. State the size and "Wi-Fi recommended" before downloading, and let users delete the model.
- **Disk:** warn users up front. Hex shows "Downloading 632.2 MB · Wi-Fi recommended". Hex requires 1.5 GB free to load Ultra.
- **Full Access / App Group:** you will need the warm-session plumbing between keyboard and app (App Group defaults plus a heartbeat). If Aere's keyboard already uses an App Group for settings, extend it.

### Risks to design for

- **Crash loops:** Parakeet loads have killed Hex on 3 GB phones and when memory was tight. Copy `ParakeetLoadGuard`: record a launch that died mid-load and stop retrying.
- **Compile time:** first load can take a minute or more. Show honest progress and warn the user.
- **Battery and orange mic dot:** a warm session keeps the mic indicator on. Offer short timers (5m, 15m).
- **Latency:** Parakeet is batch, so text appears only after you stop. Apple's engine streams. Users who pick Parakeet trade speed for accuracy. This is why Hex hides it behind an experiment toggle.
- **iPhone numbers are unmeasured.** Hex has none; the Mac RTFx (about 100x or more) will not translate directly. Measure on a real iPhone before promising speed.

### Recommended first step

1. **Introduce an engine protocol** in Aere (something like `transcribe(audioURL, language) -> String`) and an `EngineChoice` struct modeled on Hex's `SpeechEngineChoice`. Inputs: iOS version, `physicalMemory`, `os_proc_available_memory`, and a load-crash flag.
2. **Add one Settings row**, "Speech model": Automatic (Apple), Parakeet v3 (download about 0.5 GB, 6 GB or more phones). Start with a single toggle, as Hex did, not a full list.
3. **Run Parakeet in the container app only**, via FluidAudio, behind a warm session. Reuse the App Group command channel and heartbeat. Keep the keyboard on Apple `SpeechTranscriber` whenever the user has not chosen Parakeet.
4. **Measure on a real iPhone** (load time, peak RAM, latency per 10 s of audio) before expanding the list. Add WhisperKit or v2 only after v3 works.

## Key files

- iOS engine choice: `ios/HEXMobile/SpeechEngineChoice.swift`, `ios/HEXMobile/DictationController+Engine.swift`
- Parakeet V2: `ios/HEXMobile/ParakeetTranscriber.swift`
- Parakeet Ultra: `ios/HEXMobile/ParakeetUltraModel.swift`, `ios/HEXMobile/ParakeetUltraTranscriber.swift`, `ios/HEXShared/MultilingualParakeetSettings.swift`
- Keyboard gating and handoff: `ios/HEXKeyboard/KeyboardLocalDictation.swift`, `ios/HEXShared/SpeechModelInstall.swift`, `ios/HEXKeyboard/ContainingAppOpener.swift`
- Warm session / IPC: `ios/HEXShared/KeyboardBridge.swift`, `ios/README.md:138-142`
- Desktop catalog: `src/transcription/models.rs`, `docs/features/own-models.md`, `README.md:39-60`
