# Autocorrect, key resolution and prediction: Keyfold vs Hex vs Gboard

Read-only study, 21 Nov 2026. Keyfold = `feat/native-ios-keyboard` @ f59f80c. Hex = the shallow clone at
`scratchpad/hex` (MIT). Gboard = public papers and blog posts only, with sources cited inline.

---

## 1. Keyfold today

### 1.1 Pipeline at a glance

```
touch-down point ──► NativeKeyboardGridView.hitTestKeyIndex
                      └─ applyPrefixSeamBiasIfApplicable: Gaussian(tap|key) × P(next letter | prefix)  (decides the LETTER typed)
                      └─ letterLogLikelihoods(at:) → per-tap {letter: log P(tap|letter)}, normalized  (sent to the engine)
letter inserted ─► KeyboardViewModel.handleCharacterTap → activeWordTaps; scheduleSuggestionRefresh
                   └─ TextPredictionEngine.computeSuggestionsAsync → background AutocorrectDecoder.analyze (cached per word|ctx|taps)
space/punct/return ─► KeyboardViewModel.commitActiveWord
                      ├─ TextPredictionEngine.retroactiveCorrection (previous word, joint rescoring / merge)
                      └─ pendingAutocorrect (the .autocorrect slot of suggestions()) → delete + insert + recordAutocorrect
```

### 1.2 Language model (`LanguageModel.swift`, `tools/build_language_model.py`)
- One mmap'd file `en_US.kbdict` (5.6 MB, `NSData(.alwaysMapped)`, clean pages, < 2 MB dirty checked by a test).
- Vocabulary: AOSP `en_US_wordlist.combined` filtered by SCOWL ≤ 70, capped at 60,000 (UInt16 ids), plus a
  roughly 70-word hand chat supplement (lol, gonna, idk, …). Offensive flag (known but never suggested), cased display forms.
- Unigram: AOSP `f` linearly calibrated to corpus ln P, blended 0.75 AOSP + 0.25 corpus, quantized at 1/12 nat in a u8.
- Bigram/trigram: counted from **Leipzig eng_news_2024_1M** (news register). Bigram min count 3 (≤ 5000/row);
  trigram contexts need count ≥ 40, trigram count ≥ 4, ≤ 24 per row; top-8 next-word list per word.
  **Stupid backoff** (ln 0.4) trigram → bigram → unigram. The decoder treats sentence-start rows as "no context"
  because news sentence starts ("Going forward", "The company") are the wrong register.
- Byte trie with per-subtree best unigram (best-first completions); first/last-letter swipe index sorted by length.

### 1.3 Error (channel) model (`AutocorrectDecoder.swift`)
Weighted Damerau-Levenshtein in ad-hoc "cost units". The LM is added as **λ = 0.12 units per nat**, so one
unit ≈ 8.3 nats.

| Edit | Cost |
|---|---|
| Substitution, with tap geometry | typed letter: `min(0.30, 0.10·Δ)`; other letter: `min(1.65, 0.12 + 0.35·Δ)`, with Δ = the letter's spatial log-lik deficit vs the best letter for that tap (nats) |
| Substitution, no geometry | 0 same key; `0.40 + 0.15·d` adjacent (d ≤ 1.45 pitch); 1.25 up to 2.35; 1.65 farther; 1.40 non-letter |
| Insertion (key the user missed) | apostrophe 0.25, doubled letter 0.45, vowel 0.60, other 0.90 |
| Deletion (extra typed key) | repeat of previous key 0.35, adjacent to a neighbour 0.65, else 1.05 |
| Transposition | 0.55 |
| Missed space (split) | 0.45; bottom-row c/v/b/n/m hit instead of space 0.60 |

Implied weighting: a spatial nat costs 0.35 units and an LM nat costs 0.12, so **space is weighted about 2.9× the
LM** (LM weight ≈ 0.34 relative to spatial). The tap Gaussian is σx = 0.40 key pitch and σy = 0.38 row pitch,
fixed and centred on the visual key centre, normalized over nearby letters (|dx| < 3.6σ, |dy| < 3σ). It uses the
**touch-down point**.

### 1.4 Candidate generation
- `corrections()`: exhaustive DFS over the trie that carries one DP row per depth (full DP, so **any number of
  edits** within `maxCost`; depth ≤ m+5, m ≤ 24). Pruning: row-min > maxCost, and a best-first bound
  (rowMin + λ·subtree-best-unigram, slack 1.0 over the 10th best). Survivors are re-scored with the context LM:
  `score = channel + 0.12·(−ln P(w | w−2 w−1))`. Offensive words are excluded, and all-caps acronyms are excluded unless exact.
- `splits()`: every split point where both halves are words with ln P ≥ −14.5 (a lone half only "a"/"i"), at
  0.45. Also c/v/b/n/m-as-space at 0.60. Scored with P(left|ctx)·P(right|left).
- `completions()`: top unigram words under the prefix plus every stored bigram successor of w−1 inside the
  prefix's id range, ranked by context log prob. **Exact prefix only** (no fuzzy completion from corrected prefixes).
- `nextWords()`: trigram row (when w−2 is known), then the bigram top-8. Fallbacks: "the/to/and", "I/The/Hey".

### 1.5 Decision logic (`TextPredictionEngine.activeWordSuggestions`, in order)
0. Non-prose context (preceded by a digit or `@#/\:._-`) is never corrected.
1. UILexicon text replacement → autocorrect slot.
2. Standalone "i" → "I" (unless session-ignored).
3. Single letters: never. Short ALL-CAPS (≤ 5, not caps-lock): never. Mixed-case identifiers: never. "THe" → "The".
4. Context contractions (ill/id/lets with predecessor lists).
5. ~150-entry `unconditionalFixes` table (contractions, inthe/alot splits, teh/recieve…) → autocorrect.
6. Brand/day/month capitalisation table.
7. 4+ repeated letters ("heyyyy") are never corrected.
8. LM decode. **A literal in the 60k vocab, the lexicon, learned words, or accepted by `UITextChecker` is never
   autocorrected at space.**
9. OOV literal: take the best ranked correction or split with `channelCost ≤ maxAutocorrectCost(len)`
   (len ≤ 2: 0.65, 3: 0.95, 4: 1.25, 5: 1.55, 6: 1.75, ≥ 7: 2.15). For 2-letter tokens the candidate also needs
   ln P ≥ −8. Before applying, it re-checks `UITextChecker` validity synchronously. A capitalised word mid-sentence (a name) or an
   ignored or learned word is only offered, never forced. Otherwise the strip is "literal", then candidates within
   gate + 0.6, then completions.

Note the gate is an **absolute channel-cost threshold**. It is *not* a margin between the best reading and the
literal, and the literal gets no score of its own (no character-level or OOV cost). The LM only ranks candidates.

### 1.6 Multi-word handling
- Missed space ("thecat", "thisbis"): scored alongside single-word corrections.
- **Retroactive (post-)correction** (`retroactiveCorrection`). It looks back one word, in the same sentence, across a single
  space, only when the document still ends with exactly what Keyfold inserted. The previous word must not be locked, learned, ignored, capitalised mid-sentence or ALL-CAPS.
  - Merge: both typed pieces are fragments and their concatenation is a word ("th e" → "the", "wh ich").
  - Joint rescoring: candidates for word −1 need a **stored bigram (cand, current)**. When word −1 was a real word,
    they also need a stored bigram (w−2, cand). They need joint gain ≥ 0.5 units (OOV) or ≥ 0.9 units (≈ 7.5 nats, real word), and a channel cost
    ≤ 0.75 when replacing a real word. ("tye cat" → "the cat", "I lobe you" → "I love you".)
- Committed-word window: 3 words. Any non-space trigger clears it.

### 1.7 Key resolution (`NativeKeyboardGridView.applyPrefixSeamBiasIfApplicable`)
Probabilistic hit-testing that changes *which letter is typed*:
- Only on the letters page, mid-word, and outside the hit key's central zone (|dx| < 0.22 pitch, |dy| < 0.25 pitch is never overridden).
- Prior = `TextPredictionEngine.nextLetterPrior(prefix)`: for each trie child, exp(best-unigram-in-subtree),
  normalized, with 15% mixed from learned/lexicon words. When the prefix is dead: empty (no bias).
- Only re-targets when the directly hit letter's prior is < 0.03. Candidates are that row's letters when the tap is inside
  the row band. Score = Gaussian log-lik + ln((0.8·P(letter) + 0.2/26)·(1 − Pend)).
- Space-gap logic: a tap below the bottom letter row also competes with the space bar, weighted by
  `wordEndProbability` (0.5 if the prefix is a word, 0.25 for a dead prefix, 0.03 otherwise, capped at 0.9).

### 1.8 Swipe (`SwipeDecoder.swift`)
SHARK2-style. 64 resampled points in key units. Candidates come from the (first, last) letter buckets of the nearest ≤ 3 keys
each, length-filtered. Score = −loc²/(2·0.5²) − shape²/(2·0.11²) + 0.12·LM(trigram backoff), with a top-k bound
that skips the shape pass. No DTW and no use of timing (pauses or corners). The best word is inserted and the next 2 go to the strip.
Delete removes the whole swiped word.

### 1.9 Learning and revert UX
- `learnedWords` (App Group): permanent after **one** tap on the quoted literal or the revert chip. Also `UITextChecker.learnWord`.
- `sessionIgnoredWords`: after backspace-revert.
- UILexicon: contacts and text replacements as words, plus replacement shortcuts.
- No user n-grams, no learned touch offsets, no learning from accepted corrections or picks, no frequency of use.
- Revert: the first backspace right after an autocorrect restores the original (`tryRevertLastAutocorrect`) and
  session-ignores it. The bar shows `↩ "orig"` in slot 1 after an autocorrect, and also when the cursor backspaces onto a recently
  corrected word (last 8 records). Tapping it restores the word and **learns it permanently**. Retroactive fixes revert as a unit.
- Privacy mode (password, code, card fields): nothing is learned or remembered.

### 1.10 How it is tested today (`AutocorrectBehaviorTests.swift`)
- `testLanguageModelAccuracyTable`: about 170 hand-written cases in categories (adjacent-key, transposition,
  missing/extra letter, retroactive, space-repair, contraction, keep-valid, keep-name, keep-nonprose). **All must pass.**
- `testHeldOutAccuracy`: about 45 held-out cases, floor 85%.
- Latency: under 5 ms on average per keystroke across a 50-keystroke sequence, plus decoder latency tests.
- **Gap:** the tests type characters with `handleCharacterTap(String)`, so **no tap geometry flows**. The Gaussian
  channel, the seam bias and the space-gap logic are never measured for accuracy. They are small, curated, and
  partly tuned on. There is no false-correction rate, no WER, and no keystroke-savings number.

---

## 2. Hex (ios/HEXShared/FullKeyboard, MIT)

### 2.1 Model (`HEXKeyboard/TypingModel/en.hextm`, `scripts/build-typing-model.py`)
- Format "HXTM" v3, mmap'd read-only. About 3.6 MB per language (hard cap `MAX_BYTES = 3,600,000`).
- Built from **Google Books Ngram v3 (1980–2019, CC BY 3.0)** unigrams and bigrams, restricted to SCOWL ≤ 70 (en)
  or RLA-ES (es). English: 86,133 words and 417,480 word pairs (pairs need ≥ 2,000 occurrences). **No trigrams.**
  Costs are −ln p in 1/8 nat (u8). Separate models ship for es, de, nb, fr, it.
- Extra lists: `<lang>.valid` (real words outside the model, with costs, for example 45,303 English spellings),
  `<lang>.capitals` (capitalisation shares), `never-suggest.tsv` (LDNOOBW-derived slur and swear lists, with pair blocks).

### 2.2 Decoder (`TypingDecoder.swift`, "Spatial autocorrect", on by default)
- Everything is in **nats**. Per tap, each letter costs `0.5·((dx/σx)² + (dy/σy)²)` minus the best letter's cost, with
  **σx = 0.29·pitch and σy = 0.26·row pitch** (tuned on dev sentences; much sharper than Keyfold's 0.40/0.38). Centres are optionally shifted
  by learned per-key offsets. Accented letters cost their base key + 1.0.
- Search: a layered **beam (48)** over the sorted word list, narrowing id ranges letter by letter (like a trie).
  `maxEdits = 1`: deletion 7, insertion min(4, gap)+7, transposition 5. Apostrophes are free ("dont" → "don't").
  Letter choices per tap are pruned at `maxTapCost` 9.
- LM: bigram with stupid backoff (0.92 nats + unigram), weight **1.0 for English** (1.25 default).
- Literal scoring: the literal gets its own spatial cost + LM cost. An OOV literal costs a flat **22 nats**, or 15 nats when
  `UITextChecker`, learned words or the shorthand list accepts it, and 11 nats for one of the user's own words.
- **Decision: replace only if `literalCost − best.cost ≥ margin`**, with margin 2 nats for a non-word and **7 nats
  when the literal is a word** (so real-word errors are corrected, conservatively). Accent-only changes use a 2-nat margin.
- Space repair: split readings (substitution-only halves). A bottom-row upper-half tap can be read as a missed space (cost 5 + 0.25 ×
  how much nearer the row than the bar). A space tap can be read as a letter ("deli ate" → "delicate", `mergeReach` 3).
  Fallbacks for runs that are no word: word + one slip ("specialchsracter"), and a DP segmentation into 3–6 words
  ("seeyoutomorrow").
- Before the search: rule tables (contractions and unambiguous typos), as in Keyfold. Porting those tables to Android was worth
  −231 of 298 errors in their benchmark.
- Prediction: the strip gets the top-3 readings. Completions come from unigram + bigram on the prefix range. Next words come from the bigram row.

### 2.3 Personalization
- **Learn how I type** (`TypingJournal`, App Group JSON, on by default). It stores per-key tap offsets and word-level pairs
  (≤ 1 word of context). A typo fixed the same way **twice** becomes a fix on space (only a suggestion when the literal is
  a real word). An autocorrection turned down **twice** never applies again.
- Offsets are used after ≥ 20 taps on a letter, shrunk by n/(n+20).
- **Adaptive touch** (experiment, off). Per-key sums in 4 rotating bins of 200 labelled taps, per context (posture,
  orientation, split, side) and 2 grip profiles. A tap is labelled only once the next word shows the word stood. Used only after 400
  taps over 3 sessions *and* while it fits recent taps better (per-tap log-lik). A safety guard applies only corrections that
  the stock centres would also make.

### 2.4 Accuracy numbers (as reported in the Hex README files; synthetic taps)
- Benchmark: **2,000 held-out Tatoeba sentences per language** (13,870 English reference words). Taps are sampled from
  a Gaussian with a **measured per-key offset and per-row SD** (from real typing logs). 2% of spaces are missed, and space taps that land on
  a letter type that letter. Tuning used a separate 300-sentence dev set.
- English WER: **raw hit keys 33.8%** → iOS decoder (same model, no offsets) 8.39% → iOS "today" **5.75%**
  (README build #2180; another section reports 5.24%, then 5.16% with an Adaptive touch profile, 16 fixed and 5 broken). Android with the same
  model: 5.10%. Spanish: about 8–9%. Strip hits: about 13.2k of 13.9k words appear in the strip once typed.
- Swipe: top-1 **97.1% (en)** on held-out synthetic swipes, versus 94.9% without the turn and pause features. Decode p50 0.91 ms and p99 2.85 ms (M5 Max).
- Neural model in the keyboard: the dictation cleanup tagger (**Core ML, CPU only, int8**) loads in about 150 ms, runs in about 3 ms per
  sentence (p95 < 8 ms), and adds **about 3 MB** of footprint. The GPU added 30 MB and was rejected. This is a useful datapoint for our extension.

### 2.5 Replay benchmark methodology (`ios/benchmark/typing-replay`, `HEXMobileTests/TypingReplayTests.swift`)
- `convert.py` converts public datasets into a JSON of sentences with taps or gestures on a **normalized grid**: x 0…1 across the top
  row (q centre 0.05, p 0.95), y 0…1 across the three letter rows (centres 1/6, 1/2, 5/6), and y > 1 for the space bar. Times are relative.
  - **Vertanen & Kristensson "Noisy Typing on QWERTY"** (IUI, CC BY 4.0, Zenodo 24225302): real noisy taps.
  - **Google "Tap Typing with Touch Sensing Images"** (CC BY 4.0): real taps, `was_deleted` dropped.
  - **FUTO swipe** (MIT, HF `futo-org/swipe.futo.org`) and **How We Swipe** (Leiva et al. 2021, MIT): swipes.
- The test drives the **real keyboard engine** (key plane → decoder → spacing) with the recorded touches. It keeps inter-word timing
  (clamped), aligns output to reference words, and prints one `TYPING-REPLAY …` line per source. The line reports total words, OOV share,
  accuracy, all-words accuracy, taps, skipped, clamped, and decode p50/p90.
- Synthetic sets: Tatoeba sentences with a sampled tap model (above), split into dev and test, with seeds fixed per language.
- Caveats Hex lists: deleted taps are invisible (TSI), geometry is inferred for some datasets, and numbers move between iOS versions
  because `UITextChecker` changes.

---

## 3. Gboard (public record)

| Topic | What's published | Source |
|---|---|---|
| Framework | Decoding = on-the-fly composition **C ∘ L ∘ G** of weighted FSTs. C is a bi-key context-dependency/spatial transducer, L is a key→word lexicon (optional apostrophes and repeated keys, an **optional space** symbol so missed spaces and multi-word gestures decode), and G is a low-order **n-gram LM over a ~64K curated vocab**. Look-ahead composition filters, **beam search**. LM budget "5 to 10 MB". Key-press feedback within about 20 ms. | Ouyang, Rybach, Beaufays, Riley 2017, [arXiv:1704.03987](https://arxiv.org/abs/1704.03987) |
| Spatial model | "Typically a Gaussian distribution centered on each key center" for taps. Gesture: minimum-jerk or an RNN. **Later replaced** with a learned **neural spatial model (LSTM + CTC)** mapping raw touch points to keys, trained on interaction signals (reverted autocorrections as negatives, suggestion picks as positives), compressed to be 6× faster and 10× smaller. It gave **about 15% fewer bad autocorrects and 10% fewer wrongly decoded gestures** (offline). | [Machine Intelligence Behind Gboard (2017)](https://research.google/blog/the-machine-intelligence-behind-gboard/); Alsharif et al., ICASSP 2015 (LSTM gesture decoding) |
| Edits | Substitutions come from the spatial distribution. **Deletions** skip one lexicon arc per frame (an epsilon arc weighted by P(omission)). **Insertions** consume a tap without advancing. | arXiv:1704.03987 §4.1 |
| Autocorrect decision | "When the score of the best suggestion exceeds that of the literal by some margin, the literal is replaced". The literal is scored with a **character-level model** so OOV words compete, and there is an **extra cost for correcting away from a valid word** ("you're far" → "fat"). | arXiv:1704.03987 §2, §4.1 |
| Literal decoding | The lexicon has per-key "literal words" with their own LM subgraph, so arbitrary strings are hypotheses. | §4.3 |
| Completions and predictions | Completions are computed for **every hypothesized prefix in the beam** (fuzzy), with the LM at that state. Next word comes from the highest-order n-gram state, with caching. | §4.4 |
| Post-correction | Revise the previous word(s) with new evidence. **Tap WER 6.31% (baseline) → 5.78% (FST) → 5.07% (FST + post-correction). Gesture 11.90 → 11.51 → 9.20%.** Kept conservative: small window, high confidence. | §4.5, Table 1 |
| Personalization | **Dynamic LMs** (user n-grams, contacts) applied by on-the-fly lattice rescoring. User OOVs are spliced in via a char→word transducer. "One rarely needs more than 100K words … but the right 100K." | §5.1 |
| Neural LM | Next-word prediction: **CIFG-LSTM, 1 layer of 670 units, 96-d tied embeddings, 10K vocab, 1.4M params, 1.4 MB quantized** (TFLite). Top-1/top-3 recall: n-gram 13.0/22.1% → server CIFG 16.5/27.1% → federated 16.4/27.0% (logs). On client caches top-1 is 12.5 → 15.0 → 15.8%. Live: impression recall 5.24 → 5.82% top-1, **CTR +10%** (2.13 → 2.35%). Federated training ran 3000 rounds, 600M sentences, 1.5M clients. | Hard et al. 2018, [arXiv:1811.03604](https://arxiv.org/abs/1811.03604) |
| Neural LM roles today | The same 1-layer CIFG family (2.4M / 4.4M / 6.4M params for 10K / 20K / 30K vocab) powers **NWP, Smart Compose and On-The-Fly rescoring** of candidates before commit. More than 20 (later more than 30) production LMs are trained with **DP-FTRL federated learning** (ε 0.994–13.69). | Xu et al., ACL Industry 2023, [arXiv:2305.18465](https://arxiv.org/abs/2305.18465); [Google Research blog, Feb 2024](https://research.google/blog/advances-in-private-training-for-production-on-device-language-models/) |
| Pretraining data | Public LLMs filter and synthesize "user-like" text for pretraining the on-device LMs: **+19.0% / +22.8% relative NWP accuracy** versus standard public data. | Wu et al. 2024, [arXiv:2404.04360](https://arxiv.org/abs/2404.04360) |
| Federated learning, general | FedAvg across devices; OOV-word discovery (Chen et al. 2019, arXiv:1903.10635); federated n-gram LMs (Chen et al. 2019, arXiv:1910.03432). | [FL blog 2017](https://research.google/blog/federated-learning-collaborative-machine-learning-without-centralized-training-data/) |
| LLM proofread | "Proofread": sentence- and paragraph-level fix in one tap from a **server-side** LLM (PaLM-2-XS class, SFT + RL, quantized, speculative decoding), launched on Pixel 8. Later reports describe on-device Gemini Nano. It is an explicit action, not per-keystroke. | Liu et al., ACL 2024 demo, [arXiv:2406.04523](https://arxiv.org/abs/2406.04523) |
| Overall | The FST decoder "cut decoding latency by 50%" and "reduced the fraction of words users manually correct by more than 10%". | 2017 blog |

Not public: exact margins, spatial-model personalization details, and how the neural spatial model combines with the
FST at runtime today.

---

## 4. Comparison

| Component | Keyfold | Hex | Gboard |
|---|---|---|---|
| Vocabulary | 60k (AOSP ∩ SCOWL + chat list) | 86k en (Google Books ∩ SCOWL) + 45k validity list | ~64K–100K curated, per language |
| LM | Uni/bi/**tri**-gram, Leipzig news, stupid backoff, 5.6 MB mmap | Uni/bigram, Google Books 1980–2019, stupid backoff, 3.6 MB mmap | n-gram FST (G), plus CIFG-LSTM (1.4–6.4M params) for NWP and OTF rescoring |
| LM register | News (sentence starts disabled) | Books | Real typing data (federated) + LLM-synthesized pretraining |
| Spatial model | Fixed Gaussian σ 0.40/0.38 pitch on the visual centre | Gaussian σ 0.29/0.26 (tuned), optional learned per-key offsets, accents | Gaussian → **learned LSTM-CTC neural spatial model** |
| Units | Heuristic cost units, λ = 0.12/nat (spatial ≈ 2.9× LM) | Nats throughout, LM weight 1.0 | Probabilistic (weighted FST costs) |
| Edits | Full weighted DL, multiple edits, context-dependent ins/del costs | ≤ 1 edit (7/7/5 nats) | Deletion, insertion and substitution in the FST; beam |
| Search | Trie DFS + DP rows, best-first bound | Beam 48 over sorted word list | Beam over C∘L∘G, incremental |
| Literal score | None (OOV vs gate) | Spatial + LM, OOV 22/15/11 nats | Character-level literal model |
| Auto-apply rule | OOV literal and channel ≤ length gate (0.65–2.15); valid words never at space | best beats literal by 2 nats (OOV) or 7 nats (word) | Best beats literal by a margin, extra cost for leaving a valid word |
| Real-word errors | Only retroactive, with bigram evidence | At space with a 7-nat margin, plus revision of the word before | Margin + post-correction |
| Space repair | Split (0.45), c/v/b/n/m as space (0.60), merge "th e" retroactively | Split, bottom-row-as-space, space-as-letter, word+slip, 3–6 word segmentation | Optional space in the lexicon (any number of words) |
| Post-correction | 1 word back, joint bigram rescoring, merge | Word before revised (bilingual and accent too) | Yes; tap WER 5.78 → 5.07% |
| Key resolution | Gaussian × next-letter prior re-targets seam taps, space-gap logic | "Likelier next letter claims up to 5 dp of its neighbour's touch area" | Not published (decoder-level) |
| Completions | Exact prefix: unigram + bigram successors | Exact prefix: unigram + bigram | Fuzzy, from every beam prefix |
| Next word | Trigram → bigram top lists | Bigram row | CIFG-LSTM |
| Personalization | Learned words after 1 tap/revert, session ignore, UILexicon | Journal: offsets after 20 taps, fix learned after 2, rejection after 2, Adaptive touch grip profiles | Dynamic user LMs, contacts, federated global models |
| Swipe | SHARK2 location + shape + LM | SHARK2 + DTW on top 80, turns/pauses, endpoint terms (97.1%) | LSTM-CTC on the FST |
| Benchmark | Hand tables (~215 cases), no taps | 2,000-sentence synthetic Tatoeba + 4 public real-touch datasets, WER and strip hits | Internal logs, live A/B, a 3k-word lab set |
| Reported WER | n/a | 5.2–5.75% (synthetic), raw 33.8% | 5.07% (lab tap set) |

---

## 5. Recommendations for Keyfold (ranked)

Constraints: iOS keyboard extension with a ~48–60 MB jetsam limit (currently ~23 MB), on-device only, App Store
safe, Swift. "Accuracy gain" estimates are informed guesses until item 1 exists; that is the point of item 1.

### 1. Build a replay accuracy benchmark first (prerequisite for everything below)
- **Why:** none of the current tests exercise tap geometry, and every threshold was tuned by hand on the same
  ~170 cases. Hex's methodology is directly reusable (MIT; credit it).
- **Data:**
  - Synthetic: Tatoeba English sentences (CC BY 2.0 FR). Use a 300-sentence dev split and a 2,000-sentence test
    split, both fixed-seed. Sample taps from a 2D Gaussian per key with a **per-key offset and per-row SD** (start
    from Hex's measured meta, then from our own `TouchTelemetry` once the user opts in). Miss 2% of spaces; a space
    tap that lands on a letter types it.
  - Real: Vertanen noisy typing (CC BY 4.0) and Google TSI taps (CC BY 4.0). Swipe: FUTO swipe and How We Swipe (MIT).
    Reuse Hex's `convert.py` grid normalization (x 0…1 over the top row, y 0…1 over the letter rows, y > 1 space).
  - Add a chat-register set: a few hundred hand-written messaging sentences (slang, names, URLs) to catch over-correction.
- **Harness:** `AereKeyboardTests/TypingReplayTests.swift`.
  - Build a `NativeKeyboardGridView` at 393/402 pt.
  - Map normalized points to the grid's real key frames and drive the real path: `hitTestKeyIndex` (seam bias
    included) → `letterLogLikelihoods` → `KeyboardViewModel.handleCharacterTap`/`handleSpaceTap`. A small
    `#if DEBUG` hook is needed, because hit testing is private.
  - Read the fake document's text.
  - Set datasets through env vars like Hex (`TEST_RUNNER_KF_TAP_REPLAY`), and keep them out of the repo.
- **Metrics:**
  - **WER after autocorrect**, and raw-key WER as the floor.
  - **False-correction rate**: literal typed exactly right (each tap's nearest key = intended letter) but output ≠ intended.
  - **Missed-correction rate**: literal wrong, correct word was in the strip, but not applied.
  - **Strip top-3 hit**: after the full word, after 2 letters, and as the next word.
  - **Keystroke savings rate**, simulating an ideal user who taps the strip when the intended word appears.
  - **Post-correction precision**: changes to the previous word that were right / all changes.
  - Decode latency p50/p95 and peak footprint.
  - Print one machine-readable line, and gate CI on not regressing WER or false-correction by > 0.2 points.
- **Cost:** 0 runtime. **Effort:** M (2–4 days). **Files:** new test plus `tools/typing-replay/` (convert, synthesize); a small debug hook in `NativeKeyboardGridView.swift`.

### 2. Replace the absolute channel gate with a literal-vs-best margin in nats
- Give the literal its own score: its spatial cost (0 when every tap's best key is the typed letter, otherwise the
  Δ deficits) + λ·LM, with a flat OOV cost (Hex: 22 nats, or 15 when `UITextChecker` accepts it). Apply when
  `literal − best ≥ margin` (≈ 2 nats OOV). Keep the length gate only as a sanity cap.
- Then allow **real-word correction at space** with a large margin (Hex: 7 nats; Gboard: extra valid-word cost),
  at first restricted to candidates with bigram evidence. Today "form"/"from" and "fat"/"far" style errors are fixed only
  retroactively.
- Convert the channel to nats: spatial weight 1, LM λ ≈ 1 (now effectively 0.34), edit costs ≈ ins/del 6–7,
  transposition 5. Then grid-search σ (Hex found 0.29/0.26 beat looser spreads) and λ on the dev split.
- **Gain:** probably the single biggest WER and false-correction lever. Hex's English WER dropped from 7.4% to about 5.2% largely from
  scoring and order changes on the same model. Expect fewer silly corrections into rare words and more fixes of
  common slips. **Cost:** ~0 memory or latency. **Effort:** S–M.
- **Files:** `AutocorrectDecoder.swift` (substitutionCost, insertion/deletion costs, `maxAutocorrectCost`, `analyze`
  returns the literal score), `TextPredictionEngine.swift` (`activeWordSuggestions` steps 8–9, `retroactiveCorrection` thresholds, `qwertyEditCost`).

### 3. Learned per-key touch offsets ("adaptive spatial model")
- Keep per-key running means and covariances of (tap − key centre) in key-pitch units, per orientation, width class and split.
- Label a tap only when its word **stood** (left as typed, picked from the strip, or kept by revert), following Hex's rule.
  Do not use autocorrected words or swipes, and never in privacy mode.
- Use a key's offset after ≥ 20 taps, shrunk by n/(n+20). Optionally fit σ per row. Guard: an offset-driven autocorrect must also clear the
  margin with stock centres, until the profile beats stock on recent taps (Hex's guard).
- **Gain:** modest on synthetic data (Hex: 5.24 → 5.16% WER). Larger on real thumbs with systematic vertical bias
  (unverified). It is also what Gboard's learned spatial model chases (−15% bad autocorrects). It improves seam key resolution, not only
  autocorrect. **Cost:** < 10 KB file in the App Group, negligible CPU. **Effort:** M.
- **Files:** `NativeKeyboardGridView.swift` (`spatialLogLikelihood`, `applyPrefixSeamBiasIfApplicable` centres),
  new `TouchModelStore.swift`, `KeyboardViewModel.swift` (labelling at commit), `TouchTelemetry.swift`.

### 4. Learn from behaviour, not single taps
- Rejection: Apple and Hex both need a correction **rejected about twice** before it is suppressed forever. Keyfold learns permanently
  after one revert or literal tap, which over-protects typos. Keep the session ignore after the first revert, then learn on the second.
- Positive: a typo the user fixes the same way twice (erase and retype, or strip pick) becomes a personal fix.
- User n-gram cache: count committed word pairs (non-private fields, hashed or plain in the App Group, capped at about
  20k pairs, about 200 KB). Interpolate into `logProb`, as Gboard's dynamic LM does. This fixes news-register next-word predictions for
  each user.
- **Gain:** next-word top-1 and false corrections on personal vocabulary. **Cost:** < 1 MB. **Effort:** M.
- **Files:** `TextPredictionEngine.swift` (`learnAndIgnoreWord`, `recordAutocorrect`), `AutocorrectDecoder.logProb`,
  `AppGroupConfig`, new `UserLanguageModel.swift`.

### 5. Fuzzy completions (complete from corrected prefixes)
- Reuse the DP-row trie walk. When the typed taps are exhausted at depth j with `cur[m] ≤ gate`, continue into the
  subtree best-first (per-subtree best unigram) and emit completions at cost `cur[m] + completion cost + λ·LM`. This is
  Gboard's "completions for every hypothesized prefix". "tge" then offers "there", "these" and "them".
- **Gain:** strip hits and keystroke savings while typing with slips. **Cost:** < 0.5 ms. **Effort:** M.
- **Files:** `AutocorrectDecoder.swift` (`corrections` / new `fuzzyCompletions`), `TextPredictionEngine.completions`.

### 6. Better n-gram data and smoothing (still mmap, still n-gram)
- Mix registers: Leipzig `eng_news` + `eng-com_web` + `eng_wikipedia` (CC BY 4.0), and/or Google Books v3 (CC BY 3.0,
  as Hex does). Re-enable sentence-start rows when they come from conversational text. Tatoeba (CC BY 2.0 FR) is small
  but conversational.
- Use interpolated modified **Kneser-Ney** with stored backoff weights instead of stupid backoff.
- Raise the bigram/trigram budget. The file is clean mmap memory, so 10–15 MB of extra n-grams costs about 0 dirty
  memory, only bundle size.
- Optionally add a validity list for real words outside the 60k (Hex's `.valid`) so `UITextChecker` IPC is rarely needed.
- **Gain:** next-word recall and real-word disambiguation. **Effort:** M. **Files:** `tools/build_language_model.py`, the
  `LanguageModel.swift` format (v2: backoff weights section), `AutocorrectDecoder.logProb`.

### 7. Generalize post-correction to a small lattice
- Keep the top 4 candidates (with channel cost) for each of the last 2–3 committed unlocked words, and run trigram
  Viterbi at each boundary. Rewrite only on a large margin. Keep today's guards (document suffix check, sentence boundary, locked
  words) and revert-as-a-unit.
- **Gain:** Gboard measured −12% relative tap WER from post-correction (5.78 → 5.07%). Keyfold already has the one-word,
  bigram-evidence version, so the extra gain is smaller. **Cost:** microseconds. **Effort:** M–L.
- **Files:** `TextPredictionEngine.swift` (`CommittedWord`, `retroactiveCorrection`, `didApplyRetroactiveCorrection`), `KeyboardViewModel.commitActiveWord`.

### 8. Swipe: DTW rerank plus timing features
- Rerank the top ~80 by DTW location distance. Add corner and pause evidence (slowdowns) and start/end key distance, as Hex
  does (+2.2 points top-1, 94.9 → 97.1%). Benchmark with FUTO and How We Swipe.
- **Effort:** M. **Files:** `SwipeDecoder.swift`, `NativeKeyboardGridView.swift` (timestamps in the path).

### 9. "Proofread" chip using Apple's on-device Foundation Models (the Gboard Proofread analog)
- The keyboard already calls Foundation Models for dictation cleanup (`DictationCleaner.swift`). Offer an explicit
  "Fix sentence" action for grammar and real-word errors (their/there, then/than). Do not run it per keystroke.
- **Cost:** the model runs out of process, so the extension's own memory barely changes. Latency is hundreds of ms, which is acceptable for an
  explicit tap. **Effort:** S–M. **Files:** `DictationCleaner.swift` (shared prompt path), the suggestion bar in `KeyboardView.swift`/`KeyboardViewModel.swift`.

### 10. Tiny neural LM (only after 1–7, and only if the benchmark says the LM is the bottleneck)
See §6.

Other small fixes worth doing along the way:
- The seam-bias threshold `prior < 0.03` plus a hard central zone is reasonable. Tune the 0.22/0.25 zone and λ = 0.2 on the replay.
- `wordEndProbability` is a 3-level step function. Use the LM's P(end | prefix): the unigram mass of the exact word ÷ the subtree mass.
- Add apostrophe-free matching as a decoder rule (free apostrophe insertion), so the contraction table can shrink.

---

## 6. Should we replicate Gboard's approach?

**No, not wholesale. Yes to its principles.**

- **FST decoder (C∘L∘G):** no. It needs an FST runtime (OpenFst is not Swift-friendly, so we would port or write one), a
  compiled graph and on-the-fly composition. For one language with 60k words, Keyfold's trie + DP + n-gram lookups already
  implement the same model: Gaussian substitutions, deletions and insertions, optional space, and literal decoding. Each word decodes in about 1 ms.
  What Gboard's design buys that Keyfold lacks is: (a) a **literal score and a margin rule** (item 2), (b) **fuzzy completions** (item 5),
  (c) **multi-word post-correction** (item 7), and (d) **dynamic user LMs** (item 4). All of these fit the current architecture.
- **Federated learning:** not applicable. There is no server, and on-device-only is a constraint. The local equivalent is
  per-user adaptation (items 3 and 4).
- **Neural spatial model (LSTM-CTC):** no. It needs large labelled touch corpora that we don't have. Learned Gaussian offsets
  (item 3) capture most of the per-user benefit at roughly zero cost.
- **Tiny on-device neural LM: worth a prototype later, not now.**
  - *Evidence for:* Gboard's 1.4M-param, 1.4 MB CIFG beat its n-gram by about 27% relative on next-word top-1 recall
    (13.0 → 16.5%) and +10% CTR live. The same family is used for On-The-Fly rescoring of correction candidates.
    LLM-synthesized pretraining added about 20% relative. Hex shows Core ML runs on CPU in a keyboard extension at about 3 MB footprint and about 3 ms per sentence.
  - *Cost estimate for Keyfold:*
    - Model: a 1-layer CIFG/LSTM with 512–670 units, 96-d tied embeddings and a 20k vocab is about 4M params,
      about 4 MB int8. Run it with Core ML on CPU, or plain Accelerate/BNNS matrix multiplies to avoid Core ML overhead.
    - Inference: one step per committed word (state carried), plus a 20k × 96 softmax projection ≈ 2M MACs, which is under 1 ms on
      A-series CPUs. For candidate rescoring, score only the top 8 ids (dot products), which is trivial.
    - Memory: +5–10 MB dirty (weights unless mmapped, activations, Core ML runtime). That fits the budget (23 → ~33 MB).
  - *Evidence against (for now):*
    - The gains Google reports are mostly **next-word prediction**, not autocorrect WER. Non-word typo correction is
      dominated by the channel model and the decision rule, where Keyfold's known weaknesses are.
    - Training requires a conversational English corpus with a clean license. That is the hard part: no user data, and
      OpenSubtitles and Reddit have murky provenance. LLM-generated synthetic chat (as Google did) is plausible, but check that
      model's terms for training use.
    - It adds a training and conversion pipeline, plus App Store size of about 4 MB.
  - **Verdict:** do items 1–7 first; they are cheap and measurable. Then prototype the LSTM as (a) a next-word predictor and (b) a
    rescorer of the top-k decoder candidates, interpolated with the n-gram (log-linear, weight tuned on the replay). Ship it only if the
    benchmark shows ≥ 10% relative improvement in next-word top-1 or ≥ 0.3 points WER at no cost to the false-correction rate.
    A bigger, conversational, Kneser-Ney n-gram plus a user n-gram cache (items 4 and 6) will likely capture a good part of the gap
    at zero dirty memory.

---

## 7. File index

- Keyfold:
  - `AereKeyboard/AutocorrectDecoder.swift`
  - `AereKeyboard/TextPredictionEngine.swift`
  - `AereKeyboard/LanguageModel.swift`
  - `tools/build_language_model.py`
  - `AereKeyboard/NativeKeyboardGridView.swift` (lines ~1393–1557)
  - `AereKeyboard/SwipeDecoder.swift`
  - `AereKeyboard/KeyboardViewModel.swift` (`commitActiveWord` ~663, revert ~709–760 and ~1008)
  - `AereKeyboardTests/AutocorrectBehaviorTests.swift` (accuracy table ~636–800)
- Hex:
  - `ios/HEXShared/FullKeyboard/TypingDecoder.swift`
  - `AutocorrectEngine.swift`
  - `TypingJournal*.swift`
  - `AdaptiveTouch.swift`
  - `ios/scripts/build-typing-model.py`
  - `ios/benchmark/typing-replay/{README.md,convert.py}`
  - `ios/HEXMobileTests/TypingReplayTests.swift`
  - `android/benchmark/typing/{README.md,synthetic_sets.py}`
  - `ios/README.md` ("Spatial autocorrect", "Replaying real typing")

---

## 8. What was implemented (2026-11-21) and measured

Benchmark: `AereKeyboardTests/TypingReplayTests.swift`. It uses 240 hand-written sentences: 60 dev for
tuning, 180 held-out test. Synthetic thumb taps (σ 0.27 × 0.26 pitch, +0.10 row pitch low, slightly inward, 2% missed
spaces) are driven through the real grid hit-testing → tap geometry → view model path, over 3 seeds. Raw-key WER is
34.7%, matching Hex's 33.8%, so the noise level is realistic. Run with
`xcodebuild test … -only-testing:AereKeyboardTests/TypingReplayTests`. Tune on dev with `REPLAY_TUNE=1`.

| Held-out test (2,616 words) | Before | After |
|---|---|---|
| WER after autocorrect | 14.26% | **12.35%** |
| False corrections (correctly tapped words changed) | 75 | **56** |
| Thumb that lands consistently low-right: WER with no learning → after learning on 120 sentences | — | **26.3% → 17.2%** |
| Space-tap decode p95 | 5.5 ms | 5.3 ms |

Changes:
1. **Replay benchmark**, with a CI gate in `verify.sh`: test WER < 13%, false corrections ≤ 62.
2. **Space-bar edge taps:** a low tap on c/v/b/n/m that lands in the space bar's hit area competes with the letter
   above. The decision uses geometry plus how likely the word is to end, not which letter comes next. This was the
   largest single source of errors ("comin g", "la ds").
3. **Word-end probability from the LM:** a word's own frequency against its continuations ("la" rarely ends;
   "the" usually does), instead of a flat 0.5 for any known word.
4. **Margin rule:** a non-word is corrected only when channel + λ·(−ln P) beats the literal's OOV score by a margin.
   Rare words now need cheaper edits than common ones. Tuned: OOV 3.4 units, margin 0.24.
5. **Real-word slips at space** ("me hack" → "back"): only for one-edit candidates with an attested bigram after
   the previous word, at a 0.6-unit margin. A small gain on synthetic taps, kept conservative.
6. **Learn How I Type:** per-key tap offsets (`TouchModelStore`), learned only from words that stood. Used after 20
   taps per key, shrunk by n/(n+20), capped at 0.35 pitch, and applied to both hit-testing and the decoder's tap
   likelihoods. Toggle in Typing › Learning.
7. **Personal language** (`PersonalLanguage`):
   - A rejection is learned on the second time; the first only ignores it for the session.
   - A typo fixed the same way twice becomes a personal fix.
   - Word pairs typed at least twice lead next-word predictions.
   - "Reset Keyboard Dictionary" clears all of it.

Tried and rejected: sharper tap σ (0.27–0.34). Every value tested was as good or worse with the current edit costs,
so it stays at 0.40/0.38.
