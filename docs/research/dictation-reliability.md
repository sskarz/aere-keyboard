# Dictation reliability (Hex parity, workstream W1)

2026-11-27, branch `feat/hp-w1-dictation`. Four things, after Hex (anomalyco/hex, MIT, `dev` at ce4034f):

1. **A dictation the keyboard is stopped in the middle of is kept** and offered back as a hand-drawn Paste chip.
2. **✕ on a long dictation can be undone** ("Discarded 0:42 · Undo").
3. **Voice Isolation** (Settings › Dictation › Microphone), off by default.
4. **Microphone choice** (Automatic / iPhone Microphone).

Credits: `THIRD_PARTY_NOTICES.md` ("Hex: dictation reliability").

## 1. Keeping a stopped dictation

### What stops a keyboard mid-dictation, and what it hears

| Event | What the keyboard gets (simulator, iOS 27.2/27.3) | What Aere does |
|---|---|---|
| Keyboard dismissed, field changed | `viewWillDisappear` | stop at once, hold, finish the text quickly |
| Host app to the background (home, app switch), screen lock | **nothing**: no `viewWillDisappear`, no `NSExtensionHost…`, `UIScene…` or `UIApplication…` notification (probed all twelve names). The keyboard goes on running (a synthetic dictation kept recording ~25 s after the home button), then iOS freezes it without a word; it thawed only when something reached it again (the scribble display link logged "no frame for 139 s"). | the **freeze watch** notices the gap when the keyboard thaws in its field; the **in-progress record** covers a keyboard iOS ends while frozen. Back within the running window, the dictation simply goes on (a real capture interrupted meanwhile is handled by `CaptureWatch` as before) |
| Host resigns active / enters background (device) | `NSExtensionHostWillResignActive` / `DidEnterBackground` are documented for extensions and Hex observes the latter, but none arrived in the simulator | observed anyway: resign active = checkpoint, background = stop and hold (device checklist) |
| Memory warning | `didReceiveMemoryWarning` | checkpoint, then finish now (insert, the keyboard is still up); the record goes once the text is in |

### Pieces

- **`DictationRecordingFile`** (`AereKeyboard/HeldDictationRecording.swift`): every PCM chunk the capture page posts is
  appended to `HeldDictationStore.audioDirectory/recording-<uuid>.wav` (16-bit mono at the page's rate, ~96 KB/s at
  48 kHz) on a utility queue, one `write` per 43 ms chunk; nothing is buffered in memory. The WAV header is patched at
  each checkpoint and at the close, so the file is readable as it stands even if iOS ends the keyboard later. Deleted on
  ✓ (once the text is in) and ✕. Only when the dictation may be held: never in a password / code / card field, in one
  that hasn't said what it is (`FieldTraits.isBlank`) or with Incognito on (`recordsForRecovery`). The folder is left out of
  iPhone backups.
- **`InProgressRecording`** (App Group `dictation.recordingInProgress`), after Hex's `KeyboardInterruptedRecording`:
  the dictation recording now (file, length at the checkpoint, caption). Written every 5 s while recording
  (`checkpointDictation`), on resign active and on a memory warning. Kept apart from `HeldDictationStore`, so a dictation
  in progress never replaces a held one (W4's `.app` text, say) until it is really cut short. A keyboard that finds a
  record it isn't writing (`adoptOrphan`, on every offer) turns it into a held dictation to transcribe.
- **The freeze watch** (`heldWatchTick`): a 1 s main-run-loop `Timer` on the wall clock while recording (not a display
  link, CLAUDE.md's frame-clock rule). A gap of 5 s or more between two ticks is a keyboard that was frozen and thawed
  (`MainThreadStallWatch` logs hangs from 1 s; none near 5 s has been seen): the dictation stops, is held, and the chip
  shows in the same field at once.
- **`interruptDictationForDisappearance`** (`AereKeyboard/HeldDictationRecovery.swift`) by state:
  - *recording*: `WebViewDictationEngine.interrupt(keepRecording:)` stops the page without waiting for it (WebKit may not
    answer once the keyboard is going), closes the recording and hands it over, and starts the final text from what was
    heard (Parakeet if loaded, else Apple's finish, 2 s). The recording is held at once (text empty, the caption as
    `fallbackText`); when the quick finish lands the text replaces it (`HeldDictationStore.resolve`, the file deleted).
    A quick finish that heard nothing leaves the recording for the next keyboard, which has time to spare.
  - *transcribing* (✓ was tapped): the recording is held, and ✓'s own transcript goes to the hold when it arrives
    (`heldDictationReceivedTranscript`, matched by a per-dictation serial so a late ✓ never lands in a later dictation).
  - *cleaning up*: the transcript is held; Paste runs the cleanup again.
  - Words already in the field ("Show Words in the Text Box", on by default) stay there as typed text, as before, and
    nothing is held: there is nothing to paste back.
- **The chip** (`HeldDictationChipView`, `HeldDictationChip.offer`): offered on every appearance and when the host is
  active again, for any held dictation, `.interruptedKeyboard` or `.app`:
  - "Dictation stopped at 0:44 · Paste" (`.app`: "Dictation from Aere · Paste"), an ink chip with the `text.badge.plus`
    drawing and an ink ✕ (a template image, not a Shape, for XCUITest). No new icon names.
  - Recording only: "Dictation stopped at 0:44 · Transcribing…" while `HeldDictationTranscriber` runs it through the
    keyboard's own engines (it waits up to 8 s for a Parakeet still loading, reads the file in 0.5 s pieces, then
    `KeyboardFinalTextRoute` as a live dictation). Fails → the caption, else the dictation is dropped.
  - Paste: `.interruptedKeyboard` text is the raw transcript and goes through `finishDictation` (spoken symbols,
    formatting, My Words, the user's cleanup style, as if ✓ had been tapped); `.app` text is final and goes in as it is
    (spacing and first-word case only). ✕ forgets it and deletes the recording. Typing, a suggestion or a new dictation
    hide it until the keyboard next appears (the old "Paste Dictation" deleted it on the first keystroke). Lifetime
    15 min (`HeldDictationStore.lifetime`), then it and its recording go.
  - Never offered in a password / code / card field; never held from one or from Incognito.
  - The older text-only store (`dictation.interruptedText`) is taken over once.
- **Stray files**: on every appearance (off the main thread) recordings no held item or in-progress record names and
  older than 10 min are deleted.

### Memory and cost

No audio is kept in memory beyond what was there before (Parakeet's 16 kHz copy). Disk: ~96 KB/s while recording,
deleted at the end. A checkpoint every 5 s is one `seek`/`write` of 44 bytes and one small App Group write. The held
transcription runs only when the chip asks, with the same engines and budgets as a live dictation.

### Hex comparison

Hex holds the *text* in `keyboard.heldDictation` and the *recording* in `keyboard.interruptedRecording` (24 h), inserts
the held text by itself in the same field within 30 s, and offers "Paste dictation" elsewhere for 10 min, with "Stopped
at 0:45 / The screen locked or you left the app". Aere always asks (the chip), because the field the keyboard comes back
to may have changed under it; keeps 15 min (the shared contract); and also catches the freeze itself, which Hex's
`keyboardWillHide` doesn't see in the simulator either.

## 2. ✕ on a long dictation: Undo, not a confirmation

Hex 3.5.0 (desktop Labs › Confirm long cancels, `src/dictation/cancel_confirm.rs`): after 10 s of recording, the cancel
shortcut asks for a second press within 3 s. Aere keeps ✕ a single tap and offers Undo instead:

- ✕ on a dictation of 10 s or more (`DictationCancelRestore.longDictation`; recording, transcribing or cleaning up)
  stops the mic at once and returns the bar as always, then shows **"Discarded 0:42 · Undo"** for 6 s (the bar's notice,
  like "Edited · Undo"). Undo inserts it as if ✓ had been tapped (cleanup included); tapped while the text is still being
  finished, the bar shows "Transcribing…" until it is. Typing, a new dictation or the keyboard going ends the offer.
  Shorter dictations cancel exactly as before, no notice.
- **Why Undo:** a confirmation stands in the way of every cancel the user meant, and a second press turns into a habit
  (✕✕) that no longer protects anything. Undo costs nothing when the cancel was meant and one tap when it wasn't, keeps
  ✕'s muscle memory and the mic going off at once, and matches the bar's other "· Undo" notices.
- **Privacy:** the text is finished from what was heard, kept in memory only, for 6 s, never logged, never inserted
  unless Undo is tapped; nothing is kept from a password field or Incognito. The recording is deleted at ✕.

## 3. Voice Isolation

`AppGroupConfig.voiceIsolationEnabled` (`Shared/DictationInputSettings.swift`), **off by default**. Off, the capture page
asks for exactly what it always did: `echoCancellation: false, noiseSuppression: true, autoGainControl: true`
(`CaptureRequest.standard`; a test checks the page's own default too). On: `echoCancellation: true` as well (WebKit's
voice processing). The app's recorder (W4) should record in `MicrophoneRoute.mode(voiceIsolation:)`: `.voiceChat` on
(iOS voice processing, and Control Center's Mic Mode can offer Voice Isolation), `.measurement` off.

## 4. Microphone choice

`AppGroupConfig.microphoneChoice`, default **Automatic**.

- **The app** (W4) owns an `AVAudioSession`, so it can do it properly: `MicrophoneRoute.capture(choice, from:
  session.availableInputs.map(Microphone.init))` picks the input by port (Automatic: wired headset, USB, CarPlay, else
  then Bluetooth HFP/LE such as AirPods, else the iPhone), `categoryOptions(allowingBluetooth:)` adds `.allowBluetoothHFP`
  for Automatic, then `setPreferredInput`.
- **The keyboard** can't run an audio session (GEMINI.md), and WebKit records in its own process with its own session.
  What it can steer:
  - getUserMedia's `deviceId` (WebKit then prefers that input). `enumerateDevices` lists the inputs, labelled only once
    the page has had the microphone, so the page opens WebKit's default first, lists, and reopens on the chosen input if
    it differs (Hex's approach; a second getUserMedia only when moving). The chosen id is remembered for the page's life.
  - Labels are names, not port types: the iPhone's own is "iPhone Microphone" (`/iphone|ipad|built-in|internal/`), any
    other is "external". A wired headset, USB, a car and AirPods can't be told apart by label.
  - `AVAudioSession.sharedInstance().currentRoute.outputs` *can* be read in the keyboard without setting a category or
    activating anything (off the main thread: `CaptureRoute`, refreshed on appearance, on route change and per
    dictation). That says whether Bluetooth is playing.
  - So: **Automatic** = WebKit's default, unchanged (AirPods, a headset or the car when connected). **iPhone Microphone**
    = always the built-in label.
  - Not done: Hex sets the keyboard's own session category to list `availableInputs` by port (it says CarPlay and HFP
    inputs only show there). Setting a category in Aere's keyboard is a behaviour change nobody has device-tested; the
    route read is enough for the three choices. If the device test shows WebKit already avoids HFP, Automatic is a no-op.
- The log says which kind of input opened (`input builtIn/external`, never its name).

**Default behaviour:** unchanged for everyone. W1 first made Automatic skip AirPods' microphone (Hex's default, so music
keeps full quality); the owner reversed that on 2026-11-27: people dictate with AirPods away from the iPhone, where its
own microphone wouldn't hear them. So Automatic keeps the connected headphones' microphone, and "iPhone Microphone" is
there for anyone who prefers music quality. A stored "Bluetooth Too" from a test build reads as Automatic.

## Settings UI

`Aere/MicrophoneSettingsSection.swift`, one line in `VoiceSettingsSection`: a "Microphone" section (the choice as a
menu row with its explanation, the Voice Isolation toggle).

## Tests (simulator)

Unit (`AereKeyboardTests/DictationReliabilityTests.swift`): store lifetime / replace / resolve / forget / stray files /
old JSON; the WAV writer and checkpoint; chip offer rules and wording; Undo thresholds; constraints and the page's own
default; mic resolution per choice and route; the app recorder's port order; view-model flows (stopped while recording,
transcribing, a recording-only hold transcribed by the chip, fallback, drop, `.app` pasted as is, dismiss, privacy and
Incognito, checkpoints not replacing a held item, the freeze watch, taking over an ended keyboard's recording, memory
warning, Undo while recording and transcribing, typing ends Undo, settings followed). Updated: `DictationFlowTests`,
`PrivacyModeTests`, `LiveFieldTextTests` (the old store).

UI (`AereKeyboardUITests/HeldDictationUITests.swift`, Aere's Try It field + synthetic speech; live words turned off
for the run and back on after): the keyboard dismissed mid-dictation (a drag down the page) and reopened shows the
chip, Paste puts it in; a recording-only hold ("~" in the script makes the stopped keyboard unable to finish, as one iOS
froze) shows Transcribing… then Paste; ✕ on the chip forgets it (not offered again after another dismiss); Undo after ✕
on an 11 s dictation, none after a short one. The home button isn't used: in the simulator it doesn't stop the keyboard
(see the table), so the freeze path is covered by unit tests (`heldWatchTick` with a moved clock, `adoptOrphan`).

**Simulator note:** the iOS 27.2 iPhone Duo runtime (`iOS-27-2-iPhone19-4`, the base Duo for these workstreams) can't
read the hinge (`XCUIDevice.hinge.angle`: "Getting hinge angle is unsupported on this device"), so
`TEST_RUNNER_DUO_POSTURE` and anything reading `KeyboardTestConfiguration.current` (e.g. `LiveKeyboard.attach`) fail
there. The posture was set with the simulator's own posture control instead, and these tests attach their screenshots
without reading the hinge.

**Results (2026-11-27, Mac load average ~700 from parallel sessions):**
- `AereKeyboardTests` (iPhone Duo, iOS 27.2): 856 tests, 16 skipped, 2 failed, both timing checks under load
  (`LanguageModelTests.testDecoderLatency` 5.25 ms vs < 5 ms, untouched autocorrect code, fails again alone at 5.8 ms;
  `ScribbleDictationTests.testPartialTextReachesTheNoteWithinAFrame` 66 ms vs < 40 ms, passes alone twice). The 45
  new and updated dictation tests pass.
- `HeldDictationUITests` + `VoiceDictationUITests`, 7 tests: iPhone Duo iOS 27.3 unfolded 7/7 and closed 7/7; iPhone 17
  iOS 27.2 6/7 then the seventh (the run's first, the keyboard slow to become active) passed on its own; iPhone Duo iOS
  27.2 closed: the four held tests passed (across two runs), the voice tests fail there on the hinge read (above).

## Device checklist (what the simulator can't prove)

1. **Screen lock mid-dictation** (iPhone 17 Pro, Notes): dictate 20 s, press the side button, wait 30 s, unlock.
   Expect the chip "Dictation stopped at 0:2x · Paste" (or Transcribing… first). Paste gives the full text, cleaned.
   Check the App Group log for "frozen … mid-dictation" vs "Host in the background" to learn which path fired.
2. Same, but wait 10 min locked (iOS likely ends the keyboard): unlock, the chip should show Transcribing… then Paste
   ("Took over a recording a stopped keyboard left").
3. **App switch** mid-dictation (swipe to another app, back after 10 s): chip in the original field.
4. Control Center pulled down 3 s mid-dictation: the dictation should go on (a gap under 5 s), not stop.
5. Memory warning: dictate a long time with Parakeet loaded; if iOS warns, the text goes in.
6. **Undo**: dictate 15 s, ✕, Undo within 6 s; and ✕ on "Transcribing…" of a long one.
7. **Voice Isolation** on: dictate next to music from a speaker; compare with off (WebKit echo cancellation). Check the
   mic indicator and that the start isn't slower.
8. **Bluetooth**: AirPods connected, Automatic: dictation hears you through the AirPods with the iPhone across the room.
   iPhone Microphone: built-in mic, music in the AirPods keeps full quality. iPhone Microphone with a wired/USB headset:
   built-in.
9. **CarPlay**: Automatic records from the car's microphone (WebKit's default), a Bluetooth car kit too.
10. Check `NSExtensionHostWillResignActive` / `DidEnterBackground` arrive on the device (App Group log "Host resigning
    active", "Host in the background").

## Lesson / What's New copy (for the orchestrator)

- What's New: "**Never lose a dictation.** If your iPhone locks or you switch apps mid-sentence, Aere keeps what you
  said and offers it back: tap *Paste* in the bar. And ✕ on a long dictation can be undone for a few seconds."
- What's New: "**Microphone and Voice Isolation.** Choose which microphone dictation uses with AirPods or in the car, and
  turn on Voice Isolation for noisy places (Settings › Dictation)."
- Lesson idea ("Try it"): start dictating, press ✕ after 10 s, then tap Undo. (A lock-screen lesson can't be scripted.)
