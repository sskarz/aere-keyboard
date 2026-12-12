# Build brief: Tier A features + experiments (team of 2026-11-26)

You are one of seven build agents, coordinated by the main session ("main"). Today is 2026-11-26. Read this whole brief, then your own task.

## Read first
- The repo's CLAUDE.md and GEMINI.md (in your worktree root). CLAUDE.md is current where they disagree. GEMINI.md's BackgroundBridgeManager/DarwinNotifier are deleted.
- `<repo>/docs/research/capabilities/00-master-list.md`: the plan. Your items are named by their IDs (A1, A2 …).
- The research reports in that same folder that your task names (01–07). They have API details, evidence and pitfalls. 05 §4 has the "Pixel polish" details the owner wants.
- The existing code you touch, and its tests.

## Where you work
- You are in **your own git worktree on your own branch**. Commit there as often as you like (small, clear commit messages, no attribution lines). **Never** push, merge, rebase onto main, switch the main checkout, or touch `<repo>` except to read the files named above and to write demos (below).
- **Simulators:** create your own (`xcrun simctl create "<slug>-17Pro" com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-3`, and an iPhone Duo `com.apple.CoreSimulator.SimDeviceType.iPhone-Duo` when you test UI). Prepare each with `scripts/prepare-sim.sh <udid> <dd>` (mutes keyboard clicks, signed build, Full Access, Aere active). Never use a simulator you didn't create. Several agents share this Mac.
- **Derived data and scratch:** `/tmp/aere-build/<your-slug>/` only.
- **Xcode project:** there is no project generator; new source files must be added to `Aere.xcodeproj/project.pbxproj` by hand (PBXFileReference, PBXBuildFile, group, Sources phase for the right target(s)). **Use only your own object-ID prefix** (given in your task) for new IDs so merges don't collide, and grep that the IDs are unused. Prefer fewer, larger new files over many small ones.

## File ownership (to keep merges clean)
| Agent | Owns (may change freely) |
|---|---|
| voice | `WebViewDictationEngine.swift`, `DictationCleaner.swift`, `DictationTextFormatter.swift`, `SpokenSymbols.swift`, `FillerWordCleaner.swift`, the dictation insert/caption path in `KeyboardViewModel`/`KeyboardViewController`, new voice files |
| words | new files for vocabulary, edit learning, history; app pages for them; `SpeechRecognitionBackends.swift` only where contextual strings are built |
| bar | `SmartChips.swift`, `FieldContext.swift`, `KeyboardBarFeatures.swift`, suggestion-bar views, the ••• menu entries, new clipboard / proofread / photo-scan files |
| keys | `NativeKeyboardGridView.swift`, `KeyboardLayoutData.swift`, `BottomRowSolver.swift`, `EmojiStore.swift`/`EmojiData.swift` (shortcodes), new editing-panel / one-handed files |
| onboarding | `Aere/OnboardingView.swift`, new `Aere/` tutorial files, the Try It field |
| xpc-helper, wasm-model | new files and new targets only; touch shared files only for a Debug-only hook |

**Shared hot spots** (`KeyboardViewModel.swift`, `KeyboardViewController.swift`, `KeyboardView.swift`, `Shared/AppGroupConfig.swift`, `Aere/KeyboardSettings.swift`, `Aere/SettingsPages.swift`, `Aere/HomeView.swift`, `project.pbxproj`): keep edits small and grouped (e.g. one `// MARK: - <your slug>` section or extension, new `AppGroupConfig` keys together), never reformat or reorder existing code. Hook into the dictation pipeline through the existing `DictationPostProcessor` chain (`DictationCleaner.swift`) or a single clearly marked call site, not by rewriting the engine (the voice agent owns it).

## How to build features here
- Follow the existing patterns: settings in `AppGroupConfig` + `KeyboardSettings` with a row in the app's settings pages; each new feature gets an on/off setting (default on unless the task says otherwise).
- **Privacy:** respect `FieldContext`'s sensitive-field mode (password, code, card fields: no learning, no history, no LLM, no clipboard capture). If a feature stores new user data, update the Privacy page text (`PrivacyView` in `Aere/AboutView.swift`) in the same commit.
- **App Store rules** (07 §3.1): no hidden features or secret gestures that aren't shown in the UI or the tutorial; public APIs only; the keyboard opens only Aere and Settings; nothing sent off the device (no cloud in this round).
- **Performance** (`docs/performance.md`): no LLM per keystroke (Foundation Models only on a tap, a pause, or the end of a dictation); keep the keyboard's memory low; animated things step from wall-clock time with a main-run-loop `Timer` fallback (CLAUDE.md "frame-clock stalls").
- **Simulator limits:** Apple speech models don't run there. Use the Debug hooks: `debug.syntheticCaption`, `debug.syntheticDictationStyle`, `diagnostics.injectAudioClip`, `diagnostics.parakeetAllowCPU` (grep `AppGroupConfig.swift` and the tests for how they're used). Foundation Models may run in the simulator if the Mac supports it; check, and fall back gracefully if not.
- Check UI on a regular iPhone **and** the iPhone Duo, closed and unfolded (`TEST_RUNNER_DUO_POSTURE`, CLAUDE.md).

## Testing (required before you report done)
1. Unit tests for your logic in `AereKeyboardTests` (new test file(s) of your own). While iterating, run only your classes (`-only-testing:AereKeyboardTests/<YourTests>`).
2. A UI test in `AereKeyboardUITests` for the main user-visible flow where it's feasible (the live keyboard tests read key positions from the keyboard itself; see `LiveKeyboard` in `DuoUnfoldedKeyboardTests.swift`).
3. At the end: the full gate on your own two simulators: `DERIVED_DATA=/tmp/aere-build/<slug>/verify scripts/verify.sh <duo udid> <iphone udid>`. All green, or explain each failure (and whether it also fails on the base commit).
4. Don't write tests that depend on whether a word is learned (the keyboard dictionary is simulator-wide).

## Demos and progress
- Save screenshots and short screen recordings (`xcrun simctl io <udid> recordVideo --codec h264 <file>.mp4`, ≤30 s, show the feature working) to `<repo>/build/demos/<your-slug>/` (gitignored). Name them clearly (`a2-voice-delete.mp4`).
- **Send main a short progress message** (SendMessage to "main") at each milestone: what works, demo file paths, what's next. Keep them to a few lines. Also message main right away if you are blocked on a decision only the owner can make, or need the physical iPhone; then keep working on whatever isn't blocked.

## Clean up when done
Delete your simulators (`xcrun simctl delete <udid>`), your `/tmp/aere-build/<slug>/` folder (keep only the demos in build/demos), and any stray processes. Leave your commits on your branch.

## Final report (your last message)
- Branch name and commit list.
- Each item: done / partial / not done, and how it behaves.
- Tests: what you ran and the results (paste the verify.sh summary).
- Demo paths.
- Files touched (especially shared hot spots and pbxproj).
- What needs the physical iPhone to confirm.
- **Onboarding notes:** for each feature, how a user triggers it, the exact phrase or gesture, and how an app-side text field can tell it worked (for the tutorial).
- Open questions for the owner.

Write documentation and UI text plainly: short sentences, everyday words.
