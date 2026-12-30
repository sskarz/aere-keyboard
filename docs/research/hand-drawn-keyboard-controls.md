# Hand-drawn keyboard controls and the Fix mark (2026-11-26/27)

The owner tried the Tier A tools on the iPhone and found that Aere's own controls looked like generic iOS buttons:
"they just look like generic buttons and don't fit the Aere theme at all". The ask was to give everything unique to
the keyboard the scribble style of the app and the dictation bar, keep the mic small and subtle, and leave the
suggestion words alone.

Merged in `a0dd6ca` (`integration/scribble-fixchip`). Before/after screenshots are in `build/demos/scribble/` (not in
git).

## What changed

- **Panels and tiles:** the ••• menu tiles, the clipboard, Writing Tools, Scan Text, Paste Last Dictation, the editing
  panel and the one-handed rail are rough key faces with an ink outline and a hatched checker shadow, like the app's
  cards.
  - Pressed, a face is pushed onto its shadow and washed with ink.
  - On or selected (Incognito, a pinned clip, a ticked Scan Text line, Select in the editing panel), it gets a red
    outline and red scribble shading. The owner reviewed this on 2026-11-27 and kept it.
- **Bar:** the mic is a thin hand-drawn outline with no ring, slightly faded, quieter than the words beside it. ••• is
  three ink dots, with a hand-drawn capsule behind them while a panel is open. The bar's chips (AutoFill, undo
  cleanup, Paste Dictation, clipboard parts) are rough capsules with ink labels; the red accent on revert chips is
  gone.
- **Icons:** `InkIcon` draws about 40 icons by hand in place of the SF Symbols. Writing Tools is a pen writing a line;
  Emojify keeps a sparkle (it's about emoji). Suggestion words are unchanged.
- **The Fix mark** (`Shared/AereFixMark.swift`): Fix no longer uses ✨. The owner rejected the sparkle ("I want
  something custom"), then a caret with an angled arrow, and picked the **loop**, a proofreader's loop-de-loop.
  - The mark is shared by the app and the keyboard: the bar's Fix chip, the "Fix it" lesson's header icon and demo
    chip, the Privacy row, the What's New tile and the Smart Suggestions page icon.
  - `AereFixMark.chosen` picks the design (`loop`, `nib`, `neatened`); swapping is one line.
  - In the app, `IconTile(systemName: AereFixMark.symbolName)` draws it (`ScribbleIconTile.glyph`). It isn't an SF
    Symbol, so it can't be passed to `Image(systemName:)` anywhere else.
- **Lessons:** the "Fix it" lesson's demo now shows the loop chip, in ink.

## Code

| File | What |
|---|---|
| `AereKeyboard/InkPanelControls.swift` | `InkPathCache`, `InkCheckerPaint`, `InkFaceStyle` (`.card`, `.selected`, `.prominent`, `.quiet`, `.chip`), `InkButtonStyle`, `InkChipFace`, `InkIcon`, the UIKit `InkFaceLayers` |
| `AereKeyboard/InkBarControls.swift` | The pen shared with the dictation bar (`InkPen.roughRect`, `InkBarColors`), now through the path cache |
| `AereKeyboard/BarTools.swift` (from about line 610) | The panels' views |
| `AereKeyboard/KeysPanels.swift` | The editing panel's keys and the one-handed rail (UIKit) |
| `AereKeyboard/KeyboardView.swift` | Mic, •••, chips, the Fix mark in the bar |
| `Shared/AereFixMark.swift` | The Fix mark |
| `Aere/Scribble/ScribbleComponents.swift`, `Aere/LessonViews.swift`, `Aere/Lessons.swift`, `Aere/AboutView.swift`, `Aere/ContentView.swift` | The mark in the app |

Colours: ink is the keys' label colour and faces are the key face colour, so everything reads on the grey platter in
light and dark. Increase Contrast turns the checker shadow solid.

## Cost

Nothing animates, so nothing depends on the extension's frame clock, which stalls on a real iPhone (see CLAUDE.md).
- **No two boxes alike** (2026-12-29): every outline used to start at its top-left corner and end in the same outward tail,
  so a page of boxes looked stamped. Now the seed gives each its own start, direction, corner radii, bows, overlap and, on a
  third of the bigger ones, a second pass (`InkBoxVariant`, from Aere Browser). The app and the keyboard share the code.
- Every rough outline is built once per size and seed (`InkPathCache`, bounded). SwiftUI asks a `Shape` for its
  path on every render, and the editing panel re-lays out often.
- The checker shadow is one tiled 2×2 image.
- Icons are rendered once per name and size into template images.

## Gotchas

- **A SwiftUI `Shape`-only button label breaks XCUITest positions.** The element then reports its frame in the
  extension's own coordinates. Drawing the mic and ••• as Shapes broke `MyWordsUITests` and `DuoSplitViewTests`.
  Render them as template `Image`s (`InkIcon.micImage`, `InkIcon.dotsImage`), which keep the element as it was.
- **New icon names need a drawing.** `InkPanelControlsTests.testEveryAereControlIconIsHandDrawn` fails if a menu
  entry, writing tool, editing action or clip part uses a symbol `InkIcon` can't draw. Add a case to `InkIcon.draw`
  and its name to `InkIcon.names`.

## Tests and screenshots

- Unit: `AereKeyboardTests/InkPanelControlsTests.swift` (14 tests: caching, colours, every icon hand-drawn, panel
  keys). `testRenderInkControlsForReview` and `testRenderFixMarkOptions` write review images.
- UI: `AereKeyboardUITests/InkStyleShotsUITests.swift` walks every control on the live keyboard and checks that it
  opens. With `TEST_RUNNER_AERE_KEYBOARD_SHOTS=<folder>` it saves a screenshot of each. For dark shots, set the
  simulator dark first (`xcrun simctl ui <udid> appearance dark`) and set `TEST_RUNNER_INK_APPEARANCE=dark`.
- The full gate passed on the merge: 824 unit tests, UI on the iPhone and the Duo closed and unfolded, device build.
  Three UI tests failed once and passed on a rerun: `BarToolsUITests.testLiveFreshCopyChipPastesJustThePhoneNumber`
  (iPhone, Duo unfolded) and `KeyboardEndToEndTests.testBottomRowEditorDragToReorder` (Duo unfolded).

## Not verified yet

- On the iPhone itself. The build was ready but the phone was unreachable overnight.
- A keyboard crash in `documentContextAfterInput`, from the suggestion refresh at `KeyboardViewController.swift`
  (about line 946), seen once during a split-view test on a merge candidate. That path already has
  `guard let self, self.isShownOrAppearing`. It didn't recur. Watch the device crash logs.
