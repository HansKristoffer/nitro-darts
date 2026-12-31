internal import Foundation

/// Reads the printed numbers around the board to find the 20. Ring colours
/// repeat every two sectors, so they cannot tell how the camera is turned.
/// The pictures of the 20 numbers come from tools/arrival/board_numbers.py.
internal struct DartNumberRing: Sendable {
  private static let columns = 24, rows = 16, sector = 30
  private static let shiftX = 5, shiftY = 6
  private static let outerMm = 222.0, cellMm = 1.5
  private let numbers: [[Float]]

  static func load(_ url: URL) -> Self? {
    let size = columns * rows
    guard let data = try? Data(contentsOf: url), data.count == 20 * size else { return nil }
    return Self(numbers: (0..<20).map { n in
      let values = data[data.startIndex + n * size..<data.startIndex + (n + 1) * size].map { Float($0) }
      let mean = values.reduce(0, +) / Float(size)
      let length = values.reduce(Float(0)) { $0 + ($1 - mean) * ($1 - mean) }.squareRoot()
      return values.map { ($0 - mean) / max(length, 1) }
    })
  }

  /// How many sectors clockwise of the calibrated 20 the real 20 sits, or nil
  /// when the numbers cannot be read clearly.
  func sectorsToTwenty(_ h: DartHomography, width: Int, height: Int, luma: (Int, Int) -> Float) -> Int? {
    guard let best = ranked(h, width: width, height: height, luma: luma),
      best.score >= 0.4, best.margin >= 0.05 else { return nil }
    return best.sectors
  }

  func ranked(_ h: DartHomography, width: Int, height: Int, luma: (Int, Int) -> Float)
    -> (sectors: Int, score: Float, margin: Float)?
  {
    let wide = Self.columns + 2 * Self.shiftX, tall = Self.rows + 2 * Self.shiftY
    var totals = [Float](repeating: 0, count: 20)
    var seen = 0
    for place in 0..<20 {
      var patch = [Float]()
      patch.reserveCapacity(wide * tall)
      sampling: for row in 0..<tall {
        for column in 0..<wide {
          var sum: Float = 0
          for (u, v) in [(0.25, 0.25), (0.75, 0.25), (0.25, 0.75), (0.75, 0.75)] {
            let r = Self.outerMm + (Double(Self.shiftY - row) - v) * Self.cellMm
            let degrees = Double(place) * 18 + (Double(column - wide / 2) + u) * 18 / Double(Self.sector)
            let angle = degrees * .pi / 180
            guard let p = h.boardToNorm(xMm: r * sin(angle), yMm: -r * cos(angle)),
              (0..<1).contains(p.normX), (0..<1).contains(p.normY) else { break sampling }
            sum += luma(Int(p.normX * Double(width)), Int(p.normY * Double(height)))
          }
          patch.append(sum / 4)
        }
      }
      // Numbers outside the picture say nothing. The rest can still decide.
      guard patch.count == wide * tall else { continue }
      seen += 1
      let likeness = numbers.map { Self.likeness(patch, wide: wide, to: $0) }
      for sectors in 0..<20 { totals[sectors] += likeness[(place - sectors + 20) % 20] }
    }
    guard seen >= 10 else { return nil }
    let order = totals.indices.sorted { totals[$0] > totals[$1] }
    return (order[0], totals[order[0]] / Float(seen), (totals[order[0]] - totals[order[1]]) / Float(seen))
  }

  /// Best normalized correlation over small shifts. The number ring stands off
  /// the board, so a number moves a little with the viewing angle.
  private static func likeness(_ patch: [Float], wide: Int, to number: [Float]) -> Float {
    var best: Float = 0
    for dy in 0...(2 * shiftY) {
      for dx in 0...(2 * shiftX) {
        var sum: Float = 0, squares: Float = 0, cross: Float = 0
        for row in 0..<rows {
          let from = (dy + row) * wide + dx
          for column in 0..<columns {
            let value = patch[from + column]
            sum += value
            squares += value * value
            cross += value * number[row * columns + column]
          }
        }
        let spread = squares - sum * sum / Float(columns * rows)
        if spread > 1 { best = max(best, cross / spread.squareRoot()) }
      }
    }
    return best
  }
}
