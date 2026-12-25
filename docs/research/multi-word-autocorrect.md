# Multi-word autocorrect: why Aere fixes one word, and how to fix several

Research and plan, 23 Nov 2026, at `main` @ c4c5f4e. No app code was changed.

**Update, same day: Stages 1 and 2 are built.** See §7 for what changed, the before/after numbers and what still
needs a device. Line numbers in §1–§6 refer to the old code.

The complaint: when 2 or 3 words in a row are misspelled, Apple's keyboard fixes all of them but Aere fixes
only one, so it feels finicky.

---

## 0. Short answer

- **The decoder handles runs of typos fine in the test harness.** On the replay benchmark, a typo next to another
  typo is fixed as often as a typo on its own. A probe of 12 hand-typed multi-typo sentences, fed through the real
  `KeyboardViewModel` with a synchronous fake document, came out almost fully corrected (§2.1).
- **The same probe fixes nothing when the host's `documentContextBeforeInput` is one keystroke behind.** Even
  "i" → "I" is skipped. If the host's text lags behind the keyboard, autocorrect is skipped and the word is locked
  forever (§2.2). On a phone, where hosts sometimes lag during fast typing, this gives exactly the "fixes one word,
  skips the next" behaviour. It is the top suspect. It needs a device trace to confirm, and the cheapest fix comes
  first in the plan.
- **What is left is about decision quality.**
  - Real-word typos ("dong" for "doing", "food" for "good") are fixed only about 55% of the time.
  - The look-back is one word deep, and it needs the next word to already be right.
  - Backspacing onto a word that was fixed retroactively shows no revert chip.

---

## 1. How autocorrect works today

### 1.1 When a correction fires

| Trigger | Code |
|---|---|
| Space | `KeyboardViewModel.handleSpaceTap` `AereKeyboard/KeyboardViewModel.swift:586`, step 2 at :634–651 |
| Punctuation `. , ! ? ; : ) ] } " ”` | `wordBoundaryPunctuation` :199, `handleCharacterTap` :517–539 |
| Return | `handleReturnTap` :676–694 |
| Picking a word from the bar | `applySuggestion` :746. This never auto-corrects; the picked word is locked :814–821 |

All three triggers go through `commitActiveWord` (:700–744). In order, it:
1. reads `documentContextBeforeInput` once;
2. runs the **proxy-sync guard** (:705–708);
3. computes this word's `pendingAutocorrect` (:711);
4. tries `retroactiveCorrection` for the previous word (:719–727), which also carries this word's fix;
5. otherwise applies the pending fix (:729–737).

### 1.2 What context it looks at

- `decodeContext` (`TextPredictionEngine.swift:871–913`) takes the last 96 characters and up to **two previous words**
  in the same sentence. Commas, periods and other punctuation break the context.
- The current word's decision is made in `activeWordSuggestions` (:1196–1430). It is a rule cascade:
  - text replacements, then "i" → "I", then caps rules, then contractions, then personal fixes, then a table of about 150 fixed typos;
  - then the language-model decode (step 8, :1340). A word in the vocabulary is only changed by
    `realWordCorrection` (:1164). That needs the previous word in the vocabulary, the literal's log-probability
    ≤ −7, a single cheap slip, and an attested bigram;
  - then step 9 (:1366) for words outside the vocabulary. It applies the best candidate when
    `shouldAutocorrect` (:1190) passes. That is an **absolute** test against a constant literal cost of 3.4 units
    (:1182), with a length cap (`AutocorrectDecoder.maxAutocorrectCost`, `AutocorrectDecoder.swift:280`).
  - `UITextChecker` gets a last veto (:1394).
- Only the **left** context is used for the current word. The right context only exists for the previous word, in
  the retro step below.

### 1.3 The retroactive fix: one word back

- `noteCommittedWord` (:1505) keeps `committedWords`, a window of 3. Any trigger other than a space clears it (:1509).
- `retroactiveCorrection` (:1534–1630) only ever looks at `committedWords.last` (:1545):
  - **Merge:** "th e" → "the" when both typed pieces are fragments (:1566–1578).
  - **Joint rescoring** of (previous word, this word):
    - It needs this word's final form to be a vocabulary word (:1582).
    - It takes the previous word's top **8** candidates (:192–193, prefetched off-main by
      `prefetchRetroactiveCandidates` :1636).
    - Each candidate needs an **attested bigram** with this word (:1613). When the previous word is a real word, the
      candidate also needs an attested bigram with the word before it.
    - The fix must win by 0.5 units, or 0.9 units for a real word (:1622). For a real word the edit must also cost
      ≤ 0.75.
- Once a fix is applied, the previous word is **locked** (`didApplyRetroactiveCorrection` :1517). Words two or more
  back are never revisited.

### 1.4 How edits are applied

- Each edit calls `deleteBackward()` once per character of the span (original word(s) + space + current word), then
  `insertText(replacement + trigger)` once (:720–737).
- The handlers wrap `textDocumentProxy` (`KeyboardViewController.swift:511–531`).
- Safety checks:
  - the proxy-sync guard (`isProxySyncedForAutocorrect`, `KeyboardViewModel.swift:1466–1472`);
  - the retro step's `contextBefore.hasSuffix(...)` checks (`TextPredictionEngine.swift:1535–1548`).

### 1.5 Undo and revert

- `recordAutocorrect` (:746) sets `lastAutocorrect` and appends to `recentAutocorrects` (the last 8).
  `AutocorrectRecord` (:46–71) can hold a multi-word span. `revertLabel` and `revertedLiterals` list only the tokens
  that changed.
- **Backspace right after a fix** restores the whole span (`tryRevertLastAutocorrect`,
  `KeyboardViewModel.swift:1054–1078`). The literals are ignored for the session.
- **Revert chip:** `matchingRevertRecord` (:820) right after a fix, or after backspacing onto a corrected word.
  Tapping it restores the original and calls `learnAndIgnoreWord`; the word is learned on the second rejection.
- **Gap:** the "backspaced onto a corrected word" path matches `correctedWord == active` (:834, :1207). For a
  retroactive record, `correctedWord` is "the cat", which never equals a single word. So the revert chip never comes
  back for retroactively fixed words.

---

## 2. Why multi-word errors go unfixed

### 2.1 What was measured

The replay benchmark was run on the HEAD snapshot in a scratch copy, with verbose logging added to print every
sentence. It uses synthetic thumb taps through the real grid and view model, with a **synchronous** fake document.
- Test set: WER 11.58% (raw keys 34.71%), 55 false corrections, space-tap p95 6.4–7.8 ms (simulator).
- Dev set: 11.28%.

Fix rate by how many typo words are in a row (482 sentences where the word count stayed the same):

| Consecutive typo words | Fixed |
|---|---|
| 1 (isolated) | 85.4% (475/556) |
| 2 | 88.4% (274/310) |
| 3 or more | 86.0% (203/236) |
| Typo is a non-word | 90–92% |
| **Typo is a real word** | **54–59%** |

A probe through the same view model, typing letters and spaces with no tap geometry:

| Typed | Synchronous document | Document one keystroke stale |
|---|---|---|
| thsi si a tset | this is a test | *unchanged* |
| i wnet ot teh sotre yesterdya | I went to the store yesterday | *unchanged* |
| can yuo sned me teh fiel | can you send me the **fuel** | *unchanged* |
| food lcuk wiht teh exma | **food** luck with the exam | *unchanged* |
| hwo aer yuo dong | **who** are you **dong** | *unchanged* |
| the meetign got moevd to thre | the meeting got moved to **the** | *unchanged* |
| (6 more everyday sentences) | all correct | *unchanged* |

So runs of typos are not, in themselves, the weak spot of the decoder. Below are the causes, most likely first.

### 2.2 Cause 1: a lagging host disables autocorrect and locks the word (likely; confirm on device)

- `isProxySyncedForAutocorrect` (:1466) compares the host's current word with the keyboard's own shadow
  (`activeWordPrefix`). If they differ, `commitActiveWord` skips every correction **and** commits the word as
  `locked: true` (:705–708). So even the next word's retro pass can never fix it.
- The code's own comments say host echoes arrive "30–120ms after insertText/deleteBackward" (:368).
- When a fast space lands before the host catches up, that word is skipped silently. Fast bursts of typing are also
  when people make several typos in a row, so the result looks like "fixed one, skipped the rest".
- Related: `handleTextDidChange` (:364–390) treats any `textDidChange` that arrives more than 120 ms after Aere's
  own last edit as an external edit. It then:
  - clears `committedWords`, which empties the retro window;
  - clears `lastAutocorrect`, which disables the backspace revert;
  - resets the tap geometry.

  A late echo after a pause therefore throws away the look-back.
- The tests cannot see any of this. `MockDocument` (`AutocorrectBehaviorTests.swift:7`) and the replay `Document`
  are both synchronous.
- **To confirm:** count guard misses and late-echo clears on a device. `TouchTelemetry` already logs
  `TX textDidChange`.

### 2.3 Cause 2: look-back is one word deep and needs its neighbour to be right already

- Only `committedWords.last` is ever reconsidered (:1545), and only on the very next space.
- Each pass needs the next word's final form to be a vocabulary word (:1582) **and** an attested bigram (:1613).
  If two neighbouring words are both wrong in a way the per-word pass can't fix, neither can be used as evidence for
  the other. Pairwise evidence deadlocks.
- At space time, `realWordCorrection` needs the previous word in the vocabulary (:1166). An uncorrected typo on the
  left therefore blocks real-word fixes on the right.
- At a sentence start there is no left word, so "food luck" is never revisited. The second bigram check (:1615)
  also passes vacuously there, but the joint score still doesn't clear the 0.9 threshold.

### 2.4 Cause 3: real-word typos are hard to fix at space

- `realWordCorrection` (:1164) needs all of: the literal's log-probability ≤ −7 (:1158), length ≥ 3, a channel
  cost ≤ 0.6, an attested bigram with the left word, and a margin of 0.6 units (about 5 nats).
- That misses "dong"→"doing" (an insertion, beyond one cheap slip), "hwo"→"who"/"how" (both are words; the right
  context "are" is never consulted at space), and "thre"→"the"/"three" (needs right context).
- Real-word typos make up 147 of the 1,102 typo words in the replay, and about half of them stay wrong.

### 2.5 Cause 4: candidates are ranked by left context only

- The retro pass only rescores the previous word's top 8 candidates, which were ranked using **left** context
  (:1607). When the right answer depends on the following word ("fiel" → "file" before "for", "fuel" otherwise), it
  may not be in the list.
- Step 9's absolute gate (literal = constant 3.4 units; length caps 0.65–2.15) rejects words with two slips, so
  sentences with dense typos lose more words. Gboard and Hex instead compare against the literal's own score with a
  margin (§3).

### 2.6 Cause 5: undo is fragile for multi-word fixes

- The revert chip never comes back for a retroactively fixed word (§1.5).
- Any punctuation clears the window (:1509), so "tye cat." can still be fixed, but the word before a comma is never
  revisited.

---

## 3. What other keyboards do

| Keyboard | Multi-word behaviour | What's public |
|---|---|---|
| **Apple (iOS 17+)** | A transformer LM (Apple says it can run on every key press) drives autocorrect and inline predictions. Corrected words get a **temporary underline**; tapping it shows the original and other options, and reverting teaches it. Grammar and word-usage fixes are highlighted after the sentence ends. | Press and Apple support only ([9to5Mac](https://9to5mac.com/2023/06/05/ios-17-iphone-autocorrect/), [MacStories](https://macstories.net/stories/ios-and-ipados-17-the-macstories-review/9), [Apple support](https://support.apple.com/104995), [MacRumors](https://www.macrumors.com/guide/ios-17-keyboard)). A reverse-engineering pass found a GPT-2-style model with about **34M parameters**, 6 layers, a 512 hidden size and a ~15k vocabulary, run through Espresso inside the `AppleSpell` process, i.e. **out of process** ([Jack Cook](https://jackcook.com/2023/09/08/predictive-text.html)). There is no WWDC session or Apple ML post on the correction algorithm. |
| **Gboard** | An FST decoder (spatial ∘ lexicon ∘ n-gram) with beam search. The literal is replaced "when the score of the best suggestion exceeds that of the literal by some margin". **Post-correction** revises earlier words: it is kept conservative, "within a small temporal window" and only at "very high confidence". Tap WER 6.31% → 5.78% (FST) → **5.07% with post-correction**; gesture 11.90 → 9.20%. Example: "a while lot" → "a whole lot". | [Ouyang et al. 2017, arXiv:1704.03987](https://arxiv.org/abs/1704.03987) §2, §4.5, Table 1. Later: a neural spatial model (LSTM-CTC), about 15% fewer bad autocorrects ([Google blog](https://research.google/blog/the-machine-intelligence-behind-gboard/)); a CIFG-LSTM LM of 1.4–6.4M params (1.4 MB quantized) for prediction and on-the-fly rescoring ([arXiv:1811.03604](https://arxiv.org/abs/1811.03604), [arXiv:2305.18465](https://arxiv.org/abs/2305.18465)); "Proofread", a one-tap sentence fix by an LLM ([arXiv:2406.04523](https://arxiv.org/abs/2406.04523)). |
| **SwiftKey** | In 2016 it moved from a 2-word n-gram to an on-device neural LM that weighs the whole sentence, running alongside the personal n-gram engine. | Press coverage ([Engadget](https://www.engadget.com/2016/09/15/swiftkey-android-neural-network-update/), [Android Authority](https://androidauthority.com/swiftkey-keyboard-neural-network-716750)). |
| **FUTO Keyboard** | A LatinIME fork that adds a transformer LM (llama.cpp) for "more intelligent auto-corrections". A slider blends AOSP-style and neural autocorrect, with a threshold setting. Corrects on space or punctuation; nothing documented about revising earlier words. English only. | [FUTO docs](https://docs.keyboard.futo.tech/print); source on [gitlab.futo.org](https://gitlab.futo.org/keyboard/latinime) under a "source first" licence, so it is not reusable code. |
| **Hex (MIT, `ios/`, origin/dev @ ae1cdf7)** | One word at a time, at space. `TypingDecoder` replaces the literal only when it wins by **2 nats (non-word) or 7 nats (real word)** (`TypingDecoder.swift:372–374, 575–579`). Revising the word before (`AutocorrectEngine.revision`, `AutocorrectEngine.swift:1368`) is limited to confusion groups (well/we'll), accents and bilingual fixes. It is applied together with the current word in one delete-then-insert (`FullKeyboardEngine.swift:1076–1110`). **No multi-word window.** | Code read directly. Worth copying: the margin rule, and its `TypingLog` edit events (`from`/`to`/`deleted`/`inserted`/`revised`) for device traces. |
| **KeyboardKit** | Pro has "local & remote autocomplete, next word prediction", and its sample wires up AI next-word prediction from a remote model. Nothing public on multi-word correction. | [KeyboardKitPro README](https://github.com/KeyboardKit/KeyboardKitPro). |

I found no open-source iOS keyboard that does sentence-level re-decoding. Gboard's published post-correction is the
closest model to follow: a short window, high confidence, and reverts that are easy.

---

## 4. What a keyboard extension can use

The memory limit is not published. It is commonly reported at about 48–70 MB depending on the device. Aere idles at
about 23 MB (`docs/performance.md`).

| API / approach | Use for multi-word correction | Fits? |
|---|---|---|
| `UITextChecker` | Validity checks and context-free guesses. Lenient with short fragments, ranks guesses poorly, and calls out over IPC. | Yes. Keep it as a veto only. |
| `UILexicon` / `requestSupplementaryLexicon` | Contacts and text replacements as protected words. Already used. | Yes |
| NaturalLanguage (`NLTagger`, `NLEmbedding`) | POS tags or lemmas could gate real-word fixes. No spelling or LM scoring. Embeddings cost MBs. | Tagger yes; embeddings marginal |
| Aere's mmap n-gram LM (5.6 MB, clean pages) | Trigram scoring of a 3–4 word window. Each lookup is under 1 µs. | **Yes, and it is the core of the plan** |
| Small Core ML LM (CIFG-LSTM or tiny transformer, int8, 1–6 MB) | Rescoring the window's top paths at space. Hex runs an int8 CPU Core ML tagger at about 3 MB, ~3 ms per sentence; the GPU added 30 MB and was rejected (`docs/research/autocorrect-comparison.md` §2.4). | Yes, CPU only, off-main |
| A transformer the size of Apple's (34M params) | Rescoring a whole sentence | No. About 35 MB int8 plus activations, too close to the limit. |
| Apple Foundation Models (`LanguageModelSession`) | Runs **out of process**, so it barely touches our memory. Apple quotes 0.6 ms per prompt token and 30 tok/s on iPhone 15 Pro ([Apple ML](https://machinelearning.apple.com/research/introducing-apple-foundation-models)). Aere measured 0.5–0.9 s for short cleanups on a Mac (`docs/research/rambler-cleanup.md`). Apple Intelligence devices only. | Not per space: about 100× over budget. Possible later as an opt-in "Fix sentence" chip at sentence end (Gboard Proofread style). Never applied silently. |
| Spatial model | Per-tap Gaussian likelihoods already flow into the channel (`letterLogLikelihoods`), with learned offsets in `TouchModelStore`. For window re-decoding, **keep each committed word's taps** (already in `CommittedWord.taps`). | Yes, a few KB |

---

## 5. Plan (staged, smallest high-value step first)

Every stage is gated on the replay benchmark: WER and false corrections must not regress, and the new multi-word
metrics in §6 must improve.

### Stage 1: stop losing corrections to host lag and late echoes (S, about 1 day)

- **Measure first.**
  - Add counters to the `[Perf]`/telemetry line: guard misses at commit, late-echo resets, and corrections applied
    per commit.
  - Run a TestFlight build, then type fast in Messages, Notes, Safari and WhatsApp.
- **Don't lock on a guard miss.** On a miss, commit the word as **unlocked** with its typed form and taps. The next
  commit's look-back (or Stage 2's window) can then fix it once the proxy has caught up.
- **Tell staleness from divergence.**
  - If the host's current word is a **prefix** of `activeWordPrefix`, and the missing tail equals the letters Aere
    inserted after the last echo, the host is only behind. `UITextDocumentProxy` operations are applied in order, so
    deleting `activeWordPrefix.count` characters is still correct.
  - Otherwise (a real external edit) keep skipping.
- **Late echo.** In `handleTextDidChange`, keep `committedWords`, `lastAutocorrect` and the taps when the context
  still ends with what Aere last inserted. A helper like `contextStillEnds` (:1851) already does this for dictation.
  Today any echo after 120 ms counts as external.
- **Revert chip for retro fixes.** In `recordAutocorrect`, also store one entry per changed word, so that
  `recentAutocorrects.last(where: correctedWord == active)` matches.

### Stage 2: a pairwise joint decision with no neighbour precondition (S–M, 2–3 days)

- Extend `retroactiveCorrection` so the current word competes with its **own** candidates too. Score every
  (previous candidate, current candidate) pair, at most 8 × 8 pairs:
  `channel₁ + channel₂ + λ·(−ln P(c₁|ctx) − ln P(c₂|c₁))`.
  This removes the "current word must already be a vocabulary word" requirement (:1582) and the "previous word in
  vocabulary" requirement of `realWordCorrection` (:1166).
- Give the literal (as shown) a real score:
  - a non-word gets the flat OOV cost (Hex: 22 nats, or 15 if `UITextChecker` accepts it);
  - a word gets its spatial cost + LM.
- Apply when best − shown ≥ margin, where the margin is in **nats**:
  - about 2 nats for a non-word;
  - about 7 nats for a real word on the current word;
  - plus an age penalty for the earlier word (start at +2 nats).
- At a sentence start, use P(w | ⟨s⟩) (re-enable conversational sentence-start rows), so "food luck" → "good luck"
  is possible.

### Stage 3: a sliding-window re-decoder, 3 words back (M, about 1 week)

The Gboard-style post-correction window, adapted to Aere's per-word candidates.

- **State.** Each `CommittedWord` keeps `typed`, `taps` and `inserted`, plus **K = 6–8 candidates with channel
  costs**. These are computed off-main right after the commit (generalise `prefetchRetroactiveCandidates` :1636 from
  1 word to every word). The window holds up to 3 unlocked words of the same sentence, plus the current word.
- **Decode.** Run Viterbi over the window with trigram states, about 4 positions × 64 states × 8. That is roughly
  2k mmap LM lookups, well under 1 ms. Path cost = Σ channel + λ·Σ −ln P(cᵢ | cᵢ₋₂, cᵢ₋₁) + OOV literal costs. The
  words before the window are fixed context.
- **Confidence per word (max-marginal).** For each word i whose best value differs from what is shown, compute
  Δᵢ = cost(best path with i forced to what is shown) − cost(best path). Change word i only when all of these hold:
  - Δᵢ ≥ margin(kind) + age(i). Suggested starting age penalties: 0 / +2 / +3 / +4 nats for 0–3 words back.
  - It is not locked, learned, session-ignored, a lexicon or contact word, or capitalised mid-sentence.
  - For a real word: the edit is ≤ 1 slip and the n-gram support is attested.
- **Limits.**
  - At most 2 earlier words change per commit.
  - Never across a newline or a punctuation break.
  - Never into prefilled text Aere didn't type.
  - Never in privacy-mode fields.
- **Tuning.** Tune the margins and λ on the replay **dev** split only (`testTuneAutocorrectDecision` already does
  grid search). Report on the test split.

### Stage 4: apply and undo multi-word edits safely

- **Apply.**
  1. Build one contiguous span, from the first changed word to the cursor.
  2. Before deleting, check that `documentContextBeforeInput` ends with exactly the expected span (shown words
     joined by single spaces, plus the current typed word), as the retro step does today (:1535–1548). If the host
     returned a shorter context than the span (truncation at line breaks), or anything differs, don't edit.
  3. Cap the span at about 48 characters.
  4. Make the edit in one turn: N × `deleteBackward()`, then one `insertText(replacement + trigger)`. Spans are
     letters, apostrophes and spaces only, so `String.count` matches what `deleteBackward` removes.
- **Record.**
  - Keep one `AutocorrectRecord` for the span, which backspace reverts as a unit (the existing behaviour).
  - Keep one per-word record for each changed word, which the chip uses when the cursor is on it.
  - Set `lastAutocorrect` for the immediate backspace revert.
- **Show.**
  - A third-party keyboard cannot underline host text, so the bar carries the signal. Right after a multi-word fix,
    slot 1 shows `↩ "tye … thsi"` (the existing `revertLabel` already lists only the changed tokens).
  - When the cursor is moved back onto a changed word, slot 1 shows that word's original.
  - Optionally, a light haptic when an *earlier* word changes, so the edit isn't invisible.
- **Learn.** Keep the current rules: a session ignore on the first revert, learned on the second
  (`learnAndIgnoreWord`).

### Stage 5 (optional): a neural rescoring pass (M–L)

- If the replay shows the n-gram is the ceiling, try a 1–6 MB int8 CPU Core ML LM to rescore the top 5 window
  paths off-main at space. If it isn't ready, the n-gram decision is applied and the neural pass may only fire at
  the *next* commit (another look-back).
- Train on conversational text, not news.
- Foundation Models stays out of the typing path. An opt-in "Fix sentence" chip after `.`/`?`/`!` is a separate
  feature.

### Budgets

| | Budget | Today |
|---|---|---|
| Space tap on main, p95 (simulator) | ≤ 8 ms; window decode itself ≤ 1 ms | 6.4–7.8 ms |
| Keystroke average (`testFiftyKeystrokeSequenceStaysWithinBudget`) | < 5 ms (unchanged) | passes |
| Extra dirty memory, Stages 1–4 | < 100 KB (candidates for 4 words) | n/a |
| Neural rescorer (Stage 5) | ≤ 6 MB resident, ≤ 5 ms off-main | n/a |

---

## 6. Testing plan

### 6.1 What exists

- **`AutocorrectBehaviorTests.swift`**
  - Drives `KeyboardViewModel` through a synchronous `MockDocument` (:7), typing with `handleCharacterTap`, so there
    is no tap geometry.
  - About 170 table cases in `testLanguageModelAccuracyTable` (:759), including a `retroactive` category, plus
    held-out cases (:810).
  - Revert and lock tests (:841–905), and a latency test (:974).
- **`TypingReplayTests.swift` + `TypingReplayCorpus.swift`**
  - Synthetic thumb taps through the real grid and view model.
  - Gates: WER < 13% and false corrections ≤ 62 on the test split (:158–162).
  - The noise is **substitution only**, plus 2% missed spaces. There are no omissions, insertions, transpositions or
    doubled letters.
- **`KeyboardEndToEndTests.testLiveKeyboardSpacebarAutocorrectsInTestField`** (:239): one prefilled typo and one live
  space tap.
- Another agent is editing `AutocorrectBehaviorTests` right now. Put the new tests in a **new file**,
  `AereKeyboardTests/MultiWordAutocorrectTests.swift`, registered in the pbxproj like the others.

### 6.2 Additions

1. **Multi-word metrics in the replay harness.** Per sentence, align raw/out/ref (as the scratch run here did) and report:
   - fix rate by run length (1 / 2 / 3+);
   - fix rate for real-word typos vs non-word typos;
   - **post-correction precision**: earlier-word changes that were right, out of all earlier-word changes;
   - earlier words broken.

   Gate on: run length ≥ 2 fix rate, real-word fix rate, false corrections (budget unchanged or tighter), and space
   p95.
2. **Richer noise.**
   - Add a seeded edit-noise layer on top of the thumb model: omission ~1.5%, insertion of a neighbouring key ~1%,
     transposition ~0.7%, doubled letter ~0.5% per character, plus a "burst" mode that puts 2–3 typo words in a row.
   - Calibrate the rates from **typing37k**. It has mobile keystroke logs with the intended sentences, collected in
     a browser where OS autocorrect may have been active, so use it for error statistics, not for touch points.
     Sources: [Palin et al. 2019](https://www.pokristensson.com/pubs/PalinEtAlMobileHCI2019.pdf),
     [dataset](https://userinterfaces.aalto.fi/typing37k).
3. **External corpora, as separate reported slices that are not gated at first.**
   - **Real touch points:** Vertanen & Kristensson noisy typing (CC BY 4.0) and Google TSI taps (CC BY 4.0), via
     Hex's `ios/benchmark/typing-replay/convert.py` grid normalisation.
   - **Real typo words:** the [GitHub Typo Corpus](https://github.com/mhagiwara/github-typo-corpus) (LREC 2020).
     Filter it to English, a single edit and keyboard-plausible changes, then inject the typos into corpus
     sentences.
   - **Birkbeck/Holbrook** ([Mitton](https://titan.dcs.bbk.ac.uk/~ROGER/corpora.html)): about 36k and 1.8k misspellings,
     mostly *spelling* (cognitive) errors from schoolchildren and students. Use them only as a "spelling" slice; they don't look like thumb slips.
   - **Clean text** (500 sentences typed perfectly): output must equal input. This is the over-correction guard.
   - Keep the datasets out of the repo, and load them through `TEST_RUNNER_*` environment variables as Hex does.
4. **Unit tests (`MultiWordAutocorrectTests`).**
   - A table of multi-typo sentences, starting with §2.1's probe set and expected outputs.
   - **A lagging-proxy mode** for the fake document: the context trails by k keystrokes, plus a late `textDidChange`
     after 150 ms. Assert that corrections still land once the proxy catches up, and that nothing is deleted while
     the context diverges.
   - Invariants:
     - text before the window is never touched;
     - locked, learned and bar-picked words are never changed;
     - backspace restores the full span;
     - the chip appears on each changed word;
     - no edit when the cursor is mid-word or the context is truncated.
   - Latency: the window decode p95 in `PerformanceBenchmarks`.
5. **XCUITests.**
   - Add a key-tap helper that maps letters to normalised keyboard coordinates (the layout is known from
     `KeyboardLayoutData`). Type "thsi si a tset " on the live keyboard and assert the field value.
   - Run it once in a UITextView field and once in a WKWebView field, which is the lag-prone host. The app would need
     a WKWebView test field.
6. **Device traces.** A TestFlight build with the Stage 1 counters, plus a `TypingLog`-style edit event per
   correction (Hex's pattern), so "fixed one word" reports can be checked against what actually happened.

---

## 7. What was built: Stages 1 and 2 (23 Nov 2026)

### 7.1 Stage 1: a slow host no longer costs corrections

- **Host text shadow** (`HostTextShadow`, `AereKeyboard/KeyboardViewModel.swift:2175`). Every edit goes through
  `proxyInsert` / `proxyDeleteBackward` / `proxyAdjustPosition` (:223). The shadow is the host's text at the last
  sync plus each edit since, with a log of up to 96 edits. `locate` (in the struct) answers where the host's
  `documentContextBeforeInput` sits in that log:
  - `.caughtUp`, or `.behind(n)` when it equals the state from n edits ago (edits are applied in order, so the
    ones in flight will land). Only within 1.5 s of the last edit; a host that is "behind" for longer counts as
    changed.
  - `.diverged` for anything else, including a different `documentContextAfterInput` (the cursor moved).
  - Compared on the last 64 characters; a no-break space counts as a space and ’ as ', and a context cut at a
    line break still matches.
  - About 10 KB at most (512 characters plus the edit log).
- **`resolveContextBefore`** (:242) gives every decision the text as it will be once our edits land. It is used for
  space, punctuation, return, bar picks, backspace and its revert, and suggestion refreshes.
- **`commitActiveWord`** (:767):
  - A host that is only behind is corrected normally. That includes the doc's "host word is a prefix of what we
    typed" case (:775), which also logs the letters still in flight.
  - Only real divergence skips (:799), and the word is then committed **unlocked**, so the next commit can still
    fix it once the text checks out.
- **Late notices** (`handleTextDidChange`, :413): a `textDidChange` more than 120 ms after our last edit is checked
  against the shadow (:428). If it is only our own edit arriving late, the look-back window, the revert record and
  the taps are kept. Only a real external edit resets them. Another field (its `documentIdentifier`, or its
  capitalisation where iOS gives none) is always external, also within the 120 ms: an empty field looks like our own
  text of a few letters ago.
- **Counters** (`AutocorrectLagStats`, `KeyboardSignpost.swift:136`): commits, old-guard misses, commits made while
  the host lagged, diverged skips, late echoes kept, late resets, words fixed and earlier words fixed. Written as an
  `[Autocorrect]` line next to `[Perf]` each time the keyboard hides (`KeyboardViewController.swift:432`).
- **Undo, per word** (`recordAutocorrect`, `TextPredictionEngine.swift:757`):
  - A joint fix keeps one record for the span (Backspace right after it restores everything) plus one per
    changed word (the last 12 are kept). So the revert chip comes back on every fixed word, retroactive ones
    included.
  - The span's original is what was *typed* ("fiel", not an earlier "fuel").

### 7.2 Stage 2: the previous word and this one are decided together

`retroactiveCorrection` (`TextPredictionEngine.swift:1586`). The merge step ("th e" → "the") is unchanged. Then:

- **Readings.**
  - Previous word: what is shown, plus up to 8 corrections of what was typed. They are searched off-main after
    each space (`prefetchRetroactiveCandidates`), up to the space bar's length gate + 1.2, capped at 2.1 channel
    units (`jointSearchCost`, :1570).
  - Current word: the space bar's own decision, the literal, and up to 8 of its corrections (from the analysis
    the space bar already made).
  - A protected current word (learned, ignored, a contact, capitalised, a rule's fixed typo) only contributes its
    decision.
- **Score** (`pairNats`, :1710) in nats: channel₁/λ + channel₂/λ − ln P(c₁ | left) − ln P(c₂ | c₀, c₁), using
  trigram → bigram → unigram backoff on word ids.
  - A non-word literal costs the flat out-of-vocabulary score (3.4 units ≈ 28 nats). A rare word that
    `UITextChecker` accepts costs 15 nats. Neither gives the next word any context.
  - **Sentence-start context** (`leftNats`, :1653): the model's sentence-start row is blended 50/50 with the unigram
    instead of being ignored.
- **Decision** (max-marginal, :1744). Change the previous word when the best pair beats the best pair that keeps it
  by:
  - 2 nats for a non-word (typed as a non-word, whether shown as typed or as an earlier correction), or 4 nats for
    a correctly spelled word;
  - plus 1 nat because it is the older word.

  Tuned on the replay **dev** split only (`testTuneJointDecision`). Starting from 2 / 7 / +2, the real-word margin
  and the age penalty were what held fixes back, and lowering them added no false corrections on dev or test.
- **Extra guards.**
  - A real word needs a one-slip edit (≤ 0.75) and an observed bigram on both sides.
  - A two-letter token, or an edit past the space bar's own gate, needs an observed pair with the next word (:1754).
  - The previous word is never touched when it is locked (picked from the bar), learned, ignored or reverted, a
    contact, capitalised mid-sentence or all caps, across punctuation, or in prefilled text.
- **The current word is re-decided by its own rules** with the corrected word on its left (:1761). Its candidates are
  re-ranked for the new context (`AutocorrectDecoder.rescored`), not searched again. So "pleasr senf" →
  "please send", and an earlier non-word no longer blocks a real-word fix on its right.
- **Safe edits.**
  - Before editing, the text must end with exactly the shown previous word, one space and the typed word.
  - The span is at most 48 characters (`maxJointEditSpan`, :1619).
  - One run of deletes, then one insert.
  - With a lagging host, all of this is checked against the shadow, which the host provably trails.
- **Touch model.** A word's taps are learned one commit later (`labelPendingTaps`, `NativeKeyboardGridView.swift:1669`)
  and dropped if the next word's joint fix changes it (`onEarlierWordRevised`). Before, joint fixes would have taught
  it from words that weren't what the user meant.

### 7.3 Results

**Probe sentences**, typed key by key through the real view model. Before is `main` + counters (bfe8a23); after is the
branch head.

| Typed | Before, host in step | Before, host 1+ keystrokes behind | After, host in step **and** 1 or 3 keystrokes or 1/2/5/9 proxy calls behind |
|---|---|---|---|
| thsi si a tset | this is a test | *unchanged* | this is a test |
| i wnet ot teh sotre yesterdya | I went to the store yesterday | *unchanged* | I went to the store yesterday |
| can yuo sned me teh | can you send me the | *unchanged* | can you send me the |
| teh meetign got moevd | the meeting got moved | *unchanged* | the meeting got moved |
| waht tiem si teh moive | what time is the movie | *unchanged* | what time is the movie |
| thnaks for lettign me konw / pleaes cal me bakc / i jsut gto hoem / wehre did yuo prak teh car / taht soudns liek a graet paln / dont froget ot bring yuor jakcet | all correct | *unchanged* | all correct |
| pleasr senf the (taps squarely on the wrong keys) | pleaser sent the | — | **please send the** |
| i wiill bw witjing (same) | I will bw waiting | — | **I will be waiting** |

Still wrong, reported but not gated, and unchanged before and after:
- "can yuo sned me teh fiel" ends in "fuel": there is no right context.
- "hwo aer yuo" → "who are you": the model prefers "who are" until "you" arrives, which is Stage 3.
- "food lcuk" stays: it is 2.9 nats short of the 5 needed to replace a real word.
- "to thre" → "to the".
- "movie strat" → "star".

**Replay benchmark** (synthetic thumb taps through the real grid; `TypingReplayTests`). Fix rate = typo words that came
out right, by the length of the run of adjacent typo words. "Multi-word noise" adds omissions 1.5%, neighbour-key
insertions 1%, transpositions 0.7% and doubled letters 0.5% per letter, plus a forced run of 2–3 typo words in half
the sentences.

| Set | | WER | False corr. | Run 1 | Run 2 | Run 3+ | Runs 2+ | Real-word typos | Non-word typos | Space p95 |
|---|---|---|---|---|---|---|---|---|---|---|
| Test, multi-word noise, seeds 41–43 (gated) | before, host in step | 21.56% | 34 | 84.6% | 68.9% | 70.6% | 70.1% | 17.0% | 79.6% | 6.5–8.1 ms |
| | before, host 2 keys behind | 50.34% | 69 | 28.4% | 17.6% | 16.5% | **16.8%** | 4.5% | 21.2% | 3.3–3.5 ms |
| | **after, either host** | **19.84%** | **34** | 85.8% | 72.5% | 74.2% | **73.7%** | 23.4% | 82.2% | 7.3–7.7 ms |
| All 190 sentences, multi-word noise, 5 seeds | before | 21.05% | 94 | 81.7% | 73.4% | 69.4% | 70.6% | 17.1% | 78.9% | 7.0 ms |
| | **after** | **19.42%** | **87** | 83.3% | 76.1% | 73.3% | **74.1%** | 26.3% | 81.3% | 7.2 ms |
| Test, substitution noise only, 10 seeds | before | 11.15% | 169 | 86.8% | 85.2% | 87.2% | 86.1% | 42.3% | 89.5% | 7.0 ms |
| | **after** | **10.60%** | **155** | 87.8% | 86.1% | 89.3% | **87.4%** | 48.7% | 90.3% | 6.1 ms |
| Test, gated set (seeds 23–25) | before | 11.58% | 55 | | | | | | | 6.4–7.2 ms |
| | after | 11.20% | 54 | | | | | | | 6.3–7.1 ms |
| Clean text (all 190 sentences at key centres) | before / after | 0 changed words of 1,271 | | | | | | | | |

**Timing** (iPhone 17 Pro simulator, Debug, M-series Mac; `PerformanceBenchmarks` and the replay):

| Benchmark | Before (old one-word look-back) | After |
|---|---|---|
| `joint.pairDecision(prefetched)`: pair scoring once the previous word's candidates are prefetched | 0.10 ms, p95 0.20 ms | **0.36 ms, p95 0.56 ms** |
| `joint.pairDecision(cold)`: candidate search on main too | 1.75 ms, p95 5.8 ms | 2.9 ms, p95 4.3 ms |
| `viewModel.spaceTap(adjacent typos, warm)` | 0.80 ms, p95 1.76 ms | 1.00 ms, p95 1.93 ms |
| `viewModel.spaceTap(personal 4000, warm)` | 0.76 ms, p95 1.67 ms | 0.68 ms, p95 1.10 ms |
| `viewModel.spaceTap(personal 4000, cold)` | 1.47 ms, p95 7.1 ms | 3.35 ms, p95 4.9 ms (noisy run to run) |
| Replay space tap p95 (cold: nothing prefetched) | 6.4–8.1 ms | 6.3–7.7 ms; budget ≤ 8 ms |

- Without the 2.1 cap on the search cost, the cold replay p95 was 13–14 ms with the same accuracy. The cap is what
  keeps it in budget.
- Memory: the shadow (≤ 512 characters + 96 edits, about 10 KB), up to 8 more revert records and transient
  candidate arrays. Well under the 100 KB budget.

**Tests.**
- New `AereKeyboardTests/MultiWordAutocorrectTests.swift` (20 tests). It uses a `LaggingDocument` subclass of
  the `MockDocument` in `AutocorrectBehaviorTests`: lag by keystrokes, or by single proxy calls that can stop in the
  middle of a correction's deletes. It covers:
  - the probes, with the host in step and lagging;
  - adjacent typos, including ones with aimed taps;
  - clean sentences, with the host in step and lagging;
  - text before the window, picked, learned and reverted words;
  - a diverged host, the 48-character cap;
  - per-word backspace and revert chip, also on a retroactively fixed word;
  - late notices, kept and reset;
  - the counters.

  Each test uses its own in-memory personal model and rejects no word twice, so nothing depends on the simulator's
  learned-word dictionary.
- `TypingReplayTests`: edit noise and burst mode (`EditNoise`), a lagging host (`hostLag`), multi-word metrics
  (`MultiWordStats`), the gated `testReplayMultiWordTypos` and `testReplayCleanTextIsUnchanged`, the on-demand
  `REPLAY_EVAL` (10 seeds) and `REPLAY_TUNE_JOINT` tests, and `REPLAY_TRACE` to print the taps of one sentence.
- Gates:
  - multi-word false corrections ≤ 34 (no increase);
  - runs of 2+ fixed ≥ 72.5% with the host in step **and** two keystrokes behind (was 70.1% and 16.8%);
  - clean text unchanged.
- Changed existing test: `KeyboardFeaturesUnitTests.testStaleProxyContextSkipsDestructiveAutocorrectAndBlocksHyphenCorruption`.
  It required that nothing be corrected while the host lags, which is exactly what Stage 1 changes. It now checks
  that a host that is only behind gets the correct final text, and that a diverged host never gets a delete.
- The three `testRetroactiveFix…` tests and the accuracy table (132/132, held-out 40/46) pass unchanged.
- Opt-in XCUITest `testLiveKeyboardFixesSeveralTyposInARow` (`TEST_RUNNER_MULTIWORD_LIVE=1`, closed iPhone Duo):
  - It types "i wnet to teh sotre yesterdya" by key coordinates on the live keyboard and gets
    "I went to the store yesterday".
  - Found on the way, and the same before and after this work: on the live keyboard, two-letter transpositions go
    the other way ("ot" → "it", "si" → "so"), while the unit harness gives "to" / "is". It is worth a look, since it
    is a per-word issue.

### 7.4 Still needs a real iPhone

- **Confirm the lag hypothesis.** Type fast in Messages, Notes, Safari and WhatsApp, then read the `[Autocorrect]`
  lines in the Developer menu. `guardMiss` counts the commits the old code skipped and locked. `lagging` and
  `lateEchoKept` count what is now rescued. `diverged` and `lateReset` should stay rare. A high `diverged` count in
  one app would mean that host rewrites text in a way the shadow doesn't model yet.
- **Real lag shapes.** The fakes assume the host reports an earlier state of our own edits, applied in order.
  Check WKWebView fields (no-break spaces, smart quotes) and hosts that cut the context at a line break.
- **Latency.** The simulator numbers above are 1–3× faster than a device. The cold path (the next space arriving
  before the off-main candidate search lands) is the one to watch in the `Keystroke` / `[Perf]` lines.
- **Feel.** The bar shows ↩ "pleasr senf" after a joint fix; check that the earlier word changing is noticeable and
  easy to undo. Consider the optional light haptic from Stage 4.

## 8. Space-aware decoding (23 Nov 2026, branch perf-space-decoding)

Spaces caused about two thirds of the gap to Apple in the simulator benchmark: space taps that landed on c–m and
glued two words, and run-together words that were never split. The approach follows AOSP LatinIME (Apache-2.0;
ideas ported, no code), which treats the space key as part of every nearby tap and lets its trie search restart
from the root at a word end.

- **Grid** (`NativeKeyboardGridView`): the space bar competes with the lower part of the letter keys right above
  it and with the gap (`spaceBeatsLetters`): P(word ends) · P(tap | space) against P(goes on) · Σ P(tap | letter),
  found from the laid-out frames, so the user's own bottom row and the split layout work. The keycap centre never
  moves. In the gap under a letter that can't come next, the letters weigh their next-letter prior (the old gap
  rule). Taps in the gap above return, ".", ",", globe, emoji and 123 go to the letter above. Each letter tap's
  likelihoods gain a " " entry: the space bar's likelihood on the same scale.
- **Word end** (`TextPredictionEngine.wordEndProbability`): mixes in P(word ends | previous word) and floors a
  misspelled live prefix (0.15) instead of 0.03.
- **Decoder** (`AutocorrectDecoder.splits`): one trie walk finds every first word and its cost for each length of
  typed prefix; a second walk restarts from the root at every restart point at once (a skipped space, or a tap read
  as space at a price from its " " likelihood); a third allows three words ("willbevthere"). Each word may carry
  typos (up to the length gate, at most 1.0). Readings are scored with the language model.
- **Engine**: both words of a split enter the look-back window with their own typed letters and taps; the joint
  pass scores two-word readings on either side; backspace restores the typed token.

Replay harness (simulator, closed Duo grid). Dev = 60 sentences, seeds 11–13 (6-seed numbers for tuning in
`testTuneSpaceDecoding`); held-out = seeds 23–25.

| | Dev before | Dev after | Held-out before | Held-out after |
|---|---|---|---|---|
| WER | 10.69% | 6.68% | 11.20% | 8.45% |
| False corrections | 28 | 22 | 54 | 49 |
| Skipped spaces split | 11/26 | 21/26 | 20/47 | 35/47 |
| Errors in sentences with a space tap on a letter | 42 | 15 | 73 | 32 |

Cost: the split search is 1.6 ms median / 2.8 ms p95 per non-word in Debug (`decoder.splits/token`); the cold
space tap is unchanged (3.3–3.6 ms median, 5.2–5.5 ms p95, base 3.3–3.4 / 4.8–5.2); a letter tap is 0.03–0.05 ms.

## Sources

- Ouyang, Rybach, Beaufays, Riley. *Mobile Keyboard Input Decoding with Finite-State Transducers*, 2017. https://arxiv.org/abs/1704.03987
- Google Research. *The Machine Intelligence Behind Gboard*. https://research.google/blog/the-machine-intelligence-behind-gboard/
- Hard et al. *Federated Learning for Mobile Keyboard Prediction*. https://arxiv.org/abs/1811.03604; Xu et al. 2023 https://arxiv.org/abs/2305.18465; Liu et al. *Proofread* https://arxiv.org/abs/2406.04523
- Apple support: *Use Auto-Correction and predictive text*. https://support.apple.com/104995
- 9to5Mac, iOS 17 autocorrect. https://9to5mac.com/2023/06/05/ios-17-iphone-autocorrect/; MacStories iOS 17 review https://macstories.net/stories/ios-and-ipados-17-the-macstories-review/9; MacRumors https://www.macrumors.com/guide/ios-17-keyboard
- Jack Cook. *A look at Apple's new Transformer-powered predictive text model*. https://jackcook.com/2023/09/08/predictive-text.html
- Apple ML Research. *Introducing Apple's On-Device and Server Foundation Models*. https://machinelearning.apple.com/research/introducing-apple-foundation-models
- FUTO Keyboard docs. https://docs.keyboard.futo.tech/print
- SwiftKey neural LM (2016). https://www.engadget.com/2016/09/15/swiftkey-android-neural-network-update/
- KeyboardKit Pro. https://github.com/KeyboardKit/KeyboardKitPro
- Hagiwara & Mita. *GitHub Typo Corpus*, LREC 2020. https://aclanthology.org/2020.lrec-1.835
- Palin et al. *How do People Type on Mobile Devices?*, MobileHCI 2019. https://userinterfaces.aalto.fi/typing37k
- Hex (MIT), local clone, origin/dev @ ae1cdf7: `ios/HEXShared/FullKeyboard/TypingDecoder.swift`, `Autocorrect/AutocorrectEngine.swift`, `Engine/FullKeyboardEngine.swift`.
- Earlier Aere study: `docs/research/autocorrect-comparison.md`.
