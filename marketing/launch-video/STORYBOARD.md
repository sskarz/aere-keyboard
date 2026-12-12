# Aere launch video: storyboard (approved 2026-11-24)

Two cuts from one Remotion project:
- **Vertical** 1080x1920, 60fps (main X post)
- **Landscape** 1920x1080, 60fps (same scenes re-laid out: device left/centre, words right)

About 35 s. Must read with the sound OFF: very little text, large type, visual explanation.
Film the **release-perf-dictation** build (worktree `.claude/worktrees/release`, has the bottom-row editor).

## Look (Aere brand, see `.claude/worktrees/release/brand/README.md` and `website/DESIGN.md`)
- paper #F7F5EF, card #FFFDF8, ink #151515, ink-2 #5B5953, faint #BDB9AF, dots #D9D5CB, accent red #C92A2A (cursor, strikes, underlines only)
- 18px dot grid on paper; 2px hand-drawn rounded borders; 5px checkerboard dither shadow offset down-right. No gradients, no soft shadows.
- Headings: bold italic serif (New York, /System/Library/Fonts/NewYorkItalic.ttf). Body: SF Rounded (/System/Library/Fonts/SFNSRounded.ttf). Spoken words: handwriting (Noteworthy / Bradley Hand).
- Mark "Untangle": three shrinking ink loops unwind into a straight line ending at a red cursor. Logo files in `.claude/worktrees/release/brand/`.
- Captions are all lower case, short.
- Device frames are drawn by us (rounded rect, ink border, dither shadow). Never use Apple's device chrome.

## Scenes
| # | Time | Visual | Text |
|---|---|---|---|
| 1 | 0–3s | Untangle mark animates: loops scribble then straighten, red cursor blinks | *say it messy.* |
| 2 | 3–9s | iPhone 17 Pro slides up, Messages. Mic → ink scribbles in the dictation bar; spoken words float above in handwriting: "um so dinner at 5… nevermind, 6". ✓ → ink straightens → "dinner at 6?" lands in the field | *send it clean.* |
| 3 | 9–13s | Same sentence flips through styles: Casual → Polished → Bullet List (style chip changes) | *your voice, your style* |
| 4 | 13–16s | "laughing emoji" → 😂 pops; "question mark" → ? | — |
| 5 | 16–23s | iPhone Duo closed (full keyboard on cover screen) → 3D hinge unfold → split keyboard, ink bar across | *folded: full* → *unfolded: split* |
| 6 | 23–26s | Bottom-row editor: drag a key, resize, tap S/M/L/XL | *make it yours* |
| 7 | 26–32s | 3 benchmark cards, one at a time, one big number + 3 bars (Aere / Hex / Apple) | footnote: *ios simulator, same seeded taps* |
| 8 | 32–35s | Logo + wordmark, "free on testflight" | *nothing leaves your iphone.* · small *thanks hex & raycast* |

## Benchmark data (2026-11-24 simulator rerun, same seeded taps)
1. Wrong corrections per 100 correct words: Aere 2.9, Hex 6.4, Apple 2.7. Headline: "half the wrong corrections of hex"
2. Keystrokes saved by predictions: Aere 56%, Hex 38%, Apple 61%. Headline: "56% fewer keystrokes"
3. Typing error rate after autocorrect: Aere 8.8%, Hex 13.0%, Apple 6.5%. Headline: "8.8% typing error rate"
Show Apple honestly (it is still ahead). Never claim dictation accuracy or speed vs Hex.

## Folder layout
- `public/footage/` — normalized clips (H.264, 60fps CFR, yuv420p) + `footage/manifest.json` (file, device, size, what happens at which second)
- `public/footage/raw/` — raw simctl recordings (gitignored)
- `public/stills/` — simulator screenshots (placeholders / fallback)
- `public/audio/` — sfx + music candidates, `audio/README.md` with licenses
- `src/` — Remotion project
