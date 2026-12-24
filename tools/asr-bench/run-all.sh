#!/bin/bash
# usage: run-all.sh <data-wav-dir> <out-dir> <leaderboard-repo> <python> engine...
# One engine at a time over every manifest, so RTFx isn't skewed by two engines sharing the Neural Engine.
set -u
DATA=$1; OUT=$2; REPO=$3; PY=$4; shift 4
BIN="$(cd "$(dirname "$0")" && pwd)/.build/release/asr-bench"; SCORE="$(cd "$(dirname "$0")" && pwd)/score.py"
mkdir -p "$OUT"
for e in "$@"; do
  for s in librispeech-clean librispeech-other voxpopuli earnings22 ami common_voice gigaspeech spgispeech; do
    [ -f "$OUT/$e.$s.score.json" ] && continue
    "$BIN" --engine "$e" --manifest "$DATA/$s/manifest.jsonl" --out "$OUT/$e.$s.jsonl" 2> "$OUT/$e.$s.log" \
      && "$PY" "$SCORE" "$REPO" "$DATA/$s/manifest.jsonl" "$OUT/$e.$s.jsonl" --json "$OUT/$e.$s.score.json" >/dev/null
    echo "$(date +%T) $e $s $(cat "$OUT/$e.$s.score.json" 2>/dev/null)"
  done
done
