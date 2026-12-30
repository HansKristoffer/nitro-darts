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

1. Enable **Camera → Collect Training Data** on iPad. It defaults off until first enabled and remembers your choice across launches. It operates independently of Photos and stores images locally. The app enables iOS document sharing so its Documents directory is available in Files.
2. Play normally and correct any errors. Each accepted detection writes full-resolution before and after PNGs, up to eight sampled motion previews in PGM format, and a label file under **On My iPad → NitroDarts → Training**. Each app camera instance gets a session folder. The label file records the camera, frame size, settings, calibration, prediction, optional estimated landmarks and subsequent corrections by detection ID. It omits player names. The collector also records continuous camera video and a timestamped event log, including missed throws, rejected changes, removals, paused scoring and uncalibrated periods. Video uses the delivered sensor resolution and timestamps, no overlays or audio. Successful throws still keep lossless full-resolution PNGs. There is no 512 MiB folder cap; recording uses available storage while reserving 2 GiB for the device. Existing sessions are never automatically deleted. Queue overload and skipped images are logged, and a storage pause is reported.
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

When collection is enabled, **Capture Empty Board** also preserves the state just before replacing an existing reference. An `issue-…` folder contains the previous empty board, the last accepted frame, the current frame and `diagnostic.json` with calibration, detector state and visible tracks. These captures help investigate missed darts and visits stuck waiting for removal. They share the collector's bounded image queue and disk-space reserve, remain local, and are not landmark-training labels. The initial reference capture creates no diagnostic. Keep the board physically empty when capturing its replacement; saving diagnostics does not verify that it is empty.

For a comparison against the currently bundled weights, preserve a baseline copy outside the checkout and pass it to the trainer:

```sh
"$PY" tools/pose/train.py /path/to/dataset /tmp/BrioPose.json \
  --holdout SESSION_FOLDER_NAME --baseline /path/to/BrioPose.baseline.json \
  --report /tmp/pose-comparison.json
```

The baseline and candidate are evaluated on identical proposals. Held-out images use their original exposure; proposal origins, lengths and angles still vary. The JSON report includes mean landmark errors, entry-point p90 error and the fraction passing the Swift reader's landmark-order and offset checks. It does not account for ROI clipping. Twenty proposals of one annotated dart remain one real example, not twenty independent throws.

## First recorded-session update

The bundled weights were retrained on 2026-12-30 using 20 manually reviewed full-resolution throws, 1,500 augmented proposals and 6,000 generated strips. Fifteen later throws were reserved for evaluation, with detections 51–59 excluded between the training and evaluation blocks. All recordings came from one camera session, so this is a chronological holdout rather than an independent session. Original data, correction metadata, reviewed labels and download checksums remain outside the repository in `~/Documents/NitroDarts-data/2026-12-30`.

On 300 perturbed proposals of the 15 reserved throws, entry-point error fell from 3.06% to 2.50% of shaft length relative to the preceding bundled model. Synthetic entry error increased from 2.00% to 2.22%. Native Swift predictions matched the exported Python weights within 0.00006 pixels. Both vision replay modes passed their 244 scoring cases and visit regressions.

The model still supplies landmarks and a barrel veto; it does not directly move the scored tip. These results establish a landmark improvement on this recording, not an improvement in game scoring accuracy. Replaying three older paired Brio photo sets produced identical scores with both models, including an existing duplicate S9 on IMG_0031. See [the validation record](reports/2026-12-30.md).

## Temporal behavior

While auto-detection is armed, the camera retains two seconds of sampled board luminance, capped at 64 frames, plus short-lived full-resolution views of quiet intervals between impacts. The vision history owns RGB snapshots rather than retaining camera pixel buffers; the opt-in video recorder has its own bounded queue. The detector checks the oldest interrupted view first, requires its changed shaft pixels to persist across recent frames and then scores the remaining change. It discards stale evidence on a camera, calibration or visit reset. Fully simultaneous arrivals and darts occluded throughout the entire buffer may still need manual correction.

The fast motion trigger uses luminance. Once a second while calm, a sampled RGB comparison can also trigger analysis of a persistent colour change, including removal of a dart whose brightness matches the board. It compensates for exposure and small translations, waits for settling, and leaves the empty reference intact. Both classical and ML proposals are associated with still-present shafts before scoring, including proposals on an existing barrel. Visibly separate nearby shafts remain eligible.

## Continuous session recordings

Each `Training/<session>/` directory contains:

- `session.json`: schema, app build, initial camera information and recording policy.
- `Models/`: exact BrioPose and compiled CoreML resources bundled with the recording app.
- `video/*.mp4`: completed 60-second H.264 clips in sensor coordinates. Compression is lossy; the before/after PNGs retain original pixels. Clips keep the delivered frame rate rather than deliberately downsampling it. Actual gaps are logged. At 1080p the target bitrate is about 20.7 Mbps (roughly 9 GB/hour); actual size varies.
- `events.ndjson`: frame indices with source timestamps and capture host timestamps; detector states, last rejection category, raw ML/classical proposals, calibration, tuning, visibility, camera controls, board clears, predictions, corrections and complete match-state changes (including manual entries and undo).
- `reference-*/empty.png`: lossless references linked from throw metadata and timeline events.
- `dart-*/`: existing lossless throw examples, motion previews and unapproved landmark labels.
- `issue-*/`: pre-recapture diagnostic evidence.

Video encoding runs on a separate queue. Three camera sample buffers, two PNG jobs and 512 metadata jobs may wait at once; the recorder records gaps instead of allowing an unbounded queue to stall scoring. Only the data pending in memory is bounded, not the duration or total size of a stored session. Correction events survive even when no PNG was saved. Recording pauses near the 2 GiB reserve and retries after space is freed. Move completed sessions out using Files or Xcode's app-container tools. Disabling collection finalizes the active clip; collection is also suspended when the camera is detached/stopped or the app becomes inactive. A crash or force-quit can leave the last `.partial.mp4` incomplete; completed clips remain usable. All data stays in the app's local Documents directory. Nothing is uploaded automatically.

Inspect an exported session, then extract a written frame from one of its completed clips. FFmpeg is required only for extraction:

```sh
python3 tools/pose/session.py /private/dataset/SESSION_ID
python3 tools/pose/session.py /private/dataset/SESSION_ID \
  --segment CLIP_ID --frame 123 --output /private/review/new-example
"$PY" tools/pose/review.py /private/review/new-example/frame.labels.json
```

The extraction preserves frame dimensions, media timestamps and original session identity. Throw metadata also keeps `frameHostTime` (the image capture time) separate from `observedHostTime` (the later scoring observation), so a dart recovered from video history is not paired with the wrong video frame. It uses the most recent calibration for that camera at the frame's capture time, including an explicit uncalibrated state. The label starts unreviewed with no invented landmarks. Supply and inspect all four visible points with `review.py` before approval. Scores and model estimates are evidence for review, not exact entry-point labels.

Keep **every image and frame from one physical recording session in the same split**, including clips extracted into different review directories. A 99% scoring target must be measured on complete, independently annotated games that were not used for training or model selection. Measure wrong/missed/duplicate throws, clearing and recovery separately; landmark error alone is not scoring accuracy.

Linux checks cover session persistence, resource snapshots, disk reserve, queue overload, correction retention and actual FFmpeg frame extraction. The new AVAssetWriter recorder still requires a native Release build and an on-device check of frame delivery, clip finalization, background/resume, disk pressure and scoring latency. Do not treat syntax checks or synthetic vision replays as iPad recording validation.
