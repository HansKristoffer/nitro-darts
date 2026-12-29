internal import Foundation

/// Work in scanlines running across the shaft. Wide flights and scattered
/// differences must not pull the fitted axis away from the point.
internal struct DartTipDetector {
  struct Detection {
    let x, y, tailX, tailY, quality: Double
    let pixels: Int
  }

  private struct Run {
    let row: Int
    let centre: Double
    let width: Int
    var previous: Int?
    var support = 1
  }

  private struct Line {
    let slope, intercept: Double
    func x(_ row: Int) -> Double { intercept + slope * Double(row) }

    init?(_ runs: [Run]) {
      guard runs.count >= 4 else { return nil }
      var sx = 0.0
      var sy = 0.0
      var syy = 0.0
      var sxy = 0.0
      for run in runs {
        let y = Double(run.row)
        sx += run.centre
        sy += y
        syy += y * y
        sxy += y * run.centre
      }
      let n = Double(runs.count)
      guard n * syy > sy * sy else { return nil }
      slope = (n * sxy - sx * sy) / (n * syy - sy * sy)
      intercept = (sx - slope * sy) / n
    }
  }

  private let current, baseline: DartFrameBuffer
  private let transpose, reverse: Bool
  private let rows, columns: Int
  private let scale: Double
  private let threshold: Int
  private let shift: Int

  init(current: DartFrameBuffer, baseline: DartFrameBuffer, board: DartHomography, threshold: Int, shift: Int)
  {
    self.current = current
    self.baseline = baseline
    self.threshold = threshold
    let direction = board.topBoardDirectionNorm()
    let dx = direction.dx * Double(current.width)
    let dy = direction.dy * Double(current.height)
    transpose = abs(dx) > abs(dy)
    reverse = (transpose ? dx : dy) > 0
    rows = transpose ? current.width : current.height
    columns = transpose ? current.height : current.width
    let a = board.anchorPoints[1]
    let b = board.anchorPoints[3]
    let diameter = hypot(
      (a.normX - b.normX) * Double(current.width), (a.normY - b.normY) * Double(current.height))
    scale = min(3, max(0.45, diameter / 600))
    self.shift = shift
  }

  private func index(_ column: Int, _ row: Int) -> Int {
    let y = reverse ? rows - 1 - row : row
    return transpose ? column * current.width + y : y * current.width + column
  }

  private func point(_ column: Double, _ row: Double) -> (Double, Double) {
    let y = reverse ? Double(rows) - row : row
    return transpose
      ? (y / Double(current.width), column / Double(current.height))
      : (column / Double(current.width), y / Double(current.height))
  }

  /// Connect thin runs across small holes from wires, highlights and dark beds.
  /// Only look a few rows back, bounding work even on a noisy frame.
  private func shaft(_ mask: [Bool]) -> [Run] {
    var runs = [Run]()
    let maxWidth = Int(23 * scale)
    let gap = max(1, Int(scale * 2))
    let maxSkip = max(3, Int(scale * 6))
    var best = 0
    for row in 0..<rows {
      let rowStart = runs.count
      var x = 0
      while x < columns {
        if !mask[index(x, row)] {
          x += 1
          continue
        }
        let start = x
        var end = x
        while x < columns && x - end <= gap + 1 {
          if mask[index(x, row)] { end = x }
          x += 1
        }
        let width = end - start + 1
        guard width >= max(2, Int(2.5 * scale)), width <= maxWidth else { continue }
        var run = Run(row: row, centre: Double(start + end + 1) / 2, width: width)
        var j = rowStart
        while j > 0 && rowStart - j < 100 {
          j -= 1
          let prev = runs[j]
          let skip = row - prev.row
          if skip > maxSkip { break }
          if prev.support >= run.support && abs(prev.centre - run.centre) <= Double(skip) * 1.25 + 2 * scale {
            run.previous = j
            run.support = prev.support + 1
          }
        }
        if runs.isEmpty || run.support > runs[best].support { best = runs.count }
        runs.append(run)
      }
    }
    guard !runs.isEmpty, runs[best].support >= max(12, Int(30 * scale)) else { return [] }
    var chain = [Run]()
    var next: Int? = best
    while let i = next {
      chain.append(runs[i])
      next = runs[i].previous
    }
    return chain.reversed()
  }

  func detect(mask: [Bool]) -> Detection? {
    let chain = shaft(mask)
    guard var line = Line(chain) else { return nil }
    var inliers = chain
    for tolerance in [5.0, 2.5, 1.6] {
      let next = chain.filter { abs($0.centre - line.x($0.row)) <= max(1, tolerance * scale) }
      guard let fit = Line(next) else { return nil }
      line = fit
      inliers = next
    }
    guard let first = inliers.first, let last = inliers.last,
      abs(line.slope) < 1.3, inliers.count >= max(12, Int(26 * scale)),
      inliers.count * 2 > last.row - first.row
    else { return nil }

    // A flat strip of uniform width (e.g. a shifted wire) lacks the transition
    // between the thin point, wider barrel and shaft.
    guard let narrow = inliers.map(\.width).min(), let wide = inliers.map(\.width).max(),
      wide > narrow + 1
    else { return nil }

    // Start in a dense section to ignore isolated highlights. Follow the
    // narrow point even when it falls below the strong foreground threshold.
    guard
      let start = inliers.indices.first(where: { i in
        i + 4 < inliers.count && inliers[i + 3].row - inliers[i].row <= 4
          && inliers[i + 4].row - inliers[i + 3].row <= max(4, Int(8 * scale))
      })
    else { return nil }
    var tip = inliers[start].row
    let half = max(1, Int(1.6 * scale))
    let flank = max(3, Int(4 * scale))
    let minDarkening = max(7, threshold / 3)
    let stop = max(0, tip - Int(65 * scale))
    var weakRows = 0
    for row in stride(from: tip - 1, through: stop, by: -1) {
      let x = Int(floor(line.x(row)))
      guard x >= flank && x + flank < columns else { break }
      let sides = (Int(current.luma[index(x - flank, row)]) + Int(current.luma[index(x + flank, row)])) / 2
      var dark = 0
      var strong = 0
      for column in (x - half)...(x + half) {
        let i = index(column, row)
        if mask[i] { strong += 1 }
        let luma = Int(current.luma[i])
        let delta = Int(baseline.luma[i]) + shift - luma
        if delta >= minDarkening && (sides - luma >= 7 || delta >= threshold * 2) { dark += 1 }
      }
      let narrowChange = strong >= half + 1 && (!mask[index(x - flank, row)] || !mask[index(x + flank, row)])
      if dark >= half + 1 || narrowChange {
        tip = row
        weakRows = 0
      } else {
        weakRows += 1
        if weakRows >= 4 { break }
      }
    }
    let (x, y) = point(line.x(tip), Double(tip))
    let (tx, ty) = point(line.x(last.row), Double(last.row) + 0.5)
    let support = Double(inliers.count) / Double(last.row - first.row + 1)
    let headWidth = inliers[start...].prefix(5).map(\.width).min() ?? wide
    let visiblePoint = tip < inliers[start].row - 1 || Double(headWidth) <= 5 * scale
    let quality = min(visiblePoint ? 0.95 : 0.6, support * min(1, Double(inliers.count) / (65 * scale)))
    return Detection(
      x: x, y: y, tailX: tx, tailY: ty, quality: quality,
      pixels: inliers.reduce(0) { $0 + $1.width })
  }
}
