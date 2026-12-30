# Keyboard parity TODO

Parked on 2026-11-20 while the owner is travelling. Branch `feat/native-ios-keyboard` at `204dfc1` is the base.

## 1. Emoji grid: match Apple's layout so single emoji are easy to tap — DONE (2026-11-21)
Now: panel 46pt taller than the letters keyboard, 4 rows of 54pt cells, ~36pt glyphs, no section labels.

Measured from the owner's closed iPhone Duo screenshots (3x, 466pt wide):

| | Apple | Ours (204dfc1) |
|---|---|---|
| Visible rows | 4 | 4 |
| Column / row pitch | ~54pt / ~54pt | ~44pt / ~39pt |
| Emoji glyph size | ~37pt | ~28pt |
| Section header row ("FREQUENTLY USED") | none shown | 22pt header above the grid |
| Keyboard height in emoji mode | ~46pt taller than the letters keyboard | same height as the letters keyboard |
| Search field | ~40pt tall | ~34pt tall |

To do: grow the emoji panel to Apple's height, drop the header row, use ~54pt cells with ~37pt glyphs,
and re-measure with `tools/measure-keys.swift` against a native screenshot. Update the emoji E2E test's tap
coordinates (`AereKeyboardUITests/KeyboardEndToEndTests.swift`) afterwards.

## 2. Look and feel: still not 1:1 with Apple's keyboard
The owner reports the overall look and feel is still off. Do a side-by-side pass (light + dark, folded +
unfolded) on key glyph weight/size, key colours, callouts, suggestion-bar typography and the emoji panel,
using native screenshots taken on the same simulator.

## 3. Suggestion bar 5–7pt shorter than Apple's after fold/unfold — FIXED (2026-11-21)
Cause: only the FIRST presentation in an extension process gets the host's full 12pt platter strip. Any
later one (globe switch, dismiss + re-show, fold / unfold) gets a shorter strip: closed 5pt (re-presented
at our cached height) or 7.67pt (after a fold), unfolded 7.67pt. `KeyboardViewController` now classifies
each appearance from its first real frame (`KeyboardLayoutMetrics.HostPresentation`) and the bar grows by
the missing amount. Verified on the simulator: platter top 374 closed / 404.33 unfolded and hairlines at
Apple's position on every path. Still to confirm on the physical iPhone Duo.

2026-11-25 correction (split view, web forms, `DuoSplitViewTests`, duo-inner-tests' platter checks): the host's
strip depends on how it lays the platter out, not on "first presentation or not". Measured on the iOS 27.3 simulator:
- Full 12pt strip when it starts from its default frame (801x207 / 452x224) or our nominal height: first presentation,
  app launch in a reused process, dismiss + re-show, the other app in split view (both apps share one extension
  process), with or without a fold earlier in the process. Compensating there made the keyboard 4.5-7pt too tall.
- Short strip (5pt closed, 7.67pt unfolded) when the view arrives at another height (Apple's keyboard, the other
  display's), at our compensated height (a host already drawing the short strip keeps doing so), during a fold while
  shown, and when our globe key comes back to the same document (`classifyPresentation`).
- Not covered: a WKWebView form's next-field move re-lays the platter out with the short strip and the extension gets
  no callback (bar 5pt short until the next presentation).
The owner's ~36pt "forehead" (Gmail | Safari, web form) is larger than anything above and was not reproduced in the
simulator: Safari's web fields can't be focused by XCUITest (even full screen); the in-app `--web-form-test` page in
split view, fresh, re-shown, after a fold and after copying in the other pane, shows Apple's platter top. Next step:
the lifecycle trace from the device (Console, subsystem com.sanskarthapa.aere.keyboard, category lifecycle).

Original notes:
- Fresh launch: platter top matches Apple's exactly (374pt folded, 405pt unfolded) and the bar dividers
  sit at Apple's position.
- After the keyboard goes through a fold or unfold, the system-drawn strip above our extension view shrinks
  from 12pt to ~5–7pt, so the bar looks short. Our own view and content do not move.
- Instrumented logs show that on fold, iOS first resizes our view to the new width with the OLD posture's
  height (e.g. 452x236), and we correct it ~130ms later (452x260). The host probably sizes its platter
  from that first frame.
- Tried, did not help: nudging the height constraint after the transition; updating the height in
  `viewWillTransition(to:with:)` (it is called, but `size` already carries the old height).
- 2026-11-21 findings:
  - Apple's own keyboard does NOT shrink after a fold, so this is third-party-only behaviour of the host.
  - It also happens with no fold at all: switching from Apple's keyboard to ours with the globe key brings
    ours up with the short strip. A fresh launch straight into our keyboard is always correct.
  - Changing our height afterwards (opening/closing emoji) does not restore the strip.
  - Making our view 12pt taller does not help: on a fresh launch the host still adds its full 12pt above.
  - No effect: `UIInputView.allowsSelfSizing`, re-assigning `inputView`, re-asserting the height constraint,
    applying the new height in `viewWillTransition`. The first frame is always the host's default (224pt).
- Open: confirm on the physical iPhone Duo whether the strip also shrinks there and by how much; if it is
  stable on device, compensate by growing our bar by the measured amount after a transition.

## Open follow-ups from Tier A and the hand-drawn controls (2026-11-27, main `ccc3e7c`)
- **Not on the iPhone yet.** Install a Debug build of main and run `docs/research/phone-session-2026-11-26.md`:
  - Part A: every Tier A feature in real apps.
  - Part B: Parakeet memory under iOS 27, Fix latency with the real model, whether iOS's grammar checker ever answers.
  - Check the hand-drawn controls on the iPhone and the Duo.
- **Keyboard crash in the text proxy** (two crash reports from an iPhone on iOS 27.4 beta; earlier once in a split-view UI test): iOS
  replaces the proxy's state on another thread. `FieldProxy` keeps away from it meanwhile. Watch the crash logs of the next beta for
  `_UITextDocumentInterface`.
- **Flaky UI tests** (each failed once on 2026-11-27, passed on rerun):
  - `BarToolsUITests.testLiveFreshCopyChipPastesJustThePhoneNumber`: no clipboard chips appeared, so the keyboard didn't see the copy.
  - `KeyboardEndToEndTests.testBottomRowEditorDragToReorder`: Duo unfolded.
  - `KeyboardHeightConsistencyTests.testHeightIsTheSameAfterFoldingAndUnfolding` (measured 2026-12-24, the same on main at
    65f00be and with the unfolded typing changes; the key grid never changes):
    - 2pt lower: iOS draws the strip above the keyboard 4pt tall instead of 6. Aere's view (801x242) and bar (39) are
      the same either way. Without closing the keyboard in between, the first unfold after an app launch gave 6 and every
      later one 4 (main 18 of 18, branch 23 of 23); the test closes and re-shows it, which mostly gives 6 again. The
      extension can't see the strip.
    - 5pt taller, first reading only: an app launched after an earlier fold gets iOS's full 11pt strip, but Aere still
      grows its bar for the short one (39 instead of 34). Main 1 of 5 runs that start unfolded, branch 2 of 5. This one is
      Aere's (`KeyboardPresentationTracker`): not fixed.
  - On the iPhone 17 Pro (2026-12-24; main at 65f00be behaves the same where it says so):
    - `KeyboardHeightConsistencyTests.testHeightIsTheSameAfterTheGlobeAndBack` fails every time, on main too: the strip iOS
      draws above the keyboard is 17pt taller after the globe and back (visible height 252 → 269). Aere's bar and keys stay
      in place.
    - `LessonPracticeTests.testDictationLessonsEndToEnd`: failed once, then passed 2 of 2 here and on main. The test read the
      field 0.1s before the lesson's own check passed, so it still saw the text before the cleanup.
    - `AereMatchesAppleKeyboardTests.testKeysMatchApplesKeyboard`: failed once, then passed 2 of 2 here and on main. The
      keyboard was gone between two reads after the turn to landscape (likely the test's timing; not proven).
  - On the unfolded iPhone Duo (2026-12-26):
    - `OutsideDictationUITests`, all 4, fail every time, on main (92d7603) too, and pass on the iPhone: `app.swipeUp()` in the
      test's `reveal()` scrolls the right column of the two-column page, and the button is further down the left one.
    - `DuoUnfoldedKeyboardTests.testGlobeSwitchAndBack`: failed once on an overloaded Mac, then passed 3 of 3. Apple's
      keyboard was still fading out over Aere's when the test looked.
- **Web and mail address fields** (since before split typing's own rules, seen 2026-12-26 on the unfolded Duo): a low tap on a
  letter just above the space bar can still type a space. The seam between letters and space doesn't ask `fieldTakesWords`.
- **UI tests' `RecordedTouch.tap(_:every:)`** plays taps about 67 ms apart on the unfolded Duo whatever `every` says. Swipes (`play`)
  keep their times.
- **Apple PCC tier** (C1): needs a managed entitlement for the app and keyboard App IDs, which the owner must apply for.
- **Earlier owner questions still open:**
  - AI rewrite defaults (the older docs say AI rewrite was declined).
  - Clipboard and history defaults.
  - How voice commands should behave.
- **Not merged:** branch `fix/emoji-search-focus` (one commit, 2026-11-26: end emoji search when the host's text changes without the keyboard).

## Open follow-ups from the 2026-11-25 release (sskarz/aere#3, TestFlight 20261125.1629)
- **Two-thumb selection across emoji.**
  - The horizontal selection path counts `Character`s, but `adjustTextPosition` counts UTF-16 units, so a sideways selection across emoji can select the wrong text.
  - The vertical trackpad already converts; see `docs/research/vertical-trackpad.md`.
- **Stray "." inside words** ("se.d", "mvi.g"): the taps land deeper in the "." key than the 0.10-pitch edge band. The live run had 3, against Apple's 15.
- **Benchmark harness:**
  - Its text reading drops two-letter words ("is", "it") from the bar, which costs every keyboard about 4 points of top-3. Fix it before the next live run.
  - That run should then confirm the estimated ~40.5% next-word top-3 (Apple 45.4%).
  - The harness branch `worktree-agent-a819831f797619b21` is not merged; its 2026-11-25 report commit c47c65a isn't pushed.
- **Next-word quality** is the last gap to Apple. It needs a better model or more permissively licensed conversational text.
- **Judge:** make its prediction rows use live timing (`TEST_RUNNER_NEURAL_ASYNC=1`) by default, and make it hermetic so learned words don't drift the numbers.
- **Trackpad on the device:** check how it feels, and try it in Notes, Messages, Mail and web views and on the unfolded Duo.
