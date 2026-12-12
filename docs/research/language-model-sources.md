# Language model sources: dropping Leipzig

Branch `perf2-noleipzig` (from `perf2-combined` at f5a0a4e), 2026-11-25. This rebuilds the n-gram language model
(`AereKeyboard/Resources/en_US.kbdict`, a Kneser-Ney 4-gram, format v2) without any Leipzig Corpora Collection data,
and measures what that costs.

**Why.** Every data source must allow commercial use, with attribution at most. The model used two Leipzig corpora:
- `eng-com_web-public_2018_1M`, for n-grams, through the conversational filter;
- `eng_news_2024_1M`, for the context-free word-frequency calibration only.

Their licence version can't be confirmed:
- Leipzig's terms page is behind a bot check.
- The tarballs carry no licence file.
- Some catalogues list the corpora as CC BY-NC.

**Result.** The new kbdict uses no Leipzig data, and the first 55,000 SODA dialogues (CC BY 4.0) take the web
corpus's place. Its typing scores match the shipped file, and its predictions are within noise. It's the same size
(14.95 MB), with the same vocabulary and word ids, so `NextWord.mlmodelc` and `nextword_vocab.bin` are unchanged. It
ships on this branch.

## The pipeline reproduces the shipped file

A rebuild **with** Leipzig is byte-identical to the shipped kbdict: sha256 `57e4b9f3…a94e054`, 14,954,575 bytes,
corpus sha256 `1681c02f…` as recorded, dev perplexity 51.0. Two things made that work:
- the same downloads (every sha256 in `tools/LANGUAGE_DATA_SOURCES.md` matched, and the Tatoeba export is still the
  one of 2026-11-21);
- the exclusion files as they were at f6ce5f2, when the file was built.

**Finding: the shipped kbdict was never filtered against dev400/locked300.** It was built (f6ce5f2) before
`EvalCorpus.swift` existed, so its exclusion set had 2,007 sentences and 4,400 5-grams. Today's
`AereKeyboardTests/*.swift` give 2,967 sentences and 7,883 5-grams. With today's exclusions, the filter drops another
2,418 Tatoeba, 715 Taskmaster and 228 Leipzig lines. That contamination flatters A on dev400 a little:
- dev400 perplexity 150.5 vs 157.9;
- prediction top-3 33.22% vs 32.79%.

So the fair Leipzig baseline is **A′**: the same pipeline with Leipzig and today's exclusions. All new builds use
today's exclusions, unchanged.

## Builds

| Build | Data | Bytes | Corpus lines / word tokens | 2-/3-/4-grams kept | Dev perplexity, old dev60 | Dev perplexity, dev400 |
|---|---|---|---|---|---|---|
| **A**, shipped | Tatoeba, Taskmaster, Leipzig web (n-grams) + news (calibration); old exclusions | 14,954,575 | 2,727,746 / 22.35M | 1,096k / 826k / 281k | 51.0 | 150.5 (contaminated) |
| **A′** | as A, today's exclusions | 14,954,585 | 2,724,385 / 22.31M | 1,096k / 826k / 281k | 51.3 | 157.9 |
| **B**, no Leipzig | Tatoeba, Taskmaster | 14,954,561 | 2,442,116 / 18.61M | 940k / 847k / 320k | 50.3 | 155.6 |
| **B + SODA 55k** (shipped here) | B + first 55,000 SODA dialogues | 14,954,581 | 2,967,533 / 23.85M | 955k / 840k / 320k | **49.7** | **151.5** |
| B + SODA 165k | B + first 165,000 SODA dialogues | 14,954,577 | — | — | 50.8 | 154.6 |
| B + Synthetic-Persona-Chat | B + SPC train + new-persona | 14,954,546 | 2,694,692 / 20.91M | 945k / 839k / 323k | 51.3 | 153.2 |
| B at 9.4 MB | B, `--target-bytes 9400000` | 9,354,564 | as B | 630k / 355k / 134k | 56.8 | — |

The dev400 perplexity counts 3,520 scored words, 22 OOV. Every build except A passes the zero-overlap assertion
against today's 2,967 eval sentences. Without `--unigram-corpus`, the word frequencies are calibrated against the
n-gram corpus's own counts:
- B: lnP = −16.14 + 0.0411·f;
- SODA 55k: −16.49 + 0.0429·f;
- Leipzig news: −17.29 + 0.0539·f.

## Judge (dev400 only)

The judge was `scripts/perf-judge.sh <udid> <dd> --neural`, on one fresh iPhone Duo simulator (`NL-judge`, iOS
27.3). All runs were back to back in one sitting, 06:55–07:51. Only `en_US.kbdict` changed between runs. A was judged
first and again after B, A′ and B 9.4 MB, and the rerun matched exactly: all 1,236 dev400 and 390 held-out outputs,
and every prediction number. So the gaps below come from the model, not from drift.

| Build | dev400 WER % | dev400 false corr. / 100 clean | held-out 130 WER % | held-out FC / 100 | dev400 savings % | dev400 top-3 % | bench 40 savings % | bench 40 top-3 % |
|---|---|---|---|---|---|---|---|---|
| A, shipped | 7.42 | 2.34 | 4.20 | 1.30 | 48.76 | 33.22 | 56.80 | 38.24 |
| A′, Leipzig with today's exclusions | 7.43 | 2.32 | 4.17 | 1.24 | 48.54 | 32.79 | 56.80 | 38.24 |
| B, no Leipzig | 7.51 | 2.30 | 4.05 | 1.36 | 48.71 | 32.86 | 56.58 | 37.39 |
| **B + SODA 55k** | **7.43** | **2.24** | **4.05** | **1.18** | 48.63 | 32.76 | **57.02** | **39.08** |
| B + Synthetic-Persona-Chat | 7.47 | 2.29 | 4.05 | 1.30 | 48.75 | 32.66 | 56.65 | 37.82 |
| B at 9.4 MB | 7.65 | 2.33 | 4.32 | 1.36 | 48.40 | 32.76 | 56.43 | 36.97 |

The default replay gate held in every run. Clean text typed at key centres came out unchanged: 0 errors in 1,271
words.

**Paired differences.** Each row compares the same sentence-plans. The intervals are 95% bootstrap intervals over
sentences.

| Comparison | dev400 WER, points | held-out WER | dev400 savings | bench 40 savings |
|---|---|---|---|---|
| B − A | +0.09 [−0.08, +0.26] | −0.15 [−0.39, +0.08] | −0.05 [−0.21, +0.11] | −0.22 [−0.77, +0.23] |
| B − A′ | +0.08 [−0.09, +0.25] | −0.11 [−0.35, +0.15] | +0.17 [+0.02, +0.33] | −0.22 [−0.77, +0.23] |
| SODA 55k − A | +0.01 [−0.15, +0.17] | −0.15 [−0.54, +0.27] | −0.13 [−0.32, +0.06] | +0.22 [−0.30, +0.74] |
| SODA 55k − A′ | +0.00 [−0.16, +0.16] | −0.11 [−0.50, +0.31] | +0.09 [−0.09, +0.27] | +0.22 [−0.30, +0.74] |
| SODA 55k − B | −0.08 [−0.23, +0.07] | +0.00 [−0.35, +0.38] | −0.08 [−0.25, +0.09] | +0.44 [+0.00, +0.94] |
| 9.4 MB − B | +0.14 [+0.00, +0.29] | +0.27 [+0.00, +0.61] | −0.30 [−0.46, −0.14] | −0.15 [−0.45, +0.14] |

**Reading it:**
- **Leipzig alone (B vs A′) was worth little.** B costs 0.08 dev400 WER points, inside the interval, and gains 0.17
  savings points. Its bench-40 top-3 drops 2 of 238 words.
- **SODA 55k closes the typing gap.** It ties A′ on dev400 WER and has the fewest false corrections of any build. It
  is the best on bench 40.
- **The −0.46 top-3 point against A is the contamination, not SODA.** SODA's dev400 top-3 matches A′ (32.76 vs
  32.79).
- **More SODA hurt.** 165k dialogues was worse on dev400 perplexity, the same lesson as FineWeb: a big corpus in
  another register swamps Tatoeba and Taskmaster.

**Hot paths.** These are simulator medians and p95, in ms. The A′ and 9.4 MB runs overlapped this branch's own LM
builds, so treat them as indicative only.

| Path | A | B | SODA 55k | B at 9.4 MB |
|---|---|---|---|---|
| `viewModel.characterTap` | 0.005 / 1.22 | 0.005 / 1.17 | 0.004 / 1.23 | 0.004 / 1.16 |
| `viewModel.spaceTap(personal 4000, warm)` | 0.804 / 1.64 | 0.825 / 1.55 | 0.817 / 1.56 | 0.826 / 1.63 |
| `engine.suggestions/keystroke` | 0.086 / 1.36 | 0.086 / 1.52 | 0.085 / 1.36 | 0.079 / 1.32 |
| `engine.suggestions/afterSpace(personal 4000)` | 0.074 / 0.14 | 0.075 / 0.14 | 0.073 / 0.19 | 0.072 / 0.11 |
| `engine.pendingAutocorrect/space` | 0.029 / 0.05 | 0.029 / 0.05 | 0.029 / 0.04 | 0.029 / 0.05 |
| `joint.pairDecision(prefetched)` | 0.311 / 0.83 | 0.322 / 0.92 | 0.327 / 0.84 | 0.313 / 0.71 |
| `swipe.decode` | 4.42 / 6.54 | 4.50 / 6.29 | 4.54 / 6.40 | 4.54 / 6.14 |

**Memory.** These are phys_footprint medians from the fresh-process probe, in MB.

| Build | Fresh | Keyboard created | After 100 sentences | Clean, file-backed, after 100 sentences |
|---|---|---|---|---|
| A | 61.1 | 63.0 | 64.5 | 294.7 |
| SODA 55k | 60.8 | 62.7 | 64.4 | 294.6 |
| B at 9.4 MB | 60.9 | 62.8 | 64.3 | 289.4 |

## Fitting the 18.5 MB budget

The budget is 18.5 MB for `NextWord.mlmodelc` (9.06 MB) and the kbdict together. Today they total 24.0 MB. A kbdict
pruned to `--target-bytes 9400000` (9.35 MB) would bring the pair to 18.4 MB. Without Leipzig, measured against B,
the smaller file costs:
- +0.14 dev400 WER points and +0.27 held-out;
- −0.30 dev400 savings points;
- 1 bench-40 top-3 word;
- dev60 perplexity 56.8 vs 50.3.

That build wasn't shipped. It would be worth redoing with SODA, which should take back some of the loss.

## Licences of what was added

- **SODA** (`allenai/soda`, revision `fdc848ab0183208ea7808206c91c724414d0a071`, `train.parquet` sha256
  `b21314575fdc4cbf9fc74f7af4854d55fba8cc9ba72f2f3791ae2df8b23032c4`).
  - Licence: CC BY 4.0. The dataset card at that revision says `license: cc-by-4.0`, and the Hub API tags it
    `license:cc-by-4.0`.
  - Already credited in `THIRD_PARTY_NOTICES.md` for the neural model, and now credited for the language model too.
- **Synthetic-Persona-Chat** (`google/Synthetic-Persona-Chat`, revision `a520ad7f999ca7e6dfdc25fed9f5070bf6f87b42`,
  sha256 `a7bb20f1…812da` (train) and `ac81a4db…c6614f` (new)).
  - Licence: CC BY 4.0, per its card at that revision.
  - Evaluated, not used.

Both go through the same exclusion filter as everything else.

## Reproduce

`tools/fetch_language_data.sh` downloads the sources (no Leipzig) and rebuilds. Its output is byte-identical to the
committed file: sha256 `a58e748904ccd40c7f79ec7d90caa24aff2be9fe53b0ff475893023f739f0128`. The build now also
reports dev400 perplexity (`--dev` takes several files; dev400 only, never locked300).

## Other languages (es, fr, de, pt), 2026-11-27

The same pipeline, extended backward-compatibly, builds a kbdict per language (`es_ES`, `fr_FR`, `de_DE`, `pt_BR`;
workstream W5a). `en_US.kbdict` and `tools/build_language_model.py` are unchanged: the new builder,
`tools/build_language_model_intl.py`, imports the English Kneser-Ney, pruning and quantisation code. Full write-up:
`docs/research/language-data.md`.

| Language | Sources (lines after filtering) | kbdict | Test OOV | Test perplexity | Test top-3 |
|---|---|---|---|---|---|
| Spanish | Tatoeba 441,919; Common Voice 13,018; MASSIVE 10,659; OASST2 users 13,278 | 5.70 MB, 50k words | 2.59% | 184.0 | 30.66% |
| French | Tatoeba 721,515; Common Voice 94,661; MASSIVE 10,736; OASST2 users 2,257 | 5.52 MB, 50k words | 1.42% | 134.4 | 33.08% |
| German | Tatoeba 785,850; Common Voice 39,430; MASSIVE 11,157; OASST2 users 4,083 | 5.50 MB, 45k words | 3.50% | 282.5 | 25.45% |
| Portuguese | Tatoeba 443,741; Common Voice 41,118; MASSIVE (pt-PT) 10,832; OASST2 users 1,428 | 5.68 MB, 50k words | 1.41% | 197.7 | 29.85% |

Licences: AOSP word lists Apache-2.0, Tatoeba CC BY 2.0 FR, Common Voice Sentence Collector CC0 1.0, MASSIVE CC BY 4.0,
OASST2 Apache-2.0. No Wikipedia (Common Voice's Wikipedia extracts are skipped), Leipzig, wordfreq or OpenSubtitles.
What differs from English: UTF-8 keys flagged in header byte 44, French elisions as separate tokens, no SCOWL filter
(vocabulary ranked by AOSP and training-text frequency), display forms from the training text's mid-sentence case,
budgets per language (6 MB with the accent map and homograph list). Rebuild with `tools/fetch_language_data_intl.sh <lang>`.
