# Dictate outside the keyboard: "Dictate with Aere", the control and the Live Activity (2026-11-27)

Master list items **B1** (the "Dictate with Aere" App Shortcut: Siri, Shortcuts, the Action button, Back Tap) and **B2**
(the Control Center / Lock Screen control), plus the Live Activity that recording needs. Workstream W4 of the Hex
parity effort. Hex paths are relative to the Hex clone at `origin/dev` `ce4034ff`.

## TL;DR

- **Press once to record, again to finish**, from Siri ("Dictate with Aere"), Shortcuts, Spotlight, the Action button,
  Back Tap (through a shortcut), the Control Center or Lock Screen control "Dictate", or Home › Dictate Anywhere ›
  Dictate Now.
- **The app records**, in the background where iOS allows it, with a Live Activity on the Lock Screen and in the
  Dynamic Island: the elapsed time, a level meter, the last words heard, ✕ (Cancel) and Done. The keyboard can't do
  any of this (master list "Dead ends": a keyboard can't start a Live Activity or a background task).
- **The text is the keyboard's text:** Apple SpeechAnalyzer (live words and fallback) and Parakeet (final text, when
  the person uses it and it's downloaded), then spoken symbols, spoken formatting, My Words and the cleanup style,
  exactly as the keyboard runs them.
- **It lands in two places:** the clipboard, and `HeldDictationStore` as a `.app` `HeldDictation`, which the keyboard's
  Paste chip (workstream W1) offers for 15 minutes. The Live Activity ends with "Copied · paste in Aere keyboard";
  Home shows the last dictation with Copy.
- **New target:** the `AereWidgets` widget extension (`com.sanskarthapa.aere.widgets`), for the Live Activity and the
  control. It needs a new App ID with the App Group in the developer portal (below).

## Design

### Pieces

| File | Target(s) | What |
|---|---|---|
| `Shared/OutsideDictationActivity.swift` | app, widgets, tests | `AereDictationActivityAttributes` (stage, start time, level, words, message), `OutsideDictationActivityContent` (the content per step, pure), the command bus, and the intents: `DictateWithAereIntent` (`AudioRecordingIntent` + `LiveActivityIntent`), `StopAereDictationIntent`, `CancelAereDictationIntent` |
| `Aere/OutsideDictationController.swift` | app, tests | The state machine, with every system piece behind a protocol; `OutsideDictationOutput` (clipboard + store + Home's last dictation) |
| `Aere/OutsideDictationEngine.swift` | app | The microphone (AVAudioSession + AVAudioEngine tap), the keyboard's speech engines, Parakeet in the app (`AppParakeet`), W1's microphone settings, the Debug scripted dictation |
| `Aere/OutsideDictationPolisher.swift` | app, tests | The keyboard's text pipeline for a finished dictation |
| `Aere/OutsideDictationLiveActivity.swift` | app | ActivityKit: start, update, end (after Hex's `LiveActivityCoordinator`) |
| `Aere/OutsideDictationShortcuts.swift` | app | `AereShortcutsProvider`: the phrases and the Shortcuts tile |
| `Aere/OutsideDictationSection.swift` | app | Home › Dictate Anywhere (below the Keyboard section) and the setup sheet |
| `Aere/OutsideDictationKeyboardShims.swift` | app | App-only copies of two keyboard types (below) |
| `AereWidgets/*` | widgets | The bundle, the Live Activity's views, the `ControlWidget` |

### The flow

```
idle ──start──▶ recording ──Done / Action button again / 5 min / call or Siri──▶ transcribing ──▶ done
  ▲                 │                                                                │          (copied + held)
  └─────cancel──────┴──── failure: no mic permission, mic busy, no speech model, nothing heard ──▶ failed
```

1. **Permission.** Denied fails at once. Never asked: from the foreground Aere asks; from the background (no prompt
   possible) the intent comes to the front (`continueInForeground`, iOS 26) and starts again there.
2. **A speech engine**, before any Live Activity (nothing records without one): SpeechAnalyzer when its model is
   installed (with the `DictationTranscriber` live companion when that's installed too), else the classic on-device
   recognizer when Speech Recognition is allowed, else Parakeet alone when it can run. None: "Open Aere to finish
   downloading the speech model" (and the Apple model's download is started).
3. **The Live Activity, then the microphone.** `AudioRecordingIntent` requires a Live Activity for as long as it
   records, or iOS stops the recording ([Doc]), so the activity is requested first. `LiveActivityIntent` is what lets
   an intent start one from the background.
4. **Recording.** Buffers go to Apple's backend and, when Parakeet will be used, to a 16 kHz copy
   (`ParakeetAudioBuffer`). The activity is updated at most once a second, and only when the quantized level or the
   last words changed (ActivityKit throttles frequent updates). The elapsed time is `Text(timerInterval:)`, so it needs
   no updates.
5. **Stop.** The microphone closes; Apple's final text (3 s cap), then Parakeet's when it ran
   (`KeyboardFinalTextRoute.finalText`, as in the keyboard); then the text pipeline; then the clipboard, the store and
   Home. The activity shows "Copied · paste in Aere keyboard" for 4 s. A background task holds the app awake from the
   moment the microphone (which kept it running) is off until the activity has ended.
6. **Cancel** (✕, or the Live Activity's ✕) drops everything; nothing is copied or held. A cancel during the
   transcription drops its result too (a generation counter).

A call, Siri or another app taking the microphone (an `AVAudioSession` interruption) finishes the dictation with what
was heard, like the keyboard's "Mic stopped. Inserted what was heard."

### Why the intent and the control run in the app

The intents are compiled into the app and the widget extension (the extension draws the control and the activity's
buttons). Because they are `LiveActivityIntent`s (and the dictation one an `AudioRecordingIntent`), iOS performs them
in the app's process, where `OutsideDictationCommandBus` has a handler. The app registers it in `AereApp.init`, not in
a view: an intent can launch Aere in the background with no scene. The bus waits up to 2 s for the handler; in the
extension there is none and the intents do nothing.

Hex makes its Control Center control a separate intent with `supportedModes = .foreground` (it always opens the
app). Aere's control runs `DictateWithAereIntent` itself, so it records without opening Aere where iOS lets it, and
falls back to the foreground the same way the Action button does. **This is the main thing to check on a device**
(forum 836958 reports `setActive` failing for a cold start from the Lock Screen on iOS 26).

### The audio session (after Hex's `AudioBackend.configureAudioSession`)

- `.playAndRecord` with `.mixWithOthers` (music or a video keeps playing), A2DP, `.defaultToSpeaker`.
- `.measurement` mode; `.voiceChat` plus voice processing on the input node when voice isolation is on (Control
  Center's Mic Mode then offers Voice Isolation).
- The category is set only when it changes: on iOS 27, setting it again from the background asks to interrupt others
  and fails with `cannotInterruptOthers` (Hex TestFlight 129).
- The preferred input follows the microphone choice: Automatic = wired/USB headset, CarPlay, Bluetooth HFP/LE (AirPods,
  so dictation works away from the iPhone), then the iPhone; iPhone Microphone = the iPhone's own.
- Session and engine calls run on their own queue (GEMINI.md's main-thread responsiveness warning).
- `UIBackgroundModes: audio` is new in Aere's Info.plist. It is used while the microphone records and for the setup window of Style for Each App (App Review
  2.5.4 "intended purpose"); nothing plays silence to stay alive.

### Microphone choice and voice isolation

The recorder follows W1's Settings › Dictation › Microphone and Voice Isolation (`Shared/DictationInputSettings.swift`,
the same settings the keyboard's capture follows): `MicrophoneRoute.capture(choice, from:)` picks the preferred input,
`MicrophoneRoute.categoryOptions(allowingBluetooth:)` the category options and `MicrophoneRoute.mode(voiceIsolation:)`
the mode (`OutsideDictationAudioSettings` in `Aere/OutsideDictationEngine.swift`). Before W1 merged, an adapter read
App Group keys with today's behaviour as the default; it was replaced in the merge commit.

### Speech in the app

- **Apple:** the keyboard's `AnalyzerSpeechBackend` / `ClassicSpeechBackend` (`SpeechRecognitionBackends.swift`),
  created directly (the keyboard's `OnDeviceSpeechRuntime` is tuned for the keyboard: prewarm, Full Access flags).
  Contextual strings: My Words and learned fixes (`DictationVocabulary.hints`), no lexicon (contacts come through the
  keyboard's `UILexicon`, which the app doesn't have).
- **Parakeet:** `KeyboardParakeet.load(onCPU:)` and its budget, called from `AppParakeet`, not `KeyboardParakeet` itself:
  the keyboard object writes the keyboard's status for Settings, which the app mustn't overwrite. FluidAudio is now
  linked into the app target too. Rules:
  - used when the plan says Parakeet (chosen or default, 6 GB, iOS 27, English, downloaded); the keyboard's measured
    limit doesn't apply to the app;
  - loading starts when a dictation starts; the final text waits at most 8 s for a load still in flight (the first
    load compiles for the Neural Engine, 15–17 s on Hex's iPhone 17 Pro), else Apple's text;
  - same audio cap as the keyboard (90 s; longer is Apple's) and the same memory checks (`os_proc_available_memory`);
  - the model is released on a memory warning and when the app goes to the background idle. iOS 27 counts Neural
    Engine memory against the process and restricts background Neural Engine use (master list F2): **on a device,
    check whether Parakeet loads and transcribes in a background (locked-screen) dictation; if not, Apple's text is
    used, which is correct but slower to be right.**

### The text pipeline (`KeyboardPipelinePolisher`)

The keyboard's `finishDictation` minus what needs a field: `SpokenSymbols` ("comma", "heart emoji"),
`SpokenFormatting` (5:30, lists, emails; follows the Formatting switch), My Words and learned fixes, the cleanup style
or Translate What I Say (`DictationPostProcessing.fromSettings()`, the keyboard's 4 s / 8 s caps, falling back to the
rules), formatting again, your spellings, and a capital at the start (Casual stays lower case). The result in the store
is final, and W1's Paste chip inserts `.app` text as it is. The store keeps one item; the newest wins, whichever side
wrote it.

### Keyboard files compiled into the app target

Added to the app target unchanged (pbxproj target membership only): `SpeechRecognitionBackends.swift`,
`KeyboardParakeet.swift`, `SpokenSymbols.swift`, `SpokenFormatting.swift`, `DictationVocabulary.swift`,
`KeyboardBarFeatures.swift`, `EmojiData.swift`, and the `emoji.json` resource (148 KB, for spoken emoji names).
`DictationCleaner.swift`, `FillerWordCleaner.swift` and `DictationTextFormatter.swift` were already there.

Two keyboard types those files name live in files that would drag the whole keyboard in
(`WebViewDictationEngine.swift`, `SmartChips.swift`), so `Aere/OutsideDictationKeyboardShims.swift` has app-only
copies: `DictationEngineError` and `EmojiSuggester.curated`. `OutsideDictationShimTests` fails if the emoji table
drifts from the keyboard's. If either original file ever joins the app target, delete its copy (the build fails with a
duplicate type).

**No keyboard source file was edited.**

### Debug hook

`--outside-dictation-script "<words>"` (Debug builds; stored as `debug.outsideDictationScript` in the App Group, cleared
by a launch without it) replaces the microphone and the speech engine with a script heard a word every 0.15 s. The
simulator has no speech model, so the UI tests use it; the Live Activity, the text pipeline, the clipboard and the
store are the real ones.

## Entitlements and signing

- **New App ID** `com.sanskarthapa.aere.widgets` (team UK7W47N4TX) with the **App Groups** capability set to
  `group.com.sanskarthapa.aere` (`AereWidgets/AereWidgets.entitlements`). Live Activities and controls need no
  capability of their own.
- The app's entitlements are unchanged. Its Info.plist gains `NSSupportsLiveActivities` and
  `UIBackgroundModes = [audio]` (no capability needed for either), and the microphone purpose string now mentions
  Dictate with Aere.
- Automatic signing: building with `-allowProvisioningUpdates` while signed in to the team in Xcode registers the App ID
  and makes development and App Store profiles. Or register it by hand in Certificates, Identifiers & Profiles, enable
  App Groups and pick the group.
- `scripts/testflight.sh` needs no change: it already checks every `PlugIns/*.appex` for matching versions, and the
  widget's Info.plist takes `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` (target settings 1.0 / 1, overridden
  by the script's build number). `ExportOptions-appstore.plist` uses automatic signing, so it needs no per-target
  profile entry. `scripts/verify.sh` builds the scheme, which now builds and embeds the widget extension.

## App Store review notes

- **2.5.4 (background audio):** the `audio` mode has two uses. One: while the microphone records a dictation the person
  started (Action button, Siri, control), with a Live Activity showing it and Done / ✕ to stop it; it stops by itself
  after 5 minutes. Two: the Picture in Picture window with the setup steps of Style for Each App, which the person starts
  with a button (its review note is in `style-per-app.md`). Nothing keeps the app alive otherwise. Suggested review
  note: "Aere records only while a dictation the user started from the Action button, Siri, Shortcuts or the Control
  Center control is running; the Live Activity shows it and stops it. The text is copied for the user to paste."
- **2.5.11 (Siri/Shortcuts):** the phrases name the app and describe the action ("Dictate with Aere").
- **5.1.1 / privacy:** audio never leaves the iPhone; nothing new is collected. The microphone purpose string covers
  the new use. The clipboard is written only with the dictation the person just made.
- **4.4.1 (keyboards):** unaffected; the keyboard doesn't open the app or start any of this.
- Privacy manifest: the app's manifest already declares everything the keyboard's does (FluidAudio is now in the app
  too). The widget extension calls no required-reason API.

## Device checklist

Build with `-allowProvisioningUpdates` (or after registering the App ID), install, open Aere once (it registers the
intents and the control), allow the microphone.

1. **Siri:** "Dictate with Aere" → Live Activity appears, orange dot, speak, "Dictate with Aere" again (or Done) →
   "Copied · paste in Aere keyboard"; paste in Notes; the Aere keyboard's Paste chip offers it (with W1).
2. **Action button** (Settings › Action Button › Shortcut › Aere › Dictate, and also Controls › Aere › Dictate): from
   the Home Screen, inside another app, and with the screen **locked**. Press, speak, press again. Check the text and the
   Dynamic Island.
3. **Back Tap** (a shortcut made in Shortcuts with Aere › Dictate, then Accessibility › Touch › Back Tap › Double Tap ›
   that shortcut; check whether the App Shortcut is listed there directly): double tap, speak, double tap.
4. **Control Center:** add the Dictate control; tap it with Aere closed (force-quit first) and with Aere in the
   background. Does it record without opening Aere, or does Aere come forward (the `needsForeground` path)? Note which.
5. **Lock Screen control:** put Dictate in a Lock Screen control slot; tap it locked (Face ID not yet passed).
6. **Dynamic Island / Lock Screen banner:** the timer runs; the level bars and the last words update about once a
   second; ✕ cancels (nothing copied); Done finishes; the activity says "Copied · paste in Aere keyboard" then goes.
7. **Background recording with the screen locked:** start from the Action button, lock, talk for 30–60 s, finish from
   the Lock Screen banner. Then a 2-minute one (past Parakeet's 90 s: Apple's text). Then leave one running: it stops
   itself at 5 minutes.
8. **Interruptions:** a phone call or Siri mid-dictation keeps what was heard. Music playing keeps playing.
9. **Engines:** with Parakeet downloaded, the `[Outside]` lines in Developer › Diagnostic log say "Speech: SpeechAnalyzer
   … + Parakeet" and "Parakeet loaded in … s"; compare a foreground and a locked-screen dictation (iOS 27's background
   Neural Engine rule). Check the app's memory in Xcode's gauge during a Parakeet dictation.
10. **Bluetooth / CarPlay:** with AirPods connected and the microphone choice on Automatic, the AirPods' mic records
    (try it with the iPhone across the room). On iPhone Microphone, the iPhone's mic records and audio stays in stereo.
11. **Permissions:** with the microphone never asked, run from the Action button: Aere should come forward and ask.

## Simulator results (2026-11-27, Xcode 27.3 beta, iOS 27.3 iPhone 17 and iPhone Duo simulators)

The Mac was heavily loaded (load average 300–500, 13 simulators booted by other sessions), which made timing and
pixel-geometry tests flaky; failures were compared with the base commit (9d79786) on the same simulator.

- **New unit tests** (`OutsideDictationTests`, 36): state machine (record → transcribe → copied/held, toggle, cancel
  while recording and while transcribing, mic denied, undetermined permission in the background → foreground,
  speech model missing, mic that won't start in the foreground and in the background, nothing heard, interruption,
  5-minute limit, throttled Live Activity updates), store writes (clipboard, `HeldDictationStore`, Home's last
  dictation, expiry, replacement, clear), Live Activity content and stale handling, the command bus, the text pipeline,
  and the emoji-table copy staying equal to the keyboard's. All pass.
- **Full `AereKeyboardTests`** (iPhone 17, after merging W1): 892 tests, 16 skipped, 1 failure (before the merge: 860,
  16, the same 1 failure), `LanguageModelTests.testDecoderLatency` (5.3–5.8 ms against a 5 ms budget, the load above; the
  decoder isn't touched here).
- **`OutsideDictationUITests` (4) plus `testAppLaunchLiveFieldFocusAndClear`, after merging W1:** pass on the iPhone 17
  (5/5) and on the Duo unfolded and closed (4 passed, 1 skipped each); the Live Activity check
  passes on the iPhone 17 (the Dynamic Island showed Aere's mark and timer from the Home Screen) and is skipped on the
  Duo (no Dynamic Island there).
- **Full UI suite, iPhone 17 (before the W1 merge and the Home move):** 77 tests, 47 passed, 25 skipped, 5 failed: `BarToolsUITests.testLiveMoreMenuOpens…`,
  `DuoUnfoldedKeyboardTests.testTypingOnBothHalves…`, `KeyboardEndToEndTests.testLiveEmojiGridGlides…`,
  `testLiveKeyboardRedrawsAfterDismissAndReshow` (platter-geometry and timing checks) and the Live Activity UI test (a
  scroll-into-view bug in the test, since fixed). The four keyboard tests fail on the base commit too on this Mac
  (A/B on the Duo: base 4/4 failed, this branch 3/4 failed).
- **Device builds:** `generic/platform=iOS` Debug and Release, unsigned: succeed. Signed without
  `-allowProvisioningUpdates`: fails only for AereWidgets ("doesn't include the App Groups capability"), as expected
  until its App ID exists.
- **Size:** Release app executable 5.4 MB → 13.2 MB (FluidAudio and the keyboard's speech files now in the app);
  AereWidgets 0.4 MB; the Release `Aere.app` 41 MB → 49 MB.
- Not testable in the simulator: the real microphone and speech models, Siri, the Action button, Back Tap, Control
  Center, the Lock Screen, background recording.

## Proposed copy (not added; Lessons.swift and What's New belong to the owner)

- **What's New:** "Dictate anywhere. Say “Dictate with Aere”, or put it on the Action button or in Control Center:
  Aere listens, copies the text, and the keyboard offers it to paste."
- **Lesson idea ("Dictate without the keyboard"):** Step 1, open Home › Dictate Anywhere › Dictate Now and say a
  sentence. Step 2, tap Done; the text is copied. Step 3, open the Try It field and tap the Paste chip (needs W1's
  chip). Event to listen for: a `.app` item appearing in `HeldDictationStore`.

## Incognito and the history (1.1, 2026-12-30)

- With Incognito on at any time of a dictation, the text is only copied: no Paste chip, no last dictation on Home, and Save What You
  Copy passes that copy over. Home shows it until the person leaves Aere or Home. The Live Activity says "Copied".
- Home's last dictation belongs to the dictation history: 7 days at most, gone when the history is cleared or turned off.
- The app asks `AppGroupConfig.isIncognitoStillOn()`, not `isIncognitoActive`. Only the keyboard ends Incognito, when it next
  appears, so the stored switch can stand on for days. A keyboard that stays up renews the time every 4 minutes.
