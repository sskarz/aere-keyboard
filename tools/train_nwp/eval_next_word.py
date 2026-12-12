#!/usr/bin/env python3
"""Model-only next-word check on EvalCorpus.dev400 (the tuning set; never the locked set), for comparing training runs
before exporting one. It mirrors the keyboard's context: the sentence since the last . ! ? (one model sequence from
<s>), commas as tokens, numbers and unknown words as <unk>. For every word after the first that has letters and no
digits it reports whether the target is in the model's top 3 real words (one-letter words take a slot but never count,
as the bar reader ignores them) and the perplexity of the in-vocabulary targets.

  python -I tools/train_nwp/eval_next_word.py --weights <run>/weights.npz --data <prep dir> \
      [--swift AereKeyboardTests/EvalCorpus.swift] [--k 3] [--misses misses.txt]

The keyboard's real number mixes this model with the n-gram and reads the bar: use the judge
(scripts/perf-judge.sh --neural) for that. 2026-11-24, shipped model: top-3 31.86%, target perplexity 99.3.
"""
import argparse
import math
import os
import re
import sys

import numpy as np


def dev400(swift_path):
    src = open(swift_path, encoding="utf-8").read()
    i = src.index("static let dev400: [String] = [")
    j = src.index("\n    ]", i)
    return re.findall(r'^\s*"((?:[^"\\]|\\.)*)",?\s*$', src[i:j], re.M)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--weights", required=True)
    ap.add_argument("--data", required=True, help="prepare_data.py output (vocab.txt)")
    ap.add_argument("--swift", default=os.path.join(os.path.dirname(__file__), "../../AereKeyboardTests/EvalCorpus.swift"))
    ap.add_argument("--k", type=int, default=3)
    ap.add_argument("--misses", default="")
    args = ap.parse_args()
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import mlx.core as mx
    from train import LSTMP

    vocab = open(os.path.join(args.data, "vocab.txt")).read().split("\n")[:-1]
    index = {w: i for i, w in enumerate(vocab)}
    w = np.load(args.weights)
    layers = sum(1 for k in w.files if k.startswith("w."))
    emb = w["embedding.weight"].shape[1]
    hidden = w["w.0"].shape[1] // 4
    model = LSTMP(len(vocab), emb, hidden, layers, 0.0)
    model.load_weights([(k, mx.array(w[k])) for k in w.files])
    model.eval()

    hits = total = 0
    ce_sum, ce_n = 0.0, 0
    misses = []
    for sentence in dev400(args.swift):
        raw = sentence.split(" ")
        ctx = []
        for wi, t in enumerate(raw):
            core = t.rstrip(".,!?;:")
            trail = t[len(core):]
            word = re.sub(r"[^a-z']", "", core.lower().replace("’", "'").strip("'\""))
            is_word = bool(re.search(r"[A-Za-z]", core)) and not re.search(r"\d", core)
            if wi > 0 and is_word:
                lp = np.array(model(mx.array([[1] + ctx]))[0, -1])
                lp[:4] = -1e9
                top = [vocab[i] for i in np.argsort(-lp)[:args.k]]
                hit = word in top and len(word) > 1
                total += 1
                hits += hit
                if word in index:
                    m = lp.max()
                    ce_sum += m + math.log(np.exp(lp - m).sum()) - lp[index[word]]
                    ce_n += 1
                if not hit:
                    misses.append(f"{' '.join(raw[:wi])} || {word} || {top}")
            ctx.append(index.get(word, 0) if is_word else 0)
            if "," in trail:
                ctx.append(3)
            if any(c in trail for c in ".!?"):
                ctx = []
            ctx = ctx[-24:]
    print(f"dev400 model-only top{args.k} {hits}/{total} = {hits / total * 100:.2f}%, "
          f"target perplexity {math.exp(ce_sum / max(1, ce_n)):.2f}")
    if args.misses:
        open(args.misses, "w").write("\n".join(misses) + "\n")


if __name__ == "__main__":
    main()
