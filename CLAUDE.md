# CLAUDE.md: Aere

@GEMINI.md

The file imported above has the original architecture notes (the hidden WKWebView mic, App Group, verify.sh). Parts of it predate the Aere rebrand. Where they disagree, this file is current.

## What the app is now

**Aere** is an iOS dictation keyboard.
- Bundle ID: `com.sanskarthapa.aere`. Keyboard: `com.sanskarthapa.aere.keyboard`. App Group: `group.com.sanskarthapa.aere`.
- Repos: `sskarz/aere-keyboard` (the app, open source under GPL-3.0) and `sskarz/aere-site` (website, aere.sanskar.dev).
- App Store: https://apps.apple.com/us/app/aere-keyboard/id6838060251. Updates go there, no TestFlight betas any more (owner, 2026-12-30).

**Speech** (`AereKeyboard/SpeechRecognitionBackends.swift`, `KeyboardParakeet.swift`)
- **Live text:** Apple `SpeechAnalyzer`. A fast `DictationTranscriber` drives the live caption, and `SpeechTranscriber` runs alongside it.
- **Final text:** NVIDIA **Parakeet TDT 0.6B v2** (via FluidAudio) is the default, running inside the keyboard on the Neural Engine. It is downloaded during onboarding (464 MB, background + resumable). Once a language other than English is on, the multilingual **v3** replaces it (see Hex parity below).
- **Fallback:** if a memory or device check fails, it falls back to Apple.
- **Write-up:** `docs/research/parakeet-in-keyboard.md`, including the simulator coverage table.

**Cleanup** (`AereKeyboard/DictationCleaner.swift`, `FillerWordCleaner.swift`)
- Runs Apple's on-device Foundation Model, Rambler-style: it removes fillers and resolves changes of mind ("at 5, nevermind 6" → 6).
- **Casual** style is all lower case, with commas only and never periods.
- Write-ups: `docs/research/rambler-cleanup.md`, `casual-style.md`.
- **Your own key** (`Shared/OwnKeyCleanup.swift`, `OwnKeyCleaner.swift`, off by default): Groq, Cerebras or OpenRouter does the cleanup, then Apple's model, then the rules. The only network code in the keyboard. The key is only in the Keychain, with `AppGroupConfig.suiteName` as its access group. Nothing goes out where `keepsNothing` is true, checked right before each request. New kinds of text or a new provider need a higher `consentVersion`. Write-up: `docs/research/own-key-cleanup.md`.
- **A style for each app** (`Shared/AppStyles.swift`, `UseStyleForAppIntent`): a Shortcuts automation names the app. `DictationStyleChoice.current` is the one place that decides the style. Write-up: `docs/research/style-per-app.md`.

**Spoken symbols** (`AereKeyboard/SpokenSymbols.swift`): "question mark", "new line", "laughing emoji" → symbols, for every engine. Write-up: `docs/research/spoken-symbols.md`.

**Autocorrect and predictions** (`TextPredictionEngine.swift`, `KeyboardViewModel.swift`, `AutocorrectDecoder.swift`, `NeuralPredictor.swift`)
- Handles a lagging host, decides the previous and current word together, and undoes per word.
- **Language model:** a conversational Kneser-Ney 4-gram (kbdict v2, ~15 MB, memory-mapped), trained only on permissively licensed text (credits in `THIRD_PARTY_NOTICES.md`).
  - Since 2026-11-25 it has no Leipzig corpora, because their licence version couldn't be confirmed. SODA (CC BY 4.0) replaces them.
  - Word frequencies are calibrated on the training text's own counts.
  - The word list is byte-identical to before, so the neural model's vocabulary still maps.
  - Write-up: `docs/research/language-model-sources.md`.
- **Space-aware decoding** (ideas from AOSP LatinIME): a tap near the space bar can be a space or a letter, and 2- and 3-word splits are searched, so "seevyou" → "see you".
- **Neural next-word model:** a 2-layer LSTM, int8 Core ML, 9 MB, run once per word boundary and mixed 0.7 neural / 0.3 n-gram.
  - It is fine-tuned on Tatoeba and Taskmaster (`neural-next-word-v2.md`). Training is in `tools/train_nwp/`, and its training text must exclude the dev400 and locked300 eval sentences.
  - **After a space**, `TextPredictionEngine.prefetchNeuralBoundary` starts the model pass off main, and the bar redraws when it lands. Before 2026-11-25 nothing started that pass, so the bar after a space was the n-gram's alone (`next-word-top3.md`).
- **Wave 2 (2026-11-25):**
  - **Short words** (`short-word-correction.md`): lone letters are read in context, the next-letter prior uses the previous word, and taps on the top edges of return and "." are weighed against the letters above them.
  - **Space merge** (`space-merge-decoding.md`): a c/v/b/n/m tap that landed on space is merged back at the next word boundary ("fi e" → "five"). This is step 0 of `retroactiveCorrection`.
  - **Real-word rescorer** (`RealWordRescorer.swift`, `real-word-correction.md`): real-word typos ("give" for "five") are rescored by the neural model plus the taps.
- **Not built yet:** the multi-word plan's 3-word window (Stage 3). Known gaps:
  - Stray "." taps land deeper in the key than the 0.10-pitch edge band, so they aren't fixed ("se.d").
  - Next-word top-3 is still short of Apple's.
- **Never edit text on a timer** (`autocorrect-before-send.md`): corrections need a key or a bar tap. An app's Send button can't be caught in time. Return goes in one main-loop turn after its corrected word, so the app sends it; web fields keep the two in one piece.
- **Size budget:** the user allowed 18.5 MB for the neural model plus the LM together.
- Write-ups: `docs/research/multi-word-autocorrect.md`, `neural-next-word.md`, `autocorrect-comparison.md`, plus those named above.

**Slide to Type** (`SwipeDecoder.swift`, `SwipePlane.swift`, `SwipeNetwork.swift`, `docs/research/swipe-typing.md`): on by default, a toggle on the Layout page, never in private fields.
- **`SwipePlane`** turns a split keyboard's swipe into the same swipe over a one-piece one; the decoder sees one centre per letter.
- **`SwipeNetwork`** (`Swipe.kbswipe`, 1.14 MB) reads which keys the finger aims at, for English's letter layout only (English, Portuguese). The decoder adds the language model. Without it swipes are read by geometry, as before.
  - **Memory:** it loads after the keyboard appears and only with 40 MB free, never while dictating, and goes at a memory warning until the keyboard next appears. It isn't loaded with Slide to Type off, or when no typing language has English's letter layout (`KeysFeatures.prepareSwipeNetwork`).
  - **Order:** a swipe's word is worked out off the main thread. Anything new that reads or edits the text, or leaves the field, calls `flushPendingSwipe()` (or `flushPendingEdits()`) first.
  - Trained by us on FUTO's MIT recordings (`tools/train_swipe/`). Never use FUTO's own weights, outputs or code. The recordings stay out of the repo.
- **Names and your own words** (`SwipeWords.swift`): a small table beside the dictionary, which can't grow. It holds contacts' names (iOS's lexicon; never ask for the contacts permission, never store or log them), My Words, learned words, and 20,000 common names (`names.kbnames`, built by `tools/build_swipe_names.py`). A name must never beat a common word: retune with `bench.sh --names --own` on dev.
- **Accuracy numbers for real swipes** come from the recorded test slice (`testFutoRealHumanSwipes`, `tools/train_swipe/bench.sh`), not from the synthetic finger, and can't be set beside the December 2026 Hex comparison: another sample.

**Space-bar trackpad** (`AereKeyboard/TrackpadLineNavigator.swift`, `docs/research/vertical-trackpad.md`): hold space and drag to move the cursor, up and down as well as sideways, since 2026-11-25.
- A keyboard can only move the cursor by an offset, so vertical steps are computed from the text around the cursor:
  - Lines ended with return are exact, with a sticky goal column.
  - Wrapped paragraphs are estimated from the keyboard's width and the body font's size.
  - `TrackpadTextMap` follows the moves itself, because hosts show only the paragraphs around the cursor and update late.
- Two-thumb selection extends vertically too.

**Bottom-row editor** (`Aere/BottomRowEditorView.swift`, `AereKeyboard/BottomRowSolver.swift`): in the app, not the keyboard. It reorders and resizes the bottom-row keys, adds or removes emoji, period and comma, and sets the key height (S/M/L/XL). The globe key is forced back when iOS needs it.

**Keyboard looks (2026-12-29)** (`Shared/KeyboardLook.swift`, `KeyColors.swift`, `docs/research/keyboard-looks.md`): Appearance › Keyboard Look, one setting (`KeyColorTheme`) for the whole keyboard: iPhone (default), Liquid Glass, and the five hand-drawn key colours.
- **The chrome follows from the look** (`KeyboardChrome`: drawn, clean, glass), it is no setting. It travels as a UIKit trait bridged to SwiftUI (`\.keyboardLook`). Build new bar controls and panels from the shared primitives (`InkRoundButton`, `InkFace`, `InkIconView`, `KeyboardBarGlyph` …) and they follow by themselves; never draw a pen stroke or a hatched shadow directly.
- The dictation bar is hand-drawn around the Scribble effect and clean around the others, in every look. Under Liquid Glass it is not glass (owner, 2026-12-29) but the iPhone look's bar, with Light until the person picks an effect.
- **Glass is drawn**, as nine-part images shared by every key of a radius (`KeyboardGlass.swift`), never a `UIGlassEffect` per key: iOS ends this extension over its memory limit. The glass swipe trails are the exception. The system's own glass for the bar's chips and the panels' buttons and tiles (`systemGlassGroup`, one container each) is behind a switch that is off until its memory is measured (`KeyboardGlass.usesSystemGlass`, `debug.systemGlass` in Debug builds).
- **No black look:** built, seen in a mockup and dropped by the owner on 2026-12-29. Don't propose it again unless asked.
- Every cache of a look or trail goes in `KeyboardLookCaches` (all of it goes at a memory warning, only the glass when the keyboard hides); nothing is made for a look or trail that isn't chosen.
- The app itself stays hand-drawn in every look.
- **Swipe Trail** (`SwipeTrailStyle`, `AereKeyboard/SwipeTrail.swift`): Ink (default), Glass Drop (default under Liquid Glass), Glass Ribbon, Line, Fine or None. It draws the last 48 points only; the pen's wobble hangs on a point's place in the swipe, so it never shimmers.
  - **The glass trails are the system's clear glass** (`GlassSwipeTrail.swift`, iOS 26 and later): 8 or 18 pooled `UIGlassEffect` capsules in one container. `GlassTrailPath` works out where they lie from the clock alone. The owner turned down a drawn blue tube on 2026-12-29: no colour in them. Never fade glass with alpha (UIKit forbids it); it thins out. With Reduce Transparency or under 32 MB free they are the Fine line, below iOS 26 a drawn clear trail.
  - **Letters lie on the glass, which would blur them:** a covered key's own label, icon and hints move into a holder above it (`KeycapView.liftContent`) and go back after it. So a visible key can have no labels as subviews.
  - Anything that removes key views calls `putKeysBack()` first, hidden glass must hold no letters (the keys would go blank), and what must show over a swipe needs a `zPosition` above the trail's 50.

**Tier A features (2026-11-26)**, from `docs/research/capabilities/00-master-list.md`:
- **Voice:** live words in the field, voice commands ("delete that", "send"), edit by voice ("change Saturday to Sunday", "make it shorter"), spoken formatting (5:30, lists) and open mic. `AereKeyboard/VoiceDictation.swift`, `SpokenFormatting.swift`. The live words are marked text, which the next edit replaces: every new way to edit the field calls `voiceHandEditBegins` before it reads the text (`DictationTyping.swift`). Commit marked words with `voiceInsertOverMarkedWords`, never `unmarkText` when another edit follows in the same main-loop turn: the app gets the inserts first and loses the words, and its context doesn't show it. Write-up: `docs/research/voice-commands-and-live-text.md`.
- **Bar and keys tools:**
  - The ••• menu, now on every iPhone (`BarTools.swift`).
  - **Fix**, a chip after a sentence that looks wrong, rewritten by the on-device Foundation Model with Undo (`WritingTools.swift`). The cheap check `ProofreadPrecheck` catches grammar slips like "i has went" itself, because iOS 27's grammar checker returned nothing on the simulator or the device. Debug builds log `[Fix] offered/not offered` with the reason.
  - Writing Tools, Scan Text (`PhotoTextScan.swift`) and Clipboard v2 (`ClipboardHistory.swift`).
  - **Save What You Copy** (off by default, `ClipboardCapture.swift`) and the **Save Clipboard to Aere** shortcut (`Aere/SaveClipboardIntent.swift`). The app and the keyboard both write the clips: only through `ClipFiles`, off the main thread. iOS 27.3's `concealed` mark is invisible to keyboards, so never write that Aere skips every secret copy. Rules: `keyboard-tools-tier-a.md`, A7.
  - My Words, learned fixes, Last Dictation and Dictation History (`DictationVocabulary.swift`, `DictationEditLearning.swift`, `Shared/DictationWords.swift`).
  - Delete swipe, the editing panel, one-handed mode, `:emoji` and Incognito (`KeysFeatures.swift`, `KeysPanels.swift`).
  - Write-up: `docs/research/keyboard-tools-tier-a.md`.
- **"Try it" lessons** (`Aere/Lessons.swift`, `LessonViews.swift`): onboarding that has you do each feature for real. The first run shows 8 highlights; What's New offers only the new highlights. Write-up: `docs/research/onboarding-lessons.md`.
- **The Developer menu is Debug-only** (App Store guideline 2.5.19 forbids hidden features). The gate is `AppGroupConfig.developerToolsCompiledIn`, and Release builds delete any old touch trace at launch.
- **Dropped 2026-11-27, never device-tested:** X1, an XPC helper process, and X2, a WebAssembly model in the web view. The code was deleted; the simulator findings are in `docs/research/xpc-helper-experiment.md` and `wasm-model-experiment.md`. The owner also passed on password managers and passkeys. Don't propose any of these again unless asked.

**Hex parity (2026-11-27/28)**, after Hex (anomalyco/hex, MIT; credits in `THIRD_PARTY_NOTICES.md`). Each part has its write-up in `docs/research/`:
- **Typing languages** (`TypingLanguageLayout.swift`, `TypingLanguageEngine.swift`, `typing-languages-and-bilingual.md`): Spanish, French (AZERTY), German (QWERTZ) and Portuguese, each with its own layout, accents, autocorrect and predictions. Set in the app's Languages page (`AppGroupConfig.keyboardLanguages`). English alone is unchanged.
  - **Bilingual typing** (on by default with two languages): one layout types both, and a word either language knows is never changed into the other.
  - **The globe** with two or more languages: tap = the next language, hold = the iOS keyboard list.
- **Telugu in English letters** (`KeyboardLanguage.telugu`, `te-Latn`; `TeluguSpelling.swift`, `docs/research/telugu.md`): typing only, on English's keys.
  - It has no standard spelling: one spelling is never corrected into another, and the bar shows each word once, in the person's own spelling.
  - `TeluguSpelling.soundKey` and `sound_key` in `tools/langdata_te.py` are twins: change both.
  - Its files load on a queue after the keyboard shows and go when it hides. Until they are in, nothing is corrected.
  - Dictation reads `KeyboardLanguageSettings.dictation`, which leaves Telugu out. Use that view in any new dictation code.
- **Multilingual dictation** (`Shared/MultilingualDictation.swift`, `multilingual-dictation.md`): English-only users keep Parakeet v2, because v3 had 2–4x v2's errors on noisy English. Once another language is on, the keyboard moves to v3, keeping v2 until v3 is ready. Two-language dictation is a toggle in Languages.
- **Key Colors and Key Flicks** (`Shared/KeyColors.swift`, `KeyFlicks.swift`, `key-colors-and-flicks.md`):
  - Key Colors, now part of Appearance › Keyboard Look: Paper, Ink, Red, Blue or Green keys with ink edges and a hatched shadow. Off by default; the iPhone look is unchanged byte for byte.
  - Key Flicks (Layout): pull a letter down for the number or symbol drawn above it. Off by default everywhere: Apple has none on any iPhone.
- **Context smarts** (`FieldVocabulary.swift`, `EmojiMeaning.swift`, `context-vocabulary-and-emoji-meaning.md`):
  - Names in the field ("Vercel", "@sam") help the next dictation spell them, read once at its start, never in private fields or Incognito.
  - Emoji by meaning: "celebrate" offers 🎊, from a precomputed table (no NaturalLanguage in the keyboard).
- **Dictation reliability** (`HeldDictationRecovery.swift`, `dictation-reliability.md`):
  - A dictation the keyboard is stopped in (lock, app switch, freeze) is kept on disk and offered back as a hand-drawn Paste chip.
  - **Paste chips are for right away (owner, 2026-11-29):** the held/app dictation chip shows when the keyboard next comes and leaves the bar for good at the first input (or once seen and the keyboard goes), then lives in ••• › Paste Dictation. The clipboard chip goes at the first input (60 s at most; code/link fields still offer it). Last Dictation is on the bar only for a dictation that didn't land; otherwise ••• › Paste Last Dictation.
  - ✕ on a dictation of 10 s or more shows "Discarded 0:42 · Undo" for 6 s.
  - Microphone is Automatic (AirPods, a headset or the car when connected, else the iPhone; the owner kept AirPods) or iPhone Microphone. Voice Isolation is off by default.
- **Dictate outside the keyboard** (`Aere/OutsideDictation*.swift`, `AereWidgets/`, `dictate-outside-the-keyboard.md`): the app records through an App Shortcut ("Dictate with Aere"), a Control Center / Lock Screen control or Home › Dictate Anywhere, with a Live Activity while it runs. The text is copied, and the keyboard offers it as "Dictation from Aere · Paste".
- **Haptics** (`KeyboardFeedbackEngine.swift`, `docs/research/keyboard-haptics.md`): the keyboard plays on its own Core Haptics engine (`CoreHapticsOutput`, one per process, on its own serial queue; the touch path only enqueues). UIKit's generators all share one UIKit engine that stops and restarts its Core Haptics engine between keys and silently lost haptics under fast typing (pairing generators, 5efb014, couldn't help). Ours starts on appear, stays running, and restarts itself on any iOS stop, reset, throwing play or hung start. UIKit's generators remain the fallback (simulator, or Core Haptics failing to start 3 times; retried on the next appear). The strength is one value, 0 to 100% (`Shared/HapticStrength.swift`); the old Light, Medium and Strong are marks on its slider and play exactly as before. Debug: `keyboard.debug.haptics` probe and a "Haptics" log line at each hide.
- **Apple 1:1 geometry** (`KeyboardLayoutMetrics`, `apple-keyboard-geometry.md`):
  - The unfolded Duo's full-size keyboard matches Apple's in portrait and landscape.
  - Regular iPhones in landscape get Apple's one-piece layout, `phoneLandscape`. Split stays Duo-only and user-chosen; the unfolded keyboard opens full in both orientations. A test about split asks for it (`useSplitKeyboard`, live `useSplitLayout`).
  - Tests run over every layout: `KeyboardTestLayout.all` (`KeyboardLayoutMatrix.swift`), shared by the touch, typing and speed tests. `TouchStormTests` taps while the keyboard folds, turns and moves; `DuoTypingSessionTests` (UI, live) types on the unfolded Duo and on Apple's keyboard with the same fingers. Add a new layout to the matrix, not to one test.
  - **Split typing** (`docs/research/split-typing.md`): landscape split keeps Apple's sizes. Portrait split, which Apple doesn't have, is as tall as the full portrait keyboard. The split has its own touch rules (`splitSpaceBesideKey`, `emojiMayBeSpace`, `splitChannelReach`, `shiftEdgeBand`, `splitTapSpreadY`), must type equally well with either thumb on space, and is judged by `SplitTypingBenchmark` with several thumbs and with deliberate taps on emoji, shift and delete. The bottom row is the user's: judge a typing change on `BottomRowCase.all` too (`testBottomRows`), not only the built-in row.
  - The closed Duo in landscape (528pt view) gets Apple's one-piece closed-landscape keyboard, `foldClosedLandscape`, pixel-matched (owner's choice 2026-11-28); emoji sits where Apple has its mic.
- **One height** (`KeyboardPresentationTracker.swift`): the keyboard keeps its height across re-shows, app switches, rotations, globe switches and folds. It reads the host's platter strip state from the first frame of each appearance (`KeyboardHeightConsistencyTests`).
- **Lessons:** release 3 in `LessonCatalog.hexParity`, offered by What's New to anyone who saw release 2.

**Hand-drawn keyboard controls** (`AereKeyboard/InkPanelControls.swift`, `docs/research/hand-drawn-keyboard-controls.md`): everything unique to Aere in the keyboard is drawn in the app's scribble style. Suggestion words stay plain.
- That covers the ••• menu and its panels, the editing panel, the one-handed rail, the bar's chips, a thin quiet mic and ••• as ink dots.
- Selected items get a red outline and red scribble; the owner kept this look.
- About 40 icons are hand-drawn (`InkIcon`). A new icon name needs a drawing, or `testEveryAereControlIconIsHandDrawn` fails.
- Fix has its own mark, the **loop** (`Shared/AereFixMark.swift`), never ✨, shared by the app and the keyboard. In the app, `IconTile(systemName: AereFixMark.symbolName)` draws it.
- Paths are cached per size and nothing animates.
- **Every box has its own drawing** (`InkBoxVariant`, `InkPen.boxStrokes` in `InkPrimitives.swift`, shared with the app's `ScribbleRoughRect`; from Aere Browser): the seed decides where the pen starts, its direction, corners, bows and overlap. Seed a box from its text or id, never with a number it shares with its neighbours, and from an id where the text changes. `anchored` for a box that grows. The pen stays within 0.8 pt of the rect outside (0.4 on keys), or the views around it clip the line.
- Draw button labels as template `Image`s, not SwiftUI `Shape`s. A Shape-only label makes XCUITest report the element in the extension's own coordinates.

**Frame-clock stalls on the device.** Display links in the extension can stop delivering frames on a real iPhone, which never happens in the simulator. Anything animated must step from wall-clock time and fall back to a main-run-loop `Timer`:
- `ScribbleDictationView` does this for the dictation ink. `WebViewDictationEngine` also runs a capture watchdog that reopens a muted or ended mic track and inserts what it heard if capture stops.
- `EmojiMomentumScroller` (`EmojiKeyboardView.swift`) runs the emoji grid's flick glide itself, because UIKit's deceleration stalls and leaves the grid deaf to taps.
- The glow-style `DictationStreakView` still uses a plain display link.

**Performance:**
- Budgets and the last review: `docs/performance.md`.
- The standing goal is to come within 10% of Apple's keyboard on autocorrect, predictions and speed.
- The offline judge is `scripts/perf-judge.sh <udid> <dd> [--locked] [--neural]`. It scores dev400 and locked300 and runs a memory probe. Its rules are in `docs/benchmarks/eval-protocol.md`.
- **Score predictions with the keyboard's own timing:** run the judge with `TEST_RUNNER_NEURAL_ASYNC=1`. Its inline `--neural` mode computes the model pass synchronously, so it scores a bar the keyboard may never draw.
- **Compare prediction numbers only side by side on one simulator.** They drift as learned words and the personal model build up across runs.
- **The live benchmark** against Apple and Hex is on branch `worktree-agent-a819831f797619b21` (not merged), reports `docs/benchmarks/2026-11-24-simulator.md` and `2026-11-25-simulator.md`.
  - **On 2026-11-25**, before the after-space fix: typing error rate Aere 6.6% vs Apple 6.4% (not significant), false corrections 1.66 vs 2.58, keystroke savings 56.4% vs 60.8%, next-word top-3 35.7% vs 45.4% (estimated ~40.5% with the fix, unconfirmed), tap-to-text +7%.
  - **Hex 9.0.0:** 12.8% errors, 15.5% top-3.
  - **Before the next live run:** fix the harness's text reading, which drops two-letter words from the bar.

## Commands

- **Prepare a test simulator** (mutes clicks, signed build, adds Aere with Full Access and makes it the active keyboard):
  ```bash
  scripts/prepare-sim.sh <udid> <derivedDataPath>
  ```
  On the iPhone Duo, set the posture with `TEST_RUNNER_DUO_POSTURE=closed|open` and `-only-testing:AereKeyboardUITests/KeyboardEndToEndTests/testZZDuoPostureHelper`. Check UI changes on a regular iPhone and on the Duo, closed and unfolded.
- **Unit tests** (about 5 min). Use a simulator with the Aere keyboard enabled:
  ```bash
  xcodebuild test -project Aere.xcodeproj -scheme Aere -destination 'id=<sim udid>' -only-testing:AereKeyboardTests -derivedDataPath <dir>
  ```
- **Enable the keyboard on a simulator** (the live UI tests need this):
  ```bash
  xcrun simctl spawn <udid> defaults write -g AppleKeyboards -array com.sanskarthapa.aere.keyboard "en_US@hw=Automatic;sw=QWERTY"
  ```
  `scripts/prepare-sim.sh <udid> <dir>` does this, mutes clicks, turns on Full Access and makes Aere the active keyboard.
- **UI tests on the iPhone Duo.** The live keyboard tests read key positions from the keyboard itself (`LiveKeyboard` in `AereKeyboardUITests/DuoUnfoldedKeyboardTests.swift`), so the same tests run on every iPhone and in both Duo postures. Pick the posture with `TEST_RUNNER_DUO_POSTURE` (each test's setUp moves the hinge):
  ```bash
  TEST_RUNNER_DUO_POSTURE=open xcodebuild test-without-building -project Aere.xcodeproj -scheme Aere -destination 'id=<duo udid>' -only-testing:AereKeyboardUITests -derivedDataPath <dir>
  ```
  The unfolded inner display is the main target. `TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder>` also saves the keyboard screenshots there. (`TEST_RUNNER_AERE_SCREENSHOT_DIR` is a different switch: it runs the Parakeet walkthrough, which downloads the 464 MB model.)
- **The whole gate:** `scripts/verify.sh <duo udid> <iphone udid>`. It runs the unit tests once, then the UI suite on the Duo unfolded (full keys; the key tests again on split ones), the Duo closed and the regular iPhone, then the device build.
- **Build for the user's iPhone:**
  ```bash
  xcodebuild -project Aere.xcodeproj -scheme Aere -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath <dir> -allowProvisioningUpdates build
  ```
  Then install and launch:
  ```bash
  xcrun devicectl device install app --device <device-udid> <dir>/Build/Products/Debug-iphoneos/Aere.app
  xcrun devicectl device process launch --device <device-udid> com.sanskarthapa.aere
  ```
  "Not reachable" or "Locked" means the phone needs unlocking or reconnecting.
- **TestFlight upload.** Use the release Xcode; beta Xcode builds can't go to external testers:
  ```bash
  DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer scripts/testflight.sh
  ```
  After processing (~10 min), add the build to the **Public** group in App Store Connect. That step needs a "What to Test" note shown to testers. Get the user's OK on its wording.
  Claude can do this step in the built-in browser once the user has signed in there. On the build's page:
  1. Fill in What to Test, then Save.
  2. Click Groups "+", choose Public, then Next.
  3. Click Submit for Review.
- **The `.ipa` people install themselves** (`docs/sideloading.md`; the workflow `.github/workflows/ipa.yml` runs the same script):
  ```bash
  scripts/ipa.sh                     # archive, sign ad hoc, zip, check; build/ipa/<build>/, uploads nothing
  scripts/ipa.sh --check <file.ipa>  # fails on certificates, profiles, keys, paths and e-mail addresses
  ```
  A new entitlement, bundle or e-mail address in the app fails the check until it's added to the script. A draft GitHub release comes only from running the workflow by hand on main with `draft_release` ticked; the user publishes it.

## Gotchas

- **Unit tests write words into the simulator-wide keyboard dictionary.** Don't write tests that depend on whether a word is learned.
- **A `.oneTimeCode` field may be a chat's message box** (apps use the label to hide AutoFill). `FieldTraits.isMessageBoxLabelledAsCode` tells them apart; a test that wants a real code field gives it `.numberPad` too.
- **iOS doesn't tell the keyboard about every field change in web pages** (`docs/research/smart-features-and-autofill.md`, `FieldSettingsCheck`). `FieldTraits()` stands for an app's own field; a web page's has `keyboardAppearance: .default`. A field that stays blank may be for a password: autocorrect works there, but nothing is kept. Anything new that learns or stores asks `keepsNothing`, not `isPrivacyMode`.
- **A field's `keyboardAppearance` can be wrong** after the person has left the app and come back with the keyboard up. From iOS 27.3 the window above ours is right, so the keys follow it (`applyKeyboardAppearance`); older versions weren't looked at and still go by the field. Keeping an answer from before can't work: each return makes a new controller, and one keyboard process serves several apps.
- **Known fault, open** (1.0.1 has it too, simulator only so far): in a private Safari tab's address field, Home and back brings the keyboard without its keys. Safari loads the keyboard twice there, drops ours the second time and never asks for it again. ✕ in Safari, then a tap on the field brings it back.
- **`CODE_SIGNING_ALLOWED=NO` drops the App Group entitlement.** The app and the keyboard then share nothing, so tests that need both need a signed simulator build.
- **The App Group's name isn't fixed:** a sideloading tool renames it. Always use `AppGroupConfig.suiteName`, never the string.
- **Apple's speech models don't run in the simulator** ("Model not available"). Use the Debug-only hooks instead: the `diagnostics.*` App Group keys (`injectAudioClip`, `parakeetAllowCPU`, `simulatedNetwork`, …) and `debug.syntheticCaption`.
- **`DictationStreakTests.testRenderLargeStreakBesideReference` can hang** after a simulator GPU error (`IOSurfaceClientSetSurfaceNotify failed`). Skip it with `-skip-testing:` and rerun it alone on a fresh simulator.
- **`adjustTextPosition(byCharacterOffset:)` counts UTF-16 units, not `Character`s** (measured: −8 over 8 emoji moved back 4). The vertical trackpad converts. The horizontal two-thumb selection still counts characters, so a selection across emoji can be off.
- **App Store Connect rejects Siri-facing App Intent text that names Apple products** (error 90626: an `IntentDescription` "cannot contain iphone"). Say "your phone" in intent titles and descriptions.
- **iPhone only since 2026-11-30** (`TARGETED_DEVICE_FAMILY = 1` in every target), so no iPad screenshots or iPad review. App Store screenshots and their re-render command are in `marketing/app-store-screenshots/` (PLAN.md); iPhone Duo has its own screenshot slot.
- **Privacy policy:** `website/privacy.html` mirrors the live page in `sskarz/aere-site`. Update both, the in-app About › Privacy page and both `PrivacyInfo.xcprivacy` files when data handling changes. The App Store privacy label must match them.
- **Use your own simulator.** Several agents and sessions use simulators on this Mac, so create or clone one rather than grabbing a booted one.

## How the user works

- Commit or push only when asked. Merging finished agent branches into main and pushing has been routine once the user approves.
- **Performance fixes** come only as PRs the user reviews. Use the `perf-reviewer` agent (`.claude/agents/`) after big merges.
- **Dev builds go on the user's phone; TestFlight is for other testers.** Upload only after the user has tested and said so.
