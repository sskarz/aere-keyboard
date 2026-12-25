#!/usr/bin/env python3
"""Checks of the parts that would fail quietly. Seconds on one core, no data needed:

  python -I tools/train_swipe/test_train_swipe.py
"""

import itertools
import math
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np
import torch

import common
import export
from augment import augment, resample
from model import SwipeNetwork, ctc, greedy, parameter_count


class TrainSwipeTests(unittest.TestCase):
    def setUp(self):
        torch.manual_seed(3)
        torch.set_num_threads(1)

    def test_spelling(self):
        spell = lambda w: "".join(common.LETTERS[k] for k in common.spelling(w))
        self.assertEqual(spell("Good,"), "god")
        self.assertEqual(spell("don\u2019t"), "dont")
        self.assertIsNone(common.spelling("caf\u00e9"))
        self.assertIsNone(common.spelling("1999"))

    def test_ctc_matches_pytorch(self):
        log_probs = torch.log_softmax(torch.randn(3, 32, 27), -1)
        targets = torch.tensor([[7, 4, 11, 14], [8, 19, -1, -1], [0, 1, 0, -1]])
        lengths = torch.tensor([4, 2, 3])
        theirs = torch.nn.functional.ctc_loss(log_probs.transpose(0, 1), targets.clamp(min=0), torch.full((3,), 32), lengths,
                                              blank=26, reduction="none")
        torch.testing.assert_close(ctc(log_probs, targets, lengths), theirs, rtol=1e-4, atol=1e-3)

    def test_ctc_sums_every_alignment(self):
        log_probs = torch.log_softmax(torch.randn(1, 4, 3), -1)
        total = 0.0
        for steps in itertools.product(range(3), repeat=4):
            read = [c for c, _ in itertools.groupby(steps)]
            if [c for c in read if c != 2] == [0, 1]:
                total += math.exp(sum(log_probs[0, t, c].item() for t, c in enumerate(steps)))
        self.assertAlmostEqual(ctc(log_probs, torch.tensor([[0, 1]]), torch.tensor([2])).item(), -math.log(total), places=4)

    def test_ctc_has_finite_gradients(self):
        raw = torch.randn(2, 32, 27, requires_grad=True)
        ctc(torch.log_softmax(raw * 30, -1), torch.tensor([[1, 2, 3], [4, 5, -1]]), torch.tensor([3, 2])).sum().backward()
        self.assertTrue(torch.isfinite(raw.grad).all())

    def test_both_resamplers_agree(self):
        path = np.cumsum(np.abs(np.random.default_rng(1).normal(0, 0.3, (40, 3))), axis=0)
        mine, length = common.resample(path, 64)
        theirs, total = resample(torch.from_numpy(path)[None], 64)
        np.testing.assert_allclose(theirs[0].numpy(), mine, atol=1e-5)
        self.assertAlmostEqual(total.item(), length, places=5)

    def test_augmented_paths_still_reach_their_keys(self):
        """Path and keys are bent together: a path through q, p and z still passes near them."""
        centres = common.qwerty()
        centres = centres - common.origin(centres)
        keys = [common.LETTERS.index(c) for c in "qpz"]
        path = np.concatenate([centres[keys], np.array([[0.0], [0.4], [1.0]])], axis=1)
        path, _ = common.resample(path, common.STORED_POINTS)
        points = torch.from_numpy(path.astype(np.float32))[None].repeat(200, 1, 1)
        out, length, timed, moved = augment(points, torch.ones(200), torch.from_numpy(centres))
        self.assertEqual(out.shape, (200, common.POINTS, 3))
        near = torch.cdist(moved[:, keys], out[..., :2]).min(dim=2).values
        self.assertLess(near.quantile(0.95).item(), 0.6)
        self.assertTrue((out[:, 1:, 2] >= out[:, :-1, 2] - 1e-5).all(), "time never runs backwards")
        self.assertTrue((moved[:, keys[0], 0] > moved[:, keys[1], 0]).any(), "some keyboards are mirrored")

    def test_moving_the_keyboard_only_matters_through_where_the_finger_is(self):
        """The reader sees keys from the finger, so any set of keys can be read, in any order."""
        network = SwipeNetwork().eval()
        points = torch.randn(1, 64, 3)
        seen = torch.randn(1, common.FEATURES, 64)
        centres = torch.randn(1, 26, 2)
        order = torch.randperm(26)
        with torch.no_grad():
            plain, shuffled = network(seen, points, centres), network(seen, points, centres[:, order])
        torch.testing.assert_close(plain[..., :26][..., order], shuffled[..., :26])

    def test_flat_file_is_the_network(self):
        network = SwipeNetwork()
        for _ in range(4):  # give the norms something to fold
            network(torch.randn(16, common.FEATURES, 64), torch.randn(16, 64, 3), torch.randn(16, 26, 2))
        for block in [*network.early, *network.late]:
            torch.nn.init.normal_(block.mix_norm.weight, 0.5, 0.1)
        network.eval()
        seen, points, centres = torch.randn(1, common.FEATURES, 64), torch.randn(1, 64, 3), torch.randn(1, 26, 2)
        with torch.no_grad():
            full = network(seen, points, centres)[0].numpy()
        flat = export.run_flat(export.tensors(network), network.shape, seen[0].numpy(), points[0].numpy(), centres[0].numpy())
        np.testing.assert_allclose(np.exp(flat), np.exp(full), atol=0.01)

    def test_size(self):
        weights = parameter_count(SwipeNetwork())
        self.assertGreater(weights, 500_000)
        self.assertLess(weights, 700_000)

    def test_greedy(self):
        log_probs = torch.full((1, 5, 27), -9.0)
        for step, c in enumerate((19, 19, 26, 7, 4)):
            log_probs[0, step, c] = 0
        self.assertEqual(greedy(log_probs), [[19, 7, 4]])


if __name__ == "__main__":
    unittest.main()
