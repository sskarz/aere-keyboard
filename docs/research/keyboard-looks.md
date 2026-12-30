# Keyboard looks and swipe trails (2026-12-29)

Asked for by users: Liquid Glass for everything in the keyboard and not only its keys (the ✕, the
style and language pills, ✓ and the chips kept their hand-drawn borders and dot shadows), and a swipe trail that can be
chosen.

## One look, and what follows from it

Appearance › **Keyboard Look** is one setting, `KeyColorTheme`, under the key it always had (`keyboard.keyColors`), so a
colour chosen earlier stays. iPhone is the default and draws what it drew before.

How everything that isn't a key is drawn follows from it (`KeyboardChrome`) and is no setting:

| Look | Keys | Bar, chips, panels, callouts |
|---|---|---|
| iPhone | iPhone's | drawn: Aere's pen |
| Liquid Glass | drawn glass | glass, except the dictation bar |
| Paper, Ink, Red, Blue, Green | pen, hatched shadow | drawn |

Two rules go across it:

- The dictation bar is hand-drawn around Scribble and clean around Bars, Dither and Light, in every look. It isn't glass
  under Liquid Glass (owner, 2026-12-29): there it is the iPhone look's bar.
- Until the person picks a dictation effect, Liquid Glass uses Light. "Never picked" and "picked Scribble" are stored
  apart, and a picked Scribble stays.

A pure black look was built and dropped before release (owner, 2026-12-29). Don't propose it again unless asked.

The keyboard sets the look once, as a UIKit trait on its input view (`KeyboardLookTrait`). The trait is bridged to SwiftUI
(`\.keyboardLook`), so UIKit controls and hosted views read the same value. The switch between styles is inside the shared
primitives of `InkBarControls.swift` and `InkPanelControls.swift`; their smooth counterparts are in `SmoothControls.swift`.
Frames are the same in every look, because the bar's taps are matched by position.

## Liquid Glass

A `UIGlassEffect` per key is out: the extension is ended when it uses too much memory, and the platter behind the keys is
already the system's glass. The glass is drawn: a translucent white face, a rim that is bright at the top, a faint darker
lower edge, a soft shadow. That is one small nine-part image per tone and corner radius (`KeyboardGlass`), stretched over
every key. A keyboard at rest shows one to three of them. The cache is limited to 640 KB, counted as width × height × 4.

- Reduce Transparency: solid faces. Increase Contrast: a dark or light outline.
- The system's own `glassEffect` for the bar's chips and for the buttons and tiles of the ••• menu and its panels is written
  (iOS 26 and later) and off, `KeyboardGlass.usesSystemGlass`. It stays off: tried on
  the joined build (iOS 27.3 simulator, 2026-12-30), the container draws the glass faces over their own labels, so the menu,
  chips and clipboard can't be read, light or dark. The faces are backgrounds; each label would have to be inside its glass.
  Before it goes on it must also look clearly better than the drawn glass and fit the memory limit.
  `debug.systemGlass` turns it on in Debug builds, to measure. `systemGlassGroup()` puts what is seen together in one
  `GlassEffectContainer`; outside a group a face is always drawn. With Reduce Transparency or less than 32 MB free it is
  drawn too. The keys, the editing panel and the one-handed rail (UIKit) stay drawn, and the dictation bar is no glass.

## Swipe trails

| Trail | |
|---|---|
| Ink | a pen stroke, thin at its tail, uneven like a hand, with the red nib at the finger |
| Glass Drop | clear glass: a 42 pt head at the finger, a tail over the last 0.23 s (112 pt at most) that flows back into it |
| Glass Ribbon | clear glass, 16 pt wide, along the last 0.52 s, thin where it starts |
| Line | the trail as it was |
| Fine | a thin line |
| None | nothing, and no layer |

Apple's clear glass turns white over white keys and hid the letters. Of some twenty variants compared in the simulator, the one that
kept the letters readable and its edge visible, in light and dark, has a little neutral grey in it and a soft shadow round it (not
under it: the glass would show that as dirt). A container spacing of 28 pt melts the drop's steps and joints. The regular
glass hides the letters, and a dark-style glass on light keys is as white as the light one.

Never picked: Glass Drop under Liquid Glass, otherwise Ink. Appearance shows the choice only while Slide to Type is on.

- Each move draws the last 48 points, as before, in the same layers. The only animation is the fade (none with Reduce Motion).
- The pen's unevenness hangs on a point's place in the swipe, not in the window. By place in the window, the ink would
  crawl under the finger.
- The first glass trail, a drawn blue tube, was turned down by the owner (2026-12-29): not Apple's glass. Offered the drop and
  the ribbon, they wanted both to choose from. A stored `glass` is the drop.
- Both are real glass (`GlassSwipeTrail.swift`): capsules with `UIGlassEffect(style: .clear)` in one `UIGlassContainerEffect`, 8
  for the drop and 18 for the ribbon, made once and moved. `GlassTrailPath` works out the capsules from the
  points and the time, so a late frame is still right. The ribbon's joints lie at fixed distances along the swipe, so it
  doesn't crawl. A display link steps them, with a timer behind it, and both stop as soon as nothing changes.
- Glass blurs what is under it, so letters under a trail went pale. As on Apple's glass buttons they now lie on it: while the
  glass is over a key, the key's own label, icon and hint move to a holder above the trail (`KeycapView.liftContent`) and go
  back after it. Nothing is drawn twice, and shift reaches them there. Tried without it: more grey and shadow alone make the
  glass plainer but not the letters. On white keys the grey is 10 % and the shadow 0.42, on dark ones 5 % and 0.32
  (docs/research/images/keyboard-looks/glass-ribbon-shapes.jpg).
- The container melts together what lies within its spacing: 28 pt smooths the drop, but filled the inside of the ribbon's sharp
  bends into an arrowhead. The ribbon has 8 pt, a path with rounded corners and shorter pieces, and thins over 108 pt.
- When the finger lifts the glass thins to nothing in 0.26 s. It can't fade: a `UIVisualEffectView` below full alpha breaks.
  Under 3 pt it is gone: working out the word can hold up a frame, and a hairline would stand through the letters. Hidden
  glass holds no letters, or the keys would be blank for that moment.
- Its views are made about a second after the keyboard shows, and not while a speech or prediction model is loading: the
  free memory they are judged by would be gone a moment later.
- Reduce Motion: the drop is its head alone, and both go at once. Reduce Transparency, or less than 32 MB free:
  the Fine line. Below iOS 26: a drawn clear trail with a bright rim.
- Dark ink on dark coloured keys over a light platter: no one colour shows on both, so the pen gets a hairline in the
  letters' colour there.

## Memory

- Nothing is made for a look or a trail that isn't chosen. A drawn trail's layers come with the first swipe; a chosen glass
  trail's views are made, hidden, a moment after the keyboard is up, so that the first swipe doesn't wait for them.
- After a memory warning the trail is the Fine line, not glass, until the keyboard next appears.
- `KeyboardLookCaches` gives everything back at a memory warning. When the keyboard hides only the glass images go; the
  pen's paths and icons stay, or every appearance would draw them again.
- The glass cache is bounded by bytes. The path caches (`InkPathCache`, `KeyInkPaths`) are bounded by count, 512 and 600
  entries: they hold short vector paths, not images.
- Measured in the simulator, everything joined, at rest after 25 times away and back: 55.5 MB with the standard look, 58.2 with
  Liquid Glass and its trail. An iPhone that ends the keyboard at 77 MB often has under 32 MB free, so it often draws the Fine line.

## Tests

- `KeyboardLookTests`: what follows from a look, contrast, the bar's controls against the ranges the tap layer uses, the glass
  cache, no hand-drawn path or icon in Liquid Glass, no glass in its dictation bar, and contact sheets of every look (`TEST_RUNNER_KEYLOOK_DIR`).
- `GlassSwipeTrailTests`: where the capsules lie, the flow back, which trail is used when, and the views.
- `SwipeTrailTests`: the window, the steady hand, visibility on every look, and the cost of a move against the old trail.
- `KeyColorsAndFlicksTests`, `KeyLookRenderTests`: the keys; `KeyLookUITests`: the live keyboard.
