#!/usr/bin/env python3
"""Converts train.py's weights.npz into the keyboard's Core ML next-word model and its vocabulary map.

One step of the LSTMP per call (one word in, next-word logits out), with the recurrent state passed in and out
explicitly so the keyboard can cache it per sentence prefix:

  inputs   token i32[1], h f32[L,1,E], c f32[L,1,H]
  outputs  logits f32[1,V], h_out f32[L,1,E], c_out f32[L,1,H]

Weights are quantised to int8 (per output channel, symmetric). The embedding is shared by the input gather and
the tied output layer, so it is stored once.

  python -I tools/train_nwp/export_coreml.py --weights <run>/weights.npz --data <prep dir> --out AereKeyboard/Resources

Writes NextWord.mlmodelc (compiled with `xcrun coremlcompiler`) and nextword_vocab.bin:
  magic "NWPV" | version u32 (1) | vocab u32 | specials u32 | layers u32 | emb u32 | hidden u32 | reserved u32
  then u16[vocab - specials]: the kbdict id of each model word (ascending, so a prefix is one contiguous range).
"""

import argparse
import os
import shutil
import struct
import subprocess
import tempfile

import numpy as np
import coremltools as ct
from coremltools.converters.mil import Builder as mb
from coremltools.converters.mil.mil import types


def build(weights, layers, emb, hidden, vocab):
    E_w = weights["embedding.weight"].astype(np.float32)
    out_b = weights["out_bias"].astype(np.float32)
    Ws = [weights[f"w.{l}"].astype(np.float32) for l in range(layers)]
    bs = [weights[f"b.{l}"].astype(np.float32) for l in range(layers)]
    Ps = [weights[f"p.{l}"].astype(np.float32) for l in range(layers)]
    H, E = hidden, emb

    @mb.program(input_specs=[mb.TensorSpec(shape=(1,), dtype=types.int32),
                             mb.TensorSpec(shape=(layers, 1, E), dtype=types.fp32),
                             mb.TensorSpec(shape=(layers, 1, H), dtype=types.fp32)],
                opset_version=ct.target.iOS17)
    def prog(token, h, c):
        table = mb.const(val=E_w, name="embedding")
        x = mb.gather(x=table, indices=token, axis=0, name="embed")  # (1, E)
        hs, cs = [], []
        for l in range(layers):
            hl = mb.reshape(x=mb.slice_by_index(x=h, begin=[l, 0, 0], end=[l + 1, 1, E]), shape=[1, E])
            cl = mb.reshape(x=mb.slice_by_index(x=c, begin=[l, 0, 0], end=[l + 1, 1, H]), shape=[1, H])
            z = mb.linear(x=mb.concat(values=[x, hl], axis=1), weight=Ws[l].T.copy(), bias=bs[l], name=f"gates{l}")
            i = mb.sigmoid(x=mb.slice_by_index(x=z, begin=[0, 0], end=[1, H]))
            f = mb.sigmoid(x=mb.slice_by_index(x=z, begin=[0, H], end=[1, 2 * H]))
            g = mb.tanh(x=mb.slice_by_index(x=z, begin=[0, 2 * H], end=[1, 3 * H]))
            o = mb.sigmoid(x=mb.slice_by_index(x=z, begin=[0, 3 * H], end=[1, 4 * H]))
            c2 = mb.add(x=mb.mul(x=f, y=cl), y=mb.mul(x=i, y=g))
            m = mb.mul(x=o, y=mb.tanh(x=c2))
            x = mb.linear(x=m, weight=Ps[l].T.copy(), name=f"proj{l}")
            hs.append(mb.reshape(x=x, shape=[1, 1, E]))
            cs.append(mb.reshape(x=c2, shape=[1, 1, H]))
        logits = mb.linear(x=x, weight=table, bias=out_b, name="logits")
        h_out = mb.concat(values=hs, axis=0, name="h_out") if layers > 1 else mb.identity(x=hs[0], name="h_out")
        c_out = mb.concat(values=cs, axis=0, name="c_out") if layers > 1 else mb.identity(x=cs[0], name="c_out")
        return logits, h_out, c_out

    return prog


def reference_step(weights, layers, emb, hidden, token, h, c):
    E_w = weights["embedding.weight"]
    x = E_w[token]
    H = hidden
    sig = lambda v: 1 / (1 + np.exp(-v))
    hs, cs = [], []
    for l in range(layers):
        z = np.concatenate([x, h[l]]) @ weights[f"w.{l}"] + weights[f"b.{l}"]
        i, f, g, o = sig(z[:H]), sig(z[H:2 * H]), np.tanh(z[2 * H:3 * H]), sig(z[3 * H:])
        c2 = f * c[l] + i * g
        x = (o * np.tanh(c2)) @ weights[f"p.{l}"]
        hs.append(x)
        cs.append(c2)
    return x @ E_w.T + weights["out_bias"], np.stack(hs), np.stack(cs)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--weights", required=True)
    ap.add_argument("--data", required=True, help="prepare_data.py output (vocab_kbdict_ids.u16)")
    ap.add_argument("--out", required=True)
    ap.add_argument("--quantize", default="int8", choices=["int8", "none", "pal6"])
    args = ap.parse_args()

    w = dict(np.load(args.weights))
    layers = sum(1 for k in w if k.startswith("w."))
    vocab, emb = w["embedding.weight"].shape
    hidden = w["w.0"].shape[1] // 4
    print(f"layers {layers} emb {emb} hidden {hidden} vocab {vocab}")

    prog = build(w, layers, emb, hidden, vocab)
    model = ct.convert(prog, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
                       compute_precision=ct.precision.FLOAT16)
    if args.quantize == "int8":
        cfg = ct.optimize.coreml.OptimizationConfig(global_config=ct.optimize.coreml.OpLinearQuantizerConfig(
            mode="linear_symmetric", dtype="int8", granularity="per_channel", weight_threshold=2048))
        model = ct.optimize.coreml.linear_quantize_weights(model, config=cfg)
    elif args.quantize == "pal6":
        cfg = ct.optimize.coreml.OptimizationConfig(global_config=ct.optimize.coreml.OpPalettizerConfig(
            nbits=6, mode="kmeans", granularity="per_grouped_channel", group_size=16, weight_threshold=2048))
        model = ct.optimize.coreml.palettize_weights(model, config=cfg)
    model.short_description = "Aere next-word LSTMP (one step): token + state -> next-word logits + state"

    # Check against the float reference on a short sentence.
    rng = np.random.default_rng(0)
    toks = [1] + list(rng.integers(4, vocab, 6))
    h = np.zeros((layers, 1, emb), np.float32)
    c = np.zeros((layers, 1, hidden), np.float32)
    hr = np.zeros((layers, emb), np.float32)
    cr = np.zeros((layers, hidden), np.float32)
    agree = 0
    for t in toks:
        out = model.predict({"token": np.array([t], np.int32), "h": h, "c": c})
        h, c = out["h_out"], out["c_out"]
        ref, hr, cr = reference_step(w, layers, emb, hidden, t, hr, cr)
        got = out["logits"][0]
        agree += len(set(np.argsort(-got)[:3]) & set(np.argsort(-ref)[:3]))
        print(f"token {t}: max |logit diff| {np.abs(got - ref).max():.3f}, top-1 ref {np.argmax(ref)} got {np.argmax(got)}")
    print(f"top-3 agreement {agree}/{3 * len(toks)}")

    os.makedirs(args.out, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        pkg = os.path.join(tmp, "NextWord.mlpackage")
        model.save(pkg)
        dest = os.path.join(args.out, "NextWord.mlmodelc")
        if os.path.exists(dest):
            shutil.rmtree(dest)
        subprocess.run(["xcrun", "coremlcompiler", "compile", pkg, tmp], check=True, stdout=subprocess.DEVNULL)
        shutil.move(os.path.join(tmp, "NextWord.mlmodelc"), dest)
    size = sum(os.path.getsize(os.path.join(dp, f)) for dp, _, fs in os.walk(dest) for f in fs)
    print(f"NextWord.mlmodelc: {size / 1e6:.2f} MB")

    ids = np.fromfile(os.path.join(args.data, "vocab_kbdict_ids.u16"), dtype=np.uint16)
    assert len(ids) == vocab - 4 and np.all(np.diff(ids.astype(np.int64)) > 0)
    with open(os.path.join(args.out, "nextword_vocab.bin"), "wb") as fh:
        fh.write(b"NWPV" + struct.pack("<7I", 1, vocab, 4, layers, emb, hidden, 0))
        fh.write(ids.astype("<u2").tobytes())
    print("wrote nextword_vocab.bin")


if __name__ == "__main__":
    main()
