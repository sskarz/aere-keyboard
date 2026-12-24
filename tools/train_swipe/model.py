"""The swipe network: which letter the finger is aiming at, 32 times along a path, for whatever keys it is given.

A stack of dilated 1D convolutions reads the path (`common.features`). At each step it doesn't choose among 26 fixed
letters: it draws a smooth pattern over the plane around the finger, and a key's score is that pattern read at the key's
centre, seen from the finger. Moving, adding or swapping keys needs no retraining. One more value per step says "no letter
here", so the steps are trained with CTC (Graves et al. 2006): a word's probability is the sum over every way to spread its
keys over the steps.

The idea of reading a pattern off at the key centres and training it with CTC is from "FUTO Swipe: Layout-Agnostic Neural
Swipe Decoding" (Miller and Kostarevas 2026, arXiv 2606.25247). This is our own network, written and trained from scratch;
no weights, outputs or code of theirs are used.
"""

import torch
from torch import nn

from common import FEATURES, STEPS

CHANNELS = 128
#: Dilations of the blocks at 64 points, then at 32 steps.
EARLY = (1, 2, 4)
LATE = (1, 2, 4, 8, 1)
#: Basis functions of the pattern, and the width of the small network that computes them from a key's offset.
BASIS = 48
READER = 64


class Block(nn.Module):
    """x + mix(relu(norm(dilated convolution))): both norms are folded into the convolutions at export."""

    def __init__(self, channels, dilation, dropout):
        super().__init__()
        self.wide = nn.Conv1d(channels, channels, 3, padding=dilation, dilation=dilation, bias=False)
        self.wide_norm = nn.BatchNorm1d(channels)
        self.mix = nn.Conv1d(channels, channels, 1, bias=False)
        self.mix_norm = nn.BatchNorm1d(channels)
        self.dropout = nn.Dropout(dropout)
        nn.init.zeros_(self.mix_norm.weight)

    def forward(self, x):
        return x + self.mix_norm(self.mix(self.dropout(torch.relu(self.wide_norm(self.wide(x))))))


class SwipeNetwork(nn.Module):
    def __init__(self, channels=CHANNELS, early=EARLY, late=LATE, basis=BASIS, reader=READER, dropout=0.1):
        super().__init__()
        self.shape = dict(channels=channels, early=list(early), late=list(late), basis=basis, reader=reader)
        self.enter = nn.Conv1d(FEATURES, channels, 1, bias=False)
        self.enter_norm = nn.BatchNorm1d(channels)
        self.early = nn.ModuleList(Block(channels, d, dropout) for d in early)
        # Two points become one step.
        self.halve = nn.Conv1d(channels, channels, 2, stride=2, bias=False)
        self.halve_norm = nn.BatchNorm1d(channels)
        self.late = nn.ModuleList(Block(channels, d, dropout) for d in late)
        self.pattern = nn.Conv1d(channels, basis, 1)
        self.blank = nn.Conv1d(channels, 1, 1)
        self.reader_in = nn.Linear(2, reader)
        self.reader_out = nn.Linear(reader, basis)
        # Start the reader with bumps and slopes about a key wide.
        nn.init.normal_(self.reader_in.weight, std=1.0)
        nn.init.uniform_(self.reader_in.bias, -2, 2)

    def forward(self, features, points, centres):
        """features (B, FEATURES, POINTS), points (B, POINTS, 2+) and centres (B, K, 2), both centred pitches.
        -> (B, STEPS, K + 1) log-probabilities, "no letter" last."""
        x = torch.relu(self.enter_norm(self.enter(features)))
        for block in self.early:
            x = block(x)
        x = torch.relu(self.halve_norm(self.halve(x)))
        for block in self.late:
            x = block(x)
        x = torch.relu(x)
        finger = (points[:, 0::2, :2] + points[:, 1::2, :2]) / 2
        offsets = centres[:, None, :, :] - finger[:, :, None, :]
        basis = self.reader_out(torch.tanh(self.reader_in(offsets)))  # (B, STEPS, K, BASIS)
        keys = (basis * self.pattern(x).transpose(1, 2)[:, :, None, :]).sum(-1)
        return torch.log_softmax(torch.cat([keys, self.blank(x).transpose(1, 2)], dim=-1), dim=-1)


def ctc(log_probs, targets, lengths):
    """-ln P(word | path) for each row, summed over every alignment, on any device (PyTorch's own CTC loss may fall back to
    the CPU on Apple's GPU). `targets` (B, L) key indexes, padded; `lengths` (B,).

    A word's keys never repeat side by side (`common.spelling`), so any letter may follow its neighbour with no "no letter"
    between them, and the states are blank, k1, blank, k2, ... blank."""
    batch, steps, classes = log_probs.shape
    longest = targets.shape[1]
    states = 2 * longest + 1
    device = log_probs.device
    labels = torch.full((batch, states), classes - 1, dtype=torch.long, device=device)
    labels[:, 1::2] = targets.clamp(min=0)
    emit = log_probs.gather(2, labels[:, None, :].expand(batch, steps, states))
    low = -1e4  # finite, so that gradients stay finite too
    alpha = torch.full((batch, states), low, dtype=log_probs.dtype, device=device)
    start = torch.zeros((batch, states), dtype=torch.bool, device=device)
    start[:, :2] = True
    alpha = torch.where(start, emit[:, 0], alpha)
    is_letter = (torch.arange(states, device=device) % 2 == 1)[None]
    pad = torch.full((batch, 2), low, dtype=log_probs.dtype, device=device)
    for step in range(1, steps):
        padded = torch.cat([pad, alpha], dim=1)
        skip = torch.where(is_letter, padded[:, :-2], torch.full_like(alpha, low))
        alpha = torch.logsumexp(torch.stack([alpha, padded[:, 1:-1], skip]), dim=0) + emit[:, step]
    last = (2 * lengths)[:, None]
    ends = torch.cat([alpha.gather(1, last), alpha.gather(1, (last - 1).clamp(min=0))], dim=1)
    return -torch.logsumexp(ends, dim=1)


def greedy(log_probs):
    """The best class of each step, repeats and "no letter" removed: a quick reading with no word list."""
    best = log_probs.argmax(-1).cpu().tolist()
    blank = log_probs.shape[-1] - 1
    out = []
    for row in best:
        keys, last = [], blank
        for c in row:
            if c != last and c != blank:
                keys.append(c)
            last = c
        out.append(keys)
    return out


def parameter_count(network):
    return sum(p.numel() for p in network.parameters())


assert STEPS * 2 == 64
