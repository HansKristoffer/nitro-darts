internal import Foundation

#if canImport(CoreVideo)
  internal import CoreVideo
#endif

/// The capture queue keeps only the newest source for manual commands. Reading
/// the motion grid never creates a full RGB or luminance image.
internal protocol DartFrameSource {
  var width: Int { get }
  var height: Int { get }
  func motionLuma(_ grid: DartMotionGrid) -> [UInt8]?
  func fullResolution() -> DartFrameBuffer?
}

/// Precompute which samples lie on the board, including its surround. Each
/// tile covers 10x10 samples, matching the local motion threshold.
internal struct DartMotionGrid {
  struct Sample {
    let x, y, tile: Int
  }
  let samples: [Sample]
  let tileCount: Int

  init(width: Int, height: Int, mask: [Bool]) {
    // Keep the original motion sample positions. Rounding up skips
    // low-contrast points near the bottom doubles at 720p.
    let step = max(1, width / 480)
    let tile = 10 * step
    let across = (width + tile - 1) / tile
    tileCount = across * ((height + tile - 1) / tile)
    var points = [Sample]()
    for y in stride(from: 0, to: height, by: step) {
      for x in stride(from: 0, to: width, by: step) where mask[y * width + x] {
        points.append(Sample(x: x, y: y, tile: (y / tile) * across + x / tile))
      }
    }
    samples = points
  }

  func sampleBGRA(_ bytes: UnsafePointer<UInt8>, bytesPerRow: Int) -> [UInt8] {
    samples.map { sample in
      let p = sample.y * bytesPerRow + sample.x * 4
      let r = Int(bytes[p + 2])
      let g = Int(bytes[p + 1])
      let b = Int(bytes[p])
      return UInt8((r * 77 + g * 150 + b * 29) >> 8)
    }
  }

  func motion(_ current: [UInt8], from previous: [UInt8]) -> (global: Double, local: Double) {
    var counts = [Int](repeating: 0, count: tileCount)
    var moved = 0
    for i in samples.indices where abs(Int(current[i]) - Int(previous[i])) > 18 {
      moved += 1
      counts[samples[i].tile] += 1
    }
    return (Double(moved) / Double(max(1, samples.count)), Double(counts.max() ?? 0) / 100)
  }
}

#if canImport(CoreVideo)
  internal struct DartCameraFrame: DartFrameSource {
    private let pixelBuffer: CVPixelBuffer
    let width, height: Int

    init?(_ pixelBuffer: CVPixelBuffer) {
      width = CVPixelBufferGetWidth(pixelBuffer)
      height = CVPixelBufferGetHeight(pixelBuffer)
      guard width > 16, height > 16,
        CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA
      else { return nil }
      self.pixelBuffer = pixelBuffer
    }

    private func withBytes<T>(_ read: (UnsafePointer<UInt8>, Int) -> T) -> T? {
      guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
      defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
      guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
      return read(base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(pixelBuffer))
    }

    func motionLuma(_ grid: DartMotionGrid) -> [UInt8]? {
      withBytes { grid.sampleBGRA($0, bytesPerRow: $1) }
    }

    func fullResolution() -> DartFrameBuffer? {
      withBytes { DartFrameBuffer(width: width, height: height, bgra: $0, bytesPerRow: $1) }
    }
  }
#endif

internal struct DartFrameBuffer: Sendable, DartFrameSource {
  let width: Int
  let height: Int
  /// Interleaved RGB bytes (3 * width * height)
  let rgb: [UInt8]
  /// Precomputed luma bytes (width * height)
  let luma: [UInt8]

  func motionLuma(_ grid: DartMotionGrid) -> [UInt8]? {
    grid.samples.map { luma[$0.y * width + $0.x] }
  }

  func fullResolution() -> DartFrameBuffer? { self }

  init(width srcWidth: Int, height srcHeight: Int, bgra ptr: UnsafePointer<UInt8>, bytesPerRow: Int) {
    let count = srcWidth * srcHeight
    var rgbBytes = [UInt8](repeating: 0, count: count * 3)
    var lumaBytes = [UInt8](repeating: 0, count: count)
    for y in 0..<srcHeight {
      let rowOffset = y * bytesPerRow
      for x in 0..<srcWidth {
        let p = rowOffset + x * 4
        let b = Int(ptr[p])
        let g = Int(ptr[p + 1])
        let r = Int(ptr[p + 2])
        let i = y * srcWidth + x
        rgbBytes[i * 3] = UInt8(r)
        rgbBytes[i * 3 + 1] = UInt8(g)
        rgbBytes[i * 3 + 2] = UInt8(b)
        lumaBytes[i] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
      }
    }
    self.init(width: srcWidth, height: srcHeight, rgb: rgbBytes, luma: lumaBytes)
  }

  init(width: Int, height: Int, rgb: [UInt8], luma: [UInt8]) {
    self.width = width
    self.height = height
    self.rgb = rgb
    self.luma = luma
  }

  /// A median over sparse samples resists local changes from the dart itself.
  func brightnessShift(from other: DartFrameBuffer) -> Int {
    var histogram = [Int](repeating: 0, count: 511)
    var samples = 0
    for i in stride(from: 0, to: luma.count, by: 251) {
      histogram[Int(luma[i]) - Int(other.luma[i]) + 255] += 1
      samples += 1
    }
    var cumulative = 0
    for (i, count) in histogram.enumerated() {
      cumulative += count
      if cumulative > samples / 2 { return i - 255 }
    }
    return 0
  }

  func changed(at i: Int, from other: DartFrameBuffer, shift: Int, threshold: Int) -> Bool {
    let p = i * 3
    return abs(Int(rgb[p]) - Int(other.rgb[p]) - shift) >= threshold
      || abs(Int(rgb[p + 1]) - Int(other.rgb[p + 1]) - shift) >= threshold
      || abs(Int(rgb[p + 2]) - Int(other.rgb[p + 2]) - shift) >= threshold
  }
}
