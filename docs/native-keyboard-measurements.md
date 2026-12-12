# Native iOS 27.3 keyboard measurements (iPhone Duo + iPhone simulators)

Measured from simulator screenshots (3x) with `tools/measure-keys.swift`
(`swiftc -O tools/measure-keys.swift -o /tmp/measure && /tmp/measure shot.png 3 <yStartPx> [whiteThreshold]`).
All values in screen points. Reference screenshots: `docs/reference/` (`native_*` = Apple's keyboard,
`ours_*` = before (d4939eb), `after_*` = this layout).

"After" = `KeyboardLayoutMetrics` (AereKeyboard/KeyboardLayoutData.swift), re-measured on the simulator.

## Things the extension cannot change (found while measuring)

- **iPhone Duo insets the extension view** inside the full-width keyboard platter: closed 466pt screen ->
  ~452pt view at x≈7; unfolded 951pt screen -> ~800pt view at x≈75.5. Native side margins (18.5 / 85)
  are therefore 11.5 / 9.5 inside our view.
- **iPhone Duo draws 12pt of platter above the extension view** (both postures; 0pt on iPhone 17 /
  18 Pro Max). The requested view height is the native keyboard height minus 12.
- The extension's bottom edge is fixed by the system: Duo closed 646, unfolded 653, iPhone 17 799,
  iPhone 18 Pro Max 881. Rows are bottom-anchored to it.
- iPhone 17: Apple's bottom row ends at 803, 4pt *below* our view's bottom edge (the chin with the
  system globe/mic starts at 799 for extensions). We keep the keyboard's top edge native (546) and
  the key sizes/pitch exact, so our rows sit 5pt higher than Apple's.
- The unfolded "•••" button sits at x≈42 on Apple's keyboard, outside our inset view (starts at 75.5);
  ours is at the left edge of the view (x≈101).

## Closed: 466 x 678 screen (native_closed.png vs ours_closed.png vs after_closed.png)

| | Native | Ours (d4939eb) | After |
|---|---|---|---|
| Keyboard platter top | 374 | ~364 | 374.0 |
| Platter top -> row 1 top | 52 | ~68 | 52 |
| Suggestion hairlines | 1pt x 24, y 387–411, at x 159 / 306 | none (pills) | 1pt x 24, y 387–411, at x 159 / 307 |
| Side margin (screen edge -> Q) | 18.7 | 13.3 | 18.7 |
| Letter key | 37.5 w x 45 h | 38.7 w x 44 h | 37.3–37.7 w x 45 h |
| Horizontal pitch / gap | 43.33–43.5 / 6.0 | 44.4 / 5.7 | 43.5 / 6.0 |
| Row pitch / vertical gap | 56 / 11 | 55 / 11 | 56 / 11 |
| Row tops | 426, 482, 538, 594 | 432, 487, 542, 597 | 426, 482, 538, 594 |
| Bottom of last row | 639 (39pt to screen bottom) | 641 | 639 |
| Row 2 (A) | x 40.3 (half pitch) | 35.7 | 40.3 |
| Shift / Delete | 50.3 / 50.7, flush to margins | — / 53 | 50.0 / 50.0, flush (397.3–447.3) |
| Bottom row | 123 59 \| globe 37.7 \| space 211.3 \| mic 37.7 \| return 59.3 (gray, flush right) | 123 55.7 \| globe 44.3 \| space 216.7 \| "." 39 \| return 61 | 123 59.0 \| globe 37.0 \| space 211.3 \| mic 37.0 \| return 59.0 |
| Key corner | continuous ~9.5 | 9 | continuous 9.5 |
| Key shadow | none (flat) | 1pt drop shadow | none |
| Letter glyph (cap height) | 13.33 ("T" 442.3–455.7) | 15.0 | 13.33 (442.3–455.7) |
| Shift / delete glyph | 21 x 18 / 21.3 x 18 | — | 21 x 18 / 21 x 18 |
| "123" glyph height | 11.33 | — | 10.67–11.33 |
| Globe / mic glyph | 20 x 20 / 14 x 21 | — | 20 x 20 / 14 x 21 |
| Top-row digit hints | none | yes (1–0) | none (opt-in setting) |
| Return (Contacts search, empty) | gray rgb(191,192,197), dimmed magnifier | white, gray magnifier | gray (black 15.5%), dimmed magnifier |
| Background | rgb(226,227,232) light | same | same (system platter) |
| Extension view height | — | 276 requested (~284 shown) | 260 (+12 system platter = 272 visible) |

## Open: 951 x 669 screen (native_open.png vs ours_open.png vs after_open.png) — split layout

| | Native | Ours (d4939eb) | After |
|---|---|---|---|
| Keyboard platter top | 405 (keyboard 264 tall incl. home strip) | ~371 (~298 tall) | 404.3 (264.7 tall) |
| Platter top -> row 1 top | 50 | 68 | 50.7 |
| Suggestion bar | "•••" top-left, 3 slots on the right half, hairlines x 659.3 / 767, y 418–442 | 123 pill, split toggle, dictation button | "•••" top-left (x≈101), hairlines x 659.3 / 767, y 418–442 |
| Letter key | 47 w x 38.7 h | 46.7 w x 44 h | 47 w x 38.7 h |
| Horizontal pitch / gap | 57 / 10 | 54 / 7.3 | 57 / 10 |
| Row pitch / vertical gap | 51.7 / 13 | 55 / 11 | 51.78 / 13.1 |
| Row tops | 455, 506.7, 558.7, 610.3 | 439, 494, 549, 604 | 455, 506.7, 558.7, 610.3 |
| Bottom of last row | 649 (20pt to screen bottom) | 648 | 649 |
| Left half | Q 85 … T ends 360; A 113.7; shift 64 at 85; Z 170.7 | Q 92.7 | Q 84.7 … T ends 359.7; A 113.0; shift 64 at 84.7; Z 170.0 |
| Right half | Y 591 … P ends 866; G 562.7 (dup. G, V); delete 64 ends 866 | P ends 858.3 | Y 591.7 … P ends 866.7; G 563.0; delete 64 ends 866.7 |
| Bottom row | L: 123 67.7 \| globe 41.7 at 162.7 \| (space, not drawn); R: (space, not drawn) \| mic 41.7 at 746.7 \| return 67.7 to 866 | L: 123 51 \| globe 46.7 \| space 161; R: space 135.7 \| "." \| return 76 | L: 123 67.7 \| globe 41.7 at 162.3 \| space (hit area, not drawn); R: space (not drawn) \| mic 41.7 at 747.0 \| return 68.0 to 866.7 |
| Letter glyph (cap height) | 14.0 | — | 14.0 (467.3–481.3, identical) |

## iPhone 17: 402 x 874 (native_iphone17.png vs after_iphone17.png)

| | Native | After |
|---|---|---|
| Platter top | 546 | 546.7 |
| Letter key / pitch / gap | 33.5 x 43 / 39.5 / 6 | 33.3–33.7 x 43 / 39.5 / 6 |
| Side margin | 6.7 | 6.7 |
| Row pitch / row tops | 54 / 598, 652, 706, 760 | 54 / 593, 647, 701, 755 (see note above: extension bottom is 799) |
| Shift / delete | 45.3 / 45.7 | 45.3 / 45.3 |
| Bottom row | 123 92.7 \| space 191.3 \| return 93 (globe + mic in the system chin) | 123 92.7 \| space 191.3 \| mic 33.7 \| return 53.0 (system chin globe; our mic replaces the chin mic) |
| Letter glyph (cap height) | 15.33 | 15.33 |
| Hairlines | y 559–583 at x 133 | y 559–583 at x 133.7 |

## iPhone 18 Pro Max: 440 x 956 (native_iphone18promax.png vs after_iphone18promax.png)

| | Native | After |
|---|---|---|
| Platter top | 609 | 608.7 |
| Letter key / row pitch | 37.3 x 45 / 56 | 37.0–37.3 x 45 / 56 |
| Row 1 top / last row bottom | 661 / 874 | 661 / 874 |
| Side margin | 6.7 | 6.7 |
| Shift / delete | 50.0 / 50.3 | 49.7 / 49.7 |
| Bottom row | 123 102 \| space 210.7 \| return 102.3 | 123 102 \| space 210.7 \| mic 37.3 \| return 58.7 |
| Lowercase glyphs ("x" / "l") | x-height 12.67, "l" 17.67 | 12.67 / 17.33 |
| Dark mode | platter rgb(34,34,35), keys rgb(70,70,70) (translucent), white glyphs | keys white 16.3% -> rgb(72,72,72) |

Key takeaway (unchanged): when unfolded, Apple makes keys SHORTER (38.7 vs 45) and wider-spaced, so the
keyboard is ~40pt shorter than when folded. The new layout follows that (extension 236pt unfolded vs
260pt closed) instead of the old fixed 44pt keys and 56pt accessory bar.
