#!/usr/bin/env python3
"""Writes a trained network as the flat file `AereKeyboard/SwipeNetwork.swift` maps, and a parity file for its test.

  python -I tools/train_swipe/export.py --run ~/aere-swipe-data/runs/<name> \
      --out AereKeyboard/Resources/Swipe.kbswipe --parity AereKeyboardTests/Fixtures/swipe-parity.json

  python -I tools/train_swipe/export.py --tiny --out AereKeyboardTests/Fixtures/swipe-tiny.kbswipe \
      --parity AereKeyboardTests/Fixtures/swipe-tiny.json

`--tiny` writes a small network of random weights instead of a trained one: enough to hold the Swift side to this one.

The norms are folded into the convolutions, so the keyboard only multiplies, adds and clips. Little-endian:

  "KBSW"  u32 version (1)
  u32 x 6: features, points, channels, basis, reader width, block count
  u32 x 2 per block: dilation, and 1 if it comes after the halving
  the tensors as float16, each row by row, in this order (C channels, F features, B basis, R reader):
    enter C x F, C                       a dense layer at every point
    per block: wide (3 C) x C, C         rows are inputs: the three taps one after another
               mix C x C, C
    halve (2 C) x C, C                   between the two groups of blocks
    pattern C x B, B; blank C, 1
    reader in 2 x R, R; reader out R x B, B

`enter`, like the rest, is stored inputs x outputs (F x C), the way `x * W` wants it.

The parity file holds made-up paths (never the dataset's) with the features and log-probabilities computed here from the
float16 weights.
"""

import argparse
import json
import os
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np
import torch

import common
from model import SwipeNetwork, ctc


def folded(conv, norm):
    """A convolution without bias and the norm after it, as one convolution: (weight, bias)."""
    scale = norm.weight / torch.sqrt(norm.running_var + norm.eps)
    return conv.weight * scale[:, None, None], norm.bias - norm.running_mean * scale


def flat(weight):
    """A Conv1d weight (out, in, taps) as (taps * in, out)."""
    out, inputs, taps = weight.shape
    return weight.permute(2, 1, 0).reshape(taps * inputs, out)


def tensors(network):
    """Every tensor in file order, as float16 values."""
    out = []
    def layer(conv, norm):
        weight, bias = folded(conv, norm)
        out.extend([flat(weight), bias])
    def block(b):
        layer(b.wide, b.wide_norm)
        layer(b.mix, b.mix_norm)
    layer(network.enter, network.enter_norm)
    for b in network.early:
        block(b)
    layer(network.halve, network.halve_norm)
    for b in network.late:
        block(b)
    out.extend([flat(network.pattern.weight), network.pattern.bias, flat(network.blank.weight), network.blank.bias])
    out.extend([network.reader_in.weight.T, network.reader_in.bias, network.reader_out.weight.T, network.reader_out.bias])
    return [t.detach().cpu().numpy().astype("<f2") for t in out]


def run_flat(arrays, shape, seen, points, centres):
    """The network from the file's tensors alone: what the Swift side does, in numpy. (one swipe) -> (STEPS, K + 1)"""
    values = iter(a.astype(np.float32) for a in arrays)
    def dense(x):
        weight, bias = next(values), next(values)
        return x @ weight + bias
    def taps(x, dilation):
        padded = np.pad(x, ((dilation, dilation), (0, 0)))
        return np.concatenate([padded[: len(x)], x, padded[2 * dilation :]], axis=1)
    def block(x, dilation):
        return x + dense(np.maximum(dense(taps(x, dilation)), 0))
    x = np.maximum(dense(seen.T), 0)
    for d in shape["early"]:
        x = block(x, d)
    x = np.maximum(dense(np.concatenate([x[0::2], x[1::2]], axis=1)), 0)
    for d in shape["late"]:
        x = block(x, d)
    x = np.maximum(x, 0)
    pattern, blank = dense(x), dense(x)
    finger = (points[0::2, :2] + points[1::2, :2]) / 2
    offsets = (centres[None] - finger[:, None]).reshape(-1, 2)
    basis = dense(np.tanh(dense(offsets))).reshape(len(finger), len(centres), -1)
    logits = np.concatenate([(basis * pattern[:, None]).sum(-1), blank], axis=1)
    top = logits.max(axis=1, keepdims=True)
    return logits - top - np.log(np.exp(logits - top).sum(axis=1, keepdims=True))


def write(path, network):
    shape = network.shape
    dilations = [(d, 0) for d in shape["early"]] + [(d, 1) for d in shape["late"]]
    arrays = tensors(network)
    if not all(np.isfinite(a).all() for a in arrays):
        sys.exit("a weight doesn't fit in float16")
    with open(path, "wb") as file:
        file.write(b"KBSW" + struct.pack("<7I", 1, common.FEATURES, common.POINTS, shape["channels"], shape["basis"],
                                         shape["reader"], len(dilations)))
        for d in dilations:
            file.write(struct.pack("<2I", *d))
        for array in arrays:
            file.write(array.tobytes())
    return arrays


def tiny_network():
    torch.manual_seed(5)
    network = SwipeNetwork(channels=12, early=(1, 2), late=(1, 4), basis=6, reader=8)
    for block in [*network.early, *network.late]:
        torch.nn.init.normal_(block.mix_norm.weight, 0.5, 0.1)
    for _ in range(20):  # give the norms something to fold
        network(torch.randn(16, common.FEATURES, common.POINTS), torch.randn(16, common.POINTS, 3), torch.randn(16, 26, 2))
    return network


def made_up_swipes():
    """Words drawn on QWERTY with rounded corners, uneven speed and a pause: raw touches in pitches, q at (0, 0)."""
    rng = np.random.default_rng(7)
    centres = common.qwerty()
    for word, timed in (("the", True), ("hello", True), ("keyboard", True), ("it", True), ("swipe", False)):
        corners = centres[common.spelling(word)] + rng.normal(0, 0.15, (len(common.spelling(word)), 2))
        touches, clock = [], 0.0
        for a, b in zip(corners, corners[1:]):
            count = max(3, int(np.hypot(*(b - a)) * 5))
            for i in range(count):
                share = i / count
                touches.append((*(a + (b - a) * (3 * share**2 - 2 * share**3)), clock))
                clock += 1 / 60
        touches.append((*corners[-1], clock))
        touches.insert(4, (*touches[3][:2], touches[3][2] + 0.004))  # a finger that stood still
        yield word, np.array(touches), timed


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--run", help="the folder with best.pt")
    ap.add_argument("--tiny", action="store_true")
    ap.add_argument("--out", required=True)
    ap.add_argument("--parity", required=True)
    a = ap.parse_args()
    if a.tiny:
        network = tiny_network()
    elif a.run:
        saved = torch.load(os.path.join(os.path.expanduser(a.run), "best.pt"), map_location="cpu", weights_only=True)
        network = SwipeNetwork(**saved["shape"])
        network.load_state_dict(saved["weights"])
    else:
        ap.error("--run or --tiny")
    network.eval()
    arrays = write(a.out, network)

    centres = common.qwerty()
    middle = common.origin(centres)
    cases, worst = [], 0.0
    for word, touches, timed in made_up_swipes():
        path = common.without_repeats(touches.copy())
        path[:, :2] -= middle
        points, length = common.resample(path, common.POINTS)
        batch = torch.from_numpy(points.astype(np.float32))[None]
        seen = common.features(batch, torch.tensor([length], dtype=torch.float32), torch.tensor([float(timed)]))
        flat_out = run_flat(arrays, network.shape, seen[0].numpy(), points.astype(np.float32), centres - middle)
        with torch.no_grad():
            full = network(seen, batch, torch.from_numpy(centres - middle)[None])[0].numpy()
        worst = max(worst, float(np.abs(np.exp(flat_out) - np.exp(full)).max()))
        keys = common.spelling(word)
        cost = ctc(torch.from_numpy(flat_out)[None], torch.tensor([keys]), torch.tensor([len(keys)])).item()
        cases.append(dict(word=word, x=touches[:, 0].tolist(), y=touches[:, 1].tolist(), t=touches[:, 2].tolist() if timed else None,
                          features=np.round(seen[0].numpy().T, 5).tolist(), logProbs=np.round(flat_out, 4).tolist(), cost=round(cost, 4)))
    if worst > 0.02:
        sys.exit(f"the flat file and the trained network differ by {worst:.3f} in a probability")
    os.makedirs(os.path.dirname(os.path.abspath(a.parity)), exist_ok=True)
    with open(a.parity, "w") as file:
        json.dump(dict(cases=cases), file)
    print(f"{os.path.getsize(a.out):,} bytes; largest difference in a probability from float16 and folding: {worst:.5f}")


if __name__ == "__main__":
    main()
