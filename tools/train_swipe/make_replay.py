#!/usr/bin/env python3
"""Writes recorded swipes as the JSON the replay tests and the bench read. The output holds dataset rows: keep it outside the
repository.

  M="python -I tools/train_swipe/make_replay.py --data ~/aere-swipe-data/swipe-1"
  $M words     --split dev  --out ~/aere-swipe-data/replay/dev-words.json      [--limit N]
  $M december  --out ~/aere-swipe-data/replay/test-5000.json --dict AereKeyboard/Resources/en_US.kbdict
  $M sentences --split test --out ~/aere-swipe-data/replay/test-sentences.json --count 300

- `words`: every usable swipe with the two words before it, for tuning (dev) and the final report (test).
- `december`: the first 5,000 usable swipes of the test split, by the rules of the slice in
  docs/benchmarks/2026-12-13-typing-on-real-input.md (Hex's ios/scripts/eval-futo-swipes.py, MIT; written anew here). That
  slice kept only words in Hex's own word list, which isn't on this machine: `--dict` stands in with ours, so a few of the
  swipes differ. `--vocab words.txt` (one word a line) uses another list.
- `sentences`: whole sentences by one person with a swipe for every word, for the test against Apple's keyboard
  (SwipeComparisonUITests). One-letter words are taps.

Schema: {"swipes": [{"id", "word", "previous", "previous2", "startsSentence", "x", "y", "t"}]}, x from 0 to 1 over ten key
widths, y from 0 to 1 over three rows, t in ms; or {"sentences": [{"id", "words": [the same]}]}.
"""

import argparse
import collections
import json
import os
import random
import struct
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import common
from prepare import NO_DISTANCE

PUNCTUATION = ".,!?;:\"()[]{}"
MARGIN = 0.5


def plain(word):
    return word.replace("\u2019", "'").strip(PUNCTUATION)


def letters(word):
    return "".join(c for c in word.lower() if "a" <= c <= "z")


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


def dictionary(path):
    """The words of a kbdict (tools/build_language_model.py)."""
    data = open(path, "rb").read()
    if data[:4] != b"KBLM":
        sys.exit(f"{path} is no kbdict")
    count = struct.unpack_from("<I", data, 8)[0]
    section = lambda i: struct.unpack_from("<II", data, 48 + 8 * i)
    offsets = struct.unpack_from(f"<{count + 1}I", data, section(0)[0])
    start, length = section(1)
    blob = data[start : start + length]
    return {blob[offsets[i] : offsets[i + 1]].decode("utf-8") for i in range(count)}


def december(rows, words, limit):
    known = words | {letters(w) for w in words if "'" in w}
    counts, slots, out = collections.Counter(), set(), []
    for record in rows:
        if len(out) >= limit:
            break
        counts["read"] += 1
        if record.get("potentially_invalid_sentence") or record.get("distance", 0) >= NO_DISTANCE + 3 or len(record["data"]) < 3:
            counts["unusable"] += 1
            continue
        slot = (record["session"], record["sentence"], int(record["word_idx"]))
        if slot in slots:
            counts["swiped again"] += 1
            continue
        slots.add(slot)
        word = plain(record["word"])
        if len(letters(word)) < 2:
            counts["one letter"] += 1
            continue
        if word.lower() not in known and letters(word) not in known:
            counts["not in the word list"] += 1
            continue
        s = swipe(record)
        if not in_range(s):
            counts["off the keyboard"] += 1
            continue
        s["previous2"] = None  # that slice had one word of context
        out.append(s)
    return out, counts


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
    # At most two sentences a person, so that nobody's handwriting decides the result.
    rng = random.Random(seed)
    chosen = [s for session in sorted(whole) for s in rng.sample(whole[session], min(2, len(whole[session])))]
    rng.shuffle(chosen)
    return chosen[:count], collections.Counter(people=len(whole), whole=sum(map(len, whole.values())))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("kind", choices=("words", "december", "sentences"))
    ap.add_argument("--data", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--split", choices=("dev", "test"), default="test")
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--count", type=int, default=300)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--dict")
    ap.add_argument("--vocab")
    a = ap.parse_args()
    split = "test" if a.kind == "december" else a.split
    rows = common.rows(os.path.join(os.path.expanduser(a.data), split + ".jsonl"))
    if a.kind == "words":
        found, counts = every_word(rows, a.limit)
    elif a.kind == "december":
        if a.vocab:
            words = {line.strip().lower() for line in open(os.path.expanduser(a.vocab), encoding="utf-8") if line.strip()}
        elif a.dict:
            words = dictionary(a.dict)
        else:
            ap.error("december needs --dict or --vocab")
        found, counts = december(rows, words, a.limit or 5000)
    else:
        found, counts = whole_sentences(rows, a.count, a.seed)
    out = os.path.expanduser(a.out)
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    name = "sentences" if a.kind == "sentences" else "swipes"
    with open(out, "w", encoding="utf-8") as file:
        json.dump({"dataset": "futo-org/swipe.futo.org swipe-1, MIT", "split": split, "counts": counts, name: found}, file,
                  separators=(",", ":"))
    print(f"{len(found)} {name} -> {out}", json.dumps(counts))


if __name__ == "__main__":
    main()
