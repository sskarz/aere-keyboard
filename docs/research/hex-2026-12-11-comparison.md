# Hex (anomalyco/hex) vs Aere: features and numbers, 2026-12-11

Source: shallow clone of `anomalyco/hex` at `3acd4fb` (2026-12-11, release v3.8.1), `ios/docs/*.md` and `ios/HEXShared`.
Nothing here was built or run from Hex; the numbers are Hex's own published ones beside Aere's `docs/performance.md`
and `docs/benchmarks/`. Hex's iOS side says it has no CI and no on-device (physical iPhone) runs for most keyboard
checks, so treat its numbers as simulator numbers, like ours.

## What Hex does that fixed our four reports

| Report | Hex | Aere now |
| --- | --- | --- |
| Squeezed suggestion bar | One fixed strip height per device class (`KeyboardMetrics.stripHeight`, `stripBarHeight = 38`), no reaction to how the host presented the view. The Duo gets a documented `hasSystemBand` constant, never a runtime measurement. | Regular iPhones were compensated by -17pt after a globe round trip, from a simulator measurement; a real iPhone 17 Pro did not draw that platter and the bar shrank to 26pt. Fixed by never compensating phones (this PR). |
| Space after a swipe | "A space stays pending after the word: a tapped letter, digit, opening mark or symbol goes in after a space; `, . ! ? ; : ) ] } ' - /` go against the word." (`keyboard.md`, Swipe typing) | Same rule, since this PR. |
| Autocorrect before send | Autocorrect applies on space and on marks; on a Send return key it also applies the pending fix. A host's own Send button is invisible to any keyboard, so Hex has the same limit. It ends the dictation record when the host clears the field. | Space, punctuation and the keyboard's own return (Send in some apps) apply it. A pause commit (700 ms after the last letter) was tried for a host's own Send button and removed on 2026-12-23: text that changes by itself after a pause is off-putting. A pause never edits the text. |

## Features Hex has that Aere does not (ranked by what a user would feel)

1. **Smart punctuation** (curly quotes by position, `--` to em dash, per-language quotes, honours `smartQuotesType` /
   `smartDashesType`). Apple does this by default; Aere types the straight quotes the key shows (only autocorrect's apostrophe is curly). High value, small change.
2. **Web search field `.` key** and held `.com`-style suffixes on that key. Aere has the long-press domain suffix on
   ".", but no `.webSearch` row. Medium value (Safari address bar).
3. **Auto-start dictation** on switching to the keyboard (Never / On switch / Always). Aere has no such mode. Medium.
4. **Hide word suggestions** and **swipe: delete letter by letter** toggles. Cheap settings that some people want.
5. **Number-pad keyboard** matching Apple's pad for `.numberPad` / `.decimalPad` fields (Aere has the 123 page there).
6. **Emoji suggestions in the strip** while typing a word (Aere offers emoji by meaning from dictation and `:shortcodes`).
7. **Offensive words toggle** (Suggest swear words). Low.
8. **iPad support** (docked and floating). Aere shipped iPhone only on 2026-11-30 on purpose; skip.
9. **Typing logs / replay harness** with a published schema. Aere has `TouchTelemetry` and the replay corpus; no gap.

Aere already has push to talk (hold the mic 0.35 s, the same threshold).

Where Aere is ahead: Foundation-Model cleanup and the Fix chip, voice commands and edit-by-voice, the hand-drawn UI,
the vertical space-bar trackpad, key flicks and colors, clipboard history, held-dictation recovery, My Words, a neural
next-word model (Hex's top-3 was 15.5% vs ours 35.7% on the 2026-11-25 run).

## Numbers side by side

| | Hex (their docs, simulator) | Aere |
| --- | --- | --- |
| Keyboard resting footprint | 18.4-18.6 MB (Full Access), peak 37-41 MB typing | 23 MB idle, ~27 MB peak with the emoji grid (Debug, Duo sim) |
| Typing word-error rate, English dev sentences | 5.16% on 300 dev sentences (their gate) | 6.6% on dev400 (Apple 6.4%) on 2026-11-25; different corpora, not comparable to the decimal |
| Swipe top-1, synthetic held-out | 97.1% English | `SwipeDecoder` p50 2.2 ms decode; accuracy suite `SwipeReplayTests` |
| Swipe decode time | 0.91 ms median, 2.85 ms p99 (M5 Max) | p50 2.2 ms, p95 6.6 ms (simulator) |
| Next-word top-3 (live harness, 2026-11-25) | 15.5% (Hex 9.0.0) | 35.7% (about 40.5% with the after-space fix) |

## Measured today, same Mac mini and simulator (iPhone 17 Pro, iOS 27.3, Xcode 27.3, Debug)

Hex 3.8.1 (`3acd4fb`) built with XcodeGen and its own `AutocorrectBenchmarkTests` run; Aere with `scripts/perf-judge.sh`
on this branch. The two harnesses are each project's own, so the accuracy numbers are NOT a head-to-head: Hex's is
1,050 words from its own seeded Gaussian tap noise (sigma 8.5-9 pt), tuned beside its decoder; Aere's is 10,425 words
of dev400 under thumb noise, plus a held-out set. Only the latency rows measure the same thing.

| | Hex 3.8.1 | Aere (this branch) |
| --- | --- | --- |
| Autocorrect on space, latency | p50 1.39 ms, p95 2.83 ms (a space tap that corrects a typo) | p50 0.73 ms, p95 2.31 ms (`spaceTap(adjacent typos)`) |
| Typo words fixed, own noisy-tap set | 98.67% top-1, 99.05% top-3 (1,050 words, own set) | 92.54% / 95.91% of words right after autocorrect (WER 7.46% dev400, 4.09% held-out) |
| False corrections on clean text | 0.00% of 1,050 clean words | 2.24 per 100 words on dev400 under noise; 0 of 1,271 at key centres |
| Next word in bar (top-3) | not measured (15.5% in the 2026-11-25 live run) | 39.5% bench-40, 29.0% dev400 |
| Keystroke savings | not measured | 55.0% bench-40, 44.1% dev400 |
| Swipe decode | 0.91 ms median (their doc, M5 Max, not comparable) | 3.3 ms median, 4.6 ms p95 (simulator, different words). On one recording and one machine: Aere 1.75 ms, Hex 5.07 ms (see `docs/benchmarks/2026-12-11-hex-head-to-head.md` in PR 5) |
| Footprint | 18.4-18.6 MB resting (their doc) | probe runs inside the test host, so not comparable: +3.4 MB for creating the keyboard, +4.3 MB for 100 typed sentences |

Reading: Hex's autocorrect is faster per space tap and its decoder is very strong on its own synthetic typos; Aere's
words-after-autocorrect rate on realistic thumb noise is 92.5%, and its next-word model is far ahead. What to learn:
(1) Hex's tap benchmark prints one line with top-1/top-3/clean-FP/latency; ours needs several files to say the same,
so a one-line summary would help. (2) Hex's clean-word false-positive set is built from tail words, inflections,
URLs and emails; ours is key-centre typing of common words, so adding rare words and URL/email shards would probe
real false corrections. (3) Swipe decode: an earlier version of this note said Hex was about 3x faster. That compared Hex's M5 Max figure with our
simulator figure and was wrong: on one recording and machine Aere is faster (PR 5).

A like-for-like accuracy run would replay one tap recording through both keyboards (Hex's `TypingReplayTests` takes the
unit-grid JSON that `benchmark/typing-replay/convert.py` writes); that was not done here.
