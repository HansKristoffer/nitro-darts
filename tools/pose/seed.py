"""Extract the board from the two 2000x1390 Brio preview screenshots, in order."""
import argparse
import json
from pathlib import Path

import cv2
import numpy as np

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("destination", type=Path)
parser.add_argument("views", nargs=2)
args = parser.parse_args()
args.destination.mkdir(parents=True, exist_ok=True)
# Hand estimates on cropped previews. The two bull entries are partly obscured.
left = [[644, 332], [648, 298], [661, 185], [666, 96]]
center = [[675, 329], [680, 303], [701, 182], [719, 87]]
right = [[750, 300], [764, 256], [801, 135], [827, 49]]
for index, path in enumerate(args.views):
    image = cv2.imread(path)
    assert image.shape[:2] == (1390, 2000)
    image = image[311:1040, 21:1317].copy()
    b, g, r = image.astype(int).transpose(2, 0, 1)
    # Suppress the rendered calibration lines and score markers before sampling.
    overlay = ((g > 175) & (g-r > 70) & (b > 90)) | ((r > 215) & (g < 100) & (b < 100))
    overlay |= ((r > 210) & (g > 145) & (b < 100)) | ((r > 240) & (g > 240) & (b > 240))
    mask = cv2.dilate(overlay.astype('uint8'), np.ones((3, 3), np.uint8))
    image = cv2.inpaint(image, mask, 4, cv2.INPAINT_TELEA)
    name = f"view{index}.png"
    assert cv2.imwrite(str(args.destination / name), image)
    annotations = [left, center] if index == 0 else [right]
    (args.destination / f"view{index}.labels.json").write_text(json.dumps({
        "session": "brio-preview", "image": name, "reviewed": True,
        "approximate": True, "points": annotations
    }, indent=2))
