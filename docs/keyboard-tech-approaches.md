# Keyboard tech approaches: swipe, language data, multi-word autocorrect, emoji, performance

Research notes for the `AereKeyboard` extension (Swift/UIKit, on-device only, keyboard
memory budget roughly 48–70 MB, 120 Hz ProMotion). Researched November 2026. Nothing here is
production code; snippets are pseudocode.

**Status of the reference projects (checked 2026-11-20):**

| Project | License | What it is useful for |
|---|---|---|
| AOSP LatinIME | Apache-2.0 | Gesture *detection* thresholds, typing-decoder cost constants, dictionary format. Its gesture *decoder* is **not** open: `GestureSuggestPolicyFactory::sGestureSuggestFactoryMethod = 0` in AOSP. Google ships a proprietary decoder in `libjni_latinime.so`. |
| HeliBoard | GPL-3.0 | Glide typing works only if the user side-loads Google's closed library. README: "Glide typing (*only with closed source library*)". It also runs an NLnet-funded open gesture-typing effort and collects gesture data. |
| FlorisBoard | Apache-2.0 | `StatisticalGlideTypingClassifier.kt` is a clean SHARK2-style decoder with tuned constants. **In current `main` the whole file and the detector are commented out** (NLP rework; `glideTypingClassifier = Unit`), so read it as reference code, not as a maintained library. |
| AnySoftKeyboard PR #1870 | Apache-2.0 | Étienne Desticourt's write-up of the statistical approach FlorisBoard adopted. Has measured pruning sensitivity numbers. |
| FUTO Keyboard | FUTO Source First License (not OSI; do not copy code) | Neural "FUTO Swipe". Models under the FUTO Model License, C++ inference library under GPL, and a **1M+ swipe QWERTY-English dataset under MIT**, which is useful for tuning our parameters. |
| KeyboardKit | Now a **closed-source binary** ("Closed Source License" in the repo); Pro features are paid | Only its API design ideas. No decoder or emoji data we can reuse. |
| Fleksy | Commercial SDK | Nothing reusable. |

---

## 1. Swipe (glide) typing decoder

### 1.1 Algorithm choice

Three families exist:

1. **Template matching (SHARK2 / "shape writing")** (Kristensson & Zhai, UIST 2004). Every
   lexicon word has an ideal path: the polyline through its key centres. Compare the user's trace
   with each candidate template on two channels:
   - **Shape channel:** resample both paths to N equidistant points, normalise for scale and
     translation (scale the longest bounding-box side to L, move the centroid to the origin), then
     take the mean point-to-point distance ("proportional matching"). The paper found elastic/DTW
     matching *worse* than this linear matcher because the template space is crowded.
   - **Location channel:** the same comparison on absolute coordinates. It uses a "tunnel":
     distance is 0 if every user point lies within one key radius of the template and vice versa.
     Points are weighted by α_i, lowest at the middle and rising linearly toward both ends, because
     users aim more carefully at the first and last letters.
   - Each distance becomes a Gaussian likelihood (μ = 0, σ per channel). Candidates beyond 2σ are
     pruned. The two channels are combined with Bayes' rule, then re-ranked with a bigram LM. The
     paper also proposes making σ_location depend on gesture speed versus a Fitts'-law prediction
     (a = 83 ms, b = 127 ms): fast, memorised gestures trust shape; slow, traced gestures trust
     location.
   - Pruning: discard templates whose normalised start or end point is too far from the gesture's.
   - Reported performance: 20,000 templates searched in 20–40 ms on an 800 MHz Pentium III.
     Shape-only confusion in a 20k QWERTY lexicon was 1,461 pairs; adding start and end key cut it
     to 537 pairs, most of them Roman numerals.
2. **FST/beam decoders with a learned spatial model.** Gboard combines a spatial model (originally
   Gaussian per key, later an LSTM trained with CTC), a key-to-word lexicon FST and an n-gram LM
   FST, explored by beam search (Ouyang et al. 2017; Alsharif et al. 2015). Google reported the
   LSTM work cut wrongly decoded gestures by about 10% and that the models became about 6x faster
   and 10x smaller during development. Gboard-class accuracy needs large training data.
3. **Neural seq2seq/encoder models.** FUTO Swipe has about 1.36M active parameters with beam
   width 300, and reports a top-4 fail rate of ~4% on its test set. Grammarly's iOS keyboard moved
   from a DTW shape decoder to a 7.5M-parameter LSTM encoder–decoder. Grammarly estimated the iOS
   keyboard budget at about 60 MiB and targeted about 17 ms per gesture.

**For us:** use SHARK2-style template matching (option 1), the same structure FlorisBoard and
AnySoftKeyboard use. It needs no training data and fits easily in memory. It runs in about a
millisecond on an A-series CPU once pruned, and is easy to debug. A neural decoder can be a later
upgrade; the FUTO MIT dataset makes evaluating that possible.

### 1.2 Concrete parameters found in the codebases

**FlorisBoard `StatisticalGlideTypingClassifier.kt` (Apache-2.0):**

| Constant | Value | Meaning |
|---|---|---|
| `SAMPLING_POINTS` | 200 | Resample resolution. |
| `SHAPE_STD` | 22.08 | σ of the shape distance. The distance is a **sum** over 200 points in a box normalised so the longest side = 1. Per point this is ≈ 0.11 of the gesture's bounding-box side. |
| `LOCATION_STD` | 0.5109 × radius | σ of the location distance, where `radius = min(keyWidth, keyHeight)` and the distance is `mean((|dx|+|dy|)/2)`. Roughly half a key. |
| `PRUNING_LENGTH_THRESHOLD` | 8.42 × radius | Drop a word if \|ideal path length − gesture length\| ≥ 8.42 key sizes. This is loose. |
| Extremity pruning | 2 nearest keys to start × 2 nearest to end | Look up a `(firstKey, lastKey) → [words]` map. |
| Input point filter | Add a point only if it moved ≥ keyWidth/4 from the last point | |
| Gesture buffer | `MAX_SIZE = 500` points | |
| Score | `confidence = 1 / (P_shape · P_location · 255·freq)`, ascending | Linear frequency prior. |
| Suggestion LRU | 5 entries | Avoids recomputing on pointer-up. |
| Max suggestions | 8 | |

**AnySoftKeyboard PR #1870 measurements:**

- Pruning by the 2 closest start keys and 2 closest end keys: 93.9% sensitivity, about 2,000 of
  400k words left (−99.5%).
- With 3 closest keys: 96.9% sensitivity, about 5,000 left.
- First-key-only pruning: 84.9% sensitivity.
- Fitted σ values: location 0.379 + 0.146 = 0.525; shape 14.6 + 8.3 = 22.9.

**AOSP LatinIME gesture detection, `GestureStrokeRecognitionParams.java` and
`res/values/config-common.xml`:**

| Parameter | Value |
|---|---|
| Fast-move detect speed | 150% keyWidth/s (1.5 key widths/s) |
| Static time threshold after fast typing | 350 ms default; config 500 ms |
| Dynamic distance threshold after fast typing | 6.0 key widths, decaying to 0.35 (default) or 0.5 (config) over 450 ms |
| Dynamic time threshold | 300 ms, decaying to 20 ms |
| Sampling minimum distance | 1/6 key width (16.67%) |
| Recognition minimum time | 100 ms |
| Recognition speed threshold | 5.5 key widths/s |
| Recognition update interval | 100 ms (live preview) |
| Trail | Update 20 ms, fade-out starts after 100 ms and lasts 800 ms, min sampling 9.6 dp, preview text linger 200 ms |
| Trail area above keyboard | 25% extra |

**FlorisBoard detection (`GlideTypingGesture.Detector`):**

- It becomes a gesture when `distance > keyWidth (33 dp)` **and** `distance / time > 0.10 dp/ms`
  within `MAX_DETECT_TIME = 500 ms`.
- It never starts on Delete, Shift or Space (those keys have their own swipe actions).

### 1.3 Swipe vs tap detection: recommended rules for our touch engine

Our grid already tracks each touch and commits on touch-up. A touch starts as a **tap
candidate** and is **promoted to a swipe** only if all of these hold:

1. It started on a **letter key**. Space, delete, shift, 123 and emoji keep their own slide
   behaviour, such as space-bar cursor drag.
2. No other touch is active. Rollover typing with overlapping fingers must stay taps.
3. Within 500 ms of touch-down, displacement from the down point is ≥ **1.0 key width** (≈ 33–37 pt
   on iPhone portrait) and average speed is ≥ **0.10 pt/ms**. Both thresholds come from FlorisBoard.
4. **After fast typing** (previous tap committed < 350–500 ms ago), raise the distance threshold to
   about **3 key widths**, decaying linearly to 1 key width over 450 ms. This follows AOSP's
   dynamic threshold, softened from its 6.0. It stops sloppy taps during fast typing from becoming
   swipes.
5. On release, only decode if the gesture lasted ≥ **100 ms** (AOSP recognition minimum).
   Otherwise treat it as a tap on the key under the finger.

On promotion:

- Cancel the pending tap character and hide the key popup.
- Start drawing the trail.
- Feed all buffered points to the decoder.

Use `UIEvent.coalescedTouches(for:)` in `touchesMoved` so the decoder sees every 120 Hz sample, not
just one per frame. Drop points that moved less than 1/6 key width from the last kept point (AOSP)
to bound memory.

### 1.4 Path resampling

Use equidistant resampling (as in $1 / SHARK2). With N = 64 there is no visible accuracy loss
versus 200 for word-level templates, it is SIMD friendly, and it is 3x cheaper than FlorisBoard's
200.

```
resample(points, N):
    L = pathLength(points); if L == 0 → return N copies of points[0]
    step = L / (N-1); out = [points[0]]; acc = 0
    for each segment (a→b):
        d = |b-a|
        while acc + d >= step:
            t = (step - acc) / d
            q = a + t*(b-a); out.append(q)
            a = q; d = |b-a|; acc = 0
        acc += d
    pad/trim out to exactly N (floating error)
```

FlorisBoard uses an "accumulated rounding error" variant that is equivalent in effect.

Normalisation for the shape channel:

```
s = 1 / max(bboxW, bboxH, ε)
p' = (p - bboxCentre) * s
```

### 1.5 Coordinate space and templates

- Compute templates in a **layout-normalised space with key-width units**. Origin is the top-left
  letter key, one key = 1.0 × 1.0, and row offsets are those of our QWERTY layout.
- Map user touch points into the same space. In split mode, subtract the inter-half gap for
  points in the right half.
- Benefits: templates and template lengths are independent of device width, orientation and split
  mode, and σ values are in key units.

Ideal path for a word:

1. Lowercase, strip apostrophes and hyphens, and fold diacritics (NFD base char, as FlorisBoard
   does).
2. Map each letter to its key centre.
3. **Collapse consecutive duplicate keys** (see §1.9).
4. Single-key words such as "a" or "I" are not swipeable; tap them.

Templates are cheap to build on the fly: 3–8 key centres, then resample to 64 points, which costs
about a microsecond. Keep an LRU (around 2–4k entries) of resampled templates and ideal lengths
keyed by word id. Do not precompute 60k × 64 points: that is 15 MB even as Float16.

### 1.6 Fast candidate pruning (index design)

Build one structure at load time, or ship it precomputed in the dictionary file:

```
bucket[(firstKey, lastKey)] → array of (wordId, idealLength) sorted by idealLength
```

Query:

```
startKeys = 2 nearest key centres to first point   (+ any key within 0.6 kw)
endKeys   = 3 nearest key centres to last point     (ends are sloppier than starts)
Lu = length(user path in key units)
for s in startKeys, e in endKeys:
    range = binarySearch(bucket[(s,e)], Lu - T ... Lu + T)    // T ≈ 3–4 key widths
    candidates += range
```

- Length is part of the index, so length pruning is a binary search rather than a scan.
- Use a tighter T than FlorisBoard's 8.42. Scale T with Lu, for example `T = max(2.5, 0.35·Lu)`,
  because long words wander more.
- Optionally apply SHARK2's 2σ cut on the shape channel early: run a cheap 16-point shape pass,
  then score survivors at 64 points.
- Expected candidate counts for a 50k lexicon: 4–9 buckets give about 300–4,000 words before the
  length cut and about 150–1,500 after.

### 1.7 Scoring formula

Work in log space; never multiply raw probabilities.

```
d_shape = mean_i |û_i − t̂_i|                     (normalised paths, N = 64)
d_loc   = Σ_i α_i |u_i − t_i| / Σ α_i            (key units; α: 1.0 at ends → 0.5 at middle)
          (SHARK2 tunnel: d_loc = 0 if every u_i within 0.5 kw of template and vice versa)

score(w) = − d_shape² / (2 σ_s²)
           − d_loc²   / (2 σ_l²)
           + λ_lm · ln P_LM(w | w₋₁, w₋₂)          // backoff to unigram; see §2/§3
           + bonus_user(w)                          // learned/recently used words
```

Starting values, to be tuned on the FUTO MIT dataset:

- σ_s ≈ 0.11 (FlorisBoard's 22.08 / 200).
- σ_l ≈ 0.5 key (FlorisBoard 0.51, ASK 0.525).
- λ_lm ≈ 0.6–1.0.

Optional SHARK2 speed weighting: if the gesture was much faster than the Fitts prediction for
the word, inflate σ_l (memorised gesture, so trust shape).

### 1.8 Expected latency on iPhone (30–60k lexicon)

- Pruning is a few hash lookups and binary searches: < 0.05 ms.
- Scoring about 1,500 candidates × 64 points × 2 channels is about 200k distance operations.
  With unsafe buffers or `simd` that is roughly **0.3–1.5 ms** on A15-class and newer cores.
- Building or resampling templates for LRU misses adds about 1 µs each, so ≤ 1.5 ms.
- LM lookups add ≤ 0.2 ms.
- **Total: about 1–3 ms per decode on the final touch-up.** SHARK2 did 20k words in 20–40 ms on an
  800 MHz PIII, and a modern iPhone core is well over 30x faster.
- Live preview: decode the partial path every 100 ms (AOSP cadence) on a background serial queue,
  dropping stale requests.

These are estimates; confirm them with `OSSignposter` intervals (§5).

### 1.9 Repeated letters ("hello", "book", "pool" vs "poll")

- A finger cannot visibly revisit the key it is on, so the ideal path should **collapse runs**:
  "hello" → h-e-l-o, "book" → b-o-k.
- Words that collapse to the same key sequence get **identical templates**, for example
  "pool"/"poll"/"pol" → p-o-l, or "too"/"to". The lexicon (non-words vanish) and the LM (unigram
  plus previous word) decide between them. The runner-up is always shown as the first alternative.
- FlorisBoard and AnySoftKeyboard also generate a second "loop" template for doubled letters
  (4 extra points circling the key at ±¼ key size). The template with the better score wins, which
  rewards users who deliberately draw a small loop.
- **Our plan:**
  - v1 collapses only.
  - v2 adds a cheap loop detector: summed turning angle > 270° within 0.6 kw of a key gives a bonus
    to words with a doubled letter on that key. This is cheaper than doubling the templates.

### 1.10 Producing alternatives and committing

- Keep the top-K (K = 8, as FlorisBoard does) by score, deduped by word.
- **Commit top-1 immediately** on touch-up:
  - Auto-insert a space before it if the previous character is a letter or punctuation.
  - Set a "swipe-committed" flag so the next swipe adds a leading space.
  - Do not add a trailing space if the user then types punctuation.
- Show the next 3 alternatives in the suggestion bar. Tapping one replaces the committed word: we
  stored its length, so we call `deleteBackward()` n times, then `insertText`.
- **Backspace right after a swipe deletes the whole word** (Gboard behaviour). A second backspace
  deletes characters.
- Casing:
  - Shift active at swipe start gives Title case.
  - Caps lock gives UPPER.
  - Sentence start uses the usual auto-capitalisation.
- Words that come from the user dictionary or were recently typed get `bonus_user` so names and
  slang become swipeable.

### Recommendation for us (swipe)

Build a SHARK2-style two-channel template matcher:

- N = 64 equidistant points.
- Templates in key-unit space with collapsed double letters.
- A `(firstKey, lastKey)` index whose buckets are sorted by ideal length, queried with the 2
  nearest start keys and 3 nearest end keys plus a binary-searched length window.
- Gaussian log-likelihoods: σ_shape ≈ 0.11 box-normalised, σ_loc ≈ 0.5 key.
- The same bigram LM used for autocorrect as the prior.

Detection:

- A letter-key touch becomes a swipe after ≥ 1 key width at ≥ 0.10 pt/ms within 500 ms.
- Raise the threshold to about 3 key widths for 450 ms after a tap.
- Single-touch only, minimum duration 100 ms.

Commit and operations:

- Commit top-1 with auto-space and show 3 alternatives.
- Backspace deletes the swiped word.
- Do all decoding on a background serial queue; it should take about 1–3 ms.
- Before shipping, tune σ, λ and the length window offline against the FUTO MIT swipe dataset
  (1M+ QWERTY-English swipes). Target a top-1 accuracy number, not gut feel.
- Do not port FlorisBoard verbatim: it rebuilds templates for every candidate on every call at 200
  points and is currently disabled upstream. Take its constants and structure.

### Sources (swipe)

- SHARK2 paper (PDF): https://pokristensson.com/pubs/KristenssonZhaiUIST2004.pdf (DOI 10.1145/1029632.1029640)
- Zhai & Kristensson, "The word-gesture keyboard: reimagining keyboard interaction" (CACM 2012): https://cacm.acm.org/research/the-word-gesture-keyboard-reimagining-keyboard-interaction/
- Ouyang, Rybach, Beaufays, Riley, "Mobile Keyboard Input Decoding with Finite-State Transducers": https://arxiv.org/abs/1704.03987
- Alsharif et al., "Long Short Term Memory Neural Network for Keyboard Gesture Decoding" (ICASSP 2015): https://research.google/pubs/long-short-term-memory-neural-network-for-keyboard-gesture-recognition/
- Google AI blog, "The Machine Intelligence Behind Gboard": https://research.google/blog/the-machine-intelligence-behind-gboard/
- FlorisBoard classifier: https://github.com/florisboard/florisboard/blob/main/app/src/main/kotlin/dev/patrickgold/florisboard/ime/text/gestures/StatisticalGlideTypingClassifier.kt
- FlorisBoard detector: https://github.com/florisboard/florisboard/blob/main/app/src/main/kotlin/dev/patrickgold/florisboard/ime/text/gestures/GlideTypingGesture.kt
- AnySoftKeyboard PR #1870 (design write-up): https://github.com/AnySoftKeyboard/AnySoftKeyboard/pull/1870
- AOSP gesture params: https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/java/src/com/android/inputmethod/keyboard/internal/GestureStrokeRecognitionParams.java
- AOSP config values: https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/java/res/values/config-common.xml
- AOSP gesture factory stub: https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/native/jni/src/suggest/policyimpl/gesture/gesture_suggest_policy_factory.cpp
- HeliBoard (closed gesture lib note, NLnet project): https://github.com/Helium314/HeliBoard and https://nlnet.nl/project/GestureTyping
- FUTO Swipe (models, licenses, MIT dataset): https://swipe.futo.tech/ and https://huggingface.co/datasets/futo-org/swipe.futo.org
- FUTO Keyboard: https://keyboard.futo.org/ and https://github.com/futo-org/android-keyboard
- Grammarly neural swipe on iOS: https://www.grammarly.com/blog/engineering/deep-learning-swipe-typing/
- iSwipe (old iOS shape-based keyboard): https://github.com/wyndwarrior/iSwipe

---

## 2. Word list and language data

### 2.1 Candidate sources and license compatibility

Legend: ✅ safe to bundle in a closed-source app (keep the notice) · ⚠️ ShareAlike or attribution
obligations, or a mixed license (needs a decision) · ❌ not for commercial bundling.

| Source | What | Size | License | Verdict | URL |
|---|---|---|---|---|---|
| **AOSP LatinIME `en_US_wordlist.combined`** | Unigram list with log-frequency `f` 0–255 and flags (`possibly_offensive`, `not_a_word`, shortcuts) | 160,715 words, 883 KB gz. 0 bigrams in this file. | Apache-2.0 (AOSP NOTICE) | ✅ | https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/dictionaries/ |
| AOSP `en_wordlist.combined` | Same, generic English | 165,544 words | Apache-2.0 | ✅ | same |
| **SCOWL** (Kevin Atkinson) | Spelling word lists in size tiers 10–95 (a frequency-ish tiering, no counts). Variants US/UK/CA/AU. Base for Hunspell en_US. | 35k (size 35) to 650k+ (size 95) | Permissive MIT-like notice ("Permission to use, copy, modify, distribute and sell…") plus component notices | ✅ (include Copyright file) | http://wordlist.aspell.net/ · https://github.com/en-wl/wordlist |
| 12dicts (Alan Beale) | Curated lists, no counts | ~20–75k | Public domain | ✅ | http://wordlist.aspell.net/12dicts/ |
| **Leipzig Corpora Collection** (English news/web/wiki sentence corpora; ready-made word and co-occurrence frequency files) | Raw material for unigram, bigram and trigram counts | 10k–10M sentences per corpus | Terms of usage: downloadable text corpora are **CC BY 4.0**. The site-wide text also mentions CC BY-NC for other data. | ⚠️ attribution required; confirm the corpus page says CC BY. HeliBoard's "experimental" English dicts are built from these under CC BY 4.0. | https://wortschatz.uni-leipzig.de/en/download · https://wortschatz.uni-leipzig.de/en/usage |
| HeliBoard `aosp-dictionaries` `main_en_us__experimental` | Compiled dict with next-word data | 279,960 words | Source lists CC BY 4.0 (Leipzig) | ⚠️ attribution | https://codeberg.org/Helium314/aosp-dictionaries |
| Google Books Ngram (v2/v3) | 1–5-grams with counts | Huge (hundreds of GB raw) | CC BY 3.0 (per Google and AWS Open Data registry) | ⚠️ attribution. Book register, so formal and old-fashioned for chat. | https://books.google.com/ngrams/info · https://registry.opendata.aws/google-ngrams/ |
| wordfreq (Robyn Speer) | Excellent multi-source unigram frequencies | ~300k+ words per language | Code Apache-2.0, **data CC BY-SA 4.0**. Project sunset (frozen 2024). | ⚠️ ShareAlike would apply to our derived frequency file | https://github.com/rspeer/wordfreq |
| Hermit Dave FrequencyWords | OpenSubtitles 2016/2018 unigram counts (conversational) | 50k / full lists | Code MIT, **content CC BY-SA 4.0** | ⚠️ ShareAlike; OpenSubtitles provenance is murky | https://github.com/hermitdave/FrequencyWords |
| google-10000-english | Top 10k from Google Web 1T | 10k | Its own LICENSE says LDC license and does *not* recommend commercial use | ❌ | https://github.com/first20hours/google-10000-english |
| Norvig `count_1w.txt` / `count_2w.txt` | 333k unigrams / 286k bigrams from Web 1T | 5 MB / 5 MB | Derived from LDC Web 1T (LDC license) | ❌ for bundling | https://norvig.com/ngrams/ |
| SUBTLEX-US, COCA | High-quality frequencies | — | Research or commercial licenses | ❌ | — |
| dwyl/english-words | 466k words, no frequencies, very noisy | — | Unlicense | ✅ but low quality | https://github.com/dwyl/english-words |

### 2.2 Bigram and trigram data for next-word prediction and multi-word autocorrect

None of the permissive *ready-made* English lists ship bigrams. The AOSP en_US file has zero.
Options, in order of preference:

1. **Count our own from Leipzig English corpora (CC BY 4.0).** Use a mix of `eng_news`,
   `eng-com_web` and `eng_wikipedia`, 1M–10M sentences each.
   - Tokenise and lowercase. Keep the true-case form separately.
   - Restrict to our vocabulary and map OOV to `<unk>`.
   - Prune bigrams with count < 3.
   - Store Kneser-Ney or stupid-backoff scores.
   - Expect about 1–3M bigrams and about 0.5–1M trigrams after pruning for a 60k vocabulary.
2. Google Books Ngram 2-grams and 3-grams (CC BY 3.0): very large, older and formal register.
   Good as a secondary mix-in, not alone.
3. HeliBoard experimental en_US dict (CC BY 4.0): contains "next-word data" in the AOSP binary
   format. We would need to parse AOSP's v4 dict format; not worth it when (1) is a 100-line
   script.

Messaging register matters: news and Wikipedia under-represent "lol", "u", "gonna". Patch with a
small hand-curated list of chat phrases and let the **user-adaptive layer** do the rest. Learn
bigrams from what the user actually commits, stored locally.

### 2.3 Binary format and memory strategy

The key iOS fact is that **jetsam limits count *dirty* memory (phys_footprint), not clean
file-backed pages** (WWDC 2018 "iOS Memory Deep Dive"). A read-only dictionary that is mmap'd with
`Data(contentsOf:options: .alwaysMapped)` and read through `withUnsafeBytes` costs almost nothing
against the extension limit. Decoding the same data into `[String]` or `Set<String>` costs several
MB of dirty heap and hundreds of ms at keyboard launch. The current `TextPredictionEngine` keeps
`Set<String>` word sets; those should migrate.

Proposed single-file format `en_US.kbdict`, built offline by a script in `scripts/`:

```
Header      magic, version, counts, section offsets, vocab size V (≤ 65,535 → UInt16 ids)
Strings     lowercase UTF-8 words, sorted, NUL-separated     (~0.6 MB for 60k)
Offsets     UInt32[V] into Strings                            (240 KB)
Display     sparse table wordId → cased form ("iPhone", "I", "NASA")
Unigram     UInt8[V] quantised log10 prob (AOSP-style 0–255)  (60 KB)
Flags       UInt8[V] offensive / not-a-word / proper-noun     (60 KB)
Trie        flat node array, children contiguous & sorted:
              { firstChild:UInt32, char:UInt8, maxSubtreeFreq:UInt8, wordId:UInt16 }  ≈ 150k nodes × 8 B ≈ 1.2 MB
Bigram      UInt32[V+1] row offsets  +  rows of (nextId:UInt16, logp:UInt8) sorted by nextId
              ~2M × 3 B ≈ 6 MB  (binary-search lookups)
TopNext     per word: top-3 successor ids for zero-letter predictions (V × 6 B = 360 KB)
Trigram     open-addressing hash (w1,w2) → small sorted list (nextId, logp); prune to ~500k ≈ 3 MB
Templates   (optional) per (firstKey,lastKey) bucket: (wordId, idealLength:Float16) sorted by length
              V × 4 B = 240 KB
```

Notes on the format:

- **`maxSubtreeFreq` on trie nodes** gives best-first top-k completions without scanning subtrees,
  the trick AOSP's PtNode "probability" field enables. Completions for "s" stop being a 10,000-word
  problem.
- A DAWG or LOUDS would shrink the trie about 4x, but at 60k words the 1.2 MB flat trie is simpler
  and fast. Its pages are clean and shared.
- Expected totals:
  - Bundle: about 8–11 MB uncompressed. The App Store applies its own compression to the IPA.
  - Resident dirty memory: under 1 MB.
  - Load: about 1 ms (just `mmap`).
- **User layer:** a small mutable store in the extension's container, such as a binary log or
  SQLite. It holds learned words, user bigrams, and "never autocorrect" words, and is merged at
  query time. With Full Access (we already set `RequestsOpenAccess`), it can live in the App Group
  so the containing app can show and edit it.

### Recommendation for us (language data)

Vocabulary:

- Take **AOSP `en_US_wordlist.combined` (Apache-2.0)** as the base, with its log frequencies and
  offensive flags.
- Filter against **SCOWL size ≤ 70 (permissive)** to drop junk, and cap at the top **~60k words**,
  which fits UInt16 ids.
- Keep AOSP `f` values as the unigram prior.

Context models:

- Compute bigrams and trigrams ourselves from **Leipzig English corpora (CC BY 4.0)** with
  stupid-backoff scores.
- Add the attribution line "Contains data from the Leipzig Corpora Collection, CC BY 4.0" in
  Settings → About.
- Avoid wordfreq and Hermit Dave unless we accept CC BY-SA on the derived data file.
- Never bundle Google-10000 or Norvig (LDC).

Packaging:

- Ship everything as one mmap'd binary file, accessed with unsafe pointers.
- No Swift `String`/`Set` materialisation of the lexicon.

---

## 3. Multi-word and sentence-level autocorrect without a large LM

### 3.1 Model: noisy channel over a short window

Pick the word sequence that maximises

```
P(w₁..wₙ | touches) ∝ Π P(touchesᵢ | wᵢ)  ·  Π P(wᵢ | wᵢ₋₂, wᵢ₋₁)
                         spatial/error model     n-gram LM (backoff)
```

**Spatial/error model (per word).** We already have raw touch coordinates per keystroke, so use
them; never reduce taps to letters first.

- Match: `−ln N(touch; keyCentre, σ ≈ 0.4–0.5 key)`. Gboard's FST paper uses Gaussians per key;
  AOSP adds explicit edit costs.
- Edit costs from AOSP `scoring_params.cpp` (Apache-2.0) are good starting values. They are
  normalised costs, roughly `−log` units, where lower is better:

| Cost | Value |
|---|---|
| `PROXIMITY_COST` | 0.0694 |
| `FIRST_PROXIMITY_COST` | 0.07788 |
| `SUBSTITUTION_COST` | 0.3806 |
| `OMISSION_COST` | 0.467 (same char 0.345, first char 0.5256) |
| `INSERTION_COST` | 0.7248 (same char 0.5508, proximity char 0.674, first char 0.639) |
| `TRANSPOSITION_COST` | 0.5608 |
| `SPACE_SUBSTITUTION_COST` | 0.33 |
| `SPACE_OMISSION_COST` | 0.1 |
| `COST_FIRST_COMPLETION` | 0.4836 |
| `COST_COMPLETION` | 0.00624 |
| `DISTANCE_WEIGHT_LANGUAGE` | 1.1214 |
| `HAS_MULTI_WORD_TERMINAL_COST` | 0.3482 |
| Exact/perfect match promotion | 1.1 |
| Case error | 0.01 |
| Accent error | 0.02 |
| `AUTOCORRECT_OUTPUT_THRESHOLD` | 1.0 |
| Beam (`MAX_CACHE_DIC_NODE_SIZE`) | 170 (310 for single point) |

**Candidate generation per word:** beam search over the lexicon trie, consuming one touch per
step, with operations match, proximity, omission, insertion and transposition. This is what AOSP's
DicNode traversal does.

- Make it **incremental**: keep the beam (≤ 170 nodes) from the previous keystroke and extend it by
  one touch instead of restarting. Per keystroke that is about 170 × (≈ 3–6 children) node
  expansions, about 0.1–0.3 ms.
- An alternative is SymSpell (MIT). It is fast but needs a large deletes index for edit distance 2,
  and it ignores geometry, so it is worse for us.

### 3.2 Window and beam over the last 2–4 words

- Keep a small **lattice** for the last 3 words. Each slot stores:
  - the raw touches,
  - what we actually inserted,
  - the top-k = 4 candidates with spatial costs,
  - a `locked` flag: the user picked from the bar, reverted, or the cursor moved away.
- On each word boundary (space or punctuation), run **Viterbi over the k³ = 64 paths** with the
  trigram/bigram LM. This is microseconds.
- **Retroactive fix:** if the best path changes an *unlocked* earlier word by a margin greater than
  a threshold (start with Δlog ≥ 2.0, about 7x more likely), rewrite it. Examples:
  - "I want to by a car" → "buy", once "a car" makes "buy a" ≫ "by a".
  - "tye cat" → "the cat". "tye" may survive at space time when it is in the user dictionary; then
    P(cat | the) settles it.

How to apply a retroactive fix:

1. Verify `textDocumentProxy.documentContextBeforeInput` ends with exactly the text we expect, the
   last n words we inserted. Hosts can change text under us; never edit blind.
2. `deleteBackward()` × (characters since the start of the target word).
3. `insertText(corrected + rest)`.
4. Record the original in an undo record.
5. Only fix the previous 1–2 words. Never cross a sentence end or newline.

**Space repair** (AOSP and Gboard treat space as just another key in the decoder):

- **Missed space** ("thecat"): if the token is not in the lexicon and is ≥ 5 chars, try every split
  point where both halves are top-30k words. Score `P(w1)·P(w2|w1)` plus `SPACE_OMISSION_COST`
  0.1. The Gboard FST makes the inter-word space transition optional.
- **Space substitution** ("thisnis" → "this is"): touches on c v b n m in the *lower third* of the
  key are plausible spaces. Add a split hypothesis with `SPACE_SUBSTITUTION_COST` 0.33.
- **Extra space** ("th e"): if the previous token is a non-word or low-probability and
  `prev+current` is a good word, propose merging. Retroactively merge only when both pieces are
  non-words; otherwise only suggest.

### 3.3 Autocorrect decision rules (when to replace)

On a commit key (space, punctuation, return), replace the typed literal with the best candidate
only if all of these hold:

1. The literal is not a lexicon or user word, **or** its score is far worse than the best (the
   AOSP-style threshold).
2. The best candidate's normalised confidence exceeds the threshold.
3. The literal is not protected: it was reverted before, starts with a digit, contains internal
   capitals (camelCase, as our engine already does), or the field is a URL/email/username keyboard
   type.
4. The previous action was not "user deleted an autocorrection".

### 3.4 How iOS presents it, and what we can do as a third-party keyboard

**Apple's keyboard (iOS 17+):**

- After autocorrect, the corrected word is **temporarily underlined in light blue**. Tapping it
  shows the original word plus alternatives, to revert.
- The suggestion bar shows the literal in quotes ("tye") as the "keep what I typed" option before
  commit.
- Reverted words stop being corrected.

**A custom keyboard cannot draw in the host's text view**, so we cannot draw that underline. The
practical equivalents:

1. **Revert chip:** for about 5 s after an autocorrect (or until the next word), the bar's left
   slot shows `"tye"` with a revert affordance.
2. **Backspace-to-revert** (Gboard/SwiftKey behaviour): the first backspace immediately after an
   autocorrect restores the literal instead of deleting a character. Then learn the literal so it
   is not corrected again.
3. `setMarkedText(_:selectedRange:)` on `UITextDocumentProxy` *does* make many hosts render an
   underline, but marked text has IME semantics. Some hosts (web views, Electron and Flutter apps)
   mishandle it, and it interferes with cursor moves. Use it, if at all, only for the in-progress
   word, behind a flag.

### 3.5 Keeping it under ~5 ms per keystroke

- **Never do dictionary work in `touchesBegan`.** Key visuals update on touch-down; text insertion
  happens on touch-up (the current design).
- Run the decoder on a dedicated **serial background queue**. On each keystroke enqueue the new
  touch and cancel or coalesce stale work. The main thread only applies the latest result to the
  bar.
- **Speculative commit:** keep the best correction for the current word always computed, so that
  when space arrives the main thread reads it with no search. If it is stale (very fast typing),
  run a bounded synchronous search with a beam of 32 and ≤ 2 ms, or skip correcting that word.
- Budget per keystroke, background thread:
  - beam extension 0.1–0.3 ms
  - LM lookups (binary search in mmap'd rows) 0.05 ms
  - completions via `maxSubtreeFreq` best-first 0.1 ms
  - window Viterbi 0.01 ms
  - **Total < 1 ms typical, < 5 ms worst case.**
- No `String` allocations in inner loops. Work on UInt8 letter codes and word ids, and convert to
  `String` only for the final ≤ 3 suggestions.

### 3.6 What `UITextChecker` can and cannot do

**Can:**

- `rangeOfMisspelledWord(in:range:startingAt:wrap:language:)` for validity checks.
- `guesses(forWordRange:in:language:)`: corrections ordered "more probable first".
- `completions(forPartialWordRange:in:language:)`: prefix completions ordered by likelihood.
- `learnWord` / `unlearnWord` / `hasLearnedWord`, and `ignoreWord`.
- `availableLanguages`.
- It works in keyboard extensions without Full Access.
- `UIInputViewController.requestSupplementaryLexicon` adds the user's text replacements and contact
  names through `UILexicon`.

**Cannot:**

- No probabilities or frequencies are exposed; you only get an order.
- No context: no bigram or next-word prediction.
- No spatial or touch-geometry model: guesses are edit-distance-ish and keyboard-agnostic.
- No multi-word or space repair.
- No control over the lexicon.
- Latency is unpredictable. Our own engine notes it is IPC-backed, and `completions` returns
  10,000+ words for a 1-letter prefix, which is why `TextPredictionEngine` already wraps it in
  background workers and caches.
- There is no public API to Apple's own keyboard language model or its transformer autocorrect.
- (Unverified: the iOS 26 Foundation Models framework could do on-demand sentence proofreading, but
  its latency of hundreds of ms and its availability inside keyboard extensions make it unsuitable
  per keystroke. Treat it as a possible "fix this sentence" button only.)

### Recommendation for us (autocorrect)

Move from "UITextChecker + heuristics" to our own noisy-channel decoder:

- The §2 mmap'd lexicon and n-grams.
- An incremental trie beam (≤ 170 nodes) with touch-coordinate Gaussian costs and AOSP's edit-cost
  table as initial weights.
- A 3-word lattice with trigram Viterbi for retroactive fixes, applied only to unlocked words after
  verifying `documentContextBeforeInput`.
- Missed-space, space-substitution and extra-space hypotheses.

Keep `UITextChecker` only as a secondary validity oracle for words outside our 60k vocabulary, and
`UILexicon` for user shortcuts and names.

Presentation:

- Revert chip in the bar plus backspace-to-revert.
- Learn reverted literals.
- No marked-text underline by default.

Everything off-main with a speculative best-correction cache, so a space press costs about 0 ms on
the main thread.

### Sources (autocorrect)

- AOSP typing scoring params: https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/native/jni/src/suggest/policyimpl/typing/scoring_params.cpp
- Ouyang et al. FST decoding (space-optional transitions, spatial Gaussians): https://arxiv.org/abs/1704.03987
- Gboard blog (joint spatial + lexicon + LM beam search, optional space arcs): https://research.google/blog/the-machine-intelligence-behind-gboard/
- SymSpell (MIT): https://github.com/wolfgarbe/SymSpell
- iOS 17 autocorrect UI (underline, tap to revert): https://www.macrumors.com/guide/ios-17-keyboard/ and https://www.macstories.net/stories/ios-and-ipados-17-the-macstories-review/9/
- UITextChecker: https://developer.apple.com/documentation/uikit/uitextchecker
- UILexicon / supplementary lexicon: https://developer.apple.com/documentation/uikit/uiinputviewcontroller/requestsupplementarylexicon(completion:)
- UITextDocumentProxy (`setMarkedText`, `documentContextBeforeInput`): https://developer.apple.com/documentation/uikit/uitextdocumentproxy

---

## 4. Emoji keyboard

### 4.1 Data sources

| Source | Gives us | License | Notes | URL |
|---|---|---|---|---|
| **Unicode `emoji-test.txt`** | Canonical list, **group/subgroup and ordering**, qualification status, the version each emoji was introduced (`E15.0`), all skin-tone variants | Unicode License v3 (permissive, keep the notice) | Current file is Emoji 18.0: 3,963 fully-qualified sequences including tone variants | https://unicode.org/Public/emoji/latest/emoji-test.txt · https://www.unicode.org/license.txt |
| **CLDR annotations** | Short names and **search keywords** per locale | Unicode License v3 | `common/annotations/en.xml` + `annotationsDerived/en.xml` | https://github.com/unicode-org/cldr/tree/main/common/annotations |
| **emojibase / emojibase-data** | Pre-joined JSON: label, tags/keywords (from CLDR), group, subgroup, order, version, **`skins` arrays** (including multi-person tone combos), shortcodes | MIT (data derived from Unicode/CLDR, so also keep the Unicode notice) | `emojibase-data@18.0.0` `en/data.json` is 786 KB with 1,958 base emoji; `compact.json` is 574 KB | https://github.com/milesj/emojibase · https://emojibase.dev |
| gemoji (GitHub) | emoji, description, category, aliases, tags, `unicode_version`, **`ios_version`**, `skin_tones` flag | MIT | **Stale:** latest entries are Unicode 15.0 / iOS 16.4 (1,870 entries), so it misses Emoji 15.1, 16.0 and 17.0 | https://github.com/github/gemoji |
| unicode-emoji-json (muan) | Simple grouped JSON + keywords | MIT | Smaller alternative to emojibase | https://github.com/muan/unicode-emoji-json |

Apple's category layout differs from Unicode groups:

- Apple merges *Smileys & Emotion* + *People & Body* into **Smileys & People**.
- The remaining tabs are Animals & Nature, Food & Drink, Activity, Travel & Places, Objects,
  Symbols and Flags.
- Within each group, follow `emoji-test.txt` order, which is CLDR order and what Apple largely
  follows.
- Hide `component` entries and the bare skin-tone and hair-component code points.

### 4.2 Which emoji can this iOS version render?

**Primary method: a static version table**, decided at launch from
`ProcessInfo.processInfo.operatingSystemVersion`. Filter out any emoji whose `E` version exceeds
the maximum.

| iOS | Max Emoji version |
|---|---|
| 14.2 | 13.0 |
| 14.5 | 13.1 |
| 15.4 | 14.0 |
| 16.4 | 15.0 |
| 17.4 | 15.1 |
| 18.4 | 16.0 |
| 26.4 (released 2026-03-24) | 17.0 (163 new) |

Emoji 18.0 is in `emoji-test.txt` but not yet on any shipping iOS, so it must be filtered.

**Safety net (optional, run once per OS version and cache the result):** a CoreText probe for
sequences of the newest one or two versions only.

```
font = CTFontCreateWithName("AppleColorEmoji", 32)
line = CTLineCreateWithAttributedString(emoji with font)
ok   = all runs use AppleColorEmoji font
       && total glyph count == 1          // unsupported ZWJ/flag/keycap sequences split into ≥2 glyphs
       && glyph != 0                      // 0 = .notdef / tofu
```

Probing all 3,963 sequences costs tens of ms and spikes the CoreText cache, so do not probe
everything in the extension.

### 4.3 Rendering a large grid cheaply in an extension

Memory arithmetic:

- One emoji bitmap at 32 pt @3x is 96×96×4 B ≈ **36 KB**.
- Rendering or caching all ~1,900 base emoji is about **70 MB**, an instant jetsam kill in a
  keyboard.
- A `UIStackView` or eager SwiftUI `LazyVGrid` that realises everything is the classic crash.
- The visible grid on iPhone is about 8 columns × 5 rows = 40 cells, about 1.5 MB. With prefetch
  and overscan (about 3 screens) that is about 4–6 MB. Comfortable.

**UILabel cells vs cached images:**

- `UILabel` per cell works. Each label owns a backing store about the same size, and setting
  `text` on reuse makes CoreText rasterise the sbix PNG glyph *on the main thread*. The first draw
  of an emoji costs about 0.1–0.5 ms, enough to drop frames at 120 Hz while flinging through
  categories.
- **Better:** a cell holding a plain `CALayer` whose `contents` is a `CGImage` from a shared
  `NSCache`. Rasterise off-main on a serial utility queue with `UIGraphicsImageRenderer`:
  - `format.scale = screen scale`
  - `format.preferredRange = .standard`, which avoids extended-range 16-bit buffers that double
    memory
  - Fill images from `UICollectionViewDataSourcePrefetching`.
  - Show an empty cell for the 1–2 frames before the image lands.
- Cache limits: `countLimit ≈ 300`, `totalCostLimit ≈ 12 MB` (cost = bytes). Purge on
  `didReceiveMemoryWarning` and when the emoji panel closes.
- Use `UICollectionView` with a compositional layout:
  - One horizontally scrolling, section-per-category grid, as on iOS.
  - Fixed item size, no self-sizing.
  - The category bar jumps with `scrollToItem` (no animation for far jumps).
- Log `os_proc_available_memory()` in debug builds while flinging to confirm headroom.

### 4.4 Recents and frequently used

iOS shows a **Frequently Used** section first. Implementation:

- Keep ≤ 30 entries as `(emoji, score, lastUsed)`.
- On use: `score = score·0.9^(days since lastUsed) + 1`. Sort by score.
- Store as a tiny Codable array in the extension's `UserDefaults`, or in the App Group suite when
  Full Access is granted so the app can sync or clear it. Write with a small debounce.
- Seed with a sensible default set (😂 ❤️ 👍 😭 🙏 …) so the first page is not empty.
- Store the **fully-qualified string including the chosen tone**.

### 4.5 Skin tones

iOS behaviour:

- Long-press about 0.3–0.4 s on an emoji that has tone variants (emojibase `skins`, gemoji
  `skin_tones: true`; 305 base emoji in gemoji) to show a callout with the **default yellow plus 5
  Fitzpatrick tones**.
- Slide to choose and release to insert.
- **iOS remembers the chosen tone per emoji**; the grid then shows that variant.
- Multi-person emoji (🤝, 🧑‍🤝‍🧑, 💏, 💑, available since iOS 14.5) get a **two-step / 2-axis picker**,
  one tone per person.
- Gboard additionally offers a global default tone setting.

**Implementation:** `[baseHex: toneIndex]` (or a tone pair) in the same defaults store. The callout
reuses the key-popup machinery (pre-rendered background, see §5). Insert the exact fully-qualified
sequence from emojibase so we never build invalid ZWJ strings.

### 4.6 Search and suggestions

- Build a keyword index offline from emojibase tags (CLDR): sorted keyword → [emoji id], about
  15k entries and < 200 KB, mmap'd or loaded on demand.
- Prefix-match with binary search.
- An in-keyboard search field must use a **local text buffer**: our own keys type into it instead
  of the host's `textDocumentProxy`, because a keyboard extension cannot summon another keyboard.
- The same index powers emoji suggestions in the prediction bar ("pizza" → 🍕) as Apple does.

### Recommendation for us (emoji)

Data:

- Generate an `emoji.bin` (or compact JSON) at build time from **emojibase-data (MIT) +
  `emoji-test.txt` (Unicode License)**, containing order, Apple-style category, version, skins and
  CLDR keywords.
- Add the Unicode notice to the acknowledgements.
- Filter by a **static iOS→Emoji-version table**; a cached CoreText probe of the newest version is
  only an optional safety net.

Rendering:

- `UICollectionView` (horizontal, section-per-category) with **`CALayer` cells showing
  off-main-rendered `CGImage`s** from an `NSCache` capped at about 12 MB, plus prefetching and
  standard-range renderer formats.
- Never realise the full set.

State and behaviour:

- Frequently Used with exponential decay (≤ 30 items) and per-emoji remembered skin tone.
- Long-press tone callout, two-step for multi-person emoji.
- Keyword search through a local buffer, and emoji suggestions in the bar.

### Sources (emoji)

- emoji-test.txt: https://unicode.org/Public/emoji/latest/emoji-test.txt
- Unicode License v3 / terms: https://www.unicode.org/license.txt · https://www.unicode.org/terms_of_use.html
- CLDR annotations: https://github.com/unicode-org/cldr/tree/main/common/annotations
- emojibase (MIT): https://github.com/milesj/emojibase · data on npm: https://www.npmjs.com/package/emojibase-data
- gemoji (MIT): https://github.com/github/gemoji
- unicode-emoji-json (MIT): https://github.com/muan/unicode-emoji-json
- Emojipedia iOS version list: https://emojipedia.org/apple · iOS 18.4: https://emojipedia.org/apple/ios-18.4 · iOS 26.4: https://emojipedia.org/apple/ios-26.4
- Emojipedia on iOS skin-tone support: https://emojipedia.org/ios-emoji-support
- UIGraphicsImageRendererFormat.preferredRange: https://developer.apple.com/documentation/uikit/uigraphicsimagerendererformat/preferredrange
- os_proc_available_memory: https://developer.apple.com/documentation/os/3191911-os_proc_available_memory

---

## 5. Smoothness and key-press latency

### 5.1 Rendering techniques

- **One touch handler for the whole grid**, hit-testing by geometry rather than per-key views or
  `UIButton`s. We already do this in `NativeKeyboardGridView`.
- **UIView vs CALayer keys.** Every UIView is backed by a CALayer, so drawing cost is the same. The
  UIView overhead is in layout passes, hit-testing and the responder chain. With about 35 keys and
  a single touch handler, `KeycapView: UIView` is fine. What matters more:
  - Change pressed state by setting layer properties directly (`backgroundColor`,
    `contents`/`isHidden`) in one transaction. UIView-backed layers already suppress implicit
    animations outside animation blocks. For standalone `CALayer`s, wrap updates in
    `CATransaction.setDisableActions(true)`, or you get the default 0.25 s implicit fade.
  - **Always set `shadowPath`** (we do). A shadow without a path forces offscreen passes every
    frame.
  - Avoid `cornerRadius + masksToBounds` on many layers. Use `cornerCurve = .continuous` without
    masking, or bake the corners into the background image.
  - Avoid `layoutSubviews` work on a key press. Never change a constraint or `frame` to show a
    pressed state.
  - **Shift toggling:** swapping 26 `UILabel.text` values forces 26 CoreText re-renders. Pre-render
    upper- and lowercase glyph images once per size and appearance, and swap `layer.contents`
    (or keep two layers and toggle `isHidden`).
- **Pre-render the key popup.**
  - One reusable popup view.
  - Its balloon path and shadow are built once per key size.
  - Glyph images come from the same cache.
  - Showing it is position + `contents` + unhide, all in the same run-loop turn as `touchesBegan`.
- **Keep SwiftUI out of the hot path.** We already limit SwiftUI to the 44–56 pt accessory bar.
  Also make sure:
  - Prediction updates publish **at most once per keystroke**, from the main queue, with
    `Equatable` data so the bar diffs cheaply.
  - No `@Published` property that the bar observes changes on touch-down.
  - Long term, consider a UIKit suggestion bar too. It is cheap to build, and SwiftUI view-graph
    updates are the largest unpredictable cost left on main.
- **Text insertion:** `textDocumentProxy.insertText` is an IPC call to the host. Call it once per
  key on touch-up and never batch-read `documentContextBeforeInput` on every keystroke on main.
  Cache what we inserted.
- **Haptics and sound:** keep a `UIImpactFeedbackGenerator` alive and call `prepare()` on touch-down
  (haptics need Full Access in keyboard extensions). Use `UIDevice.current.playInputClick()` through
  `UIInputViewAudioFeedback` (we do).
- **120 Hz:** iPhone ProMotion caps Core Animation and `CADisplayLink` content at 60 Hz unless the
  bundle's Info.plist sets **`CADisableMinimumFrameDurationOnPhone = YES`**. Our
  `AereKeyboard/Info.plist` does not have it. Add it to the extension's plist (the extension
  is its own process and bundle) and verify with the display-link frame interval. Unverified for
  keyboard extensions specifically; measure.
- **Swipe trail:**
  - One `CAShapeLayer` (or `CAMetalLayer` later), updated from coalesced touches.
  - Path trimmed to the last ~100 points.
  - Fade per AOSP's 100 ms delay + 800 ms fade.
  - Never re-stroke an ever-growing path.
- **Touch delivery:** our window gesture-recognizer `delaysTouchesBegan/Ended` override (the
  dropped-taps fix) is the right move; edge keys are otherwise delayed by system gestures.

### 5.2 Measuring latency on device

1. **Input delivery delay:** in `touchesBegan`, log `CACurrentMediaTime() - touch.timestamp`. Both
   use the same mach-absolute clock base. This shows how long iOS held the touch. Our
   `TouchTelemetry` already captures arrival; add this delta to it.
2. **Handler to frame:**
   - Use `OSSignposter` intervals: `keyDown` from `touchesBegan` entry to the end of our layer
     updates.
   - Then register a one-shot `CADisplayLink` and log its `targetTimestamp`, which is when the
     frame containing the change will be shown.
   - Estimated touch-to-photon ≈ `targetTimestamp + ~1 refresh − touch.timestamp`.
   - At 120 Hz, aim for main-thread handler work < 2 ms and a visible change on the next vsync, so
     touch-to-photon is about 17–25 ms after digitiser latency.
3. **Instruments:** attach to the keyboard process with Xcode → Debug → Attach to Process →
   `AereKeyboard`. Use the *Animation Hitches* template, *Time Profiler* with signposts as
   Points of Interest, and *Allocations*/*VM Tracker* for dirty memory.
4. **Ground truth:** film taps with a 240 fps slow-motion camera (4.2 ms per frame) and count frames
   from finger contact to key highlight. Compare against Apple's keyboard in the same app. That is
   the bar users feel.
5. **Memory:** log `os_proc_available_memory()` alongside signposts during emoji flinging,
   dictation and swipe decoding. It reports headroom to the actual jetsam limit on the running
   device, which beats guessing between 48 and 70 MB.
6. **Regression tests:** `XCTOSSignpostMetric` with our custom signposts in a UI test that types a
   fixed sentence, with baselines per device.

### Recommendation for us (performance)

Keep the current architecture (single UIKit touch engine, SwiftUI only in the bar) and tighten
these:

1. Add `CADisableMinimumFrameDurationOnPhone` to the extension plist and verify 120 Hz.
2. Replace label-text swaps on shift and popup with pre-rendered glyph `contents`.
3. Batch all pressed-state changes in one disabled-actions transaction.
4. Publish predictions once per keystroke and move them toward a UIKit bar.
5. Migrate lexicon data to mmap so launch and memory stay flat.
6. Instrument with `OSSignposter`: touch-delivery delay (`CACurrentMediaTime − touch.timestamp`),
   handler duration and display-link `targetTimestamp`. Watch `os_proc_available_memory()`.
7. Validate against Apple's keyboard with 240 fps video.

Budget at 120 Hz:

- Main-thread work per key event ≤ 2 ms.
- No main-thread work at all for decoding or prediction.
- Emoji cache ≤ 12 MB.
- Total extension dirty footprint ≤ 35 MB, leaving headroom for dictation.

### Sources (performance)

- WWDC18 "iOS Memory Deep Dive" (dirty vs clean memory, footprint): https://developer.apple.com/videos/play/wwdc2018/416/
- Apple Tech Talk "Explore UI animation hitches and the render loop": https://developer.apple.com/videos/play/tech-talks/10855/
- Optimizing ProMotion refresh rates (`CADisableMinimumFrameDurationOnPhone`): https://developer.apple.com/documentation/quartzcore/optimizing-promotion-refresh-rates-for-iphone-13-pro-and-ipad-pro
- Coalesced touches: https://developer.apple.com/documentation/uikit/uievent/coalescedtouches(for:)
- OSSignposter: https://developer.apple.com/documentation/os/ossignposter
- CADisplayLink.targetTimestamp: https://developer.apple.com/documentation/quartzcore/cadisplaylink/targettimestamp
- XCTOSSignpostMetric: https://developer.apple.com/documentation/xctest/xctossignpostmetric
- Keyboard memory limit reports (48 MB in React Native docs; ~60 MiB measured by Grammarly; undocumented by Apple): https://reactnative.dev/docs/app-extensions · https://www.grammarly.com/blog/engineering/deep-learning-swipe-typing/ · https://developer.apple.com/forums/thread/743534
- AOSP gesture trail parameters (`config-common.xml`): https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/java/res/values/config-common.xml

---

## Summary of decisions

| Area | Decision |
|---|---|
| Swipe decoder | SHARK2 two-channel template matching. N = 64, σ_shape ≈ 0.11, σ_loc ≈ 0.5 key, `(first,last)` buckets sorted by ideal length, LM prior. About 1–3 ms per decode. Tune on the FUTO MIT dataset. |
| Swipe detection | Letter key, single touch, ≥ 1 kw at ≥ 0.10 pt/ms within 500 ms (about 3 kw right after a tap), ≥ 100 ms duration. |
| Lexicon | AOSP en_US (Apache-2.0) ∩ SCOWL ≤ 70, top ~60k, UInt16 ids. |
| N-grams | Self-computed from Leipzig (CC BY 4.0, attribute). Bigrams about 6 MB, pruned trigrams about 3 MB. |
| Storage | One mmap'd binary file; dirty footprint < 1 MB. |
| Autocorrect | Incremental trie beam with touch Gaussians + AOSP edit costs; 3-word trigram Viterbi for retroactive fixes; space repair. Revert chip + backspace-to-revert. Off-main, speculative. |
| Emoji | emojibase + emoji-test.txt. Static iOS→Emoji-version filter. `CALayer` cells with an off-main `CGImage` cache (≤ 12 MB). Decayed recents, per-emoji tone memory. |
| Perf | Add `CADisableMinimumFrameDurationOnPhone`, pre-rendered glyphs, signpost and `os_proc_available_memory` instrumentation, 240 fps validation. |
