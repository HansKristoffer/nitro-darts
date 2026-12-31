"""Training pairs for the arrival network, from a dartscribe checkout.

  python data.py DATASET TIPS WORK

Writes WORK/views.npy (the board region of every picture) and WORK/index.json.
TIPS comes from tests/vision/real/predict.py. It is only used to skip labels
that no camera supports, such as darts that bounced out.
"""
import collections, concurrent.futures, glob, json, math, os, random, sys

import cv2
import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../tests/vision/real"))
import replay  # noqa: E402

LEFT, TOP, WIDTH, HEIGHT = 200, 0, 860, 600
SIDE = 256


def decode(job):
    path, first, names = job
    cv2.setNumThreads(1)
    views = np.lib.format.open_memmap(path, mode="r+")
    for k, name in enumerate(names):
        views[first + k] = cv2.imread(name)[TOP : TOP + HEIGHT, LEFT : LEFT + WIDTH, ::-1]


def prepare(dataset, tips, work):
    index, jobs, count = [], [], 0
    support = collections.Counter()
    for number, session in enumerate(sorted(glob.glob(dataset + "/throws/*"))):
        for visit in sorted(glob.glob(session + "/*")):
            data, name = replay.load(visit + "/data.yaml"), visit.split("throws/")[1]
            for device in range(3):
                image, mm, _ = replay.board(data["cameras"][device])
                to_image = cv2.findHomography(mm, image)[0]
                points = []
                for throw in data["dart_throws"]:
                    t = replay.truth(throw)
                    if t is None: break
                    x, y = cv2.perspectiveTransform(np.array([[[t["x"], t["y"]]]]), to_image)[0][0]
                    points.append([float(x - LEFT), float(y - TOP)])
                names = [f"{visit}/throw-{k}-device-{device}.jpg" for k in range(len(points) + 1)]
                if len(points) < max(1, len(data["dart_throws"])) or not all(map(os.path.exists, names)): continue
                for k, (x, y) in enumerate(points):
                    predicted = f"{tips}/{name.replace('/', '_')}_throw-{k + 1}-device-{device}.jpg.json"
                    if not os.path.exists(predicted): continue
                    with open(predicted) as f: boxes = json.load(f)
                    w, h = (data["cameras"][device]["resolution"][s] for s in ("width", "height"))
                    support[name, k] += any(
                        b[2] >= 0.25 and math.hypot(b[0] * w - LEFT - x, (b[1] * h - TOP - y) * 1.5) < 12 for b in boxes)
                hands = [p for p in (f"{visit}/takeout-{k}-device-{device}.jpg" for k in range(3)) if os.path.exists(p)]
                index.append({"session": number, "visit": name, "device": device, "first": count, "tips": points, "hands": len(hands)})
                jobs.append((work + "/views.npy", count, names + hands))
                count += len(names) + len(hands)
    for entry in index: entry["sound"] = [support[entry["visit"], k] > 0 for k in range(len(entry["tips"]))]
    os.makedirs(work, exist_ok=True)
    np.lib.format.open_memmap(work + "/views.npy", mode="w+", dtype=np.uint8, shape=(count, HEIGHT, WIDTH, 3)).flush()
    with concurrent.futures.ProcessPoolExecutor(16) as pool: list(pool.map(decode, jobs, chunksize=8))
    with open(work + "/index.json", "w") as f: json.dump(index, f)


class Pairs:
    """Endless random examples: real throws, pulled darts, hands and pasted clusters."""

    def __init__(self, work, entries, seed):
        self.views = np.load(work + "/views.npy", mmap_mode="r")
        self.random, self.noise = random.Random(seed), np.random.default_rng(seed)
        self.throws = [(e, k) for e in entries for k in range(len(e["tips"])) if e["sound"][k]]
        self.mates = collections.defaultdict(list)
        for e in entries: self.mates[e["session"], e["device"]].append(e)

    def view(self, entry, k):
        return np.asarray(self.views[entry["first"] + k])

    def cut(self, entry, k):
        """Soft mask of the dart that arrived with throw k + 1."""
        change = cv2.absdiff(self.view(entry, k + 1), self.view(entry, k)).max(2)
        mask = cv2.morphologyEx((cv2.blur(change, (3, 3)) > 16).astype(np.uint8), cv2.MORPH_CLOSE, np.ones((7, 7), np.uint8))
        count, parts, stats, _ = cv2.connectedComponentsWithStats(mask)
        if count < 2: return None
        best = 1 + int(stats[1:, 4].argmax())
        x, y, w, h, area = stats[best]
        tx, ty = entry["tips"][k]
        if not (500 < area < 40000 and x - 12 < tx < x + w + 12 and y - 12 < ty < y + h + 25): return None
        return cv2.GaussianBlur((parts == best).astype(np.float32), (3, 3), 0)[..., None]

    def cluster(self, entry, k):
        """Paste one or two darts from other visits next to this one.

        The cameras never moved within a session, so a real dart fits anywhere
        in it. A tip lower in the picture is nearer and covers those behind."""
        tx, ty = entry["tips"][k]
        own = self.cut(entry, k)
        if own is None: return None
        others = []
        for _ in range(1 if self.random.random() < 0.65 else 2):
            for _ in range(14):
                mate = self.random.choice(self.mates[entry["session"], entry["device"]])
                j = self.random.randrange(len(mate["tips"]))
                x, y = mate["tips"][j]
                if mate is not entry and mate["sound"][j] and abs(x - tx) < 60 and -90 < y - ty < 140:
                    mask = self.cut(mate, j)
                    if mask is not None: others.append((y, mask, self.view(mate, j + 1).astype(np.float32)))
                    break
        if not others: return None
        others.sort(key=lambda o: o[0])
        before = after = self.view(entry, k).astype(np.float32)
        for _, mask, dart in others: before = before * (1 - mask) + dart * mask
        own = (ty, own, self.view(entry, k + 1).astype(np.float32))
        for _, mask, dart in sorted(others + [own], key=lambda o: o[0]): after = after * (1 - mask) + dart * mask
        return after.astype(np.uint8), before.astype(np.uint8), [entry["tips"][k]]

    def pair(self):
        r = self.random
        while True:
            entry, k = r.choice(self.throws)
            tips, kind = entry["tips"], r.random()
            if kind < 0.34: return self.view(entry, k + 1), self.view(entry, k), [tips[k]], tips[k]
            if kind < 0.43 and all(entry["sound"][: k + 1]):
                return self.view(entry, k + 1), self.view(entry, 0), tips[: k + 1], tips[r.randrange(k + 1)]
            if 0.43 <= kind < 0.49: return self.view(entry, k), self.view(entry, k + 1), [], tips[k]
            if 0.49 <= kind < 0.51: return self.view(entry, k + 1), self.view(entry, k + 1), [], tips[k]
            if 0.51 <= kind < 0.58 and entry["hands"]:
                hand = len(tips) + 1 + r.randrange(entry["hands"])
                return self.view(entry, hand), self.view(entry, len(tips)), [], tips[k]
            if 0.58 <= kind < 0.64 and k == 0:
                mate = r.choice(self.mates[entry["session"], entry["device"]])
                return self.view(entry, 1), self.view(mate, 0), [tips[0]], tips[0]
            if kind >= 0.64:
                made = self.cluster(entry, k)
                if made: return (*made, tips[k])

    def light(self):
        r, g = self.random, self.noise
        gain, offset = np.exp(g.normal(0, 0.22) + g.normal(0, 0.07, 3)), g.normal(0, 10)
        curve = (255 * np.power(np.arange(256) / 255, math.exp(r.gauss(0, 0.2)))).astype(np.float32)

        def apply(picture):
            own = (gain * np.exp(g.normal(0, 0.03) + g.normal(0, 0.01, 3))).astype(np.float32)
            return curve[np.clip(picture * own + np.float32(offset + g.normal(0, 2)), 0, 255).astype(np.uint8)]
        return apply

    def example(self):
        r, g = self.random, self.noise
        after, before, tips, center = self.pair()
        scale, aspect = math.exp(r.uniform(math.log(0.7), math.log(1.45))), math.exp(r.uniform(-0.2, 0.2))
        a, flip = math.radians(r.gauss(0, 11)), r.choice((-1, 1))
        turn = np.array([[math.cos(a), -math.sin(a)], [math.sin(a), math.cos(a)]])
        warp = turn @ np.array([[flip * scale, r.uniform(-0.15, 0.15)], [0, scale * aspect]])
        warp = np.c_[warp, np.array([r.uniform(24, SIDE - 24), r.uniform(60, SIDE - 16)]) - warp @ np.array(center)]
        nudged = warp.copy()
        nudged[:, 2] += [r.gauss(0, 0.5), r.gauss(0, 0.5)]
        light = self.light()
        after = light(cv2.warpAffine(after, warp, (SIDE, SIDE)).astype(np.float32))
        before = light(cv2.warpAffine(before, nudged, (SIDE, SIDE)).astype(np.float32))
        if r.random() < 0.3:
            size = r.choice((3, 3, 5))
            after, before = cv2.GaussianBlur(after, (size, size), 0), cv2.GaussianBlur(before, (size, size), 0)
        if r.random() < 0.5:
            level = r.uniform(1, 6)
            after, before = (p + level * g.standard_normal(p.shape, np.float32) for p in (after, before))
        if r.random() < 0.15:
            keep = r.random()
            after, before = (p * keep + p.mean(2, keepdims=True) * (1 - keep) for p in (after, before))
        picture = np.concatenate([after, before], 2).clip(0, 255).astype(np.float32) / 255 - 0.5

        cells = SIDE // 4
        target, near = np.zeros((3, cells, cells), np.float32), np.zeros((cells, cells), np.float32)
        yy, xx = np.mgrid[:cells, :cells]
        for tip in tips:
            x, y = (warp[:, :2] @ np.array(tip) + warp[:, 2]) / 4 - 0.5
            if not (-1 < x < cells and -1 < y < cells): continue
            target[0] = np.maximum(target[0], np.exp(-((xx - x) ** 2 + (yy - y) ** 2) / (2 * 1.2**2)))
            close = (np.abs(xx - x) < 2) & (np.abs(yy - y) < 2)
            target[1][close], target[2][close], near[close] = (x - xx)[close], (y - yy)[close], 1
            column, row = round(x), round(y)
            if 0 <= column < cells and 0 <= row < cells: target[0][row, column] = 1
        return picture.transpose(2, 0, 1), target, near


if __name__ == "__main__": prepare(*sys.argv[1:4])
