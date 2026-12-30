#!/usr/bin/env python3
"""Builds a non-English kbdict (format v2, the same file layout as en_US.kbdict) for es, fr, de or pt:
AereKeyboard/Resources/{es_ES,fr_FR,de_DE,pt_BR}.kbdict.

The model is the English pipeline's (tools/build_language_model.py, which this reuses and does not change):
interpolated modified Kneser-Ney 4-gram, Stolcke entropy pruning to a byte budget, backoff form, quantised to
1/12 nat. What differs, all backward compatible with LanguageModel.swift's reader:
- Keys are UTF-8, NFC, lowercase, with diacritics (header byte 44, `keyFlags`, bit 0 = 1; it is 0 in en_US.kbdict).
  A key may contain internal hyphens ("peut-être", "e-mail") and, in French, end in an apostrophe (the elided
  clitics "l'", "qu'", "j'": French elisions are separate tokens, see langdata_common.split_token).
- The trie is over the keys' UTF-8 bytes (an accented letter is two trie levels, the first with no word).
- Swipe buckets use the folded first and last letters (é -> e, ß -> s), and the length is in letters (characters
  other than ' and -).
- No SCOWL (English only): the vocabulary is the AOSP word list ranked by its frequency blended with the training
  text's own counts, plus words of the training text that AOSP lacks, plus a small hand-written chat supplement.
- The display form (case) of each key is its most frequent form inside sentences in the training text (German nouns
  keep their capital), else AOSP's.
- The byte budget counts the vocabulary sections exactly (the English build estimates them).

Inputs (a download directory, see tools/fetch_language_data_intl.sh; untrusted data, only parsed):
  aosp/<l>_wordlist.combined   AOSP LatinIME word list (Apache-2.0): vocabulary, frequencies, offensive flags
  tatoeba/<l3>_sentences.tsv.bz2  Tatoeba (CC BY 2.0 FR): everyday sentences
  commonvoice/<l>_sentence-collector.txt  Common Voice Sentence Collector text (CC0 1.0)
  massive/amazon-massive-dataset-1.1.tar.gz  MASSIVE 1.1 (CC BY 4.0): assistant utterances, "train" partition only
  oasst2/oasst2_ready.messages.jsonl.gz  OpenAssistant OASST2 (Apache-2.0): chat messages, sentence-split
Eval exclusion: every line equal to, or sharing a 5-gram with, a sentence of tools/langeval/<lang>.{dev,test}.tsv is
dropped from every source, and the build asserts zero overlap.

  uv run --no-project --with numpy python -I tools/build_language_model_intl.py --lang es --cache <dir>
"""

import argparse
import array
import collections
import hashlib
import json
import math
import os
import re
import struct
import sys
import unicodedata

import numpy as np

sys.dont_write_bytecode = True  # importing tools/ modules must not leave __pycache__ in the repo
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import langdata_common as C  # noqa: E402
from build_language_model import (MAGIC, VERSION, SECTION_COUNT, LOG_SCALE, BOW_SCALE, LEGACY_BACKOFF,  # noqa: E402
                                  ORDER, TOP_NEXT, MASK16, AOSP_RE, count_windows, first_token, suffix,
                                  lookup, group, quantise)
from build_language_model import discounts as kn_discounts  # noqa: E402

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KEY_FLAG_UTF8 = 1
DEFAULT_TARGET_BYTES = 6_000_000
DEFAULT_MAX_VOCAB = 50_000
CORPUS_ONLY_MIN = 4       # a word AOSP lacks needs this many training-text occurrences
HYPHEN_MIN = 3            # a hyphenated token is a word when it occurs this often (or is in AOSP and occurs)


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def discounts(a):
    """The English build's Kneser-Ney discounts. Generated text (Telugu's) can have counts of counts no natural text has,
    which makes a discount negative or not rising: the usual values of real text then stand in."""
    D, n = kn_discounts(a)
    for k, usual in ((1, 0.6), (2, 1.1), (3, 1.5)):
        if not max(0.05, D[k - 1]) <= D[k] < k:
            log(f"discount {k} is {D[k]:.2f}: using {usual}")
            D[k] = max(usual, D[k - 1])
    return D, n


def parse_aosp(path):
    out = []
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            m = AOSP_RE.match(line.rstrip("\n"))
            if not m:
                continue
            word, f, rest = m.group(1), int(m.group(2)), m.group(3)
            attrs = dict(kv.split("=", 1) for kv in rest.split(",") if "=" in kv)
            if attrs.get("not_a_word") == "true":
                continue
            offensive = attrs.get("possibly_offensive") == "true" or attrs.get("flags") == "offensive"
            # "hand-added" entries (single letters such as pt "é", "à") carry a placeholder f=30, not a frequency.
            hand = (attrs.get("flags") or "").startswith("hand")
            out.append((unicodedata.normalize("NFC", word), f, offensive, hand))
    return out


def te_sources(cache, cfg, args, ingest):
    """Telugu in English letters: our own sentences and generated verb and noun forms in many spellings, plus
    IndicTalk's romanized conversations, plus MASSIVE and Tatoeba in Telugu script through our own spelling rules."""
    import random
    import langdata_te as T
    mix = dict(TE_MIX)
    for kv in filter(None, args.te_mix.split(",")):
        k, v = kv.split("=")
        mix[k] = float(v)
    args.te_mix = ",".join(f"{k}={v:g}" for k, v in sorted(mix.items()))
    chat = os.path.join(ROOT, "tools", "langdata", "te.chat.txt")
    own, typed = collections.Counter(), collections.Counter()

    def ours(lines):
        for text in lines:
            own.update(text.split())
            yield text

    def theirs(lines):
        for text in lines:
            typed.update(re.findall(r"[a-z]+", text.lower()))
            yield text

    ingest("own sentences", ours(T.chat_lines(chat, 11, mix["chat"])), unique=False)
    ingest("own generated forms", ours(T.generated_lines(21, int(mix["verbs"]), int(mix["nouns"]),
                                                    os.path.join(ROOT, "tools", "langdata", "te.words.txt"))), unique=False)
    talk = os.path.join(cache, "indictalk", "telugu.jsonl")
    for i, (persona, share) in enumerate((("friends", mix["friends"]), ("family", mix["family"]),
                                          ("colleagues", mix["office"]), ("experts", mix["office"]),
                                          ("student_teacher", mix["office"]))):
        if share > 0:
            turns = T.read_indictalk(talk, "Romanized", {persona}, random.Random(31 + i), share)
            ingest(f"indictalk {persona}", theirs(C.clean_text(s) for t in turns for s in T.clean_turn(t)))
    if mix["native"] > 0:
        turns = T.read_indictalk(talk, "Native", {"friends", "family"}, random.Random(41), mix["native"])
        ingest("indictalk script", T.script_lines((C.clean_text(s) for t in turns for s in T.clean_turn(t)), 42, 1))
    massive = os.path.join(cache, "massive", "amazon-massive-dataset-1.1.tar.gz")
    ingest("massive", T.script_lines((t for _, t in C.read_massive(massive, cfg["massive"], {"train"})), 51,
                                     int(mix["massive"])), unique=False)
    ingest("tatoeba", T.script_lines((t for _, t in C.read_tatoeba(os.path.join(cache, "tatoeba", "tel_sentences.tsv.bz2"))),
                                     61, int(mix["tatoeba"])), unique=False)
    return own, typed


# Repeats, sentence counts and shares of each source (tuned on the dev set, see docs/research/telugu.md).
TE_MIX = {"chat": 100, "verbs": 320_000, "nouns": 180_000, "friends": 0.25, "family": 0.25, "office": 0.0, "native": 0.0,
          "massive": 3, "tatoeba": 10}
TE_ENGLISH_WORDS = 5_000
KEY_NEIGHBOURS = {a: "".join(b for r2, row2 in enumerate(("qwertyuiop", "asdfghjkl", "zxcvbnm")) for c2, b in enumerate(row2)
                             if b != a and math.hypot((0, .5, 1.5)[r] + c - (0, .5, 1.5)[r2] - c2, r - r2) <= 1.45)
                  for r, row in enumerate(("qwertyuiop", "asdfghjkl", "zxcvbnm")) for c, a in enumerate(row)}


def te_vocabulary(by_key, key_count, own, typed):
    """Adds the commonest English words, which Telugu chats are full of ("phone", "late"), and marks vulgar words (English
    ones as in en_US.kbdict, Telugu ones from our list): known, never suggested."""
    import langdata_te as T
    en = C.KBDict(os.path.join(ROOT, "AereKeyboard", "Resources", "en_US.kbdict"))
    # The conversations contain misspelled English and stray letters, and English words in Telugu script come out as they
    # sound ("tiket", "chiken"), as no one types them. Listed, those would shield English typos from correction. So a word
    # we never wrote ourselves is left out when it is rare and very short, or one slip away from a common English word and
    # rare in what people typed in English letters. (A Telugu-looking word is kept as typed without being listed.)
    slips = set()
    for i in np.argsort(-en.lnuni)[:4000]:
        w = en.keys[i]
        if len(w) >= 3 and w.isalpha():
            slips.update(w[:j] + w[j + 1:] for j in range(len(w)))
            slips.update(w[:j] + w[j + 1] + w[j] + w[j + 2:] for j in range(len(w) - 1))
            slips.update(w[:j] + c + w[j + 1:] for j in range(len(w)) for c in KEY_NEIGHBOURS.get(w[j], ""))
            slips.update(w[:j] + w[j] + w[j:] for j in range(len(w)))
            slips.update(w[:j + s] + c + w[j + s:] for j in range(len(w)) for c in KEY_NEIGHBOURS.get(w[j], "") for s in (0, 1))
    dropped = [k for k in by_key if k not in en.key_to_id and own[k] < 3
               and ((len(k) <= 3 and key_count[k] < 400) or (k in slips and typed[k] < 60))]
    for k in dropped:
        del by_key[k]
    log(f"left out {len(dropped)} words that look like English slips")
    for i in np.argsort(-en.lnuni)[:TE_ENGLISH_WORDS]:
        k = en.keys[i]
        v = by_key.setdefault(k, {"f": None, "aosp": False, "display": en.display[i], "displayF": 0, "offensive": False, "supp": False})
        v["floor"] = float(en.lnuni[i]) - 3.0
        key_count[k] = max(key_count.get(k, 0), 12)
    bad = {k for i, k in enumerate(en.keys) if en.offensive[i]} | set(T.OFFENSIVE)
    for k in T.OFFENSIVE:
        by_key.setdefault(k, {"f": None, "aosp": False, "display": k, "displayF": 0, "offensive": True, "supp": False})
        key_count[k] = max(key_count.get(k, 0), 20)
    for k in bad & by_key.keys():
        by_key[k]["offensive"] = True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", required=True, choices=sorted(C.LANGS))
    ap.add_argument("--cache", required=True, help="download directory (tools/fetch_language_data_intl.sh)")
    ap.add_argument("--out", help="default AereKeyboard/Resources/<locale>.kbdict")
    ap.add_argument("--target-bytes", type=int, help="default: the language's target_bytes in langdata_common.LANGS")
    ap.add_argument("--max-vocab", type=int, help="default: the language's max_vocab, else 50,000")
    ap.add_argument("--sources", default="tatoeba,cv,massive,oasst")
    ap.add_argument("--oasst-roles", default="prompter")
    ap.add_argument("--oasst-max-words", type=int, default=40)
    ap.add_argument("--te-mix", default="", help="te only: overrides of TE_MIX, as key=value,...")
    ap.add_argument("--te-backoff-mix", type=float, default=0.6, help="te only: share of word frequency in the backoff")
    ap.add_argument("--report", help="write build statistics as JSON here")
    args = ap.parse_args()
    lang, cfg = args.lang, C.LANGS[args.lang]
    out_path = args.out or os.path.join(ROOT, "AereKeyboard", "Resources", f"{cfg['locale']}.kbdict")
    cache = args.cache
    sources = set(args.sources.split(","))
    args.target_bytes = args.target_bytes or cfg.get("target_bytes", DEFAULT_TARGET_BYTES)
    args.max_vocab = args.max_vocab or cfg.get("max_vocab", DEFAULT_MAX_VOCAB)
    report = {"lang": lang, "locale": cfg["locale"], "sources": {}, "args": {k: v for k, v in vars(args).items()
                                                                          if k not in ("cache", "out", "report")}}
    breaks = C.TATOEBA_BREAK_COMMON | cfg["breaks"]

    # ---- Eval exclusion ---------------------------------------------------------------------------------------------
    excl_exact, excl_five = set(), set()
    for rel in cfg.get("eval") or [f"tools/langeval/{lang}.{split}.tsv" for split in ("dev", "test")]:
        for s in C.read_eval(os.path.join(ROOT, rel)):
            for part in [s] + [p for p in re.split(r"[.!?…\n]+", s)]:
                words = tuple(C.word_keys(lang, part))
                if len(words) >= 2:
                    excl_exact.add(words)
                for i in range(len(words) - 4):
                    excl_five.add(words[i:i + 5])
    log(f"eval sentences to exclude: {len(excl_exact)} ({len(excl_five)} 5-grams)")

    def overlaps(text):
        words = tuple(C.word_keys(lang, text))
        if words in excl_exact:
            return True
        for part in re.split(r"[.!?…]+", text):
            if tuple(C.word_keys(lang, part)) in excl_exact:
                return True
        return any(words[i:i + 5] in excl_five for i in range(len(words) - 4))

    # ---- Training lines -----------------------------------------------------------------------------------------
    lines = []  # (source, text)
    corpus_hash = hashlib.sha256()

    def ingest(name, it, brk=None, unique=True):
        seen = set()
        n_in = n_kept = n_excl = 0
        for text in it:
            n_in += 1
            if not text:
                continue
            h = hash(text)
            if unique and h in seen:
                continue
            seen.add(h)
            if overlaps(text):
                n_excl += 1
                continue
            n_kept += 1
            corpus_hash.update(name.encode() + b"\t" + text.encode("utf-8") + b"\n")
            lines.append((name, text, brk))
        report["sources"][name] = {"lines_read": n_in, "lines_kept": n_kept, "lines_excluded_eval_overlap": n_excl}
        log(f"{name}: read {n_in}, kept {n_kept}, dropped for eval overlap {n_excl}")

    if lang == "te":
        te_own, te_typed = te_sources(cache, cfg, args, ingest)
        sources = set()
    if "tatoeba" in sources:
        ingest("tatoeba", (t for _, t in C.read_tatoeba(os.path.join(cache, "tatoeba", f"{cfg['tatoeba']}_sentences.tsv.bz2"))),
               breaks)
    if "cv" in sources:
        ingest("commonvoice", C.read_cv(os.path.join(cache, "commonvoice", f"{cfg['cv']}_sentence-collector.txt")))
    if "massive" in sources:
        ingest("massive", (t for _, t in C.read_massive(os.path.join(cache, "massive", "amazon-massive-dataset-1.1.tar.gz"),
                                                       cfg["massive"], {"train"})))
    if "oasst" in sources:
        ingest("oasst2", C.read_oasst(os.path.join(cache, "oasst2", "oasst2_ready.messages.jsonl.gz"), cfg["oasst"],
                                         tuple(args.oasst_roles.split(",")), args.oasst_max_words))
    # Zero-overlap assertion over everything kept.
    for _, text, _ in lines:
        words = tuple(C.word_keys(lang, text))
        assert words not in excl_exact, f"eval sentence leaked: {text}"
        for i in range(len(words) - 4):
            assert words[i:i + 5] not in excl_five, f"eval 5-gram leaked: {words[i:i + 5]}"
    report["eval_overlap"] = {"exact": 0, "shared_5grams": 0, "eval_sentences": len(excl_exact)}
    report["corpus_sha256"] = corpus_hash.hexdigest()
    log(f"overlap check passed; filtered corpus sha256 {corpus_hash.hexdigest()}")

    # ---- Pass 1: surface counts (keys, mid-sentence forms, hyphenated tokens) -------------------------------------
    key_count = collections.Counter()
    form_count = collections.Counter()   # (key, surface form) inside sentences
    hyphen_count = collections.Counter()
    for src, text, brk in lines:
        first = src != "massive"  # MASSIVE is lower-cased: it never votes on case
        for kind, t in C.tokens(text):
            if kind != "w":
                first = kind == "." or first
                continue
            forms = C.split_surface(lang, t)  # elision split only
            parts = [f.lower() for f in forms]
            for k, form in zip(parts, forms):
                if "-" in k:
                    hyphen_count[k] += 1
                    for sub in [p for p in k.split("-") if p]:
                        key_count[sub] += 1
                    if not first:
                        form_count[(k, form)] += 1
                else:
                    key_count[k] += 1
                    if not first:
                        form_count[(k, form)] += 1
                first = src == "massive"
    for k, c in hyphen_count.items():
        key_count[k] += c
    total_count = sum(c for k, c in key_count.items() if "-" not in k)
    log(f"pass 1: {len(key_count)} distinct keys, {total_count} word tokens")

    # ---- Vocabulary -------------------------------------------------------------------------------------------------
    aosp = parse_aosp(os.path.join(cache, "aosp", f"{cfg['aosp']}_wordlist.combined")) if cfg["aosp"] else []
    by_key = {}
    for word, f, offensive, hand in aosp:
        if lang == "fr" and word.lower() not in C.FR_LEXICAL and C.FR_ELISION_RE.match(word.lower()):
            continue  # elided forms are split into clitic + word
        key = C.norm_key(word)
        if key is None:
            continue
        if "-" in key and key_count.get(key, 0) < 1:
            continue
        cur = by_key.get(key)
        if hand:
            if key_count.get(key, 0) < CORPUS_ONLY_MIN:
                continue
            f = None  # frequency from the training text
        if cur is None:
            by_key[key] = {"f": f, "aosp": True, "display": word, "displayF": f or 0, "offensive": offensive, "supp": False}
        else:
            cur["offensive"] = cur["offensive"] or offensive
            if f is None:
                continue
            cur["f"] = max(cur["f"] or 0, f)
            if f > cur["displayF"] or (f == cur["displayF"] and word == key):
                cur["display"], cur["displayF"] = word, f
    # Calibrate AOSP f against corpus counts: lnP = a + b f (words seen >= 30 times).
    cal = [(v["f"], math.log(key_count[k] / total_count)) for k, v in by_key.items()
           if v["f"] is not None and key_count.get(k, 0) >= 30]
    xs, ys = np.array([x for x, _ in cal], float), np.array([y for _, y in cal], float)
    if aosp:
        b = ((xs - xs.mean()) * (ys - ys.mean())).sum() / ((xs - xs.mean()) ** 2).sum()
        a = ys.mean() - b * xs.mean()
    else:
        a = b = 0.0  # no word list: every frequency is the training text's own
    log(f"AOSP calibration: lnP = {a:.3f} + {b:.4f} * f (n={len(xs)})")
    report["aosp_calibration"] = {"intercept": a, "slope": b, "n": len(xs)}

    # Words of the training text that AOSP lacks (chat words, newer words, clitics, frequent hyphenated forms).
    n_corpus_only = 0
    for k, c in key_count.items():
        if k in by_key or C.norm_key(k) != k:
            continue
        need = HYPHEN_MIN if "-" in k else cfg.get("min_count", CORPUS_ONLY_MIN)
        if c < need:
            continue
        by_key[k] = {"f": None, "aosp": False, "display": k, "displayF": 0, "offensive": False, "supp": False}
        n_corpus_only += 1
    for k, f in cfg["chat"].items():
        cur = by_key.get(k)
        if cur is None:
            by_key[k] = {"f": f, "aosp": False, "display": k, "displayF": f, "offensive": False, "supp": True}
        else:
            cur["supp"] = cur["supp"] or not cur["aosp"]
            cur["f"] = max(cur["f"] or 0, f)
    if lang == "te":
        te_vocabulary(by_key, key_count, te_own, te_typed)
    log(f"candidates: {len(by_key)} ({n_corpus_only} from the training text only)")

    def score(k, v):
        c = key_count.get(k, 0)
        lc = math.log((c + 0.5) / total_count)
        if v["f"] is None:
            return lc - 0.5
        la = a + b * v["f"]
        if v["supp"]:
            return max(la, lc)
        return 0.5 * la + 0.5 * lc if c > 0 else la - 1.5

    ranked = sorted(by_key.items(), key=lambda kv: (-score(*kv), kv[0]))[:args.max_vocab]
    keys = sorted((k for k, _ in ranked), key=lambda k: k.encode("utf-8"))
    info = dict(ranked)
    V = len(keys)
    assert V < 0xFFFF - 2
    S, U = V, V + 1
    key_to_id = {k: i for i, k in enumerate(keys)}
    vocab = set(keys)
    log(f"vocabulary: {V}")
    report["vocabulary"] = V

    # Display forms: the most frequent mid-sentence form in the training text; else AOSP's.
    best_form = {}
    for (k, form), c in form_count.items():
        if k in vocab and (k not in best_form or c > best_form[k][1] or (c == best_form[k][1] and form == k)):
            best_form[k] = (form, c)
    for k in keys:
        v = info[k]
        if k in C.DISPLAY_OVERRIDES:
            v["display"] = C.DISPLAY_OVERRIDES[k]
        elif k in cfg["chat"]:
            v["display"] = k  # chat words are typed lower case ("mdr", "vc")
        elif k in best_form and best_form[k][1] >= 3 and best_form[k][0].lower() == k:
            v["display"] = best_form[k][0]
        elif v["display"].lower() != k:
            v["display"] = k
    offensive = np.array([info[k]["offensive"] for k in keys], dtype=bool)

    # ---- Token stream -----------------------------------------------------------------------------------------------
    stream = array.array("i")
    oov = 0
    for _, text, brk in lines:
        stream.append(S)
        last = S
        for kind, t in C.tokens(text):
            if kind == "w":
                for k in C.split_token(lang, t, vocab):
                    wid = key_to_id.get(k)
                    if wid is None or (brk is not None and k in brk):
                        wid = U
                        oov += 1
                    stream.append(wid)
                    last = wid
            elif kind == ".":
                if last != S:
                    stream.append(S)
                    last = S
            elif last != U and last != S:
                stream.append(U)
                last = U
        stream.append(-1)
    tok = np.frombuffer(stream, dtype=np.int32).astype(np.int64)
    del stream
    n_words_tokens = int(np.count_nonzero((tok >= 0) & (tok < V)))
    n_sent = int(np.count_nonzero(tok == S))
    report["tokens"] = n_words_tokens
    report["oov_or_break_tokens"] = oov
    log(f"tokens: {n_words_tokens} words ({oov} OOV/breaks), {n_sent} sentence starts")

    # ---- Context-free word frequency (unigramQ), calibrated as the English model's -------------------------------
    uni = np.bincount(tok[(tok >= 0) & (tok < V)], minlength=V)
    total = uni.sum()
    lnp_uni = []
    for i, k in enumerate(keys):
        v = info[k]
        lc = math.log((uni[i] + 0.5) / total)
        if v["f"] is None:
            # No AOSP frequency: the corpus estimate, put on the calibrated scale (capped at f = 255).
            x = min(lc, a + b * 255) if aosp else lc
            if uni[i] >= 30:
                x = 0.75 * x + 0.25 * math.log(uni[i] / total)
        else:
            x = a + b * v["f"]
            if uni[i] >= 30 and not v["supp"]:
                x = 0.75 * x + 0.25 * math.log(uni[i] / total)
            elif v["supp"]:
                x = max(x, lc)
        if "floor" in v:
            x = max(x, v["floor"])
        lnp_uni.append(x)
    z = math.log(sum(math.exp(v) for v in lnp_uni))
    unigram_q = bytes(quantise(v - z) for v in lnp_uni)

    # ---- Vocabulary sections (exact sizes for the budget) -----------------------------------------------------------
    key_offsets = array.array("I", [0])
    key_blob = bytearray()
    for k in keys:
        key_blob += k.encode("utf-8")
        key_offsets.append(len(key_blob))
    disp_ids, disp_offsets, disp_blob = array.array("H"), array.array("I", [0]), bytearray()
    for i, k in enumerate(keys):
        d = info[k]["display"]
        if d != k:
            disp_ids.append(i)
            disp_blob += d.encode("utf-8")
            disp_offsets.append(len(disp_blob))
    flags = bytearray(V)
    for i, k in enumerate(keys):
        fl = (1 if offensive[i] else 0) | (2 if info[k]["display"] != k else 0) | (4 if info[k]["supp"] else 0) \
            | (8 if "'" in k else 0)
        flags[i] = fl

    trie = {"children": {}, "word": None}
    for i, k in enumerate(keys):
        node = trie
        for ch in k.encode("utf-8"):
            node = node["children"].setdefault(ch, {"children": {}, "word": None})
        node["word"] = i

    def best_q(node):
        best = 255
        if node["word"] is not None and not offensive[node["word"]]:
            best = unigram_q[node["word"]]
        for child in node["children"].values():
            best = min(best, best_q(child))
        node["best"] = best
        return best

    sys.setrecursionlimit(10000)
    best_q(trie)
    nodes = [(0, trie)]
    queue = collections.deque([trie])
    first_child = {}
    while queue:
        node = queue.popleft()
        kids = sorted(node["children"].items())
        first_child[id(node)] = len(nodes) if kids else 0
        for ch, kid in kids:
            nodes.append((ch, kid))
            queue.append(kid)
    trie_blob = bytearray()
    for ch, node in nodes:
        kids = len(node["children"])
        fc = first_child[id(node)]
        assert fc < (1 << 24) and kids < 256
        wid = node["word"] if node["word"] is not None else 0xFFFF
        trie_blob += struct.pack("<II", fc | (kids << 24), ch | (node["best"] << 8) | (wid << 16))

    buckets = [[] for _ in range(26 * 26)]
    for i, k in enumerate(keys):
        if offensive[i]:
            continue
        letters = [c for c in k if c not in "'-"]
        f0, f1 = C.swipe_letter(letters[0]), C.swipe_letter(letters[-1])
        if f0 is None or f1 is None:
            continue
        buckets[(ord(f0) - 97) * 26 + (ord(f1) - 97)].append((len(letters), unigram_q[i], i))
    swipe_offsets, swipe_ids, swipe_lens = array.array("I", [0]), array.array("H"), bytearray()
    for bk in buckets:
        bk.sort()
        for ln_, _, i in bk:
            swipe_ids.append(i)
            swipe_lens.append(min(ln_, 255))
        swipe_offsets.append(len(swipe_ids))

    vocab_bytes = sum(len(x) + 8 for x in (key_offsets.tobytes(), key_blob, unigram_q, flags, disp_ids.tobytes(),
                                           disp_offsets.tobytes(), disp_blob, trie_blob, swipe_offsets.tobytes(),
                                           swipe_ids.tobytes(), swipe_lens))
    fixed_bytes = 48 + 8 * SECTION_COUNT + vocab_bytes + 2 * (4 * (V + 2) + 8) + TOP_NEXT * 2 * (V + 1) + V + (V + 1) \
        + 8 * 10
    log(f"fixed (vocabulary) bytes: {fixed_bytes}; trie nodes {len(nodes)}")

    # ---- N-gram counts and interpolated modified KN (as tools/build_language_model.py) ----------------------------
    raw = {}
    for n in range(2, ORDER + 1):
        raw[n] = count_windows(tok, n, V)
        log(f"order {n}: {len(raw[n][0])} distinct (incl. break-initial)")
    del tok
    grams = {}
    for n in range(2, ORDER + 1):
        k, c = raw[n]
        keep = first_token(k, n) != U
        grams[n] = {"keys": k[keep], "raw": c[keep]}
    for n in range(2, ORDER + 1):
        g = grams[n]
        if n == ORDER:
            g["a"] = g["raw"].copy()
        else:
            hk = raw[n + 1][0]
            sk, sc = np.unique(suffix(hk, n + 1), return_counts=True)
            pos, found = lookup(sk, g["keys"])
            cont = np.where(found, sc[pos], g["raw"])
            g["a"] = np.where(first_token(g["keys"], n) == S, g["raw"], cont).astype(np.int64)
    a1 = np.bincount((raw[2][0] & MASK16).astype(np.int64), minlength=V)[:V].astype(np.int64)
    del raw

    def disc_of(x, D):
        return np.where(x >= 3, D[3], np.where(x == 2, D[2], np.where(x == 1, D[1], 0.0)))

    D1, nn = discounts(a1[a1 > 0])
    denom = a1.sum()
    gamma0 = (D1[1] * nn[0] + D1[2] * nn[1] + D1[3] * np.count_nonzero(a1 >= 3)) / denom
    p1 = np.maximum(a1 - disc_of(a1, D1), 0) / denom + gamma0 / V
    if lang == "te":
        # Our generated text repeats itself, which flattens the continuation counts: plain word frequency joins them.
        m = args.te_backoff_mix
        p1 = (1 - m) * p1 + m * (uni + 0.5) / (total + 0.5 * V)
    probs = {1: p1}
    for n in range(2, ORDER + 1):
        g = grams[n]
        D, _ = discounts(g["a"])
        ctx, uctx, inv = group(g["keys"])
        av = g["a"].astype(float)
        den = np.bincount(inv, weights=av)
        N1 = np.bincount(inv, weights=(g["a"] == 1))
        N2 = np.bincount(inv, weights=(g["a"] == 2))
        N3 = np.bincount(inv, weights=(g["a"] >= 3))
        gam = (D[1] * N1 + D[2] * N2 + D[3] * N3) / den
        sfx = suffix(g["keys"], n)
        if n == 2:
            plow = p1[sfx.astype(np.int64)]
        else:
            pos, found = lookup(grams[n - 1]["keys"], sfx)
            assert found.all()
            plow = probs[n - 1][pos]
        probs[n] = (av - disc_of(g["a"], D)) / den[inv] + gam[inv] * plow
        g["ctx_keys"], g["inv"], g["plow"] = uctx, inv, plow
        log(f"order {n}: {len(probs[n])} n-grams, {len(uctx)} contexts")

    p_start = n_sent / max(1, n_words_tokens + n_sent)
    m1 = np.append(p1, p_start)
    marg = {1: m1}
    for n in range(2, ORDER):
        pref = grams[n]["keys"] >> np.uint64(16)
        if n == 2:
            pm = m1[pref.astype(np.int64)]
        else:
            pos, _ = lookup(grams[n - 1]["keys"], pref)
            pm = marg[n - 1][pos]
        marg[n] = pm * probs[n]
    cost = {}
    for n in range(2, ORDER + 1):
        g = grams[n]
        p, plow, inv = probs[n], g["plow"], g["inv"]
        if n == 2:
            ph = m1[g["ctx_keys"].astype(np.int64)]
        else:
            pos, _ = lookup(grams[n - 1]["keys"], g["ctx_keys"])
            ph = marg[n - 1][pos]
        num = np.maximum(1 - np.bincount(inv, weights=p), 1e-12)
        den = np.maximum(1 - np.bincount(inv, weights=plow), 1e-12)
        bow = num / den
        bowr = (num[inv] + p) / (den[inv] + plow)
        cost[n] = -ph[inv] * (p * (np.log(plow) + np.log(bowr) - np.log(p)) + num[inv] * (np.log(bowr) - np.log(bow[inv])))

    def select(theta):
        keep = {n: cost[n] >= theta for n in range(2, ORDER + 1)}
        for n in range(ORDER, 2, -1):
            kept_ctx = grams[n]["ctx_keys"][np.unique(grams[n]["inv"][keep[n]])]
            pos, found = lookup(grams[n - 1]["keys"], kept_ctx)
            keep[n - 1][pos[found]] = True
        size = fixed_bytes
        for n in range(2, ORDER + 1):
            size += 3 * int(keep[n].sum())
            if n >= 3:
                size += 9 * len(np.unique(grams[n]["inv"][keep[n]]))
        return keep, size

    lo, hi = -30.0, 0.0
    for _ in range(28):
        mid = (lo + hi) / 2
        _, size = select(10 ** mid)
        if size > args.target_bytes:
            lo = mid
        else:
            hi = mid
    theta = 10 ** hi
    keep, est = select(theta)
    report["prune_threshold"] = theta
    report["ngrams_before_pruning"] = {str(n): int(len(grams[n]["keys"])) for n in range(2, ORDER + 1)}
    log(f"pruning threshold {theta:.3e}: kept " + ", ".join(f"{n}-grams {int(keep[n].sum())}" for n in range(2, ORDER + 1))
        + f"; estimated {est} bytes")

    q1 = np.clip(np.round(-np.log(p1) * LOG_SCALE), 0, 255).astype(np.uint8)
    pq1 = np.exp(-q1.astype(float) / LOG_SCALE)
    model = {}
    for n in range(2, ORDER + 1):
        k = grams[n]["keys"][keep[n]]
        q = np.clip(np.round(-np.log(probs[n][keep[n]]) * LOG_SCALE), 0, 255).astype(np.uint8)
        model[n] = {"keys": k, "q": q, "pq": np.exp(-q.astype(float) / LOG_SCALE)}
    del grams, probs, cost

    def bow_lookup(n, ctx_keys):
        m = model[n]
        if n == 2:
            return m["lnbow"][ctx_keys.astype(np.int64)]
        pos, found = lookup(m["ctx"], ctx_keys) if len(m["ctx"]) else (np.zeros(len(ctx_keys), int), np.zeros(len(ctx_keys), bool))
        return np.where(found, m["lnbow"][np.minimum(pos, max(0, len(m["lnbow"]) - 1))], 0.0)

    def ln_prob(n, keys_n):
        w = (keys_n & MASK16).astype(np.int64)
        if n == 1:
            return np.log(pq1[w])
        m = model[n]
        pos, found = lookup(m["keys"], keys_n)
        out = np.empty(len(keys_n))
        out[found] = np.log(m["pq"][pos[found]])
        miss = ~found
        if miss.any():
            km = keys_n[miss]
            out[miss] = bow_lookup(n, km >> np.uint64(16)) + ln_prob(n - 1, suffix(km, n))
        return out

    for n in range(2, ORDER + 1):
        m = model[n]
        ctx = m["keys"] >> np.uint64(16)
        uctx, inv = np.unique(ctx, return_inverse=True)
        lower = np.exp(ln_prob(n - 1, suffix(m["keys"], n)))
        num = np.maximum(1 - np.bincount(inv, weights=m["pq"]), 1e-6)
        den = np.maximum(1 - np.bincount(inv, weights=lower), 1e-6)
        lnbow = np.log(num / den)
        bq = np.clip(np.round(lnbow * BOW_SCALE), -127, 127).astype(np.int8)
        if n == 2:
            dense_b = np.zeros(V + 1, np.int8)
            dense_b[uctx.astype(np.int64)] = bq
            m["b"], m["lnbow"] = dense_b, dense_b.astype(float) / BOW_SCALE
        else:
            m["ctx"], m["b"], m["lnbow"] = uctx, bq, bq.astype(float) / BOW_SCALE

    allw = np.arange(V, dtype=np.uint64)

    def ln_prob_hist(hist, words=allw):
        n = len(hist) + 1
        base = np.uint64(0)
        for h in hist:
            base = (base << np.uint64(16)) | np.uint64(h)
        return ln_prob(n, (base << np.uint64(16)) | words) if n > 1 else np.log(pq1[words.astype(np.int64)])

    rng = np.random.default_rng(7)
    sums = []
    for n in range(2, ORDER + 1):
        for k in model[n]["keys"][rng.integers(0, len(model[n]["keys"]), 6)]:
            hist = [int((k >> np.uint64(16 * j)) & MASK16) for j in range(n - 1, 0, -1)]
            sums.append(float(np.exp(ln_prob_hist(hist)).sum()))
    log(f"normalisation check over {len(sums)} random contexts: min {min(sums):.3f} max {max(sums):.3f}")
    report["normalisation_sum_range"] = [min(sums), max(sums)]

    # Top next words per one-word context (full backoff distribution), as the English build.
    m2 = model[2]
    rows2 = (m2["keys"] >> np.uint64(16)).astype(np.int64)
    ids2 = (m2["keys"] & MASK16).astype(np.int64)
    lnp2 = np.log(m2["pq"])
    order_uni = [w for w in np.argsort(-pq1) if not offensive[w]][:64]
    row_start = np.searchsorted(rows2, np.arange(V + 2))
    top_offsets, top_ids = array.array("I", [0]), array.array("H")
    for r in range(V + 1):
        s0, s1 = row_start[r], row_start[r + 1]
        cand = {}
        if s1 > s0:
            for j in np.argsort(-lnp2[s0:s1], kind="stable")[: TOP_NEXT * 3]:
                w = int(ids2[s0 + j])
                if not offensive[w]:
                    cand[w] = float(lnp2[s0 + j])
        stored = set(ids2[s0:s1].tolist()) if s1 > s0 else set()
        lb = float(m2["lnbow"][r])
        for w in order_uni[: TOP_NEXT * 2]:
            if w not in stored:
                cand.setdefault(int(w), lb + math.log(pq1[w]))
        best = sorted(cand.items(), key=lambda kv: (-kv[1], kv[0]))[:TOP_NEXT]
        top_ids.extend(w for w, _ in best)
        top_offsets.append(len(top_ids))

    bigram_offsets = array.array("I", row_start[: V + 2].astype(np.uint32).tolist())

    def context_tables(n):
        m = model[n]
        pos, found = lookup(model[n - 1]["keys"], m["ctx"])
        assert found.all()
        ctx_ids = pos.astype(np.uint32)
        ctx_of_entry = np.searchsorted(m["ctx"], m["keys"] >> np.uint64(16))
        offs = np.searchsorted(ctx_of_entry, np.arange(len(m["ctx"]) + 1)).astype(np.uint32)
        return ctx_ids, offs, (m["keys"] & MASK16).astype(np.uint16), m["q"], m["b"]

    c3, o3, i3, q3, b3 = context_tables(3)
    c4, o4, i4, q4, b4 = context_tables(4)
    log(f"stored: bigrams {len(ids2)}, trigrams {len(i3)} in {len(c3)} contexts, 4-grams {len(i4)} in {len(c4)} contexts")

    sections = [
        key_offsets.tobytes(), bytes(key_blob), unigram_q, bytes(flags),
        disp_ids.tobytes(), disp_offsets.tobytes(), bytes(disp_blob), bytes(trie_blob),
        bigram_offsets.tobytes(), ids2.astype(np.uint16).tobytes(), m2["q"].tobytes(),
        top_offsets.tobytes(), top_ids.tobytes(),
        c3.tobytes(), o3.tobytes(), i3.tobytes(), q3.tobytes(),
        swipe_offsets.tobytes(), swipe_ids.tobytes(), bytes(swipe_lens),
        q1.tobytes(), m2["b"].tobytes(), b3.tobytes(),
        c4.tobytes(), o4.tobytes(), i4.tobytes(), q4.tobytes(), b4.tobytes(),
    ]
    assert len(sections) == SECTION_COUNT and sys.byteorder == "little"
    header_size = 48
    offset = (header_size + 8 * SECTION_COUNT + 7) & ~7
    table, body = [], bytearray()
    for s in sections:
        pad = ((offset + 7) & ~7) - offset
        body += b"\0" * pad
        offset += pad
        table.append((offset, len(s)))
        body += s
        offset += len(s)
    header = MAGIC + struct.pack("<IIIffIIIIfI", VERSION, V, SECTION_COUNT, LOG_SCALE, LEGACY_BACKOFF, S, len(nodes),
                                 len(c3), len(c4), BOW_SCALE, KEY_FLAG_UTF8)
    out = bytearray(header)
    for off, ln_ in table:
        out += struct.pack("<II", off, ln_)
    out += b"\0" * (((header_size + 8 * SECTION_COUNT + 7) & ~7) - len(out))
    out += body
    with open(out_path, "wb") as fh:
        fh.write(out)
    log(f"wrote {out_path}: {len(out)} bytes, sha256 {hashlib.sha256(out).hexdigest()}")
    report["bytes"] = len(out)
    report["sha256"] = hashlib.sha256(out).hexdigest()
    report["ngrams"] = {"bigrams": int(len(ids2)), "trigrams": int(len(i3)), "trigram_contexts": int(len(c3)),
                        "fourgrams": int(len(i4)), "fourgram_contexts": int(len(c4))}
    report["trie_nodes"] = len(nodes)
    report["fixed_bytes"] = fixed_bytes
    if args.report:
        with open(args.report, "w") as fh:
            json.dump(report, fh, indent=2, sort_keys=True)


if __name__ == "__main__":
    main()
