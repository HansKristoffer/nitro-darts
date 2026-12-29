internal import Foundation

/// Fit the observed centres of the 40 coloured beds. Ring colour alone repeats
/// every 36 degrees, so manual taps take precedence over the upright assumption.
internal struct DartRingCalibration {
  private struct Blob {
    let x, y: Double
    let red: Bool
    let area: Int
  }

  private let blobs: [Blob]
  private let width, height: Double

  init(_ frame: DartFrameBuffer) {
    // Subsample for colour regions only. Tip detection uses every pixel.
    let step = max(1, frame.width / 900)
    let w = frame.width / step
    let h = frame.height / step
    width = Double(frame.width) / Double(step)
    height = Double(frame.height) / Double(step)
    var mask = [UInt8](repeating: 0, count: w * h)
    for y in 1..<(h - 1) {
      for x in 1..<(w - 1) {
        let i = (y * frame.width + x) * step * 3
        let r = Int(frame.rgb[i])
        let g = Int(frame.rgb[i + 1])
        let b = Int(frame.rgb[i + 2])
        if r > 70 && r - g > 32 && r - b > 25 { mask[y * w + x] = 1 }
        if g > 52 && g - r > 18 && g - b > 8 { mask[y * w + x] = 2 }
      }
    }

    var found = [Blob]()
    var queue = [Int]()
    // Leave the border zero so every queued pixel has four neighbours.
    let offsets = [-w, -1, 1, w]
    for i in mask.indices where mask[i] != 0 {
      let colour = mask[i]
      queue.removeAll(keepingCapacity: true)
      queue.append(i)
      mask[i] = 0
      var head = 0
      var sx = 0
      var sy = 0
      while head < queue.count {
        let p = queue[head]
        head += 1
        sx += p % w
        sy += p / w
        for offset in offsets where mask[p + offset] == colour {
          mask[p + offset] = 0
          queue.append(p + offset)
        }
      }
      guard head >= max(6, w * h / 30000), head < w * h / 80 else { continue }
      let halfPixel = 0.5 / Double(step)
      found.append(
        Blob(
          x: Double(sx) / Double(head) + halfPixel,
          y: Double(sy) / Double(head) + halfPixel, red: colour == 1, area: head))
    }
    blobs = Array(found.sorted { $0.area > $1.area }.prefix(100))
  }

  private static func centre(_ id: Int) -> (Double, Double) {
    let angle = Double(id % 20) * .pi / 10
    // Centroid of an 18-degree annular sector lies slightly inside its midline.
    let r = (id < 20 ? 166.0 : 103.0) * sin(.pi / 20) / (.pi / 20)
    return (r * sin(angle), -r * cos(angle))
  }

  private func fit(_ matches: [Int: Blob]) -> DartHomography? {
    let ids = matches.keys.sorted()
    return DartHomography.fit(
      image: ids.map { (matches[$0]!.x / width, matches[$0]!.y / height) },
      board: ids.map(Self.centre))
  }

  private func matches(_ h: DartHomography, tolerance: Double) -> [Int: Blob] {
    var best = [Int: Blob]()
    var errors = [Int: Double]()
    for blob in blobs {
      guard let (x, y) = h.normToBoard(normX: blob.x / width, normY: blob.y / height) else { continue }
      let sector = (Int((atan2(x, -y) * 10 / .pi).rounded()) + 20) % 20
      guard blob.red == (sector % 2 == 0) else { continue }
      let id = sector + (hypot(x, y) < 135 ? 20 : 0)
      let (cx, cy) = Self.centre(id)
      let distance = hypot(cx - x, cy - y)
      if distance < (errors[id] ?? tolerance) {
        errors[id] = distance
        best[id] = blob
      }
    }
    return best
  }

  func refine(_ seed: DartHomography) -> DartHomography? {
    var h = seed
    for tolerance in [18.0, 7.0, 3.0] {
      let beds = matches(h, tolerance: tolerance)
      guard beds.count >= 20, beds.keys.filter({ $0 < 20 }).count >= 8,
        beds.keys.filter({ $0 >= 20 }).count >= 8,
        let fitted = fit(beds)
      else { return nil }
      h = fitted
    }
    return h
  }

  func automatic() -> DartHomography? {
    // Locate the red bull surrounded by a concentric, larger green region.
    let greens = blobs.filter { !$0.red }
    var best: DartHomography?
    var bestCount = 0
    for bull in blobs
    where bull.red
      && greens.contains(where: {
        $0.area > 2 * bull.area && $0.area < 10 * bull.area && hypot($0.x - bull.x, $0.y - bull.y) < 3
      })
    {
      // Each double has a same-colour treble on its ray through the bull.
      let doubles = blobs.filter { outer in
        let x = outer.x - bull.x
        let y = outer.y - bull.y
        let length = hypot(x, y)
        return length > 25
          && blobs.contains { inner in
            let u = inner.x - bull.x
            let v = inner.y - bull.y
            let t = (x * u + y * v) / (length * length)
            return inner.red == outer.red && t > 0.42 && t < 0.79 && abs(x * v - y * u) / length < 4
          }
      }
      func candidates(_ sector: Int) -> [Blob] {
        let (dx, dy) = Self.centre(sector)
        func alignment(_ b: Blob) -> Double {
          let x = b.x - bull.x
          let y = b.y - bull.y
          return (x * dx + y * dy) / hypot(x, y)
        }
        return Array(
          doubles.filter { $0.red == (sector % 2 == 0) && alignment($0) > 125 }
            .sorted { alignment($0) > alignment($1) }.prefix(3))
      }
      let right = candidates(5)
      let bottom = candidates(10)
      let left = candidates(15)
      for a in candidates(0) {
        for b in right {
          for c in bottom {
            for d in left {
              guard let seed = fit([0: a, 5: b, 10: c, 15: d]),
                let h = refine(seed)
              else { continue }
              let count = matches(h, tolerance: 2.5).count
              if count > bestCount && count >= 24 {
                best = h
                bestCount = count
              }
            }
          }
        }
      }
    }
    return best
  }
}
