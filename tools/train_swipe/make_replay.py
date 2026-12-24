#!/usr/bin/env python3
"""Writes recorded swipes as the JSON the replay tests and the bench read. The output holds dataset rows: keep it outside the
repository.

  M="python -I tools/train_swipe/make_replay.py --data ~/aere-swipe-data/swipe-1"
  $M words     --split dev  --out ~/aere-swipe-data/replay/dev-words.json      [--limit N]
  $M slice     --split test --out ~/aere-swipe-data/replay/test-slice.json   [--count 5000]
  $M sentences --split test --out ~/aere-swipe-data/replay/test-sentences.json --count 300

- `words`: every usable swipe with the two words before it, for tuning (dev) and the final report (test).
- `slice`: a fixed draw from those (5,000 with seed 1), made without looking at any word list. Every decoder is scored on
  the same one, over all its swipes and over those whose word our dictionary has. It isn't the slice of
  docs/benchmarks/2026-12-13-typing-on-real-input.md, and its scores can't be set beside that report's.
- `sentences`: whole sentences from one session with a swipe for every word, for the test against Apple's keyboard
  (SwipeComparisonUITests). One-letter words are taps.

Schema: {"swipes": [{"id", "word", "previous", "previous2", "startsSentence", "x", "y", "t"}]}, x from 0 to 1 over ten key
widths, y from 0 to 1 over three rows, t in ms; or {"sentences": [{"id", "session", "words": [the same]}]}, session
an index that says only which sentences come from the same one.
"""

import argparse
import collections
import json
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import common
from prepare import NO_DISTANCE

PUNCTUATION = ".,!?;:\"()[]{}"
#: How far outside the plane a touch of a whole sentence may lie: 0.8 of a key across, a quarter of a row down.
MARGIN = 0.08


def plain(word):
    return word.replace("\u2019", "'").strip(PUNCTUATION)


def context(sentence, index):
    """(previous, previous2, startsSentence): a word ending a sentence starts a new one, one ending a clause is no context."""
    words = sentence.split()
    def before(i):
        if i < 1 or i > len(words):
            return None
        raw = words[i - 1]
        if raw.endswith((".", "!", "?", ",", ";", ":", '"', "'", ")", "]")):
            return None
        word = plain(raw).lower()
        return word if word and all(c.isalpha() or c == "'" for c in word) else None
    starts = index == 0 or (0 < index <= len(words) and words[index - 1].endswith((".", "!", "?")))
    previous = None if starts else before(index)
    return previous, before(index - 1) if previous else None, starts


def swipe(record):
    data = sorted(record["data"], key=lambda touch: touch["t"])
    previous, previous2, starts = context(record["sentence"], int(record["word_idx"]))
    begin = float(data[0]["t"])
    return dict(id=record["id"], word=plain(record["word"]), previous=previous, previous2=previous2, startsSentence=starts,
                x=[round(float(p["x"]), 5) for p in data], y=[round(float(p["y"]), 5) for p in data],
                t=[round(float(p["t"]) - begin, 3) for p in data])


def in_range(s):
    return all(-MARGIN <= v <= 1 + MARGIN for v in s["x"] + s["y"])


def every_word(rows, limit):
    counts, out = collections.Counter(), []
    for record in rows:
        if limit and len(out) >= limit:
            break
        counts["read"] += 1
        keys = common.spelling(record["word"])
        if (record.get("potentially_invalid_sentence") or record.get("distance", 0) >= NO_DISTANCE or len(record["data"]) < 3
                or keys is None or len(keys) < 2):
            counts["unusable"] += 1
            continue
        out.append(swipe(record))
    return out, counts


def whole_sentences(rows, count, seed):
    groups = collections.defaultdict(dict)
    broken = set()
    for record in rows:
        group = (record["session"], record["sentence"])
        if record.get("potentially_invalid_sentence"):
            broken.add(group)
        keys = common.spelling(record["word"])
        if keys is None or (len(keys) > 1 and (record.get("distance", 0) >= NO_DISTANCE or len(record["data"]) < 3)):
            continue
        groups[group][int(record["word_idx"])] = record  # the last try counts
    whole = collections.defaultdict(list)
    for (session, sentence), words in sorted(groups.items()):
        expected = sentence.split()
        if (session, sentence) in broken or not 4 <= len(expected) <= 12 or sorted(words) != list(range(len(expected))):
            continue
        if any(plain(words[i]["word"]).lower() != plain(w).lower() for i, w in enumerate(expected)):
            continue
        swipes = [swipe(words[i]) for i in range(len(expected))]
        if all(in_range(s) for s in swipes):
            whole[session].append(dict(id=swipes[0]["id"], words=swipes))
    # At most two sentences a session, so that no one finger decides the result.
    rng = random.Random(seed)
    chosen = [dict(s, session=index) for index, session in enumerate(sorted(whole))
              for s in rng.sample(whole[session], min(2, len(whole[session])))]
    rng.shuffle(chosen)
    return chosen[:count], collections.Counter(sessions=len(whole), whole=sum(map(len, whole.values())))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kind", choices=("words", "slice", "sentences"))
    ap.add_argument("--data", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--split", choices=("dev", "test"), default="test")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--count", type=int, default=0, help="5000 swipes for slice, 300 sentences")
    ap.add_argument("--seed", type=int, default=1)
    a = ap.parse_args()
    rows = common.rows(os.path.join(os.path.expanduser(a.data), a.split + ".jsonl"))
    if a.kind == "words":
        found, counts = every_word(rows, a.limit)
    elif a.kind == "slice":
        found, counts = every_word(rows, 0)
        chosen = random.Random(a.seed).sample(range(len(found)), min(a.count or 5000, len(found)))
        found = [found[i] for i in sorted(chosen)]
    else:
        found, counts = whole_sentences(rows, a.count or 300, a.seed)
    out = os.path.expanduser(a.out)
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    name = "sentences" if a.kind == "sentences" else "swipes"
    with open(out, "w", encoding="utf-8") as file:
        json.dump({"dataset": "futo-org/swipe.futo.org swipe-1, MIT", "split": a.split, "counts": counts, name: found}, file,
                  separators=(",", ":"))
    print(f"{len(found)} {name} -> {out}", json.dumps(counts))


if __name__ == "__main__":
    main()
