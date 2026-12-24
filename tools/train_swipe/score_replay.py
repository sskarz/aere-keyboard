#!/usr/bin/env python3
"""Scores what the keyboards made of the same recorded swipes (AereKeyboardUITests/SwipeComparisonUITests.swift).

  python -I tools/train_swipe/score_replay.py apple.json aere.json

Only sentences every file has are scored. For each keyboard, with 95% intervals:
- top-1: swiped words (not the tapped one-letter ones) that came out right at once; case and apostrophes don't count;
- final word error rate: word edits between the finished text and the sentence, over its words, so a word the keyboard
  mends later counts as mended.

The intervals come from drawing whole sessions again, 10,000 times: a session's sentences are one finger's, so they aren't
independent. The difference between two keyboards is drawn on the same sessions: if its interval leaves out 0, they differ.
"""

import argparse
import json
import re
import sys

import numpy as np


def words(text):
    return [w for w in (re.sub("[^a-z]", "", w) for w in text.replace("\u2019", "'").lower().split()) if w]


def edits(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        previous, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            previous, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, previous + (x != y))
    return row[-1]


def tally(sentence):
    """(swipes, right at once, words, word edits at the end)"""
    swipes = right = 0
    before = []
    for word, swiped, text in zip(sentence["intended"], sentence["swiped"], sentence["after"]):
        now = words(text)
        if swiped:
            swipes += 1
            right += now[len(before):] == words(word)
        before = now
    intended = words(" ".join(sentence["intended"]))
    return swipes, right, len(intended), edits(intended, words(sentence["final"]))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="+")
    ap.add_argument("--draws", type=int, default=10000)
    a = ap.parse_args()
    runs = [json.load(open(name, encoding="utf-8")) for name in a.files]
    tallies = [{s["id"]: tally(s) for s in run["sentences"]} for run in runs]
    shared = sorted(set.intersection(*(set(t) for t in tallies)))
    if not shared:
        sys.exit("the files share no sentence")
    table = np.array([[t[i] for i in shared] for t in tallies], np.float64)  # keyboard, sentence, 4
    session = {s["id"]: s["session"] for s in runs[0]["sentences"]}
    sessions, place = np.unique([session[i] for i in shared], return_inverse=True)
    summed = np.zeros((len(runs), len(sessions), 4))  # keyboard, session, 4
    np.add.at(summed, (slice(None), place), table)
    drawn = np.random.default_rng(1).integers(0, len(sessions), (a.draws, len(sessions)))
    def rates(sums):
        return 100 * sums[..., 1] / sums[..., 0], 100 * sums[..., 3] / sums[..., 2]
    point = [rates(t.sum(0)) for t in table]
    spread = [rates(np.stack([t[d].sum(0) for d in drawn])) for t in summed]
    def interval(values):
        low, high = np.percentile(values, [2.5, 97.5])
        return f"[{low:.1f}, {high:.1f}]"
    print(f"{len(shared)} sentences from {len(sessions)} sessions, {int(table[0, :, 0].sum())} swipes")
    for run, p, s in zip(runs, point, spread):
        print(f"{run['keyboard']:>6} {run['device']:<12} top-1 {p[0]:.1f}% {interval(s[0])}   final word error rate {p[1]:.1f}% {interval(s[1])}")
    for i in range(1, len(runs)):
        print(f"{runs[i]['keyboard']} minus {runs[0]['keyboard']}: top-1 {point[i][0] - point[0][0]:+.1f} {interval(spread[i][0] - spread[0][0])}"
              f"   word error rate {point[i][1] - point[0][1]:+.1f} {interval(spread[i][1] - spread[0][1])}")


if __name__ == "__main__":
    main()
