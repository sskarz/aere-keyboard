#!/usr/bin/env bash
# Downloads the raw language data into the untracked tools/.cache/ (one directory per source) and rebuilds
# AereKeyboard/Resources/en_US.kbdict. Downloads are data only: parsed, never executed. Sources, licences and versions:
# tools/LANGUAGE_DATA_SOURCES.md. The build needs numpy and pyarrow (run through uv; build tools never ship).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$ROOT/tools/.cache"
mkdir -p "$CACHE/aosp" "$CACHE/scowl" "$CACHE/tatoeba" "$CACHE/taskmaster" "$CACHE/soda" "$CACHE/benchmarks" "$CACHE/dev"

TASKMASTER_REV=d92cb6af3005f1dc09c39e75e7daf4a04905e00b
SODA_REV=fdc848ab0183208ea7808206c91c724414d0a071

fetch() { # <url> <out>
  [[ -f "$2" ]] || curl -sSfL -o "$2" "$1"
}

if [[ ! -f "$CACHE/aosp/en_US_wordlist.combined" ]]; then
  curl -sSf -o "$CACHE/aosp/en_US_wordlist.combined.gz.b64" \
    "https://android.googlesource.com/platform/packages/inputmethods/LatinIME/+/refs/heads/main/dictionaries/en_US_wordlist.combined.gz?format=TEXT"
  base64 -D -i "$CACHE/aosp/en_US_wordlist.combined.gz.b64" -o "$CACHE/aosp/en_US_wordlist.combined.gz"
  gunzip -kf "$CACHE/aosp/en_US_wordlist.combined.gz"
fi
fetch "http://app.aspell.net/create?max_size=70&spelling=US&max_variant=1&diacritic=strip&special=hacker&special=roman-numerals&download=wordlist&encoding=utf-8&format=inline" \
  "$CACHE/scowl/scowl_us_70.txt"
fetch "https://downloads.tatoeba.org/exports/per_language/eng/eng_sentences.tsv.bz2" "$CACHE/tatoeba/eng_sentences.tsv.bz2"
for f in TM-1-2019/self-dialogs.json TM-1-2019/woz-dialogs.json TM-2-2020/data/flights.json \
         TM-2-2020/data/food-ordering.json TM-2-2020/data/hotels.json TM-2-2020/data/movies.json \
         TM-2-2020/data/music.json TM-2-2020/data/restaurant-search.json TM-2-2020/data/sports.json; do
  fetch "https://raw.githubusercontent.com/google-research-datasets/Taskmaster/$TASKMASTER_REV/$f" \
    "$CACHE/taskmaster/$(echo "$f" | tr '/' '_')"
done
fetch "https://huggingface.co/datasets/allenai/soda/resolve/$SODA_REV/train.parquet" "$CACHE/soda/train.parquet"
# The Leipzig Corpora Collection is not downloaded or used: its licence version can't be confirmed (see
# tools/LANGUAGE_DATA_SOURCES.md, "Evaluated, not used"). Without --unigram-corpus, the context-free word frequencies
# are calibrated against the n-gram corpus's own word counts.

# The benchmark harness's corpora (held-out typing, prediction and dictation sentences) are excluded from training.
# They live on the benchmarks branch; when it isn't checked out, the copies already in the cache are used.
BENCH_REF="${BENCH_REF:-worktree-agent-a819831f797619b21}"
for f in typing/sentences.json:typing-sentences.json dictation/scripts.json:dictation-scripts.json; do
  src="${f%%:*}"; dst="${f##*:}"
  if git -C "$ROOT" cat-file -e "$BENCH_REF:benchmarks/corpus/$src" 2>/dev/null; then
    git -C "$ROOT" show "$BENCH_REF:benchmarks/corpus/$src" > "$CACHE/benchmarks/$dst"
  fi
done
EXCLUDE=("$ROOT"/AereKeyboardTests/*.swift)
[[ -d "$ROOT/benchmarks/corpus" ]] && while IFS= read -r f; do EXCLUDE+=("$f"); done < <(find "$ROOT/benchmarks/corpus" -name '*.json')
for f in "$CACHE"/benchmarks/*.json; do [[ -f "$f" ]] && EXCLUDE+=("$f"); done

# dev400 (the tuning set; never locked300) as JSON, so the build also reports its perplexity.
python3 -I -B -c 'import json, sys; sys.path.insert(0, sys.argv[1]); import dedupe_against_eval as d
json.dump(d.read_swift_list("AereKeyboardTests/EvalCorpus.swift", "dev400"), open(sys.argv[2], "w"))' \
  "$ROOT/tools" "$CACHE/dev/dev400.json"

cd "$CACHE"
uv run --no-project --with numpy --with pyarrow python -I "$ROOT/tools/build_language_model.py" \
  --aosp "$CACHE/aosp/en_US_wordlist.combined" \
  --scowl "$CACHE/scowl/scowl_us_70.txt" \
  --tatoeba "$CACHE/tatoeba/eng_sentences.tsv.bz2" \
  --taskmaster "$CACHE"/taskmaster/*.json \
  --soda "$CACHE/soda/train.parquet" --soda-dialogues 55000 \
  --exclude "${EXCLUDE[@]}" \
  --dev "$ROOT/AereKeyboardTests/TypingReplayCorpus.swift" "$CACHE/dev/dev400.json" \
  --report "$CACHE/build-report.json" \
  --out "$ROOT/AereKeyboard/Resources/en_US.kbdict" "$@"
