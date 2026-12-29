internal import CoreVideo
internal import Foundation

internal struct DartFrameBuffer: Sendable {
  let width: Int
  let height: Int
  /// Interleaved RGB bytes (3 * width * height)
  let rgb: [UInt8]
  /// Precomputed luma bytes (width * height)
  let luma: [UInt8]

  init?(pixelBuffer: CVPixelBuffer, targetWidth: Int = 480) {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
    let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
    let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
    let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
    guard srcWidth > 16, srcHeight > 16 else { return nil }

    let outW = min(targetWidth, srcWidth)
    let outH = max(16, Int(round(Double(srcHeight) * Double(outW) / Double(srcWidth))))
    let count = outW * outH

    var rgbBytes = [UInt8](repeating: 0, count: count * 3)
    var lumaBytes = [UInt8](repeating: 0, count: count)

    let ptr = base.assumingMemoryBound(to: UInt8.self)
    let scaleX = Double(srcWidth) / Double(outW)
    let scaleY = Double(srcHeight) / Double(outH)

    for y in 0..<outH {
      let sy = min(srcHeight - 1, Int(Double(y) * scaleY))
      let rowOffset = sy * bytesPerRow
      let dstRow = y * outW
      for x in 0..<outW {
        let sx = min(srcWidth - 1, Int(Double(x) * scaleX))
        let p = rowOffset + sx * 4
        let b = ptr[p]
        let g = ptr[p + 1]
        let r = ptr[p + 2]

        let idx = dstRow + x
        let rgbIdx = idx * 3
        rgbBytes[rgbIdx] = r
        rgbBytes[rgbIdx + 1] = g
        rgbBytes[rgbIdx + 2] = b
        lumaBytes[idx] = UInt8((Int(r) * 77 + Int(g) * 150 + Int(b) * 29) >> 8)
      }
    }

    self.width = outW
    self.height = outH
    self.rgb = rgbBytes
    self.luma = lumaBytes
  }

  init(width: Int, height: Int, rgb: [UInt8], luma: [UInt8]) {
    self.width = width
    self.height = height
    self.rgb = rgb
    self.luma = luma
  }
}
