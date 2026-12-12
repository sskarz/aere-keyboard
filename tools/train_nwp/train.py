#!/usr/bin/env python3
"""Trains the keyboard's neural next-word model with MLX (Apple silicon GPU).

Model: a word-level LSTM with a recurrent projection (LSTMP, as in Gboard's on-device next-word model), tied
input/output embeddings, 16,384-word vocabulary from prepare_data.py.

  x_t = E[token]                         (256)
  per layer: gates = [x; h] W + b        (4 x 1024: input, forget, cell, output)
             c = f*c + i*g,  h = (o * tanh(c)) P      (P: 1024 -> 256)
  logits = h E^T + b_out                 (16,384)

  python -I tools/train_nwp/train.py --data <prepare_data out dir> --out <dir> [--epochs 1]

Writes weights.npz (float32) and a log of validation perplexity / next-word top-3 on the tuning sentences.
"""

import argparse
import json
import math
import os
import sys
import time

import mlx.core as mx
import mlx.nn as nn
import mlx.optimizers as optim
import numpy as np

UNK, BOS, EOS, COMMA = 0, 1, 2, 3
NUM_SPECIALS = 4


def log(*a):
    print(*a, file=sys.stderr, flush=True)


class LSTMP(nn.Module):
    def __init__(self, vocab, emb, hidden, layers, dropout):
        super().__init__()
        self.vocab, self.emb, self.hidden, self.layers = vocab, emb, hidden, layers
        self.embedding = nn.Embedding(vocab, emb)
        self.embedding.weight = mx.random.normal((vocab, emb)) * (emb ** -0.5)
        s = 1.0 / math.sqrt(hidden)
        self.w = [mx.random.uniform(-s, s, (2 * emb, 4 * hidden)) for _ in range(layers)]
        self.b = [mx.concatenate([mx.zeros(hidden), mx.ones(hidden), mx.zeros(2 * hidden)]) for _ in range(layers)]
        sp = 1.0 / math.sqrt(hidden)
        self.p = [mx.random.uniform(-sp, sp, (hidden, emb)) for _ in range(layers)]
        self.out_bias = mx.zeros(vocab)
        self.dropout = nn.Dropout(dropout)

    def step(self, x, hs, cs):
        new_h, new_c = [], []
        inp = x
        H = self.hidden
        for l in range(self.layers):
            z = mx.concatenate([inp, hs[l]], axis=-1) @ self.w[l] + self.b[l]
            i = mx.sigmoid(z[..., :H])
            f = mx.sigmoid(z[..., H:2 * H])
            g = mx.tanh(z[..., 2 * H:3 * H])
            o = mx.sigmoid(z[..., 3 * H:])
            c = f * cs[l] + i * g
            h = (o * mx.tanh(c)) @ self.p[l]
            new_h.append(h)
            new_c.append(c)
            inp = self.dropout(h) if l < self.layers - 1 else h
        return inp, new_h, new_c

    def __call__(self, tokens):
        B, T = tokens.shape
        x = self.dropout(self.embedding(tokens))
        hs = [mx.zeros((B, self.emb)) for _ in range(self.layers)]
        cs = [mx.zeros((B, self.hidden)) for _ in range(self.layers)]
        outs = []
        for t in range(T):
            h, hs, cs = self.step(x[:, t], hs, cs)
            outs.append(h)
        h = self.dropout(mx.stack(outs, axis=1))
        return h @ self.embedding.weight.T + self.out_bias


def load(data_dir):
    toks = np.fromfile(os.path.join(data_dir, "tokens.u16"), dtype=np.uint16)
    offs = np.fromfile(os.path.join(data_dir, "offsets.u32"), dtype=np.uint32)
    vocab = open(os.path.join(data_dir, "vocab.txt")).read().split("\n")[:-1]
    return toks, offs, vocab


def batches(toks, offs, idx, batch, max_len, rng):
    """Length-bucketed batches of (inputs, targets, mask): inputs = <s> + sentence, targets = sentence + </s>."""
    lens = np.minimum(offs[idx + 1] - offs[idx], max_len - 1)
    order = idx[np.argsort(lens + rng.random(len(idx)), kind="stable")]
    chunks = [order[i:i + batch] for i in range(0, len(order), batch)]
    rng.shuffle(chunks)
    for ch in chunks:
        L = int(min(max(offs[ch + 1] - offs[ch]), max_len - 1)) + 1
        inp = np.zeros((len(ch), L), dtype=np.int32)
        tgt = np.zeros((len(ch), L), dtype=np.int32)
        mask = np.zeros((len(ch), L), dtype=np.float32)
        for r, s in enumerate(ch):
            seq = toks[offs[s]:offs[s + 1]][:max_len - 1].astype(np.int32)
            n = len(seq)
            inp[r, 0] = BOS
            inp[r, 1:n + 1] = seq
            tgt[r, :n] = seq
            tgt[r, n] = EOS
            mask[r, :n + 1] = 1
        yield mx.array(inp), mx.array(tgt), mx.array(mask)


def tuning_sentences(path):
    if not path or not os.path.exists(path):
        return []
    return [l.strip() for l in open(path) if l.strip()]


def next_word_top3(model, vocab, sentences):
    """Proxy for the keyboard's next-word top-3: words after the first, model top-3 among real words."""
    index = {w: i for i, w in enumerate(vocab)}
    hits = total = 0
    for s in sentences:
        words = s.lower().split()
        ids = [index.get(w, UNK) for w in words]
        logits = model(mx.array([[BOS] + ids]))[0]
        logits[:, :NUM_SPECIALS] = -1e9
        top = mx.argsort(-logits, axis=-1)[:, :3]
        top = np.array(top)
        for t in range(1, len(words)):
            total += 1
            if ids[t] != UNK and ids[t] in top[t]:
                hits += 1
    return hits / max(1, total)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--tuning", default="", help="text file of tuning sentences (bench 40 + dev), one per line")
    ap.add_argument("--emb", type=int, default=256)
    ap.add_argument("--hidden", type=int, default=1024)
    ap.add_argument("--layers", type=int, default=2)
    ap.add_argument("--dropout", type=float, default=0.1)
    ap.add_argument("--batch", type=int, default=256)
    ap.add_argument("--max-len", type=int, default=32)
    ap.add_argument("--epochs", type=float, default=1.0)
    ap.add_argument("--lr", type=float, default=2e-3)
    ap.add_argument("--max-steps", type=int, default=0)
    ap.add_argument("--seed", type=int, default=7)
    ap.add_argument("--init", default="", help="weights.npz to start from (same vocabulary and sizes): fine-tuning")
    ap.add_argument("--warmup", type=int, default=1000)
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    mx.random.seed(args.seed)
    rng = np.random.default_rng(args.seed)

    toks, offs, vocab = load(args.data)
    n = len(offs) - 1
    perm = rng.permutation(n)
    val_idx = np.sort(perm[:min(20000, n // 100)])
    train_idx = perm[len(val_idx):]
    log(f"{n} sentences, {len(toks)} tokens, vocab {len(vocab)}; train {len(train_idx)}, val {len(val_idx)}")
    tuning = tuning_sentences(args.tuning)

    model = LSTMP(len(vocab), args.emb, args.hidden, args.layers, args.dropout)
    nparams = sum(v.size for _, v in nn.utils.tree_flatten(model.parameters()))
    log(f"parameters: {nparams / 1e6:.2f}M")
    if args.init:
        model.load_weights([(k, mx.array(v)) for k, v in np.load(args.init).items()])
        log(f"initialised from {args.init}")

    steps_per_epoch = math.ceil(len(train_idx) / args.batch)
    total_steps = int(steps_per_epoch * args.epochs)
    if args.max_steps:
        total_steps = min(total_steps, args.max_steps)
    warm = min(args.warmup, total_steps // 20)
    sched = optim.join_schedules([optim.linear_schedule(1e-5, args.lr, warm),
                                  optim.cosine_decay(args.lr, max(1, total_steps - warm), args.lr * 0.05)], [warm])
    opt = optim.AdamW(learning_rate=sched, weight_decay=0.01)

    def loss_fn(model, inp, tgt, mask):
        logits = model(inp)
        ce = nn.losses.cross_entropy(logits, tgt, reduction="none")
        return (ce * mask).sum() / mask.sum()

    loss_and_grad = nn.value_and_grad(model, loss_fn)
    state = [model.state, opt.state, mx.random.state]

    def train_step(inp, tgt, mask):
        loss, grads = loss_and_grad(model, inp, tgt, mask)
        grads, _ = optim.clip_grad_norm(grads, 1.0)
        opt.update(model, grads)
        return loss

    step_fn = mx.compile(train_step, inputs=state, outputs=state)

    def evaluate():
        model.eval()
        tot = cnt = 0.0
        for inp, tgt, mask in batches(toks, offs, val_idx, 512, args.max_len, np.random.default_rng(0)):
            logits = model(inp)
            ce = nn.losses.cross_entropy(logits, tgt, reduction="none")
            tot += float((ce * mask).sum())
            cnt += float(mask.sum())
        top3 = next_word_top3(model, vocab, tuning) if tuning else float("nan")
        model.train()
        return math.exp(tot / cnt), top3

    history = []
    step = 0
    t0 = time.time()
    epoch = 0
    done = False
    while not done:
        for inp, tgt, mask in batches(toks, offs, train_idx, args.batch, args.max_len, rng):
            loss = step_fn(inp, tgt, mask)
            mx.eval(state)
            step += 1
            if step % 200 == 0:
                log(f"step {step}/{total_steps} loss {float(loss):.3f} lr {float(opt.learning_rate):.2e} "
                    f"{(time.time() - t0) / step * 1000:.0f} ms/step")
            if step % 4000 == 0 or step == total_steps:
                ppl, top3 = evaluate()
                history.append({"step": step, "val_ppl": ppl, "tuning_next_top3": top3, "elapsed_s": time.time() - t0})
                log(f"EVAL step {step} val ppl {ppl:.2f} tuning next-word top3 {top3:.3f}")
                weights = dict(nn.utils.tree_flatten(model.parameters()))
                np.savez(os.path.join(args.out, "weights.npz"), **{k: np.array(v) for k, v in weights.items()})
            if step >= total_steps:
                done = True
                break
        epoch += 1
    json.dump({"args": vars(args), "parameters": nparams, "history": history},
              open(os.path.join(args.out, "train_log.json"), "w"), indent=1)
    log("done")


if __name__ == "__main__":
    main()
