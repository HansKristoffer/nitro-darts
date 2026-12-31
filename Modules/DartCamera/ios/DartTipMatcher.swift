internal import Foundation

/// Picks newly landed darts out of the network's tip predictions.
///
/// The network finds tips far more reliably than shaft tracing does, but it
/// reports every dart on the board. A tip is new when no tracked dart claims it
/// and the pixels around it changed since the last accepted board.
internal struct DartTipMatcher {
  typealias Point = (x: Double, y: Double)

  struct Match {
    let tip: DartMLTipCandidate
    let mm: (xMm: Double, yMm: Double)
    let changedPixels: Int
  }

  static let minConfidence = 0.25
  /// Repeated views of one dart move its predicted tip by well under 1 mm.
  static let sameTipMm = 2.5
  /// A neighbour can hide a tip and push its prediction along the shaft.
  static let displacedTipMm = 8.0
  /// A standing dart is too short to hide a tip further away than this.
  static let hidingReachMm = 100.0
  static let minChangedPixels = 6
  static let darkBedLuma = 90

  let width, height: Int
  let boardDiameterPx: Double
  /// Unit vector in pixels from a tip towards its flight.
  let flightDirection: Point
  let threshold: Int

  init(width: Int, height: Int, board: DartHomography, boardDiameterPx: Double, threshold: Int) {
    (self.width, self.height, self.boardDiameterPx) = (width, height, boardDiameterPx)
    // Tips point at the camera-near edge of the board, so flights point away.
    let near = board.topBoardDirectionNorm()
    let dx = -near.dx * Double(width), dy = -near.dy * Double(height)
    let length = max(1e-9, hypot(dx, dy))
    flightDirection = (dx / length, dy / length)
    // Dark scenes leave little contrast. The network has already recognised a
    // dart here, so this only has to show that something changed.
    self.threshold = max(10, threshold / 2)
  }

  /// `tracked` holds the board positions of darts still in the board.
  /// `changed` compares one live pixel with the last accepted board, and
  /// `boardLuma` reads that board.
  func newDarts(
    in tips: [DartMLTipCandidate], tracked: [(xMm: Double, yMm: Double)],
    position: (DartMLTipCandidate) -> (xMm: Double, yMm: Double)?,
    minConfidence: Double = Self.minConfidence,
    ignore: (DartMLTipCandidate) -> Bool, boardLuma: (Int, Int) -> Int,
    changed: (Int, Int, Int) -> Bool
  ) -> [Match] {
    var open = tips.compactMap { tip -> Match? in
      guard tip.confidence >= Self.minConfidence, let mm = position(tip),
        hypot(mm.xMm, mm.yMm) <= DartHomography.maxDetectionRadiusMm
      else { return nil }
      return Match(tip: tip, mm: mm, changedPixels: changedPixels(at: tip, boardLuma: boardLuma, changed: changed))
    }
    // Each dart claims at most one tip, nearest pairs first, so a second dart
    // a few millimetres away stays available.
    var waiting = Array(tracked.indices)
    while let claim = waiting.indices.flatMap({ w in
      open.indices.map { o in
        (w, o, hypot(tracked[waiting[w]].xMm - open[o].mm.xMm, tracked[waiting[w]].yMm - open[o].mm.yMm))
      }
    }).filter({ $0.2 <= Self.sameTipMm
      || $0.2 <= Self.displacedTipMm && open[$0.1].changedPixels < Self.minChangedPixels
    }).min(by: { $0.2 < $1.2 }) {
      waiting.remove(at: claim.0)
      open.remove(at: claim.1)
    }
    return open
      .filter {
        $0.tip.confidence >= minConfidence && $0.changedPixels >= Self.minChangedPixels && !ignore($0.tip)
      }
      .sorted { $0.tip.confidence > $1.tip.confidence }
  }

  /// Combines both networks. The arrival network decides whether a dart landed;
  /// the tip network, trained on far more pictures, sharpens where.
  func newDarts(
    arrivals: [DartMLTipCandidate], tips: [DartMLTipCandidate],
    tracked: [(xMm: Double, yMm: Double)], fromEmpty: Bool, minConfidence: Double,
    position: (DartMLTipCandidate) -> (xMm: Double, yMm: Double)?
  ) -> [Match] {
    func distance(_ a: (xMm: Double, yMm: Double), _ b: (xMm: Double, yMm: Double)) -> Double {
      hypot(a.xMm - b.xMm, a.yMm - b.yMm)
    }
    var seen = tips.compactMap { tip in position(tip).map { (tip: tip, mm: $0) } }
    var standing = tracked
    var found: [Match] = []
    // Against the empty board every standing dart looks new, so each claims one.
    var open = arrivals.filter { $0.confidence >= Self.minConfidence }.compactMap { a in position(a).map { (tip: a, mm: $0) } }
    if fromEmpty {
      while let claim = standing.indices.flatMap({ s in open.indices.map { o in (s, o, distance(standing[s], open[o].mm)) } })
        .filter({ $0.2 <= Self.displacedTipMm }).min(by: { $0.2 < $1.2 }) {
        standing.remove(at: claim.0)
        open.remove(at: claim.1)
      }
    }
    for arrival in open {
      guard hypot(arrival.mm.xMm, arrival.mm.yMm) <= DartHomography.maxDetectionRadiusMm else { continue }
      let nearest = seen.indices.min { distance(seen[$0].mm, arrival.mm) < distance(seen[$1].mm, arrival.mm) }
      if let nearest, distance(seen[nearest].mm, arrival.mm) <= Self.displacedTipMm {
        // Independent errors: the middle is closer than either on its own.
        let tip = seen.remove(at: nearest).tip
        let blend = DartMLTipCandidate(
          normX: (arrival.tip.normX + tip.normX) / 2, normY: (arrival.tip.normY + tip.normY) / 2,
          confidence: max(tip.confidence, arrival.tip.confidence))
        guard let mm = position(blend) else { continue }
        found.append(Match(tip: blend, mm: mm, changedPixels: Self.minChangedPixels))
      } else if !fromEmpty, tracked.contains(where: { distance($0, arrival.mm) <= Self.hidingReachMm }) {
        // A standing dart nearby may hide the tip from the tip network. Without
        // one, or while a hand pulls darts, both have to see it. The app marks
        // unsure scores for review.
        found.append(Match(tip: arrival.tip, mm: arrival.mm, changedPixels: Self.minChangedPixels))
      }
    }
    return found.filter { $0.tip.confidence >= minConfidence }.sorted { $0.tip.confidence > $1.tip.confidence }
  }

  /// Counts changes at the point. A black point vanishes against a black bed,
  /// so there the barrel right behind it may prove the arrival instead.
  private func changedPixels(
    at tip: DartMLTipCandidate, boardLuma: (Int, Int) -> Int, changed: (Int, Int, Int) -> Bool
  ) -> Int {
    let reach = max(4, Int(boardDiameterPx * 0.012))
    let cx = min(width - 1, max(0, Int(tip.normX * Double(width))))
    let cy = min(height - 1, max(0, Int(tip.normY * Double(height))))
    func count(from: Int, to: Int, across limit: Int) -> Int {
      let span = max(-from, to, limit) * 3 / 2
      var total = 0
      for y in max(0, cy - span)...min(height - 1, cy + span) {
        for x in max(0, cx - span)...min(width - 1, cx + span) {
          let dx = Double(x - cx), dy = Double(y - cy)
          let along = dx * flightDirection.x + dy * flightDirection.y
          let across = abs(dx * flightDirection.y - dy * flightDirection.x)
          guard along >= Double(from), along <= Double(to), across <= Double(limit) else { continue }
          if changed(x, y, threshold) { total += 1 }
        }
      }
      return total
    }
    let point = count(from: -reach, to: reach, across: reach)
    guard point < Self.minChangedPixels, boardLuma(cx, cy) < Self.darkBedLuma else { return point }
    let barrel = count(from: reach, to: reach * 6, across: reach * 2)
    return barrel >= reach * reach * 3 ? barrel : point
  }

  /// Follows the changed pixels from a tip towards the flight. Removal tracking
  /// and the overlay need the shaft; the score only depends on the tip.
  func tail(from tip: DartMLTipCandidate, changed: (Int, Int, Int) -> Bool) -> Point {
    let x0 = tip.normX * Double(width), y0 = tip.normY * Double(height)
    let steps = max(20, Int(boardDiameterPx * 0.11))
    var best = (score: -1, x: x0, y: y0)
    for degrees in stride(from: -60.0, through: 60, by: 3) {
      let a = degrees * .pi / 180
      let dx = flightDirection.x * cos(a) - flightDirection.y * sin(a)
      let dy = flightDirection.x * sin(a) + flightDirection.y * cos(a)
      var hits = 0, end = 0
      for step in 1...steps {
        let x = Int(x0 + dx * Double(step * 2)), y = Int(y0 + dy * Double(step * 2))
        guard x >= 0, x < width, y >= 0, y < height else { break }
        if changed(x, y, threshold) { hits += 1 }
        if hits * 2 >= step { end = step }
      }
      // Prefer the camera axis when two directions explain the pixels equally.
      let score = hits * 10 - Int(abs(degrees) / 6)
      if score > best.score {
        let length = Double(max(12, end) * 2)
        best = (score, x0 + dx * length, y0 + dy * length)
      }
    }
    return (min(Double(width), max(0, best.x)), min(Double(height), max(0, best.y)))
  }
}
