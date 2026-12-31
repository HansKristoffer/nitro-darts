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
    let step = max(1, frame.width / 540)
    let w = frame.width / step
    let h = frame.height / step
    width = Double(frame.width) / Double(step)
    height = Double(frame.height) / Double(step)
    var mask = [UInt8](repeating: 0, count: w * h)
    frame.rgb.withUnsafeBufferPointer { rgbPtr in
      mask.withUnsafeMutableBufferPointer { mPtr in
        guard let rb = rgbPtr.baseAddress, let mb = mPtr.baseAddress else { return }
        let fw = frame.width
        for y in 1..<(h - 1) {
          let srcRow = y * step * fw
          let dstRow = y * w
          for x in 1..<(w - 1) {
            let i = (srcRow + x * step) * 3
            let r = Int(rb[i])
            let g = Int(rb[i + 1])
            let b = Int(rb[i + 2])
            if r > 70 && r - g > 32 && r - b > 25 {
              mb[dstRow + x] = 1
            } else if g > 52 && g - r > 18 && g - b > 8 {
              mb[dstRow + x] = 2
            }
          }
        }
      }
    }
    blobs = Self.extractBlobs(mask: &mask, w: w, h: h, step: step)
  }

  /// Sample directly from a raw BGRA camera buffer without allocating a full RGB frame.
  init(bgra: UnsafePointer<UInt8>, width frameWidth: Int, height frameHeight: Int, bytesPerRow: Int) {
    let step = max(1, frameWidth / 540)
    let w = frameWidth / step
    let h = frameHeight / step
    width = Double(frameWidth) / Double(step)
    height = Double(frameHeight) / Double(step)
    var mask = [UInt8](repeating: 0, count: w * h)
    mask.withUnsafeMutableBufferPointer { mPtr in
      guard let mb = mPtr.baseAddress else { return }
      for y in 1..<(h - 1) {
        let srcRow = y * step * bytesPerRow
        let dstRow = y * w
        for x in 1..<(w - 1) {
          let p = srcRow + ((x * step) << 2)
          let b = Int(bgra[p])
          let g = Int(bgra[p + 1])
          let r = Int(bgra[p + 2])
          if r > 70 && r - g > 32 && r - b > 25 {
            mb[dstRow + x] = 1
          } else if g > 52 && g - r > 18 && g - b > 8 {
            mb[dstRow + x] = 2
          }
        }
      }
    }
    blobs = Self.extractBlobs(mask: &mask, w: w, h: h, step: step)
  }

  private static func extractBlobs(mask: inout [UInt8], w: Int, h: Int, step: Int) -> [Blob] {
    var found = [Blob]()
    var queue = [Int]()
    queue.reserveCapacity(1024)
    let minArea = max(6, w * h / 30000)
    let maxArea = w * h / 80
    let halfPixel = 0.5 / Double(step)
    let total = w * h

    mask.withUnsafeMutableBufferPointer { mPtr in
      guard let mb = mPtr.baseAddress else { return }
      for i in 0..<total {
        let colour = mb[i]
        if colour == 0 { continue }
        queue.removeAll(keepingCapacity: true)
        queue.append(i)
        mb[i] = 0
        var head = 0
        var sx = 0
        var sy = 0
        while head < queue.count {
          let p = queue[head]
          head += 1
          let py = p / w
          sx += p - py * w
          sy += py
          let n1 = p - w
          if mb[n1] == colour { mb[n1] = 0; queue.append(n1) }
          let n2 = p - 1
          if mb[n2] == colour { mb[n2] = 0; queue.append(n2) }
          let n3 = p + 1
          if mb[n3] == colour { mb[n3] = 0; queue.append(n3) }
          let n4 = p + w
          if mb[n4] == colour { mb[n4] = 0; queue.append(n4) }
        }
        if head >= minArea && head < maxArea {
          found.append(
            Blob(
              x: Double(sx) / Double(head) + halfPixel,
              y: Double(sy) / Double(head) + halfPixel,
              red: colour == 1,
              area: head))
        }
      }
    }
    return Array(found.sorted { $0.area > $1.area }.prefix(100))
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

  private func matches(_ h: DartHomography, tolerance: Double, swapped: Bool = false) -> [Int: Blob] {
    var best = [Int: Blob]()
    var errors = [Int: Double]()
    for blob in blobs {
      guard let (x, y) = h.normToBoard(normX: blob.x / width, normY: blob.y / height) else { continue }
      let sector = (Int((atan2(x, -y) * 10 / .pi).rounded()) + 20) % 20
      guard blob.red == (sector % 2 == (swapped ? 1 : 0)) else { continue }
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
    return refineWithQuality(seed)?.homography
  }

  /// Refines a known calibration seed against the 40 coloured scoring beds and
  /// returns both the fitted homography and how many beds matched tightly (<= 2.5 mm).
  /// Players turn the number ring to spread wear. One step puts green under the
  /// 20, so try the swapped colours when the usual ones do not fit.
  func refineWithQuality(_ seed: DartHomography) -> (homography: DartHomography, matchedBeds: Int)? {
    return refine(seed, swapped: false) ?? refine(seed, swapped: true)
  }

  private func refine(_ seed: DartHomography, swapped: Bool) -> (homography: DartHomography, matchedBeds: Int)? {
    var h = seed
    for tolerance in [18.0, 7.0, 3.0] {
      let beds = matches(h, tolerance: tolerance, swapped: swapped)
      guard beds.count >= 20, beds.keys.filter({ $0 < 20 }).count >= 8,
        beds.keys.filter({ $0 >= 20 }).count >= 8,
        let fitted = fit(beds)
      else { return nil }
      h = fitted
    }
    let matchedBeds = matches(h, tolerance: 2.5, swapped: swapped).count
    return (h, matchedBeds)
  }

  /// A steep camera skews the ring, so four beds a quarter turn apart may not
  /// lie a quarter turn apart in the picture. Try more directions until one fits.
  func automatic() -> DartHomography? {
    for step in 0..<10 {
      if let h = automatic(lean: Double(step) * .pi / 10) { return h }
    }
    return nil
  }

  private func automatic(lean: Double) -> DartHomography? {
    let greens = blobs.filter { !$0.red }
    var best: DartHomography?
    var bestCount = 0
    for bull in blobs
    where bull.red
      && greens.contains(where: {
        $0.area > 2 * bull.area && $0.area < 10 * bull.area && hypot($0.x - bull.x, $0.y - bull.y) < 3
      })
    {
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
        let (cx, cy) = Self.centre(sector)
        let dx = cx * cos(lean) - cy * sin(lean)
        let dy = cx * sin(lean) + cy * cos(lean)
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
                let h = refine(seed, swapped: false)?.homography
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
