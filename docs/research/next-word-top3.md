# Next-word top-3: where the points go, and the boundary-pass fix

Branch `perf3-nextword` (2026-11-25), on `perf2-combined` 42034d7, which includes the fine-tuned next-word model.
Goal: raise next-word top-3 (live: Aere 35.7% vs Apple 45.4%) without regressing typing, latency, footprint or size.
Earlier work: `neural-next-word.md` (the model) and `neural-next-word-v2.md` (the mix sweeps and the fine-tune).

## Short answer

- **The live keyboard never showed the neural model right after a space.** After a space, a bar pick or
  punctuation, the view model redraws the bar synchronously (`refreshSuggestionsImmediate`). That path reads the
  model's distribution only if it is already cached, and nothing asks for it. When the host's echo of the space comes
  within 120 ms, as it normally does, `handleTextDidChange` returns early and doesn't start the async refresh either. The pass was only
  requested by the next letter's refresh. So the next-word bar was the n-gram's, and only mid-word completions had
  the model.
- The offline judge hid this. Its `--neural` prediction replay computes the pass inline (`neuralSynchronous`), so it
  scored a bar the keyboard never drew.
- **Fix:** `refreshSuggestionsImmediate` starts the pass off main (`TextPredictionEngine.prefetchNeuralBoundary`)
  and redraws the bar when it lands, unless something newer has refreshed it since. About 30 lines.
- **A live-timing replay** (`NEURAL_ASYNC=1`) reads the bar the way the bench does: after the keyboard's own async work
  has landed, with nothing computed inline. Without the fix it reproduces the live bench. With the fix it gives
  exactly the inline judge's numbers.

**Results**, on perf2-combined 42034d7 (fine-tuned model), live timing, run back to back on my simulator:

| | Next-word top-3 | Keystroke savings |
|---|---|---|
| dev400 | 29.37 → **34.32** (+4.95 points, CI [+3.80, +6.15]) | 48.69 → **49.65** (+0.96, CI [+0.71, +1.23]) |
| bench 40 | 36.97 → **42.02** (+5.04, CI [+0.43, +9.36]) | 59.00 → 59.81 (+0.81, CI [−0.15, +1.74]) |

- Typing, the hot paths, footprint and shipped size are unchanged (tables below).
- **The fine-tune and the fix don't overlap: the fix is what lets the fine-tune's top-3 reach the bar.** In live
  timing without the fix, the fine-tuned model scores exactly the old model's after-space top-3. On bench 40 that is
  88/238 for both, and on dev400 885 vs 884 of 3,010. Only its mid-word completions reach the bar: savings 57.83 →
  59.00 on bench 40 and 48.19 → 48.69 on dev400.
  - So the fine-tune's +3.8 bench 40 top-3 in the inline judge would not have shown up live on its own. Only its
    savings gain (+1.2 of the inline +3.0 on bench 40) would have.
  - With the fix, live timing gives the inline judge's numbers exactly (dev400 1033/3010, bench 40 100/238).
- **Live estimate: about 40.5% (39.9–40.8), against Apple's 45.4%. That is 88–90% of Apple, at the 10% line but not
  clearly inside it.** How I got it:
  - The live-timing replay without the fix scores 88/238 on bench 40, and the live bench scored 85. The live reader
    lost 3 two-letter words.
  - With the fix and the fine-tuned model it scores 100/238. Taking off the same 3–5 OCR losses gives 95–97 live,
    which is 39.9–40.8%.
  - The dev400 gain (+4.95) agrees with bench 40's (+5.04).
  - The bench's reader drops short words for both keyboards (about 4 points each). A reader that read them would raise
    both numbers, and would put Aere's share at about 90–91% of Apple.

## Diagnosis: where the 10 points went (live bench, 2026-11-25, bench 40, 238 next-word targets)

Apple hit 108 and Aere 85. Apple hit 37 that Aere missed, and Aere hit 14 that Apple missed.

### 1. The live bar after a space was the n-gram's

I compared the live records item by item with three offline replays of the same build (perf2-combined, the shipped
model at the time). I count a bar as the same when all three slots match, with one-letter and odd OCR slots blanked.

| Offline replay | After-space bars identical to live | Picks at the same letter as live (of 278) | Hits |
|---|---|---|---|
| n-gram only (judge without `--neural`) | 185 / 238 | 192 | 88 |
| neural, pass inline (the judge's `--neural`) | 37 / 238 | 228 | 91 |
| **neural, live timing (`NEURAL_ASYNC=1`), no fix** | **196 / 238** | **257** | 88 |

The live after-space bars match the n-gram-only replay, not the neural one. The live mid-word picks match the neural
replay. Both together point to one thing: the model reached the bar only after the first letter of each word. The
live-timing replay without the fix reproduces the live run best on both counts.

Cases from the live records. The model's own top 3 (numpy probe of the shipped weights) had the right word, and the
live bar didn't show it:
- "we are almost" → live bar *every, always, the* (n-gram bigrams); model: *there, done, here*.
- "what should we have for" → live bar *a, the, lunch*.
- "i will text you" → live bar *your, the*.

### 2. The live OCR drops short words in Aere's bar, and in Apple's

The bench's reader (`SuggestionReader`, Vision on the whole bar strip) misses some two-letter words. Over the 238
after-space bars, 42 Aere slots that held a two-letter word in the replay came back empty live. That's 27 of 45 in the
right slot. "is" was lost 15 of 25 times and "it" 6 of 7 times.

Apple loses the same kind of word. There were 10 Apple misses where the target was a two-letter word and a slot read
empty, mostly "is" in the left slot ("the internet" → *[ ], has, was*). For Aere there were 11. Neither keyboard ever
gets a lone "I" read.

So the reader costs both keyboards about 4 points of top-3, roughly equally. It doesn't explain the gap. Recommended
for the harness (not changed here, and not on this branch): OCR each slot's crop on its own, upscaled 2–3×, for every
keyboard, then re-run Apple too.

### 3. The rest is the model's ranking

What happened to Apple's 37 extra hits, replayed in live timing:

| | Hits |
|---|---|
| Recovered by the fix with the fine-tuned model (42034d7) | 16 |
| … of these, with the shipped model and the fix | 12 |
| … recovered by the fine-tuned model without the fix | 0 |
| Lost only to the live OCR (the replay hits them) | 3 |
| A one-letter target ("a") | 1 |
| Still missed: the model ranks the word below 3rd | 17 |

The words still missed are knowledge the model lacks. Examples from the shipped model:
- "the big conference" → *is, </s>, was*: "room" is not in its top 8;
- "can you grab some bread on the" → *counter, table, floor*;
- "i need to charge my" → *money, own, taxes*;
- "i will be" → *back, here, able*;
- "the shop closes at" → *the, a, your*: number words are rare in its training text.

### Hypotheses checked

- **Slots wasted.** Diagnostics on dev400, with the fix, live timing:
  - The emoji chip that takes the right slot after a space costs 8 of 3,010 hits (+0.27 points with chips off).
  - Personal pairs going first cost 11 hits (+0.37 with them off), as `neural-next-word-v2.md` found.
  - Both are user-facing features, and dev400 is 412 different people, so it can't fairly judge personal pairs. Not
    changed.
  - One-letter slots: see v2's one-letter study. Hiding "I" and "a" only games the OCR.
  - The bar never spends an after-space slot on the typed word. The quoted literal shows only while a word is being
    typed, as on Apple's keyboard.
- **Matching.** Case and punctuation don't cost hits. The harness lowercases and trims quotes and punctuation, and
  the replay's records match it. The reader's dropped short words are the only matching problem (above).
- **States.**
  - After a space, a pick, punctuation or an autocorrection: the boundary bug above, now fixed.
  - Sentence start isn't scored (word 0).
  - A lagging host's late echo (> 120 ms) did start the async path, which is why a few live bars had the model.
- **Ranking.** The v2 sweeps (λ, log-linear, per-order and entropy weights, pool sizes) found nothing beyond noise. I
  did not repeat them.
  - With the fix, on dev400, the model's bar wins 229 targets the n-gram bar had missed and loses 114 that the
    n-gram had.
  - The shipped mix is what the inline judge always scored, so it was tuned for this bar already.
- **Coverage.** Not the limit.
  - Model-only on dev400 (shipped weights, numpy): 0.7% of targets are outside the 16k vocabulary.
  - 34% of targets rank in the top 3, 51% in the top 10 and 72% in the top 50.
  - So ranking, not vocabulary, is where the misses are.
- **Context.** The model sees the sentence since the last `. ! ?`, up to 24 tokens. Words are matched through the
  kbdict key, so case doesn't matter, and commas are kept as tokens. Nothing was found to fix.
- **Timing.**
  - The boundary pass takes p50 4–5 ms on the simulator CPU and ~1 ms on the Neural Engine. That is well inside the
    bench's 250 ms settle and a person's pause.
  - It just wasn't being started (above).

## What changed

- `KeyboardViewModel.refreshSuggestionsImmediate`:
  - after drawing the bar, calls `prefetchNeuralBoundary` with the context it just used;
  - when the pass lands, it calls `refreshSuggestionsImmediate()` again if `suggestionRequestGeneration` hasn't moved
    (a letter typed meanwhile wins).
- `TextPredictionEngine.prefetchNeuralBoundary(contextBefore:completion:)` asks for the pass only when all of these
  hold:
  - the cursor is at a word boundary;
  - the model is loaded;
  - this context isn't cached.

  It returns at once otherwise, so with the model off it costs one `activeNeural` check.
- `TextPredictionEngine.boundaryPrefetch`: on by default. The typing replay turns it off, because it never runs the
  main run loop, so the pass would land at a random tap and make the real-word rescorer's input a race.
  `REPLAY_BOUNDARY_PREFETCH=1` keeps it on.
  - On a phone the distribution was already cached by the next space before this change: the next letter asked for
    it. So the rescorer's input there doesn't change.
- `PredictionReplayTests`:
  - `NEURAL_ASYNC=1` (live timing), with `settle()`: one coalesce window, then until the analysis worker and the neural
    queue are drained and the bar holds still;
  - `NW_BOUNDARY_PREFETCH=0` (the old keyboard, for A/B);
  - `NW_EMOJI=0` (diagnostic);
  - `testBoundaryPassRedrawsTheBarAfterASpace`.
- Test hooks: `NeuralPredictor.waitUntilIdle`, `BackgroundTextCheckerWorker.waitUntilIdle`,
  `TextPredictionEngine/KeyboardViewModel.waitForBackgroundWork`.

No resources change. See the carry-over note below.

## Results

All runs are on my own simulator (W3-nwp3-duo, a clone of the iOS 27.3 iPhone Duo, clicks muted). Keyboard learning
was reset (`sim-reset-learning.sh`) before every run. Prediction counts are deterministic: the same build gave the
same counts in every repeat, both inline and in live timing.

The lead's judges and tests were running on the Mac at the same time (1–3 other `xcodebuild test` processes). So the
millisecond numbers are relative, back to back, and noisier than on a quiet Mac.

### Prediction, live timing (`NEURAL_ASYNC=1`): what the live bench sees

| Variant | bench 40 savings | bench 40 top-3 | dev400 savings | dev400 top-3 |
|---|---|---|---|---|
| ff722a5 (shipped model), no fix | 57.83 | 36.97 (88) | 48.19 | 29.40 (885) |
| ff722a5 + fix | 57.31 | 38.24 (91) | 48.94 | 33.22 (1000) |
| **42034d7 (fine-tuned model), no fix: the new baseline** | 59.00 | 36.97 (88) | 48.69 | 29.37 (884) |
| **42034d7 + fix: recommended** | **59.81** | **42.02 (100)** | **49.65** | **34.32 (1033)** |
| diagnostic: ff722a5 + fix, emoji chips off | 57.31 | 38.24 | 49.04 | 33.49 |
| diagnostic: ff722a5 + fix, personal pairs not first | 57.31 | 38.24 | 48.97 | 33.59 |

Paired bootstrap by sentence (2,000 resamples), recommended vs new baseline:
- dev400: top-3 +4.95 [+3.80, +6.15], savings +0.96 [+0.71, +1.23];
- bench 40: top-3 +5.04 [+0.43, +9.36], savings +0.81 [−0.15, +1.74].

On the old base, the fix alone gave:
- dev400: top-3 +3.82 [+2.57, +5.09], savings +0.75 [+0.48, +1.02];
- bench 40: top-3 +1.26 [−3.59, +6.17], savings −0.51 [−1.59, +0.51]. Bench 40 has only 238 targets.

### The full judge (`scripts/perf-judge.sh --neural`), back to back: base 42034d7, fix, base again

The inline judge computes the pass inline, so its prediction rows can't move. Typing is unchanged by construction,
since the typing replay keeps `boundaryPrefetch` off; these rows confirm it. Hot paths and memory are where the
fix could cost something.

| | base (1) | **fix** | base (2) |
|---|---|---|---|
| dev400 typing WER / false corrections per 100 clean | 7.38 / 2.34 | **7.38 / 2.34** | 7.38 / 2.34 |
| held-out 130 WER / false corrections | 4.20 / 1.30 | **4.20 / 1.30** | 4.20 / 1.30 |
| default-mode gate: WER / false corrections; clean text | 3.56% / 17; 0 errors | **3.56% / 17; 0 errors** | 3.56% / 17; 0 errors |
| prediction, inline: bench 40 savings / top-3 | 59.74 / 42.02 | 59.74 / 42.02 | 59.74 / 42.02 |
| prediction, inline: dev400 savings / top-3 | 49.51 / 34.32 | 49.51 / 34.32 | 49.51 / 34.32 |
| footprint after 100 dev400 sentences, MB (median of 3) | 46.1 | **46.4** | 46.4 |
| footprint added by typing 100 sentences, MB | 2.3 [2.2, 2.4] | **1.9 [1.8, 2.4]** | 2.4 [2.1, 2.6] |
| neural step, simulator CPU, p50 / p95 ms | 4.10 / 5.20 | 4.44 / 7.73 | 4.14 / 8.38 |

Hot paths, median / p95 ms. Each cell gives the range over the in-judge run plus three PerformanceBenchmarks-only runs,
alternating fix and base; base also includes its second judge.

| Path | base | **fix** |
|---|---|---|
| `viewModel.characterTap` | 0.004–0.005 / 1.16–1.28 | 0.005 / 1.24–1.38 |
| `viewModel.spaceTap(personal 4000, warm)` | 0.765–0.817 / 1.15–1.62 | 0.772–0.796 / 1.04–1.14 |
| `viewModel.spaceTap(personal 4000, cold)` | 1.16–1.34 / 4.0–5.8 | 1.32–1.68 / 4.3–5.7 |
| `viewModel.spaceTap(adjacent typos, warm)` | 0.89–1.05 / 2.0–5.2 | 0.92–1.02 / 5.2–6.6 |
| … the same test alone, 6 runs each, alternating | 0.87–1.65 / 2.9–4.7 (mean p95 3.75) | 0.82–1.63 / 2.7–4.6 (mean p95 3.57) |
| `engine.suggestions/keystroke` | 0.083–0.089 / 1.38–1.58 | 0.086–0.098 / 1.35–1.45 |
| `engine.suggestions/keystroke(neural)` | 0.424–0.457 / 1.02–1.17 | 0.439–0.457 / 1.04–1.17 |
| `engine.suggestions/afterSpace(personal 4000)` | 0.072–0.076 / 0.14–0.16 | 0.072–0.075 / 0.14–0.16 |
| `engine.pendingAutocorrect/space` | 0.029–0.030 / 0.04–0.07 | 0.029–0.030 / 0.05 |
| `joint.pairDecision(prefetched)` | 0.31–0.38 / 0.79–1.03 | 0.31–0.43 / 0.81–1.02 |
| `grid.tap(space edge)` | 0.034–0.035 / 0.04 | 0.034–0.036 / 0.04 |

The adjacent-typos p95 read higher for the fix inside the full suite. Run alone, alternating six times, the two builds
were the same. The pass is started as the last step of the space handler and runs off main, so it can't add to the
timed call.

**Shipped size:**
- No resource changes:
  - `NextWord.mlmodelc` 9,062,416 B;
  - `en_US.kbdict` 14,954,575 B;
  - `nextword_vocab.bin` 32,792 B.
- Code: the Debug keyboard dylib grows 3.4 KB (20,815,264 → 20,818,704 B), test hooks included.

**Checks on the branch head:**
- AereKeyboardTests: 565 run, 16 skipped, 0 failures, `testBoundaryPassRedrawsTheBarAfterASpace` included.
- AereKeyboardUITests: 28 run, 10 skipped, 0 failures, on my simulator with the keyboard enabled.
- The iphoneos Debug build succeeds.
- Not checked on a phone. On the Neural Engine the pass takes about 1 ms, so the redraw should land within a frame of
  the space.

## Recommendation

Ship the fix on top of the fine-tuned model (this branch).
- It is the only change here that moves live top-3. It can't change typing: the typing replay keeps it off, and on a
  phone the distribution was already cached by the next space.
- Its cost is one off-main pass per word boundary, which the keyboard already ran one letter later.

Before trusting the next live number, two harness changes:
- **Use live timing for the judge's prediction rows** (`TEST_RUNNER_NEURAL_ASYNC=1`). The inline mode can't catch
  this class of bug. It adds about 4 minutes for dev400.
- **Fix the bench's OCR of short words** for every keyboard, then re-run Apple.

What is left: with the fix, Apple still hits 25 bench 40 targets that Aere misses, and Aere hits 17 that Apple misses. The rest is the model's ranking of
everyday phrases ("conference room", "on the way", "charge my laptop"). The v2 notes rule out mix tuning for that.
- It needs a better model: more texting-register data with clean licences, distillation, or a larger int4 model at
  the same size.
- That needs a training environment this run didn't have. mlx was not installed, and the brief rules out running
  downloaded code.

### Carries over to perf2-noleipzig (perf2-combined 8f28db0)?

The measurements here are on 42034d7. perf2-combined moved to 8f28db0 (the no-Leipzig kbdict) after they finished,
and it is not merged here. In 8f28db0 the word list and vocabulary are byte-identical and only the n-gram counts
differ, so the fix applies unchanged: it touches no data, and the model ids map the same way. The n-gram half of the
mix changes, so the size of the gain there should be re-measured in live timing.

## Reproduce

```bash
# live timing, A/B in one build (my runner: reset learning, then bench40 + dev400)
TEST_RUNNER_NEURAL=1 TEST_RUNNER_NEURAL_PREDICTOR=1 TEST_RUNNER_NEURAL_ASYNC=1 [TEST_RUNNER_NW_BOUNDARY_PREFETCH=0] \
  TEST_RUNNER_EVAL_OUT=<dir> xcodebuild test-without-building -project Aere.xcodeproj -scheme Aere \
  -destination id=<udid> -derivedDataPath <dd> \
  -only-testing:AereKeyboardTests/PredictionReplayTests/testPredictionBench40 \
  -only-testing:AereKeyboardTests/PredictionReplayTests/testPredictionDev400
scripts/perf-judge.sh <udid> <dd> --neural          # the full judge
```
