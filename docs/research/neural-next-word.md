# Neural next-word model for the suggestion bar

Branch `perf-neural-nextword` (2026-11-23). A small word-level LSTM that replaces the n-gram as the main source of
next-word predictions and completions. It changes **predictions only**: the autocorrect decision (the middle slot
applied on space, retroactive fixes, key-resolution priors) never reads it. Switch: App Group key
`diagnostics.neuralPredictor` (unset = on).

## Model

| | |
|---|---|
| Architecture | 2-layer LSTM with recurrent projection (LSTMP, as in Gboard's on-device model): embedding 256, cell 1024, projection 256, tied input/output embedding |
| Parameters | 8.94M |
| Vocabulary | 16,384 = 4 specials (`<unk> <s> </s> ,`) + the 16,380 most frequent training words that are kbdict words, **ordered by kbdict id**, so a typed prefix is one contiguous range of model ids (`nextword_vocab.bin` maps model id → kbdict id) |
| Training | MLX on an M4 Pro, 1 epoch over 93.5M tokens (9.37M sentences, max 24 tokens), AdamW 3e-3 cosine, batch 512, dropout 0.1; 49 min |
| Validation perplexity | 19.6 (held-out 20k training-distribution sentences) |
| On disk | `NextWord.mlmodelc` 9.06 MB (int8 per-channel weights, fp16 compute, iOS 17 ML program) + 36 KB vocab map |
| Core ML I/O | one step: `token`, `h [2,1,256]`, `c [2,1,1024]` → `logits [1,16384]`, `h_out`, `c_out` |

Data and licences: `tools/train_nwp/DATA_SOURCES.md` (SODA and Synthetic-Persona-Chat, CC BY 4.0; FineWeb, ODC-By,
filtered to short conversational sentences). Every sentence that equals or shares a 5-gram with the test corpora
(`AereKeyboardTests`, the benchmark corpora) was removed, and zero overlap is asserted.

Rebuild: `tools/train_nwp/prepare_data.py` → `train.py` → `export_coreml.py` (commands in DATA_SOURCES.md).

## Runtime (`AereKeyboard/NeuralPredictor.swift`)

- **One forward pass per word boundary.** `computeSuggestionsAsync` turns the current sentence into model tokens. If
  that context has no cached distribution, it runs one step on the predictor's queue, from the recurrent state cached
  after the previous word. It log-softmaxes the logits (Accelerate), caches the result (16 contexts), then finishes the
  refresh. The keyboard never blocks on it; the sync `suggestions` path uses whatever is cached.
- **No inference per letter.** While a word is typed, its left context is fixed. Each keystroke reads the cached
  log-probabilities in the prefix's id range (contiguous) and mixes them with the n-gram's.
- **Mixing:** P(w) = 0.7·P_neural(w) + 0.3·P_ngram(w) (stupid-backoff n-gram). Words outside the model's vocabulary
  get the n-gram term only. At a sentence start the model ranks alone (the n-gram's sentence-start rows are news text).
  λ was swept on bench40 + dev: 0.5 / 0.7 / 0.85 / 1.0 gave 53.6 / 54.9 / 54.7 / 53.6% and 58.3 / 58.9 / 58.8 / 58.9%.
- **Display order, model on only:** when the typed letters aren't a word yet, the best completion comes before the
  low-confidence corrections. When autocorrect fires, the right-hand slot shows the best completion instead of the
  runner-up correction ("surp" → `usurp` in the middle, `surprise` on the right). The middle slot is unchanged.
- **Memory:** it loads only with `os_proc_available_memory()` ≥ 80 MB, or 0 (no limit), so Parakeet's transcription
  budget is left alone. It unloads under 40 MB free, on a memory warning, and when dictation starts with under 72 MB
  free. It never loads or runs while dictating (`KeyboardViewModel.state != .idle`). Compute units:
  `.cpuAndNeuralEngine`. It is prewarmed after first frame, after Parakeet's warm-up. The `[Perf]` line gains
  `Neural <state> load=… step p50/p95`.
- **Tests:** unit tests run n-gram only unless they opt in (`TextPredictionEngine.neuralOverride`,
  `NEURAL_PREDICTOR=1`, `NEURAL_PREDICTOR_SYNC=1`), so existing expectations don't depend on the model.

## Results (iPhone Duo simulator, Debug, in-process)

`AereKeyboardTests/PredictionReplayTests`, written for this branch because the base had no PredictionReplayTests. It
mirrors the benchmarks' `testPrediction`, through `KeyboardViewModel`:

- the bar is read before each letter, and the word is taken as soon as it shows;
- a pick costs one key and adds the space;
- one-letter slots are ignored;
- a fresh `PersonalLanguage` per run;
- matching is case-insensitive, like the OCR.

Its n-gram arm reproduces the live bench: 42.8% vs the bench's 42.9%.

| Set | Keystroke savings, n-gram → neural | Next-word top-3, n-gram → neural |
|---|---|---|
| bench 40 (tuning) | 42.8% → **54.9%** | 23.9% → **39.9%** |
| TypingReplayCorpus.dev (tuning) | 44.4% → **58.9%** | 25.1% → **45.4%** |
| TypingReplayCorpus.test (held out, scored once) | 42.9% → **55.7%** | 22.8% → **38.4%** |

Apple (live bench, bench 40): 60.8% / 45.8%.

Held-out scorings: 1 of 3 used (final model, λ 0.7).

Typing replay (autocorrect): byte-identical results with the model off, on, and on with every distribution computed
inline (`NEURAL_PREDICTOR_SYNC=1`). Test set WER 11.20%, 54 false corrections. MULTIWORD and biased-thumb sets are
identical too.

## Latency and memory

| | Simulator (CPU, Debug) | Device estimate |
|---|---|---|
| Model load (compiled mlmodelc) | 47 ms (+ first step 53 ms) | ANE compile on first load, ~0.1–0.5 s, once per process, off main |
| One boundary step + log-softmax + top-k, off main | p50 7.5 ms, p95 11.3 ms | ~0.3–1 ms on the Neural Engine (Mac ANE path 0.21 ms, Mac CPU int8 0.18 ms through coremltools) |
| 12-word sentence with no cached state | 111 ms | ~3–10 ms |
| `engine.suggestions/keystroke` (main thread) | n-gram p50 0.069 / p95 1.03 ms; neural p50 0.28 / p95 1.11 ms | budget 8 ms |
| Footprint added by load (sim, weights mapped) | +0.5 MB (load), +0.3 MB after 30 steps | on the ANE the weights sit in the neural ledger, outside the jetsam footprint; CPU fallback would add up to ~18 MB fp16 |

Live keyboard in the simulator: three passes of a 22-word message typed in the app's test field, with `footprint`
sampled once a second (Parakeet not downloaded on this simulator):

- model off: p50 41 MB, max 41 MB;
- model on: p50 42 MB, max 43 MB.

The App Group log showed `[Neural] loaded in 80 ms, footprint +2.7 MB`.

The simulator's Core ML path is much slower than the Mac's native one for the same model. Treat the simulator
milliseconds as an upper bound.

## Risks

- **Device numbers unmeasured:** ANE placement, compile time and the real footprint with Parakeet preloaded. Check the
  `[Perf]` `Neural` line and `os_proc_available_memory` on the phone.
- **Synthetic register:** most of the training text is LLM-written dialogue (SODA), which is polite and a little
  generic ("the food", "the view" after "The"). Real messaging text, or a personal-model fine-tune, would help.
- **Licence provenance:** SODA and Synthetic-Persona-Chat are CC BY 4.0 but LLM-generated; see DATA_SOURCES.md.
- **No profanity or NSFW tuning** beyond kbdict's offensive flag, which is filtered at display.
- **Bundle size:** +9.1 MB to the keyboard.
