"""Replay the dartscribe webcam sessions through the Swift engine and score it.

  replay.py DATASET TIPS BINARY [--sessions a,b] [--no-ml] [--visits N] [--json OUT]

DATASET is a checkout of huggingface.co/datasets/geforcefan/dartscribe. TIPS
holds one JSON list of raw [normX, normY, confidence, width, height] boxes per
image, from predict.py.
Each camera in a session plays as one continuous game: calibration comes from
the first visit only, and the engine finds the empty board itself, as on the iPad.
"""
import argparse, collections, concurrent.futures, glob, json, math, os, subprocess
import cv2, numpy as np, yaml

ORDER = [20, 1, 18, 4, 13, 6, 10, 15, 2, 17, 3, 19, 7, 16, 8, 11, 14, 9, 12, 5]
RADII = {"DoubleOuter": 170, "DoubleInner": 160, "TrebleOuter": 107, "TrebleInner": 97}


def load(path):
    with open(path) as f:
        return yaml.load(f, Loader=yaml.CSafeLoader)


def board(camera):
    """Image/board point pairs and the four calibration taps, in tap order."""
    w, h = camera["resolution"]["width"], camera["resolution"]["height"]
    bull = camera["board_points"]["bull"]
    image, mm, taps = [(bull["x"], bull["y"])], [(0.0, 0.0)], {}
    for c in camera["board_points"]["crossings"]:
        first = int(c["radial_wire"].removeprefix("Between").split("And")[0])
        angle, r = math.radians(ORDER.index(first) * 18 + 9), RADII[c["ring_wire"]]
        x, y = c["position"]["x"], c["position"]["y"]
        image.append((x, y))
        mm.append((r * math.sin(angle), -r * math.cos(angle)))
        if c["ring_wire"] == "DoubleOuter":
            taps[first] = [x / w, y / h]
    return np.array(image), np.array(mm), [taps[k] for k in (5, 13, 17, 8)]


def bed(x, y):
    """Label under this dataset's ring sizes. Its beds are 10 mm, wire included."""
    r = math.hypot(x, y)
    if r <= 7: return "DBULL"
    if r <= 17: return "BULL"
    if r > 170: return "MISS"
    number = ORDER[int(((math.degrees(math.atan2(x, -y)) + 369) % 360) // 18)]
    return ("T" if 97 <= r <= 107 else "D" if r >= 160 else "S") + str(number)


def truth(throw):
    hit = throw.get("hit")
    if not hit or not hit.get("board_position"): return None
    x, y = hit["board_position"]["x"] * 170, -hit["board_position"]["y"] * 170
    if hit["segment"] == 25: label = "DBULL" if hit["multiplier"] == 2 else "BULL"
    else: label = ["MISS", "S", "D", "T"][hit["multiplier"]] + (str(hit["segment"]) if hit["multiplier"] else "")
    return {"label": label, "x": x, "y": y}


def suppress(boxes, iou, confidence=0.25):
    """The non-maximum suppression CoreML applies after the network."""
    kept = []
    for box in sorted(boxes, key=lambda b: -b[2]):
        if box[2] < confidence: break
        def overlap(o):
            w = min(box[0] + box[3] / 2, o[0] + o[3] / 2) - max(box[0] - box[3] / 2, o[0] - o[3] / 2)
            h = min(box[1] + box[4] / 2, o[1] + o[4] / 2) - max(box[1] - box[4] / 2, o[1] - o[4] / 2)
            return max(0, w) * max(0, h) / (box[3] * box[4] + o[3] * o[4] - max(0, w) * max(0, h))
        if all(overlap(o) < iou for o in kept): kept.append(box)
    return [b[:3] for b in kept]


def play(job):
    visits, device, args = job
    options = ["--pose", args.pose] + (["--no-ml"] if args.no_ml else [])
    if args.arrival:
        # Weights trained without this half of the sessions, when the path has a {fold}.
        names = sorted(os.listdir(args.dataset + "/throws"))
        fold = names.index(visits[0].split("throws/")[1].split("/")[0]) % 2
        options += ["--arrival", args.arrival.replace("{fold}", str(fold))]
    process = subprocess.Popen([args.binary] + options,
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               env={**os.environ, "MALLOC_MMAP_THRESHOLD_": "1073741824", "MALLOC_TRIM_THRESHOLD_": "4294967296"})

    def send(op, data=b"", **fields):
        process.stdin.write(json.dumps({"op": op, **fields}).encode() + b"\n" + data)
        process.stdin.flush()

    def show(folder, name, hold=2.5, anchors=None):
        path = f"{folder}/{name}-device-{device}.jpg"
        image = cv2.imread(path)
        with open(f"{args.tips}/{path.split('throws/')[1].replace('/', '_')}.json") as f: tips = suppress(json.load(f), args.iou)
        h, w = image.shape[:2]
        extra = {"anchors": anchors} if anchors else {}
        send("frame", cv2.cvtColor(image, cv2.COLOR_BGR2BGRA).tobytes(),
             width=w, height=h, name=name, tips=tips, hold=hold, **extra)
        events = []
        while True:
            line = process.stdout.readline()
            if not line: raise RuntimeError(f"Engine exited on {path}")
            events.append(json.loads(line))
            if events[-1]["event"] == "settled": return events

    results = []
    for index, folder in enumerate(visits):
        data = load(folder + "/data.yaml")
        image, mm, taps = board(data["cameras"][device])
        to_mm = cv2.findHomography(image, mm)[0]
        w, h = data["cameras"][device]["resolution"]["width"], data["cameras"][device]["resolution"]["height"]
        fresh = index == 0 or args.fresh
        if fresh: send("start")
        else: send("next_player")
        before = []
        if args.fresh:
            # Set up with the darts still in, then hands pulling them.
            names = [f"throw-{data['dart_throws'][-1]['throw_number']}", "takeout-0", "takeout-1", "takeout-2"]
            for name in names:
                if os.path.exists(f"{folder}/{name}-device-{device}.jpg"):
                    before.append((name, show(folder, name, 2.5, taps if not before else None)))
        log = [("throw-0", show(folder, "throw-0", anchors=taps if fresh and not before else None))]
        for throw in data["dart_throws"]:
            log.append((f"throw-{throw['throw_number']}", show(folder, f"throw-{throw['throw_number']}")))
        for name in ("takeout-0", "takeout-1", "takeout-2"):
            if os.path.exists(f"{folder}/{name}-device-{device}.jpg"): log.append((name, show(folder, name, 0.6)))
        log.append(("empty", show(folder, "throw-0")))
        hits = []
        for stage, events in log:
            for e in events:
                if e["event"] != "hit": continue
                x, y = cv2.perspectiveTransform(np.array([[[e["nx"] * w, e["ny"] * h]]]), to_mm)[0][0]
                hits.append({**e, "stage": stage, "px": float(x), "py": float(y)})
        armed = next((s for s, v in before + log for e in v if e["event"] == "armed"), None)
        results.append({"armed": armed, "visit": folder.split("throws/")[1], "device": device, "index": index, "hits": hits,
                        "truth": [{**(truth(t) or {"label": None}), "stage": f"throw-{t['throw_number']}"} for t in data["dart_throws"]],
                        "cleared": any(e["event"] == "clear" for s, v in log if s.startswith(("take", "empty")) for e in v),
                        "states": {s: v[-1] for s, v in log}, "early": sum(e["event"] == "clear" for s, v in log if s.startswith("throw") and s != "throw-0" for e in v),
                        "realigned": sum(e["event"] == "realign" for _, v in log for e in v)})
    process.stdin.close()
    process.wait()
    return results


def grade(results, errors=None):
    """Assign each expected dart one outcome, then count extra scores.

    `errors` lists dataset labels that were checked by eye: no camera shows a
    dart at the labelled spot, or the visit starts with darts in the board."""
    errors = errors or {"darts": [], "visits": []}
    total, rows = collections.Counter(), []
    for r in results:
        if r["visit"] in errors["visits"]: continue
        used, count = set(), 0
        for t in r["truth"]:
            if t["label"] is None: continue
            if f"{r['visit']}#{t['stage'][-1]}" in errors["darts"]:
                used.update([i for i, h in enumerate(r["hits"]) if h["stage"] == t["stage"]][:1])
                continue
            count += 1
            total["darts"] += 1
            mine = [i for i, h in enumerate(r["hits"]) if i not in used and h["stage"] == t["stage"]]
            mine.sort(key=lambda i: math.hypot(r["hits"][i]["px"] - t["x"], r["hits"][i]["py"] - t["y"]))
            if not mine:
                outcome, error, got = "missed", None, None
            else:
                used.add(mine[0]); hit = r["hits"][mine[0]]
                error = math.hypot(hit["px"] - t["x"], hit["py"] - t["y"]); got = bed(hit["px"], hit["py"])
                outcome = "correct" if got == t["label"] else "wrong"
            total[outcome] += 1
            rows.append({"visit": r["visit"], "device": r["device"], "index": r["index"], "stage": t["stage"], "want": t["label"], "got": got,
                         "error": error, "outcome": outcome, "reason": r["states"][t["stage"]]["reason"],
                         "state": r["states"][t["stage"]]["state"], "diff": r["states"][t["stage"]]["diff"]})
        # Pulling a dart can uncover one that was hidden. Scoring it then is the
        # pull-to-reveal feature working, not an extra dart.
        hidden = [t for t in r["truth"] if t["label"] and not any(h["stage"] == t["stage"] for h in r["hits"])]
        for i, h in enumerate(r["hits"]):
            late = [t for t in hidden if i not in used and math.hypot(h["px"] - t["x"], h["py"] - t["y"]) < 8 and h["stage"] != t["stage"]]
            if late:
                used.add(i); hidden.remove(late[0]); total["recovered"] += 1
        total["extra"] += len(r["hits"]) - len(used)
        total["visits"] += 1
        total["early"] += r["early"]
        total["perfect"] += all(x["outcome"] == "correct" for x in rows[len(rows) - count:]) and len(r["hits"]) == len(used)
        total["stuck"] += bool(r["hits"]) and not r["cleared"]
    return total, rows


def main():
    p = argparse.ArgumentParser()
    p.add_argument("dataset"); p.add_argument("tips"); p.add_argument("binary")
    p.add_argument("--pose", default="Modules/DartCamera/Resources/BrioPose.json")
    p.add_argument("--arrival", help="arrival network weights; {fold} picks the copy that never saw a session")
    p.add_argument("--sessions"); p.add_argument("--visits", type=int, default=12); p.add_argument("--json")
    p.add_argument("--no-ml", action="store_true"); p.add_argument("--jobs", type=int, default=16)
    p.add_argument("--iou", type=float, default=0.7)
    p.add_argument("--split", choices=["tune", "test"], help="alternate sessions; keep test out of any tuning")
    p.add_argument("--cases", help="reuse this frozen list of visits, or write it if missing")
    p.add_argument("--fresh", action="store_true", help="set the camera up again before every visit, with its darts still in the board")
    args = p.parse_args()
    jobs = []
    sessions = sorted(glob.glob(args.dataset + "/throws/*"))
    if args.split: sessions = sessions[args.split == "test"::2]
    if args.cases and os.path.exists(args.cases):
        with open(args.cases) as f: jobs = [(v, d, args) for v, d in json.load(f) if any(v[0].startswith(s) for s in sessions)]
        sessions = []
    for session in sessions:
        if args.sessions and os.path.basename(session)[:8] not in args.sessions.split(","): continue
        for device in range(3):
            def ready(v):
                names = ["throw-0"] + [f"throw-{t['throw_number']}" for t in load(v + "/data.yaml")["dart_throws"]]
                key = v.split("throws/")[1].replace("/", "_")
                names += [n for n in ("takeout-0", "takeout-1", "takeout-2") if os.path.exists(f"{v}/{n}-device-{device}.jpg")]
                return len(names) > 1 and all(os.path.exists(f"{args.tips}/{key}_{n}-device-{device}.jpg.json") for n in names)
            visits = [v for v in sorted(glob.glob(session + "/*")) if ready(v)][:args.visits]
            if visits: jobs.append((visits, device, args))
    if args.cases and not os.path.exists(args.cases):
        with open(args.cases, "w") as f: json.dump([(v, d) for v, d, _ in jobs], f)
    jobs.sort(key=lambda j: -len(j[0]))
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool: results = [r for s in pool.map(play, jobs) for r in s]
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "label-errors.json")) as f: mistakes = json.load(f)
    raw = grade(results)[0]
    total, rows = grade(results, mistakes)
    errors = sorted(r["error"] for r in rows if r["error"] is not None)
    slow = sorted(s["ms"] for r in results for s in r["states"].values())
    delays = sorted(h["delay"] for r in results for h in r["hits"] if h["stage"].startswith("throw"))
    n = total["darts"]
    faults = lambda t: 100 * (t["wrong"] + t["missed"] + t["extra"]) / t["darts"]
    print(f"errors {faults(total):.2f}% of darts ({faults(raw):.2f}% before removing dataset label errors)")
    print(" ".join(f"{k} {total[k]} ({100 * total[k] / n:.1f}%)" for k in ("correct", "wrong", "missed", "recovered", "extra")), f"of {n} darts")
    print(f"perfect visits {total['perfect']}/{total['visits']}, never cleared {total['stuck']}, cleared early {total['early']}, "
          f"tip error median {errors[len(errors) // 2]:.2f} p90 {errors[len(errors) * 9 // 10]:.2f} mm, "
          f"score shown after median {delays[len(delays) // 2]:.2f} p95 {delays[len(delays) * 95 // 100]:.2f} s, slowest frame median {slow[len(slow) // 2]:.1f} p95 {slow[len(slow) * 95 // 100]:.1f} ms")
    print("empty board found on", dict(collections.Counter(r["armed"] for r in results if args.fresh or r["index"] == 0)))
    if args.json:
        with open(args.json, "w") as f: json.dump({"rows": rows, "results": results}, f)


if __name__ == "__main__": main()
