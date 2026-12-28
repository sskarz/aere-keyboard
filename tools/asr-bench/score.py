#!/usr/bin/env python3
"""Score asr-bench output with the Open ASR Leaderboard's English normalizer (huggingface/open_asr_leaderboard).

usage: score.py <leaderboard-repo> <manifest.jsonl> <hyp.jsonl> [--json out.json]
Prints WER (percent, corpus level: total errors / total reference words), RTFx (audio s / transcribe s), and latency.
"""
import argparse, json, sys, statistics, importlib.util, os
a = argparse.ArgumentParser()
a.add_argument("repo"); a.add_argument("manifest"); a.add_argument("hyp"); a.add_argument("--json"); a.add_argument("--min-dur", type=float, default=0); a.add_argument("--skip-failed", action="store_true")
a = a.parse_args()
sys.path.insert(0, a.repo)
spec = importlib.util.spec_from_file_location("normalizer_pkg", os.path.join(a.repo, "normalizer", "normalizer.py"),
                                              submodule_search_locations=None)
import types
pkg = types.ModuleType("normalizer"); pkg.__path__ = [os.path.join(a.repo, "normalizer")]; sys.modules["normalizer"] = pkg
from normalizer.normalizer import EnglishTextNormalizer
from jiwer import process_words
norm = EnglishTextNormalizer()

hyps = [json.loads(l) for l in open(a.hyp)]
# match by order (manifest order == output order, with skip/limit applied from the start)
man = [json.loads(l) for l in open(a.manifest)]
errs = ins = dele = sub = nref = 0
sec = dur = 0.0; lat = []; failures = 0; n = 0
for m, h in zip(man, hyps):
    assert m["id"] == h["id"], (m["id"], h["id"])
    ref = norm(m["text"]).strip()
    if not ref or m["text"].strip() == "ignore time segment in scoring":
        continue
    if h.get("err"):
        failures += 1
        if a.skip_failed: continue
    if m["dur"] < a.min_dur: continue
    hyp = norm(h["hyp"]).strip()
    o = process_words(ref, hyp if hyp else "")
    ins += o.insertions; dele += o.deletions; sub += o.substitutions; nref += len(ref.split())
    n += 1
    if not h.get("err"):
        sec += h["sec"]; dur += h["dur"]; lat.append(h["sec"])
wer = 100 * (ins + dele + sub) / nref
lat.sort()
res = dict(utterances=n, ref_words=nref, wer=round(wer, 2), sub=sub, dele=dele, ins=ins, failures=failures,
           audio_h=round(dur / 3600, 3), rtfx=round(dur / sec, 1), lat_p50_ms=round(1000 * lat[len(lat) // 2], 1),
           lat_p95_ms=round(1000 * lat[int(len(lat) * .95)], 1))
print(json.dumps(res))
if a.json: json.dump(res, open(a.json, "w"))
