# Next-word prediction, wave 2: what limits top-3, and what moves it

Branch `perf2-nextword` (2026-11-24). Follows `neural-next-word.md` (the LSTMP model, its runtime and the 0.7/0.3 mix
with the n-gram). Goal: raise next-word top-3 (live 35.7% vs Apple 45.4%) and keystroke savings without touching
typing WER, false corrections or latency.

**Short answer.**
- The bar and the mix are not where the gap is. Across seven families of changes to the mix and the candidates, on
  dev400, nothing beat the shipped 0.7/0.3 linear mix by more than noise.
- The one change that scores well, hiding "I" and "a", games the bench's OCR, which can't read one-letter slots. For
  a person it makes typing worse. Rejected.
- The model's register is the lever. One epoch (about 9 minutes) of fine-tuning the shipped model on the n-gram
  model's own everyday corpora (Tatoeba, Taskmaster-1/2) raised the model-only dev400 top-3 from 31.8% to 34.5%.
- **Shipped on this branch (2026-11-25).** On the judge, run back to back with perf2-combined on the same simulator:
  - dev400 next-word top-3 33.22 → 34.29 and keystroke savings 48.76 → 49.48;
  - bench 40 top-3 38.24 → 42.02 and savings 56.80 → 59.81;
  - typing WER 7.42 → 7.38 with the same false corrections.
  The model is the same size as before.

## Baseline on main cc60e59 (2026-11-24, my simulator, W2-nextword, `scripts/perf-judge.sh --neural`)

| | dev400 | held-out 130 / bench 40 |
|---|---|---|
| Typing WER (realistic) | 9.50% | 6.12% |
| False corrections / 100 clean words | 3.11 | 2.39 |
| Keystroke savings | 48.78% | 56.87% (bench 40) |
| Next-word top-3 | 33.22% (1000/3010) | 38.24% (bench 40) |

This is the brief's baseline exactly. The clean-text gate passed (0 errors).

## How many of the 3 slots are really predictions

After a space, all three slots hold next-word predictions. The best one goes in the middle, as in Gboard (Hard et
al. 2018 put the top candidate in the centre slot). The exception is right after an autocorrection, when the revert
chip takes the left slot. The bench's reader drops one-letter slots ("I", "a") and slots with no letters (emoji
chips), so some slots are unreadable even though they hold a prediction.

Readable slots after a space, from the records:

| | 3 readable | 2 | 1 or 0 |
|---|---|---|---|
| Aere, dev400 offline | 2,148 / 3,010 (71%) | 836 | 17 (+9 with two empty) |
| Aere, bench 40 live | 170 / 238 (71%) | 59 | 9 |
| Apple, bench 40 live | 188 / 238 (79%) | 47 | 3 |

Where Aere's unreadable slots fall on dev400: the middle 343 times (a one-letter best guess), the left 237 times and
the right 299 times. The right slot is either a one-letter third guess or the emoji chip, which `SmartChips` puts in
slot 3 after a space ("pizza " → 🍕). Apple shows emoji after a space too (after "bus" and "hike" in its bench
records), but fills about 8 points more of its slots with readable words.

While a word is being typed, the left slot is the quoted literal on both keyboards, so two slots are left for
completions. This is Apple's layout too, and it is unchanged.

## The mix and the candidates (Swift, dev400 prediction replay, one build)

All runs use the shipped model. Each knob is a static on `TextPredictionEngine`, read by `PredictionReplayTests`
from `TEST_RUNNER_NW_*`. Defaults are the shipped behaviour, and the default run reproduces the baseline byte for
byte.

| Change | Top-3 | Savings | Verdict |
|---|---|---|---|
| shipped: linear, λ = 0.7 | 33.22 | 48.78 | |
| λ = 0.6 | 33.26 | 48.73 | flat |
| λ = 0.8 | 32.09 | 48.60 | worse |
| log-linear mix, λ = 0.7 | 32.66 | 48.49 | worse |
| λ by the n-gram's longest stored context (0.8 bigram, 0.7 trigram, 0.55 4-gram) | 32.86 | 48.70 | worse |
| λ by neural entropy (+0.05 per nat below 4 nats) | 32.99 | 48.77 | worse |
| larger candidate pools (48 neural, 16 n-gram, from 24/8) | 33.22 | 48.78 | identical: candidates aren't the limit |
| personal pairs off (not put first) | 33.59 | 48.83 | +0.37, within noise; see below |
| personal pairs as a cache component (μ = 0.3) | 33.26 | 48.79 | flat |
| one-letter penalty 1 nat | 33.82 | 48.91 | games the OCR (below) |
| one-letter penalty 2 nats | 34.12 | 48.96 | games the OCR (below) |
| one-letter penalty 3 nats | 34.22 | 48.98 | games the OCR |
| penalty 2 + personal off | 34.42 | 48.98 | games the OCR |

One standard error of a top-3 rate on 3,010 words is about 0.86 points. The paired difference between two configs
is tighter, but nothing above +0.4 comes from a real improvement.

Per-context interpolation is standard (Hsu 2007, generalized linear interpolation). Here, though, the model
already beats the n-gram almost everywhere, and the n-gram's strongest rows carry odd 4-gram habits ("smooth" →
"jazz", "splitting the" → "remote"). Giving the n-gram more weight where it has long context makes things worse.

**Personal pairs.** Today a pair the user typed twice goes before the model's ranking. On dev400 that costs 11 of
3,010 hits. But dev400 is 412 different people's messages, not one person's habits, so this set can't fairly
measure that feature. The cache-style mix (Kuhn & De Mori 1990) is ready behind `personalNextMode = 2` for a test
on real usage. It is not shipped.

**The one-letter penalty is rejected.** `NeuralPredictionReplayTests/testOneLetterChipValueDev400` (`NW_DIAG=1`)
replays dev400's words twice:
- once picking like the bench's OCR, which never reads "I" or "a";
- once like a person, who can tap them.

| | OCR keystrokes | Person keystrokes | One-letter picks saved | True top-3 (one-letter targets count) |
|---|---|---|---|---|
| no penalty | 8,157 | **8,058** | 99 | **34.8%** |
| penalty 2 nats | 8,133 | 8,111 | 22 | 34.1% |

The bench sees 24 keystrokes saved. A person spends 53 more, and the true top-3 falls. This is the scorer's blind
spot, not a better bar.

**Mid-word completion (brief item 4)** already uses the neural distribution:
- `neuralCompletions` takes the model's best six words in the prefix's id range from the cached distribution;
- the n-gram's six join them;
- all are ranked by the same mix, with no inference per keystroke.

Of the 3,422 predictable words, 3,055 were picked from the bar. Of those picks:
- 1,036 came straight after the space;
- 992 after one letter;
- 456 after two letters, so 81% came within two typed letters.

**Casing and duplicates (brief item 2):**
- Pools are keyed by kbdict id, and personal pairs are merged without regard to case.
- Sentence-start capitals are added only for display.
- The scorer lowercases.

No correct word was scored as a miss because of case. No bug was found.

## The model

### Where it stands

Gboard's on-device next-word model (Hard et al. 2018):
- a CIFG-LSTM with a 10k vocabulary, embedding and projection 96, 670 cells;
- 1.4M parameters, 1.4 MB;
- offline top-3 recall 27.0% (n-gram 22.1%) on real typing logs.

Apple's iOS 17 predictive model, per Jack Cook's analysis of the shipped files:
- a GPT-2-style transformer with 6 blocks, hidden size 512 and about 15k tokens;
- about 34M parameters.

Ours is a 2-layer LSTMP with 8.9M parameters, 8.7 MB int8. Samsung's on-device RNN (Yu et al. 2018) fit about 10 MB
and 10 ms by compressing the model with shared matrix factorisation and distilling it.

### Domain beats volume

Model-only check: `tools/train_nwp/eval_next_word.py`. It mirrors the keyboard's context:
- the sentence since the last . ! ?, with commas as tokens and numbers as `<unk>`;
- top-3 real words, where one-letter words take a slot but never count, as on the bar.

The shipped model scores 31.86% here. The judge's 33.22% adds the n-gram and the bar. The model is much less sure of
dev400 than of its own validation text: target perplexity 99, against 19.6 on held-out training sentences.

The texting register is the gap. Every fine-tune below starts from the shipped weights and uses lr 5e-4 with cosine
decay, batch 512:

| Fine-tune data (all deduplicated against every eval set, rule 6) | Steps | Top-3 | Target ppl |
|---|---|---|---|
| shipped model | | 31.86 | 99.3 |
| the rest of SODA + the rest of the FineWeb shard (7.9M sentences, 79M words) | 6,000 | 31.63 | 96.1 |
| the rest of SODA only (5.2M sentences) | 6,000 | 32.23 | 106.1 |
| n-gram corpora + the rest of SODA (8.0M sentences) | 6,000 | 33.79 | 82.8 |
| **n-gram corpora only (Tatoeba, Taskmaster-1/2, Leipzig web; 2.7M sentences, 22.8M words)** | 5,236 (1 epoch) | **34.62** | **76.9** |
| n-gram corpora, 12,000 steps | lost | | |

- More of the same data (the unused 40% of SODA, the rest of the FineWeb shard) barely moves the model.
- Short everyday sentences (Tatoeba), task requests (Taskmaster: "can you book…") and the n-gram's conversational
  web filter (Leipzig) move it by 2.8 points on their own.
- These corpora are already licensed and credited for `en_US.kbdict`. Using them adds no new licence, only an entry
  under the neural model in `THIRD_PARTY_NOTICES.md` when a fine-tuned model ships.
- Tatoeba's stock names ("Tom", "Mary") become `<unk>`, as in the n-gram build, so the bar doesn't learn them.

The fine-tuned model keeps the shipped vocabulary (`prepare_data.py --vocab-from`) and the same architecture and size,
so it costs no bytes, no memory and no latency.

### The rerun, shipped (2026-11-25)

The first fine-tune (2026-11-24, 34.62% model-only) was lost when the Mac restarted and wiped `/private/tmp`. That took
the corpora, the checkpoints, the Python environment and the shipped model's float weights. The 12,000-step follow-up
that was in progress is lost too; it was not rerun.

The rerun:
- **Starting point.** `tools/train_nwp/recover_weights.py` dequantises the bundled `NextWord.mlmodelc` back into
  `train.py` weights and rebuilds the vocabulary from `nextword_vocab.bin`. The recovered model scores 31.79% / ppl
  99.1, against 31.86% / 99.3 for the lost float original.
- **Data.** Tatoeba and Taskmaster-1/2: 2.43M sentences and 18.9M words, the same files (checksums match) as the n-gram
  build. Leipzig is left out because its licence version can't be confirmed; details in DATA_SOURCES.md.
- **Training.** One epoch, 4,698 steps, about 9 minutes.
- **Model-only result: 34.49%, target perplexity 78.0.**

Judge (`scripts/perf-judge.sh --neural`), W2-nextword. A is this branch with the shipped model, which behaves exactly
as perf2-combined f5a0a4e (the experiment knobs default off). B is the fine-tuned model. They ran back to back.

| | A: perf2-combined | B: fine-tuned |
|---|---|---|
| dev400 next-word top-3 | 33.22% (1000/3010) | **34.29%** (1032/3010) |
| dev400 keystroke savings | 48.76% | **49.48%** |
| dev400 exactly right | 401/412 | 404/412 |
| bench 40 top-3 / savings (not tuned on) | 38.24% / 56.80% | **42.02% / 59.81%** |
| typing WER dev400 / held-out 130 | 7.42% / 4.20% | 7.38% / 4.20% |
| false corrections / 100 clean words, dev400 / held-out | 2.34 / 1.30 | 2.34 / 1.30 |
| neural step per boundary, simulator CPU, median / p95 | 8.42 / 12.85 ms | 10.41 / 16.07 ms |
| engine.suggestions per keystroke (neural), median / p95 | 0.462 / 1.111 ms | 0.466 / 1.223 ms |
| space tap (personal 4000), median / p95 | 0.813 / 1.494 ms | 0.829 / 1.663 ms |
| footprint added while typing 100 sentences | 1.4 MB | 1.9 MB |
| NextWord.mlmodelc | 9,062,416 B | 9,062,416 B (same weight.bin size, same vocabulary) |

Notes on the table:
- The architecture and tensor shapes are identical, so the step and footprint differences are simulator noise (the
  Mac was busy with other agents). The model's own step timer in the same runs gave p50 4.52 vs 4.66 ms.
- Typing WER moves because perf2-combined's real-word rescorer (`RealWordRescorer`) reads the neural distribution.
  - Its unit example "the fog is barking" → "dog" no longer fires: after a sentence-initial "the", the new model
    rates "fog" 3.0 nats below "dog", where the old model had 4.9.
  - The test now uses "she was petting the fog". That case also needs the model's whole left context, since the
    n-gram rule alone leaves it.
  - The other rescorer tests and the clean-text gate pass unchanged.
- The bar gains less than the model alone: +1.1 points against +2.7, since the n-gram already covers part of the
  texting register. Savings gain +0.7 points.
- The size budget of 18.5 MB for the model and the LM together is already exceeded before this change:
  `en_US.kbdict` is 14.95 MB and the model 9.06 MB, 24.0 MB in total. This change adds nothing.

### Not tried (left for the next run)

- **A larger model in int4.** The deployment target is iOS 18, so Core ML's int4 block-wise weights are available. A
  model of about 17M parameters (embedding 384, cell 1536) would fit today's 9 MB. Each step would cost about twice
  as much (about 15 ms on the simulator CPU, still off main), and training about 2.5 hours per epoch. Apple's model
  is about 4× ours.
- **Distillation** from a larger teacher trained on the same vocabulary (Yu et al. 2018; Kim & Rush 2016).
- **More texting-register data** with clean licences: MultiWOZ (MIT) and Taskmaster-3, from the same Google release as Taskmaster-1/2 (its licence still needs checking).
  - SAMSum would fit best, but it is NC-ND, so not allowed.
  - The NUS SMS corpus's licence is unclear, so not allowed.

## Code on this branch

- `TextPredictionEngine`:
  - the mix takes a per-context λ (`neuralLambda`);
  - test-only experiment statics (`neuralMixLogLinear`, `neuralWeightByOrder`, `neuralEntropySlope/Ref`,
    `personalNextMode/Mu`, `neuralPoolTop`, `ngramPoolNext`, `oneLetterPenalty`), all defaulting to the shipped
    behaviour;
  - `PredictionReplayTests` reads them from `TEST_RUNNER_NW_*` and resets them in `tearDown`.
- `NeuralPredictor.Distribution.entropy`: one vDSP dot product per boundary, off main.
- `PersonalLanguage.nextCounts(after:)`: suggestible pair counts, for the cache-style mix.
- `NeuralPredictionReplayTests`: `replay(oneLetterPicks:)` and `testOneLetterChipValueDev400` (diagnostic, `NW_DIAG=1`).
- `tools/train_nwp/train.py`: `--init` (warm start) and `--warmup`.
- `tools/train_nwp/prepare_data.py`:
  - `--soda-skip`, `--fineweb-skip`, `--no-soda`, `--no-spc` and `--no-fineweb`;
  - `--tatoeba`, `--taskmaster` and `--leipzig`, which read the n-gram corpora with `build_language_model.py`'s own
    readers and filters;
  - `--vocab-from`;
  - kept sentences are now stored as one string each, which uses a few times less memory;
  - `eval_next_word.py` (new);
  - `recover_weights.py` (new): float weights and vocabulary from the bundled Core ML model.
- `AereKeyboard/Resources/NextWord.mlmodelc`: the fine-tuned model (same size and vocabulary). `THIRD_PARTY_NOTICES.md`
  lists Tatoeba and Taskmaster under the neural model.
- Unit tests: `testPersonalNextCountsHoldOnlySuggestiblePairs`, `testNeuralMixExperimentKnobsDefaultOff`,
  `testNeuralDistributionEntropy`.

## Sources

- A. Hard et al., *Federated Learning for Mobile Keyboard Prediction*, 2018. https://arxiv.org/abs/1811.03604
  (CIFG sizes, top-3 recall, the strip layout).
- J. Cook, *A look at Apple's new Transformer-powered predictive text model*, 2023.
  https://jackcook.com/2023/09/08/predictive-text.html
- Apple, WWDC 2023 keyboard announcement ("transformer language model" for autocorrect and prediction), as reported
  by TechCrunch: https://techcrunch.com/2023/06/05/thanks-to-ai-ios-17-will-learn-your-swears/
- S. Yu, N. Kulkarni, H. Lee, J. Kim, *On-Device Neural Language Model Based Word Prediction*, COLING 2018 demos.
  https://aclanthology.org/C18-2028/ (7.4 MB, 6.47 ms; shared matrix factorisation and distillation)
- SwiftKey Neural Alpha (2015) and its neural default (2016): https://www.engadget.com/2015-10-08-swiftkey-neural-alpha.html
- B.-J. Hsu, *Generalized linear interpolation of language models*, ASRU 2007 (context-dependent mixing weights).
- R. Kuhn, R. De Mori, *A cache-based natural language model for speech recognition*, IEEE PAMI 1990.
- Y. Kim, A. M. Rush, *Sequence-Level Knowledge Distillation*, EMNLP 2016.
- Apple, Core ML Tools, *Quantization* (int4 block-wise weights, iOS 18):
  https://apple.github.io/coremltools/docs-guides/source/opt-quantization-overview.html
