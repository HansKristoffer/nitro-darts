internal import Foundation

internal enum DartBoardScorer {
  static let innerBullRadiusMm = 6.35
  static let outerBullRadiusMm = 15.9
  static let innerTrebleRadiusMm = 99.0
  static let outerTrebleRadiusMm = 107.0
  static let innerDoubleRadiusMm = 162.0
  static let outerDoubleRadiusMm = 170.0

  /// Standard steel-tip board clockwise from 20 (top = -90 deg)
  static let sectorOrder: [Int] = [
    20, 1, 18, 4, 13, 6, 10, 15, 2, 17,
    3, 19, 7, 16, 8, 11, 14, 9, 12, 5,
  ]

  /// Smallest change of position that could alter the score, in millimetres.
  static func wireDistance(x: Double, y: Double) -> Double {
    let r = hypot(x, y)
    let rings = [
      innerBullRadiusMm, outerBullRadiusMm, innerTrebleRadiusMm,
      outerTrebleRadiusMm, innerDoubleRadiusMm, outerDoubleRadiusMm,
    ]
    let radial = rings.map { abs($0 - r) }.min()!
    guard r > outerBullRadiusMm && r <= outerDoubleRadiusMm else { return radial }
    let offset = atan2(x, -y).remainder(dividingBy: .pi / 10)
    return min(radial, r * sin(.pi / 20 - abs(offset)))
  }

  static func score(
    id: Int,
    xMm: Double,
    yMm: Double,
    normX: Double,
    normY: Double,
    confidence: Double,
    diffPixels: Int
  ) -> DartHitEvent {
    let rMm = hypot(xMm, yMm)
    // Angle in degrees where 0 = top (12 o'clock / center of 20), increasing clockwise
    var angleDeg = atan2(yMm, xMm) * 180.0 / Double.pi + 90.0
    if angleDeg < 0 { angleDeg += 360.0 }
    if angleDeg >= 360.0 { angleDeg -= 360.0 }

    let segment: Int
    let multiplier: Int
    let label: String
    let points: Int

    if rMm <= innerBullRadiusMm {
      segment = 25
      multiplier = 2
      points = 50
      label = "DBULL"
    } else if rMm <= outerBullRadiusMm {
      segment = 25
      multiplier = 1
      points = 25
      label = "BULL"
    } else if rMm > outerDoubleRadiusMm {
      segment = 0
      multiplier = 0
      points = 0
      label = "MISS"
    } else {
      let shifted = (angleDeg + 9.0).truncatingRemainder(dividingBy: 360.0)
      let sectorIndex = max(0, min(19, Int(floor(shifted / 18.0))))
      let seg = sectorOrder[sectorIndex]
      segment = seg
      if rMm >= innerTrebleRadiusMm && rMm <= outerTrebleRadiusMm {
        multiplier = 3
        points = seg * 3
        label = "T\(seg)"
      } else if rMm >= innerDoubleRadiusMm && rMm <= outerDoubleRadiusMm {
        multiplier = 2
        points = seg * 2
        label = "D\(seg)"
      } else {
        multiplier = 1
        points = seg
        label = "S\(seg)"
      }
    }

    return DartHitEvent(
      id: Double(id),
      label: label,
      segment: Double(segment),
      multiplier: Double(multiplier),
      score: Double(points),
      xMm: xMm,
      yMm: yMm,
      rMm: rMm,
      angleDeg: angleDeg,
      normX: normX,
      normY: normY,
      confidence: confidence,
      diffPixels: Double(diffPixels)
    )
  }
}
