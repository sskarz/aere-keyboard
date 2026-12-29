# Key colours and key flicks (2026-11-27, workstream W3 of Hex parity)

Two keyboard features, both in Settings › Layout:

- **Key Colors**: the owner asked for "the colored keys keyboard again with the Aere signature style as an option,
  just not the background". A small palette of key colours, drawn with Aere's hand-drawn ink edges and hatched
  shadow. Off by default; the iPhone look is unchanged, byte for byte.
- **Key Flicks**: pull a letter key down to type the number or symbol drawn small above its letter, as on the docked
  iPad keyboard. Ported from Hex. Off by default everywhere (until December 2026 on when unfolded).

Branch `feat/hp-w3-keys`. Review images: `docs/research/key-colors/`.

## Key colours

### What it is

`KeyColorTheme` (`Shared/KeyColors.swift`): `standard` (the iPhone look, default) plus five colours.

| Theme | Light | Dark | Notes |
|---|---|---|---|
| Paper (`card`) | warm paper face FFFDF8, ink letters and edge | warm slate 4A4843, chalk letters and edge | The app's cards. Chosen alternate in the cursor red; return key with an action is an ink face. |
| Ink | ink face 1C1B19, paper letters | near-black 0E0E0D, chalk letters and edge | The app's main button. Return key with an action is the cursor red. |
| Red | the cursor red C22626, white letters | deeper red 9A2020 | Return key with an action is ink (light) / chalk (dark). |
| Blue | fountain-pen blue 23439B | 24407F | |
| Green | moss 2C5C3B | 2A5038 | |

Only the keys are coloured: letters, shift, delete, 123, globe, emoji, return and space, their press, the key
callout, the alternates bubble (chosen alternate), the return key's action state (and the mic key while
dictating), the slide-to-type trail and the trackpad label. The background stays the system's platter: an extension
can't paint the frame around it, which is why the paper themes were removed in `8df7c95`. The suggestion bar, the
emoji panel and Aere's own panels keep their look (they are already hand-drawn).

### The Aere style

- **Edges:** every key face is a rough rounded rect from `InkPen.roughRect` (the dictation bar's and the app's
  pen), filled, with a rough ink outline on top (`KeyInkLayers`, two `CAShapeLayer`s under the labels). The pen is
  lighter than the app's cards (wobble 0.5, a small closing lap) so forty keys don't read as noise. Outlines are at
  90% (light) / 72% (dark): chalk on dark keys read heavier than ink on light.
- **Shadow:** one hatched checker shadow under all the keys (`KeyInkShadowLayer`): the 2×2 checker tile of the
  app's cards, masked by each key's crescent (its face moved 1.5 pt down-right, minus the face). Increase Contrast
  makes it solid.
- **Press:** the whole key (face and labels) shifts onto its shadow and the face takes the pressed colour. Nothing
  animates.
- **Callout:** the iPhone callout shape, redrawn by hand (`KeyInkPaths.roughen`), in the theme's colours.
- Bold Text and Increase Contrast thicken the pen.
- Paths: built once per key size and seed (seeds are per key, stable across launches) and cached; the shadow is
  rebuilt once per layout from the cached paths and rasterized; a callout's rough path is cached per geometry, so
  after a key's first press its callout is a dictionary lookup.

### Contrast (WCAG 2.x, checked by `KeyColorsAndFlicksTests.testEveryThemeMeetsWCAGAAInLightAndDark`)

Every theme, light and dark: letters on keys, hints and flick characters on keys, letters on a pressed key, the
callout's letter, the chosen alternate and the return key's action label are all at least 4.5:1 (AA for text);
each key's face or edge is at least 3:1 against the platter (AA for UI components). Lowest pairs: Red light hint
on face 4.53:1, Paper dark letters on a pressed key 4.95:1, the cursor red under white 5.46:1; letters on faces are
5.8:1 (Red light) to 17.9:1 (Paper light). The colours are opaque hex values, so the ratios
are exact (nothing depends on what's behind them).

### The iPhone look is unchanged

`KeyColorTheme.standard` takes the old code path: no ink layers, no shadow layer, `layer.cornerRadius` and
background colours as before (`testDefaultKeysAreTheIPhoneKeysUnchanged`; switching to a colour and back renders the
same pixels, `testSwitchingBackToTheIPhoneLookRendersIdentically`).

Byte-for-byte check against a build from before the change: `KeyLookRenderTests.testRenderDefaultKeysForComparison`
renders the default keys on all three postures, light and dark, five states each (letters, shifted, numbers, a
pressed key with its callout, the alternates bubble): 30 PNGs. Run on the base commit (`9d79786`, a scratch
worktree) and on the branch, on the same simulator: **30 of 30 identical** (`cmp`). Key flicks were off for this
comparison (they add the flick characters on the unfolded keys, by design). The renders use `layer.render(in:)`:
`drawHierarchy` snapshots the callout's soft shadow differently from run to run, so it can't be compared.

### Settings

*Since 2026-12-29 the colours are part of Appearance › Keyboard Look, see [keyboard-looks.md](keyboard-looks.md).
Below is how it was built.*

Layout › **Key Colors** (`Aere/KeyLookSettingsSection.swift`, hooked into `LayoutSettingsView` with one line, at
the end of the page: higher up, its tall card pushed "When Unfolded" past the reach of `KeyboardEndToEndTests`'
scroll helper): a live preview of the keyboard drawn with the keyboard's own keycaps (`KeycapPreview`, the Bottom Row
editor's), and the palette as six small hand-drawn keys with their names; the chosen one is circled in red. The
Bottom Row editor's preview follows the colours. The keyboard re-reads the setting each time it appears
(`KeysController.refreshOnAppear` → `KeysGridConfiguration.keyColors`).

## Key flicks

### What it is

Apple's docked iPad keyboard draws a small grey character above each letter; pulling the key down types it. A
keyboard extension can't read Apple's switch, so Aere has its own. The rows (as Hex read them off Apple's iPad mini,
iPadOS 27.2):

- QWERTY and QWERTZ: 1–0 over the top row, `@ # $ & * ( ) ' "` over the home row, `% - + = / ; :` over the bottom row.
- AZERTY: 1–0, `@ # & " $ ( ! ) - *`, `% _ + = / ;`.

`AereKeyboard/KeyFlicks.swift` keeps the table per layout (`KeyFlickLayout`, `KeyFlicks.rows`) and looks flicks up
by letter, so the split layout's twice-drawn G and V get theirs, and **a languages workstream adds a layout by
adding its rows there** (and setting `NativeKeyboardGridView.flickLayout`); `KeyboardLayoutData.swift` is untouched.

- Letters page only: Aere's 123 page is the iPhone's, so the iPad's 123-page flicks (€ over @ …) don't map onto it.
- With the number row showing, the top row's digits aren't drawn (they'd repeat it); the symbols stay.
- A flick replaces that key's faint corner hint ("Numbers on Top Row", "Symbols on Letters").
- Drawn like Apple's: the character about a quarter of the key's height, a little below its top, the letter moved
  down a tenth of the key. While pulled, the character slides down to the middle and grows to the letter's size
  while the letter fades (by half way, when lifting would type it); the callout shows the character once lifting
  would type it. Reduce Motion: it swaps at half way. It follows the finger; nothing is animated.
- Colour: iPhone keys black 56% / white 70% (5.0:1 / 5.6:1 on the key, AA; the corner hints were 2.2:1), themed keys
  the theme's hint colour.

### Thresholds and gesture disambiguation (`KeyFlickGesture`)

| Rule | Value | Why |
|---|---|---|
| Engages | down > 4 pt and down > across | Hex's |
| Progress | 0 below 8 pt, 1 at 26 pt | Hex's (Apple's iPad) |
| Types the character | lift at ≥ 17 pt (half way) | Hex's; a shorter pull, or one taken back up, types the letter |
| Long press | stopped only once progress > 0 (8 pt) | a held finger's jitter (4–8 pt) still opens the accents |
| Swipe typing | waits while the path is a straight pull (`|dx| ≤ 0.6·dy`) shorter than 0.85 × row pitch | so a 17–35 pt flick never becomes a swipe; a pull on to the key below ("ok", "ed" swiped straight down) or a path that turns sideways ("edge") is a swipe, judged on the whole path (its points were kept) |
| Swipe typing off | the long pull is still a flick | Hex's behaviour |
| Rollover | a pulled key still held when the next key goes down types its character first | Hex's |
| Accents | unchanged; a key with no accents (q, w, r…) offers its flick on touch and hold, so VoiceOver and slow fingers can reach it | |

The key is the one the touch went down on, as the probabilistic hit test resolved it (Aere's keys never slide to a
neighbour); delete, space (trackpad) and the 123/shift press-and-slide never flick.

Defaults (`KeyFlickPreference`, `Shared/KeyFlickSettings.swift`): off everywhere since December 2026
(Apple's keyboard has no flicks on any iPhone, the unfolded Duo included). Before that they were on when unfolded.
Layout › **Key Flicks** shows "When Unfolded" and "When Closed" on the Duo, one switch on other iPhones.

## Measurements

iPhone Duo simulator (iOS 27.3, Debug, M-series Mac), medians in ms. "Base" is a build of `9d79786` (before this work)
run side by side on the same simulator, two runs each (the Mac was also running a UI suite, so ±15% is noise).
`KeyLookRenderTests` and `PerformanceBenchmarks`.

| Path | Base | Branch, iPhone look | Paper | Red |
|---|---|---|---|---|
| A tap's view work: press + callout + release (`keys.pressVisuals`) | 0.023–0.024 | 0.024–0.025 | 0.027–0.028 | 0.027–0.028 |
| A finger move on a letter key (`grid.touchMoved`, unfolded) | — | 0.0005–0.0012 (flicks off) | 0.0018 with flicks on (p95 0.012) | |
| View model per character (`viewModel.characterTap`) | 0.007 | 0.007 | (unchanged: colours and flicks never reach it) | |
| Grid tap resolution (`grid.tap`, learned / none / space edge) | 0.049 / 0.032 / 0.037 | 0.048–0.053 / 0.032 / 0.037 | | |
| Grid build + layout, 452 pt (`grid.build+layout`) | 3.1–3.5 | 3.0–3.7 | 7.1–7.7 | 7.2–7.3 |
| Page switch, 800 pt (`KeyLookHarness`) | — | 4.9–5.4 | 5.3–5.8 | 5.2 |
| Page switch, 452 pt (`grid.pageSwitch`) | 2.8–3.0 | 2.75–3.1 | | |
| Shift toggle (`grid.shiftToggle`) | 0.28–0.30 (452 pt) | 0.29 (452 pt), 0.38–0.40 (800 pt) | 0.41–0.43 (800 pt) | 0.41 (800 pt) |
| Fold / unfold relayout (`grid.relayout`) | 2.9–3.3 | 3.8–3.9 | | |
| Controller load | 7.2–11.3 | 7.0–7.3 | | |
| CPU render of the whole grid, unfolded dark (`keys.render`) | 9.3–9.4 | 12–14.6 (with the flick characters) | 19–21 | 19–20 |

What that says:

- **Per keystroke:** colours add about 4 µs to a tap's view work (a fill colour swap and a sublayer transform; the
  callout's rough path is cached after a key's first press), flicks about 1 µs per finger move on a letter key. The
  view model, autocorrect and the tap resolution don't change. No new work per keystroke otherwise.
- **Per layout:** a coloured grid's first build is about 4 ms slower (building the rough paths and the shadow);
  every later page switch and fold reuses the cached paths (`testInkPathsAreCachedAndNothingIsRebuiltPerKeystroke`:
  zero path builds across page switches, shift and an appearance change). The fold/unfold relayout is about 0.7 ms
  slower because the unfolded keys now carry their flick labels.
- **Render:** `keys.render` is a CPU `layer.render(in:)` of the whole grid, a proxy only: on a device the render server
  rasterizes the shape layers once and recomposites them; a press re-rasterizes one key's fill. The hatched shadow is
  one rasterized layer. Needs the device check below.
- Nothing animates (no display link, no implicit layer animations: `testPressSinksTheKeyWithoutAnimating`), so the
  extension's frame-clock stalls on the device don't apply.

## Tests

- **Unit** (`AereKeyboardTests/KeyColorsAndFlicksTests.swift`, 26 tests): setting default and round trip, the palette
  (small, Aere's ink and red), WCAG AA for every theme in light and dark, the contrast formula, the iPhone look
  unchanged (no ink layers, native colours) and identical after switching away and back, frames never move in any
  theme or posture, ink layers and one rasterized shadow, a press sinks the key with no animation, ink paths cached
  (zero rebuilds across page switches, shift, appearance; callouts cached), stable seeds; the flick tables (QWERTY,
  QWERTZ, AZERTY), defaults per width, thresholds, the swipe hold-off cone; on the grid with fake touches: a pull types
  the flick, a short pull / a pull taken back types the letter, a tap still types, swipe typing ("the", "edge", "ok")
  still swipes and with swipe typing off the long pull flicks, long-press accents still open and pick, a key without
  accents offers its flick on hold, rollover keeps the flick, trackpad and delete are unaffected, the flick follows
  the resolved (seam) key.
- **Renders and benchmarks** (`AereKeyboardTests/KeyLookRenderTests.swift`): the 30 Default renders for the byte
  comparison, a contact sheet per colour × posture × appearance (`KEYLOOK_DIR`), `testPerfKeyColors`,
  `testPerfFlickMoves`.
- **UI** (`AereKeyboardUITests/KeyLookUITests.swift`): choosing Red in Layout › Key Colors recolours the live keys
  (sampled on screen) and iPhone puts them back; a pull on e types 3 and on a types @ with Key Flicks on, a tap still
  types e, and with the switch off the pull types e. Both pass on the iPhone 17 and the Duo closed and unfolded, light
  and dark (12 of 12 runs, after reruns of first-launch "keys must come up" flakes).
- `DictationBarInkTests.testKeysDrawTheIPhoneLook` now allows the unfolded letters' flick label (4 sublayers).

Full runs (simulators: iPhone 17 iOS 27.2, iPhone Duo iOS 27.3; the Mac was shared with other workstreams):

- `AereKeyboardTests` (Duo, final build): **855 tests, 16 skipped, 0 failures** (`DictationStreakTests.testRenderLarge
  StreakBesideReference` skipped as CLAUDE.md advises).
- `AereKeyboardUITests`, iPhone: 75 tests, 25 skipped, 6 failed in the full run. Rerun: 4 pass (FreshCopyChip,
  SplitToggles (fixed by moving the section), DeleteTapAndHold, DictationLessons); `testLiveEmojiKeyboardInsertSearch
  AndReturnToLetters` fails on the base build too (platter measurement after the emoji panel); `testDictationBarSpans
  TheFullWidth` needs `verify.sh`'s synthetic dictation key (skipped when run alone).
- `AereKeyboardUITests`, Duo unfolded: 75 tests, 17 skipped, 12 failed in the full run (on a build where Key Colors
  still sat high on the page and the UI test's scroll didn't reach it unfolded). Reruns: KeyLook ×2, globe, every-key
  drawing, rotation, gaps, redraw-after-reshow, split toggles pass; `testSplitFollowsTheOrientation`,
  `testRotationOnTheUnfoldedDisplay` (one run), `testGlobeSwitchAndBack` (one run) also fail on the base build on
  this simulator; ScanText and the emoji measurement are the known simulator flakes.
- Duo closed full UI suite: not run (time); KeyLookUITests pass closed, light and dark.

## Screenshots (`docs/research/key-colors/`)

- `palette-{iphone,duo-closed,duo-open}-{light,dark}.png`: the letters page in every colour (iPhone, Paper, Ink, Red,
  Blue, Green, top to bottom), rendered by `KeyLookRenderTests` with flicks on everywhere.
- `interactions-paper-duo-open-{light,dark}.png`: Paper unfolded: a pressed key and callout, the alternates, an action
  return key, the trackpad, a swipe trail, a flick half way and past half way.
- `{iphone,duo-closed,duo-open}-{light,dark}-red.png`: the live keyboard in Red (XCUITest screenshots).
- `{…}-flicks-on.png`: the live keyboard with Key Flicks on (iPhone look).
- `iphone-{light,dark}-settings.png`, `duo-open-light-settings.png`: Layout › Key Colors with its live preview.

Observations: the system glass shows through around the keys as intended (no square of paper); letters stay crisp
on every colour; the hand-drawn edge's closing tick is small at key size; in dark the chalk edge on Ink is the
loudest look (quieted to 72%).

## Device checklist (not done: no device in this session)

- [ ] Each colour on the unfolded Duo, light and dark: keys legible in sunlight, the shadow reads as hatching (not
      grey mush) at 3x, the rough edges don't shimmer while typing fast.
- [ ] Typing speed with Red and Paper: no dropped or late keys compared with the iPhone look (render server cost of
      the shape layers on a real GPU).
- [ ] Callouts on edge keys (q, p, a, l) and the alternates bubble in each colour.
- [ ] The space trackpad label and the swipe trail on Red / Blue / Green.
- [ ] Key flicks on the unfolded Duo: 1–0 and the symbols by pull; a quick pull doesn't become a swipe; swiping
      "ok", "the", "edge" still works; holding e still opens the accents; fast two-thumb typing with a pull in it.
- [ ] Key flicks turned on for the closed Duo: the smaller keys with hints are still readable.
- [ ] VoiceOver: q/w/r… offer their flick on touch and hold.
- [ ] Bold Text / Increase Contrast with a colour on: thicker pen, solid shadow.
