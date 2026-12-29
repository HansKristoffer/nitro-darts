internal import Foundation

/// Four image-space landmarks, ordered from board to flight. The model
/// estimates distances along a detected shaft, not the board coordinates.
internal struct DartPose: Sendable {
  struct Point: Codable, Sendable {
    let x, y: Double
  }
  let tip, barrel, shaft, flight: Point
  var points: [Point] { [tip, barrel, shaft, flight] }
}

internal struct DartPoseModel: Decodable, Sendable {
  let version: Int
  let prior: [Double]
  let layers: [[[Float]]]

  static func load(_ url: URL) -> Self? {
    guard let data = try? Data(contentsOf: url),
      let model = try? JSONDecoder().decode(Self.self, from: data),
      model.version == 1, model.prior.count == 4, model.layers.count == 3 else { return nil }
    var inputs = 640
    for (layer, count) in zip(model.layers, [48, 24, 4]) {
      guard layer.count == count, layer.allSatisfy({ $0.count == inputs + 1 }) else { return nil }
      inputs = count
    }
    return model
  }

  // Feature order and normalization must match tools/pose/train.py.
  func predict(rgb: [UInt8], roi: DartPixelRect, origin: DartPose.Point, end: DartPose.Point) -> DartPose? {
    let dx = end.x - origin.x, dy = end.y - origin.y
    guard roi.area > 0, hypot(dx, dy) >= 30, rgb.count == roi.area * 3 else { return nil }
    var features: [Float] = []
    features.reserveCapacity(640)
    for row in -8..<72 {
      let t = Double(row) / 56
      var green: Float = 0
      for column in [-4, -2, -1, 0, 1, 2, 4] {
        let u = Double(column) / 64
        // Match training-time edge padding when the context beyond a flight
        // is cropped. The four predicted landmarks must still be visible.
        let x = min(roi.maxX - 1, max(roi.minX, Int(floor(origin.x + t * dx - u * dy))))
        let y = min(roi.maxY - 1, max(roi.minY, Int(floor(origin.y + t * dy + u * dx))))
        let i = ((y - roi.minY) * roi.width + x - roi.minX) * 3
        let r = Float(rgb[i]), g = Float(rgb[i + 1]), b = Float(rgb[i + 2])
        features.append((0.30 * r + 0.59 * g + 0.11 * b - 128) / 128)
        if column == 0 { green = (g - r) / 128 }
      }
      features.append(green)
    }
    for (index, layer) in layers.enumerated() {
      features = layer.map { weights in
        var sum = weights[features.count]
        for j in features.indices { sum += weights[j] * features[j] }
        return index == 2 ? sum : max(0, sum)
      }
    }
    let offsets = prior.indices.map { prior[$0] + Double(features[$0]) / 10 }
    guard abs(offsets[0]) <= 0.10, offsets[1] > offsets[0] + 0.04,
      offsets[2] > offsets[1] + 0.15, offsets[3] > offsets[2] + 0.10,
      offsets[3] < 1.26 else { return nil }
    let p = offsets.map { DartPose.Point(x: origin.x + dx * $0, y: origin.y + dy * $0) }
    guard p.allSatisfy({ $0.x >= Double(roi.minX) && $0.x < Double(roi.maxX)
      && $0.y >= Double(roi.minY) && $0.y < Double(roi.maxY) }) else { return nil }
    return DartPose(tip: p[0], barrel: p[1], shaft: p[2], flight: p[3])
  }
}
