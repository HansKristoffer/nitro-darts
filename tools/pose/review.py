"""Generate a numbered landmark preview, or approve four verified pixel positions."""
import argparse
import json
from pathlib import Path

import cv2
import numpy as np

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("label", type=Path)
parser.add_argument("--points", type=float, nargs=8, metavar="XY",
                    help="x y for entry, barrel start, shaft start and flight root")
parser.add_argument("--approve", action="store_true", help="Mark the displayed/corrected positions as reviewed")
args = parser.parse_args()
meta = json.loads(args.label.read_text())
image = cv2.imread(str(args.label.parent / meta["image"]))
if image is None:
    parser.error("Cannot open source frame")
if args.points:
    meta["points"] = [np.array(args.points).reshape(4, 2).tolist()]
    meta["reviewed"] = False
if not meta["points"] and args.approve:
    parser.error("Supply four visible landmarks before approval")
for dart in meta["points"]:
    pts = np.array(dart, dtype=float)
    if pts.shape != (4, 2) or not np.isfinite(pts).all() or (pts < 0).any() or (pts >= image.shape[1::-1]).any():
        parser.error("Expected four points within the image")
    axis = pts[-1]-pts[0]
    if np.linalg.norm(axis) < 30 or not (np.diff(pts @ axis) > 0).all():
        parser.error("Check the point order from entry to flight")
    for n, (x, y) in enumerate(pts.round().astype(int), 1):
        cv2.circle(image, (x, y), 5, (0, 170, 255), 2)
        cv2.putText(image, str(n), (x+9, y), cv2.FONT_HERSHEY_SIMPLEX, .6, (0, 170, 255), 2)
output = args.label.with_suffix(".preview.png")
if not cv2.imwrite(str(output), image):
    raise OSError(output)
if args.approve:
    meta["reviewed"] = True
if args.points or args.approve:
    args.label.write_text(json.dumps(meta, indent=2, allow_nan=False))
print(output, "reviewed" if meta["reviewed"] else "needs review")
