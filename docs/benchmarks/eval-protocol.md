# Eval protocol: how Aere's typing and prediction are judged

This is the fair judge for work that tries to bring Aere's keyboard within 10% of Apple's. It's offline, runs in
the unit test target on your own simulator, and takes about 4 minutes. It is calibrated against the live
simulator benchmark (`docs/benchmarks/2026-11-23-simulator.md`, harness under `benchmarks/`).

## The sentence sets

| Set | Where | Size | Use |
|---|---|---|---|
| `TypingReplayCorpus.dev` | `AereKeyboardTests/TypingReplayCorpus.swift` | 60 | Old tuning set (lower case, no punctuation). |
| `TypingReplayCorpus.test` | same | 130 | Old held-out set, and the live benchmark's typing set. It's been looked at a lot, so treat it as a sanity check, not a judge. |
| bench 40 | `test[::3][:40]` | 40 | The live benchmark's prediction set. |
| **`EvalCorpus.dev400`** | `AereKeyboardTests/EvalCorpus.swift` | 412 | **Tune here.** |
| **`EvalCorpus.locked300`** | same | 309 | **Final judging only.** |

`dev400` and `locked300` are new sentences written for this project and not copied from any source. They read like
texts, emails and notes: casual, mixed case, with contractions, names, numbers ("2:30", "$20", "15%") and
punctuation (`. , ? ! :`). The two sets were written separately. They contain no hyphens, quotes or emoji.

The locked300 SHA-256 is the UTF-8 of the sentences joined by `\n`, plus a final `\n`:

```
84f7af53d42dba82b1c304ca3cbaaf68d641000271bca5b3e1ba332ed1b1003a
```

`EvalCorpusTests.testLockedSetIsUnchanged` fails if anyone edits the set.

**Overlap rule.** Sentences are compared after normalising them: lower case, straight apostrophes, and only
letters, digits, apostrophes and spaces kept. Two sentences overlap if they are equal or share any 5-word n-gram.
`dev400` and `locked300` overlap nothing in `TypingReplayCorpus`, and they don't overlap each other. No set repeats
a sentence. Two things enforce this:

- `EvalCorpusTests`, which the judge runs;
- `tools/dedupe_against_eval.py --check`.

## Rules

1. **Tune only on dev400**, and on the old 60-sentence dev set if you like. Grid searches, thresholds, weights and
   "let's see what this change does" all go on dev400.
2. **Never read `locked300` from tuning code.** That includes search loops, notebooks, scripts that print its
   errors, and models trained on it. Only three things touch it:
   - `testRealisticLiveLocked300`;
   - `testPredictionLocked300`;
   - `EvalCorpusTests`.

   The first two skip unless `TEST_RUNNER_EVAL_LOCKED=1` is set.
3. **Only the lead scores the locked set**, with `scripts/perf-judge.sh … --locked`, and at most a few times in the
   whole build-off (for example the baseline, a midpoint check, and the final). Agents report dev400 numbers.
4. **Report dev400 and locked300 side by side.** If a change helps dev400 much more than locked300, it was
   overfitted.
5. **Don't edit any eval set.** To add sentences, start a new set with its own hash. Sentences in it must not
   overlap any existing set.
6. **Language-model training data must not contain eval sentences.** Before any model learns from text, filter that
   text with the tool below. This covers:
   - the n-gram language model (`tools/build_language_model.py`'s inputs);
   - seeds for personal pairs or the lexicon;
   - rescorer or neural training text;
   - anything else a model learns from.

   Don't write training text by paraphrasing eval sentences either.

   ```bash
   tools/dedupe_against_eval.py corpus.txt -o corpus.clean.txt --dropped corpus.dropped.txt
   ```

   The tool drops every line that equals an eval sentence or shares a 5-gram with one. It checks against all of
   `TypingReplayCorpus`, `dev400` and `locked300`. A line shorter than 5 words is dropped only on an exact match.
   Stdlib only; run `--help` for the options.

## What the judge measures

### Typing: realistic live mode (`TypingReplayTests.replayLive`)

The taps are the existing thumb model (σ 0.27 × 0.26 pitch, 0.10 pitch low, 0.05 inward, 2% missed spaces) with
seeds 23, 24 and 25. Those are the same draws as the live benchmark's plans `taps-test-s23…25`. The taps go
through the real grid hit-testing into `KeyboardViewModel`. Compared with the old replay (which is unchanged and
still gates the unit tests), realistic mode makes these changes:

- **Grid.** It uses the live closed-Duo grid: 452 pt wide at its preferred height (224 pt), with 123 · globe ·
  emoji · space · "." · return in the bottom row. `testRealisticLiveGridMatchesLiveKeymap` checks it against the
  live keymap.
- **Taps outside the key band are lost.** The band runs from half a row pitch above q's centre to half a row pitch
  below the space bar's centre, as the live harness's `keyBand` does. The old replay sends these taps to space.
  Globe and mic taps are lost too, as live.
- **The other keys do what they do in the keyboard.** "." types a period, return types a return, and delete
  deletes. Shift, 123 and #+= change state, and later taps land on the page that's up. An emoji-key tap brings up
  the emoji keyboard, so the rest of that sentence is lost.
- **The keyboard's own state is used.** Letters are sent with its shift state. Touch offsets are learned from a
  fresh store, as in the app. The App Group's learned words are emptied for the run and restored after it.
- **Punctuation and digits in the new sets:**
  - "." is tapped on the "." key with the same thumb noise;
  - other symbols and digits are typed exactly on the 123 page, which stays up until the next space;
  - apostrophes are left to autocorrect, as in the live plans;
  - a sentence that ends in `. , ! ?` gets no final space.

The metrics are WER after autocorrect, raw-key WER, false corrections per 100 clean words (words whose taps already
spelled them right but which came out different), lost taps, emoji derails and returns typed. Scoring uses
`TypingReplayTests.words`: case and the punctuation at the edges of a word are ignored. Records are written as
`typing-<set>.jsonl` in the live harness's schema, with ids such as `test-000` and plans such as `test-s23`.

### Prediction: offline `testPrediction` (`PredictionReplayTests`)

This is the bench's procedure, run through `KeyboardViewModel`:

- Letters are tapped at key centres with the keyboard's shift state, so the context is auto-capitalised.
- Before each letter, the bar is read. The harness takes `KeyboardView.slotSuggestions` and normalises it like the
  bench's `SuggestionReader`. It ignores one-letter slots, which the OCR doesn't read, and letterless slots
  (emoji chips).
- The word is picked as soon as it shows. The keyboard's own space after a pick counts as typed.
- A space follows every word.
- One fresh in-memory `PersonalLanguage` is used for the whole run.
- The bar uses the live defaults: emoji and calculator chips are on and the emoji catalog is loaded.

Keystroke savings = 1 − keystrokes / (letters + 1 per word). Next-word top-3 = the word was in the bar right after
the previous space, counted for every word except the first.

For the new sets, trailing `. , ! ? ; :` are typed exactly. They count as keystrokes and are in the baseline. A
token with a digit is typed exactly and isn't a prediction target. Records are written as `prediction-<set>.jsonl`
in the bench's schema. The bench-40 records use the bench's ids (`pred-000`…), so `benchmarks/analyze.py` pairs
them with the live records.

### Hot paths

`PerformanceBenchmarks` reports simulator medians and p95. The summary picks the per-keystroke and per-space
paths. Every `PERF` line is in the log.

### Memory

The probe `PerformanceBenchmarks/testMemoryFootprintProbe` runs alone in its own xcodebuild invocation, so in a
fresh process, three times. The old in-run `memory.keyboardDelta` depended on what ran before it, so it is in the
log only.

The probe waits for the footprint to settle before each reading. Settled means two readings 0.5 s apart within
0.5 MB. Without that wait, the host app's launch made the start footprint jump between 44 and 83 MB.

It reads memory at three points:

- in the fresh process;
- right after the keyboard controller is created;
- after typing the first 100 dev400 sentences through that controller's view model.

At each point it reports phys_footprint, dirty (internal), compressed, and clean, file-backed (external) memory, as
median [min, max] MB.

## Calibration (unchanged code: `keyboard-layout-and-ink-bar` @ ca2753a, 2026-11-23)

The live benchmark ran on `main` @ 331ad09. The typing code between that commit and ca2753a is unchanged.

| Metric | Live simulator bench | Offline judge | Difference |
|---|---|---|---|
| Typing WER, held-out 130, seeds 23–25 | 15.5% | **12.8%** realistic (old mode: 11.2%) | −2.7 |
| … without the 8 sentence-plans hit by the live emoji cascade | 14.1% | 12.7% | −1.3 |
| Raw-key WER | 34.5% | 34.7% | +0.2 |
| Typo words fixed | 87.5% | 88.5% | +1.0 |
| False corrections / 100 clean words | 4.23 | 4.01 (paired gap −0.23, CI [−0.68, 0.25]) | −0.2 |
| Keystroke savings, bench 40 | 42.9% | **43.1%** | +0.2 |
| Next-word top-3, bench 40 | 21.4% | **21.0%** | −0.4 |

**Typing.** 332 of 389 sentence outputs are identical to the live ones, and lost taps fall on the same tap indices.
The 2.7 points left come from two places:

- **The emoji cascade (about 1.4 points).** One emoji-key hit in s24 test-122 left the emoji keyboard up for the
  next 7 sentences of the live run, because nobody tapped ABC. Offline, only the rest of that sentence is lost.
- **Live-only damage in about 31 sentences (about 1.3 points).** Letters disappear mid-word with no geometric
  cause ("ti kets", "suppos d", "fi e"). That fits XCUITest taps being lost while three simulators typed in
  parallel.

A host that lags 1 or 2 keystrokes behind matched fewer live outputs (320 and 305 of 389), so the judge keeps the
host in step.

**Prediction.** At 263 of 278 words, the pick came at the same point as live.

The noise is seeded, so repeat runs of the same build have given the same headline numbers. In one rerun a single
sentence's output changed, but its error count didn't.

## Baseline (unchanged code, ca2753a)

| | WER % | False corr. / 100 clean | Keystroke savings % | Next-word top-3 % |
|---|---|---|---|---|
| dev400 | 17.49 | 4.33 | 35.45 | 19.50 |
| locked300 | 17.45 | 3.91 | 34.26 | 19.50 |
| held-out 130 / bench 40 | 12.84 | 4.01 | 43.13 | 21.01 |

The new sets are harder than the old ones. Their names, capitals, contractions and punctuation all cost Aere words.
For example, "Priya's" came out as "Oriya", and a tap on "." near return typed a return. For the targets, Apple's
live numbers on the old sets were 6.4% WER, 60.8% keystroke savings and 46% next-word top-3.

Hot paths (median / p95 ms):

| Path | Median / p95 ms |
|---|---|
| `viewModel.characterTap` | 0.006 / 4.67 |
| `viewModel.spaceTap(personal 4000, warm)` | 0.71 / 1.23 |
| `engine.suggestions/keystroke` | 0.032 / 1.16 |
| `engine.pendingAutocorrect/space` | 0.022 / 0.054 |
| `joint.pairDecision(prefetched)` | 0.23 / 0.68 |
| `grid.tap(space edge)` | 0.034 / 0.034 |
| `swipe.decode` | 4.7 / 6.6 |

Memory, median [min, max] MB over 3 fresh processes:

| When | phys_footprint | Clean, file-backed |
|---|---|---|
| Fresh process | 61.2 [61.1, 61.8] | 250.7 |
| Keyboard created | 63.1 [62.9, 63.3] | 275.6 |
| 100 sentences typed | 65.2 [64.9, 65.2] | 285.3 |

That is +1.9 MB for creating the keyboard and +1.9 MB for typing.

The cold `viewModel.spaceTap(personal 4000, cold)` budget (4 ms) sometimes fails while other simulators are busy.
Rerun before reading anything into it.

## Running the judge

```bash
xcrun simctl create "Aere-Judge" com.apple.CoreSimulator.SimDeviceType.iPhone-Duo com.apple.CoreSimulator.SimRuntime.iOS-27-3
scripts/prepare-sim.sh <udid> build/judge          # once per simulator
scripts/perf-judge.sh <udid> build/judge           # dev400 + held-out + bench 40 + perf
scripts/perf-judge.sh <udid> build/judge --locked  # lead only: adds locked300
```

| Option | What it does |
|---|---|
| `--no-build` | Reuses the build in the derived data path. |
| `--out <dir>` | Picks where results go. The default is `<dd>/judge/<timestamp>`. |

Results go in that folder:

| File | What it holds |
|---|---|
| `summary.md` | The printed table |
| `judge.log` | Every `JUDGE` / `PERF` line |
| `typing-*.jsonl` | Typing records |
| `prediction-*.jsonl` | Prediction records |

The script exits non-zero if a test failed or clean text was changed.

To compare against live results with confidence intervals, run `benchmarks/analyze.py`. It is on the benchmark
branch.

```bash
python3 benchmarks/analyze.py <out>/typing-test.jsonl <out>/prediction-bench40.jsonl benchmarks/results/2026-11-23/raw/
```

The offline records carry `kb: aere-replay`, so the tables show them next to live Aere, with a paired gap.

Single tests, for example while tuning on dev400:

```bash
TEST_RUNNER_EVAL_OUT=/tmp/eval xcodebuild test-without-building -project Aere.xcodeproj -scheme Aere \
  -destination 'id=<udid>' -derivedDataPath build/judge \
  -only-testing:AereKeyboardTests/TypingReplayTests/testRealisticLiveDev400 \
  -only-testing:AereKeyboardTests/PredictionReplayTests/testPredictionDev400
```

Set `TEST_RUNNER_REPLAY_VERBOSE=1` to print every sentence (`REPLAY-LIVE ref | raw | out`). Set
`TEST_RUNNER_REPLAY_TRACE=<sentence prefix>` to see every tap of one sentence.
