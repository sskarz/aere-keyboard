"""Bends a batch of training swipes, always the path and the key centres together, so that the network learns fingers rather
than one keyboard. Every keyboard we ship is one pitch wide and one row high per key in the plane, so what is left to vary is
how rows sit against each other, how a finger moves when keys are wide or tall, and how often iOS reports it."""

import math

import torch

from common import POINTS


def between(batch, low, high, device):
    return torch.rand(batch, device=device) * (high - low) + low


def resample(points, count, first=None, last=None):
    """`count` points equally spaced along each path of (B, N, 3), between the shares `first` and `last` of its length."""
    steps = (points[:, 1:, :2] - points[:, :-1, :2]).square().sum(-1).sqrt()
    along = torch.cat([torch.zeros_like(steps[:, :1]), steps.cumsum(1)], dim=1)
    length = along[:, -1:]
    share = torch.linspace(0, 1, count, device=points.device)[None]
    if first is not None:
        share = first[:, None] + share * (last - first)[:, None]
    targets = share * length
    # The stroke each target lies on: how many points it has passed.
    index = (along[:, None, 1:-1] <= targets[:, :, None]).sum(-1)
    left = along.gather(1, index)
    right = along.gather(1, index + 1)
    part = ((targets - left) / (right - left).clamp(min=1e-9)).clamp(0, 1)[..., None]
    expand = index[..., None].expand(-1, -1, 3)
    a, b = points.gather(1, expand), points.gather(1, expand + 1)
    return a + (b - a) * part, (targets[:, -1] - targets[:, 0])


def smooth_noise(batch, count, knots, device):
    """(B, count) noise that changes slowly: `knots` random values with straight lines between them."""
    values = torch.randn(batch, knots, device=device)
    at = torch.linspace(0, knots - 1.001, count, device=device)
    index = at.long()
    part = at - index
    return values[:, index] * (1 - part) + values[:, index + 1] * part


def row_slide(points, centres, amount):
    """Slides each row sideways by its own amount, the plane in between following smoothly: AZERTY's bottom row and
    Spanish's home row don't sit where QWERTY's do."""
    slides = torch.randn(points.shape[0], 3, device=points.device) * amount
    def slide(y):
        at = (y + 1).clamp(0, 2)  # rows are at -1, 0, 1
        index = at.floor().clamp(max=1).long()
        part = at - index
        return slides.gather(1, index) * (1 - part) + slides.gather(1, index + 1) * part
    points, centres = points.clone(), centres.clone()
    points[..., 0] += slide(points[..., 1])
    centres[..., 0] += slide(centres[..., 1])
    return points, centres


def augment(points, timed, centres, mirror=0.1, untimed=0.05):
    """points (B, STORED_POINTS, 3), timed (B,), centres (26, 2) -> points (B, POINTS, 3), length, timed, centres (B, 26, 2)."""
    batch, count, _ = points.shape
    device = points.device
    centres = centres[None].expand(batch, -1, -1).clone()

    # How often the finger is reported (120 Hz down to a busy host's 30 or so): keep `kept` points, cut the corners between.
    kept = [128, 96, 64, 48, 36][int(torch.randint(5, (1,)).item())]
    if kept < count:
        points, _ = resample(points, kept)
        count = kept
    points = points.clone()

    # Hands that tremble and drift: slow noise along the path, the keys staying put.
    drift = between(batch, 0, 0.07, device)[:, None]
    points[..., 0] += smooth_noise(batch, count, 9, device) * drift
    points[..., 1] += smooth_noise(batch, count, 9, device) * drift * 0.8

    # Speed: local hurrying and slowing (the whole swipe's speed is no input).
    if timed.any():
        spans = (points[:, 1:, 2] - points[:, :-1, 2]).clamp(min=0) * torch.exp(smooth_noise(batch, count - 1, 7, device) * 0.2)
        points[:, 1:, 2] = points[:, :1, 2] + spans.cumsum(1)
    timed = timed * (torch.rand(batch, device=device) >= untimed)

    # The keyboard: rows against each other, each key a little off, mirrored now and then.
    points, centres = row_slide(points, centres, 0.18)
    centres += torch.randn_like(centres) * 0.03
    flip = torch.where(torch.rand(batch, device=device) < mirror, -1.0, 1.0)
    points[..., 0] *= flip[:, None]
    centres[..., 0] *= flip[:, None]

    # Path and keys together: stretch each way, turn, shift.
    sx, sy = torch.exp(between(batch, -0.16, 0.16, device)), torch.exp(between(batch, -0.16, 0.16, device))
    angle = between(batch, -math.radians(6), math.radians(6), device)
    move = torch.stack([between(batch, -0.4, 0.4, device), between(batch, -0.25, 0.25, device)], dim=1)
    cos, sin = torch.cos(angle), torch.sin(angle)
    def place(x, y):
        x, y = x * sx[:, None], y * sy[:, None]
        return x * cos[:, None] - y * sin[:, None] + move[:, :1], x * sin[:, None] + y * cos[:, None] + move[:, 1:]
    px, py = place(points[..., 0], points[..., 1])
    points = torch.stack([px, py, points[..., 2]], dim=-1)
    cx, cy = place(centres[..., 0], centres[..., 1])
    centres = torch.stack([cx, cy], dim=-1)

    # Where the keyboard starts and stops following: up to 0.3 pitches (at most 4% of the path) lost at either end.
    whole = (points[:, 1:, :2] - points[:, :-1, :2]).square().sum(-1).sqrt().sum(1)
    most = (0.3 / whole.clamp(min=1e-6)).clamp(max=0.04)
    first, last = between(batch, 0, 1, device) * most, 1 - between(batch, 0, 1, device) * most
    points, length = resample(points, POINTS, first, last)
    return points, length, timed, centres
