# Inside Aere: storyboard

An animated, scrollable guide to how Aere works, for a developer who has never seen the code. One HTML page
(`docs/guide/index.html`, built from `docs/guide/src/` by `docs/guide/build.sh`), in the app's own
**Scribble** look: marker ink on dot-grid paper, one red pen, checkerboard shadows, serif-italic headings
with a red underline, rounded body text, handwriting only for spoken words.

**Thesis:** one keyboard, two jobs. It hears you (Voice) and it reads your thumbs (Typing). Everything
happens inside the keyboard extension, on the phone. No server.

**How a reader moves through it:** top to bottom, or jump with the progress line at the top. That line is
the onboarding progress bar from the app: scenes you've read are straight ink, the scene you're on is the
red cursor, scenes ahead are faint loops. Every scene is a left column of words and a right "stage" (a paper
card) where the drawing plays. Stages play when scrolled into view, loop while visible, rest on their final
frame when off screen or under Reduce Motion, and have a Replay button.

Voice scenes follow one real utterance from mic to text field. A small "the sentence so far" strip under
each Voice stage shows where that utterance is.

> **The utterance** (from `AereKeyboardTests/SpokenSymbolsTests.swift`, `testCasualFallbackKeepsEverything`):
> spoken: *"um so that was hilarious laughing emoji new line see you at 5 actually nevermind lets do 6
> exclamation point"* → inserted (Casual style, empty field): **"That was hilarious 😂⏎see you at 6!"**

---

## Opening

### s-hero: Inside Aere
- **Words:** "Inside Aere." Sub: "How an iPhone keyboard hears what you say, cleans it up, and guesses your
  next word. All of it on the phone." Margin note in hand: "a tour for a friend".
- **Stage:** the logo's untangle, full size. Three loops drawn by the pen, a short boil, then pulled straight
  into the red cursor, which blinks. (Port of `ScribbleUntangle.points`.)
- **Below:** the map. Two rows of small rough chips, Voice (8 stops) and Typing (6 stops), plus "Start
  reading the code". Each chip jumps to its scene.

### s-cast: Who's who
- **Facts:** two processes.
  - The **app** (`Aere/`) does setup: mic and speech permissions, Apple speech model install, the 464 MB
    Parakeet download, the bottom-row editor. Then it can be force-quit.
  - The **keyboard extension** (`AereKeyboard/`) does everything else, with the app closed. It has no
    network code.
  - They share the **App Group** `group.com.sanskarthapa.aere` (settings, logs, model files) and ping each
    other with **Darwin notifications** (`…keyboard.appeared.full`, `…parakeet.ready`).
- **Stage:** App card and Keyboard card around an App Group "vault". Sparks arc between them. Then the App
  card is crossed out in red ("force-quit") and greys; the keyboard's mic keeps pulsing. A cloud off to the
  side is drawn and crossed out.

---

## Part one: Voice

### s-wall: The wall (Voice 1)
- **Facts:** iOS won't let a keyboard extension record. `AVAudioEngine.start()` fails with
  error 2003329396 (`'what'`), even with Full Access and mic permission.
- **Stage:** a mic waveform runs into a drawn brick wall labelled `AVAudioEngine`; an error slip prints
  `2003329396 'what'`; red strike.
- **Strip:** utterance still unheard (faint loops).

### s-sidedoor: The side door (Voice 2)
- **Facts:** a hidden 1×1 `WKWebView` (alpha 0.01, never `isHidden`, which suspends capture) loads inline
  HTML at `https://keyboard-dictation.example/` so `getUserMedia` gets a secure context. WebKit's GPU process
  does the capture, outside the keyboard's sandbox. JS posts Int16 PCM chunks: 2,048 samples ≈ 43 ms,
  base64, with the level (rms). Swift rebuilds `AVAudioPCMBuffer`s. A watchdog checks every 0.5 s: no audio
  for 2 s → restart capture (max 2), and if it's truly gone, insert what was heard.
  Files: `AereKeyboard/WebViewDictationEngine.swift`.
- **Stage:** tiny ghost square in the keyboard labelled `keyboard-dictation.example` → tunnel to
  "WebKit GPU process" → mic. A conveyor of PCM packets (43 ms each) flows back into "Swift". A heartbeat
  line flatlines, the watchdog zaps, it resumes.

### s-listeners: Two listeners (Voice 3)
- **Facts:** one Apple `SpeechAnalyzer`, two modules on the same audio. `DictationTranscriber` updates every
  ~0.25 s, 0.3–0.5 s behind your voice; it drives the live caption in the bar. `SpeechTranscriber` comes in
  bursts about once a second, 0.7–0.8 s behind. Nothing is written into the host app while you talk; the
  caption lives in the keyboard's dictation note. Files: `SpeechRecognitionBackends.swift`.
- **Stage:** the dictation bar recreated (✕, the scribble note with red cursor, ✓). The scribble ink loops
  with a fake voice level; under it two lanes race: fast lane words pop into the caption, slow lane trails.

### s-parakeet: The big ear (Voice 4)
- **Facts:** final text comes from NVIDIA Parakeet TDT 0.6B v2 via FluidAudio, inside the keyboard, on the
  Neural Engine. The weights (~470 MB) count against a separate neural ledger, not the keyboard's ~130 MB
  memory limit; the keyboard's own footprint barely moves. Gates: 6 GB+ phone, iOS 27, ≥58 MB free to load,
  recordings over 90 s → Apple. On ✓, Parakeet and Apple's `finish` run side by side; Parakeet wins if it
  returned text. 9.4 s of audio took 0.28 s on an iPhone 17 Pro. Download: 21 files, 464,413,247 bytes,
  background `URLSession`, the 445 MB encoder in 27 range pieces of 16 MiB, each `.bin` SHA-256 checked.
  Files: `KeyboardParakeet.swift`, `Shared/ParakeetSpeechModel.swift`, `Aere/ParakeetModelDownload.swift`.
- **Stage:** two gauges: "keyboard memory" needle barely moves; "Neural Engine" tank fills. A download bar
  fills in 27 jigsaw pieces. A fork: Parakeet text ✓ / Apple fallback.

### s-symbols: Say the symbol (Voice 5)
- **Facts:** `SpokenSymbols.swift` runs on every engine's final text before cleanup. Longest match first
  ("new paragraph" before "new"). Guards keep real words: "a period", "trial period". "laughing emoji" → 😂
  (not CLDR's 😆).
- **Stage:** handwritten words "laughing emoji", "new line", "exclamation point" collapse into 😂, ⏎, !.
  "trial period" bounces off, untouched.

### s-cleanup: Untangle (Voice 6)
- **Facts:** first a rule pass (`FillerWordCleaner`: fillers, repeats, "at 5, actually nevermind 6" → 6),
  then Apple's on-device Foundation Model with style instructions, the transcript wrapped in `<dictation>`
  tags and a guard saying it's data, not a request. `DictationCleanupOutputCheck` rejects answers, refusals,
  invented or dropped numbers. Timeouts fall back to the rule pass. Styles: Remove Fillers, Polished, Casual
  (all lower case, commas, no final period, "!" only if spoken), Professional, Concise, Bullet List, Custom.
  "Undo Cleanup" puts back exactly what you said.
- **Stage:** the website demo move: fillers struck in red zig-zags and drop away, "5 actually nevermind"
  struck, 6 slides in. Style chips (Casual / Polished / Concise) are clickable and swap the output.

### s-insert: One insert (Voice 7)
- **Facts:** one `textDocumentProxy.insertText` at the end, not a live stream into the host. Adds a
  separating space after a word; the first word is capitalized at the start of a field (even in Casual).
- **Stage:** the caption note flies down into a host text field; the field's caret moves to the end.
  Strip completes: "That was hilarious 😂⏎see you at 6!"

### s-clock: When the clock stops (Voice 8)
- **Facts:** on a real iPhone, display links inside the extension can stop delivering frames (never in the
  simulator). Scribble ink runs on a display link at ≤30 Hz; if no frame for 0.4 s (checked by wall-clock),
  it's replaced once; if that stalls too, a main-run-loop `Timer` drives frames for the rest of the process.
  Animation steps from wall-clock time, so a late frame jumps to the right place. Same fix in the emoji
  grid's glide (`EmojiMomentumScroller`).
- **Stage:** a film strip of frames ticking; it freezes; a "0.4 s" stopwatch runs out; a metronome
  ("Timer") takes over and the ink catches up in one jump.

---

## Part two: Typing

### s-tap: A tap is a guess (Typing 1)
- **Facts:** `hitTestKeyIndex` undoes your learned offset (after 20 taps per key, capped at 0.35 key
  pitch), then: a tap in the central zone of a key always types it; near a seam the next-letter prior can
  re-target it. Edge bands: the top 10% of space mid-word, return's top 25%, "." top 10% are weighed against
  the letters above. The decoder gets a log-probability for every letter per tap, not one letter.
  Files: `NativeKeyboardGridView.swift`, `TouchModelStore.swift`.
- **Stage:** QWERTY grid; tap dots land; each blooms soft rings over neighbour keys with probabilities
  ("f 0.62, g 0.31…"); the space bar's top band glows.

### s-spaces: Missing spaces (Typing 2)
- **Facts:** space-aware decoding (idea from AOSP LatinIME): a letter tap near space may be a space, and the
  search splits into 2 or 3 words. Cost of reading a tap as space: 0.20 + 0.35 × max(0, bestLetter − space),
  capped at 2.5. Test `testDecoderSplitSearch`: "thisbis" with the b tap at {b −0.7, " " −0.4} → cost 0.20 →
  "this is". A far tap costs 2.5 → no split.
- **Stage:** "thisbis" letters; the b dot forks into a "␣" edge; a small lattice with costs; winning path
  inks in; output "this is".

### s-twowords: Two words at once (Typing 3)
- **Facts:** at a space, the previous and current word are decided together (`retroactiveCorrection`).
  Step 0, space merge: "just fi e more" where the v landed on space → "five" (`SpaceMergeTests`). Real-word
  rescorer: "can you five me a call" with the f tap on the f/g seam → "give": gain = 6 − 0.7 × 0.4/0.12 =
  3.67 nats, over the 2-nat bar (`RealWordCorrectionTests`). A lagging host is handled by `HostTextShadow`.
  Backspace undoes per word.
- **Stage:** two-row text; "fi e" pinches together into "five"; then "five me a call": a scale weighs taps
  vs context, tips to "give".

### s-model: Guessing the next word (Typing 4)
- **Facts:** two models mixed 0.7 neural / 0.3 n-gram.
  - Kneser-Ney 4-gram, kbdict v2, 14.95 MB, memory-mapped (opens in ~0.05 ms), 60k words; lookup falls back
    4-gram → 3 → 2 → 1, adding a backoff weight at each step. Trained only on permissively licensed text
    (Tatoeba, Taskmaster, SODA).
  - 2-layer LSTM, int8 Core ML, 9.06 MB, 16,384-word vocabulary, one pass per word boundary (~7.5 ms, off
    main). Since 2026-11-25 a space starts that pass (`prefetchNeuralBoundary`); dev400 top-3 went 29.4% →
    34.3%.
- **Stage:** the space bar sends a pulse into an LSTM box; a bar chart morphs from grey n-gram bars to the
  blend; top 3 fly into the suggestion bar. Side panel: the backoff ladder.

### s-trackpad: Space-bar trackpad (Typing 5)
- **Facts:** hold space and drag. 8.5 pt per character, 18 pt per line. A keyboard can only move the cursor
  by an offset, so "up one line" is computed from the text around the cursor: return-ended lines exact,
  wrapped lines estimated (keyboard width − 40 ÷ average character width ≈ 47 columns on iPhone 17 Pro),
  with a sticky goal column. Offsets count UTF-16 units, so an emoji is 2. Files:
  `TrackpadLineNavigator.swift` (37 tests).
- **Stage:** a paragraph with dashed estimated wraps; the cursor hops up/down holding its goal column
  (a red tick); an offset counter ticks, +2 over 😂.

### s-scores: How it compares (Typing 6)
- **Facts:** closed-Duo simulator run, 2026-11-25, 390 sentence plans, same thumb model for all.
  | | Aere | Apple | Hex 9.0.0 |
  |---|---|---|---|
  | Word error rate | 6.6% | 6.4% | 12.8% |
  | False corrections / 100 clean words | 1.66 | 2.58 | 6.44 |
  | Keystroke savings | 56.4% | 60.8% | 37.8% |
  | Next-word top-3 | 35.7% | 45.4% | 15.5% |
  | Tap → text median | 206 ms | 194 ms | — |
  Aere's top-3 was measured before the after-space fix (estimate ~40.5%, not confirmed). The goal is within
  10% of Apple everywhere.
- **Stage:** hand-drawn bar chart per metric, toggle chips per metric; bars ink in; Apple's bar outlined,
  Aere solid ink, Hex faint.

---

## Closing

### s-code: Start reading the code
- A map of the repo as a sketch: `Aere/` (app), `AereKeyboard/` (keyboard), `Shared/`, tests, `docs/research/`
  write-ups. "Start here" list of five files with one line each. The untangle mark small, pulled straight.

---

## Build kit (for whoever builds a scene)

Files: `docs/guide/src/00-head.html` (tokens, components, runtime `window.Aere`), then scene files
`src/10-*.html` … in order, then `src/99-tail.html` (nav + start). `build.sh` concatenates `src/*.html` in
name order into `index.html`.

**A scene file** is one `<section>` plus its own `<style>` (every selector prefixed with `#<scene-id>`) and
`<script>` (an IIFE that calls `Aere.scene`). Markup:

```html
<section class="scene" id="s-wall" data-part="voice" data-step="1" data-title="The wall">
  <div class="words">
    <p class="kicker">Voice · step 1 of 8</p>
    <h2 class="h">The wall</h2>
    <p>Short paragraphs. Plain words. ≤ 3 paragraphs.</p>
    <ul class="facts"><li>…</li></ul>
    <p class="files"><code>AereKeyboard/WebViewDictationEngine.swift</code></p>
  </div>
  <figure class="stage sheet" aria-label="What the drawing shows, in one sentence">
    <svg viewBox="0 0 560 380" aria-hidden="true">…</svg>
    <figcaption class="cap">One-line caption in plain words.</figcaption>
  </figure>
</section>
```

**Motion rules**
- Base CSS = the **final frame**. Animations only apply under `.scene.is-live`. The runtime adds
  `.is-live` when the scene is in view and removes it when it leaves, so off-screen scenes rest on the final
  frame. Under Reduce Motion it is never added.
- Utility classes (with `--d` delay and `--t` duration as inline custom properties):
  `.draw` (SVG stroke with `pathLength="1"` draws on), `.pop` (fades/scales in), `.wr` (writes in left to
  right), `.out` (visible, then fades out at `--d`; hidden at rest), `.blink` (caret).
- JS-driven motion goes through `Aere.scene(id, { build(el), rest(el), live(el, ctx), loop })`:
  `build` once; `rest` draws the final frame (called after build and after every stop); `live` runs while
  in view; `loop` (seconds) restarts it. Use only `ctx.after(ms, fn)`, `ctx.every(ms, fn)`, `ctx.raf(fn)`
  and `ctx.sleep(ms)` so the runtime can cancel everything.
- `Aere.pen` makes hand-drawn path strings: `line, box, rect, loop, word, zig, curve, head, cloud`.
  `Aere.ink(svg, d, {c:'red'|'faint'|'thin', w, d, t})` adds a drawable stroke. `Aere.untangle(u, mess,
  seed, spin, boil)` is the logo curve.
- Colors only from tokens: `--paper --card --ink --ink-2 --faint --accent --dots --on-ink`. Red only for
  cursor, strike, circle, underline. No gradients, no soft shadows; checker shadows via `.sheet` or
  `fill: url(#chk)`.
- Fonts: `--serif` (headings), `--round` (body), `--hand` (spoken words only), `--mono` (file names, code).
