# Aere's speech engines on the Open ASR Leaderboard test sets (2026-12-13)

Question: how accurate and how fast are the engines Aere dictates with, on established open benchmarks?
Harness: `tools/asr-bench/` (README there). One Mac mini (M6, macOS 27.2), one scorer for every engine.

## Method

- **Data:** the public `hf-audio/open-asr-leaderboard` test splits. In full: LibriSpeech test-clean (2,620 clips) and
  test-other (2,939), VoxPopuli (1,842), Earnings22 (2,741), AMI (12,643). **Seeded random subsamples** (seed 1):
  Common Voice 4,000 of 16,334 clips, GigaSpeech 1,500 (1,492 scored), SPGISpeech 1,500 drawn from 7 evenly spaced
  shards of 38. TED-LIUM isn't in that dataset, so it's missing. Subsample WER is good for ranking, but expect about
  ±0.5 point against the full set.
- **Scoring:** the leaderboard's `EnglishTextNormalizer` on reference and hypothesis, corpus-level WER (all errors over
  all reference words), references that are empty after normalizing are dropped (1,017 AMI clips).
  Sanity check: Parakeet v2 here vs the leaderboard's published v2 (quoted from memory by the reviewer, approximate):
  LS-clean 1.82 vs 1.69, LS-other 3.25 vs 3.19, VoxPopuli 6.07 vs 5.95, Earnings22 11.08 vs 11.15, AMI 11.56 vs 11.16,
  SPGI 2.28 vs 2.17.
- **Engines** (all on-device, English, whole clip fed as a file, no custom vocabulary, no cleanup or formatting step):
  - Parakeet v2 and v3: FluidAudio 0.15.5, Core ML on the Neural Engine, `parallelChunkConcurrency: 1`, fresh decoder
    state per clip. This is what Aere's keyboard runs (v2 by default, v3 for non-English). **Hex's iOS app runs
    the same Parakeet v2 in its app**, so those numbers also stand for Hex's Parakeet path.
  - Apple Speech: `SpeechTranscriber(.progressiveTranscription)`, final results only. Aere uses it for live text and as
    the fallback; **Hex's keyboard uses this Apple model by default**.
  - Apple Dictation: `DictationTranscriber(.progressiveLongDictation)`, the closest available proxy for Apple's own
    keyboard dictation (whether the system keyboard uses exactly this model isn't documented).

## Results: WER % (lower is better)

| Set | Parakeet v2 | Parakeet v3 | Apple Speech | Apple Dictation |
|---|---|---|---|---|
| LibriSpeech test-clean | **1.82** | 2.30 | 1.86 | 7.64 |
| LibriSpeech test-other | **3.25** | 4.13 | 4.66 | 14.79 |
| VoxPopuli | **6.07** | 6.37 | 9.58 | 14.71 |
| Earnings22 | **11.08** | 12.28 | 12.44 | 20.63 |
| AMI | **11.56** | 12.67 | 13.87 | 21.82 |
| Common Voice (4,000 sample) | 8.67 | **8.42** | 13.01 | 21.30 |
| GigaSpeech (1,492 sample) | 8.80 | **8.74** | 9.17 | 13.66 |
| SPGISpeech (1,500 sample) | **2.28** | 3.85 | 4.51 | 8.54 |
| **Average of the 8** | **6.69** | 7.35 | 8.64 | 15.39 |

Parakeet v2 wins or is within noise of first on every set. Apple Speech is level with it only on LibriSpeech
test-clean and close on GigaSpeech; elsewhere it trails by 1 to 4 points. Apple Dictation is far behind (about 2x the
errors of Apple Speech). v3, the multilingual model, is a bit worse than v2 on English, as expected.

## Speed (single stream, whole clip, this Mac)

Median RTFx over sets, audio seconds per second of compute: Parakeet v2/v3 about 100-150x (AMI 55-63x because its median
clip is 1.5 s), Apple Speech 45-75x, Apple Dictation 18-26x. Median per-clip latency about 50-60 ms for Parakeet v2
(`lat_p50_ms` in the JSON) against 130+ ms for Apple Speech. **These are not leaderboard RTFx and not iPhone numbers.**
Apple's time includes building a new `SpeechAnalyzer` per clip, Parakeet's does not, and both include reading the file.
Treat the ordering as real and the ratios as rough.

## Fairness review and what it changed

An independent reviewer read the harness and the outputs. Findings and what I did:

1. **Parakeet can't process clips under about 0.3 s** (`invalidAudioData`), and the harness scores those as empty
   (all deletions). That hits AMI (1,038 clips of which 793 are scored; 11 on Earnings22, 3 on GigaSpeech; none elsewhere).
   AMI on clips of 1 s or longer: Parakeet v2 9.72, v3 10.90, Apple Speech 12.60, Dictation 19.23, so the ranking is
   unchanged. In the app Apple takes over when Parakeet yields nothing, so the shipping behavior on these clips is
   closer to Apple's number. A probe of 500 AMI clips under 1 s, with silence added to reach 1.2 s: Parakeet v2 went from
   32.6 (82 failures) to 25.96 (none), Apple Speech from 31.42 to 26.55. **Padding very short clips before Parakeet
   is a free fix worth making in the keyboard**; I haven't touched the app.
2. **Could Apple be losing the first and last words of a file?** I ran 300 clips each of VoxPopuli and Earnings22 with
   and without 0.5 s of silence on each side. Apple Speech VoxPopuli 9.94 → 10.07, Dictation 15.44 → 15.23;
   Earnings22 Apple Speech 12.81 → 14.51. Padding doesn't help Apple, and it hurts Parakeet (v2 VoxPopuli 6.47 → 7.60),
   so Apple's gap is model behavior, not a file-edge artifact.
3. **Speed definitions differ** (above): documented, not changed.
4. **Reference style:** the leaderboard's references are verbatim for AMI and edited for Earnings22 and SPGISpeech. AMI is
   full of one-word backchannels, so don't over-read it. One 49 s Common Voice clip with a short reference adds a
   few insertions to Parakeet, under 0.3 point.
5. Scorer fixes made after review: failures are counted over all clips, and failed clips no longer count toward RTFx or latency.

## Not covered (be honest in any public claim)

- **No iPhone numbers.** Apple's speech models don't run in the iOS Simulator, and no device was available. Speed and
  memory on a phone will differ. Accuracy of the Core ML Parakeet model should not.
- **Not run:** Hex's Parakeet Ultra, Whisper (WhisperKit), TED-LIUM, full Common Voice / GigaSpeech / SPGISpeech, and
  an end-to-end check through the real keyboard in the simulator. Gboard, Wispr Flow and other cloud or closed
  apps can't be measured fairly.
- This is raw engine accuracy on read, meeting and talk speech. Aere's custom vocabulary, spoken formatting and
  cleanup aren't in it, and neither is live-caption behavior or noisy-room use.
- The "native keyboard dictation" row is a proxy (Apple's `DictationTranscriber`).

Raw numbers: `2026-12-13-open-asr-results.json` (per set and engine: WER, error counts, failures, RTFx, latency p50/p95, and the probes).
