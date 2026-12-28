#!/usr/bin/env python3
"""Open ASR Leaderboard parquet shards -> 16 kHz mono WAV files + manifest.jsonl.

usage: prepare.py <raw-dir> <out-dir> <set> [--sample N --seed S]
  <set> is a subfolder of hf-audio/open-asr-leaderboard (librispeech, ami, ...). Under <raw-dir>/<set>/*.parquet.
  librispeech holds two splits (test.clean, test.other); each becomes its own manifest.
"""
import argparse, io, json, os, random, subprocess, sys, glob
import numpy as np, pyarrow.parquet as pq, soundfile as sf

ap = argparse.ArgumentParser()
ap.add_argument("raw"); ap.add_argument("out"); ap.add_argument("name")
ap.add_argument("--sample", type=int, default=0); ap.add_argument("--seed", type=int, default=0)
a = ap.parse_args()

def decode(b):
    try:
        x, sr = sf.read(io.BytesIO(b), dtype="float32", always_2d=True)
        x = x.mean(axis=1)
    except Exception:
        p = subprocess.run(["ffmpeg", "-v", "error", "-i", "pipe:0", "-f", "f32le", "-ac", "1", "-ar", "16000", "pipe:1"],
                           input=b, capture_output=True, check=True)
        return np.frombuffer(p.stdout, dtype=np.float32), 16000
    return x, sr

groups = {}
for f in sorted(glob.glob(os.path.join(a.raw, a.name, "*.parquet"))):
    split = os.path.basename(f).split("-")[0]
    key = a.name if a.name != "librispeech" else "librispeech-" + split.replace("test.", "")
    groups.setdefault(key, []).append(f)

for key, files in groups.items():
    d = os.path.join(a.out, key); os.makedirs(d, exist_ok=True)
    rows = []
    for f in files:
        t = pq.read_table(f)
        rows += t.to_pylist()
    if a.sample and len(rows) > a.sample:
        random.Random(a.seed).shuffle(rows); rows = rows[:a.sample]
    man = open(os.path.join(d, "manifest.jsonl"), "w")
    total = 0.0
    for i, r in enumerate(rows):
        x, sr = decode(r["audio"]["bytes"])
        if sr != 16000:
            x = np.frombuffer(subprocess.run(["ffmpeg", "-v", "error", "-f", "f32le", "-ar", str(sr), "-ac", "1", "-i", "pipe:0",
                                              "-f", "f32le", "-ar", "16000", "pipe:1"], input=x.tobytes(), capture_output=True, check=True).stdout, dtype=np.float32)
        uid = str(r.get("id") or i).replace("/", "_")
        p = os.path.join(d, f"{i:06d}.wav")
        sf.write(p, x, 16000, subtype="PCM_16")
        dur = len(x) / 16000; total += dur
        man.write(json.dumps({"id": uid, "wav": p, "text": r["text"], "dur": round(dur, 3)}) + "\n")
    man.close()
    print(f"{key}: {len(rows)} utterances, {total/3600:.2f} h -> {d}", file=sys.stderr)
