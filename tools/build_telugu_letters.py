#!/usr/bin/env python3
"""Builds AereKeyboard/Resources/te_Latn.letters: how Telugu a word looks, for words te_Latn.kbdict lacks.

Telugu in English letters has no standard spelling, so no word list covers what people type. A letter-trigram model of
romanized Telugu words answers for the rest: a word it finds likely is kept as typed unless a correction is clearly
better (AereKeyboard/TeluguSpelling.swift reads it, memory-mapped; how it was tuned: docs/research/telugu.md).

Layout, little-endian: "TLTR", u32 version, u32 scale, u32 0, then 27*27*27 u8 trigrams: -ln P(c | a b) * scale, index
(a * 27 + b) * 27 + c, 0 the word boundary and 1-26 a-z.

  uv run --no-project --with numpy python -I tools/build_telugu_letters.py --cache <dir>
Inputs: the same sources as the word model (tools/fetch_language_data_intl.sh te), which is built first.
"""

import argparse
import collections
import hashlib
import json
import math
import os
import re
import struct
import sys

import numpy as np

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import langdata_common as C  # noqa: E402
import langdata_te as T  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SCALE = 16
VERSION = 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cache", required=True)
    ap.add_argument("--kbdict", default=os.path.join(ROOT, "AereKeyboard", "Resources", "te_Latn.kbdict"))
    ap.add_argument("--out", default=os.path.join(ROOT, "AereKeyboard", "Resources", "te_Latn.letters"))
    ap.add_argument("--min-count", type=int, default=3, help="occurrences a Telugu-script word needs")
    ap.add_argument("--report")
    a = ap.parse_args()
    en = C.KBDict(os.path.join(ROOT, "AereKeyboard", "Resources", "en_US.kbdict"))
    english = {k for i, k in enumerate(en.keys) if en.lnuni[i] > -14}
    counts = collections.Counter()

    # Telugu-script conversations: every Telugu word they use, through our own spelling rules.
    script = collections.Counter()
    path = os.path.join(a.cache, "indictalk", "telugu.jsonl")
    token = re.compile(r"[\u0c00-\u0c7f]+")
    everyone = {"friends", "family", "colleagues", "experts", "student_teacher"}
    for turn in T.read_indictalk(path, "Native", everyone):
        script.update(token.findall(turn))
    for _, t in C.read_massive(os.path.join(a.cache, "massive", "amazon-massive-dataset-1.1.tar.gz"), "te-IN", {"train"}):
        script.update(token.findall(t))
    for _, t in C.read_tatoeba(os.path.join(a.cache, "tatoeba", "tel_sentences.tsv.bz2")):
        script.update(token.findall(t))
    rend = T.Renderer(71)
    styles = [rend.style() for _ in range(6)]
    n_script = 0
    for w, c in script.items():
        if c < a.min_count:
            continue
        canon = T.from_script(w)
        if not canon:
            continue
        n_script += 1
        for st in styles[:3]:
            counts[rend.word(canon, st)] += c / 3
    # Our own words and forms.
    for f, x, _ in (y for v in T.VERBS for y in T.verb_forms(v)):
        for part in f.split():
            for st in styles:
                counts[rend.word(part, st)] += 3 + x
    nouns, words = T.read_words(os.path.join(ROOT, "tools", "langdata", "te.words.txt"))
    for w in nouns + words + T.NOUNS:
        for st in styles:
            counts[rend.word(w, st)] += 10
    # The word model's own Telugu words (romanized conversations included), in people's own spellings.
    kb = C.KBDict(a.kbdict)
    for i, k in enumerate(kb.keys):
        if k not in english and k.isascii() and k.isalpha():
            counts[k] += max(3.0, math.exp(kb.lnuni[i]) * 2e6)
    telugu = {w: c for w, c in counts.items() if w and w.isascii() and w.isalpha() and w not in english}

    # Trigrams over word types, a word weighted by the log of its count; add-k smoothing down to bigrams and letters.
    tri = np.zeros((27, 27, 27))
    for w, c in telugu.items():
        x = 1 + math.log(max(1.0, c))
        s = [0, 0] + [ord(ch) - 96 for ch in w] + [0]
        for p, q, r in zip(s, s[1:], s[2:]):
            tri[p, q, r] += x
    uni = tri.sum((0, 1)) + 1.0
    uni /= uni.sum()
    bi = tri.sum(0)
    bi = (bi + 20 * uni) / (bi.sum(1, keepdims=True) + 20)
    p3 = (tri + 10 * bi[None]) / (tri.sum(2, keepdims=True) + 10)
    q3 = np.clip(np.round(-np.log(np.maximum(p3, 1e-9)) * SCALE), 0, 255).astype(np.uint8)

    out = b"TLTR" + struct.pack("<III", VERSION, SCALE, 0) + q3.tobytes()
    with open(a.out, "wb") as fh:
        fh.write(out)
    report = {"bytes": len(out), "sha256": hashlib.sha256(out).hexdigest(), "telugu_words": len(telugu),
              "script_words": n_script}
    print(json.dumps(report), file=sys.stderr)
    if a.report:
        with open(a.report, "w") as fh:
            json.dump(report, fh, indent=2, sort_keys=True)


if __name__ == "__main__":
    main()
