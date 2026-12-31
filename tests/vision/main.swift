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
    let weighted: Int = Int(rgb[p]) * 77 + Int(rgb[p + 1]) * 150 + Int(rgb[p + 2]) * 29
    return UInt8(weighted >> 8)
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
  #if LEGACY
    engine.resetVisit()
  #else
    engine.resetOnEmptyBoard()
  #endif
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

  // Pull-to-reveal: Dart 1 is scored at T20, then player pulls Dart 1 leaving an occluded
  // Dart 2 at T1 still in the board -> engine scores T1 instead of clearing the turn,
  // and pulling Dart 2 afterwards clears the board.
  let revealEngine = DartVisionEngine()
  arm(revealEngine, ref, anchors)
  var d1Img = empty
  drawDart(&d1Img, tip: project(0, -103), slope: 0.02, length: 170)
  let d1Frame = frame(d1Img)
  _ = revealEngine.processFrame(d1Frame, timestamp: 2.0)
  _ = revealEngine.processFrame(d1Frame, timestamp: 2.1)
  let r1 = revealEngine.processFrame(d1Frame, timestamp: 2.6)
  precondition(r1.detected?.hit.label == "T20")
  // Now Dart 1 is pulled, revealing Dart 2 at T1 (angle = +18 deg from top = -72 deg math)
  var d2Img = empty
  let t1Rad = -72.0 * Double.pi / 180.0
  drawDart(&d2Img, tip: project(103 * cos(t1Rad), 103 * sin(t1Rad)), slope: -0.02, length: 170)
  let d2Frame = frame(d2Img)
  _ = revealEngine.processFrame(d2Frame, timestamp: 4.0)
  _ = revealEngine.processFrame(d2Frame, timestamp: 4.1)
  let r2 = revealEngine.processFrame(d2Frame, timestamp: 4.6)
  precondition(r2.detected?.hit.label == "T1" && !r2.boardCleared, "Expected pull-to-reveal T1, got \(String(describing: r2))")
  // Now pull Dart 2 -> board clears!
  _ = revealEngine.processFrame(ref, timestamp: 6.0)
  _ = revealEngine.processFrame(ref, timestamp: 6.1)
  let r3 = revealEngine.processFrame(ref, timestamp: 6.6)
  precondition(r3.boardCleared, "Expected board clear after pulling final dart")
  print("Pull-to-reveal occluded dart and final board clear passed")

  // Surround MISS: a dart landing outside the outer double ring on the black surround (r = 225 mm)
  // should register as MISS (0 pts) rather than being silently ignored.
  let missEngine = DartVisionEngine()
  arm(missEngine, ref, anchors)
  var missImg = empty
  drawDart(&missImg, tip: project(225, 0), slope: 0.0, length: 170)
  let missFrame = frame(missImg)
  _ = missEngine.processFrame(missFrame, timestamp: 2.0)
  _ = missEngine.processFrame(missFrame, timestamp: 2.1)
  let missHit = missEngine.processFrame(missFrame, timestamp: 2.6).detected?.hit
  precondition(missHit?.label == "MISS" && missHit?.score == 0, "Expected MISS on surround hit, got \(String(describing: missHit?.label))")
  print("Surround MISS detection passed (r=\(String(format: "%.1f", missHit!.rMm)) mm)")

  // Direct-BGRA fixture exercising the live camera zero-copy BGRA path.
  final class DirectBGRAFixture: DartFrameSource {
    let width: Int
    let height: Int
    let stride: Int
    let bytes: [UInt8]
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
      withBGRA { grid.sampleBGRA($0, bytesPerRow: $1) }
    }
    func withBGRA<T>(_ read: (UnsafePointer<UInt8>, Int) -> T) -> T? {
      bytes.withUnsafeBufferPointer { read($0.baseAddress!, stride) }
    }
    func fullResolution() -> DartFrameBuffer? {
      withBGRA { DartFrameBuffer(width: width, height: height, bgra: $0, bytesPerRow: $1) }
    }
  }

  func armBGRA(_ eng: DartVisionEngine, _ base: DirectBGRAFixture) {
    _ = eng.processFrame(base, timestamp: 0)
    precondition(eng.setCalibrationPoints(anchors))
    var armed = false
    eng.beginReferenceCapture { armed = $0 }
    for i in 1...8 { _ = eng.processFrame(base, timestamp: Double(i) / 30) }
    precondition(armed)
  }

  let bgraEmpty = DirectBGRAFixture(ref)

  runRecoveryChecks { DirectBGRAFixture($0) }
  runLearnedChecks { DirectBGRAFixture($0) }

  // Sequence audit. Keep observing after each settle to catch delayed
  // duplicates, premature clears, and scores carried across player changes.
  do {
    func observe(_ engine: DartVisionEngine, _ image: DirectBGRAFixture, at start: Double, frames: Int = 35) -> [String] {
      var events: [String] = []
      for i in 0..<frames {
        let result = engine.processFrame(image, timestamp: start + Double(i) / 30)
        if let dart = result.detected { events.append(dart.hit.label) }
        if result.boardCleared { events.append("clear") }
      }
      return events
    }

    var failures = 0
    func check(_ name: String, _ actual: [String], _ expected: [String]) {
      if actual != expected {
        print("FAIL", name, "expected", expected, "observed", actual)
        failures += 1
      }
    }

    var first = empty
    drawDart(&first, tip: project(0, 0), slope: -0.02, length: 170)
    var pair = first
    drawDart(&pair, tip: project(11, 0), slope: 0.04, length: 170)
    let one = DirectBGRAFixture(frame(first))
    let two = DirectBGRAFixture(frame(pair))
    // An early, smaller far-edge dart should be scored first even though
    // the larger near-edge dart wins a single-frame scan.
    let rapid = DartVisionEngine()
    armBGRA(rapid, bgraEmpty)
    var rapidCaptureTimes: [Double] = []
    rapid.onTrainingExample = { rapidCaptureTimes.append($0.frameHostTime) }
    var far = empty
    drawDart(&far, tip: project(0, 166), slope: -0.02, length: 140)
    let early = DirectBGRAFixture(frame(far))
    var both = far
    drawDart(&both, tip: project(0, -166), slope: 0.02, length: 190)
    check("first plateau", observe(rapid, early, at: 2, frames: 6), [])
    check("rapid arrival order", observe(rapid, DirectBGRAFixture(frame(both)), at: 2.2), ["D3", "D20"])
    precondition(rapidCaptureTimes.count == 2 && rapidCaptureTimes[0] < 2.2 && rapidCaptureTimes[1] >= 2.2,
      "Historical training images must retain their original capture time")
    check("rapid clear", observe(rapid, bgraEmpty, at: 4), ["clear"])
    check("bounce transient", observe(rapid, early, at: 6, frames: 6), [])
    check("bounce replaced by DBULL", observe(rapid, one, at: 6.2), ["DBULL"])
    check("idle", observe(rapid, one, at: 8, frames: 120), [])
    precondition((59...61).contains(rapid.history.samples.count))
    rapid.resetCamera()
    precondition(rapid.history.samples.isEmpty)

    let threeRapid = DartVisionEngine()
    armBGRA(threeRapid, bgraEmpty)
    var twoRapid = far
    drawDart(&twoRapid, tip: project(-103, 0), slope: -0.22, length: 170)
    var finalRapid = twoRapid
    drawDart(&finalRapid, tip: project(0, -166), slope: 0.02, length: 190)
    check("first of three", observe(threeRapid, early, at: 2, frames: 6), [])
    check("second of three", observe(threeRapid, DirectBGRAFixture(frame(twoRapid)), at: 2.2, frames: 6), [])
    check("three rapid impacts", observe(threeRapid, DirectBGRAFixture(frame(finalRapid)), at: 2.4),
      ["D3", "T11", "D20"])

    let modeled = DartVisionEngine()
    let url = URL(fileURLWithPath: "Modules/DartCamera/Resources/BrioPose.json")
    guard let model = DartPoseModel.load(url) else { fatalError("Missing or invalid Brio model") }
    modeled.poseModel = model
    armBGRA(modeled, bgraEmpty)
    var captures: [DartTrainingExample] = []
    modeled.onTrainingExample = { captures.append($0) }
    check("pose score", observe(modeled, one, at: 2), ["DBULL"])
    guard let capture = captures.first, let pose = capture.marker.pose else {
      fatalError("Expected an ordered four-point pose")
    }
    precondition(captures.count == 1 && capture.before.rgb == empty && capture.after.rgb == first)
    precondition(pose.tip.y < pose.barrel.y && pose.barrel.y < pose.shaft.y && pose.shaft.y < pose.flight.y)
    precondition(abs(pose.tip.y - project(0, 0).normY * Double(height)) < 12)
    let files = try! capture.files(session: "test", camera: "Brio 500") { Data($0.rgb.prefix(12)) }
    runTrainingStoreChecks(example: capture)
    let metadata = try! JSONSerialization.jsonObject(with: files["throw.labels.json"]!) as! [String: Any]
    precondition(metadata["reviewed"] as? Bool == false && metadata["prediction"] as? String == "DBULL")
    precondition(files["motion-0.pgm"] != nil && files["before.png"] != nil && files["after.png"] != nil)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DartTrainingStore(root: folder) { fatalError($0) }
    store.capture(capture, camera: "Brio 500") { Data($0.rgb.prefix(12)) }
    let written = DispatchSemaphore(value: 0)
    store.correct(id: capture.marker.hit.id, label: "BULL") { written.signal() }
    precondition(written.wait(timeout: .now() + 5) == .success)
    let session = try! FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)[0]
    let saved = session.appendingPathComponent("dart-1/throw.labels.json")
    let edited = try! JSONSerialization.jsonObject(with: Data(contentsOf: saved)) as! [String: Any]
    precondition(edited["correctedScore"] as? String == "BULL" && edited["reviewed"] as? Bool == false)
    modeled.onTrainingExample = nil
    check("pose clear", observe(modeled, bgraEmpty, at: 4), ["clear"])
    check("collection off", observe(modeled, one, at: 6), ["DBULL"])
    precondition(captures.count == 1)

    let reset = DartVisionEngine()
    armBGRA(reset, bgraEmpty)
    check("before manual advance", observe(reset, one, at: 2), ["DBULL"])
    reset.resetVisit()
    check("unchanged board after manual advance", observe(reset, one, at: 4), [])

    precondition(reset.detectNow() == nil)
    check("old board clears silently", observe(reset, bgraEmpty, at: 6), [])
    check("new player at same spot", observe(reset, one, at: 8), ["DBULL"])
    check("clear once", observe(reset, bgraEmpty, at: 10, frames: 80), ["clear"])

    // Removal controls. Pull either dart with no third one behind it.
    var second = empty
    drawDart(&second, tip: project(11, 0), slope: 0.04, length: 170)
    for (dx, dy) in [(0, 0), (-2, 1), (0, 2), (4, 0)] {
      let shifted = DartVisionEngine()
      armBGRA(shifted, bgraEmpty)
      var inner = empty
      drawDart(&inner, tip: project(0, 5), slope: 0.06, length: 170)
      let shiftedDart = DirectBGRAFixture(frame(shiftImage(inner, dx: dx, dy: dy)))
      check("shifted DBULL (\(dx), \(dy))", observe(shifted, shiftedDart, at: 2), ["DBULL"])
      check("shifted DBULL clear", observe(shifted, bgraEmpty, at: 4), ["clear"])
      for survivor in [first, second] {
        let control = DartVisionEngine()
        armBGRA(control, bgraEmpty)
        check("control first", observe(control, one, at: 2), ["DBULL"])
        check("control second", observe(control, two, at: 4), ["BULL"])
        let remaining = DirectBGRAFixture(frame(shiftImage(survivor, dx: dx, dy: dy)))
        check("survivor at (\(dx), \(dy))", observe(control, remaining, at: 6, frames: 90), [])
        let cleared = DirectBGRAFixture(frame(shiftImage(empty, dx: dx, dy: dy)))
        check("clear at (\(dx), \(dy))", observe(control, cleared, at: 10), ["clear"])
      }
    }

    var simultaneous = empty
    drawDart(&simultaneous, tip: project(0, -166), slope: 0.02, length: 190)
    drawDart(&simultaneous, tip: project(0, 166), slope: -0.02, length: 140)
    let multi = DartVisionEngine()
    armBGRA(multi, bgraEmpty)
    let landedTogether = DirectBGRAFixture(frame(simultaneous))
    check("hands-off recovery", observe(multi, landedTogether, at: 2, frames: 90).sorted(), ["D20", "D3"])
    check("multi clear", observe(multi, bgraEmpty, at: 6), ["clear"])

    drawDart(&simultaneous, tip: project(-103, 0), slope: -0.22, length: 170)
    let triple = DartVisionEngine()
    armBGRA(triple, bgraEmpty)
    let three = DirectBGRAFixture(frame(simultaneous))
    check("three together", observe(triple, three, at: 2, frames: 90).sorted(), ["D20", "D3", "T11"])
    triple.resetVisit()
    check("manual advance with three", observe(triple, three, at: 6), [])
    check("clear after manual advance with three", observe(triple, bgraEmpty, at: 8), [])
    check("first dart after three", observe(triple, one, at: 10), ["DBULL"])

    let startup = DartVisionEngine()
    precondition(startup.setCalibrationPoints(anchors))
    _ = observe(startup, one, at: 1, frames: 100)
    if startup.emptyReference?.rgb == first {
      print("FAIL startup accepted an occupied board without a model")
      failures += 1
    }

    for partial in [false, true] {
      for slope in [-0.12, -0.04, 0.0, 0.04, 0.08, 0.12, 0.16, 0.20] {
        let engine = DartVisionEngine()
        armBGRA(engine, bgraEmpty)
        let name = "partial=\(partial) slope=\(slope)"
        check(name + " first", observe(engine, one, at: 2), ["DBULL"])
        check(name + " second", observe(engine, two, at: 4), ["BULL"])
        var after = partial ? first : empty
        drawDart(&after, tip: project(11, -3), slope: slope, length: 155)
        let revealed = DirectBGRAFixture(frame(after))
        check(name + " reveal", observe(engine, revealed, at: 6, frames: 90), ["BULL"])
        check(name + " overlay", engine.visibleMarkers.map { $0.hit.label },
          partial ? ["DBULL", "BULL"] : ["BULL"])
        check(name + " score history", engine.markers.map { $0.hit.label }, ["DBULL", "BULL", "BULL"])
        check(name + " final removal", observe(engine, bgraEmpty, at: 10), ["clear"])
      }
    }

    final class OffsetTip: DartMLTipDetecting {
      let isReady = true
      func detectTips(from source: any DartFrameSource) -> [DartMLTipCandidate]? {
        let tip = project(7.5, 0)
        return [DartMLTipCandidate(normX: tip.normX, normY: tip.normY, confidence: 0.49)]
      }
    }
    let hybrid = DartVisionEngine()
    armBGRA(hybrid, bgraEmpty)
    hybrid.mlTipDetector = OffsetTip()
    check("lateral ML offset", observe(hybrid, one, at: 2), ["DBULL"])
    print("Visit audit failures:", failures)
    if failures > 0 { exit(1) }
    if CommandLine.arguments.contains("--audit-visits") { exit(0) }
  }

  // Regression 1 (P0): Near D20 + far D3, remove only D20 -> must NOT double-score D3 or clear board.
  let dupEng = DartVisionEngine()
  armBGRA(dupEng, bgraEmpty)
  var nearImg = empty
  drawDart(&nearImg, tip: project(0, -166), slope: 0.02, length: 190)
  var bothNearFar = nearImg
  drawDart(&bothNearFar, tip: project(0, 166), slope: -0.02, length: 140)
  var onlyFar = empty
  drawDart(&onlyFar, tip: project(0, 166), slope: -0.02, length: 140)
  let nearF = DirectBGRAFixture(frame(nearImg))
  let bothF = DirectBGRAFixture(frame(bothNearFar))
  let farF = DirectBGRAFixture(frame(onlyFar))
  _ = dupEng.processFrame(nearF, timestamp: 2.0)
  _ = dupEng.processFrame(nearF, timestamp: 2.1)
  precondition(dupEng.processFrame(nearF, timestamp: 2.6).detected?.hit.label == "D20")
  _ = dupEng.processFrame(bothF, timestamp: 4.0)
  _ = dupEng.processFrame(bothF, timestamp: 4.1)
  precondition(dupEng.processFrame(bothF, timestamp: 4.6).detected?.hit.label == "D3")
  _ = dupEng.processFrame(farF, timestamp: 6.0)
  _ = dupEng.processFrame(farF, timestamp: 6.1)
  let afterPartialPull = dupEng.processFrame(farF, timestamp: 6.6)
  precondition(afterPartialPull.detected == nil && !afterPartialPull.boardCleared && dupEng.markers.count == 2,
    "Partial pull double-scored or cleared prematurely: \(String(describing: afterPartialPull))")

  // Regression 2 (P0): Persistent +46 red-channel WB shift -> dart scores AND board clears on pull.
  func shiftRed(_ src: [UInt8], dr: Int) -> [UInt8] {
    var out = src
    for i in stride(from: 0, to: out.count, by: 3) {
      out[i] = UInt8(max(0, min(255, Int(out[i]) + dr)))
    }
    return out
  }
  let wbEng = DartVisionEngine()
  armBGRA(wbEng, bgraEmpty)
  let wbDartF = DirectBGRAFixture(frame(shiftRed(onlyFar, dr: 46)))
  let wbEmptyF = DirectBGRAFixture(frame(shiftRed(empty, dr: 46)))
  _ = wbEng.processFrame(wbDartF, timestamp: 2.0)
  _ = wbEng.processFrame(wbDartF, timestamp: 2.1)
  precondition(wbEng.processFrame(wbDartF, timestamp: 2.6).detected?.hit.label == "D3", "WB-shifted D3 failed")
  _ = wbEng.processFrame(wbEmptyF, timestamp: 4.0)
  _ = wbEng.processFrame(wbEmptyF, timestamp: 4.1)
  precondition(wbEng.processFrame(wbEmptyF, timestamp: 4.6).boardCleared, "WB-shifted board clear failed")

  // Regression 3 (P0): Camera bump with embedded dart must NOT overwrite emptyReference.
  let bumpDartEng = DartVisionEngine()
  armBGRA(bumpDartEng, bgraEmpty)
  let savedEmptyRgb = bumpDartEng.emptyReference!.rgb
  let bumpedWithDartF = DirectBGRAFixture(frame(shiftImage(onlyFar, dx: 6, dy: 5)))
  _ = bumpDartEng.processFrame(bumpedWithDartF, timestamp: 2.0)
  _ = bumpDartEng.processFrame(bumpedWithDartF, timestamp: 2.1)
  _ = bumpDartEng.processFrame(bumpedWithDartF, timestamp: 2.6)
  precondition(bumpDartEng.emptyReference!.rgb == savedEmptyRgb, "Camera bump with embedded dart contaminated emptyReference!")

  // Regression 4 (P1): Two darts arriving before one settle -> detectNow() reconciles the 2nd dart.
  let twoEng = DartVisionEngine()
  armBGRA(twoEng, bgraEmpty)
  _ = twoEng.processFrame(bothF, timestamp: 2.0)
  _ = twoEng.processFrame(bothF, timestamp: 2.1)
  let firstOfTwo = twoEng.processFrame(bothF, timestamp: 2.6).detected?.hit.label
  let secondOfTwo = twoEng.detectNow()?.hit.label
  precondition(Set([firstOfTwo, secondOfTwo]) == Set(["D20", "D3"]),
    "Expected D20 and D3 via detectNow reconciliation, got \(String(describing: firstOfTwo)) and \(String(describing: secondOfTwo))")

  // Regression 5 (P0): Shifted/glinted diagonal radial spider wire (e.g. 27 deg wire spanning
  // bullseye to surround) must NEVER register as a phantom MISS dart, even with a ring widening.
  var wireImg = empty
  let wireRad = 27.0 * Double.pi / 180.0
  for step in 0...320 {
    let r = 35.0 + Double(step) * 0.52
    let p = project(r * cos(wireRad), r * sin(wireRad))
    let cx = Int(round(p.normX * Double(width)))
    let cy = Int(round(p.normY * Double(height)))
    let halfW = (abs(r - 103.0) < 6.0 || abs(r - 166.0) < 6.0) ? 3 : 1
    for dx in -halfW...halfW {
      for dy in -1...1 {
        let x = cx + dx
        let y = cy + dy
        guard x >= 0 && x < width && y >= 0 && y < height else { continue }
        let i = (y * width + x) * 3
        wireImg[i] = 240
        wireImg[i + 1] = 240
        wireImg[i + 2] = 235
      }
    }
  }
  let wireEng = DartVisionEngine()
  armBGRA(wireEng, bgraEmpty)
  let wireF = DirectBGRAFixture(frame(wireImg))
  _ = wireEng.processFrame(wireF, timestamp: 2.0)
  _ = wireEng.processFrame(wireF, timestamp: 2.1)
  let wireRes = wireEng.processFrame(wireF, timestamp: 2.6)
  precondition(wireRes.detected == nil && wireEng.detectNow() == nil,
    "Diagonal radial spider wire falsely scored as dart: \(String(describing: wireRes.detected?.hit.label))")

  // Regression 6 (P0): DBULL throw with a forward-biased CoreML candidate (+8 mm ahead on
  // unchanged empty green outer BULL) must NOT push DBULL into BULL.
  final class StubMLDetector: DartMLTipDetecting {
    var isReady: Bool { true }
    let tips: [DartMLTipCandidate]
    init(_ tips: [DartMLTipCandidate]) { self.tips = tips }
    func detectTips(from source: any DartFrameSource) -> [DartMLTipCandidate]? { tips }
  }
  let dbullEng = DartVisionEngine()
  armBGRA(dbullEng, bgraEmpty)
  var dbullImg = empty
  drawDart(&dbullImg, tip: project(0, 0), slope: 0.02, length: 170)
  // Overshot CoreML tip 8.5 mm forward (toward camera-near top/20 in synthetic board) on empty green outer bull
  let fakeOvershot = project(0, -8.5)
  dbullEng.mlTipDetector = StubMLDetector([
    DartMLTipCandidate(normX: fakeOvershot.normX, normY: fakeOvershot.normY, confidence: 0.88)
  ])
  let dbullF = DirectBGRAFixture(frame(dbullImg))
  _ = dbullEng.processFrame(dbullF, timestamp: 2.0)
  _ = dbullEng.processFrame(dbullF, timestamp: 2.1)
  let dbullHit = dbullEng.processFrame(dbullF, timestamp: 2.6).detected?.hit
  precondition(dbullHit?.label == "DBULL",
    "Forward CoreML overshoot on empty green outer BULL degraded DBULL to \(String(describing: dbullHit?.label))")

  // Regression 7 (P0): Pull-around-occluded-dart (full surround pull):
  // Dart 1 (DBULL) and Dart 2 (BULL) are scored, while Dart 3 (BULL) is hidden directly behind Dart 2.
  // Pulling Dart 1 + Dart 2 out around Dart 3 must register Dart 3 instead of clearing the board,
  // and pulling Dart 3 afterwards must emit boardCleared.
  let pullAroundEng = DartVisionEngine()
  armBGRA(pullAroundEng, bgraEmpty)
  var p1Img = empty
  drawDart(&p1Img, tip: project(0, 0), slope: -0.02, length: 170)
  var p12Img = p1Img
  drawDart(&p12Img, tip: project(11, 0), slope: 0.04, length: 170)
  // Dart 3 sits directly behind where Dart 2 was (within 3 mm of Dart 2's tip, slightly different angle)
  var p3OnlyImg = empty
  drawDart(&p3OnlyImg, tip: project(10, -2), slope: 0.14, length: 155)
  let p1F = DirectBGRAFixture(frame(p1Img))
  let p12F = DirectBGRAFixture(frame(p12Img))
  let p3OnlyF = DirectBGRAFixture(frame(p3OnlyImg))
  _ = pullAroundEng.processFrame(p1F, timestamp: 2.0)
  _ = pullAroundEng.processFrame(p1F, timestamp: 2.1)
  precondition(pullAroundEng.processFrame(p1F, timestamp: 2.6).detected?.hit.label == "DBULL")
  _ = pullAroundEng.processFrame(p12F, timestamp: 4.0)
  _ = pullAroundEng.processFrame(p12F, timestamp: 4.1)
  precondition(pullAroundEng.processFrame(p12F, timestamp: 4.6).detected?.hit.label == "BULL")
  // Now pull both Dart 1 and Dart 2, leaving hidden Dart 3 uncovered right behind Dart 2's old spot!
  _ = pullAroundEng.processFrame(p3OnlyF, timestamp: 6.0)
  _ = pullAroundEng.processFrame(p3OnlyF, timestamp: 6.1)
  let revealedFull = pullAroundEng.processFrame(p3OnlyF, timestamp: 6.6)
  precondition(revealedFull.detected?.hit.label == "BULL" && !revealedFull.boardCleared && pullAroundEng.markers.count == 3,
    "Expected pull-around-occluded Dart 3 to score BULL, got \(String(describing: revealedFull))")
  // Now pull final Dart 3 -> board clears!
  _ = pullAroundEng.processFrame(bgraEmpty, timestamp: 8.0)
  _ = pullAroundEng.processFrame(bgraEmpty, timestamp: 8.1)
  precondition(pullAroundEng.processFrame(bgraEmpty, timestamp: 8.6).boardCleared,
    "Expected boardCleared after pulling final revealed Dart 3")

  // Regression 8 (P0): Pull-around-occluded-dart (partial pull):
  // Dart 1 (DBULL) stays in the board while Dart 2 (BULL) is pulled out, uncovering Dart 3
  // directly behind Dart 2 (~10 mm from Dart 1). Must score Dart 3 without double-scoring Dart 1.
  let partialRevealEng = DartVisionEngine()
  armBGRA(partialRevealEng, bgraEmpty)
  var p1And3Img = p1Img
  drawDart(&p1And3Img, tip: project(11, -3), slope: 0.16, length: 155)
  let p1And3F = DirectBGRAFixture(frame(p1And3Img))
  _ = partialRevealEng.processFrame(p1F, timestamp: 2.0)
  _ = partialRevealEng.processFrame(p1F, timestamp: 2.1)
  precondition(partialRevealEng.processFrame(p1F, timestamp: 2.6).detected?.hit.label == "DBULL")
  _ = partialRevealEng.processFrame(p12F, timestamp: 4.0)
  _ = partialRevealEng.processFrame(p12F, timestamp: 4.1)
  precondition(partialRevealEng.processFrame(p12F, timestamp: 4.6).detected?.hit.label == "BULL")
  // Pull ONLY Dart 2, leaving Dart 1 (DBULL) + newly uncovered Dart 3 (BULL)
  _ = partialRevealEng.processFrame(p1And3F, timestamp: 6.0)
  _ = partialRevealEng.processFrame(p1And3F, timestamp: 6.1)
  let revealedPartial = partialRevealEng.processFrame(p1And3F, timestamp: 6.6)
  precondition(revealedPartial.detected?.hit.label == "BULL" && !revealedPartial.boardCleared && partialRevealEng.markers.count == 3,
    "Expected partial pull-around-occluded Dart 3 to score BULL, got \(String(describing: revealedPartial))")
  // Now pull Dart 1 + Dart 3 -> board clears!
  _ = partialRevealEng.processFrame(bgraEmpty, timestamp: 8.0)
  _ = partialRevealEng.processFrame(bgraEmpty, timestamp: 8.1)
  precondition(partialRevealEng.processFrame(bgraEmpty, timestamp: 8.6).boardCleared,
    "Expected boardCleared after pulling Dart 1 and revealed Dart 3")

  print("Direct-BGRA P0/P1 regressions (no duplicate pull, WB clear, bump-with-dart protection, 2-dart reconcile, spider wire rejection, DBULL forward-overshoot guard, full & partial pull-around-occluded reveal) passed")
#endif
