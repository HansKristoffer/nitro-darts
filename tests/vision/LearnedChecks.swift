internal import Foundation

#if !LEGACY
/// How the engine uses the tip network. The stub reports the true tips, so
/// these cover the decisions around the network rather than its accuracy.
func runLearnedChecks(pack: (DartFrameBuffer) -> any DartFrameSource) {
  final class Network: DartMLTipDetecting {
    let isReady = true
    var tips: [DartMLTipCandidate] = []
    func detectTips(from source: any DartFrameSource) -> [DartMLTipCandidate]? { tips }
    func see(_ points: [(Double, Double)], confidence: Double = 0.85) {
      tips = points.map { x, y in
        let p = project(x, y)
        return DartMLTipCandidate(normX: p.normX, normY: p.normY, confidence: confidence)
      }
    }
  }
  func require(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    guard condition() else {
      print("FAIL learned detection at line \(line): \(message)")
      exit(1)
    }
  }
  let weights = "Modules/DartCamera/Resources/DartArrival.bin"
  guard let arrival = DartArrivalModel.load(URL(fileURLWithPath: weights)) else { fatalError("Cannot read \(weights)") }
  let bytes = try! Data(contentsOf: URL(fileURLWithPath: weights))
  require(DartArrivalModel(data: bytes.dropLast(2)) == nil, "Loaded cut-off weights")
  let empty = renderBoard()
  let reference = frame(empty)
  func darts(_ points: [(Double, Double)]) -> [UInt8] {
    var image = empty
    for (x, y) in points { drawDart(&image, tip: project(x, y), slope: x / 360, length: 170) }
    return image
  }

  for direct in [false, true] {
    func start() -> (DartVisionEngine, Network) {
      let engine = DartVisionEngine(), network = Network()
      engine.mlTipDetector = network
      arm(engine, reference, anchors)
      return (engine, network)
    }
    func observe(_ engine: DartVisionEngine, _ image: [UInt8], at time: Double, seconds: Double = 3) -> [(String, Double)] {
      let buffer = frame(image)
      let source: any DartFrameSource = direct ? pack(buffer) : buffer
      var events: [(String, Double)] = []
      for i in 0..<Int(seconds * 30) {
        let result = engine.processFrame(source, timestamp: time + Double(i) / 30)
        if let marker = result.detected { events.append((marker.hit.label, Double(i) / 30)) }
        if result.boardCleared { events.append(("clear", Double(i) / 30)) }
      }
      return events
    }

    // A whole visit, including two darts that land together, and its removal.
    let (engine, network) = start()
    network.see([(0, -103)])
    let first = observe(engine, darts([(0, -103)]), at: 2)
    require(first.map(\.0) == ["T20"], "\(first)")
    require(first[0].1 < 0.3, "A clear dart should not wait for the full settle: \(first)")
    network.see([(0, -103), (0, 166), (-103, 0)])
    let all = darts([(0, -103), (0, 166), (-103, 0)])
    require(observe(engine, all, at: 6).map(\.0).sorted() == ["D3", "T11"], "Darts landing together")
    network.see([])
    require(observe(engine, empty, at: 10).map(\.0) == ["clear"], "Removal")

    // The network alone may confirm a dart. Its stored shaft must follow the
    // flight, or removal tracking looks at bare board and drops the dart.
    network.see([(40, 60)])
    require(observe(engine, darts([(40, 60)]), at: 14).count == 1, "Next visit")
    let marker = engine.markers[0]
    require(marker.tailNormY > marker.tipNormY + 0.05, "Shaft points away from the flight")
    require(observe(engine, darts([(40, 60)]), at: 18).isEmpty && engine.visibleCount == 1, "Standing dart lost")

    // A shaft that the network does not recognise is reported, never scored.
    let shadow = darts([(40, 60), (-74, -45)])
    require(observe(engine, shadow, at: 22).isEmpty, "Scored an unconfirmed shaft")
    require(engine.detectorState == "unread_dart", "Hidden dart not reported: \(engine.detectorState)")
    network.see([(40, 60), (-74, -45)])
    require(observe(engine, shadow, at: 26).map(\.0) == ["S9"], "Dart not scored once visible")
    require(engine.detectorState == "armed", "Stale hidden-dart report")

    // A tip the network imagines on an unchanged board is not a dart.
    let (idle, imagined) = start()
    imagined.see([(0, -103)])
    require(observe(idle, darts([(100, 100)]), at: 2).allSatisfy { $0.0 != "T20" }, "Scored without evidence")

    // A hand resting on the board must not score, even with a confident tip.
    let (busy, held) = start()
    var hand = darts([(0, -103)])
    for y in 150..<480 {
      for x in 380..<760 {
        let p = (y * width + x) * 3
        (hand[p], hand[p + 1], hand[p + 2]) = (205, 150, 125)
      }
    }
    held.see([(0, -103), (-60, -80)])
    require(observe(busy, hand, at: 2, seconds: 1).isEmpty, "Scored under a hand")

    // Lights on or off: recover on a bare board, never absorb a visible dart.
    // Uneven light cannot be cancelled by a global colour transform.
    func relit(_ image: [UInt8]) -> [UInt8] {
      var out = image
      for y in 0..<height {
        for x in 0..<width {
          for k in 0..<3 {
            let i = (y * width + x) * 3 + k
            out[i] = UInt8(clamping: Int(image[i]) * (x < 640 ? 65 : 150) / 100 + (y < 360 ? 0 : 35))
          }
        }
      }
      return out
    }
    let (lamp, eyes) = start()
    eyes.see([(0, 166)])
    _ = observe(lamp, relit(darts([(0, 166)])), at: 2, seconds: 6)
    require(lamp.emptyReference?.rgb == empty, "Absorbed a dart into the empty board")
    let (relamp, clear) = start()
    require(observe(relamp, relit(empty), at: 2, seconds: 8).isEmpty, "Lighting scored")
    require(relamp.emptyReference?.rgb == relit(empty), "Still waiting for a manual recapture: \(relamp.lastDetectionReason)")
    // The same change during a visit must not trap it in `pull_darts`.
    let (visit, watcher) = start()
    let three = [(0.0, -103.0), (0, 166), (-103, 0)]
    watcher.see(three)
    require(observe(visit, darts(three), at: 2).count == 3, "Visit before relighting")
    _ = observe(visit, relit(darts(three)), at: 6)
    require(visit.visibleCount == 3, "Relighting removed standing darts")
    watcher.see([])
    require(observe(visit, relit(empty), at: 10, seconds: 8).map(\.0) == ["clear"], "Visit stuck after relighting")
    clear.see([(0, -103)])
    require(observe(relamp, relit(darts([(0, -103)])), at: 12).map(\.0) == ["T20"], "Scoring after relighting")
  }
  // Which network decides. The drawn darts are too crude for the arrival
  // network, so these feed its answers in directly.
  let matcher = DartTipMatcher(
    width: width, height: height, board: board, boardDiameterPx: 650, threshold: 28)
  func score(
    arrivals: [(Double, Double, Double)], tips: [(Double, Double)], standing: [(Double, Double)] = [], fromEmpty: Bool = false
  ) -> [String] {
    func candidate(_ x: Double, _ y: Double, _ confidence: Double) -> DartMLTipCandidate {
      let p = project(x, y)
      return DartMLTipCandidate(normX: p.normX, normY: p.normY, confidence: confidence)
    }
    return matcher.newDarts(
      arrivals: arrivals.map(candidate), tips: tips.map { candidate($0.0, $0.1, 0.8) },
      tracked: standing.map { (xMm: $0.0, yMm: $0.1) }, fromEmpty: fromEmpty, minConfidence: 0.25,
      position: { board.normToBoard(normX: $0.normX, normY: $0.normY) }
    ).map { DartBoardScorer.score(id: 0, xMm: $0.mm.xMm, yMm: $0.mm.yMm, normX: 0, normY: 0, confidence: 1, diffPixels: 0).label }
  }
  let t20 = (0.0, -103.0), t11 = (-103.0, 0.0)
  require(score(arrivals: [(-40, -95, 0.6)], tips: [t20], standing: [t20]) == ["T5"], "Hidden tip not placed")
  require(score(arrivals: [(-103, 0, 0.6)], tips: [t20], standing: [t20]).isEmpty, "No dart near enough to hide this tip")
  require(score(arrivals: [(-40, -95, 0.2)], tips: [t20], standing: [t20]).isEmpty, "Guessed a hidden tip")
  require(score(arrivals: [(-103, 0, 0.9)], tips: []).isEmpty, "One network placed a first dart")
  require(score(arrivals: [(-40, -95, 0.9)], tips: [t20], standing: [t20], fromEmpty: true).isEmpty, "Hand scored during a pull")
  require(score(arrivals: [(-103, 0, 0.3)], tips: [t11]) == ["T11"], "Two networks agree")
  require(score(arrivals: [], tips: [t20, t11], standing: [t20]).isEmpty, "Scored an imagined tip")
  require(score(arrivals: [(-104, 0, 0.9)], tips: [(-111, 0)]) == ["S11"], "Networks not averaged")
  require(score(arrivals: [(0, -100, 0.9), (-103, 0, 0.9)], tips: [t20, t11], standing: [t20], fromEmpty: true) == ["T11"],
    "Scored a standing dart again")
  print("Learned visits, arrivals, early scoring, hidden-dart reports, hand and lighting checks passed")
}
#endif
