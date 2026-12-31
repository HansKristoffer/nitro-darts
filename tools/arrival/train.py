"""Train the arrival network on the CPU.

  python train.py WORK OUT.bin [--hold-out 0|1] [--steps 5000]

--hold-out leaves out every other session, the same halves as replay.py's
--split tune (0) and test (1). Train both to measure, then one on everything.
"""
import argparse, json, time

import torch

from data import Pairs
from network import Arrival, export


class Stream(torch.utils.data.IterableDataset):
    def __init__(self, work, entries): self.work, self.entries = work, entries

    def __iter__(self):
        import cv2
        cv2.setNumThreads(1)
        pairs = Pairs(self.work, self.entries, torch.initial_seed() % 2**32)
        while True: yield tuple(torch.from_numpy(part) for part in pairs.example())


def loss(output, target, near):
    p, t = output[:, 0].sigmoid().clamp(1e-5, 1 - 1e-5), target[:, 0]
    tip = t == 1
    found = -torch.where(tip, (1 - p) ** 2 * p.log(), (1 - t) ** 4 * p**2 * (1 - p).log()).sum() / max(1, tip.sum())
    placed = ((output[:, 1:] - target[:, 1:]).abs() * near[:, None]).sum() / max(1, near.sum())
    return found, placed


def main():
    p = argparse.ArgumentParser()
    p.add_argument("work"); p.add_argument("out")
    p.add_argument("--hold-out", type=int, choices=[0, 1]); p.add_argument("--steps", type=int, default=5000)
    p.add_argument("--threads", type=int, default=14); p.add_argument("--workers", type=int, default=7)
    args = p.parse_args()
    with open(args.work + "/index.json") as f: entries = [e for e in json.load(f) if e["session"] % 2 != args.hold_out]
    torch.set_num_threads(args.threads); torch.manual_seed(1); torch.set_flush_denormal(True)
    network, average = Arrival().to(memory_format=torch.channels_last), Arrival()
    average.load_state_dict(network.state_dict())
    optimizer = torch.optim.AdamW(network.parameters(), 2e-3, weight_decay=1e-3)
    schedule = torch.optim.lr_scheduler.OneCycleLR(optimizer, 3e-3, total_steps=args.steps + 1, pct_start=0.1)
    batches = iter(torch.utils.data.DataLoader(Stream(args.work, entries), 32, num_workers=args.workers, prefetch_factor=4))
    start = time.time()
    for step in range(1, args.steps + 1):
        picture, target, near = next(batches)
        found, placed = loss(network(picture.to(memory_format=torch.channels_last)), target, near)
        optimizer.zero_grad(set_to_none=True); (found + placed).backward()
        torch.nn.utils.clip_grad_norm_(network.parameters(), 5)
        optimizer.step(); schedule.step()
        keep = min(0.998, (1 + step) / (10 + step))
        with torch.no_grad():
            for a, b in zip(average.state_dict().values(), network.state_dict().values()):
                a.lerp_(b, 1 - keep) if a.dtype.is_floating_point else a.copy_(b)
        if step % 100 == 0: print(step, f"{time.time() - start:.0f}s found {found:.3f} placed {placed:.3f}", flush=True)
        if step % 1000 == 0 or step == args.steps: export(average, args.out)


if __name__ == "__main__": main()
