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
  - Pure-Swift projective homography (`DartHomography`), motion/settle state machine, empty-board reference averaging, sequential per-dart frame differencing, PCA shaft-axis fitting + dark steel tip continuation, and official WDF / Winmau Blade 6 board scoring (`DartBoardScorer`)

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
2. **Calibrate the board:** tap **Calibrate 4 Wires** and tap the 4 outer-double wire intersections on the live video (`5|20`, `13|6`, `17|3`, `8|11`), or try **Auto Rings**. Verify that the cyan wire grid sits cleanly on the metal spider.
3. **Probe calibration:** tap anywhere on the calibrated board preview — the **Last Tap Probe** readout shows the exact projected board coordinates and score.
4. **Arm the detector:** clear the board, keep **Focus/Exp Lock: ON**, and tap **Capture Empty Board**.
5. **Throw or test manually:** throw darts (auto-detect triggers once motion settles and resets when darts are pulled), or stick a dart in by hand and tap **Detect Now**. Tune **Diff -/+** and **Mot -/+** live if needed.

## Verification

```sh
bun run typecheck
bun test
```
