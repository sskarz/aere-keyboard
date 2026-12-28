#!/usr/bin/env python3
"""Probe manifests for the fairness checks: same clips, with and without silence padding.
usage: make-probes.py <wav-dir> <out-dir>
  edge-<set>-orig / edge-<set>-pad : 300 random clips of voxpopuli and earnings22, 0.5 s of silence added on each side
  short-ami-orig / short-ami-pad   : 500 random AMI clips under 1 s, padded with silence to 1.2 s (centered)
"""
import json, os, random, sys
import numpy as np, soundfile as sf
src, out = sys.argv[1:3]
def pad(path, dst, lead, tail):
    x, sr = sf.read(path, dtype="int16"); sf.write(dst, np.concatenate([np.zeros(int(lead*sr), "int16"), x, np.zeros(int(tail*sr), "int16")]), sr, subtype="PCM_16")
def write(name, rows, f):
    d = os.path.join(out, name); os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "manifest.jsonl"), "w") as m:
        for r in rows:
            r = dict(r); r["wav"], r["dur"] = f(r)
            m.write(json.dumps(r) + "\n")
def load(s): return [json.loads(l) for l in open(os.path.join(src, s, "manifest.jsonl"))]
for s in ("voxpopuli", "earnings22"):
    rows = random.Random(7).sample(load(s), 300)
    write(f"edge-{s}-orig", rows, lambda r: (r["wav"], r["dur"]))
    def padded(r, s=s):
        p = os.path.join(out, f"edge-{s}-pad", os.path.basename(r["wav"])); pad(r["wav"], p, .5, .5); return p, r["dur"] + 1.0
    os.makedirs(os.path.join(out, f"edge-{s}-pad"), exist_ok=True); write(f"edge-{s}-pad", rows, padded)
rows = [r for r in load("ami") if r["dur"] < 1.0 and r["text"].strip()]
rows = random.Random(7).sample(rows, 500)
write("short-ami-orig", rows, lambda r: (r["wav"], r["dur"]))
def padshort(r):
    p = os.path.join(out, "short-ami-pad", os.path.basename(r["wav"])); extra = max(0, 1.2 - r["dur"]); pad(r["wav"], p, extra/2, extra/2); return p, max(1.2, r["dur"])
os.makedirs(os.path.join(out, "short-ami-pad"), exist_ok=True); write("short-ami-pad", rows, padshort)
