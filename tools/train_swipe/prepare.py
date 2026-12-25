#!/usr/bin/env python3
"""Turns the recorded swipes (DATA_SOURCES.md) into arrays to train on. Nothing is written inside the repository.

  python -I tools/train_swipe/prepare.py --data ~/aere-swipe-data/swipe-1 --out ~/aere-swipe-data/prepared

- `train`: each path at 128 equally spaced points (`augment.py` bends them, then resamples to the network's 64), as int16
  positions (1/2000 pitch) and the time of each step (1/20 ms).
- `dev` and `test`: exactly what the keyboard would give the network, 64 points from the raw touches, as float32.
- `stats.json`: how many rows were kept and why the others weren't, and what the splits share.

Left out of every split: rows the dataset flags as invalid sentences, rows whose `distance` is its "no usable swipe" value,
words with digits or letters outside a-z, words of one key, and paths too short to be a swipe. Left out of training only:
paths that start or end more than three pitches from the word's first or last key (the wrong word was swiped), and every
sentence that also appears in dev or test, so that neither the finger nor the text has been seen.
"""

import argparse
import collections
import json
import multiprocessing
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np

import common

#: The dataset writes about 100000 and up where it couldn't match the path to the word at all.
NO_DISTANCE = 100000
LONGEST = 24
FAR = 3.0
XY_SCALE = 2000
TIME_SCALE = 20000

CENTRES = common.qwerty()
ORIGIN = common.origin(CENTRES)


def usable(record):
    """(keys, path) or the reason there is none."""
    if record.get("potentially_invalid_sentence"):
        return "flagged invalid sentence"
    if record.get("distance", 0) >= NO_DISTANCE:
        return "no usable swipe"
    keys = common.spelling(record["word"])
    if keys is None:
        return "not a plain word"
    if len(keys) < 2:
        return "one key"
    if len(keys) > LONGEST:
        return "too long"
    path = common.path_of(record)
    if len(path) < 3 or not np.isfinite(path).all():
        return "too few touches"
    path = common.without_repeats(path)
    if len(path) < 2 or np.hypot(*np.diff(path[:, :2], axis=0).T).sum() < common.MINIMUM_LENGTH:
        return "too short"
    return keys, path


def read_slice(job):
    file_name, start, end, training, held_out = job
    points, steps, words, lengths, timed, totals = [], [], [], [], [], []
    sessions, sentences = set(), set()
    counts = collections.Counter()
    with open(file_name, "rb") as file:
        if start:
            file.seek(start - 1)
            file.readline()  # the row that began before this slice is the previous slice's
        while file.tell() < end:
            line = file.readline()
            if not line:
                break
            if not line.strip():
                continue
            record = json.loads(line)
            counts["rows"] += 1
            sessions.add(record["session"])
            sentences.add(common.same_sentence(record["sentence"]))
            found = usable(record)
            if isinstance(found, str):
                counts[found] += 1
                continue
            keys, path = found
            if training:
                if common.same_sentence(record["sentence"]) in held_out:
                    counts["sentence also in dev or test"] += 1
                    continue
                if (np.hypot(*(path[0, :2] - CENTRES[keys[0]])) > FAR
                        or np.hypot(*(path[-1, :2] - CENTRES[keys[-1]])) > FAR):
                    counts["starts or ends far from the word"] += 1
                    continue
            path[:, :2] -= ORIGIN
            timed.append(common.is_timed(path))
            path, length = common.resample(path, common.STORED_POINTS if training else common.POINTS)
            if training:
                points.append(np.clip(np.round(path[:, :2] * XY_SCALE), -32767, 32767).astype(np.int16))
                span = np.diff(path[:, 2], prepend=path[0, 2])
                steps.append(np.clip(np.round(span * TIME_SCALE), 0, 65535).astype(np.uint16))
            else:
                points.append(path.astype(np.float32))
            totals.append(length)
            words.append(keys + [-1] * (LONGEST - len(keys)))
            lengths.append(len(keys))
            counts["kept"] += 1
    def stack(rows, shape, kind):
        return np.stack(rows) if rows else np.zeros((0, *shape), kind)
    arrays = {
        "points": stack(points, (common.STORED_POINTS, 2) if training else (common.POINTS, 3), np.int16 if training else np.float32),
        "words": np.array(words, np.int8).reshape(-1, LONGEST),
        "lengths": np.array(lengths, np.int8),
        "timed": np.array(timed, np.uint8),
        "totals": np.array(totals, np.float32),
    }
    if training:
        arrays["steps"] = stack(steps, (common.STORED_POINTS,), np.uint16)
    return arrays, counts, sessions, sentences


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--data", required=True, help="the folder with train.jsonl, dev.jsonl and test.jsonl")
    ap.add_argument("--out", required=True)
    ap.add_argument("--workers", type=int, default=4)
    ap.add_argument("--limit-bytes", type=int, default=0, help="read only the start of each file (a smoke test)")
    a = ap.parse_args()
    data, out = os.path.expanduser(a.data), os.path.expanduser(a.out)
    os.makedirs(out, exist_ok=True)

    seen, stats = {}, {}
    with multiprocessing.get_context("spawn").Pool(a.workers) as pool:
        for split in ("dev", "test", "train"):
            file_name = os.path.join(data, split + ".jsonl")
            size = os.path.getsize(file_name)
            if a.limit_bytes:
                size = min(size, a.limit_bytes)
            pieces = max(1, min(a.workers * 8, size // (8 << 20) + 1))
            edges = [size * i // pieces for i in range(pieces + 1)]
            training = split == "train"
            held_out = (seen["dev"][1] | seen["test"][1]) if training else frozenset()
            parts = pool.map(read_slice, [(file_name, s, e, training, held_out) for s, e in zip(edges, edges[1:])], chunksize=1)
            counts = sum((p[1] for p in parts), collections.Counter())
            seen[split] = (set().union(*(p[2] for p in parts)), set().union(*(p[3] for p in parts)))
            for name in parts[0][0]:
                np.save(os.path.join(out, f"{split}.{name}.npy"), np.concatenate([p[0][name] for p in parts]))
            stats[split] = dict(counts, sessions=len(seen[split][0]), sentences=len(seen[split][1]))
            print(split, json.dumps(stats[split]), flush=True)
    for one, other in (("train", "dev"), ("train", "test"), ("dev", "test")):
        shared = {
            "sessions": len(seen[one][0] & seen[other][0]),
            "sentences": len(seen[one][1] & seen[other][1]),
        }
        stats[f"{one} and {other}"] = shared
        print(one, "and", other, "share", json.dumps(shared), flush=True)
        if shared["sessions"]:
            sys.exit(f"{one} and {other} share sessions: a score on {other} would flatter the model")
    with open(os.path.join(out, "stats.json"), "w") as file:
        json.dump(stats, file, indent=1)


if __name__ == "__main__":
    main()
