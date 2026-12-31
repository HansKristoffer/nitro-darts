"""Average the 20 board numbers from the dartscribe webcams into DartNumbers.bin.

  board_numbers.py DATASET OUT [--half 0|1]

--half leaves out every other session, so the rest can judge the result.
Each number is 24 columns by 16 rows of grey, 0.6 degrees by 1.5 mm a cell,
outermost row first. DartNumberRing.swift reads them.
"""
import argparse, glob, os, sys
import cv2, numpy as np
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../tests/vision/real"))
from replay import board, load

COLUMNS, ROWS, SHIFT_X, SHIFT_Y = 24, 16, 5, 6


def patches(image, to_image):
    """The surroundings of each number, seen straight on."""
    wide, tall = COLUMNS + 2 * SHIFT_X, ROWS + 2 * SHIFT_Y
    r = 222 + (SHIFT_Y - np.arange(tall) - .5) * 1.5
    for place in range(20):
        a = np.radians(place * 18 + (np.arange(wide) - wide / 2 + .5) * .6)
        mm = np.stack([r[:, None] * np.sin(a), -r[:, None] * np.cos(a)], -1)
        at = cv2.perspectiveTransform(mm.reshape(1, -1, 2), to_image).reshape(tall, wide, 2).astype(np.float32)
        yield cv2.remap(image, at[..., 0], at[..., 1], cv2.INTER_LINEAR).astype(np.float32)


def normal(p):
    return (p - p.mean()) / (p.std() + 3)


p = argparse.ArgumentParser()
p.add_argument("dataset")
p.add_argument("out")
p.add_argument("--half", type=int)
args = p.parse_args()
sessions = sorted(glob.glob(args.dataset + "/throws/*"))
if args.half is not None: sessions = sessions[args.half::2]
seen = [[] for _ in range(20)]
for session in sessions:
    visit = sorted(glob.glob(session + "/*"))[0]
    cameras = load(visit + "/data.yaml")["cameras"]
    for device in range(3):
        image, mm, _ = board(cameras[device])
        grey = cv2.imread(f"{visit}/throw-0-device-{device}.jpg", cv2.IMREAD_GRAYSCALE)
        for number, patch in zip(seen, patches(grey, cv2.findHomography(mm, image)[0])): number.append(patch)
out = []
for views in seen:
    mean = np.mean([normal(v[SHIFT_Y:-SHIFT_Y, SHIFT_X:-SHIFT_X]) for v in views], 0)
    for _ in range(4):  # line the views up, then average again
        lined = []
        for v in views:
            _, _, _, (x, y) = cv2.minMaxLoc(cv2.matchTemplate(v, mean.astype(np.float32), cv2.TM_CCOEFF_NORMED))
            lined.append(normal(v[y:y + ROWS, x:x + COLUMNS]))
        mean = np.mean(lined, 0)
    out.append(np.clip(mean * 50 + 100, 0, 255).round().astype(np.uint8))
np.array(out).tofile(args.out)
