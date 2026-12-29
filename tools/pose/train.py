"""Train a shaft-conditioned landmark regressor. Coordinates are raw image pixels."""
import argparse
import json
from pathlib import Path

import cv2
import numpy as np
from sklearn.neural_network import MLPRegressor

rng = np.random.default_rng(42)
# Normalize by the classical shaft length. Sample a strip from before the steel
# point to past the flight root, with the centre line and six lateral offsets.
t = np.arange(-8, 72)[:, None] / 56
u = np.array([-4, -2, -1, 0, 1, 2, 4])[None, :] / 64


def sample(image, origin, axis):
    p = origin + t[..., None]*axis + u[..., None]*np.array([-axis[1], axis[0]])
    x, y = np.floor(p).astype(int).transpose(2, 0, 1)
    rgb = image[y.clip(0, len(image)-1), x.clip(0, image.shape[1]-1)].astype(float)
    # Exposure, WB and sensor noise augmentation
    rgb *= rng.uniform(.72, 1.25) * rng.uniform(.92, 1.08, 3)
    rgb += rng.normal(0, 4, rgb.shape) + rng.uniform(-12, 12)
    return rgb.clip(0, 255)


def proposal(points):
    v = points[-1] - points[0]
    start = rng.uniform(-.075, .075)
    length = rng.uniform(.83, 1.15)
    shift = np.array([-v[1], v[0]])
    origin = points[0] + start*v + rng.normal(0, .004)*shift
    axis = v*length + rng.normal(0, .008)*shift
    target = (points-origin) @ axis / (axis @ axis)
    return origin, axis, target


def synthetic(backgrounds):
    image = backgrounds[rng.integers(len(backgrounds))]
    h, w = image.shape[:2]
    base = np.array([rng.uniform(.2, .8)*w, rng.uniform(.31, .75)*h])
    axis = np.array([rng.uniform(-.55, .55), -1]) * rng.uniform(.18, .4)*h
    truth = np.array([0, rng.uniform(.09, .23), rng.uniform(.51, .73), 1])
    origin, ray, target = proposal(base + truth[:, None]*axis)
    patch = sample(image, origin, ray)
    # Render steel, ribbed metal barrel, shaft and translucent flight on actual
    # board textures. Vary width, orientation, shadow, length and colour.
    delta = origin-base + t[..., None]*ray + u[..., None]*np.array([-ray[1], ray[0]])
    along = delta @ axis / (axis @ axis)
    across = abs(delta @ np.array([-axis[1], axis[0]]) / (axis @ axis))
    part = np.searchsorted(truth, along)
    widths = np.array([0, .007, .031, .021, .088])*rng.uniform(.7, 1.4)
    colors = np.array([[0, 0, 0], [24, 21, 20], [131, 130, 126], [17, 58, 46], [16, 62, 49]])
    paint = colors[part] * rng.uniform(.45, 1.5, (5, 1))[part]
    paint += rng.normal(0, 23, (80, 1, 1)) * (part == 2)[..., None]
    alpha = np.clip((widths[part]-across)*180 + .5, 0, 1)
    alpha[part == 0] = 0
    alpha[part == 4] *= rng.uniform(.38, .92)
    return (patch + (paint-patch)*alpha[..., None]).clip(0, 255), target


def features(rgb):
    luma = rgb @ np.array([.30, .59, .11])
    green = rgb[:, 3, 1] - rgb[:, 3, 0]
    return np.column_stack((luma-128, green)).flatten()/128


def supervised(rows, copies):
    for image, points in rows:
        for _ in range(copies):
            start, ray, target = proposal(points)
            yield features(sample(image, start, ray)), target


def generated(backgrounds, count):
    for _ in range(count):
        patch, target = synthetic(backgrounds)
        yield features(patch), target


def arrays(rows):
    x, y = zip(*rows)
    return np.asarray(x, np.float32), np.asarray(y, np.float32)


def evaluate(name, rows, model, prior):
    x, y = arrays(rows)
    pred = model.predict(x)/10 + prior
    print(name, len(x), 'proposals, mean absolute error (% of shaft length)')
    for label, estimate in [('constant prior', prior), ('model', pred)]:
        print(label, np.round(100*np.abs(estimate-y).mean(axis=0), 2))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('dataset', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--holdout', help='Entire session to exclude from training, including backgrounds')
    args = parser.parse_args()
    train, test, backgrounds, sessions = [], [], [], set()
    for path in sorted(args.dataset.rglob('*.labels.json')):
        meta = json.loads(path.read_text())
        if meta.get('reviewed') is not True:
            continue
        rgb = cv2.cvtColor(cv2.imread(str(path.parent / meta['image'])), cv2.COLOR_BGR2RGB)
        held = meta['session'] == args.holdout
        if not held:
            backgrounds.append(rgb)
            sessions.add(meta['session'])
        for pts in meta['points']:
            pts = np.asarray(pts, float)
            if pts.shape != (4, 2) or not np.isfinite(pts).all() or np.linalg.norm(pts[3]-pts[0]) < 30:
                raise ValueError(f'Invalid keypoints in {path}')
            (test if held else train).append((rgb, pts))
    if not train or (args.holdout and not test):
        parser.error('Need reviewed training examples and a populated holdout if requested')
    print(len(train), 'annotated darts across', len(sessions), 'training sessions')
    x, y = arrays([*generated(backgrounds, 6000), *supervised(train, max(8, 1500//len(train)))])
    prior = y.mean(axis=0)
    model = MLPRegressor(hidden_layer_sizes=(48, 24), max_iter=160, random_state=42,
                         early_stopping=True, batch_size=128, alpha=.05)
    model.fit(x, (y-prior)*10)
    evaluate('New synthetic examples on training backgrounds', generated(backgrounds, 512), model, prior)
    if test:
        evaluate('Held-out session', supervised(test, 20), model, prior)
    else:
        print('No independent real validation session.')
    # Output-major row weights, bias last. The app performs two ReLUs then
    # an affine de-normalization. Do not export source images or session names.
    layers = [np.column_stack([w.T, b]).astype(float).round(7).tolist()
              for w, b in zip(model.coefs_, model.intercepts_)]
    args.output.write_text(json.dumps(dict(version=1, prior=prior.tolist(), layers=layers),
                                      separators=(',', ':'), allow_nan=False))


if __name__ == '__main__':
    main()
