#!/usr/bin/env python3
"""Writes the held-out evaluation sets for one non-English language: tools/langeval/<lang>.dev.tsv (for tuning
build choices) and tools/langeval/<lang>.test.tsv (reported only, never tuned on), mirroring English's
dev400/locked300.

Selection is deterministic (sha256 of the language and the source's own sentence id), so a rerun on the same
downloads writes the same files. The build (tools/build_language_model_intl.py) drops every training line equal to,
or sharing a 5-gram with, any sentence of both files, and asserts that zero overlap remains.

  dev:  250 Tatoeba sentences + 100 MASSIVE utterances from its "dev" partition
  test: 400 Tatoeba sentences + 150 MASSIVE utterances from its "test" partition
MASSIVE's dev and test partitions are never trained on (only "train" is). Tatoeba sentences are 3 to 20 words, with
none of the stock names that become context breaks in training.

  python3 -I tools/make_language_eval_sets.py --lang es --cache <download dir>
Licences: Tatoeba CC BY 2.0 FR, MASSIVE CC BY 4.0 (attribution in THIRD_PARTY_NOTICES.md).
"""

import argparse
import hashlib
import os
import sys

sys.dont_write_bytecode = True  # importing tools/ modules must not leave __pycache__ in the repo
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import langdata_common as C  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def rank(lang, sid):
    return hashlib.sha256(f"{lang}:{sid}".encode()).hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True, choices=sorted(C.LANGS))
    ap.add_argument("--cache", required=True)
    ap.add_argument("--out-dir", default=os.path.join(ROOT, "tools", "langeval"))
    a = ap.parse_args()
    cfg = C.LANGS[a.lang]
    breaks = C.TATOEBA_BREAK_COMMON | cfg["breaks"]

    tat = []
    seen = set()
    for sid, text in C.read_tatoeba(os.path.join(a.cache, "tatoeba", f"{cfg['tatoeba']}_sentences.tsv.bz2")):
        keys = C.word_keys(a.lang, text)
        if not 3 <= len(keys) <= 20 or any(k in breaks for k in keys) or "\t" in text:
            continue
        sig = " ".join(keys)
        if sig in seen:
            continue
        seen.add(sig)
        tat.append((rank(a.lang, sid), sid, text))
    tat.sort()
    massive = os.path.join(a.cache, "massive", "amazon-massive-dataset-1.1.tar.gz")
    mdev = sorted((rank(a.lang, i), i, t) for i, t in C.read_massive(massive, cfg["massive"], {"dev"}))
    mtest = sorted((rank(a.lang, i), i, t) for i, t in C.read_massive(massive, cfg["massive"], {"test"}))

    def dedupe(rows, n, taken):
        out = []
        for _, sid, text in rows:
            sig = " ".join(C.word_keys(a.lang, text))
            if len(sig.split()) < 2 or sig in taken:
                continue
            taken.add(sig)
            out.append((sid, text))
            if len(out) == n:
                break
        return out

    taken = set()
    dev_t, test_t = dedupe(tat, 250, taken), dedupe(tat[2000:], 400, taken)
    dev_m, test_m = dedupe(mdev, 100, taken), dedupe(mtest, 150, taken)
    os.makedirs(a.out_dir, exist_ok=True)
    for split, rows in (("dev", [("tatoeba", *r) for r in dev_t] + [("massive", *r) for r in dev_m]),
                        ("test", [("tatoeba", *r) for r in test_t] + [("massive", *r) for r in test_m])):
        path = os.path.join(a.out_dir, f"{a.lang}.{split}.tsv")
        with open(path, "w", encoding="utf-8") as fh:
            fh.write(f"# {cfg['locale']} held-out {split} set (tools/make_language_eval_sets.py). Never trained on.\n")
            fh.write("# Tatoeba sentences (https://tatoeba.org, CC BY 2.0 FR, sentence id given) and MASSIVE 1.1 "
                     "utterances (Amazon, CC BY 4.0, utterance id given).\n")
            fh.write("# source\tid\ttext\n")
            for src, sid, text in rows:
                fh.write(f"{src}\t{sid}\t{text}\n")
        print(f"{path}: {len(rows)} sentences", file=sys.stderr)


if __name__ == "__main__":
    main()
