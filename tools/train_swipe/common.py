"""The plane, the letters and the input features shared by every script here. `SwipeNetwork.swift` computes the same
features from the same path; `export.py` writes a parity file that a unit test holds the Swift side to.

The plane: one key pitch across is 1, one row down is 1, and the origin is the middle of the box around the key centres
(on QWERTY, between t and y's columns on the home row). Nothing below knows the size or shape of a keyboard.
"""

import json
import re

import numpy as np

LETTERS = "abcdefghijklmnopqrstuvwxyz"
#: Points a path is resampled to (equally spaced along it).
POINTS = 64
#: Steps the network answers for: two points each.
STEPS = 32
#: What the network sees at each point (`features`).
FEATURES = 10
#: Points kept per training path: enough to bend, stretch and resample it again without rounding corners off.
STORED_POINTS = 128
#: Two touches nearer than this (pitches) are one point; the still finger's time goes to the next step.
SAME_POINT = 1e-4
#: Shorter paths aren't swipes (`SwipeDecoder.Parameters.minimumLength`).
MINIMUM_LENGTH = 0.6

ROWS = ("qwertyuiop", "asdfghjkl", "zxcvbnm")
ROW_OFFSETS = (0.0, 0.5, 1.5)


def qwerty():
    """Key centres of a...z in pitches, q at (0, 0), before centring."""
    centres = np.zeros((26, 2), np.float32)
    for row, (letters, offset) in enumerate(zip(ROWS, ROW_OFFSETS)):
        for column, letter in enumerate(letters):
            centres[LETTERS.index(letter)] = (offset + column, row)
    return centres


def origin(centres):
    """The middle of the box around the key centres."""
    return (centres.min(axis=0) + centres.max(axis=0)) / 2


def spelling(word):
    """The keys a word is swiped on, a = 0, repeats collapsed ("good" is g-o-d, "don't" is d-o-n-t). None for a word
    with anything but a-z, apostrophes and hyphens in it, once the punctuation around it is gone."""
    word = word.replace("\u2019", "'").strip(".,!?;:\"()[]{}'\u201c\u201d\u2018").lower()
    if not re.fullmatch(r"[a-z][a-z'\-]*", word):
        return None
    keys = []
    for letter in word:
        if letter in "'-":
            continue
        key = ord(letter) - 97
        if not keys or keys[-1] != key:
            keys.append(key)
    return keys


def same_sentence(sentence):
    """What two copies of a sentence share, whatever their case, punctuation and spacing."""
    return " ".join(re.sub(r"[^\w\s]", "", sentence.casefold()).split())


def path_of(record):
    """A dataset row's touches as (x, y, t) in the plane before centring: x, y in pitches with q at (0, 0), t in seconds
    from the first touch. The dataset's x and y run from 0 to 1 over ten key widths and three rows."""
    data = sorted(record["data"], key=lambda touch: touch["t"])
    if not data:
        return np.zeros((0, 3), np.float64)
    path = np.array([(touch["x"], touch["y"], touch["t"]) for touch in data], np.float64)
    path[:, 0] = path[:, 0] * 10 - 0.5
    path[:, 1] = path[:, 1] * 3 - 0.5
    path[:, 2] = (path[:, 2] - path[0, 2]) / 1000
    return path


def without_repeats(path):
    """Drops touches that didn't move, as `SwipeDecoder` does."""
    kept = [0]
    for i in range(1, len(path)):
        if np.hypot(*(path[i, :2] - path[kept[-1], :2])) > SAME_POINT:
            kept.append(i)
    return path[kept]


def resample(path, count):
    """`count` points equally spaced along a path without repeats, first and last included; the time runs evenly within
    each stroke between two touches. Returns the points and the path's length."""
    steps = np.hypot(np.diff(path[:, 0]), np.diff(path[:, 1]))
    along = np.concatenate([[0], np.cumsum(steps)])
    targets = np.linspace(0, along[-1], count)
    return np.stack([np.interp(targets, along, path[:, i]) for i in range(3)], axis=1), float(along[-1])


def is_timed(path):
    return path[-1, 2] - path[0, 2] > 0.02


def features(points, length, timed):
    """What the network sees. `points`: (batch, POINTS, 3) torch tensor of centred x, y (pitches) and seconds;
    `length`: (batch,) pitches; `timed`: (batch,) 1 where the times mean anything, else 0. -> (batch, FEATURES, POINTS)

    0-1 where the finger is; 2-3 its direction; 4 how sharply it turns (-1...1, half a turn each way);
    5 how slow it is here against this swipe's middle speed (a pause is positive); 6 the share of the time gone by;
    7 the share of the path gone by; 8 how long the path is; 9 whether there are times at all."""
    import torch

    x, y, t = points[..., 0], points[..., 1], points[..., 2]
    count = points.shape[1]
    before = torch.arange(count, device=points.device).sub(1).clamp(min=0)
    after = torch.arange(count, device=points.device).add(1).clamp(max=count - 1)
    dx, dy = x[:, after] - x[:, before], y[:, after] - y[:, before]
    size = torch.sqrt(dx * dx + dy * dy).clamp(min=1e-6)
    ax, ay = x - x[:, before], y - y[:, before]
    bx, by = x[:, after] - x, y[:, after] - y
    turn = torch.atan2(ax * by - ay * bx, ax * bx + ay * by) / torch.pi
    turn[:, 0] = 0
    turn[:, -1] = 0
    taken = (t[:, after] - t[:, before]) / (after - before).to(points.dtype)
    middle = taken.sort(dim=1).values[:, count // 2 : count // 2 + 1]
    slowness = (torch.log((taken + 1e-3) / (middle + 1e-3)) / 3).clamp(-1, 1)
    whole = (t[:, -1:] - t[:, :1]).clamp(min=1e-3)
    gone = (t - t[:, :1]) / whole * 2 - 1
    has_times = timed[:, None].to(points.dtype)
    share = torch.linspace(-1, 1, count, device=points.device, dtype=points.dtype).expand_as(x)
    return torch.stack(
        [
            x * 0.2,
            y * 0.5,
            dx / size,
            dy / size,
            turn,
            slowness * has_times,
            gone * has_times,
            share,
            (torch.log1p(length) / 3)[:, None].expand_as(x),
            has_times.expand_as(x),
        ],
        dim=1,
    )


def rows(path):
    with open(path, encoding="utf-8") as file:
        for line in file:
            if line.strip():
                yield json.loads(line)
