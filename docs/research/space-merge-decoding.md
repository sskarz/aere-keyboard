# Space merge decoding: a letter read as a space inside a word

Wave 2, 24–25 Nov 2026, branch `perf2-spacemerge` from `main` @ cc60e59. Tuned on dev400 only (eval-protocol
rules 1–3); locked300 was never read.

The error: a thumb aimed at c, v, b, n or m lands on the space bar's top edge, or low on the key where the grid
gives the tap to space. One word then comes out as two: "about" → "a out", "five" → "fi e", "tickets" → "it kets",
"because of" → "be a use or". On the live benchmark (2026-11-24) this caused 21 error spans for Aere and 12 for
Apple, the same as before wave 1. Wave 1's space-aware decoding fixed the opposite case, a missed space or a letter
tapped instead of space ("thisbis" → "this is"). This is its inverse: a **merge** search.

---

## 0. Short answer

- **Built: a one-word reading across a space tap that may have been a letter.** This is
  `TextPredictionEngine.spaceMerge`, step 0 of `retroactiveCorrection`.
  - The grid now reports where each space tap landed among the letters. It uses the same `letterLogLikelihoods` that
    a letter tap reports.
  - If that tap was close to the bottom letter row, the next word boundary decodes the two pieces and the tap as
    **one token**: typed₁ + letter + typed₂.
  - Every piece keeps its own tap geometry, so "ml" + v + "ie" can still become "movie".
  - The best one-word reading replaces both words when it beats the pair on screen by 2 nats.
- **Retuned the grid's edge bands to match (§3).**
  - Mid-word, a wrong space can now be repaired at the next boundary. So the band of the space bar where taps still
    compete with the letters above narrows from 0.15 to 0.10 row pitch (`spaceEdgeBand`).
  - At a word start the band stays at 0.15 (`spaceEdgeBandUnrepaired`), because a double space is not repaired.
  - **Separately, the "." key's band goes from 0.15 to 0.10 (`periodEdgeBand`, its own commit 1e1f0af).** This is
    not the merge. It stops sentence-final periods coming out as "n" on dev400 ("laten" → "late."), and costs a few
    mid-word n taps read as "." The held-out set has no periods, so there it only shows the cost (§3).
- **Results, before → after:**

  | Set | WER | False corrections per 100 clean words | Word-split spans |
  |---|---|---|---|
  | dev400 | 9.50% → **8.78%** | 3.11 → **2.96** (175 / 5909) | 57 → **32** |
  | Held-out 130 | 6.12% → **5.66%** | 2.39 → **2.54** (41 / 1613) | 13 → **6** |

  - Without the period-band commit, held-out is 5.58% / 2.48 and dev400 is 8.93% / 3.10.
  - The held-out false-correction rate rises by 3 words:
    - 2 are earlier errors that now count, because their sentences come out with the right word count
      ("from" → "for" in "working for home", "Pleas");
    - 1 is the period band ("soon" → "so.").
  - Prediction is unchanged (§6).
- **Hot path.** The trie search for the merged token runs off main while the second word is typed
  (`prefetchSpaceMerge`, on the per-keystroke suggestion refresh). The space bar uses that result when its inputs
  match exactly, and otherwise runs the search itself, so the results are identical either way. A space tap far from
  the letters opens no merge and costs nothing extra. The merge decision takes 0.11 ms median (p95 0.46) when
  prefetched, and 1.72 ms (p95 2.15) when cold on main. The space tap's own medians didn't move (§6).
- **The offline judge reproduces this error fairly well.** On the held-out set it shows 13 of the 21 live
  word-split spans (12 of 21 sentence-plans). It shows 9 of the ~11 live spans that have a geometric cause. Most of
  what it misses is live-only damage with no geometric cause (§4).
- **Ideas 2 and 3.** Per-key Gaussians, LM-driven resizing and anchoring are already in the grid; only the edge band
  moved (§3). AOSP LatinIME has no inverse of its space substitution, so the merge is new relative to it (§5).

---

## 1. Where the split comes from

Two grid decisions in `NativeKeyboardGridView` can give a bottom-row letter tap to space:

1. **`resolveSpaceEdgeTap`.** A tap on the top band of the space bar (15% of a row pitch before this change) is
   weighed against the letters above it, using the word-end probability of the prefix. A tap below that band is
   always a space.
2. **`spaceBeatsLetters`**, called from `applyPrefixSeamBiasIfApplicable`. A tap more than 0.25 row pitch below a
   letter's centre on c–m, or in the gap under them, competes with space by Bayes:
   P(word ends) · P(tap | space) against P(word goes on) · Σ P(tap | letter). After "a", "be", "sat", "wat" or "ti"
   the word-end probability is high, so a low b or c becomes a space.

Both are good decisions on average. A missed space is worse, because it glues two words that the space-aware decoder
then has to split. What was missing was a way back when the space was wrong. Once a space committed, nothing looked
at it again except the old "th e" → "the" rule. That rule only fires when both pieces are non-words and their
*concatenation*, with no letter in between, is a word.

The live spans on the held-out 130 (3 seeds, 2026-11-24 run), sorted by cause:

| Cause | Spans | Examples |
|---|---|---|
| The grid gave a bottom-row letter to space | ~11 | "a out" ×3, "fi e", "it kets", "be a use or", "ml i", "sat her", "want he'd", "sale attic hill", "if i e" |
| The split search split a misspelled token wrongly | 2 | "allost" → "a post" |
| No geometric cause: a lost letter, or a space with no tap near it (live-only damage) | ~8 | "sh es", "city ffee", "like vs", "be ear", "suppos d", inserted words |

Apple's 12 are mostly of the first kind: "k ow", "s ow", "se s", "cu e", "me i g".

## 2. The merge reading

### 2.1 Data: where the space tap landed

1. All five places that commit a space now go through `NativeKeyboardGridView.commitSpace(startPoint:)`.
2. `commitSpace` calls `onSpaceTapGeometry` with `letterLogLikelihoods(at:)`. That is the normalised
   log-likelihoods of the letters near the tap, plus `" "`, the space bar's own likelihood on the same scale.
3. The controller forwards it to `KeyboardViewModel.recordSpaceTapGeometry`. It doesn't in privacy mode or in emoji
   search.
4. `handleSpaceTap` hands it to `TextPredictionEngine.noteSpaceTapAfterLastWord`, which stores it on the committed
   word that the space followed (`CommittedWord.spaceTap`). It is stored only if the tap opens a merge hypothesis.

The replay harness forwards space-tap geometry the same way; it already did this for letter taps. Its thumb model and
eval sets are unchanged.

### 2.2 Pricing the tap

`spaceAsLetter` prices a space tap read as a letter, in channel units:

0.20 + 0.35 × max(0, ll(space) − ll(best letter))

This mirrors how the decoder prices the opposite error, a letter tap read as space (`spaceTapBaseCost`,
`spaceTapSlope`), so both directions sit on one scale.

A tap that would cost more than 1.5 opens no merge. A space tapped well inside the bar never opens one, so on the
hot path nothing happens for it. For example, a space tap 0.2 row pitch below the bar's top edge costs about 0.9,
and one low on the letter's own keycap costs 0.2.

### 2.3 Searching the merged token

1. `spaceMergeKey` builds the token typed₁ + best letter + typed₂.
2. Its taps are taps₁ + [the space tap's letters] + taps₂, used only when both pieces have their taps.
3. `AutocorrectDecoder.corrections` searches it like any typed word. The budget is the one-word length gate minus
   the tap's price.

The tap geometry in the slot lets the search pick a neighbouring letter, such as a tap between v and b, at the usual
substitution price.

### 2.4 Deciding

The pair on screen is scored the way the joint decision scores pairs:
- the channel cost, as nats;
- −ln P(w₁ | ctx) and −ln P(w₂ | ctx, w₁);
- the flat out-of-vocabulary cost for a non-word;
- whichever is better for w₂: its own decision or its literal.

The merged reading scores (channel + tap price) / λ − ln P(word | ctx). The words merge when the pair is worse by at
least `spaceMergeMarginNats` (2 nats). Each guard below was added after a dev400 regression:

- **No shortfall.** The merged word must be at least as long as typed₁ + 1 + typed₂. Without this guard, "room b on"
  became "room on": the search dropped "b" and the slot. And "a cT" (meant "a cat") became "act".
- **At most 1.3 channel units of its own edits.** Readings that need more editing are guesses: "cLl her" → "cliche",
  "Did ousee" → "discourse", "l night" → "blight".
- **Protected words stay.** A kept, learned or contact word, or a capitalised current word, is never merged.

The fix goes through the existing retroactive path, so Backspace or the revert chip restores what was typed
("a out").

### 2.5 Tuning on dev400

All runs use realistic live mode, seeds 23–25, with the neural predictor on.

| Config | WER % | False corrections per 100 clean words | Note |
|---|---|---|---|
| Baseline (merge off) | 9.50 | 3.11 | 179 / 5751 |
| Merge, tap cap 1.0, no guards | 9.19 | 3.20 | False merges: "room", "Beverly", "cliche", "blight", "act" |
| Tap cap 1.5, no guards | 9.07 | 3.16 | |
| + length and channel guards | 9.03 | 3.09 | 32 sentences better, 4 worse (all 4 are touch-model drift, §2.6) |
| + real-word margin 4 → 2 | 8.97 | 3.11 | Adds "a other" → "another" and "a out your" → "about your"; 0 worse |
| Channel cap 1.0 / 1.6 | 9.03 / 9.02 | 3.09 / 3.09 | |
| Shortfall 1 | 9.06 | 3.16 | |
| Tap cap 2.0 | 9.03 | 3.09 | No tap costs more than 1.5 |
| Tap slope 0.30 / 0.45 | 8.97 / 9.11 | 3.11 / 3.12 | |
| Tap base 0.4 | 9.11 | 3.12 | |
| Merge margin 0 / 1 / 4 | 8.97 / 9.03 / 9.03 | | Accepted merges win by 10–40 nats |
| + space edge band 0.15 → 0.10, everywhere | 8.84 | 2.98 | §3 |
| … only mid-word on the space bar (word start and "." keep 0.15) | 8.93 | 3.10 | §3 |
| **… and the "." band 0.10 (shipped)** | **8.78** | **2.96** | §3 |

The false-correction count rises slightly (179 → 176–183 across configs) while the rate falls. That is because only
sentences that come out with the right word count contribute clean words. Merging split words adds such sentences:
5751 → about 5900 clean words.

### 2.6 Noise from the touch model

The replay learns touch offsets as it types, as the keyboard does. So a merge that changes which words "stood" moves
later taps slightly. Four sentences got worse with no merge in them: "bring" → "being", "here" → "jere",
"yours" → "your", "office e," → "office,". That is this drift, not the merges.

## 3. Idea 2: the touch model at the space / bottom-row boundary

**How the grid hit-tests the space edge today:**
- A tap inside the bar's top band (`spaceEdgeBand`) goes to `resolveSpaceEdgeTap`. It weighs the letters' Gaussian
  mass with the next-letter prior against the space bar's Gaussian and the word-end probability. The word-end
  probability has a floor that depends on the prefix length.
- A tap on the lower part of a bottom-row key goes to `spaceBeatsLetters`.
- Both use the learned per-key offsets (`learnedCenter`, "Learn How I Type").
- The central zone of every key is never overridden.

That central zone is the anchoring of Gunawardana, Paek & Meek (2010): LM-driven key-target resizing must leave every
key reliably typeable. The space-vs-letter score is the source-channel decision of Goodman et al. (2002). So both
papers' ideas were already in the grid. What it lacked was a second look once the next word shows which reading was
right, and the merge adds that.

**What changed in the grid.** With the merge on, a wrong space is cheaper than before, so the grid should lean
slightly more to space. Sweeping the grid's space constants with the merge on (dev400):

| Knob | WER % | False corrections per 100 clean words |
|---|---|---|
| Merge alone (all defaults) | 8.97 | 3.11 |
| `spaceLetterBiasNats` −0.5 / +0.5 | 9.07 / 9.00 | 3.20 / 3.09 |
| `spaceCompeteMinDy` 0.15 / 0.35 | 8.97 / 8.97 | 3.11 / 3.11 |
| `spaceSigmaY` 0.27 / 0.34 | 9.01 / 8.96 | 3.14 / 3.12 |
| `spaceEdgeBand` 0 / 0.04 / 0.06 / 0.08 / 0.09 | 8.97 / 8.99 / 8.94 / 8.90 / 8.87 | 3.10 / 3.00 / 2.98 / 2.98 / 2.98 |
| **`spaceEdgeBand` 0.10** | **8.84** | **2.98** |
| `spaceEdgeBand` 0.12 / 0.25 | 8.91 / 9.29 | 3.02 / 3.14 |
| `spaceEdgeBand` 0.10 + `spaceEdgeFloorLong` 0.6 | 8.79 | 2.99 | not taken: 5 words, within noise |
| `spaceEdgeBand` 0.08, merge **off** | 9.44 | 3.02 | the band helps much less without the merge |

In the rows above, one band covered three places: the space bar mid-word, the space bar at a word start, and the "."
key's top edge (`resolveSpaceEdgeTap` with `periodEdgeEndScale`). All of 0.06–0.12 beat 0.15.

The held-out sanity check (not used to tune) showed two kinds of cost:
- double spaces at a word start ("I  an" for "I can"), which the merge can't repair;
- n taps read as "." ("so." for "soon").

So I split the band in three and measured each on dev400:

| Space bar mid-word | Space bar at word start | "." key | WER % | False corrections per 100 clean words |
|---|---|---|---|---|
| 0.15 | 0.15 | 0.15 | 8.97 | 3.11 |
| 0.10 | 0.15 | 0.15 | 8.93 | 3.10 |
| 0.10 | 0.10 | 0.15 | 9.01 | 3.12 |
| **0.10** | **0.15** | **0.10** | **8.78** | **2.96** |
| 0.10 | 0.10 | 0.10 | 8.85 | 2.98 |

**Shipped:** 0.10 mid-word, 0.15 at a word start, 0.10 on ".".

Most of the uniform band's gain on dev400 came from the "." key. That band's effects:
- It helped about 20 sentences whose final period landed on the key's top edge and came out as "n":
  "laten", "againn", "morningn".
- It hurt about 10 where a mid-word n became "." ("bib.d", "I. The", ".ew").

The live benchmark's set has no punctuation, so held-out only sees that change's cost: WER 5.58 → 5.66, one more false
correction. The "." change is its own commit (1e1f0af) so the lead can keep or drop it on its own. It is not part of
the merge.

## 4. How much of this the offline judge reproduces

I compared the judge's records with the live records, sentence-plan by sentence-plan, on the held-out 130 with seeds
23–25. The alignment is `benchmarks/error_kinds.py`'s.

| | Offline (baseline) | Live (2026-11-24) |
|---|---|---|
| Word-split spans | 13 | 21 |
| Sentence-plans with a split | 13 | 21 |
| … with a split both offline and live | 12 | 12 |
| … live only | | 9 |
| … offline only | 1 | |

The 12 shared splits are the same outputs word for word: "a out", "be a use or", "ml i", "sat her", "want he'd",
"sale attic hill", "work g fr", "of i d", "if i e", "a post", "umber a out".

Of the 9 live-only splits, 7 have no geometric cause: the raw keys are right, and the error is a lost letter or a
space nowhere near a tap ("sh es", "city ffee", "like vs", "be ear", "suppos d", and two inserted words). That fits
the XCUITest tap loss the eval protocol describes.

The other two are real bottom-row cases that the replay doesn't reproduce:
- "five" → "fi e" (s24-006);
- "tickets" → "it kets" (s25-072).

In the replay the same taps stay letters. The most likely reason is that live, a lagging host shifts the word-end
probability the grid reads.

**So the judge under-represents this error by about 40% (13 vs 21 spans).** It covers about 9 of the 11 geometric
cases. Nearly all of the gap is live-only damage that no decoder change can affect.

After this change, the offline held-out set has **6 word-split spans** (it had 13):
- "of i d" and "if i e" (office): two spaces inside one word;
- "a post" (almost): the split search on a misspelled token;
- "want he'd" (watched): the merge was rejected;
- "umber a out" (plumber about): a lost first letter next to the split;
- "u": a word that isn't in the reference.

On dev400 the count is 57 → 32 (with the merge off: 58), and all error spans go 717 → 671.

## 5. Idea 3: AOSP LatinIME

- **What LatinIME does with space proximity.** Its proximity info puts `KEYCODE_SPACE` into the proximity list of
  the grid cells near the space bar (`ProximityInfo::hasSpaceProximity`). Its typing traversal uses that only for
  **space substitution**, where a *letter* tap near space may end the word and restart at the root:
  - `TypingTraversal::isSpaceSubstitutionTerminal`, with `SPACE_SUBSTITUTION_COST` = 0.33 against
    `SUBSTITUTION_COST` = 0.38 in `scoring_params.cpp`;
  - `isSpaceOmissionTerminal` allows an omitted space anywhere, at a cost of 0.1;
  - the older `UnigramDictionary::getMistypedSpaceWords` did the same for whole words.

  Wave 1 ported this direction.
- **The inverse is not there.** In LatinIME a space is a separator: the Java `InputLogic` commits the composing word
  on it. The native decoder only ever sees the composing word's taps, so a space tap can never be read as a letter.
  The closest thing is `revertCommit` on Backspace right after an autocorrection. Nothing re-joins two committed
  words.
- **So the merge is new relative to LatinIME.** It reuses LatinIME's idea in the other direction, at the next word
  boundary: price a space/letter confusion by the tap's proximity, on the same scale as letter substitutions. No
  LatinIME code was used, so nothing new goes in THIRD_PARTY_NOTICES.md.

## 6. Hot paths, memory, bundle

Judge hot paths, simulator ms, median / p95. Both runs are on the same simulator, W2-spacemerge; the Mac was shared
and loaded.

| Path | Before (main) | After |
|---|---|---|
| `viewModel.spaceTap(personal 4000, warm)` | 0.549 / 1.203 | 0.558 / 1.146 |
| `viewModel.spaceTap(adjacent typos, warm)` | 0.916 / 5.275 | 0.871 / 5.485 |
| `viewModel.characterTap` | 0.005 / 0.785 | 0.005 / 0.761 |
| `engine.suggestions/keystroke` | 0.094 / 1.388 | 0.088 / 1.456 |
| `joint.pairDecision(prefetched)` | 0.330 / 0.873 | 0.352 / 0.915 |
| `grid.tap(space edge)` | 0.035 / 0.036 | 0.035 / 0.036 |
| **`spaceMerge.decision(prefetched)`** (new) | | **0.109 / 0.463** |
| **`spaceMerge.decision(cold)`** (new) | | **1.718 / 2.154** |

The new benchmark, `PerformanceBenchmarks.testPerfSpaceMergeDecision`, runs `retroactiveCorrection` on ten pairs
whose space opened a merge. Two of them are valid pairs ("to be", "the store").
- **Prefetched:** the merged token's search has already run off main while the word was typed.
- **Cold:** the next space came first, so the search runs on main. That happens only after a space tap near the
  letters, and only when the second word is committed before the prefetch lands. It is still under half the 4 ms
  budget.

Other costs:
- The grid computes `letterLogLikelihoods` once per space tap: a loop over about 35 keys, a few µs.
- A space tap in the middle of the bar opens no merge, so it pays nothing more.

**Memory:**
- Keyboard creation adds 1.9 MB (main: 6.4, though that run was noisy: min 2.4, max 7.6).
- Typing 100 dev400 sentences adds 1.3 MB (main: 2.5).
- The in-run probe reads +1.3 MB (main: +1.2).
- The only new state is one optional tap dictionary per word in the three-word look-back window, and one prefetched
  candidate list.

**Bundle:** no new data (+0 bytes).

**Prediction:** identical. Keystroke savings 56.87% (bench 40) and 48.78% (dev400); next-word top-3 38.24% and
33.22%.

## 7. What didn't work, and what is left

**What didn't work:**
- A tap cap above 1.5 or a gentler tap slope reaches no new merges. A steeper slope or a higher base price loses
  merges.
- Letting the merged word drop a letter (shortfall 1) or make more edits (channel cap 1.6) brings back false merges.
- Leaning the grid toward space by its letter bias (−0.5 nats) adds false corrections. Leaning it toward the letters
  (+0.5) or changing the compete depth or sigma does nothing useful.

**What is left:**
- **Double errors**, such as a glued word followed by a letter-space in the next word: "Ourimter etchas" →
  "Our inter etc has".
- **Splits made by the decoder's own split search of a misspelled token:** "cutesf" → "cute st", "cooloht" →
  "cool out", "agtet" → "a great". This is a different error, governed by the split search's margin.
- **The two live-only bottom-row cases** in §4. They need a live run to check.
- **A live benchmark run of this branch.** That is the only way to see the 8 live-only spans, and how many of the
  ~11 geometric ones the merge fixes on the real harness.

## Sources

- **AOSP LatinIME** (Apache-2.0), https://android.googlesource.com/platform/packages/inputmethods/LatinIME/
  - `native/jni/src/suggest/core/layout/proximity_info.cpp` (`hasSpaceProximity`);
  - `native/jni/src/suggest/policyimpl/typing/typing_traversal.h` (`isSpaceSubstitutionTerminal`,
    `isSpaceOmissionTerminal`);
  - `native/jni/src/suggest/policyimpl/typing/scoring_params.cpp`;
  - `java/src/com/android/inputmethod/latin/inputlogic/InputLogic.java` (`revertCommit`);
  - the older `native/src/unigram_dictionary.cpp` (`getMistypedSpaceWords`).
- **A. Gunawardana, T. Paek, C. Meek.** Usability guided key-target resizing for soft keyboards. IUI 2010,
  pp. 111–118. https://doi.org/10.1145/1719970.1719986
- **J. Goodman, G. Venolia, K. Steury, C. Parker.** Language modeling for soft keyboards. AAAI 2002. This is the
  source-channel model behind the grid's space-vs-letter decision.
- **Live benchmark records and `benchmarks/error_kinds.py`:** branch `worktree-agent-a819831f797619b21`, in
  `docs/benchmarks/2026-11-24-simulator.md`.
