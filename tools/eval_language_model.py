#!/usr/bin/env python3
"""Scores a kbdict on a held-out set with the language model alone (no keyboard, no neural model):

- perplexity over in-vocabulary words (an OOV word resets the history, as the English build's dev perplexity);
- OOV rate (share of word tokens with no vocabulary entry);
- next-word top-1 / top-3: at every in-vocabulary word, is it among the 3 most likely non-offensive words given the
  preceding words (up to 3, from the sentence start or the last OOV)? Reported over all positions and over
  positions after the first word of a sentence;
- accent restoration: every word whose ASCII fold ("está" -> "esta") is shared by several vocabulary words, or
  differs from the word, is typed folded; the LM picks among the words with that fold. Unigram (no context) and
  4-gram (context) accuracy.

  python3 -I tools/eval_language_model.py --lang es AereKeyboard/Resources/es_ES.kbdict tools/langeval/es.test.tsv
Needs numpy (uv run --no-project --with numpy python -I ...). Add --json for machine-readable output.
"""

import argparse
import collections
import json
import math
import os
import sys

import numpy as np

sys.dont_write_bytecode = True  # importing tools/ modules must not leave __pycache__ in the repo
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import langdata_common as C  # noqa: E402


def evaluate(lang, kb, sentences):
    groups = collections.defaultdict(list)
    for i, k in enumerate(kb.keys):
        groups[C.fold(k)].append(i)
    allowed = ~kb.offensive
    tot_lp, n_scored, n_tok, n_oov = 0.0, 0, 0, 0
    top1 = top3 = n_pred = 0
    top3_mid = n_mid = 0
    acc_n = acc_uni = acc_ctx = 0
    amb_n = amb_uni = amb_ctx = 0
    for text in sentences:
        for sent in C.sentence_ids(lang, text, kb):
            hist = [kb.S]
            for pos, (key, wid) in enumerate(sent):
                n_tok += 1
                if wid is None:
                    n_oov += 1
                    hist = []
                    continue
                h = hist[-3:]
                dist = kb.distribution(h)
                lp = float(dist[wid])
                tot_lp += lp
                n_scored += 1
                d = np.where(allowed, dist, -np.inf)
                best = np.argpartition(-d, 3)[:3]
                best = best[np.argsort(-d[best])]
                hit3 = wid in best
                top3 += hit3
                top1 += int(best[0]) == wid
                n_pred += 1
                if pos > 0:
                    n_mid += 1
                    top3_mid += hit3
                f = C.fold(key)
                g = groups.get(f, [])
                if len(g) > 1 or f != key:
                    cand = np.array(g)
                    uni_pick = int(cand[np.argmax(kb.lnuni[cand])])
                    ctx_pick = int(cand[np.argmax(dist[cand])])
                    acc_n += 1
                    acc_uni += uni_pick == wid
                    acc_ctx += ctx_pick == wid
                    if len(g) > 1:
                        amb_n += 1
                        amb_uni += uni_pick == wid
                        amb_ctx += ctx_pick == wid
                hist.append(wid)
    pct = lambda a, b: round(100.0 * a / b, 2) if b else None
    return {
        "sentences": len(sentences), "word_tokens": n_tok, "oov_tokens": n_oov, "oov_rate_pct": pct(n_oov, n_tok),
        "perplexity": round(math.exp(-tot_lp / max(1, n_scored)), 1), "scored_words": n_scored,
        "next_word_top1_pct": pct(top1, n_pred), "next_word_top3_pct": pct(top3, n_pred),
        "next_word_top3_after_first_word_pct": pct(top3_mid, n_mid),
        "accent_words": acc_n, "accent_unigram_acc_pct": pct(acc_uni, acc_n), "accent_lm_acc_pct": pct(acc_ctx, acc_n),
        "accent_ambiguous_words": amb_n, "accent_ambiguous_unigram_acc_pct": pct(amb_uni, amb_n),
        "accent_ambiguous_lm_acc_pct": pct(amb_ctx, amb_n),
        "file_bytes": kb.size, "vocabulary": kb.V,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True, choices=sorted(C.LANGS))
    ap.add_argument("kbdict")
    ap.add_argument("eval", nargs="+")
    ap.add_argument("--json", action="store_true")
    a = ap.parse_args()
    kb = C.KBDict(a.kbdict)
    results = {}
    for path in a.eval:
        results[os.path.basename(path)] = evaluate(a.lang, kb, C.read_eval(path))
    if a.json:
        print(json.dumps(results, indent=2, sort_keys=True))
        return
    for name, r in results.items():
        print(f"{os.path.basename(a.kbdict)} on {name}: {r['sentences']} sentences, {r['word_tokens']} words; "
              f"OOV {r['oov_rate_pct']}%; perplexity {r['perplexity']}; next-word top-1 {r['next_word_top1_pct']}%, "
              f"top-3 {r['next_word_top3_pct']}% (after the first word {r['next_word_top3_after_first_word_pct']}%); "
              f"accents: {r['accent_words']} words, LM {r['accent_lm_acc_pct']}% vs unigram "
              f"{r['accent_unigram_acc_pct']}%; ambiguous {r['accent_ambiguous_words']}: LM "
              f"{r['accent_ambiguous_lm_acc_pct']}% vs unigram {r['accent_ambiguous_unigram_acc_pct']}%")


if __name__ == "__main__":
    main()
