internal import Foundation

let width = 1280
let height = 720

// Known projective camera, independent of the calibration solver.
func project(_ x: Double, _ y: Double) -> CalibrationPoint {
  let depth = 1 + y * 0.0016
  return CalibrationPoint(
    normX: 0.5 + (1.7 * x - 0.14 * y) / depth / Double(width),
    normY: 0.55 + (0.08 * x + 1.08 * y) / depth / Double(height))
}

let anchors = DartHomography.canonicalWirePointsMm.map(project)
let board = DartHomography(calibrationPoints: anchors)!
let order = [20, 1, 18, 4, 13, 6, 10, 15, 2, 17, 3, 19, 7, 16, 8, 11, 14, 9, 12, 5]

func renderBoard() -> [UInt8] {
  var rgb = [UInt8](repeating: 40, count: width * height * 3)
  for i in 0..<(width * height) {
    let mm = board.normToBoard(
      normX: (Double(i % width) + 0.5) / Double(width),
      normY: (Double(i / width) + 0.5) / Double(height))!
    let r = hypot(mm.xMm, mm.yMm)
    if r > 170 { continue }
    let a = atan2(mm.xMm, -mm.yMm) * 10 / .pi + 20.5
    let dark = Int(a) % 2 == 0
    var color = dark ? (34, 33, 35) : (217, 194, 162)
    if r < 15.9 || (99...107).contains(r) || r > 162 {
      color = (r < 15.9 ? r < 6.35 : dark) ? (185, 34, 42) : (23, 140, 78)
    }
    if r > 16 && abs(a.rounded() - a) * r * .pi / 10 < 0.55 { color = (175, 174, 170) }
    let grain = (i * 73 ^ (i >> 5)) % 17 - 8
    rgb[i * 3] = UInt8(color.0 + grain)
    rgb[i * 3 + 1] = UInt8(color.1 + grain)
    rgb[i * 3 + 2] = UInt8(color.2 + grain)
  }
  return rgb
}

func frame(_ rgb: [UInt8], width w: Int = width, height h: Int = height) -> DartFrameBuffer {
  #if LEGACY
    if w > 480 {
      let h2 = Int((Double(h) * 480 / Double(w)).rounded())
      var result = [UInt8](repeating: 0, count: 480 * h2 * 3)
      for i in 0..<(480 * h2) {
        let src =
          Int(Double(i / 480) * (Double(h) / Double(h2))) * w + Int(Double(i % 480) * (Double(w) / 480))
        for k in 0..<3 { result[i * 3 + k] = rgb[src * 3 + k] }
      }
      return frame(result, width: 480, height: h2)
    }
  #endif
  let luma = (0..<(w * h)).map { i -> UInt8 in
    let p = i * 3
    return UInt8((Int(rgb[p]) * 77 + Int(rgb[p + 1]) * 150 + Int(rgb[p + 2]) * 29) >> 8)
  }
  return DartFrameBuffer(width: w, height: h, rgb: rgb, luma: luma)
}

func drawDart(_ rgb: inout [UInt8], tip: CalibrationPoint, slope: Double, length: Int) {
  let x = tip.normX * Double(width)
  let y = tip.normY * Double(height)
  for j in Int(y.rounded())..<min(height, Int(y) + length) {
    let t = Double(j) + 0.5 - y
    let center = x + slope * t
    let fraction = t / Double(length)
    let radius = fraction < 0.14 ? 1.45 : fraction < 0.5 ? 5.2 : fraction < 0.73 ? 3.4 : 20.0
    for i in (Int(center) - 24)...(Int(center) + 24) {
      let d = Double(i) + 0.5 - center
      let coverage = min(1, max(0, radius + 0.5 - abs(d)))
      if coverage == 0 { continue }
      let steel = j % 8 < 3 ? 115 : 173
      let color = fraction < 0.14 ? [14, 15, 16] : fraction < 0.5 ? [steel, steel, steel] : [19, 99, 77]
      for k in 0..<3 {
        let p = (j * width + i) * 3 + k
        rgb[p] = UInt8(Double(color[k]) * coverage + Double(rgb[p]) * (1 - coverage))
      }
    }
  }
}

func arm(_ engine: DartVisionEngine, _ reference: DartFrameBuffer, _ taps: [CalibrationPoint]) {
  precondition(engine.setCalibrationPoints(taps))
  engine.beginReferenceCapture { precondition($0) }
  for i in 0..<8 { _ = engine.processFrame(reference, timestamp: Double(i) / 30) }
}

let automatic = CommandLine.arguments.contains("--automatic")
func replay(_ engine: DartVisionEngine, reference: DartFrameBuffer, current: DartFrameBuffer) -> DartHitEvent?
{
  engine.autoDetectEnabled = false
  engine.resetVisit()
  _ = engine.processFrame(reference, timestamp: 0)
  engine.autoDetectEnabled = automatic
  _ = engine.processFrame(current, timestamp: 1)
  if !automatic { return engine.detectNow()?.hit }
  _ = engine.processFrame(current, timestamp: 1.1)
  return engine.processFrame(current, timestamp: 1.5).detected?.hit
}

let empty = renderBoard()
let ref = frame(empty)
let engine = DartVisionEngine()
arm(engine, ref, anchors)
var errors: [Double] = []
var correct = 0
var total = 0
for sector in 0..<20 {
  for (j, r) in [54.0, 97, 103, 109, 145, 160, 166, 172].enumerated() {
    let a = (Double(sector) * 18 + Double((sector * 3 + j) % 15 - 7)) * .pi / 180
    let x = r * sin(a)
    let y = -r * cos(a)
    let expected = ["S", "S", "T", "S", "S", "S", "D", "MISS"][j] + (j == 7 ? "" : String(order[sector]))
    var pixels = empty
    drawDart(
      &pixels, tip: project(x, y), slope: x / 360 + Double(j - 4) * 0.043, length: 155 + sector % 6 * 14)
    total += 1
    if let hit = replay(engine, reference: ref, current: frame(pixels)) {
      let error = hypot(hit.xMm - x, hit.yMm - y)
      errors.append(error)
      if hit.label == expected {
        correct += 1
      } else if CommandLine.arguments.contains("-v") {
        print(expected, hit.label, error, x, y, hit.xMm, hit.yMm)
      }
    } else if CommandLine.arguments.contains("-v") {
      print("undetected", expected, x, y)
    }
  }
}
errors.sort()
print("Exact bed \(correct)/\(total), undetected \(total-errors.count)")
if !errors.isEmpty {
  print(
    "Median and p90 tip error (mm), detected only", errors[errors.count / 2], errors[errors.count * 9 / 10])
}

// Separate stress set. Offset the exposure, blur the scene and introduce
// deterministic sensor noise. Include the two bulls and both sides of wires.
func camera(_ input: [UInt8], bias: Int, seed: UInt64) -> [UInt8] {
  var state = seed
  var output = input
  let stride = width * 3
  for i in stride..<(input.count - stride) {
    state = state &* 6_364_136_223_846_793_005 &+ 1
    let noise = Int(state >> 60) - 8
    let adjacent = Int(input[i - 3]) + Int(input[i + 3]) + Int(input[i - stride]) + Int(input[i + stride])
    output[i] = UInt8(clamping: (Int(input[i]) * 4 + adjacent) / 8 + bias + noise)
  }
  return output
}

let stress = DartVisionEngine()
let noisyReference = frame(camera(empty, bias: 0, seed: 1))
arm(stress, noisyReference, anchors)
var stressCorrect = 0
var stressDetected = 0
for n in 0..<84 {
  let sector = (n * 7) % 20
  let j = n / 20
  let a = (Double(sector) * 18 + (sector % 2 == 0 ? 1 : -1) * (j == 0 ? 7.8 : 3.5)) * .pi / 180
  let r = n >= 80 ? Double(n - 80) * 4 : [74.0, 100.5, 105.5, 168.5][j]
  let x = r * sin(a)
  let y = -r * cos(a)
  let label = n >= 80 ? (r < 6.35 ? "DBULL" : "BULL") : ["S", "T", "T", "D"][j] + String(order[sector])
  var image = empty
  drawDart(&image, tip: project(x, y), slope: x / 330 - 0.09, length: 141 + n % 47)
  let input = frame(camera(image, bias: (n % 3 - 1) * 12, seed: UInt64(n + 3)))
  if let hit = replay(stress, reference: noisyReference, current: input) {
    stressDetected += 1
    if hit.label == label {
      stressCorrect += 1
    } else if CommandLine.arguments.contains("-v") {
      print("stress", n, label, hit.label, hit.xMm - x, hit.yMm - y)
    }
  }
}
print("Stress bed \(stressCorrect)/84, undetected \(84-stressDetected)")

#if !LEGACY
  precondition(correct >= 153 && stressCorrect >= 75, "Scoring regression")
  precondition(errors.count >= 155 && errors[errors.count / 2] < 0.6)
  precondition(DartHomography(calibrationPoints: [anchors[0], anchors[2], anchors[1], anchors[3]]) == nil)
  precondition(DartHomography(calibrationPoints: Array(repeating: anchors[0], count: 4)) == nil)
  precondition(DartBoardScorer.wireDistance(x: 0, y: -106.9) < 0.11)
  precondition(DartBoardScorer.wireDistance(x: 0, y: 0) > 6)

  let live = DartVisionEngine()
  _ = live.processFrame(ref, timestamp: 0)
  precondition(live.autoCalibrateFromLatestFrame() != nil, "Automatic ring fit failed")
  func verifyGrid() {
    var worst = 0.0
    for i in 0..<20 {
      let a = Double(i) * Double.pi / 10
      for radius in [0.0, 103, 166] {
        let x = radius * sin(a)
        let y = -radius * cos(a)
        let q = project(x, y)
        let hit = live.scoreNormalizedPoint(normX: q.normX, normY: q.normY)
        worst = max(worst, hypot(hit.xMm - x, hit.yMm - y))
      }
    }
    print("Worst calibration error (mm)", worst)
    precondition(worst < 1.5)
  }
  verifyGrid()
  let shakyTaps = anchors.enumerated().map { i, p in
    CalibrationPoint(
      normX: p.normX + (i.isMultiple(of: 2) ? 0.004 : -0.003),
      normY: p.normY + (i < 2 ? 0.007 : -0.005))
  }
  arm(live, ref, shakyTaps)
  verifyGrid()

  var clockTime = 1.0
  func settle(_ input: DartFrameBuffer) -> (detected: DartVisionMarker?, boardCleared: Bool) {
    clockTime += 1
    precondition(live.processFrame(input, timestamp: clockTime).detected == nil)
    precondition(live.processFrame(input, timestamp: clockTime + 0.1).detected == nil)
    return live.processFrame(input, timestamp: clockTime + 0.5)
  }
  var visit = empty
  for (x, y, label) in [(0.0, 166.0, "D3"), (-103.0, 0.0, "T11"), (0.0, -103.0, "T20")] {
    drawDart(&visit, tip: project(x, y), slope: x / 360, length: 170)
    let result = settle(frame(visit))
    precondition(
      result.detected?.hit.label == label,
      "Expected \(label), got \(String(describing: result.detected?.hit.label))")
    precondition(live.detectNow() == nil, "Duplicate dart")
  }
  precondition(live.markers.count == 3 && live.detectorState == "pull_darts")
  // A 4th dart must not be scored while 3 darts are already registered.
  var fourthVisit = visit
  drawDart(&fourthVisit, tip: project(103.0, 0.0), slope: 0.25, length: 170)
  precondition(settle(frame(fourthVisit)).detected == nil && live.markers.count == 3)
  precondition(live.detectNow() == nil, "4th dart scored before pull")
  precondition(settle(ref).boardCleared && live.markers.isEmpty && live.detectorState == "armed")
  // The settled 3-dart snapshot stays available for Photos export even right after pulling darts.
  precondition(live.snapshotForPhotoExport() != nil)
  let bright = frame(empty.map { UInt8(clamping: Int($0) + 31) })
  precondition(settle(bright).detected == nil && live.detectNow() == nil)
  var obstruction = empty
  for y in 270..<420 {
    for x in 500..<670 {
      let p = (y * width + x) * 3
      for k in 0..<3 { obstruction[p + k] = 128 }
    }
  }
  precondition(settle(frame(obstruction)).detected == nil, "Large object scored as dart")
  precondition(settle(ref).detected == nil)
  var strip = empty
  for y in 270..<420 {
    for x in 600..<608 {
      let p = (y * width + x) * 3
      for k in 0..<3 { strip[p + k] = 100 }
    }
  }
  precondition(settle(frame(strip)).detected == nil, "Straight strip scored as dart")
  live.resetCamera()
  precondition(live.homography == nil && live.emptyReference == nil && live.latestFrame == nil)
  print("Calibration, automatic visit, removal, no-dart and reset checks passed")

  // Match a camera's packed BGRA rows, including padding. Count expensive
  // conversions directly so idle work cannot regress behind a passing score.
  final class CameraFixture: DartFrameSource {
    let width: Int
    let height: Int
    let stride: Int
    let bytes: [UInt8]
    var conversions = 0

    init(_ frame: DartFrameBuffer) {
      width = frame.width
      height = frame.height
      stride = width * 4 + 16
      var packed = [UInt8](repeating: 255, count: stride * height)
      for y in 0..<height {
        for x in 0..<width {
          let i = (y * width + x) * 3
          let p = y * stride + x * 4
          packed[p] = frame.rgb[i + 2]
          packed[p + 1] = frame.rgb[i + 1]
          packed[p + 2] = frame.rgb[i]
        }
      }
      bytes = packed
    }

    func motionLuma(_ grid: DartMotionGrid) -> [UInt8]? {
      bytes.withUnsafeBufferPointer { grid.sampleBGRA($0.baseAddress!, bytesPerRow: stride) }
    }

    func fullResolution() -> DartFrameBuffer? {
      conversions += 1
      return bytes.withUnsafeBufferPointer {
        DartFrameBuffer(width: width, height: height, bgra: $0.baseAddress!, bytesPerRow: stride)
      }
    }
  }

  let camera = DartVisionEngine()
  let bare = CameraFixture(ref)
  let hand = CameraFixture(frame(obstruction))
  var single = empty
  drawDart(&single, tip: project(0, 166), slope: 0.02, length: 170)
  let landed = CameraFixture(frame(single))
  _ = camera.processFrame(bare, timestamp: 0)
  precondition(bare.conversions == 0)
  precondition(camera.autoCalibrateFromLatestFrame() != nil && bare.conversions == 1)
  camera.beginReferenceCapture { precondition($0) }
  for i in 1...8 { _ = camera.processFrame(bare, timestamp: Double(i) / 30) }
  precondition(bare.conversions == 9 && camera.emptyReference?.rgb == ref.rgb)
  for i in 1...60 { _ = camera.processFrame(bare, timestamp: 1 + Double(i) / 30) }
  _ = camera.processFrame(hand, timestamp: 4)
  precondition(camera.detectorState == "motion")
  for t in [4.1, 4.2, 4.6] { _ = camera.processFrame(bare, timestamp: t) }
  precondition(camera.detectorState == "armed" && bare.conversions == 9 && hand.conversions == 0)
  for t in [5.0, 5.1, 5.3] { _ = camera.processFrame(landed, timestamp: t) }
  precondition(camera.detectorState == "settling" && landed.conversions == 0)
  let result = camera.processFrame(landed, timestamp: 5.5)
  precondition(result.detected?.hit.label == "D3")
  for i in 1...30 { _ = camera.processFrame(landed, timestamp: 6 + Double(i) / 30) }
  precondition(landed.conversions == 1)
  for t in [8.0, 8.1] { _ = camera.processFrame(bare, timestamp: t) }
  precondition(camera.processFrame(bare, timestamp: 8.5).boardCleared && bare.conversions == 10)
  camera.autoDetectEnabled = false
  _ = camera.processFrame(landed, timestamp: 9)
  precondition(landed.conversions == 1 && camera.detectNow()?.hit.label == "D3")
  precondition(landed.conversions == 2)
  print("Idle, transient motion, settled capture, removal and paused manual capture passed")

  // Simulate a physical camera bump (+6 px X, +5 px Y) on an empty board and verify
  // auto-realignment snaps the homography + empty reference onto the shifted view.
  func shiftImage(_ src: [UInt8], dx: Int, dy: Int) -> [UInt8] {
    var out = [UInt8](repeating: 40, count: width * height * 3)
    for y in 0..<height {
      let sy = y - dy
      guard sy >= 0 && sy < height else { continue }
      for x in 0..<width {
        let sx = x - dx
        guard sx >= 0 && sx < width else { continue }
        let di = (y * width + x) * 3
        let si = (sy * width + sx) * 3
        out[di] = src[si]
        out[di + 1] = src[si + 1]
        out[di + 2] = src[si + 2]
      }
    }
    return out
  }
  let bumpEngine = DartVisionEngine()
  arm(bumpEngine, ref, anchors)
  let bumpedEmpty = shiftImage(empty, dx: 6, dy: 5)
  let bumpedEmptyFrame = frame(bumpedEmpty)
  _ = bumpEngine.processFrame(bumpedEmptyFrame, timestamp: 2.0)
  _ = bumpEngine.processFrame(bumpedEmptyFrame, timestamp: 2.1)
  _ = bumpEngine.processFrame(bumpedEmptyFrame, timestamp: 2.6)
  let realign = bumpEngine.consumeRealignEvent()
  precondition(realign != nil && realign!.driftPx > 5.0 && realign!.driftPx < 15.0, "Expected camera-bump auto-realign")
  // Throw T20 onto the shifted board and verify it still scores T20 accurately!
  var bumpedDart = empty
  drawDart(&bumpedDart, tip: project(0, -103), slope: 0.02, length: 170)
  let bumpedDartFrame = frame(shiftImage(bumpedDart, dx: 6, dy: 5))
  _ = bumpEngine.processFrame(bumpedDartFrame, timestamp: 5.0)
  _ = bumpEngine.processFrame(bumpedDartFrame, timestamp: 5.1)
  let hitAfterBump = bumpEngine.processFrame(bumpedDartFrame, timestamp: 5.6).detected?.hit
  precondition(hitAfterBump?.label == "T20", "Expected T20 after camera-bump realign, got \(String(describing: hitAfterBump?.label))")
  print("Camera-bump auto-realign and post-bump T20 scoring passed (drift=\(String(format: "%.2f", realign!.driftPx)) px)")
#endif
