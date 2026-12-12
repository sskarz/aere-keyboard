# Aere vs Hex 3.8.1, head to head (2026-12-11)

Same Mac mini, iPhone 17 Pro simulator (iOS 27.3), Xcode 27.3, Debug builds, one recording through both keyboards and one
scorer (`tools/hex-head-to-head/`). Hex is `anomalyco/hex` at `3acd4fb`. Both directions are given because a recording
favours the project whose finger model made it.

## Correction of an earlier claim

`docs/research/hex-2026-12-11-comparison.md` (PR 4) said Hex decodes swipes about 3x faster. That compared Hex's documented
0.91 ms (an M5 Max, their own build) with our Debug simulator number. On one machine and one recording Aere is the faster.

## Results

| Test | Aere | Hex |
| --- | --- | --- |
| Swipes, Aere's held-out recording (2,436 swipes, typical finger): top-1 | **97.99%** (top-3 99.71%) | 90.9% of all words (95.3% of the 2,322 it took as swipes; 94 gestures began off its keys) |
| Same swipes, decode time per swipe | **p50 1.75 ms**, p95 5.97 ms | p50 5.07 ms, p90 15.08 ms (different percentile; p50 is the like-for-like row, decoder call only) |
| Taps, Aere's held-out recording (2,616 words): word error rate | **3.44%** (83.3% of sentences exact) | 11.01% (55.4% exact) |
| Taps, Hex's own 100 noisy sentences (600 words): word error rate | 0.17% | 0.17% |
| Hex's 180 typo cases (transpositions, omissions, contractions, brands) | 100% (96.67% before a fix written for the two words that failed, "githbu" and "opneai", so this is fitted to the set, not an edge) | 98.67% top-1 on its whole 1,050-word benchmark (a different denominator; not run on the same 180) |
| False corrections on Hex's 1,000 clean-word cases (rare words, inflections, thumb drift) | **0** | 0 |
| Autocorrect on space, latency | p50 0.73 ms, p95 2.31 ms | p50 1.26-1.39 ms, p95 2.38-2.83 ms |

Caveats: the first four rows use Aere's synthetic thumb model, so they favour Aere; the 94 off-key gestures are partly the
two keyboards' key geometry differing (Hex's hit areas are tighter than ours); Hex's own noisy sentences are too easy to
tell the two apart (both miss one word in 600). Hex's swipe benchmark draws straight, exact paths, so the swipe
"away game" is not meaningful and was not run. None of this is a real-finger recording (Hex's replay reads public datasets
such as FUTO; neither project has vendored one).

## What changed

Only one gap showed: brand names the language model lacks. `TextPredictionEngine.brandTypoFixes` maps every adjacent swap
of GitHub, OpenAI, YouTube, LinkedIn, WhatsApp, Facebook and Instagram to the proper form. Swipe speed and tap accuracy
needed no change; Aere's decoder already has the shape Hex describes (start and end key from a sorted, memory-mapped word
list, SHARK2-style scoring).

## Reproduce

`tools/hex-head-to-head/README.md`.
