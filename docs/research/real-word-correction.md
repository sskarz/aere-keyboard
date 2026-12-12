# Real-word correction: rescoring correctly spelled slips

Wave 2, 24 Nov 2026, branch `perf2-realword` from `main` @ cc60e59.

A real-word error is a slip that lands on another vocabulary word: "give" → "five", "link" → "kink", "spam" →
"span", "now" → "mow". The spelling check can't see it, because the typed word is in the dictionary. In the live
simulator benchmark it was the largest error type left: 51 single-word spans for Aere against Apple's 37.

This builds on the joint decision (`docs/research/multi-word-autocorrect.md`, Stage 2). It also uses the cached
neural next-word distribution as a light version of that plan's Stage 5 (a neural rescoring pass).

---

## 1. Short answer

- **What it is:** a noisy-channel rescorer for correctly spelled words. It competes the typed word against its
  spatially close vocabulary neighbours, prices each by its own taps (scaled by 0.7) and by the language model, and
  gives the typed word a hard margin.
- **Where it acts:**
  - Mainly on the previous word, once the next word arrives (the joint decision). This part runs on the n-gram, or
    on the neural mix when its distribution is cached.
  - On the word being committed, only when the neural next-word distribution is cached (5-nat margin).
- **Judge, dev400:** WER 9.50% → **9.04%**, false corrections 3.11 → **2.89** per 100 clean words.
- **Judge, held-out 130:** WER 6.12% → **5.58%**, false corrections 2.39 → **2.02**.
- **Gates and cost:** the clean-text gate holds (0 errors). Predictions are unchanged. The warm space tap is about
  0.16 ms slower (0.75 ms median), and the cold one about 0.45 ms slower (1.17 ms), all well under the 4 ms budget.
  Memory is flat and the bundle is unchanged.
- **With the neural pause:** when the replay gives the neural model its boundary time, as a phone does, the
  left-context part adds about as much again: seed 23 went from 10.68% to 10.36% (joint part) to **10.07%** (both).

---

## 2. What the research says

**The noisy channel with a prior on the typed word (Mays, Damerau & Mercer 1991).** Each typed word is a noisy copy
of an intended word. The typed word is the intended one with probability α, and the remaining 1 − α is shared among
the words one edit away. The sentence that maximises P(sentence) · P(typed | sentence) under a trigram model wins.
The typed word keeps its place unless the context clearly prefers a neighbour, so α sets the trade-off between
catching errors and making false corrections.

**Wilcox-O'Hearn, Hirst & Budanitsky 2008** re-ran that model with a larger vocabulary and corpus. The trigram
method still beat the WordNet cohesion method it was compared with. Two findings matter here:
- Precision falls as the vocabulary grows, because more real words are one edit apart.
- A low α causes many false alarms. Values of about 0.99 and higher keep them down, and context on both sides of
  the suspect word helps more than the trigram on its left alone.

**Google's keyboard decoders (Ouyang, Rybach, Beaufays & Riley 2017; the Gboard blog).**
- The spatial model and the LM are composed in one decoder, so real-word fixes come out of the same search with no
  dictionary check. The typed literal is one path among many, scored by its own taps.
- The literal is replaced only when the best path beats it by a margin.
- "Post-correction" revises the previous word once more words have arrived, conservatively and only at high
  confidence ("a while lot" → "a whole lot").

**AOSP LatinIME / HeliBoard (Apache-2.0).** In LatinIME's `Suggest.java`, a typed word found in the dictionary is
"valid". A valid word turns off `allowsToBeAutoCorrected` unless it is whitelisted, and the native scorer also
promotes an exact match strongly. So stock LatinIME almost never replaces a valid word: its prior on the typed word
is close to 1. HeliBoard keeps that structure and exposes the autocorrect confidence threshold as a setting. The
lesson is that a valid word needs much stronger evidence than a non-word does.

**What this means for Aere.**
- Score the typed word and its neighbours with the same channel, including the typed word's own tap cost. A tap on
  the seam between two keys makes the neighbour plausible; a tap in the centre of the key makes it expensive.
- Get the evidence from the right-hand side. The joint decision already decides the previous word and the current
  word together, so the right-hand word comes almost free there. That is where Gboard's post-correction acts too.
- Keep a hard margin (the α prior) and a bounded edit (at most one slip).

---

## 3. What was built

`AereKeyboard/RealWordRescorer.swift` holds the rule and its constants. It is used in two places.

**1. The previous word, once the next one is typed** (`TextPredictionEngine.retroactiveCorrection`, the joint
decision). When the earlier word is a vocabulary word, the rescorer changes four things:
- **Its own margin.** The best (previous, current) pair must beat what is on screen by `jointMarginNats` = 2.0
  nats, plus the existing age penalty. The old rule for a real word was 2.5 nats.
- **The channel counts less.** Tap costs are scaled by `channelWeight` = 0.7 before they meet the LM. Between two
  real readings, the taps are weaker evidence than they are against a garbled string, because both readings'
  letters landed on keys.
- **The typed word pays for its own taps.** The reading on screen is priced with
  `qwertyEditCost(typed → typed, taps)`, which is not zero when a tap landed near a seam. Before, it was priced at
  zero. If the space bar had already changed the word, the word as typed goes back in as a reading, so a wrong
  space-bar fix of a real word can be undone too.
- **The bounds.** The edit cap rises from 0.75 to `maxChannel` = 1.2 units (one substitution, plus room for a seam tap). The
  replacement still needs an attested bigram with the word on its right, but no longer one with the word on its
  left (`jointNeedsLeftBigram` = false), because the left side is scored by the 4-gram, or by the neural mix when
  its distribution is cached.

When the neural model's distribution for the left context is cached, the earlier word's left score is the mix of
neural and 4-gram used by the prediction bar (`mixedLogProb`).

**2. The word being committed, left context only** (`TextPredictionEngine.neuralRealWordCorrection`). This fires
only with the neural distribution for this context, which is cached at the word boundary, so it costs nothing at
space. The typed word's spatially close vocabulary neighbours are searched off-main as part of the word's analysis
(`AutocorrectDecoder.WordAnalysis.alternatives`: the bounded trie search, at most 8 readings, edits up to 1.2
units). That search runs only when the neural model is on, and never in the synchronous analysis on main (when the
off-main analysis hasn't finished, this path sits the word out). The best neighbour must beat the typed word by
`leftMarginNats` = 5 nats. If it doesn't, the older n-gram rule (`realWordCorrection`) still runs.

**Guards kept from before.** No rescoring of learned words, lexicon words, ignored words, capitalised words in
mid-sentence, or offensive replacements. One- and two-letter words keep the existing joint rules.

---

## 4. Numbers

### The judge (`scripts/perf-judge.sh <udid> <dd> --neural`)

Both columns come from the same branch, simulator and harness. "Off" is `RealWordRescorer.enabled = false`, and
it reproduces main's baseline exactly (dev400 9.50%, held-out 6.12%).

| | Rescorer off (= main) | Rescorer on | Change |
|---|---|---|---|
| dev400 WER, % | 9.50 | **9.04** | −0.46 pts (−4.8% relative) |
| dev400 false corrections / 100 clean words | 3.11 (179) | **2.89** (166) | −0.22 |
| held-out 130 WER, % | 6.12 | **5.58** | −0.54 pts (−8.8% relative) |
| held-out false corrections / 100 | 2.39 (38) | **2.02** (32) | −0.37 |
| held-out, default replay mode (unit gate), % | 6.23 (40 false corrections) | **5.24** (29) | −0.99 pts |
| Clean text typed at key centres | 0 errors | 0 errors | gate holds |
| Keystroke savings, dev400 / bench 40, % | 48.78 / 56.87 | 48.76 / 56.80 | within noise |
| Next word top-3, dev400 / bench 40, % | 33.22 / 38.24 | 33.22 / 38.24 | unchanged |

The tuning runs gave 8.94% on dev400 for the same constants. The judge runs dev400 after other tests in the same
process, and the background queue's timing differs a little, so about 0.1 pts of run-to-run spread is normal here.

### Hot paths (simulator, ms, median / p95)

| Path | Off | On | Budget (median) |
|---|---|---|---|
| `viewModel.spaceTap(personal 4000, warm)` | 0.59 / 0.95 | 0.75 / 1.14 | 4 |
| `viewModel.spaceTap(adjacent typos, warm)` | 0.99 / 4.86 | 1.08 / 5.33 | 4 |
| `viewModel.spaceTap(personal 4000, cold)` | 0.73 / 3.68 | 1.17 / 3.66 | 4 |
| `joint.pairDecision(prefetched)` | 0.28 / 0.85 | 0.29 / 0.63 | 1 |
| `joint.pairDecision(cold)` | 2.96 / 4.85 | 2.99 / 4.75 | 4 |
| `engine.suggestions/keystroke` | 0.079 / 1.30 | 0.078 / 1.32 | 8 |

- **The warm space tap costs about 0.16 ms more.** Most of that is the earlier word's wider candidate set in the
  joint decision: the edit cap is 1.2 units instead of 0.75, there is no left-bigram filter, and the typed word goes
  back in as a reading.
- **The cold space tap** (nothing allowed to finish off-main first) costs about 0.45 ms more. That is the earlier
  word's trie search on main with the wider budget. A first version also searched the current word's neighbours on
  main, which took it to 1.42 ms. That search now runs on main only when the neural distribution it is scored with
  is already cached.
- **Capping the search at 0.75 only when it runs on main** was tried and dropped. The replay types with no pause,
  so its prefetch often misses, and dev400 went back to 9.13% WER with 3.04 false corrections per 100.
- Everything stays well under budget. The adjacent-typos p95 was already over 4 ms on main (4.9–5.6 ms across runs).

### Memory and bundle

- **Memory:** flat. The footprint added by typing 100 sentences was 1.6 MB off and 1.9 MB on (runs vary by about
  0.3 MB), and the footprint after keyboard creation is unchanged. Per word, the new state is at most 8 extra
  candidates in the analysis cache, which is capped at 256 entries.
- **Bundle:** no new resources, only code.

---

### Tuning (dev400 only, realistic live mode, `testTuneDev400`)

All runs are seeds 23–25, 10,425 words, with the neural model on and no boundary pause (as the judge runs). The
clean-text gate (`REPLAY_TUNE_CLEAN=1`, every sentence typed dead centre) was checked as a constraint: it must stay
at 0 errors.

| Config | WER, % | False corrections / 100 | Clean gate |
|---|---|---|---|
| Rescorer off (= main) | 9.50 | 3.11 | 0 |
| First defaults: margin 1.5, cap 1.0, weight 0.7 | 8.99 | 2.94 | 0 |
| margin 1.0, cap 1.0 | 8.97 | 2.92 | **1** ("hey are you" → "they are you") |
| margin 1.0, cap 1.2 | 8.90 | 2.89 | **1** |
| margin 1.5, cap 1.2 | 8.93 | 2.92 | 0 |
| **margin 2.0, cap 1.2 (shipped)** | **8.94** | **2.89** | **0** |
| margin 2.5 | 9.07 | 2.89 | – |
| channel weight 0.6 / 0.85 / 1.0 | 8.99 / 9.03 / 9.13 | 2.97 / 2.85 / 2.94 | – |
| edit cap 0.8 / 1.5 | 9.14 / 8.90 | 3.06 / 2.92 | – |
| left bigram required (`rwbl=1`) | 9.06 | 2.96 | – |

Most of these differ by 5 to 10 words out of 10,425, so the plateau between 8.9 and 9.0 is the real result. The
shipped point is not the lowest WER on dev. It has the largest margin that keeps both the gain and the clean gate.

**With the neural model given time at each boundary.** On a phone, the neural forward pass for the next context
finishes while the person types the next word. In the replay it usually hasn't finished by the next space. So
`REPLAY_NEURAL_PAUSE=1` waits for it, outside the timed taps. That takes about 40 minutes for dev400 on the
simulator's CPU, so it ran on seed 23 alone (3,475 words):

| Seed 23, with the pause | WER, % | False corrections / 100 |
|---|---|---|
| Rescorer off | 10.68 | 3.40 |
| Joint decision only (left path off, `rwleft=100`) | 10.36 | 3.35 |
| Both parts, left margin 5 nats (shipped) | **10.07** | **3.30** |
| Both parts, left margin 8 nats | 10.24 | 3.35 |

So the left-context path adds about as much as the joint decision does once the neural distribution is ready, and
it only acts when it is. The judge's numbers (no pause) show the joint-decision part alone: the left path almost
never has its distribution in time there.

## 5. What was tried and didn't work

- **Left context alone, with the n-gram only.** Too weak a judge for a real word. It is the old
  `realWordCorrection` rule, and it stays as it was. The rescorer's left path needs the neural model.
- **A low joint margin (1.0 nats).** It bought about 5 more words on dev, but it broke the clean-text gate:
  "hey are you coming" became "they are you coming". The 4-gram loves "they are", and a missing "t" is cheap.
  2.0 nats holds the gate.
- **The channel at full weight (1.0).** WER 9.13. Between two real words, the taps are weaker evidence.
- **Requiring an attested left bigram for the replacement** (the old rule). WER 9.06 against 8.99. It blocks fixes
  after rare words and after names, and the 4-gram or neural left score already prices the left side.
- **Testing with no tap geometry.** Unit tests that type with no geometry price an adjacent key as cheaply as a
  seam tap (0.55 units), and the neural left path then turned "a kink in the hose" into "a link in the hose". With
  real taps, a dead-centre tap on k costs about 1.5 units or more for "l", over the 1.2 cap, so the word is never a
  candidate. The tests now type with geometry (`typedWithTaps`). Typing with no geometry would only happen if the
  keyboard lost its tap reports.
- **Running the replay with the neural pause by default.** It is more faithful to a phone, but it makes dev400 take
  about 40 minutes instead of about 40 seconds on the simulator, and main's judge baseline was measured without
  it. It is opt-in (`REPLAY_NEURAL_PAUSE=1`).
- **Lost work.** The feature dump of the first session (`testDumpRealWordFeaturesDev400`, `REPLAY_RW_DUMP=<file>`)
  and the offline simulator built on it were in `/private/tmp` and were lost in the 24 Nov restart. The dump test
  is still here. The constants above were re-tuned in the replay itself.

---

## Sources

- E. Mays, F. J. Damerau, R. L. Mercer. *Context based spelling correction.* Information Processing & Management
  27(5), 1991.
- L. A. Wilcox-O'Hearn, G. Hirst, A. Budanitsky. *Real-word spelling correction with trigrams: a reconsideration of
  the Mays, Damerau, and Mercer model.* CICLing 2008. https://doi.org/10.1007/978-3-540-78135-6_52
- T. Ouyang, D. Rybach, F. Beaufays, M. Riley. *Mobile Keyboard Input Decoding with Finite-State Transducers.* 2017.
  https://arxiv.org/abs/1704.03987
- Google Research. *The Machine Intelligence Behind Gboard.*
  https://research.google/blog/the-machine-intelligence-behind-gboard/
- AOSP LatinIME `Suggest.java` (Apache-2.0): `allowsToBeAutoCorrected`, `isTypedWordValid`.
  https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/java/src/com/android/inputmethod/latin/Suggest.java
- HeliBoard (Apache-2.0 fork of LatinIME), autocorrect confidence setting. https://github.com/HeliBorg/HeliBoard
- Aere: `docs/research/multi-word-autocorrect.md` (the joint decision), `docs/research/neural-next-word.md` (the
  neural model and its mix).

No code or data was copied from these, so `THIRD_PARTY_NOTICES.md` is unchanged.
