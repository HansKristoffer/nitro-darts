internal import Foundation

#if canImport(CoreVideo)
  internal import CoreVideo
#endif

internal struct DartFrameBuffer: Sendable {
  let width: Int
  let height: Int
  /// Interleaved RGB bytes (3 * width * height)
  let rgb: [UInt8]
  /// Precomputed luma bytes (width * height)
  let luma: [UInt8]

  #if canImport(CoreVideo)
    init?(pixelBuffer: CVPixelBuffer) {
      CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

      guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
      let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
      let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
      let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
      guard srcWidth > 16, srcHeight > 16 else { return nil }

      let count = srcWidth * srcHeight
      var rgbBytes = [UInt8](repeating: 0, count: count * 3)
      var lumaBytes = [UInt8](repeating: 0, count: count)
      let ptr = base.assumingMemoryBound(to: UInt8.self)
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
  #endif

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
