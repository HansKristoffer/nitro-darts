internal import Foundation

/// Retain sampled board luminance, never camera-owned CVPixelBuffers. Keep at
/// most two intermediate full-resolution plateaus for rapid throws.
internal struct DartFrameHistory {
  struct Sample {
    let time: TimeInterval
    let luma: [UInt8]
    let motion: Double
  }
  private(set) var samples: [Sample] = []
  private var quietFrames = 0
  private var candidate: (TimeInterval, DartFrameBuffer)?
  private var interrupted: [(TimeInterval, DartFrameBuffer)] = []

  mutating func record(_ luma: [UInt8], time: TimeInterval, motion: Double,
                       moving: Bool, settling: Bool, source: any DartFrameSource) {
    if let last = samples.last, time < last.time || last.luma.count != luma.count {
      self = Self()
    }
    while let first = samples.first, time - first.time > 2 || samples.count >= 64 {
      samples.removeFirst()
    }
    samples.append(Sample(time: time, luma: luma, motion: motion))
    if moving {
      if let candidate, time - candidate.0 < 0.35 {
        interrupted.append(candidate)
        if interrupted.count > 2 { interrupted.removeFirst() }
      }
      candidate = nil
      quietFrames = 0
    } else if settling {
      quietFrames += 1
      if quietFrames == 3, let frame = source.fullResolution() { candidate = (time, frame) }
    }
  }

  mutating func nextInterrupted(at time: TimeInterval) -> (time: TimeInterval, frame: DartFrameBuffer)? {
    candidate = nil
    quietFrames = 0
    while !interrupted.isEmpty {
      let (timestamp, frame) = interrupted.removeFirst()
      if time - timestamp <= 2 { return (timestamp, frame) }
    }
    return nil
  }

  var hasInterrupted: Bool { !interrupted.isEmpty }

  mutating func finishMotion() {
    quietFrames = 0
    interrupted.removeAll()
    candidate = nil
  }

  /// A transient hand, camera flash or bounce must not become a historical
  /// score. Require changed samples along the actual shaft to persist.
  func supports(_ marker: DartVisionMarker, earlier: DartFrameBuffer,
                baseline: [UInt8], grid: DartMotionGrid) -> Bool {
    guard let current = samples.last, current.luma.count == grid.sampleCount,
      baseline.count == grid.sampleCount else { return false }
    let recent = samples.suffix(4).filter { current.time - $0.time < 0.18 }
    guard recent.count >= 2 else { return false }
    let tx = marker.tipNormX * Double(grid.width), ty = marker.tipNormY * Double(grid.height)
    let dx = marker.tailNormX * Double(grid.width) - tx
    let dy = marker.tailNormY * Double(grid.height) - ty
    let length = hypot(dx, dy)
    guard length >= 25 else { return false }
    let radius = max(4, Double(grid.step) * 2)
    var supported = 0, changed = 0
    for i in grid.pixelIndices.indices {
      let x = Double(grid.xs[i]) - tx, y = Double(grid.ys[i]) - ty
      let along = (x * dx + y * dy) / length
      guard along >= 0, along < length, abs(x * dy - y * dx) <= radius * length else { continue }
      let original = Int(baseline[i])
      let before = Int(earlier.luma[grid.pixelIndices[i]])
      guard abs(before - original) > 22 else { continue }
      changed += 1
      var votes = 0
      for sample in recent {
        let now = Int(sample.luma[i])
        if abs(now - original) > 18 && abs(now - before) < 30 { votes += 1 }
      }
      if votes * 2 > recent.count { supported += 1 }
    }
    return supported >= 8 && supported * 2 >= changed
  }
}
