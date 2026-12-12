#!/usr/bin/env python3
"""Drops lines of a text corpus that overlap any evaluation sentence (stdlib only).

Language-model training data (n-gram counts, personal-pair seeds, rescorer training text, anything a model learns
from) must not contain the sentences the keyboard is judged on. A line is dropped when, after normalising
(lower case, straight apostrophes, everything but letters, digits, apostrophes and spaces removed):

  - it equals an eval sentence, or
  - it shares any 5-gram of words with an eval sentence (lines shorter than 5 words are only checked for an exact
    match, and an eval sentence shorter than 5 words contributes its whole text as one "gram").

The eval sentences are read from the Swift sources (docs/benchmarks/eval-protocol.md):
  AereKeyboardTests/TypingReplayCorpus.swift   all            (60 dev + 130 held-out)
  AereKeyboardTests/EvalCorpus.swift           dev400, locked300

usage:
  tools/dedupe_against_eval.py INPUT [-o OUTPUT] [--dropped DROPPED] [--n 5]
  tools/dedupe_against_eval.py --check          checks the eval sets against each other (exit 1 on overlap)

INPUT may be "-" for stdin. Output defaults to stdout; a summary goes to stderr.
"""
import argparse
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
SOURCES = [
    ("AereKeyboardTests/TypingReplayCorpus.swift", "all"),
    ("AereKeyboardTests/EvalCorpus.swift", "dev400"),
    ("AereKeyboardTests/EvalCorpus.swift", "locked300"),
]


def normalize(text):
    t = text.lower().replace("’", "'")
    t = re.sub(r"[^a-z0-9' ]+", " ", t)
    return " ".join(w.strip("'") for w in t.split() if w.strip("'"))


def grams(text, n=5):
    w = normalize(text).split()
    if len(w) < n:
        return {" ".join(w)} if w else set()
    return {" ".join(w[i:i + n]) for i in range(len(w) - n + 1)}


def read_swift_list(path, name):
    """The string literals of `static let <name>: [String] = [ ... ]` (one per line, as the corpus files are)."""
    src = open(os.path.join(ROOT, path), encoding="utf-8").read()
    start = src.index(f"static let {name}")
    body = src[start:]
    body = body[:body.index("\n    ]")]
    return re.findall(r'^\s*"((?:[^"\\]|\\.)*)",?\s*$', body, flags=re.M)


def eval_sets():
    return {f"{os.path.basename(p)}:{name}": read_swift_list(p, name) for p, name in SOURCES}


def build_index(sentences, n=5):
    exact = {normalize(s) for s in sentences}
    index = set()
    for s in sentences:
        index |= grams(s, n)
    return exact, index


def overlaps(line, exact, index, n=5):
    norm = normalize(line)
    if not norm:
        return False
    if norm in exact:
        return True
    words = norm.split()
    if len(words) < n:
        return False
    return any(g in index for g in grams(line, n))


def check(n=5):
    """Every pair of eval sets must be disjoint (exact and n-gram), and no set may repeat a sentence."""
    sets = eval_sets()
    bad = 0
    for name, sents in sets.items():
        seen = {}
        for s in sents:
            k = normalize(s)
            if k in seen:
                print(f"{name}: duplicate: {s!r}", file=sys.stderr)
                bad += 1
            seen[k] = s
        print(f"{name}: {len(sents)} sentences", file=sys.stderr)
    names = list(sets)
    for i, a in enumerate(names):
        for b in names[i + 1:]:
            exact, index = build_index(sets[b], n)
            for s in sets[a]:
                if overlaps(s, exact, index, n):
                    shared = sorted(grams(s, n) & index) or [normalize(s)]
                    print(f"{a} vs {b}: {s!r} shares {shared[0]!r}", file=sys.stderr)
                    bad += 1
    print("ok: no overlap" if not bad else f"{bad} overlaps", file=sys.stderr)
    return 1 if bad else 0


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("input", nargs="?")
    ap.add_argument("-o", "--output")
    ap.add_argument("--dropped", help="also write the dropped lines here")
    ap.add_argument("--n", type=int, default=5)
    ap.add_argument("--check", action="store_true", help="check the eval sets against each other")
    a = ap.parse_args()
    if a.check:
        sys.exit(check(a.n))
    if not a.input:
        ap.error("INPUT is required (or --check)")
    sentences = [s for sents in eval_sets().values() for s in sents]
    exact, index = build_index(sentences, a.n)
    src = sys.stdin if a.input == "-" else open(a.input, encoding="utf-8", errors="replace")
    out = open(a.output, "w", encoding="utf-8") if a.output else sys.stdout
    dropped = open(a.dropped, "w", encoding="utf-8") if a.dropped else None
    kept = gone = 0
    for line in src:
        if overlaps(line, exact, index, a.n):
            gone += 1
            if dropped:
                dropped.write(line)
        else:
            kept += 1
            out.write(line)
    print(f"kept {kept} lines, dropped {gone} overlapping the {len(sentences)} eval sentences "
          f"(exact or {a.n}-gram)", file=sys.stderr)


if __name__ == "__main__":
    main()
