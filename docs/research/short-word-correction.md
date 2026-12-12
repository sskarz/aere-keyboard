# Short words: lone letters, "I'm", and the keys at the bottom right

Wave 2, 24 Nov 2026. Branch `perf2-shortwords`, from `main` @ cc60e59. All tuning was on dev400 (realistic live
mode, seeds 23–25, `--neural`). locked300 was never read.

## 0. Short answer

| dev400 (realistic live, seeds 23–25, `--neural`) | main cc60e59 | this branch |
|---|---|---|
| WER | 9.50% | **8.27%** |
| False corrections / 100 clean words | 3.11 (179/5751) | **2.50** (145/5811) |
| Keystroke savings | 48.78% | 48.78% |
| Next-word top-3 | 33.22% | 33.22% |
| Returns typed | 37 | 15 |
| Error spans touching a word of ≤ 2 letters | 333 | 255 |

On the held-out 130 (sanity check only), WER went from 6.12% to **5.16%**, false corrections from 2.39 to 1.57 per
100 clean words, and returns typed from 3 to 0. The bench-40 prediction numbers are unchanged (56.87% savings,
38.24% top-3). The clean-text gate is still 0 errors in 1271 words, and the default-mode held-out gate went from
6.23% to 5.39%.

Four changes, each measured on its own (§3):

1. **Lone letters are read in context.**
   - A lone "u", "k", "j", "o", "s", "y" or "t" becomes the short word its left context asks for when space commits
     it. That is "I", "a", or a two-letter word with one tap lost ("y" → "my", "t" → "to").
   - One word later, the next word gets a say too ("k think" → "I think").
   - Left alone: "a" and "I"; a capital mid-sentence ("room B"); a letter after a number ("5 k"); and texting "u"
     where "you" fits.
2. **A next-letter prior that knows the previous word.**
   - This fixes the biggest single short-word error: "I'm" came out as "in" in 19 spans.
   - The cause: the grid's key-resolution prior was context-free, and the unigram of "i'm" in the trie is tiny
     (ln P −9.5). So after "I", a tap between n and m typed n.
   - The fix: for the first two letters of a word, half of the prior now comes from the words the language model
     says follow the previous word (or the sentence start). It reads through a skipped apostrophe.
3. **The top edge of return weighs the letters above it.**
   - Mid-sentence returns were m taps landing on the return key ("pick ⏎E up", "⏎Y phone"). On the closed Duo,
     return sits right under m and delete.
   - Returns typed went from 37 to 15. The 15 left are almost all a sentence-final "." landing on return, which loses
     no word.
4. **The top edge of "." uses the word-end probability without a floor.**
   - A sentence's last "." landing a little high typed "n" ("forgotn", "towelsn"). That happened in 52 of the 756
     dev400 sentences that end in ".".
   - The old rule scaled the word-end probability by 0.3 and floored it at 0.5, so the letters almost always won.

## 1. Where the short-word errors were (baseline, dev400)

These spans come from a word-level alignment (difflib) of the judge's typing records against the references. There
were 333 error spans that touch a word of two letters or fewer.

| Reference → output | Spans | Cause |
|---|---|---|
| "i'm" → "in" | 19 | Grid: after "I", a tap between n and m resolves by a context-free prior that favours "in" |
| "i" → "u", "o", "j", "k" | 21 | A lone letter was never corrected (the engine's rule: "never autocorrect") |
| "a" → "s", "w" | 7 | Same |
| "my" → "y" / "m", "to" → "t" / "o", "me" → "e", "at" → "t" | 15 | One tap lost: a top-row tap above the key band, or the m tap on return |
| "i'll" → "i" / "l" | 6 | Lost taps and the joint decision; not addressed |
| "on" ↔ "in", "for" → "of", "off" → "of" | 9 | Real-word swaps of short words; not addressed |
| Sentences with a return typed | 37 | About 20 mid-sentence (m taps on return), about 17 at the very end ("." taps on return) |
| A sentence-final "." typed as "n" / "m" | 52 | The top edge and the gap above "." go to the letters |

The "at" → "T" spans (4) come from an "a" tap that hit shift: shift sits under "a" on this grid, so the next letter
is a capital mid-sentence. That looks exactly like a deliberate "Gate B", so it is left alone.

## 2. What other keyboards do

- **AOSP LatinIME** (Apache-2.0), `Suggest.getSuggestedWordsForNonBatchInput`.
  - A one-character word is auto-corrected only to a whitelisted suggestion. `allowsToBeAutoCorrected` needs a
    whitelist hit, or a word of more than one character that isn't in the dictionary.
  - The change that introduced this was "Stop auto-correcting non-whitelisted one-char strings" (bug 7134017).
  - "i" → "I" comes from the English whitelist. LatinIME never turns "k" into "I"; it only offers it.
- **HeliBoard** (GPL-3.0; I read it for its behaviour only and used no code), `Suggest.kt`, `shouldBeAutoCorrected`.
  - It keeps LatinIME's rule and adds a route through the context. A one-letter word may still be corrected when the
    suggestion scores above the autocorrect limit, or when the n-gram context alone (its "empty word suggestions")
    clearly prefers the suggestion over the typed word: a score gap of more than 20.
  - It also demotes a one-letter *suggestion* when a longer one scores within 6% (`replaceSingleLetterFirstSuggestion`).
  - That is the idea used here: one tap can't decide a lone letter, so the context decides.
- **FlorisBoard** (Apache-2.0): I found no rule for one-letter words.
- **Apple**: not documented. In the live benchmark Apple was left with 5 spans of "i" typed as u/j/k, against
  Aere's 13.
- **Research**:
  - Fowler et al., CHI 2015, *Effects of Language Modeling and its Personalization on Touchscreen Typing
    Performance*. A spatial plus language model cut WER from 38.4% to 5.7%. The paper also tracks the false
    corrections that this kind of decoding brings.
  - Vertanen et al., CHI 2015, *VelociTap*. Sentence-level decoding, where the words around a short word settle how
    it is read.
  - Ouyang et al., 2017, *Mobile Keyboard Input Decoding with Finite-State Transducers* (arXiv 1704.03987). An
    over-eager language model replaces words that were typed correctly ("you're far" → "you're fat").
  - So a decoder leans hardest on the language model exactly where the touch evidence is weakest. Here a lone letter
    is only ever changed into a short, very common word, and leaving it as typed keeps a cheap score.

## 3. The changes, and how each was decided

### 3.1 Lone letters (`TextPredictionEngine.loneLetterFix` / `singleLetterCorrection`, and the joint pass)

- **Candidates.** The one-letter words and 27 common two-letter words (`shortWordTargets`).
  - Each must be reachable from the typed letter by one substitution or one lost tap. In edit cost that is at most
    1.0 (`qwertyEditCost`, which uses the tap geometry).
  - Each is scored `channel + λ·(−ln P(word | left context))`, as everywhere else in the decoder.
- **Leaving the letter as typed.**
  - That scores 1.6 units, far under the 3.8 a non-word gets, because a lone letter is often meant ("plan b",
    "vitamin d").
  - A correction must beat it by 0.2.
  - The sweep was flat (literal 1.3–2.0 → WER 8.30–8.32%; margin 0.1–0.4 → 8.29–8.33%), so I kept the middle
    values.
- **Texting shorthand** (u → you, r → are, k → ok, y → why, n → and, c → see).
  - The letter left as typed is then scored as that word plus a 4.5-nat penalty. So "u" stays where "you" is likely
    ("see u later", "love u") and becomes "I" where "I" is ("and u am" → "and I am").
  - The penalty was set on dev400: 3.0 gave 8.55%, 4.5 gave 8.51% and 6.0 gave 8.50%. Of the two near-equal values,
    4.5 is gentler on a real "u".
  - dev400 has no "u" meant as "you". So the side where "u" stays rests on unit tests, not on the set.
- **Protected.**
  - "a" and "i" ("i" keeps its own rule → "I").
  - A capital mid-sentence: it was shifted on purpose ("room B").
  - A letter right after a number ("5 k", "3 x 4").
  - Non-prose (URLs, handles).
  - Letters the user ignored, learned or has a shortcut for.
- **Right context.**
  - `retroactiveCorrection` now also takes a lone letter as the earlier word, with the same readings and the same
    shorthand-aware literal.
  - A fix still needs an attested bigram with the next word, as for any two-letter token: "k think" → "I think",
    "y phone" → "my phone".
  - No trie search runs for a lone letter: its few readings are scored inline.
- **The bar.**
  - While a single letter is typed, the bar keeps its completions; the reading is applied by `pendingAutocorrect`
    on space.
  - The first version put the correction in the bar's middle slot. That cost 0.4 points of keystroke savings,
    because one letter is usually the start of a longer word: "T" lost "Thanks", which then took 4 keystrokes
    instead of 1. That version was dropped.
  - The revert chip still works after space, since the fix is a recorded autocorrection.

### 3.2 Context in the next-letter prior (`nextLetterPrior(forPrefix:contextBefore:)`)

- **The rule.** For the first two letters of a word (`contextLetterPriorMaxPrefix`), the grid's prior is
  `0.5 · trie prior + 0.5 · P(next letter | previous word)`.
  - The second term sums the bigram probabilities of the previous word's successors among the words that start with
    the prefix. At a sentence start it uses the `<s>` row.
  - A skipped apostrophe is read through, so "i'm" counts for "m".
  - `KeyboardViewModel` passes the text before the cursor, which it already reads for the word-end probability.
- **Sweep.** Weights 0.3, 0.5 and 0.7 gave 8.60%, 8.55% and 8.56%. With the context off it was 8.94%.
- **Apostrophes in the trie part.** The trie part also reads through one skipped apostrophe now
  (`apostropheSkippingPrior`). On its own that is worth almost nothing (9.10% vs 9.12%), because the unigram of
  "i'm" is so low. It is kept because it is right for "dont" and "cant", and it costs nothing.
- **Cost.** The new `engine.nextLetterPrior+wordEnd/tap(context)` benchmark measures 0.021 ms median and 0.122 ms
  p95, against 0.009 / 0.019 ms without context.

### 3.3 The top edge of return (`NativeKeyboardGridView.resolveBottomRightEdgeTap`)

- **The rule.** In the top 0.25 row pitch of the return key, the letters above compete with return.
  - Return scores its vertical Gaussian × P(word ends) × 0.3. The letters score their spatial mass × (1 − that).
  - With no word in progress (after a space, or in an empty field), P(word ends) is 0.05.
  - The middle of the key always types return.
  - A finished word ("thanks" + return) keeps its return.
- **Why that trade.** In Messages, return often sends. A line break eaten mid-word costs one stray "m" to delete;
  sending half a message costs much more.
- **Sweep.**
  - Band 0.25 → 8.55%, 0.35 → 8.58%, and off → 8.76%.
  - End scale 0.2, 0.3 and 0.45 → 8.29%, 8.29% and 8.30%.
- **Not built: holding a return as a hypothesis that the next tap can undo.** By the time the next tap arrives, the
  return has already reached the host, and in Messages it has already sent. The top-edge rule removes 22 of the 37
  returns without that risk.

### 3.4 The top edge of "."

- **The rule.** "." uses the same resolver: a 0.15 row-pitch band (as before), an end scale of 0.8, and no floor on
  the word-end probability.
- **Why the old rule failed.** "." shared `resolveSpaceEdgeTap` with the space bar, at a scale of 0.3. That function
  floors the word-end probability at 0.5 for any word of three or more letters. So a finished word's "." lost to n
  about as often as a misspelled word's n tap did.
- **Raising the old scale alone (0.3 → 0.6)** fixed sentence-final periods: "…n" endings fell from 53 to 23, and WER
  from 8.55% to 8.35%. But because of the floor, mid-word n taps became periods ("a.d", "remain.d").
- **Without the floor:**

  | Scale | dev400 WER |
  |---|---|
  | old rule | 8.51% |
  | 0.4 | 8.36% |
  | 0.6 | 8.29% |
  | 0.8 | 8.27% (kept) |
  | 1.0 | 8.27% |

- **Tried and dropped.** Letting the gap *above* "." and return compete too, instead of always typing the letter
  above. It moved one error (8.30% vs 8.31%), so I removed it.
- **No misspelled-word floor either (after the live benchmark, 2026-11-25).**
  - "No floor" above held only for real words. A prefix that isn't a word still got the engine's misspelled floors,
    which were tuned for space: 0.05 for two letters, 0.15 for three or more, and 0.25 for a dead prefix.
  - A space on a broken word is repaired at the boundary. A "." is not. So the live run on the closed Duo turned
    mid-word n taps into periods ("se.d", "mvi.g"): 3 cases, against 0 on main.
  - The "." rule now has its own provider, `periodEndProbabilityProvider`. It uses
    `TextPredictionEngine.periodEndMisspelled` (0.02) for non-words; set it to −1 to restore the floors.
  - It is neutral on dev400 (7.38% at −1, 0.005, 0.02 and 0.05). The replay's taps never reach that case, so the
    unit test `testBottomRightKeysAgainstTheLettersAbove` ("mvi" + a high "." → n) holds the fix.

## 4. Numbers

**Judge, before and after.** Same simulator (W2-shortwords, iPhone 17 Pro, iOS 27.3), `scripts/perf-judge.sh --neural`.

| | dev400 before | dev400 after | held-out 130 before | held-out 130 after |
|---|---|---|---|---|
| WER | 9.50% | 8.27% | 6.12% | 5.16% |
| False corrections / 100 clean | 3.11 | 2.50 | 2.39 | 1.57 |
| Keystroke savings | 48.78% | 48.78% | 56.87% (bench 40) | 56.87% |
| Next-word top-3 | 33.22% | 33.22% | 38.24% (bench 40) | 38.24% |
| Returns typed | 37 | 15 | 3 | 0 |

**Ablations on dev400.** These were measured on the intermediate build that had three of the changes (before the "."
change). Each row turns one change off.

| Configuration | WER | False corrections / 100 clean words |
|---|---|---|
| Context prior + return edge + lone letters | 8.55% | 2.72 |
| without the context letter prior | 8.94% | 2.79 |
| without the return edge | 8.76% | 2.87 |
| without lone-letter readings | 8.86% | 2.86 |
| + the new "." rule (final) | 8.27% | 2.50 |

**Short-word spans on dev400**, before → after:

| Span | Before | After |
|---|---|---|
| A lone "i" typed as u / o / j / k | 20 | 1 |
| "i'm" → "in" | 19 | 4 |
| "a" → "s" / "w" | 7 | 0 |
| "my" → "y" / "m" | 5 | 0 |
| "to" → "t" / "o" | 4 | 1 |
| A sentence's last word with a stray "n" / "m" (the final ".") | 52 | 24 |

**Hot paths** (simulator ms, median / p95, before → after):

| Path | Before | After |
|---|---|---|
| `viewModel.characterTap` | 0.006 / 0.871 | 0.005 / 0.743 |
| `viewModel.spaceTap(personal 4000, warm)` | 0.566 / 1.147 | 0.591 / 1.193 |
| `engine.suggestions/keystroke` | 0.088 / 1.434 | 0.097 / 1.434 |
| `engine.pendingAutocorrect/space` | 0.030 / 0.054 | 0.030 / 0.053 |
| `engine.nextLetterPrior+wordEnd/tap` | 0.008 / 0.017 | 0.008 / 0.018 |
| `engine.nextLetterPrior+wordEnd/tap(context)` (new: as the keyboard calls it) | — | 0.018 / 0.112 |
| `joint.pairDecision(prefetched)` | 0.328 / 1.374 | 0.307 / 0.728 |
| `grid.tap(learned offsets)` | 0.046 / 0.057 | 0.047 / 0.059 |

- Nothing moved beyond run-to-run noise, apart from the new per-tap context prior.
- That prior's 0.11 ms p95 is per letter tap, and within the 2 ms budget.
- The cold `spaceTap(personal 4000, cold)` p95 was 4.47 ms. That budget is known to be flaky under load (the eval
  protocol says so). Its median was 0.88 ms.

**Memory.** Typing 100 sentences adds +1.9 MB (before: +2.7 [2.6, 8.8] MB, on a busier Mac). Keyboard creation adds
+1.7 MB (before: 1.9 MB). **Bundle size:** unchanged; no data was added.

## 5. What I tried that didn't help

- **Gap competition above "." and return** (§3.4): it moved one error.
- **Other lone-letter literal costs and margins** (§3.1): the results were flat.
- **A shorthand penalty above 4.5:** −0.01 WER, at more risk to a real "u".
- **Return band 0.35, and end scales 0.45 and 0.6:** slightly worse.
- **The lone-letter correction shown in the bar's middle slot:** it cost keystroke savings (§3.1).
- **Only the apostrophe-skipping part of the prior,** without context: −0.02 WER (§3.2).

## 6. What is left

- **"in" where "I'm" was meant, when the tap itself was nearest n** (4 spans).
  - This needs a real-word fix for two letters: "in making" → "I'm making".
  - Today the real-word path starts at three letters.
  - The joint pass caps a real word's edit at 0.75, and "in" → "i'm" costs about 0.8.
- **"i'll" → "I" / "l"** (5 spans): lost taps plus the joint decision. Not looked into.
- **Short real-word swaps** ("on" ↔ "in", "for" → "of").
  - The language model is rarely confident enough to fix them.
  - A false fix of "in" is worse than leaving it.
- **An "a" tap landing on shift** ("at" → "T"): it can't be told apart from a capital typed on purpose.
- **Sentences starting with "U" / "O" meant as "I" before a verb** ("U left the charger"). They stay when
  P(you | <s>) makes "you" plausible. This is a true ambiguity for a language model; Apple may resolve it more
  aggressively.

## 7. Files touched (for merging with the other wave-2 branches)

- **`AereKeyboard/TextPredictionEngine.swift`**
  - New: `loneLetterFix`, `singleLetterCorrection`, `followsNumber`, `contextLetterWeights`,
    `trieNodes(_:typedWithoutApostrophe:)`.
  - `nextLetterPrior` gains a `contextBefore` parameter.
  - `pendingAutocorrect`: a one-letter branch at the top.
  - `activeWordSuggestions`: comment only.
  - `retroactiveCorrection`:
    - lone-letter readings;
    - the old `typed1.count >= 2` guard is relaxed for lone letters;
    - no trie search for lone letters.
- **`AereKeyboard/KeyboardViewModel.swift`:** `nextLetterPrior` passes the text before the cursor.
- **`AereKeyboard/NativeKeyboardGridView.swift`**
  - New: `resolveBottomRightEdgeTap`.
  - `hitTestKeyIndex` routes return and "." to it.
  - This replaces the "." top-edge behaviour that `resolveSpaceEdgeTap` gave (`periodEdgeEndScale` is now unused
    unless `periodEdgeWordEndScale` is 0). The space bar is unchanged.
  - Another agent working on space-edge taps may touch the same `hitTestKeyIndex` lines.
- **Tests**
  - `MultiWordAutocorrectTests`: lone letters, both directions.
  - `KeyboardFeaturesUnitTests.testBottomRightKeysAgainstTheLettersAbove`.
  - `TypingReplayTests`: tuning knobs, and tap coordinates in the trace.
  - `PerformanceBenchmarks`: the prior benchmarked with context.
