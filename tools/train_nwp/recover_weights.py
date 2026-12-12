#!/usr/bin/env python3
"""Recovers train.py-format float weights and the vocabulary from the bundled NextWord.mlmodelc + nextword_vocab.bin,
so the shipped model can be fine-tuned (`train.py --init`) without its original float checkpoint. The weights are the
int8 per-row affine (symmetric) tensors in the compiled model's MIL blob file, dequantised; vocab.txt and
vocab_kbdict_ids.u16 are written like prepare_data.py's, for `prepare_data.py --vocab-from` and export_coreml.py.

  python -I tools/train_nwp/recover_weights.py <repo root> <out weights.npz> <out prep dir>

Checked 2026-11-25: the recovered model scores dev400 model-only top-3 31.79% (float original 31.86%) with
eval_next_word.py.
"""
import os, re, struct, sys
import numpy as np

repo, out_w, out_prep = sys.argv[1:4]
res = os.path.join(repo, "AereKeyboard/Resources")
mc = os.path.join(res, "NextWord.mlmodelc")
mil = open(os.path.join(mc, "model.mil")).read()
blob = open(os.path.join(mc, "weights/weight.bin"), "rb").read()

DT = {"int8": np.int8, "fp16": np.float16, "uint8": np.uint8, "fp32": np.float32}


def read_blob(dtype, shape, off):
    sentinel, _dt, size, data_off = struct.unpack_from("<IIQQ", blob, off)
    assert sentinel == 0xDEADBEEF, hex(sentinel)
    arr = np.frombuffer(blob, dtype=DT[dtype], count=size // np.dtype(DT[dtype]).itemsize, offset=data_off)
    return arr.reshape(shape)


def shape_of(s):
    return [int(x) for x in s.split(",")] if s.strip() else []


def tensor(name):
    """A const or constexpr_affine_dequantize tensor by MIL name, as float32."""
    line = next(l for l in mil.split("\n") if re.search(rf"> {re.escape(name)} = ", l))
    if "constexpr_affine_dequantize" in line:
        def part(key):
            m = re.search(rf"{key} = tensor<(\w+), \[([0-9, ]*)\]>\(BLOBFILE\(path = [^)]*\), offset = tensor<uint64, \[\]>\((\d+)\)\)\)", line)
            return read_blob(m.group(1), shape_of(m.group(2)), int(m.group(3)))
        q = part("quantized_data").astype(np.float32)
        scale = part("scale").astype(np.float32)
        zp = part("zero_point").astype(np.float32)
        axis = int(re.search(r"axis = tensor<int32, \[\]>\((-?\d+)\)", line).group(1))
        assert axis == 0
        return (q - zp[:, None]) * scale[:, None]
    m = re.search(r"val = tensor<(\w+), \[([0-9, ]*)\]>\(BLOBFILE\(path = [^)]*\), offset = tensor<uint64, \[\]>\((\d+)\)\)\)", line)
    return read_blob(m.group(1), shape_of(m.group(2)), int(m.group(3))).astype(np.float32)


w = {
    "embedding.weight": tensor("embedding_to_fp16_quantized"),
    "out_bias": tensor("logits_bias_0_to_fp16"),
}
for l in range(2):
    w[f"w.{l}"] = np.ascontiguousarray(tensor(f"gates{l}_weight_0_to_fp16_quantized").T)
    w[f"b.{l}"] = tensor(f"gates{l}_bias_0_to_fp16")
    w[f"p.{l}"] = np.ascontiguousarray(tensor(f"proj{l}_weight_0_to_fp16_quantized").T)
for k, v in w.items():
    print(k, v.shape, float(np.abs(v).mean()))
np.savez(out_w, **w)

# Vocabulary: specials + the kbdict keys of nextword_vocab.bin's ids, in model-id order.
sys.path.insert(0, os.path.join(repo, "tools/train_nwp"))
from prepare_data import read_kbdict_keys, SPECIALS
keys, _ = read_kbdict_keys(os.path.join(res, "en_US.kbdict"))
vb = open(os.path.join(res, "nextword_vocab.bin"), "rb").read()
assert vb[:4] == b"NWPV"
v, sp = struct.unpack_from("<II", vb, 8)
ids = np.frombuffer(vb, dtype="<u2", count=v - sp, offset=32)
os.makedirs(out_prep, exist_ok=True)
open(os.path.join(out_prep, "vocab.txt"), "w").write("\n".join(SPECIALS + [keys[i] for i in ids]) + "\n")
ids.astype("<u2").tofile(os.path.join(out_prep, "vocab_kbdict_ids.u16"))
print("vocab", v, "first words", [keys[i] for i in ids[:5]])
