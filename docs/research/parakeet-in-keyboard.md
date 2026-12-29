# Parakeet inside the keyboard: how Hex does it, and Aere's version (2026-11-23)

The question: Hex (anomalyco/hex) is said to run NVIDIA Parakeet inside its iOS keyboard extension. Does it, how does it
fit under the keyboard's memory limit, and can Aere do the same?

This replaces the conclusion of `speech-model-options.md` (written against Hex `bcec84f`): "Parakeet can't run in a
keyboard" is no longer true on current iPhones and iOS 27.

Hex paths below are relative to the Hex clone at `origin/dev` `ae1cdf7` (2026-11-23). Hex added the feature in #2381
(`90a10a5`, 2026-11-22). It was turned on by default for English in #2390 (`7e4ee0b`), and long recordings were routed
to Apple in #2412 (`5467eca`). #2491 (`213dab8`) unified the plan.

## TL;DR

- **Yes, Hex now runs Parakeet TDT 0.6B v2 in the keyboard's own process,** with the Hex app closed. It uses FluidAudio
  0.15.5 and Core ML.
- **It fits because the Neural Engine's copy of the weights isn't counted against the keyboard's limit.**
  - The weights take about 470 MB on the Neural Engine. iOS accounts for them as `ledger_tag_neural_nofootprint`, outside
    the `phys_footprint` that jetsam limits.
  - Hex's iPhone 17 Pro numbers (iOS 27.2):
    - the keyboard's limit is 177 MB;
    - the keyboard records at 56 MB and peaks at 72 MB while transcribing;
    - 468 MB sits on the Neural Engine.
  - The model is the full 0.6B TDT, not a streaming, EOU or quantized variant.
  - Hex uses no memory entitlement.
- **Apple stays in charge of everything else.**
  - Apple's SpeechAnalyzer still runs during every dictation, for the live preview.
  - Parakeet only writes the final text, and only when a memory budget allows.
  - Every other case falls back to Apple silently.
- **Aere now does the same, and Parakeet is the default** wherever the iPhone qualifies (6 GB, iOS 27, English, a
  keyboard limit of at least 131 MB). Onboarding downloads it; Apple is the fallback everywhere else and stays
  selectable under Settings › Dictation › Speech Model › Final Text. See section 5 (added the same day).
- **Measured here (no iPhone was used):**
  - **Mac (M4 Pro, macOS 27.3), the keyboard's exact load code on the Neural Engine:**
    - 438 MB in the neural ledger after loading, 468 MB after the first transcription;
    - the footprint rises only 27–29 MB at load and 43–56 MB in all;
    - a cold compile takes 13.9 s, a warm load 0.12 s;
    - 7.4 s of audio transcribes in 66–85 ms.
  - **In the simulator, the keyboard process loads Parakeet (on the CPU, through a Debug-only test switch):**
    - load takes 1.3 s, then 0.1 s;
    - footprint is 26 MB, against 20 MB with Apple.
  - **Download:** 464.4 MB, plus about 234 MB that Core ML compiles on the device (Hex's number).
  - **Keyboard binary:** grows from 3.36 MB to 10.15 MB.
- **Not verified:** anything on a real iPhone. That includes the keyboard's real limit, its Neural Engine placement, its
  footprint while dictating, the compile time, and jetsam behaviour.

## 1. What Hex does (evidence)

| Question | Answer | Evidence |
|---|---|---|
| Parakeet in the keyboard process? | Yes. `KeyboardParakeet` lives in the keyboard target. The keyboard links FluidAudio. | `ios/HEXKeyboard/KeyboardParakeet.swift:6-18`; `ios/project.yml:91-93` (`HEXKeyboard` → `package: FluidAudio`) |
| Which model | Parakeet TDT 0.6B **v2** (English). Parakeet Ultra (v3-based, 25 languages) when the multilingual experiment covers the language. Both are full batch TDT models, not streaming, EOU or int4. | `KeyboardParakeet.swift:9-10, 26, 252-277` (`version: .v2/.v3`) |
| Compute units | Preprocessor `.cpuOnly`. Encoder, decoder and joint `.cpuAndNeuralEngine`, never the GPU (iOS gives a keyboard `gpuRole:Background`). `ASRConfig(parallelChunkConcurrency: 1)`. | `KeyboardParakeet.swift:242-262`, `:247` |
| Why it fits | The Neural Engine's memory is outside the footprint. Hex reads `ledger_tag_neural_nofootprint` and requires a rise of at least 100 MB as proof that the model is on the Neural Engine. Otherwise it checks `MLComputePlan` (before iOS 27 the ledger reads 0). If neither confirms the Neural Engine, it unloads and uses Apple. | `KeyboardParakeet.swift:56-58, 108-128, 287-307, 314, 326-340` |
| Measured cost | iPhone 17 Pro, iOS 27.2, keyboard limit 177 MB. First load 15.4 s (compiling). The keyboard records at 56 MB and peaks at 72 MB transcribing 9.4 s in 0.28 s (Apple took 0.34 s on the same clip). 468 MB is on the Neural Engine. Twenty dictations peaked at 96 MB. A new process reloads in 0.3 s. | `ios/docs/dictation.md:429-437`; PR #2381 body; `KeyboardParakeetSettings.swift:186-202` |
| Memory gates | `KeyboardParakeetBudget`. The keyboard's limit (footprint + `os_proc_available_memory`) must be at least 131 MB (91 MB recording + 16 MB transcription + 24 MB margin). Loading needs 58 MB free. Transcribing needs 24 MB + 0.5 MB per second of audio free. Audio is capped at 90 s. | `KeyboardParakeetSettings.swift:203-240` |
| Device gate | 6 GB iPhones (physicalMemory ≥ 5 GiB). | `KeyboardParakeetSettings.swift:98-101`, `MultilingualParakeetSettings.swift:21-22` |
| Fallbacks | Apple's engine, silently, in every one of these cases: model not loaded or still compiling, not on the Neural Engine, keyboard limit too small, too little memory left, another transcription running, audio over 90 s, nothing heard, an error. On a memory warning the model is released and no reload is tried for 5 minutes. A load still running after 180 s is reported as unavailable. | `KeyboardParakeet.swift:151-222, 378-393`; `dictation.md:410-421` |
| Getting files to the keyboard | The app downloads with FluidAudio into the App Group (`Library/Application Support/SpeechModels/parakeet-tdt-0.6b-v2`), excluded from backup. A `.hex-complete` marker is written last, and the keyboard loads only a marked folder. Core ML's compiled copy lands in the keyboard's own Caches. | `ios/HEXShared/SpeechModelStore.swift:3-49`; `ios/HEXMobile/KeyboardParakeetDownload.swift:42-47, 128-153` |
| When it loads | After the keyboard's first frame and launch work, off main. It stays loaded for the life of the process. | `ios/HEXKeyboard/KeyboardViewController.swift:209-213` |
| Live words | Still Apple's. Hex's `ParakeetLiveTranscriber` (re-transcribe once a second) is written but "not used yet". | `dictation.md:276-277, 322-323`; `HEXKeyboard/ParakeetLiveTranscriber.swift:4-13` |
| The keyboard's limit is measured and shared | Each launch the keyboard writes footprint + available to the App Group. The app then downloads only when the keyboard could use the model. | `KeyboardParakeetSettings.swift:83-96`; `KeyboardParakeetPlan.swift:35-65` |
| Entitlements | App Group only. No `increased-memory-limit`. | `ios/HEXKeyboard/HEXKeyboard.entitlements` |
| Binary cost | The keyboard binary grows from 5.9 to 12.6 MB, and launch footprint by about 0.2 MB. | `dictation.md:438-440`; PR #2381 |

The core idea is simple: on iOS 27, a Core ML model placed on the Neural Engine does not count against a keyboard's
jetsam limit. The keyboard limit on an iPhone 17 Pro is also 177 MB, well above the 60–90 MB that older notes assumed.
Before iOS 27, or on keyboards with smaller limits, the budget gate keeps Hex on Apple's engine.

## 2. What Aere does now

### Design (mirrors Hex)

- **Settings › Dictation › Speech Model › Final Text: Parakeet (the default where the iPhone qualifies) or Apple.**
  - There is a status row under it, and the same row on Home (section 5). It shows one of: download progress,
    waiting for Wi-Fi, checking, "Getting ready" (the compile), Ready, or Apple and why: your choice, Not on this
    iPhone, English only, Keyboard too small, Needs space, Not downloaded.
  - Choosing Parakeet starts the download. Choosing Apple stops it and deletes the files, as Hex's switch does.
- **The plan.** `KeyboardParakeetPlan` in `Shared/ParakeetSpeechModel.swift` is the single derivation that the keyboard,
  the app and the tests share:
  - `off`, `deviceTooSmall`, `osTooOld`, `notEnglish`, `keyboardTooSmall`, `awaitingDownload`, `unmeasured`, `ready`.
  - Only `ready` and `unmeasured` load, and only `awaitingDownload` downloads.
  - A keyboard measured as too small never downloads 464 MB that it can't use.
- **Loading.** `KeyboardParakeet.warmUp()` runs after the first frame, from the deferred warm-up.
  - It runs only with Full Access, apart from the simulator test switch described below.
  - It records the keyboard's limit, then applies `KeyboardParakeetLoadDecision`:
    - the plan allows a load;
    - nothing is loaded or loading already;
    - the model wasn't set aside earlier in this process;
    - there was no memory warning in the last 5 minutes;
    - the budget allows it;
    - the device has a Neural Engine.
  - It loads exactly as Hex does (compute units, one chunk at a time). It then checks the neural ledger, or
    `MLComputePlan`, and unloads if the model isn't on the Neural Engine.
- **Dictation.** Apple's backend (SpeechAnalyzer, or the classic recognizer) runs unchanged and drives the live caption
  and the Scribble write-on.
  - When Parakeet is loaded or loading, `WebViewDictationEngine` keeps a 16 kHz float copy of the audio as well
    (`ParakeetAudioBuffer`: 64 KB/s, capped at 91 s, about 5.8 MB).
  - At ✓, Parakeet's pass runs beside Apple's `finish`.
  - `KeyboardFinalTextRoute` decides whether Parakeet's text is used. Every fallback reason is logged to the App Group
    log with the memory numbers, as `[Parakeet] final text: …`.
- **A difference from Hex.** Aere hands FluidAudio the samples in memory (`transcribe([Float])`). Hex writes a WAV file
  that FluidAudio then reads back.
  - This avoids the 48 kHz file read, which Hex measured at about 0.42 MB/s.
  - The budget still charges Hex's 0.5 MB/s, as a margin for FluidAudio's own copies.
- **Memory warning.** The model is released at once, or after the running transcription ends. No reload is tried for 5
  minutes.
- **Files.**
  - The app downloads them with a background `URLSession` from one pinned Hugging Face revision:
    `FluidInference/parakeet-tdt-0.6b-v2-coreml@ee09c569…`, 21 files, 464,413,247 bytes. Files over 16 MiB come as
    HTTP Range pieces (section 5).
  - Every file's size is checked. Every `.bin` file's SHA-256 is checked against Hugging Face's LFS oid.
  - The files go to the App Group at `Library/Application Support/SpeechModels/parakeet-tdt-0.6b-v2`, which is excluded
    from backup. A `.aere-complete` marker is written last.
  - The app does **not** link FluidAudio. Only the keyboard and the unit-test bundle do, because the tests compile the
    keyboard's sources.
- **Live caption choice.** Like Hex, the caption shows Apple's words and the final text is Parakeet's. They can differ
  slightly ("one two three" against "123").

### Files

| File | What |
|---|---|
| `Shared/ParakeetSpeechModel.swift` (new; app, keyboard, tests) | Engine choice and App Group state (`KeyboardParakeetSettings`), pinned file manifest, `ParakeetModelStore`, `KeyboardParakeetBudget`, `KeyboardParakeetPlan`, `KeyboardFinalTextRoute`, `KeyboardParakeetLoadDecision` |
| `AereKeyboard/KeyboardParakeet.swift` (new; keyboard, tests) | FluidAudio and Core ML loading, Neural Engine check, transcription, memory probes, `ParakeetAudioBuffer` |
| `AereKeyboard/WebViewDictationEngine.swift` | Keeps the 16 kHz copy, runs Parakeet's pass beside Apple's finish, picks the final text |
| `AereKeyboard/KeyboardViewController.swift` | `warmUp()` in the deferred warm-up, `handleMemoryWarning()` |
| `Aere/ParakeetModelDownload.swift` (new; app only) | The background session: queue pieces, land them, report progress, network and space, consent, delete |
| `Aere/ParakeetDownloadPlan.swift` (new; app, tests) | Pure parts of the download: Range pieces, staging, joining and checking, the marker, `ParakeetDownloadPolicy`, `ParakeetStatus` |
| `Aere/OnboardingView.swift`, `HomeView.swift`, `StyledComponents.swift` | The speech model step, Home's Speech Model section, `StyledProgressBar`, the download hero art |
| `Aere/SettingsPages.swift`, `KeyboardSettings.swift`, `AereApp.swift` | Final Text picker, `ParakeetStatusRow`, the background-session app delegate, download resume on launch and foreground |
| `Aere/AboutView.swift`, `PrivacyInfo.xcprivacy`, `THIRD_PARTY_NOTICES.md` | Privacy line about the download, DiskSpace reason E174.1, notices for Parakeet (CC BY 4.0) and FluidAudio (Apache 2.0, with fastcluster) |
| `Aere.xcodeproj` | FluidAudio pinned at exactly 0.15.5 (as Hex), linked to `AereKeyboard` and `AereKeyboardTests` only |
| `AereKeyboardTests/ParakeetRoutingTests.swift` (new) | 26 tests: the stored choice and the default, the migration, plan, budget, load gate, every Apple fallback, final-text choice, audio buffer resampling and cap, manifest, store, and an optional real-model test |
| `AereKeyboardTests/ParakeetDownloadTests.swift` (new) | 10 tests: pieces, landing a request, resume after a kill, joining and hash checks, the marker last, the policy, the status, test launches |

## 3. Numbers

### Mac (Apple M4 Pro, macOS 27.3)

The probe used the keyboard's exact load code: the preprocessor on the CPU, the rest on CPU + Neural Engine, one chunk at a
time. The clip was a 7.4 s `say` clip. The probe is `scratchpad/harness`; it isn't in the repo.

| | Footprint after load | After transcribing | Neural ledger | Load | Transcribe 7.4 s |
|---|---|---|---|---|---|
| Neural Engine, cold (compile) | +28.7 MB (peak 65.5) | +42.5 MB | 438 → 468 MB | 13.9 s | 85 ms, then 66 ms |
| Neural Engine, warm | +26.6 MB | +55.8 MB | 438 → 468 MB | 0.12 s | 77 ms, then 66 ms |
| CPU only | +25 MB | +52 MB (peak 107 MB) | 0 | 0.8 s | 199 ms, then 112 ms |

Every run produced exactly: "Testing 123, the quarterly report is due on Friday at 5.30, so please send your numbers
to Priya before lunch."

The neural ledger figures (438 MB after load, 468 MB after transcribing) match Hex's iPhone figures. That supports the
same accounting on iOS, though it doesn't prove it.

### Simulator (iPhone 17 Pro sim, iOS 27.3, Debug)

The simulator has no Neural Engine and no jetsam limit, so treat these numbers as a check that the code path works, not
as a device estimate.

- **Unit test with the real model, hosted in the app process:**
  - load 2.5 s;
  - 7.4 s of audio transcribed in 1.42 s on the CPU;
  - same text;
  - footprint +7 MB at load, +24 MB after transcribing.
- **The keyboard extension process itself.** The model was copied into the simulator's App Group, Parakeet chosen, and
  the Debug-only `diagnostics.parakeetAllowCPU` switch turned on:
  - the keyboard loaded Parakeet in 1.3 s, and in 0.1 s on the next process;
  - `footprint` read 26 MB, against 20 MB with Apple chosen;
  - the log showed footprint 19.7 → 21.9 MB.
  - A dictation could not be driven there: the simulator keyboard has no Full Access.

### Size

| | Base (4578718) | This branch |
|---|---|---|
| Keyboard binary, Release iphoneos | 3.36 MB | 10.15 MB (+6.8 MB, all FluidAudio) |
| App binary, Release iphoneos | 3.06 MB | 3.22 MB |
| Download (only if Parakeet is chosen) | — | 464.4 MB, plus about 234 MB compiled by Core ML in the keyboard's Caches (Hex's figure) |

## 4. Not verified, and risks

- **Nothing ran on an iPhone.** These are all unmeasured for Aere:
  - the keyboard's real limit;
  - whether the encoder lands on the Neural Engine in Aere's keyboard;
  - the footprint while recording with the capture web view, plus the Parakeet copy, plus the analyzer;
  - the compile time.
  - Check the `[Parakeet]` lines in the App Group log (Developer menu) on a device.
- **The budget is Hex's.** Aere's keyboard idles higher than Hex's (23 MB against 18 MB) and runs SpeechAnalyzer for the
  live caption during every Parakeet dictation. Hex does too, so `recordingFootprint` (91 MB) should be re-measured on
  Aere before Parakeet is offered widely.
- **iOS versions.** Before iOS 27 the plan reports `osTooOld`: Apple is used and nothing downloads. On iOS 27 with a
  keyboard limit under 131 MB it reports `keyboardTooSmall`. Because the app only learns the limit from the keyboard
  (with Full Access), the first download can happen before it's known.
- **Accounting could change.** If a later iOS counts Neural Engine memory against the footprint, Aere is protected two
  ways. The load check unloads a model the ledger doesn't show on the Neural Engine. The transcription budget falls
  back to Apple.
- **The first compile takes about 15 s** (Hex's number). Dictations during it use Apple. After a second
  keyboard process in a row that ended mid-compile while shown, the next one waits 10 minutes (`KeyboardRunRecord`). Hex's 180 s patience note exists here too.
- **The download** now runs in a background session in Range pieces (section 5); it still needs about 1.5 GB free.
- **No contextual strings.** Contact names and text replacements bias Apple's recognizer but not Parakeet.
- **Parakeet v2 is English only.** Other languages use Apple. Hex's Ultra (multilingual) path was not ported.
- **Licences.**
  - Parakeet weights are CC BY 4.0, credited in THIRD_PARTY_NOTICES.md and Acknowledgements.
  - FluidAudio is Apache 2.0; its full text is included.
- **Binary and launch cost.** FluidAudio adds 6.8 MB to the keyboard binary even with Apple chosen. Hex lists moving it
  into a lazily loaded framework as follow-up work; Aere has the same option.
- **Pre-existing test failures.** Three `AutocorrectBehaviorTests` retroactive-fix tests fail on the base commit too.
  They are unrelated to this change. (They passed in section 5's run, on a fresh simulator.)

## 5. Parakeet by default, downloaded during onboarding (2026-11-23)

Parakeet felt much faster on a real iPhone, so it's now the default final-text engine wherever the iPhone qualifies.
Apple's speech is the automatic fallback and stays selectable.

### Who gets what

- **The stored choice** (`KeyboardParakeetSettings.choice`, App Group key `dictation.speechEngine`):
  - no value means never chosen;
  - `apple` means the person picked Apple;
  - `parakeet` means they picked Parakeet.
  - Only the Final Text picker writes it. Reading or reloading settings never turns the default into a stored value.
  - An unknown value counts as never chosen.
- **Never chosen resolves as Parakeet behind every gate.** The gates are 6 GB of RAM, iOS 27 or later (new:
  `osTooOld`), English, and a keyboard limit of at least 131 MB. A device that fails a gate gets Apple and the
  matching plan case. The picker shows Parakeet for never-chosen people only where the iPhone qualifies
  (`KeyboardParakeetSettings.defaultEngine()`).
- **New users** download it from onboarding's speech model step.
- **Existing users:**
  - Someone who picked Apple keeps Apple, and nothing downloads.
  - Someone on the old implicit default (nothing stored) moves to Parakeet once the model is in. The app downloads
    it on its own on Wi-Fi, after onboarding, with enough space.
  - Until the model is in and the keyboard has it ready, the plan is `awaitingDownload` or the keyboard isn't
    loaded. Every dictation then takes Apple's text through the existing route (`planDisallows`, `notLoaded` or
    `stillLoading`), with no audio copy kept.
- **iPhones that don't qualify** skip the onboarding step silently, use Apple, and never download.

### Onboarding

The speech model step is second. It's left out where the plan isn't `awaitingDownload`: Apple chosen, the iPhone
doesn't qualify, or the model is already in. The steps are fixed when onboarding opens.

1. **Welcome.**
2. **Faster Dictation (speech model).** It shows:
   - "464.4 MB · Wi-Fi recommended";
   - a cellular or offline row, when that applies;
   - free space: about 1.5 GB is needed, less what's already downloaded.

   The buttons:
   - **Download** (or **Download on Cellular**) starts the download and moves on.
   - **Use Apple for Now** stores the `later` consent and moves on. Home and Settings then offer the download.
   - If space is short, the primary button is **Continue** and the row says how much space is needed.

   Once started, the step shows the progress, and the hero loop draws itself round with it.
3. **Add Keyboard.** 4. **Why Full Access.** 5. **Allow Dictation.** The download runs through these steps.
6. **Try It.** It shows the same speech model row as Home: downloading, "Getting ready" while the keyboard compiles,
   or Ready. When the download finishes, the app posts `ParakeetModelStore.readyNotification`, so a keyboard that's
   open with Full Access starts preparing right away.

`--onboarding-step` keeps its numbers (0–4); the new step is 5. `--simulate-cellular` and `--simulate-low-space` show
those variants for screenshots.

### Download, resume, background

- **A background `URLSession`** (`com.sanskarthapa.aere.parakeet-model`). The download keeps going while Aere is
  suspended or after iOS ends it. `AppDelegate.application(_:handleEventsForBackgroundURLSession:)` hands the events
  back.
- **HTTP Range pieces.** Files over 16 MiB are split; in practice that's only the 445 MB encoder, in 27 pieces. Each
  piece lands in `…/parakeet-tdt-0.6b-v2.partial` as it finishes. A stopped download loses only the pieces that were
  in flight. On launch and on returning to the foreground, the app:
  - lands anything complete;
  - asks the session which tasks are still running;
  - queues only what's missing.

  Hugging Face's `resolve` redirect to its CDN keeps the `Range` header (checked with curl and with `URLSession`). A
  server that ignores the range and sends the whole file is accepted too.
- **Checks are unchanged.**
  - Every piece's size is checked (206 for a range, 200 for a whole file).
  - Joined files are checked for size, and for SHA-256 against the pinned LFS oids, before they move into the model
    folder.
  - A file that fails is thrown away and downloads again.
  - The `.aere-complete` marker is still written last, after the staging folder is removed. Deleting removes the
    marker first.
- **Consent** (`dictation.parakeet.downloadConsent`):
  - Asked on Wi-Fi: Wi-Fi only, using `allowsExpensiveNetworkAccess` and `allowsConstrainedNetworkAccess` = false.
    It shows "Waiting for Wi-Fi" with a "Use Cellular" button if the phone moves to cellular.
  - Asked on cellular: any network.
  - Automatic (never chosen, past onboarding): Wi-Fi only.
- **Retries.** A failed request is retried up to 3 times while the app is open. After that, the next launch or return
  to the foreground picks it up.
- **Test runs never download on their own** (`--no-model-download`, implied by every test launch flag and by the
  unit-test host).

### Core ML's first compile

The compile (about 15 s, Hex's figure) happens in the keyboard's own process, and Core ML caches it in that process's
container. The app can't warm it up for the keyboard, and the app doesn't link FluidAudio. The app is honest about it
instead:
- the step's footer and the status row say the first time takes about 15 seconds, and that Apple writes the text
  meanwhile;
- the ready notification makes the keyboard start compiling as soon as the files are in, if it's on screen (for
  example in onboarding's Try It).

### Home and Settings

`ParakeetStatus` is the single derivation behind Home's new Speech Model section, Settings › Dictation and Try It. It
says one of:
- downloading N%, with a Stop button;
- waiting for Wi-Fi or for a connection;
- checking;
- getting ready;
- Ready;
- Downloaded (not prepared yet);
- or Apple and why: your choice, not on this iPhone (memory or iOS), English only, keyboard too small, needs space,
  stopped, or not downloaded (with a Download button).

### Simulator run (iPhone 17 Pro sim, iOS 27.3, Debug)

`testParakeetOnboardingWalkthrough` is opt-in: it needs `TEST_RUNNER_AERE_SCREENSHOT_DIR`. It ran a real download on a
fresh install:
- 47 requests were queued at 09:29:31;
- 41% was on disk after about 10 s;
- the app was sent to the background for 30 s, then killed and relaunched. The relaunch found 23 requests still
  running in the session and queued none again;
- the decoder was checked at 09:31:23 and the encoder at 09:31:37;
- the marker was written at 09:31:37, about 2 minutes in all.

Independent `shasum` of the encoder and decoder weights matched the pinned oids. The screenshots are in the worktree's
`build/screenshots/` (gitignored).

### Not verified on an iPhone

- The background session on a device: cellular, Low Data Mode, the system's scheduling, and relaunch after iOS
  ends the app.
- A user force-quit. iOS cancels a background session's tasks then, and the next launch queues the missing pieces
  again. Only the simulator's process kill was tested.
- Free-space numbers on a near-full device.
- The keyboard's compile after the ready notification, and the "Getting ready" to Ready sequence (the simulator
  keyboard has no Full Access).
- The plan's memory and iOS gates on real 4 GB and pre-iOS-27 devices. They're unit-tested only.

Section 6 below runs most of these in the simulator. The two bullets about the simulator keyboard turned out to be
wrong: the simulator keyboard gets Full Access once it's switched on in the simulator's Settings, and the build must be
signed (`CODE_SIGNING_ALLOWED=NO` drops the App Group entitlement, so the app and keyboard don't share anything).

## 6. Simulator coverage (2026-11-23)

The real app, keyboard and background download ran on an iPhone 17 Pro simulator (iOS 27.3, Debug build, signed so
the App Group is shared). They did not run as unit tests.

**Setup**
- **The download** came from a local server (Python, `127.0.0.1:8765`) serving the pinned model files, with Range
  support. It throttled to 1–4 MB/s per connection, and could stall, cut, refuse or 503 the connections on demand. It
  logged every request, its range and how many bytes went out.
- **The app read the server's address** from a Debug-only App Group key, `diagnostics.parakeetModelBaseURL`.
- **The other Debug-only App Group stand-ins** are all compiled out of Release:
  - `diagnostics.simulatedNetwork`: `cellular`, `constrained` or `offline`;
  - `diagnostics.parakeetFreeBytes`;
  - `diagnostics.parakeetPhysicalMemory` and `diagnostics.parakeetOSMajor`;
  - `diagnostics.injectAudioClip`: a WAV the keyboard plays through the capture page's chunk path instead of the
    microphone;
  - `diagnostics.parakeetAllowCPU`.
- **Debug builds** also copy each App Group log line to the unified log, as `AereLog`.
- **Full Access** was switched on with the opt-in UI test `testZZEnableAereFullAccessHelper`.

| # | Scenario | Result | How, and what's left |
|---|---|---|---|
| 1a | Force-quit by swiping the app away in the app switcher, mid-download, then reopening | **Simulated: pass** | `testParakeetDownloadResumesAfterForceQuitInAppSwitcher` (opt-in) uses the home-indicator gesture. At the swipe, iOS closed the session's 4 open connections (broken pipe at 10–11 MB of 16 MB each). The relaunch found **0 tasks still running**, so iOS did cancel them. It queued 34 of the 47 requests and kept 68 MB. Only the 4 interrupted pieces and the ones never started were fetched; no finished piece was fetched again. The marker was the newest file, written 0.2 s after the encoder was checked. Every LFS SHA-256 matched (checked with `shasum`). |
| 1b | Force-quit, then reopen long after | **Simulated: pass** | Swiped away at 30 s, the simulator shut down (like a reboot) for 8 minutes, booted, opened: 30 requests queued, 135 MB kept, no piece fetched twice, hashes matched, marker last. Not tried: days later. Background tasks are already cancelled by then, and nothing in the code depends on time. |
| 2a | Wi-Fi drops, then comes back | **Partly simulated: pass** | The server stalled every connection for 100 s while `simulatedNetwork=offline`. Home said "No connection · The download picks up when you're online"; no request failed in the app. On recovery, the background session itself dropped the 4 stalled connections and asked again (its 60 s timeout). It finished and checked with no help from the app. Left: a real path change, where `NWPathMonitor` reports unsatisfied. |
| 2b | Started on Wi-Fi, the network becomes cellular | **Partly simulated: pass** | `testParakeetWaitsForWiFiOnCellularAndUseCellularCarriesOn` (opt-in). The host set `simulatedNetwork=cellular` mid-download. Home showed "Waiting for Wi-Fi" with Use Cellular. Tapping it cancelled the Wi-Fi-only tasks and queued 30 requests without "Wi-Fi only" (`allowsExpensiveNetworkAccess` and `allowsConstrainedNetworkAccess` = true); 135 MB were kept, and it finished. **Not simulatable:** whether the system holds back `allowsExpensiveNetworkAccess = false` requests on a real cellular path. The simulator's network is the Mac's and is never expensive or constrained. |
| 2c | Low Data Mode (constrained) | **Partly simulated** | Same app logic as 2b (`isExpensive \|\| isConstrained`); the UI flag was checked. The system side needs an iPhone. |
| 2d | Fully offline, then online | **Partly simulated: pass** | Same run as 2a. In an earlier run, `cut` (connections reset mid-transfer) made the session retry by itself. Left: true airplane mode. |
| 3a | Free-space gate | **Simulated: pass** | The model folder was put on a real 600 MB APFS disk image (symlinked into the App Group). The app measured that volume and showed "Needs space · Parakeet needs 1.04 GB free; this iPhone has 14.9 MB", and nothing downloaded. `--simulate-low-space` covers the onboarding step. |
| 3b | Space runs out during the download | **Simulated: failed before the fix, passes after** | Real ENOSPC on 600 MB and 300 MB disk images, with the gate stubbed so it would start. **Before:** joining the encoder ran out of space and left a 146 MB half-joined file. The log said "failed its check, downloading it again" 8 times, and the app ended on "Stopped · Check your connection". **After:** every request was cancelled at once, the pieces were kept, no partial file was left and no marker was written. Home shows "Needs space", and the log says "out of space, N MB kept". Moving the pieces to a bigger disk and reopening finished with **0 new requests**, and the hashes matched. The system's own temporary download file running out of space can't be produced (it sits on the Mac's disk); that error (`URLError.cannotWriteToFile`) is covered by a unit test. |
| 4 | "Getting ready" → Ready, with the download finishing while the keyboard is on screen | **Simulated: pass (CPU)** | The app was open with the Aere keyboard up in Try It, Full Access on, `parakeetAllowCPU` set. Within 2 ms of the app's "downloaded and checked", the keyboard logged "the app finished the download", then "loading" (state `preparing`), then "loaded in 1.1 s on CPU" (state `ready`). Home showed Ready with the keyboard still up. The 1-second status poll can miss "Getting ready" when the load takes 1 s; on a device the compile takes about 15 s. Keyboard process `footprint`: 24–26 MB before, 31 MB after the load. Left: the Neural Engine compile time, and footprint across repeated keyboard show and hide (not run, time). |
| 5 | Dictation with Parakeet in the simulator keyboard | **Partly simulated: Parakeet passes** | A 7.4 s clip was injected (`diagnostics.injectAudioClip`) and the mic tapped. Scribble drew the waveform and Parakeet wrote the final text exactly: "Testing 123, the quarterly report is due on Friday at 5:30, so please send your numbers to Priya before lunch." 15.1 s of audio (clip plus silence until auto-finish) transcribed in 2.38 s on the CPU; footprint 35.8 MB before, peak 103.5 MB (CPU copy, not a device number). **Not simulatable:** the live caption and the Apple fallback. Apple's SpeechAnalyzer says "Model not available" in the simulator, so there's no caption and no Apple text to fall back to. The forced fallbacks (memory gate, model missing, memory warning) were therefore not run end to end; their routing is unit-tested (`ParakeetRoutingTests`). |
| 6a | iOS gate (before iOS 27) | **Partly simulated: pass** | Only iOS 27.0–27.3 simulator runtimes work here (the 26.x runtimes are listed as unavailable). With `parakeetOSMajor=26`: "Apple · Not on this iPhone · Parakeet needs iOS 27 or later", onboarding has 5 steps (no speech step), and no request reached the server. |
| 6b | 4 GB RAM gate | **Partly simulated: pass** | The simulator reports the Mac's memory and can't fake it. With `parakeetPhysicalMemory` = 3.5 GiB: "Not on this iPhone · needs 6 GB", and no download. |
| 6c | English gate | **Simulated: finding** | Device language set to French (`AppleLanguages fr-FR`, `AppleLocale fr_FR`, reboot). The app still offered Parakeet, the onboarding speech step showed (6 steps), and Apple's model read "English (United States)". Aere ships only an English localization, so `Locale.current` is `en_FR`: the English gate can't trip from the device language. Both engines dictate English, so they stay consistent. The gate only takes effect once Aere is localized, or reads the keyboard's dictation language instead. |
| 7a | Upgrade from 903a2b4, no stored choice | **Simulated: pass** | 903a2b4 was built, installed and opened with onboarding done; nothing was stored. The new build was installed over it and opened with no arguments. Onboarding didn't return. It downloaded on its own, "Wi-Fi only", in 47 requests with no duplicates, and ended "Downloaded". `dictation.speechEngine` was still unset. |
| 7b | Upgrade, the person chose Apple | **Simulated: pass** | The old build's picker writes `dictation.speechEngine = apple`; the same value was stored here. New build: "Apple · Your choice", 0 requests. |
| 7c | Upgrade, `apple` left over from the old tests | **Simulated: pass (as designed)** | The old `ParakeetRoutingTests.tearDown` wrote `apple` to the real App Group. This can't be told apart from 7b, so such a simulator or phone stays on Apple until Parakeet is picked. Only machines that ran 903a2b4's unit tests are affected. |

**Bugs found and fixed**
- **Disk full during the download** (3b). The fix is in `48f8a64`.
  - The download stops and keeps its pieces. It says "Needs space"; it no longer says "Check your connection".
  - It no longer retries in a loop.
  - Partial joins and partial moves are removed, and a half-joined file left by a killed join is dropped at launch.
  - Free space is measured on the model folder's volume.
  - Tests:
    - `testAJoinThatRunsOutOfSpaceKeepsThePiecesAndLeavesNoPartialFile`
    - `testAJoinLeftHalfWayIsDiscardedAtLaunch`
    - `testOutOfSpaceErrorsAreToldApartFromNetworkAndBadFiles`
    - the status check in `testStatusSaysDownloadingReadyUsingAppleOrNotOnThisIPhone`
- **The unit tests' host app resumed a real 464 MB download** whenever an earlier run on that simulator had stored a
  consent (47 requests while the tests ran). The host never downloads now (`e173a54`, covered by
  `testTestLaunchesNeverDownloadOnTheirOwn`).

**Still needs a real iPhone**
- **The system honouring the request flags.** On a cellular path, it should hold back `allowsExpensiveNetworkAccess`
  and `allowsConstrainedNetworkAccess` = false (cellular, and Low Data Mode).
- **Real path changes.** Wi-Fi off and on, and airplane mode.
- **iOS relaunching Aere** in the background for session events after a jetsam kill.
- **The Neural Engine.** Placement, the compile time (about 15 s) and the "Getting ready" state on screen; the
  keyboard's real memory limit; footprint while dictating; jetsam.
- **Apple's live caption next to Parakeet,** and the three Apple fallbacks (memory gate, model missing, memory
  warning). The simulator has no Apple speech model.
- **A real 4 GB iPhone and a real iOS 26 iPhone.**
