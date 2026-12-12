# Keyboard Dictation app redesign plan

Goal: turn the container app from a developer test bench into a friendly, Apple-Settings-style app that works on
normal iPhones and on iPhone Duo folded (466pt) and unfolded (951pt). Developer tools stay, but hidden.

Base: the Direct/Bridge dictation modes are removed, `AppGroupConfig.showEmojiKey` exists (default on), and the
dictation mic lives in the suggestion bar.

## 0. Facts from the code that shape the design

- `ContentView.swift` is one big `Form`: every setting is an `@State` copied from `AppGroupConfig`, written back
  in `.onChange`, reloaded in `.onAppear`; a 2s timer refreshes logs / trace count / learned-word count.
- The keyboard re-reads every setting in `viewWillAppear`, so changes apply the next time the keyboard appears.
- `autocorrectEnabled` only controls auto-correction, not predictions — today's label "Predictive Text &
  Autocorrect" is wrong.
- `showTopRowDigitHints` is ignored while the number row is on.
- `showGlobeKey` only matters when `needsInputModeSwitchKey` is true (Face ID iPhones show a globe in the chin).
- `showSystemDictationKey` maps to `hasDictationKey = !value`; off (default) hides Apple's mic below the keyboard.
- The touch trace logs `insertText` (tag `I`), so it can contain typed text. Footers must say so.
- Speech uses `SFSpeechRecognizer` without `requiresOnDeviceRecognition` (Apple may process audio on its servers);
  Whisper sends audio to the user's endpoint. Copy must not promise "never leaves your device".
- Deployment target iOS 18.0: Liquid Glass APIs (iOS 26+) need `if #available`.
- `project.pbxproj` uses hand-numbered IDs; every new Swift file needs a file ref, build file, group entry and
  Sources-phase entry. `AereKeyboardTests` compiles `Shared/` directly, so pure logic in `Shared/` is testable.
- `Info.plist` still declares `UIBackgroundModes: audio`, which only the removed Bridge needed — remove it.
- The keyboard is named "DictationKeyboard" in Settings; the app is "Keyboard Dictation" (UI tests depend on it).
- Without Full Access a keyboard can't use the shared container, so settings and the heartbeat below won't reach
  it. Verify on device; it drives the setup copy.

## 1. Screens and navigation

```
App launch
 ├─ first run, or setup incomplete and not dismissed → Onboarding (full-screen cover)
 └─ Root
     ├─ compact width (466pt folded, every iPhone): NavigationStack
     └─ wide (951pt unfolded): NavigationSplitView, sidebar = Home, detail = selected page

Home  (large title "Keyboard Dictation")
 ├─ Status card            setup state + one action
 ├─ Try It                 liveTestField, "Clear Text", live "keyboard active" hint
 ├─ Keyboard
 │    ├─ Typing            (textformat, blue)
 │    ├─ Layout            (keyboard, gray)
 │    ├─ Dictation         (mic.fill, red)
 │    └─ Sounds & Haptics  (speaker.wave.2.fill, pink)
 ├─ Help
 │    ├─ Keyboard Tips     (lightbulb.fill, yellow)
 │    └─ Setup Guide       (checklist, green) → reopens onboarding
 ├─ About                  (info.circle.fill, gray)
 └─ Developer              (hammer.fill, indigo) — only when unlocked
```

**Onboarding** (`fullScreenCover`, paged; every step has "Not Now"; progress in `UserDefaults.standard`
`app.onboardingCompleted`):
1. **Welcome** — hero symbol, "Welcome to Keyboard Dictation", three "What's New"-style rows: Feels like the iPhone
   keyboard (tuned for iPhone Duo); Dictate without switching apps (mic in the suggestion bar); Swipe, emoji and
   smarter autocorrect. Continue.
2. **Add the keyboard** — live checklist: Open Settings → Keyboards → turn on DictationKeyboard → Allow Full Access.
   "Open Settings" uses `UIApplication.openSettingsURLString` (the app's own Settings page has a Keyboards row).
   Footer: "Or go to General › Keyboard › Keyboards › Add New Keyboard."
3. **Why Full Access** — privacy explainer (`hand.raised.fill`): needed for dictation and for settings to reach the
   keyboard; nothing you type is stored except words you add and the optional diagnostic trace.
4. **Allow dictation** — Microphone and Speech Recognition rows with "Allow"; after a denial the button becomes
   "Open Settings" (the current code wrongly keeps offering "Request…").
5. **Try it** — the Try It field, auto-focused: "Tap 🌐 and choose DictationKeyboard." Turns into "You're all set"
   + Done when the keyboard appears in this app.

**Setup detection** (public APIs only; pure logic in `Shared/KeyboardSetupStatus.swift`):
- Keyboard `viewWillAppear` writes `keyboard.lastAppearedAt` / `keyboard.lastAppearedFullAccess` (lands only with
  Full Access) and posts a Darwin notification `…keyboard.appeared.full` or `…keyboard.appeared.limited`.
- The app listens in the foreground, re-reads the heartbeat on `scenePhase == .active`.
- States: `notDetected`, `addedNoFullAccess`, `ready`, plus `permissionsMissing`.
- Verify on device that `notify_post` works from the extension without Full Access.
- Detecting "added but never opened" needs a private API — skip unless not shipping to the App Store.

**Status card**

| State | Symbol | Title | Subtitle | Button |
|---|---|---|---|---|
| notDetected | `keyboard.badge.ellipsis`, orange | Finish Setting Up | Add DictationKeyboard in Settings to start typing. | Set Up |
| addedNoFullAccess | `lock.fill`, orange | Allow Full Access | Dictation and your settings need Full Access. | Open Settings |
| permissionsMissing | `mic.slash.fill`, orange | Allow Dictation | Microphone and Speech Recognition are off. | Allow |
| ready | `checkmark.seal.fill`, green | Ready to Use | Last used today at 3:41 PM | — |

**Try It**: footer "Type here to try the keyboard. Switch keyboards with 🌐."; an inline "DictationKeyboard is
active" badge when the keyboard reports in. Keep default text traits (live UI tests rely on them).

**Developer section**: hidden by default; shown by long-pressing the Version row in About (toggles
`diagnostics.developerMenuUnlocked`), the `--developer` launch argument, or DEBUG builds. Last row on Home, with a
"Hide Developer Menu" button inside. While touch recording is on, Home shows an orange "Touch recording is on" row.

## 2. Every existing setting and tool

| Today | Action | New location | New label | Footer |
|---|---|---|---|---|
| Live Test Field (`liveTestField`) | Keep, restyle | Home › Try It; onboarding step 5 | Placeholder "Type something…" | Type here to try the keyboard. Switch keyboards with 🌐. |
| Clear Text | Keep exact label | Try It (when not empty) | Clear Text | — |
| Setup footer "Enable Settings → …" | Replace | Onboarding step 2 + status card | — | — |
| Number Row (1–0) | Keep, rename | Layout › Keys | Number Row | Adds a row of numbers above the letters. Also in the ••• menu when unfolded. |
| Top-Row Digit Hints | Keep, rename; disabled while Number Row is on | Layout › Keys | Numbers on Top Row | Shows small 1–0 on Q–P. Touch and hold a key to type its number. |
| Emoji Key | Keep | Layout › Keys | Emoji Key | Shows 😀 next to the space bar to open the emoji keyboard. |
| Globe Key on Keyboard | Keep, rename | Layout › Keys | Globe Key | Shown only when iPhone doesn't already show 🌐 below the keyboard. |
| Split Keyboard When Unfolded | Keep, rename | Layout › When Unfolded | Split Keyboard | When iPhone Duo is unfolded, splits the keys for thumb typing. Also in the ••• menu. |
| iOS System Mic Button | Keep, rename | Dictation | Apple Dictation Key | Also shows Apple's microphone below the keyboard. Leave off to avoid two mic buttons. |
| (suggestion-bar mic) | Info row (or toggle, see Q2) | Dictation, top | "Tap 🎤 in the suggestion bar to dictate" | Tap ✓ to insert, ✕ to cancel. |
| Permissions (Mic / Speech) | Keep, fix denied state | Dictation › Permissions + onboarding step 4 | Microphone / Speech Recognition | Dictation needs both. If you denied one, turn it on in Settings. |
| Optional Whisper API | Move (see Q4) | Dictation › Cloud Transcription | API Key / Endpoint / Model | When an API key is set, recordings go to this service instead of Apple Speech. |
| Haptic Feedback (with preview) | Keep | Sounds & Haptics | Haptics (Off / Light / Medium / Strong) | Plays a light tap as you type. |
| Key Click Sound | Keep, rename | Sounds & Haptics | Sound | Plays a click as you type. |
| Predictive Text & Autocorrect | Keep key, fix label | Typing | Auto-Correction | Fixes misspelled words as you type, including earlier words in the sentence. |
| Auto-Capitalization | Keep | Typing | Auto-Capitalization | Capitalizes the first word of each sentence. |
| "." Shortcut (Double-Space) | Keep, rename | Typing | "." Shortcut | Double-tapping the space bar inserts a period followed by a space. |
| Key Pop-Up Previews | Keep, rename | Typing | Character Preview | Shows a larger letter above your finger as you type. |
| Reset Learned Dictionary | Keep, always visible | Typing › bottom | Reset Keyboard Dictionary ("N words"; disabled at 0) | Removes words the keyboard learned from you. Confirmation dialog. |
| Keyboard tips footer | Move, expand | Home › Keyboard Tips | Move the cursor · Accents and numbers · Slide to type · Quick numbers · Emoji search · Split and number row (•••) | — |
| Record Touch Trace | Keep, move | Developer › Touch Telemetry | Record Touch Trace | Records every keyboard touch and inserted text for debugging. Turn off when done. |
| Relax System Touch Gates | Keep, move | Developer › Touch Telemetry | Relax System Touch Gates | A/B switch for system recognizer delays above the keyboard. On by default. |
| Trace lines / Copy Trace / Clear Trace | Keep exact labels | Developer › Touch Telemetry | Trace Lines · Copy Trace · Share Trace (new) · Clear Trace | K = keyboard, H = this app; merged on one clock. |
| Shared Diagnostic Log + Clear | Keep, move | Developer › Diagnostic Log | Copy Log / Clear Log | Last 50 events from the app and the keyboard. |
| About credits | Expand | About › Acknowledgements | One row per source (Unicode, emojibase MIT, AOSP Apache-2.0, SCOWL, Tatoeba, Taskmaster, SODA) | Each row shows the full licence from `THIRD_PARTY_NOTICES.md`. |
| (new) Developer extras | Add | Developer | Keyboard heartbeat · Reset Onboarding · Hide Developer Menu | Helps debug setup detection. |

About: app icon hero, name, "A keyboard built for iPhone Duo"; rows Version (long-press unlocks Developer),
Privacy, Acknowledgements.

## 3. Visual design

- `Form`/`List` `.insetGrouped` everywhere (gets the iOS 26/27 Settings look); sentence-case headers;
  plain-language footers; large title on Home, inline on subpages.
- `SettingsIcon`: white SF Symbol on a coloured continuous rounded rect, `@ScaledMetric` 29pt, in a `Label`.
- Hero layouts (onboarding, About): scrolling centred symbol (56pt scaled, hierarchical, one `.bounce` unless
  Reduce Motion), `.largeTitle.bold()` title, secondary body; primary CTA pinned with `.safeAreaInset(edge:
  .bottom)`, `.glassProminent` on iOS 26+ else `.borderedProminent`; "Not Now" `.borderless`.
- Liquid Glass only on floating controls (onboarding CTA, "keyboard active" badge), via helpers in
  `DesignSystem.swift` with `#available` fallbacks. Never on list rows.
- Semantic colours; set `AccentColor` light/dark; status colour always paired with a symbol.
- Dynamic Type: no fixed fonts; status card uses `ViewThatFits`; test xSmall, Large, AX5.
- Accessibility: combined status card element with an action; checklist values "Done"/"Not done"; stable
  identifiers on every control; respect Haptics Off, Reduce Motion, Reduce Transparency.
- iPhone Duo: `NavigationSplitView` (collapses to a stack when compact; if 951pt reports compact, switch on width
  ≥ 700pt). Unfolded: Home in the sidebar (status + Try It), detail defaults to Typing, so you can change a setting
  on the right and type on the left. Onboarding capped at 560pt wide. Selection kept in `@SceneStorage`.

## 4. Implementation steps (each builds and passes `scripts/verify.sh`)

0. Clean-up: remove `UIBackgroundModes: audio`; replace `testDictationModeSwitchAndSharedLog` (taps the removed
   "Direct"/"WebView Mic" buttons).
1. **Settings model + launch options (no visible change):** `KeyboardSettings.swift` (`@Observable`, writes
   through to `AppGroupConfig`, `reload()` on foreground); `LaunchOptions.swift` (`--focus-test-field`,
   `--prefill-text`, `--skip-onboarding`, `--show-onboarding`, `--developer`, `--reset-onboarding`; DEBUG only;
   `--focus-test-field` implies `--skip-onboarding`). Unit tests for write-through.
2. **Design system:** `DesignSystem.swift` — `SettingsIcon`, `SettingsRow`, `primaryCTAStyle()`,
   `floatingGlass()`, `PermissionStatusBadge`, `HeroHeader`.
3. **Split ContentView into Home + pages:** `ContentView` (root, nav title "Keyboard Dictation"), `HomeView`,
   `TryItSection` (sole owner of `liveTestField`), `TypingSettingsView`, `LayoutSettingsView`,
   `DictationSettingsView` (+ `CloudTranscriptionView`), `FeedbackSettingsView`, `KeyboardTipsView`. Identifiers:
   `toggle.autocorrect`, `toggle.autoCapitalization`, `toggle.periodShortcut`, `toggle.characterPreview`,
   `button.resetDictionary`, `toggle.numberRow`, `toggle.topRowDigitHints`, `toggle.emojiKey`, `toggle.globeKey`,
   `toggle.splitKeyboard`, `toggle.systemDictationKey`, `picker.haptics`, `toggle.keyClickSound`, `nav.*`. Update
   `testKeyboardSettingsPersistAcrossRelaunch` to open `nav.layout` first.
4. **Developer + About:** `DeveloperView` (exact "Copy Trace"/"Clear Trace", `DiagnosticLogView` with Copy/Clear
   Log, heartbeat, Reset Onboarding, Hide Developer Menu; refresh via `.task` loop only while visible),
   `AboutView`, `AcknowledgementsView` (bundle `THIRD_PARTY_NOTICES.md`), `PrivacyView`;
   `AppGroupConfig.developerMenuUnlocked`. New UI tests for hidden-by-default, log/trace controls, acknowledgements.
5. **Setup detection:** `Shared/KeyboardSetupStatus.swift` reducer (+ unit tests), a minimal Darwin
   post/observe helper, `KeyboardStatusMonitor.swift`, heartbeat + Darwin event in the keyboard's
   `viewWillAppear`. Manual device check of all states.
6. **Onboarding:** `OnboardingView.swift`, `OnboardingSteps.swift`; identifiers `onboarding.*`; new
   `testOnboardingShowsOnFirstRunAndCanBeDismissed`; all other UI tests launch with `--skip-onboarding`.
7. **Polish + wide layout:** split-view tuning, `@SceneStorage`, margins, AccentColor, ShareLink for the trace,
   optional `settingsChanged` Darwin event so the keyboard refreshes without reopening; review Duo posture
   screenshots.
8. Later: Whisper key into the Keychain; a "Slide to Type" toggle.

## 5. Open questions

1. App Store, or personal/TestFlight only? (Private API for "keyboard added" detection only if not App Store.)
2. Should there be a "Dictation" toggle that hides the suggestion-bar mic (default on)?
3. Use `requiresOnDeviceRecognition` so we can say "dictation stays on your iPhone" (fewer languages, maybe lower
   accuracy), or say "transcribed by Apple's speech recognition"?
4. Whisper cloud transcription: keep as a user page under Dictation, move to Developer, or drop?
5. Keep the names "Keyboard Dictation" (app) and "DictationKeyboard" (in Settings › Keyboards)?

## 6. Owner decisions (2026-11-21) — implemented

1. App Store: yes. Public APIs only; setup detection = keyboard heartbeat (shared container, Full Access only)
   + Darwin notifications `…keyboard.appeared.full` / `.limited` (`Shared/KeyboardSetupStatus.swift`).
2. No dictation on/off toggle. The Dictation page explains "Tap 🎤 in the suggestion bar…".
3. Dictation stays on device: `requiresOnDeviceRecognition = true`; without an on-device model the keyboard
   shows "On-device dictation isn't available for this language" and does not start.
4. Cloud transcription dropped (`WhisperAPIClient` and its settings removed; stale keys are deleted on launch).
5. Name: "Keyfold" / "Keyfold Keyboard", defined once in `Shared/AppBrand.swift` plus the two
   `CFBundleDisplayName`s.
6. Look: **Scribble** (hand-drawn ink on dot-grid paper, `Aere/Scribble/`) is the app's only
   look. The earlier switchable styles (Dither, Classic, Glass) and the App Style picker were removed; the
   Settings-look and Liquid Glass notes in §§ 1–5 are historical. Screens are built from the components in
   `Aere/StyledComponents.swift`. Settings › Appearance picks the keyboard's Dictation Effect.
