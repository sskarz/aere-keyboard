#!/usr/bin/env python3
"""Trains the swipe network (`model.py`) from scratch on the arrays `prepare.py` wrote.

  python -I tools/train_swipe/train.py --data ~/aere-swipe-data/prepared --out ~/aere-swipe-data/runs/<name>

AdamW with a one-cycle learning rate, CTC loss, a moving average of the weights. After every `--check` steps the averaged
network is scored on dev (loss, and how many words a reading with no word list gets exactly); the best one by dev loss is
kept, and training stops early once dev hasn't improved for `--patience` checks. The test split is never read here.

Each check also leaves everything needed to go on in `state.pt`: the same command again continues from there, on the same
swipes in the same order. `finished` marks a run that got to its end.

`--steps 60 --time` is the smoke test: it prints the seconds per step and what a full run would take.
"""

import argparse
import copy
import json
import os
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import numpy as np
import torch

import common
from augment import augment
from model import SwipeNetwork, ctc, greedy, parameter_count
from prepare import TIME_SCALE, XY_SCALE


def load(folder, split, device):
    names = ["points", "words", "lengths", "timed", "totals"] + (["steps"] if split == "train" else [])
    return {n: torch.from_numpy(np.load(os.path.join(folder, f"{split}.{n}.npy"))).to(device) for n in names}


def training_batch(data, index):
    xy = data["points"][index].float() / XY_SCALE
    seconds = (data["steps"][index].float() / TIME_SCALE).cumsum(1)
    return torch.cat([xy, seconds[..., None]], dim=-1), data["timed"][index].float()


def centres_on(device):
    centres = common.qwerty()
    return torch.from_numpy(centres - common.origin(centres)).to(device)


@torch.no_grad()
def score(network, data, centres, batch=2048, limit=0):
    network.eval()
    total, exact, count = 0.0, 0, len(data["lengths"])
    if limit:
        count = min(count, limit)
    for start in range(0, count, batch):
        cut = slice(start, min(start + batch, count))
        points = data["points"][cut]
        words, lengths = data["words"][cut].long(), data["lengths"][cut].long()
        seen = common.features(points, data["totals"][cut], data["timed"][cut])
        log_probs = network(seen, points, centres[None].expand(len(points), -1, -1))
        total += ctc(log_probs, words, lengths).sum().item()
        for read, word, n in zip(greedy(log_probs), words.cpu().tolist(), lengths.cpu().tolist()):
            exact += read == word[:n]
    return total / count, exact / count


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--data", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--epochs", type=float, default=30)
    ap.add_argument("--steps", type=int, default=0, help="this many steps instead of --epochs")
    ap.add_argument("--batch", type=int, default=1024)
    ap.add_argument("--rate", type=float, default=4e-3)
    ap.add_argument("--decay", type=float, default=0.02)
    ap.add_argument("--average", type=float, default=0.999)
    ap.add_argument("--mirror", type=float, default=0.1)
    ap.add_argument("--check", type=int, default=1000)
    ap.add_argument("--patience", type=int, default=12)
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    ap.add_argument("--time", action="store_true", help="smoke test: print the seconds per step")
    a = ap.parse_args()
    data_dir, out = os.path.expanduser(a.data), os.path.expanduser(a.out)
    os.makedirs(out, exist_ok=True)
    torch.manual_seed(a.seed)
    device = torch.device(a.device)

    train, dev = load(data_dir, "train", device), load(data_dir, "dev", device)
    centres = centres_on(device)
    network = SwipeNetwork().to(device)
    averaged = copy.deepcopy(network)
    count = len(train["lengths"])
    per_epoch = max(1, count // a.batch)
    steps = a.steps or int(a.epochs * per_epoch)
    decayed = [p for p in network.parameters() if p.dim() > 1]
    plain = [p for p in network.parameters() if p.dim() <= 1]
    optimiser = torch.optim.AdamW([{"params": decayed, "weight_decay": a.decay}, {"params": plain, "weight_decay": 0}], lr=a.rate)
    schedule = torch.optim.lr_scheduler.OneCycleLR(optimiser, max_lr=a.rate, total_steps=max(steps, 2), pct_start=0.1)
    print(f"{parameter_count(network):,} weights, {count:,} swipes, {steps:,} steps of {a.batch} on {device}", flush=True)

    log, best, stale = [], float("inf"), 0
    running = torch.zeros((), device=device)
    order = torch.randperm(count)
    first, spent = 0, 0
    state_path = os.path.join(out, "state.pt")
    settings = {k: v for k, v in vars(a).items() if k not in ("data", "out", "device", "time")}
    if os.path.exists(state_path):
        state = torch.load(state_path, map_location="cpu", weights_only=True)
        if state["settings"] != settings or state["count"] != count:
            sys.exit(f"{state_path} is of a run with other settings or other data")
        network.load_state_dict(state["network"])
        averaged.load_state_dict(state["averaged"])
        optimiser.load_state_dict(state["optimiser"])
        schedule.load_state_dict(state["schedule"])
        first, spent, order = state["step"], state["seconds"], state["order"]
        log, best, stale = state["log"], state["best"], state["stale"]
        torch.set_rng_state(state["random"])
        if state["random_mps"] is not None and device.type == "mps":
            torch.mps.set_rng_state(state["random_mps"])
        print(f"going on after step {first:,}", flush=True)
    began = time.time() - spent
    for step in range(first, steps):
        at = step % per_epoch
        if at == 0 and step:
            order = torch.randperm(count)
        index = order[at * a.batch : (at + 1) * a.batch].to(device)
        points, timed = training_batch(train, index)
        points, length, timed, keys = augment(points, timed, centres, mirror=a.mirror)
        network.train()
        log_probs = network(common.features(points, length, timed), points, keys)
        lengths = train["lengths"][index].long()
        loss = (ctc(log_probs, train["words"][index].long(), lengths) / lengths).mean()
        optimiser.zero_grad(set_to_none=True)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(network.parameters(), 1.0)
        optimiser.step()
        schedule.step()
        running += loss.detach()
        with torch.no_grad():
            keep = min(a.average, (step + 1) / (step + 10))
            for mine, theirs in zip(averaged.state_dict().values(), network.state_dict().values()):
                if mine.dtype.is_floating_point:
                    mine.lerp_(theirs, 1 - keep)
                else:
                    mine.copy_(theirs)
        if a.time and step == 9:
            running.item()  # wait for the GPU: the first steps compile
            began = time.time()
        if (step + 1) % a.check == 0 or step + 1 == steps:
            train_loss = running.item() / ((step % a.check) + 1)
            running.zero_()
            if a.time and steps > 10:
                each = (time.time() - began) / (steps - 10)
                print(f"{each * 1000:.0f} ms per step; {a.epochs:g} epochs would take {each * a.epochs * per_epoch / 3600:.1f} h", flush=True)
            loss_dev, exact = score(averaged, dev, centres)
            log.append(dict(step=step + 1, seconds=round(time.time() - began), train=train_loss, dev=loss_dev, exact=exact))
            print(json.dumps(log[-1]), flush=True)
            with open(os.path.join(out, "log.json"), "w") as file:
                json.dump(dict(arguments=vars(a), log=log), file, indent=1)
            if not np.isfinite(loss_dev):
                sys.exit("the loss is no longer a number")
            if loss_dev < best:
                best, stale = loss_dev, 0
                torch.save(dict(shape=network.shape, weights={k: v.cpu() for k, v in averaged.state_dict().items()}, dev=log[-1]),
                           os.path.join(out, "best.pt"))
            else:
                stale += 1
            cpu = lambda tensors: {k: v.cpu() for k, v in tensors.items()}
            torch.save(dict(settings=settings, count=count, step=step + 1, seconds=time.time() - began, order=order, log=log, best=best,
                            stale=stale, network=cpu(network.state_dict()), averaged=cpu(averaged.state_dict()),
                            optimiser=optimiser.state_dict(), schedule=schedule.state_dict(), random=torch.get_rng_state(),
                            random_mps=torch.mps.get_rng_state() if device.type == "mps" else None), state_path + ".new")
            os.replace(state_path + ".new", state_path)
            if stale >= a.patience:
                print("dev has stopped improving", flush=True)
                break
    open(os.path.join(out, "finished"), "w").close()


if __name__ == "__main__":
    main()
