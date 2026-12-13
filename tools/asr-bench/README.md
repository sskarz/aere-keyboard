# asr-bench

Runs one speech engine over a manifest of 16 kHz WAV clips and scores it the way the Hugging Face Open ASR Leaderboard
does. Results and caveats: `docs/benchmarks/2026-12-13-open-asr-benchmarks.md`.

1. Data: download shards from `hf-audio/open-asr-leaderboard` (public) into `<raw>/<set>/`, then
   `python prepare.py <raw> <wav-dir> <set> [--sample N --seed S]` (needs `pyarrow soundfile numpy`, `ffmpeg`).
2. `swift build -c release` (FluidAudio is pinned to 0.15.5, the version the app uses; macOS 26+ for SpeechAnalyzer).
3. `./run-all.sh <wav-dir> <out-dir> <open_asr_leaderboard clone> <python with jiwer, regex, num2words, kaldialign> parakeet-v2 parakeet-v3 apple-speech apple-dictation`
   runs one engine at a time (so Neural Engine sharing doesn't skew speed) and writes `<engine>.<set>.jsonl` and `.score.json`.
4. `score.py` applies the leaderboard's `EnglishTextNormalizer` and reports corpus-level WER. `--min-dur` and `--skip-failed`
   give the "common clips" views. `make-probes.py` builds the padding probes used in the fairness checks.
