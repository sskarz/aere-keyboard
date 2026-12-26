# Apple's keyboard geometry: unfolded iPhone Duo (full size) and iPhones in landscape

Measured 2026-11-27 on the iOS 27.3 simulators, Apple's English keyboard and Aere's in the same field (the app's
Try It field), light mode. The owner's rule: Aere's key grid matches Apple's 1:1 in size and layout (keyboard
height, key sizes, gaps, margins, row positions, bottom-row arrangement). Aere's own bar (••• · suggestions · mic)
and its hand-drawn controls are not part of this.

Earlier measurements (closed Duo, split unfolded Duo, portrait iPhones): `docs/native-keyboard-measurements.md`.

## How it was measured

- `AppleKeyboardGeometryProbe` (`AereKeyboardUITests/KeyboardGeometryUITests.swift`, opt-in with
  `TEST_RUNNER_AERE_GEOMETRY_PROBE=1`) switches the field to Apple's keyboard with Aere's globe (or the system's
  Next keyboard), saves every key's accessibility frame as JSON plus a 3x screenshot, switches back, and does the
  same for Aere. `TEST_RUNNER_AERE_GEOMETRY_ORIENTATION=landscape|portrait` turns the display first,
  `TEST_RUNNER_AERE_GEOMETRY_LAYOUT=full|split` picks Aere's unfolded layout, `TEST_RUNNER_AERE_KEYBOARD_SHOTS`
  names the output folder.
- Apple's accessibility frames are touch areas (face plus part of the gaps, edge keys reach the keyboard edges), so
  the faces come from the pixels: white key faces (all channels >= 250) found with `tools/measure-keys.swift`
  (`measure <png> 3 <yStartPx> 250`). At 3x a value is good to 1/3pt; alternating 55.0 / 55.33 widths are pixel
  snapping of a 55.2pt key.
- The visible keyboard top is the platter's top edge, scanned up a column clear of the suggestions.
- Apple's split on the unfolded Duo: on a fresh iOS 27.3 simulator with no keyboard setting touched (2026-12-23) the
  keyboard is full in both orientations; with the split on, landscape splits and portrait stays full. (These notes
  said before that landscape splits by default. Not checked on a real iPhone Duo.) The full-size landscape keyboard
  measured here came from turning the split off in `com.apple.keyboard.preferences` (`KeyboardShouldSplitInDefaultContext = NO`,
  `UIKeyboardPersistentSplitProgress = 0`); `KeyboardAllowPaddle` alone doesn't merge it. Portrait is always full.
- iPhone 17 and iPhone 17 Pro have the same 402 x 874 screen in the iOS 27.3 simulator, and their keyboards
  measured identical. The iPhone 17 Pro Max (440 x 956) was measured too, as a different size.

## Apple's numbers (screen points)

### iPhone Duo unfolded, full size (Split Keyboard off)

| | Portrait (669 x 951) | Landscape (951 x 669) |
|---|---|---|
| Keyboard view (third-party) | x 7, 655 wide, bottom 881 | x 75, 801 wide, bottom 653 |
| Platter top | 600.33 | 404.33 |
| Platter top -> row 1 | 52.67 | 50.67 |
| Q left edge (side margin) | 18.0 | 84.67 |
| P right edge | 651.0 | 865.67 |
| Letter key | 55.2 x 45.67 (55.0 / 55.33 px) | 69.1 x 38.67 (69.0 / 69.33 px) |
| Key pitch / gap | 64.2 / 9.0 | 79.1 / 10.0 |
| Row tops | 653.0, 712.67, 772.67, 832.33 | 455.0, 506.67, 558.67, 610.33 |
| Row pitch / vertical gap | 59.78 / 14.11 | 51.78 / 13.11 |
| Last row bottom | 878.0 (3 above the view bottom) | 649.0 (4 above) |
| A (home row) | 50.0 (half a pitch in) | 124.33 |
| Shift / delete | 74.33, flush to the margins | 92.67 |
| Z | 114.33 (under S) | 203.33 (under S) |
| Bottom row, no emoji keyboard | 123 81 \| globe 51 \| space 333 \| mic 51 \| return 81 | 123 101 \| globe 63.67 \| space 411.67 \| mic 63.67 \| return 101 |
| Bottom row, emoji keyboard on | 123 51 \| globe 51 \| emoji 51 \| space 303 \| mic 51 \| return 81 | 123 64 \| globe 64 \| emoji 63.67 \| space 374.67 \| mic 63.67 \| return 101 |
| Glyphs | "l" 18.67 tall, "x" 11.67 x 13.67, "123" 27 x 13.33 | "l" 19.0, "x" 12 x 14, "123" 25.33 x 12.33 |

With the emoji keyboard added, Apple's 123 shrinks to the globe's width; return keeps its width.

### iPhone Duo unfolded, landscape, split (2026-12-23)

Bottom row with the emoji keyboard on, touch areas from the accessibility frames (screen points; a face is about 5 in
from each side): 123 83–134.7 | globe 134.7–186.7 | emoji 186.7–238.3 | space 238.3–365 || space 586–744.7 |
mic 744.7–796.3 | return 796.3–874. So 123 is as wide as the globe when the emoji key is there, the left space ends
near t (its area ends at 368) and the right one starts near y (589), not under the inner g. Aere has no mic key: its
right space reaches return. Neither the split nor the full keyboard shows flick hints on the letters.

Where keys meet, from taps 3-5pt apart (split and full, landscape and portrait) and the frames against the faces: a
key's area starts 1pt above its face and 1.65pt left of it, so nearly all of a gap belongs to the key above and to the
key on the left (g ends at 557.7 where v's face starts at 558.7; d ends at 282.7, f's face starts at 284.3).

A pressed letter unfolded: a separate tile 12pt wider than the key on each side, about 70pt tall (68 in portrait),
corners about 12, 3pt above the key, which keeps its letter and turns rgb(230,230,230) (dark: 107), hardly darker than the
keyboard; the tile is white (dark: 80). Pressed space, shift and return are rgb(197,197,200) (dark: 131). Pulling a letter down types no symbol: up to
30pt it is the letter; 45pt down, k typed m, the key then under the finger. Swipe typing works on the full keyboard in
both orientations; on the split one, words that cross the halves (hello, people, keyboard) typed nothing.

### Regular iPhones in landscape

| | iPhone 17 / 17 Pro (874 x 402) | iPhone 17 Pro Max (956 x 440) |
|---|---|---|
| Keyboard view (third-party and Apple's keys) | x 75, 724 wide, bottom 382 | x 117, 722 wide, bottom 420 |
| Platter top | 177.33 | 215.33 |
| Platter top -> row 1 | 50.67 | 50.67 |
| Q left edge / P right edge | 79.0 / 795.0 (4 from the view edges) | 121.0 / 835.0 (4) |
| Letter key | 66.2 x 32 (66.0 / 66.33 px) | 66.0 x 32 |
| Key pitch / gap | 72.2 / 6.0 | 72.0 / 6.0 |
| Row tops | 228, 268, 308, 348 | 266, 306, 346, 386 |
| Row pitch / vertical gap | 40 / 8 | 40 / 8 |
| Last row bottom | 380 (2 above the view bottom) | 418 (2 above) |
| Shift / delete | 88.0 | 87.67 |
| Bottom row (on the top row's columns) | 123 [q] \| emoji [w] \| space [e…i] \| return [o…p] | same |
| Globe and mic | drawn by the system beside the keyboard (x 8–76 and 797–865), for Apple and for third-party keyboards | same |
| Glyphs | "l" 15.33, "x" 9.67 x 11.33, "123" 23 x 11.33, shift 19 x 16.33 | |

Never split: the iPhone's landscape keyboard is one keyboard with a single space bar.

### iPhone Duo closed, landscape (2026-11-28)

Measured with `AppleKeyboardGeometryProbe` (closed posture, landscape) on the iOS 27.3 Duo simulator. Aere used the
unfolded split layout here before; it now draws Apple's one-piece keyboard (`foldClosedLandscape`, any keyboard
500–600pt wide) and matches it to the pixel: platter top, row tops and key edges are the same.

| | Apple (678 x 466 screen) |
|---|---|
| Keyboard view | x 75, 528 wide, bottom 450 |
| Platter top / platter top -> row 1 | 236.67 / 49.33 (Aere: the host draws ~11.33 of it above the view) |
| Q left edge / P right edge | 80 / 598 (5 from the view edges) |
| Letter key / pitch / gap | 45.5 x 33.33 / 52.5 / 7 |
| Row tops / pitch | 286, 328.33, 370.67, 412.67 / 42.22 |
| Last row bottom | 446 (4 above the view bottom) |
| Shift / delete | 61.33 |
| Bottom row (home-row columns) | 123 [margin…a] 71.67 \| globe [s] \| space [d…j] \| mic [k] \| return [l…margin] 71.67 |

Aere has no mic key (dictation is in the bar): its emoji key takes the mic's place, or the space bar does. Visible
height 213.33pt through rotations, app switches and dismiss + re-show (`KeyboardHeightConsistencyTests`).

### iPhone 17 portrait (for the unchanged check)

Q 6.67, keys 33.5 x 43, pitch 39.5, row tops 598 / 652 / 706 / 760, bottom row 123 | space 105.33–296.67 |
return 302.67–395.67. Aere's rows sit 5pt higher (the extension ends at 799, above the chin; see
`docs/native-keyboard-measurements.md`), so only x, widths, heights and the row pitch are compared there.

## Aere before and after (same field, same simulator)

| Case | Measure | Apple | Aere before (34f3c75) | Aere after |
|---|---|---|---|---|
| Duo unfolded portrait, full | Q left edge | 18.0 | 54.67 | 18.0 |
| | Key | 55.2 x 45.67 | 46.67 x 38.67 | 55.0–55.33 x 45.67 |
| | Pitch / row pitch | 64.2 / 59.78 | 57 / 51.78 | 64.2 / 59.78 |
| | Row 1 top | 653.0 | 683.0 | 653.0 |
| | Platter top | 600.33 | 627.33 (5pt too high, see below) | 600.33 |
| | Bottom row | 123 · 🌐 · (😊) · space · mic · return | 123 · 🌐 · 😊 one top-row key each, space, ".", return | Apple's widths; "." in the mic's place |
| Duo unfolded landscape, full | Q left edge | 84.67 | 195.33 | 84.67 |
| | Key / pitch | 69.1 x 38.67 / 79.1 | 46.67 x 38.67 / 57 | 69.0 x 38.67 / 79.1 |
| | Rows / platter top | 455 … 610.33 / 404.33 | same | same |
| iPhone 17 landscape | Layout | one keyboard | the Duo's split (G and V twice, two space halves) | one keyboard |
| | Q left edge / key | 79.0 / 66.2 x 32 | 84.67 / 45.33 x 38.67 | 79.0 / 66.0 x 32 |
| | Row pitch / row 1 top | 40 / 228 | 51.78 / 184 | 40 / 228 |
| | Platter top (keyboard height) | 177.33 | 140.33 (37pt taller) | 177.33 |
| iPhone 17 Pro Max landscape | Q / key / row 1 | 121 / 66 x 32 / 266 | split, 38.67 tall keys | 121 / 66 x 32 / 266 |
| Duo unfolded, split | everything | (Apple's split, `native-keyboard-measurements.md`) | unchanged | unchanged (portrait: bar 5pt lower, see below) |

Screenshots (cropped to the keyboard, 2x): `docs/research/apple-keyboard-geometry/` —
`<case>-1-apple.png`, `<case>-2-aere-before.png`, `<case>-3-aere-after.png` for `duo-unfolded-portrait-full`,
`duo-unfolded-landscape-full`, `duo-unfolded-landscape-split` (no change), `iphone17-landscape`,
`iphone17pro-landscape`, `iphone17promax-landscape` and `iphone17-portrait` (no change). Apple's Duo
screenshots were taken without the emoji keyboard (123 | globe | space | mic | return); Aere's show globe and
emoji, so their 123 is Apple's emoji-keyboard width.
`duo-unfolded-landscape-full-4-pressed-aere-left-apple-right.png` shows a held m (light and dark) and space, and
`duo-unfolded-landscape-split-4-aere-typing.png` the split keyboard with its suggestions.

## What Aere does now (`KeyboardLayoutMetrics`, `NativeKeyboardGridView`)

- `wideMerged` (unfolded, Split Keyboard off) is Apple's full-size keyboard, per orientation of the inner display
  (told apart by the view's width, `WideKeyboardOrientation.classify`): margins 11 / 10 in the view, gaps 9 / 10,
  pitch from the width, keys 45.67 / 38.67 tall, row gaps 14.11 / 13.11, shift 74.33 / 92.67, bottom-row 123 and
  return 81 / 101, globe, emoji and "." 51 / 63.83 (123 takes the narrow width when the emoji key is there).
- `phoneLandscape` (new) is a regular iPhone in landscape: margin 4, gap 6, 32pt keys, 8pt row gap, shift = 1.219
  pitches, bar so that the platter top lands on Apple's, last row 2pt above the view bottom, bottom row on the top
  row's columns. It is chosen when the keyboard is at least 500pt wide on a screen whose short side is under 446pt
  (every iPhone; the Duo's displays are 466 and 669) and whose own size class is vertically compact. The screen's
  size class, not the keyboard window's: the keyboard's window is only as tall as the keyboard. The Duo never gets
  it, so its split stays a Duo-only, user-chosen layout (Layout › When Unfolded and the ••• menu).
- Fonts follow Apple's glyphs: full portrait 26.3 / 23.7pt (lower / upper case), full landscape 27 / 24.3, phone
  landscape 20.9 / 18.8 with 15.25pt labels and 18pt symbols.
- Split, the closed Duo and portrait iPhones are unchanged. (Since 2026-12-24 the portrait split, which Apple doesn't have,
  uses the full portrait keyboard's rows: `split-typing.md`.)
- The unfolded portrait host frame: the host first lays a third-party keyboard out at 655 x 239 in portrait
  (801 x 207 in landscape). Only 207 was known, so every portrait presentation read as a re-presentation and the
  bar grew 5pt for a platter strip the host did draw: Aere's portrait keyboard (split too) sat 5pt above Apple's.
  `hostDefaultHeight` now knows both.

## Notes

- Aere's unfolded keys carry flick hints (W3), so their glyphs sit lower than Apple's; the face geometry is Apple's.
- In the unit tests, Duo widths are laid out on a portrait iPhone simulator; the screen's portrait size class keeps
  them on the Duo's layouts (`NativeKeyboardGridView.phoneLandscapeOverride` forces either in tests).
- Simulator quirks seen while measuring: terminating and relaunching the app on the unfolded Duo in landscape
  sometimes kills the keyboard extension inside ExtensionFoundation (`_willPerformHostCallback`, base commit too);
  on the iPhone 17 Pro simulator the keyboard's accessibility tree can lag a relaunch in landscape.
- Check on a real phone: the landscape keyboard height and row positions (the simulator's view frames were used),
  and that the extension really gets a vertically compact screen size class in landscape.
