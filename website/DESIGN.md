# Aere website: design plan

The site is a page in Aere's notebook. Everything on it is written with the same marker the app uses: black
ink on warm paper, a single red cursor, checkerboard shadows. Words are kept short; drawings explain.

## Subject, audience, job

- **Subject:** an iPhone keyboard whose headline trick is on-device dictation cleanup: you ramble, it writes
  clean text. Also translation, swipe typing, autocorrect that learns, a layout for iPhone Duo. No servers.
- **Audience:** iPhone people who dictate (or would, if the result weren't a mess) and who care that a
  keyboard sees everything.
- **Job:** in one scroll, *show* the untangle (messy speech in, clean text out), prove it stays on the phone,
  and say "coming soon".

## Tokens

Colour mirrors `Aere/Scribble/ScribbleKit.swift` exactly, so the site and the app are one
object.

| Token | Light | Dark (chalk on slate) | Use |
|---|---|---|---|
| `--paper` | `#F7F5EF` | `#141413` | page |
| `--card` | `#FFFDF8` | `#1D1D1B` | raised paper (fields, cards) |
| `--ink` | `#151515` | `#F2F0E8` | marker ink, text, checker shadows |
| `--ink-2` | `#5B5953` | `#A8A59C` | secondary text (>= 6:1) |
| `--faint` | `#BDB9AF` | `#4D4B46` | still-tangled threads, dividers (never text) |
| `--accent` | `#C92A2A` | `#FF6B6B` | the cursor, strike-outs, loops (>= 5:1) |
| `--dots` | `#D9D5CB` | `#2E2D2A` | 18 px dot grid |

Red is used only for things a red pen would do: the caret, crossing out, circling, underlining.

**Type** (system faces only, no font files, no third-party requests):

- *Display / headings:* serif italic, bold. `ui-serif` (New York on Apple), then `Iowan Old Style`,
  `Palatino`, Georgia. The most "written" face Apple ships.
- *Body / UI:* `ui-rounded` (SF Rounded), then `system-ui`. Friendly like a felt tip.
- *Hand:* `Noteworthy`, `Bradley Hand`, `Segoe Print`, cursive. Only for spoken words in drawings and the odd
  margin note.

Scale (17 px base, ~1.333): 13 / 17 / 22 / 30 / 40 / clamp(46..92) hero. Body 17/1.55, measure <= 62ch.
Headings 1.05 line-height, slight negative tracking.

**Shape:** hand-drawn rounded borders (asymmetric `border-radius` pairs), 2 px ink, 5 px checkerboard
shadow (2x2 dither, 1.5 px cells) offset down-right. No soft shadows, no gradients.

## Layout

Mobile first, one column, left aligned like writing on a page. At >= 900 px sections become two columns
that alternate drawing / words, still left aligned. Max width 1120 px, 16 px gutter on phones.

```
 phone (375)                       desktop (1280)
 +----------------------+          +--------------------------------------------------+
 | Aere            nav  |          | (mark) Aere                  How  Privacy  Support |
 |                      |          |                                                    |
 | Say it messy.        |          |  Say it messy.                    (that's the     |
 | Send it clean.|      |          |  Send it clean.|                   whole idea) <-  |
 | one line of sub      |          |  sub line          [TestFlight soon] [See it work]|
 | [TestFlight soon]    |          |  ~~~~~~~~~~~ loop pulled straight ~~~~~~~~~~~~~~~  |
 | ~~~ divider ~~~      |          +--------------------------------------------------+
 | Watch it untangle.   |          |  Watch it untangle.   | "um so like I was..."      |
 | "um so like..." hand |          |  Fillers out...       |  ~~~~ (struck in red)      |
 |   (fillers struck)   |          |  (Casual)(Polished).. |        v                   |
 |        v             |          |                       | [ Meet at six?|          ] |
 | [ clean text|      ] |          +--------------------------------------------------+
 | (chips)              |          |  phone in a red loop  | Nothing leaves your iPhone.|
 | phone + loop + cloud |          |  cloud crossed out    | servers accounts analytics |
 | Nothing leaves...    |          +--------------------------------------------------+
 | Duo sketch folds     |          |  Folded or unfolded.  |   Duo sketch folding       |
 | 4 vignettes, 2-up    |          |  4 vignettes in a row                              |
 | Coming soon stamp    |          |  Coming soon stamp                                 |
 +----------------------+          +--------------------------------------------------+
```

## Motion system

One vocabulary, all of it drawn by a pen:

| Name | What | How |
|---|---|---|
| **Untangle** | the signature: a looping scribble pulled into one line that ends at the red cursor | JS port of `ScribbleUntangle.points` (same maths, same seeds) rendering one SVG path per frame, rAF |
| **Ink on** | lines draw themselves | `pathLength=1` + `stroke-dashoffset` transitions, per-path `--d` delay / `--t` duration |
| **Write in** | text appears left to right, as if written | `clip-path: inset()` reveal (compositor-friendly) |
| **Type** | the caret types, backspaces, retypes | text nodes + an inline caret, ~28 ms per character |
| **Strike** | fillers get scribbled out in red | zig-zag SVG inside each filler word, drawn on |
| **Boil** | hand-drawn "line boil" during the intro hold | path regenerated with a new noise seed at 8 fps |
| **Redraw** | page-to-page transition | thick ink marker strokes paint over the page, then wipe off the next one |

Easing: the pen accelerates and lands softly, `cubic-bezier(.3,.0,.2,1)`; things that move use
`cubic-bezier(.6,0,.2,1)`. Durations 0.3-0.9 s per stroke. Only `transform`, `opacity`, `clip-path` and
`stroke-dashoffset` animate. Scenes start when 35 % visible (IntersectionObserver) and loops stop when off
screen.

### What plays when

1. **Load (first visit per tab session, ~3.6 s, any key / tap / scroll skips):** paper overlay. The logo
   scribble is drawn by the pen (0.1-1.0 s), boils (1.0-1.35), is pulled straight into the cursor
   (1.35-2.15), breaks into "words" (2.15-2.4). The red cursor then flies to the headline and becomes its
   caret while the overlay lifts; the caret types "Say it messy. Send it clean."; the rest of the hero writes
   in and the divider loop pulls itself straight. Repeat visits skip the overlay and just type the headline.
2. **Demo (on scroll):** spoken words appear one by one in handwriting with a wobbly baseline; red
   zig-zags scribble out "um", "so", "like", "uh"; the rest straightens; an arrow draws; the clean sentence
   types into a field. Then it cycles Casual -> Polished -> Concise -> Bullet List (backspace, retype) while
   visible, until you pick a chip yourself. A red loop circles the chosen chip.
3. **Privacy (on scroll):** a phone is drawn, words appear inside it, a cloud is drawn, a dotted line heads
   for it and stops, the cloud is crossed out, and a red loop is drawn around the phone. "servers",
   "accounts", "analytics" are struck through one by one.
4. **Duo (on scroll):** the sketch unfolds and folds every few seconds while visible (right half flips over
   the hinge, keyboard swaps between split and full). A Fold / Unfold button does the same by hand.
5. **Everyday features:** four small vignettes draw on as they enter (translate, swipe path, autocorrect,
   password field).
6. **Coming soon:** a stamp-like box draws its border and settles.
7. **Between pages:** Redraw transition (0.35 s each way).

## Principles

- **Show the untangle, don't describe it.** If a sentence explains something a drawing already shows, cut
  the sentence.
- **One red pen.** Red means cursor, strike, circle, underline. Nothing else is red.
- **Real text, drawn art.** Every word is in the DOM. Every drawing is `aria-hidden` with a text equivalent
  next to it (or a visually hidden one).
- **Imperfect but stable.** Wobble comes from seeded noise, so lines never shimmer.
- **Reduced motion = the final frame.** Every scene has a composed, fully readable end state; interactive
  bits (chips, fold) still work, instantly.
- **The site keeps the app's promise:** no requests to any other host, no fonts downloaded, no analytics.

## Review against the brief (what I changed)

- First pass put a looping untangle animation in the hero beside the headline. That's the same move as the
  intro, twice, and a big illustration next to a headline is the default hero. Changed: the hero is
  typographic and the cursor from the intro *becomes* the headline's caret; the motif returns only as small
  dividers.
- First pass had a feature grid of six cards. That's the SaaS card kit. Changed: four small sketches with a
  one-line caption each, no card chrome, plus two full sections (demo, privacy) and the Duo sketch.
- Considered an ink-dot custom cursor that follows the pointer: cut. It fights usability, does nothing on
  iPhone, and the text caret is already the motif.
- The warm paper + serif italic look is one of the common "generated" defaults, but here it's the app's own
  shipped style (the brief pins it), so the site keeps it and earns it with the drawn motion instead.
- No uppercase eyebrows, no numbered markers (nothing here is a sequence), no arrows appended to links.
