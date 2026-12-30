internal import Foundation
internal import Dispatch

#if !LEGACY
// Complete automatic sequences: no Detect Now or empty-board recapture is
// allowed to rescue a failed arrival, removal, or subsequent visit.
func runRecoveryChecks(pack: (DartFrameBuffer) -> any DartFrameSource) {
  func require(_ condition: @autoclosure () -> Bool, _ message: String = "",
               line: Int = #line) {
    guard condition() else {
      print("FAIL recovery regression at line \(line): \(message)")
      exit(1)
    }
  }
  let empty = renderBoard()
  let reference = frame(empty)
  var dart = empty
  drawDart(&dart, tip: project(-74, -45), slope: -0.18, length: 170)

  for direct in [false, true] {
    func source(_ image: [UInt8]) -> any DartFrameSource {
      let buffer = frame(image)
      return direct ? pack(buffer) : buffer
    }
    func observe(_ engine: DartVisionEngine, _ image: [UInt8], at time: Double,
                 frames: Int = 100) -> [String] {
      let input = source(image)
      var events: [String] = []
      for i in 0..<frames {
        let result = engine.processFrame(input, timestamp: time + Double(i) / 30)
        if let marker = result.detected { events.append(marker.hit.label) }
        if result.boardCleared { events.append("clear") }
      }
      return events
    }

    // Same physical dart, with brightness changes over either the entire dart
    // or just its barrel/shaft. A collar must not become a second entry point.
    for mode in 0..<8 {
      let engine = DartVisionEngine()
      arm(engine, reference, anchors)
      require(observe(engine, dart, at: 2) == ["S9"])
      var altered = dart
      for y in 0..<height {
        for x in 0..<width {
          let p = (y * width + x) * 3
          guard (0..<3).contains(where: { dart[p + $0] != empty[p + $0] }) else { continue }
          let partial = Double(y) > project(-74, -45).normY * Double(height) + Double((mode - 4) * 25 + 15)
          if mode < 4 || partial {
            for k in 0..<3 {
              altered[p + k] = UInt8(clamping: Int(dart[p + k]) + (mode < 4 ? (mode + 1) * 25 : 70))
            }
          }
        }
      }
      let duplicateEvents = observe(engine, altered, at: 6)
      require(duplicateEvents.isEmpty && engine.markers.count == 1,
        "Appearance change \(mode), BGRA=\(direct): \(duplicateEvents)")
      require(observe(engine, empty, at: 10) == ["clear"])
      require(observe(engine, dart, at: 14) == ["S9"], "Next visit must rearm")
    }

    final class BarrelTip: DartMLTipDetecting {
      let isReady = true
      let tip: DartMLTipCandidate
      init(_ marker: DartVisionMarker) {
        tip = DartMLTipCandidate(
          normX: (marker.tipNormX + marker.tailNormX) / 2,
          normY: (marker.tipNormY + marker.tailNormY) / 2, confidence: 0.98)
      }
      func detectTips(from source: any DartFrameSource) -> [DartMLTipCandidate]? { [tip] }
    }
    let hybrid = DartVisionEngine()
    arm(hybrid, reference, anchors)
    require(observe(hybrid, dart, at: 2) == ["S9"])
    hybrid.mlTipDetector = BarrelTip(hybrid.markers[0])
    var reflective = dart
    for i in 0..<(width * height) {
      let p = i * 3
      guard (0..<3).contains(where: { dart[p + $0] != empty[p + $0] }) else { continue }
      for k in 0..<3 { reflective[p + k] = UInt8(clamping: Int(dart[p + k]) + 50) }
    }
    require(observe(hybrid, reflective, at: 6).isEmpty && hybrid.markers.count == 1,
      "A confident ML barrel proposal bypassed shaft association")
    require(observe(hybrid, empty, at: 10) == ["clear"])

    // A visible chromatic dart with practically unchanged luminance. Manual
    // detection used to find it, while automatic arrival AND removal stalled.
    var colored = empty
    for i in 0..<(width * height) {
      let p = i * 3
      guard (0..<3).contains(where: { dart[p + $0] != empty[p + $0] }) else { continue }
      let shift = min(90, min(255 - Int(empty[p]), Int(empty[p + 1]) * 150 / 77))
      colored[p] = UInt8(Int(empty[p]) + shift)
      colored[p + 1] = UInt8(clamping: Int(empty[p + 1]) - shift * 77 / 150)
    }
    require(zip(frame(colored).luma, reference.luma).allSatisfy { abs(Int($0) - Int($1)) <= 1 })
    for manualAdvance in [false, true] {
      let engine = DartVisionEngine()
      arm(engine, reference, anchors)
      require(observe(engine, colored, at: 2) == ["S9"], "RGB arrival audit failed")
      require(observe(engine, colored, at: 6).isEmpty, "RGB audit duplicated a dart")
      if manualAdvance { engine.resetVisit() }
      require(observe(engine, empty, at: 10) == (manualAdvance ? [] : ["clear"]),
        "RGB removal audit failed")
      require(engine.markers.isEmpty && engine.detectorState == "armed")
      require(observe(engine, colored, at: 14) == ["S9"])
      require(engine.emptyReference?.rgb == empty, "Recovery absorbed a dart into the reference")
    }
    let transient = DartVisionEngine()
    arm(transient, reference, anchors)
    require(observe(transient, colored, at: 2, frames: 3).isEmpty)
    require(observe(transient, empty, at: 2.1).isEmpty, "Transient colour change scored")

    // Tip proximity alone cannot reject two close but visibly separate shafts.
    for separation in [4.0, 7.0] {
      let engine = DartVisionEngine()
      arm(engine, reference, anchors)
      var group = empty
      drawDart(&group, tip: project(0, 0), slope: -0.35, length: 170)
      require(observe(engine, group, at: 2) == ["DBULL"])
      drawDart(&group, tip: project(separation, 0), slope: 0.35, length: 170)
      let expected = separation < 6.35 ? "DBULL" : "BULL"
      require(observe(engine, group, at: 6) == [expected], "Distinct nearby shaft rejected")
      require(engine.markers.count == 2)
    }

    let diagnostic = DartVisionEngine()
    arm(diagnostic, reference, anchors)
    require(observe(diagnostic, dart, at: 2) == ["S9"])
    var saved: DartTrainingDiagnostic?
    diagnostic.onTrainingDiagnostic = { saved = $0 }
    diagnostic.beginReferenceCapture { _ in }
    guard let saved else { fatalError("Recapture discarded diagnostic evidence") }
    require(saved.empty.rgb == empty && saved.before.rgb == dart && saved.current.rgb == dart)
    require(saved.markers.count == 1 && saved.present == [true] && saved.state == "armed")
    let files = try! saved.files(session: "test", camera: "Brio 500") { Data($0.rgb.prefix(12)) }
    require(files.count == 4 && files["throw.labels.json"] == nil)
    let metadata = try! JSONSerialization.jsonObject(with: files["diagnostic.json"]!) as! [String: Any]
    require(metadata["reason"] as? String == "reference_recapture")
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = DartTrainingStore(root: root) { fatalError($0) }
    store.capture(saved, camera: "Brio 500") { Data($0.rgb.prefix(12)) }
    let done = DispatchSemaphore(value: 0)
    store.correct(id: 1, label: "BULL") { done.signal() }
    require(done.wait(timeout: .now() + 5) == .success)
    let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!
    let names = entries.compactMap { ($0 as? URL)?.lastPathComponent }
    require(names.contains("diagnostic.json") && !names.contains("throw.labels.json"))
  }
  print("RGB/BGRA colour recovery, appearance-change deduplication, close shafts and recapture diagnostics passed")
}
#endif
