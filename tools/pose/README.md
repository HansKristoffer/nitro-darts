# NitroDarts Brio landmark model

The iOS camera selects the bundled BrioPose model when the camera name contains “Brio”. The existing detector proposes a shaft. A small neural network samples an oriented image strip and predicts four distances along that shaft. The points represent board entry, start of the barrel, start of the shaft and flight root. Distances are converted back to raw image pixels. Green circles show the last three landmarks. The red dot remains the scored tip.

The pose can veto a tip prediction behind the barrel. It cannot create a score on its own. Missing models, invalid landmark order, cropped landmarks or absent shaft proposals fall back to the original pipeline. The existing CoreML tip network remains unchanged.

## Initial training

The seed used two 2000×1390 screenshots of the same Brio setup, with three approximate hand annotations total. The preview overlays obscure some pixels, particularly the bull contacts. The extraction script removes most colored overlay pixels and crops the camera viewport. The original screenshots are not included in the repository.

From the repository root, with Python 3.11 and uv installed, run the following commands. Supply the screenshot with the obscured dart first and the screenshot with the moved dart second.

```sh
uv venv --python 3.11 /tmp/darts-pose
uv pip install --python /tmp/darts-pose/bin/python -r tools/pose/requirements.txt
PY=/tmp/darts-pose/bin/python
"$PY" tools/pose/seed.py /tmp/darts-seed IMG_0046.PNG IMG_0047.PNG
OPENBLAS_NUM_THREADS=2 "$PY" tools/pose/train.py /tmp/darts-seed /tmp/BrioPose.json
```

The initial fit used 6,000 generated strips on those backgrounds and 1,500 augmented proposals from the three annotations. The input is an 80×7 luminance strip plus 80 center-line green-minus-red values. Two hidden layers with 48 and 24 units run in Swift. The trainer exports their weights and the four training means.

| Mean absolute error as % of proposed shaft length | Entry | Barrel | Shaft | Flight root |
| --- | ---: | ---: | ---: | ---: |
| Fixed mean position | 3.87 | 5.26 | 8.03 | 9.35 |
| Trained model | 2.06 | 2.04 | 1.63 | 5.10 |

These are 512 new synthetic proposals on the training backgrounds. A separate diagnostic fit excluded the second screenshot. Across 20 perturbed proposals of its single newly visible dart, entry error was 2.96% versus 3.68% for fixed mean position. Both views share the same scene. Neither test establishes real-game accuracy. The native Swift reader also returned four ordered landmarks for all three hand-supplied seed axes.

## Collect and review a new session

1. Enable **Camera → Collect Training Examples** on iPad. This defaults off on each app launch. It operates independently of Photos and stores images locally. The app enables iOS document sharing so its Documents directory is available in Files.
2. Play normally and correct any errors. Each accepted detection writes full-resolution before and after PNGs, up to eight sampled motion previews in PGM format, and a label file under **On My iPad → NitroDarts → Training**. Each app camera instance gets a session folder. The label file records the camera, frame size, settings, calibration, prediction, optional estimated landmarks and subsequent corrections by detection ID. It omits player names. The collector skips examples if two writes are pending or the folder would exceed 512 MiB. Move completed sessions out of Training to free space.
3. Copy the folders to a private dataset directory. Review each example using the commands below. A corrected score describes a scoring bed, so it cannot certify exact keypoints. The trainer skips unreviewed examples. Skip examples with invisible landmarks. Keep a whole separate session for evaluation.

```sh
LABEL=/path/to/session/dart-1/throw.labels.json
"$PY" tools/pose/review.py "$LABEL"
# Replace these illustrative coordinates with the four observed x,y pairs.
"$PY" tools/pose/review.py "$LABEL" --points 750 300 764 256 801 135 827 49
# Inspect the numbered preview before approval.
"$PY" tools/pose/review.py "$LABEL" --approve
"$PY" tools/pose/train.py /path/to/dataset /tmp/BrioPose.json --holdout SESSION_FOLDER_NAME
```

The trainer uses approved after-images and landmarks. Before-images and motion previews are supporting evidence for review. Training is offline. Compare a candidate with the same held-out sessions before replacing `Modules/DartCamera/Resources/BrioPose.json`. Run both vision replay modes, rebuild the iOS app, and verify on the mounted Brio.

## Temporal behavior

While auto-detection is armed, the camera retains two seconds of sampled board luminance, capped at 64 frames, plus short-lived full-resolution views of quiet intervals between impacts. It never keeps a queue of camera pixel buffers. The detector checks the oldest interrupted view first, requires its changed shaft pixels to persist across recent frames and then scores the remaining change. It discards stale evidence on a camera, calibration or visit reset. Fully simultaneous arrivals and darts occluded throughout the entire buffer may still need manual correction.
