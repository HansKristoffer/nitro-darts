internal import Foundation

// Replays recorded webcam sessions, streamed by replay.py, through the engine
// exactly as the camera host drives it. stdin carries one JSON command a line;
// a "frame" command is followed by width*height*4 BGRA bytes.
struct Command: Decodable {
  let op: String
  var width: Int?, height: Int?
  var name: String?
  var tips: [[Double]]?
  var anchors: [[Double]]?
  var hold: Double?
}

final class RecordedFrame: DartFrameSource {
  let width, height: Int
  let bytes: [UInt8]
  let tips: [DartMLTipCandidate]
  init(width: Int, height: Int, bytes: [UInt8], tips: [DartMLTipCandidate]) {
    (self.width, self.height, self.bytes, self.tips) = (width, height, bytes, tips)
  }
  func withBGRA<T>(_ read: (UnsafePointer<UInt8>, Int) -> T) -> T? {
    bytes.withUnsafeBufferPointer { read($0.baseAddress!, width * 4) }
  }
  func motionLuma(_ grid: DartMotionGrid) -> [UInt8]? {
    withBGRA { grid.sampleBGRA($0, bytesPerRow: $1) }
  }
  func fullResolution() -> DartFrameBuffer? {
    withBGRA { DartFrameBuffer(width: width, height: height, bgra: $0, bytesPerRow: $1) }
  }
}

/// Predictions are computed ahead of time from the shipped network. The engine
/// also asks about decoded copies (reference, buffered views), so match pixels.
final class RecordedTips: DartMLTipDetecting {
  var isReady: Bool { true }
  private var known: [UInt64: [DartMLTipCandidate]] = [:]
  private func key(_ count: Int, _ pixel: (Int) -> (UInt8, UInt8, UInt8)) -> UInt64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for i in stride(from: 0, to: count, by: 997) {
      let (r, g, b) = pixel(i)
      for v in [r, g, b] { hash = (hash ^ UInt64(v)) &* 1_099_511_628_211 }
    }
    return hash
  }
  func remember(_ f: RecordedFrame) {
    known[key(f.width * f.height) { (f.bytes[$0 * 4 + 2], f.bytes[$0 * 4 + 1], f.bytes[$0 * 4]) }] = f.tips
  }
  func detectTips(from source: any DartFrameSource) -> [DartMLTipCandidate]? {
    if let f = source as? RecordedFrame { return f.tips }
    guard let f = source.fullResolution() else { return nil }
    return known[key(f.width * f.height) { (f.rgb[$0 * 3], f.rgb[$0 * 3 + 1], f.rgb[$0 * 3 + 2]) }]
  }
}

func readBytes(_ count: Int) -> [UInt8] {
  [UInt8](unsafeUninitializedCapacity: count) { buffer, done in
    done = fread(buffer.baseAddress!, 1, count, stdin)
    precondition(done == count, "Truncated frame")
  }
}
func emit(_ fields: [String: Any]) {
  let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
  print(String(decoding: data, as: UTF8.self))
}

let useML = !CommandLine.arguments.contains("--no-ml")
let pose = CommandLine.arguments.firstIndex(of: "--pose")
  .flatMap { DartPoseModel.load(URL(fileURLWithPath: CommandLine.arguments[$0 + 1])) }
let arrival = CommandLine.arguments.firstIndex(of: "--arrival")
  .flatMap { DartArrivalModel.load(URL(fileURLWithPath: CommandLine.arguments[$0 + 1])) }
setvbuf(stdout, nil, _IOLBF, 0)

final class Player {
  var engine = DartVisionEngine()
  var network = RecordedTips()
  var clock = 0.0
  var shown = 0.0
  var slowest = 0.0

  func step(_ frame: RecordedFrame, _ name: String, _ dt: Double) {
    clock += dt
    let start = DispatchTime.now().uptimeNanoseconds
    let result = engine.processFrame(frame, timestamp: clock)
    slowest = max(slowest, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    if let m = result.detected {
      emit(["event": "hit", "frame": name, "label": m.hit.label, "x": m.hit.xMm, "y": m.hit.yMm,
        "nx": m.tipNormX, "ny": m.tipNormY, "tx": m.tailNormX, "ty": m.tailNormY, "conf": m.hit.confidence, "delay": clock - shown])
    }
    if result.boardCleared { emit(["event": "clear", "frame": name]) }
    if let realign = engine.consumeRealignEvent() {
      emit(["event": "realign", "frame": name, "drift": realign.driftPx])
    }
  }
}
let player = Player()

while let line = readLine() {
  let c = try! JSONDecoder().decode(Command.self, from: Data(line.utf8))
  switch c.op {
  case "start":
    player.engine = DartVisionEngine()
    player.network = RecordedTips()
    if useML { player.engine.mlTipDetector = player.network }
    player.engine.poseModel = pose
    player.engine.arrivalModel = arrival
    player.clock = 0
  case "next_player":
    player.engine.resetVisit()
  case "frame":
    let w = c.width!, h = c.height!
    let tips = (c.tips ?? []).map { DartMLTipCandidate(normX: $0[0], normY: $0[1], confidence: $0[2]) }
    let frame = RecordedFrame(width: w, height: h, bytes: readBytes(w * h * 4), tips: tips)
    player.network.remember(frame)
    player.shown = player.clock
    if let anchors = c.anchors {
      player.step(frame, c.name!, 0.1)
      let ok = player.engine.setCalibrationPoints(anchors.map { CalibrationPoint(normX: $0[0], normY: $0[1]) })
      player.engine.beginReferenceCapture { _ in }
      for _ in 0..<8 { player.step(frame, c.name!, 1.0 / 30) }
      emit(["event": "armed", "ok": ok && player.engine.emptyReference != nil,
        "anchors": player.engine.homography?.anchorPoints.map { [$0.normX, $0.normY] } ?? []])
    }
    player.slowest = 0
    let before = player.clock
    while player.clock - before < (c.hold ?? 2.5) { player.step(frame, c.name!, 1.0 / 30) }
    emit(["event": "settled", "frame": c.name!, "state": player.engine.detectorState, "reason": player.engine.lastDetectionReason,
      "diff": player.engine.lastDiffPixels, "visible": player.engine.visibleCount, "ms": player.slowest])
  default: fatalError("Unknown command \(c.op)")
  }
}
