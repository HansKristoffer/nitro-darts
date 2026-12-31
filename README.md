# NitroDarts

Single-camera iPadOS **NitroUI** app for auto-registering steel-tip dart scores using a USB-C webcam (e.g. Logitech Brio 500) connected directly to an iPad.

This first version is a **camera & scoring debug workbench** so we can verify real-world accuracy on the office board before building out full game modes (501, Cricket, Around the Clock, etc.).

## Stack

- **NitroUI 0.7** (`nitro-ui-cli`, `nitro-ui-core`, `nitro-ui-renderer`)
- **`@nucss/nitro-ui` + `@nucss/tailwind`** (Tailwind CSS styling, same setup as `gey-mono`)
- **`@hanskristoffer/nitro-kit` / `@hanskristoffer/nitro-ui` / `@hanskristoffer/nitro-device`**
- **Local native module `Modules/DartCamera`**:
  - Native `AVCaptureSession` with automatic **iPadOS 17+ USB-C UVC external camera discovery** (`AVCaptureDevice.DeviceType.external`) and hotplug switching
  - Native `CAShapeLayer` wire-grid + dart-tip overlay rendered directly over `AVCaptureVideoPreviewLayer`
  - Swift perspective calibration using double and treble colours, local motion detection, eight-frame empty-board averaging, exposure compensation and full-resolution tip detection. The detector fits a line through narrow sections of the shaft and follows the steel point toward the board.

### When full-resolution analysis runs

The preview stays at camera resolution. On a 1080p feed, motion detection reads brightness directly from the camera buffer on a 480×270 grid, skipping points outside the board and surround. After 350 ms of calm, the detector checks whether the board still differs from its last accepted state. A brief obstruction that leaves the board unchanged skips full-resolution analysis.

A lasting change triggers one full-resolution frame to locate the steel point or confirm removal. Calibration, empty-board reference capture and **Detect Now** can also request full resolution. The replay checks how many full frames each path converts.

## Running on an iPad

1. Install dependencies & prepare Nitro bindings:
   ```sh
   bun install
   bun run nitro-ui prepare
   ```
2. Open `ios/NitroUI.xcodeproj` in Xcode on a Mac, pick your signing team, connect your **USB-C iPad (iPadOS 17+)**, and build/run.
3. Plug your **Logitech Brio 500** directly into the iPad's USB-C port (or via a USB-C data hub). The camera list automatically prefers external USB-C cameras and switches live on hotplug.

## Quick Debug Flow at the Board

1. **Mount the webcam** on the top half-ring (ideally slightly off 12:00, around 11:30 or 12:30) and make sure it does not shake when darts land.
2. **Let it find the board:** pull the darts and stay out of view. With a USB-C camera the app fits the coloured rings and reads the numbers to find the 20, however the camera hangs. It calibrates once the board sits in the same place for two looks, 2 seconds apart. **Auto Rings** does the same on demand, and asks you to tap the 20 if it cannot read the numbers. **4-Wire** is the manual way: tap the 4 outer-double wire intersections on the live video (`5|20`, `13|6`, `17|3`, `8|11`). Check the cyan grid against the wires. The four taps also guide a fit to the visible colour regions.
3. **Probe calibration:** tap anywhere on the calibrated board preview — the **Last Tap Probe** readout shows the exact projected board coordinates and score.
4. **Clear the board:** keep **Focus/Exp Lock: ON** and pull any darts. The camera sees the empty board itself and starts scoring. If it never does, **Advanced settings → Use This View as Empty Board** forces it.
5. **Throw 3 darts per turn & correct any misread:**
   - The system tracks **Dart 1 → Dart 2 → Dart 3**, showing each dart's score and the visit total. After Dart 3 lands, the detector enters `pull_darts` and waits for you to pull all 3 darts out before resetting for the next turn.
   - **Darts that miss the board:** when the board is empty after one or two scored darts, the match counts down 8 seconds to the next player. A new dart or **Still throwing** stops it. If all three missed, the camera has nothing to see: tap **Missed all 3**. Missing darts count as misses, and **Undo** gives the turn back.
   - **Tap any dart slot (Dart 1 / 2 / 3)** to fix a wrong score with the inline multiplier + number pad.
   - **Save 3-Dart Photo to Photos:** saves the settled 3-dart frame to the iPad Photos library with the top `width×height` pixels **100% untouched** (for vision replay/tuning), a compact detected-vs-corrected caption strip appended *below* the image, and full JSON metadata (calibration anchors, tips, detected & corrected labels) in EXIF `UserComment`. With **Auto-Save Fixes: ON**, any corrected turn saves automatically once all 3 darts are thrown (or before pulling).
   - **Check tip** flags a weak fit or a point near a wire. Tune **Diff -/+** and **Mot -/+** live if needed.

The screen stays on during a match, until 30 minutes pass without a dart. A running match continues after the app restarts.

If the camera moves so far that the saved calibration no longer finds an empty board, the app searches again after 10 seconds. That happens before scoring starts, so tap **Auto Rings** after moving the mount during a match. The detector expects one new dart per settled image. A hidden point, a moving mount or several simultaneous changes can cause a missed or wrong score.

## Verification

```sh
bun run typecheck
bun test
```

### Replaying the camera algorithm

With Swift 6.2 or newer, run the following from the repository root.

```sh
tests/vision/run.sh --baseline   # needs commit 34ed09a in local Git history
tests/vision/run.sh              # same throws through Detect Now
tests/vision/run.sh --automatic  # include the motion and settling trigger
```

The replay compiles the app's Swift vision and scoring code with stand-ins for two Nitro data types. The baseline uses the original engine and its 480-pixel sampling rule. Both runs receive the same synthetic 1280×720 scenes and known calibration. A correct result requires the exact sector and multiplier, bull type or miss. Undetected throws count as errors.

| Simulated throws, Detect Now / Automatic | Original | 13ea847 | Latest |
| --- | ---: | ---: | ---: |
| 160 across all sectors | 125 correct | 160 correct | **160/160** |
| 84 with blur, exposure shifts, noise and close calls | 25 correct | 83 correct | **84/84** |
| 200 hard cases (chrome/grey points, green rings, cast shadows, near-wire, grouped 2nd dart) | — | 196/200 | **200/200** |
| 1080p settled dart → score latency (Linux Swift 6.2, 6-pair median) | — | 23.5 ms | **3.4 ms (6.9× faster)** |
| 1080p board cleared latency (6-pair median) | — | 13.1 ms | **1.9 ms (6.8× faster)** |

The updated automatic trigger also scored 243 of 244. The replay uses one simulated camera geometry and repeated settled frames. These are development fixtures used during tuning. They cannot establish accuracy or frame rate on an iPad. Separate checks cover calibration with offset taps, a sequential visit, duplicate suppression, clearing the board, camera reset and non-dart changes.

For a real-world check, record the expected bed for each throw before looking at the app. Count missing detections and wrong beds as errors and log extra detections separately. Include the bottom doubles, black singles, closely grouped darts and throws next to wires. Compare builds against the same recorded throws when measuring improvement.
