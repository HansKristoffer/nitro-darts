internal import Foundation

/// Runs the arrival network on the part of the board that changed.
internal struct DartArrivalDetector {
  let model: DartArrivalModel
  let width, height: Int
  let ringWidthPx: Double

  init(model: DartArrivalModel, width: Int, height: Int, board: DartHomography) {
    (self.model, self.width, self.height) = (model, width, height)
    let ring = stride(from: 0.0, to: 360, by: 15).compactMap { degrees -> Double? in
      let a = degrees * .pi / 180
      return board.boardToNorm(xMm: 170 * cos(a), yMm: 170 * sin(a)).map { $0.normX * Double(width) }
    }
    ringWidthPx = max(1, (ring.max() ?? 0) - (ring.min() ?? 0))
  }

  /// Tips that are in the current view but not in `before`, best first. Empty
  /// for a change the size of a hand, nil when hardly anything changed. `after`
  /// and `before` return the pixel of each view at the same spot; `before` is
  /// already aligned and relit.
  func arrivals(
    bounds: DartPixelRect, onBoard: (Int, Int) -> Bool,
    after: (Int, Int) -> (Int, Int, Int), before: (Int, Int) -> (Int, Int, Int)
  ) -> [DartMLTipCandidate]? {
    let raw = ringWidthPx / DartArrivalModel.boardWidth
    var scale = abs(raw - 1) < 0.1 ? 1 : raw
    let step = DartArrivalModel.stride, side = 40 * scale
    func fit(_ area: DartPixelRect) -> (minX: Double, minY: Double, columns: Int, rows: Int)? {
      let minX = max(0, Double(area.minX) - side), maxX = min(Double(width), Double(area.maxX) + side)
      // Shafts lean out over the far edge of the board.
      let minY = max(0, Double(area.minY) - side * 3), maxY = min(Double(height), Double(area.maxY) + side * 1.4)
      let columns = (Int((maxX - minX) / scale) + step - 1) / step * step
      let rows = (Int((maxY - minY) / scale) + step - 1) / step * step
      return columns * rows <= DartArrivalModel.maxInputArea ? (minX, minY, columns, rows) : nil
    }
    // Uneven light or a sagging camera changes the whole board a little. A dart
    // changes a small part of it a lot, so raise the bar until one part is left.
    var fitted: (minX: Double, minY: Double, columns: Int, rows: Int)?
    for threshold in [22, 34, 50, 70] where fitted == nil {
      guard let changed = changedArea(
        bounds: bounds, threshold: threshold, onBoard: onBoard, after: after, before: before)
      else {
        if threshold == 22 { return nil }
        break
      }
      fitted = fit(changed)
    }
    if fitted == nil {
      // Otherwise look at the whole board, at a coarser scale when needed.
      let area = Double(bounds.width + Int(2 * side)) * Double(bounds.height + Int(4.4 * side))
      scale = max(scale, (area / (Double(DartArrivalModel.maxInputArea) * 0.85)).squareRoot())
      fitted = fit(bounds)
    }
    guard let (minX, minY, columns, rows) = fitted else { return [] }

    var input = [Float](repeating: 0, count: columns * rows * 6)
    for row in 0..<rows {
      let sy = minY + (Double(row) + 0.5) * scale - 0.5
      for column in 0..<columns {
        let sx = minX + (Double(column) + 0.5) * scale - 0.5
        let at = (row * columns + column) * 6
        store(sample(sx, sy, after), in: &input, at: at)
        store(sample(sx, sy, before), in: &input, at: at + 3)
      }
    }
    return model.peaks(input: input, width: columns, height: rows).compactMap { peak in
      let x = (minX + peak.x * scale) / Double(width), y = (minY + peak.y * scale) / Double(height)
      guard x >= 0, x <= 1, y >= 0, y <= 1 else { return nil }
      return DartMLTipCandidate(normX: x, normY: y, confidence: peak.confidence)
    }
  }

  private func store(_ value: SIMD3<Float>, in input: inout [Float], at: Int) {
    input[at] = value.x / 255 - 0.5
    input[at + 1] = value.y / 255 - 0.5
    input[at + 2] = value.z / 255 - 0.5
  }

  private func sample(_ x: Double, _ y: Double, _ pixel: (Int, Int) -> (Int, Int, Int)) -> SIMD3<Float> {
    func read(_ x: Int, _ y: Int) -> SIMD3<Float> {
      let (r, g, b) = pixel(min(width - 1, max(0, x)), min(height - 1, max(0, y)))
      return SIMD3(Float(r), Float(g), Float(b))
    }
    let x0 = Int(floor(x)), y0 = Int(floor(y))
    let fx = Float(x - Double(x0)), fy = Float(y - Double(y0))
    if fx < 0.01 && fy < 0.01 { return read(x0, y0) }
    let top = read(x0, y0) * (1 - fx) + read(x0 + 1, y0) * fx
    let bottom = read(x0, y0 + 1) * (1 - fx) + read(x0 + 1, y0 + 1) * fx
    return top * (1 - fy) + bottom * fy
  }

  /// Bounds of the blocks that changed, ignoring lone noisy pixels.
  private func changedArea(
    bounds: DartPixelRect, threshold: Int, onBoard: (Int, Int) -> Bool,
    after: (Int, Int) -> (Int, Int, Int), before: (Int, Int) -> (Int, Int, Int)
  ) -> DartPixelRect? {
    let block = max(8, Int(ringWidthPx / 80)), spacing = max(1, block / 8)
    var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
    for top in stride(from: bounds.minY, to: bounds.maxY, by: block) {
      for left in stride(from: bounds.minX, to: bounds.maxX, by: block) {
        var count = 0
        for y in stride(from: top, to: min(bounds.maxY, top + block), by: spacing) {
          for x in stride(from: left, to: min(bounds.maxX, left + block), by: spacing) where onBoard(x, y) {
            let (r, g, b) = after(x, y), (r0, g0, b0) = before(x, y)
            if max(abs(r - r0), abs(g - g0), abs(b - b0)) >= threshold { count += 1 }
          }
        }
        // A quarter of a block: thin dark points still pass, sensor noise does not.
        guard count >= 12 else { continue }
        (minX, minY) = (min(minX, left), min(minY, top))
        (maxX, maxY) = (max(maxX, left + block), max(maxY, top + block))
      }
    }
    return maxX < 0 ? nil : DartPixelRect(minX: minX, minY: minY, maxX: min(width, maxX), maxY: min(height, maxY))
  }
}
