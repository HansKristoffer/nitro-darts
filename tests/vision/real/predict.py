"""Run the bundled CoreML tip network on Linux and cache its raw boxes.

  predict.py DATASET TIPS [--jobs N]

Interprets the compiled MIL program and its weights with PyTorch, so a replay
sees the network that ships in the app. replay.py applies the thresholds.
Images that already have a result are skipped; rerun to resume.
"""
import argparse, glob, json, os, re, struct
from multiprocessing import get_context
import cv2, numpy as np, torch, torch.nn.functional as F

MODEL = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                     "../../../Modules/DartCamera/Resources/DartTipDetector.mlmodelc/model0")
TYPES = {"fp16": np.float16, "fp32": np.float32, "int32": np.int32, "uint64": np.uint64}


def literal(text):
    text = text.strip()
    if text in ("true", "false"): return text == "true"
    if text.startswith('"'): return text.strip('"')
    return float.fromhex(text) if any(c in text for c in "xp.") else int(text)


class Network:
    def __init__(self, path=MODEL):
        with open(path + "/weights/weight.bin", "rb") as f: blob = f.read()
        self.constants, self.ops = {}, []
        with open(path + "/model.mil") as f: lines = [line.strip() for line in f]
        for line in lines:
            if not line.startswith("tensor<"): continue
            left, right = line.split(" = ", 1)
            op = re.match(r"([a-z_0-9]+)\(", right)
            outputs = re.findall(r"tensor<(\w+), \[([^\]]*)\]> (\w+)", left)
            if op[1] == "const":
                kind, shape, name = outputs[0]
                self.constants[name] = self.constant(right, kind, [int(n) for n in shape.split(",") if n.strip()], blob)
            else:
                pairs = re.findall(r"(\w+) = (\([^)]*\)|\w+)", right[op.end():right.rindex(")[name")])
                args = {k: [n.strip() for n in v[1:-1].split(",")] if v[0] == "(" else v for k, v in pairs}
                self.ops.append((op[1], args, [o[2] for o in outputs]))

    @staticmethod
    def constant(right, kind, shape, blob):
        stored = re.search(r"offset = tensor<uint64, \[\]>\((\d+)\)", right)
        if stored:
            magic, _, _, start = struct.unpack("<IIQQ", blob[int(stored[1]):int(stored[1]) + 24])
            assert magic == 0xDEADBEEF
            values = np.frombuffer(blob, TYPES[kind], int(np.prod(shape)), start)
            return torch.from_numpy(values.reshape(shape).astype(np.float32))
        text = re.search(r"val = tensor<\w+, \[[^\]]*\]>\((.*)\)\];$", right)[1]
        if not text.startswith("["): return literal(text)
        values = [literal(v) for v in text.strip("[]").split(",")]
        return torch.tensor(values).reshape(shape) if kind.startswith("fp") else values

    @torch.inference_mode()
    def __call__(self, image):
        """Returns [anchors, 5]: centre x, centre y, width, height, confidence."""
        values = {**self.constants, "image": image}
        for op, args, names in self.ops:
            def arg(key): return values[args[key]]
            if op == "conv":
                pad = arg("pad") if arg("pad_type") == "custom" else [0] * 4
                out = F.conv2d(arg("x"), arg("weight"), arg("bias") if "bias" in args else None, arg("strides"), (pad[0], pad[2]),
                               arg("dilations"), arg("groups"))
            elif op == "silu": out = F.silu(arg("x"))
            elif op == "sigmoid": out = arg("x").sigmoid()
            elif op == "concat": out = torch.cat([values[n] for n in args["values"]], arg("axis"))
            elif op == "add": out = arg("x") + arg("y")
            elif op == "sub": out = arg("x") - arg("y")
            elif op == "mul": out = arg("x") * arg("y")
            elif op == "reshape": out = arg("x").reshape(arg("shape"))
            elif op == "transpose": out = arg("x").permute(arg("perm"))
            elif op == "max_pool": out = F.max_pool2d(arg("x"), arg("kernel_sizes"), arg("strides"), arg("pad")[0])
            elif op == "upsample_nearest_neighbor":
                out = F.interpolate(arg("x"), scale_factor=int(arg("scale_factor_height")), mode="nearest")
            elif op == "softmax": out = arg("x").softmax(arg("axis"))
            elif op == "matmul":
                out = (arg("x").mT if arg("transpose_x") else arg("x")) @ (arg("y").mT if arg("transpose_y") else arg("y"))
            elif op == "cast": out = arg("x")
            elif op == "split":
                values.update(zip(names, torch.split(arg("x"), arg("split_sizes"), arg("axis"))))
                continue
            # The rest only pads the single class to 80 for CoreML's suppression stage.
            elif op == "slice_by_index": return arg("x")[0].T
            else: raise NotImplementedError(op)
            values[names[0]] = out


def target(tips, path): return f"{tips}/{path.split('throws/')[1].replace('/', '_')}.json"


def start():
    global network
    torch.set_num_threads(2)
    network = Network()


def predict(job):
    path, out = job
    image = cv2.imread(path)
    h, w = image.shape[:2]
    scale = 960 / max(h, w)
    nw, nh = round(w * scale), round(h * scale)
    left, top = (960 - nw) // 2, (960 - nh) // 2
    canvas = np.zeros((960, 960, 3), np.uint8)
    canvas[top:top + nh, left:left + nw] = cv2.resize(image, (nw, nh), interpolation=cv2.INTER_AREA)
    boxes = network(torch.from_numpy(canvas[:, :, ::-1].copy()).permute(2, 0, 1)[None].float())
    boxes = boxes[boxes[:, 4] > 0.04].tolist()
    with open(out + ".part", "w") as f:
        json.dump([[(x - left) / scale / w, (y - top) / scale / h, c, bw / scale / w, bh / scale / h]
                   for x, y, bw, bh, c in boxes], f)
    os.rename(out + ".part", out)


def main():
    p = argparse.ArgumentParser()
    p.add_argument("dataset"); p.add_argument("tips"); p.add_argument("--jobs", type=int, default=8)
    args = p.parse_args()
    os.makedirs(args.tips, exist_ok=True)
    paths = glob.glob(args.dataset + "/throws/*/*/*-device-[012].jpg")
    jobs = [(path, target(args.tips, path)) for path in sorted(paths) if not os.path.exists(target(args.tips, path))]
    with get_context("spawn").Pool(args.jobs, start) as pool:
        for i, _ in enumerate(pool.imap_unordered(predict, jobs, chunksize=4), 1):
            if i % 500 == 0: print(i, "/", len(jobs), flush=True)


if __name__ == "__main__": main()
