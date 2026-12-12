#!/usr/bin/env python3
"""Writes the data files that go with each non-English kbdict, read from the kbdicts themselves:

1. AereKeyboard/Resources/<locale>.accents.tsv: accent folding. One line per ASCII fold that some vocabulary word
   with diacritics folds to ("esta" <- "está", "esta"; "cafe" <- "café"), listing every vocabulary key with that
   fold, most frequent (context-free) first. German also lists the ae/oe/ue transliteration ("fuer" <- "für").
   Format: `#` comment lines, then `fold<TAB>key<TAB>key...` sorted by fold (UTF-8). Keys are the kbdict's lookup
   keys; frequencies and display forms come from the kbdict.
2. AereKeyboard/Resources/en_<lang>.homographs.tsv: words spelled the same in English and the language ("no", "me",
   "a", "son"), for per-word language detection. Format: `key<TAB>lnP_en<TAB>lnP_xx` (context-free ln P from each
   kbdict's unigramQ, 2 decimals), sorted by key; only words among the 20,000 most frequent of either language.
3. tools/langeval/<lang>.accents-test.tsv: the accent restoration test set from the held-out test sentences: every
   word whose fold differs or is ambiguous, typed folded. Format: `sentence#<TAB>word index<TAB>typed<TAB>expected`.
4. A bilingual report (stdout JSON, --report): vocabulary overlap with English.

  uv run --no-project --with numpy python -I tools/build_language_extras.py --lang es [--report out.json]
"""

import argparse
import collections
import json
import os
import sys

import numpy as np

sys.dont_write_bytecode = True  # importing tools/ modules must not leave __pycache__ in the repo
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import langdata_common as C  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RES = os.path.join(ROOT, "AereKeyboard", "Resources")
HOMOGRAPH_TOP = 20000


def rank_ids(kb):
    """Word ids by context-free frequency, best first (non-offensive)."""
    order = np.argsort(kb.s["unigramQ"], kind="stable")
    return [int(i) for i in order if not kb.offensive[i]]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True, choices=sorted(C.LANGS))
    ap.add_argument("--kbdict", help="default AereKeyboard/Resources/<locale>.kbdict")
    ap.add_argument("--english", default=os.path.join(RES, "en_US.kbdict"))
    ap.add_argument("--out-dir", default=RES)
    ap.add_argument("--eval-dir", default=os.path.join(ROOT, "tools", "langeval"))
    ap.add_argument("--report")
    a = ap.parse_args()
    lang, cfg = a.lang, C.LANGS[a.lang]
    kb = C.KBDict(a.kbdict or os.path.join(RES, f"{cfg['locale']}.kbdict"))
    en = C.KBDict(a.english)
    report = {"lang": lang}

    # ---- 1. Accent folding map --------------------------------------------------------------------------------------
    groups = collections.defaultdict(set)
    for i, k in enumerate(kb.keys):
        groups[C.fold(k)].add(i)
        if lang == "de":
            d = C.fold_german_digraph(k)
            if d != C.fold(k):
                groups[d].add(i)
    lines = []
    for f in sorted(groups):
        ids = groups[f]
        if all(kb.keys[i] == f for i in ids):
            continue  # no word with diacritics folds here
        ids = sorted(ids, key=lambda i: (-kb.lnuni[i], kb.keys[i]))
        lines.append(f + "\t" + "\t".join(kb.keys[i] for i in ids))
    path = os.path.join(a.out_dir, f"{cfg['locale']}.accents.tsv")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(f"# {cfg['locale']} accent folding (tools/build_language_extras.py from {cfg['locale']}.kbdict).\n")
        fh.write("# fold<TAB>key<TAB>key...: every vocabulary key whose ASCII fold (diacritics stripped, ß->ss, "
                 "œ->oe, æ->ae" + (", and ä/ö/ü->ae/oe/ue" if lang == "de" else "") +
                 ") is `fold`, most frequent first. Only folds reached by a key with diacritics are listed.\n")
        fh.write("\n".join(lines) + "\n")
    report["accent_map"] = {"file": os.path.basename(path), "lines": len(lines), "bytes": os.path.getsize(path),
                            "ambiguous_folds": sum(1 for ln in lines if ln.count("\t") > 1)}
    print(f"{path}: {len(lines)} folds, {os.path.getsize(path)} bytes", file=sys.stderr)

    # ---- 2. Homographs with English --------------------------------------------------------------------------------
    en_rank, xx_rank = rank_ids(en), rank_ids(kb)
    en_top = {en.keys[i] for i in en_rank[:HOMOGRAPH_TOP]}
    xx_top = {kb.keys[i] for i in xx_rank[:HOMOGRAPH_TOP]}
    shared = sorted(k for k in (en_top | xx_top) if k in en.key_to_id and k in kb.key_to_id)
    path = os.path.join(a.out_dir, f"en_{lang}.homographs.tsv")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(f"# Words spelled the same in English and {cfg['locale']} (tools/build_language_extras.py), among the "
                 f"{HOMOGRAPH_TOP} most frequent of either.\n# key<TAB>lnP_en<TAB>lnP_{lang} (context-free ln P from "
                 f"en_US.kbdict and {cfg['locale']}.kbdict)\n")
        for k in shared:
            fh.write(f"{k}\t{en.lnuni[en.key_to_id[k]]:.2f}\t{kb.lnuni[kb.key_to_id[k]]:.2f}\n")
    print(f"{path}: {len(shared)} homographs, {os.path.getsize(path)} bytes", file=sys.stderr)

    def share(src, dst_ids, n):
        top = [src.keys[i] for i in rank_ids(src)[:n]]
        return round(100.0 * sum(1 for k in top if k in dst_ids) / len(top), 1)

    bil = {"homographs_file": os.path.basename(path), "homographs": len(shared), "bytes": os.path.getsize(path)}
    for n in (100, 1000, 10000):
        bil[f"top{n}_{lang}_in_english_pct"] = share(kb, en.key_to_id, n)
        bil[f"top{n}_english_in_{lang}_pct"] = share(en, kb.key_to_id, n)
    # Token-weighted: share of the held-out test words that are also English words.
    toks = [k for s in C.read_eval(os.path.join(a.eval_dir, f"{lang}.test.tsv")) for k in C.word_keys(lang, s, kb.key_to_id)]
    bil["test_tokens_also_english_pct"] = round(100.0 * sum(1 for k in toks if k in en.key_to_id) / len(toks), 1)
    # Truly ambiguous: in both vocabularies with context-free frequencies within 2 nats of each other.
    close = [k for k in toks if k in en.key_to_id and k in kb.key_to_id
             and abs(en.lnuni[en.key_to_id[k]] - kb.lnuni[kb.key_to_id[k]]) < 2]
    bil["test_tokens_ambiguous_within_2_nats_pct"] = round(100.0 * len(close) / len(toks), 1)
    bil["test_tokens_ambiguous_examples"] = [k for k, _ in collections.Counter(close).most_common(15)]
    fold_en = {C.fold(k) for k in en.keys}
    bil["test_tokens_fold_also_english_pct"] = round(100.0 * sum(1 for k in toks if C.fold(k) in fold_en) / len(toks), 1)
    # The most frequent homographs (by the language's own frequency), for the write-up.
    bil["top_homographs"] = [(k, round(float(en.lnuni[en.key_to_id[k]]), 2), round(float(kb.lnuni[kb.key_to_id[k]]), 2))
                             for k in sorted(shared, key=lambda k: -kb.lnuni[kb.key_to_id[k]])[:25]]
    report["bilingual"] = bil

    # ---- 3. Accent restoration test set ----------------------------------------------------------------------------
    fold_groups = collections.defaultdict(list)
    for i, k in enumerate(kb.keys):
        fold_groups[C.fold(k)].append(i)
    rows = []
    for si, text in enumerate(C.read_eval(os.path.join(a.eval_dir, f"{lang}.test.tsv"))):
        words = C.word_keys(lang, text, kb.key_to_id)
        for wi, k in enumerate(words):
            if k not in kb.key_to_id:
                continue
            f = C.fold(k)
            if f != k or len(fold_groups.get(f, [])) > 1:
                rows.append((si, wi, f, k))
    path = os.path.join(a.eval_dir, f"{lang}.accents-test.tsv")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(f"# {cfg['locale']} accent restoration test (tools/build_language_extras.py): words of {lang}.test.tsv "
                 "typed without accents.\n# sentence#<TAB>word index (keys of the sentence)<TAB>typed<TAB>expected\n")
        for r in rows:
            fh.write("\t".join(map(str, r)) + "\n")
    report["accent_test"] = {"file": os.path.basename(path), "items": len(rows),
                             "items_needing_an_accent": sum(1 for r in rows if r[2] != r[3])}
    print(json.dumps(report, indent=2, ensure_ascii=False))
    if a.report:
        with open(a.report, "w") as fh:
            json.dump(report, fh, indent=2, ensure_ascii=False)


if __name__ == "__main__":
    main()
