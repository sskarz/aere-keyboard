# Keyboard looks and swipe trails (2026-12-29)

Asked for by users: a pure black keyboard, Liquid Glass for everything in the keyboard and not only its keys (the ✕, the
style and language pills, ✓ and the chips kept their hand-drawn borders and dot shadows), and a swipe trail that can be
chosen.

## One look, and what follows from it

Appearance › **Keyboard Look** is one setting, `KeyColorTheme`, under the key it always had (`keyboard.keyColors`), so a
colour chosen earlier stays. iPhone is the default and draws what it drew before.

How everything that isn't a key is drawn follows from it (`KeyboardChrome`) and is no setting:

| Look | Keys | Bar, chips, panels, callouts |
|---|---|---|
| iPhone | iPhone's | drawn: Aere's pen |
| Black | flat 1C1C1E on 000000 | clean: smooth shapes, SF Symbols |
| Liquid Glass | drawn glass | glass |
| Paper, Ink, Red, Blue, Green | pen, hatched shadow | drawn |

Two rules go across it:

- The dictation bar is hand-drawn only around the hand-drawn effect: with Bars, Dither or Light it is clean, in every look.
- Until the person picks a dictation effect, Black and Liquid Glass use Light. "Never picked" and "picked Scribble" are
  stored apart, and a picked Scribble stays.

The keyboard sets the look once, as a UIKit trait on its input view (`KeyboardLookTrait`). The trait is bridged to SwiftUI
(`\.keyboardLook`), so UIKit controls and hosted views read the same value. The switch between styles is inside the shared
primitives of `InkBarControls.swift` and `InkPanelControls.swift`; their smooth counterparts are in `SmoothControls.swift`.
Frames are the same in every look, because the bar's taps are matched by position.

## Black

iOS draws the platter around the keyboard and the strip with the globe and the dictation key. An extension can't paint
there. So the black has to end on purpose, and `KeyboardBackdropEdge` holds how: corner radii, an inset, a fade at the bottom.

- `fade`: round top corners, and the last 22 points fade into the platter. The bottom row lies over the fade, so the gaps
  between its keys turn the platter's grey.
- `panel`: a black panel with round corners at the top and the bottom.

`KeyboardBackdropEdge.choice` picks one, for now by the platter: the fade on a dark one, the panel on a light one. The edge
follows when the app behind the keyboard goes light or dark. Up to iOS 18 the platter's top corners are square, so the
black's are too. The numbers are a first guess, to be tuned against screenshots. `debug.backdropEdge` (`fade` or `panel`,
Debug builds) forces either one.

The look is dark in light mode too. The input view's style is overridden, so labels, status colours and panels follow.

## Liquid Glass

A `UIGlassEffect` per key is out: the extension is ended when it uses too much memory, and the platter behind the keys is
already the system's glass. The glass is drawn: a translucent white face, a rim that is bright at the top, a faint darker
lower edge, a soft shadow. That is one small nine-part image per tone and corner radius (`KeyboardGlass`), stretched over
every key. A keyboard at rest shows one to three of them. The cache is limited to 640 KB, counted as width × height × 4.

- Reduce Transparency: solid faces. Increase Contrast: a dark or light outline.
- The system's own `glassEffect` for the bar's controls is written (iOS 26 and later) and off,
  `KeyboardGlass.usesSystemGlassInBar`. It may only go on if it is measured to fit the memory limit. `debug.systemGlass`
  turns it on in Debug builds, to measure.

## Swipe trails

| Trail | |
|---|---|
| Ink | a pen stroke, thin at its tail, uneven like a hand, with the red nib at the finger |
| Glass | a translucent tube with light along its top |
| Line | the trail as it was |
| Fine | a thin line |
| None | nothing, and no layer |

Never picked: Glass under Liquid Glass, otherwise Ink. Appearance shows the choice only while Slide to Type is on.

- Each move draws the last 48 points, as before, in the same layers. The only animation is the fade (none with Reduce Motion).
- The pen's unevenness hangs on a point's place in the swipe, not in the window. By place in the window, the ink would
  crawl under the finger.
- Dark ink on dark coloured keys over a light platter: no one colour shows on both, so the pen gets a hairline in the
  letters' colour there.

## Memory

- Nothing is made for a look or a trail that isn't chosen, and the trail's layers come with the first swipe.
- `KeyboardLookCaches` gives everything back at a memory warning. When the keyboard hides only the glass images go; the
  pen's paths and icons stay, or every appearance would draw them again.
- The glass cache is bounded by bytes. The path caches (`InkPathCache`, `KeyInkPaths`) are bounded by count, 512 and 600
  entries: they hold short vector paths, not images.
- Limit for all of this together: 1 MB more at rest, 4 MB at the peak. Not measured yet.

## Tests

- `KeyboardLookTests`: what follows from a look, contrast, the bar's controls against the ranges the tap layer uses, the glass
  cache, the backdrop, no hand-drawn path or icon in the
  smooth looks, and contact sheets of every look (`TEST_RUNNER_KEYLOOK_DIR`).
- `SwipeTrailTests`: the window, the steady hand, visibility on every look, and the cost of a move against the old trail.
- `KeyColorsAndFlicksTests`, `KeyLookRenderTests`: the keys; `KeyLookUITests`: the live keyboard.
