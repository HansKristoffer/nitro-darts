internal import Foundation

#if canImport(CoreVideo)
  internal import CoreVideo
#endif

internal struct DartPixelRect: Sendable {
  let minX: Int
  let minY: Int
  let maxX: Int // exclusive
  let maxY: Int // exclusive

  var width: Int { max(0, maxX - minX) }
  var height: Int { max(0, maxY - minY) }
  var area: Int { width * height }

  func expanded(by padX: Int, padY: Int, maxWidth: Int, maxHeight: Int) -> DartPixelRect {
    DartPixelRect(
      minX: max(0, minX - padX),
      minY: max(0, minY - padY),
      maxX: min(maxWidth, maxX + padX),
      maxY: min(maxHeight, maxY + padY)
    )
  }

  func union(_ other: DartPixelRect) -> DartPixelRect {
    DartPixelRect(
      minX: min(minX, other.minX),
      minY: min(minY, other.minY),
      maxX: max(maxX, other.maxX),
      maxY: max(maxY, other.maxY)
    )
  }
}

/// The capture queue keeps only the newest source for manual commands. Reading
/// the motion grid or an ROI never creates a full-frame RGB image when BGRA is
/// directly accessible.
internal protocol DartFrameSource {
  var width: Int { get }
  var height: Int { get }
  func motionLuma(_ grid: DartMotionGrid) -> [UInt8]?
  func motionLuma(_ grid: DartMotionGrid, into buffer: inout [UInt8]) -> Bool
  func withBGRA<T>(_ read: (UnsafePointer<UInt8>, Int) -> T) -> T?
  func fullResolution() -> DartFrameBuffer?
}

extension DartFrameSource {
  func motionLuma(_ grid: DartMotionGrid, into buffer: inout [UInt8]) -> Bool {
    guard let samples = motionLuma(grid) else { return false }
    buffer = samples
    return true
  }

  func withBGRA<T>(_ read: (UnsafePointer<UInt8>, Int) -> T) -> T? {
    return nil
  }
}

/// Precompute which samples lie on the board, including its surround. Each
/// tile covers 10x10 samples, matching the local motion threshold.
internal struct DartMotionGrid {
  let width: Int
  let height: Int
  let step: Int
  let xs: [Int32]
  let ys: [Int32]
  let pixelIndices: [Int]
  let tiles: [Int32]
  let tileCount: Int
  let sampleCount: Int

  init(width: Int, height: Int, mask: [Bool]) {
    self.width = width
    self.height = height
    // Keep the original motion sample positions. Rounding up skips
    // low-contrast points near the bottom doubles at 720p.
    let step = max(1, width / 480)
    self.step = step
    let tile = 10 * step
    let across = (width + tile - 1) / tile
    tileCount = across * ((height + tile - 1) / tile)

    var xsArr = [Int32]()
    var ysArr = [Int32]()
    var idxArr = [Int]()
    var tileArr = [Int32]()
    xsArr.reserveCapacity((width / step) * (height / step) / 2)
    ysArr.reserveCapacity((width / step) * (height / step) / 2)
    idxArr.reserveCapacity((width / step) * (height / step) / 2)
    tileArr.reserveCapacity((width / step) * (height / step) / 2)

    mask.withUnsafeBufferPointer { mPtr in
      guard let mBase = mPtr.baseAddress else { return }
      for y in stride(from: 0, to: height, by: step) {
        let rowOffset = y * width
        let tileRow = (y / tile) * across
        for x in stride(from: 0, to: width, by: step) {
          let idx = rowOffset + x
          if mBase[idx] {
            xsArr.append(Int32(x))
            ysArr.append(Int32(y))
            idxArr.append(idx)
            tileArr.append(Int32(tileRow + x / tile))
          }
        }
      }
    }

    self.xs = xsArr
    self.ys = ysArr
    self.pixelIndices = idxArr
    self.tiles = tileArr
    self.sampleCount = idxArr.count
  }

  /// Fused single-pass BGRA sampling + motion diff against `previous` into `out`.
  /// Eliminates a full second pass over all motion samples on every idle video frame.
  func sampleAndMotionBGRA(
    _ bytes: UnsafePointer<UInt8>,
    bytesPerRow: Int,
    from previous: [UInt8],
    into out: inout [UInt8],
    tileCounts: inout [Int32]
  ) -> (global: Double, local: Double) {
    let n = sampleCount
    if out.count != n { out = [UInt8](repeating: 0, count: n) }
    if tileCounts.count != tileCount {
      tileCounts = [Int32](repeating: 0, count: tileCount)
    } else {
      tileCounts.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else { return }
        for i in 0..<tileCount { base[i] = 0 }
      }
    }

    var moved = 0
    var maxTile: Int32 = 0

    xs.withUnsafeBufferPointer { xPtr in
      ys.withUnsafeBufferPointer { yPtr in
        tiles.withUnsafeBufferPointer { tPtr in
          previous.withUnsafeBufferPointer { pPtr in
            out.withUnsafeMutableBufferPointer { oPtr in
              tileCounts.withUnsafeMutableBufferPointer { cPtr in
                guard
                  let xb = xPtr.baseAddress,
                  let yb = yPtr.baseAddress,
                  let tb = tPtr.baseAddress,
                  let pb = pPtr.baseAddress,
                  let ob = oPtr.baseAddress,
                  let cb = cPtr.baseAddress
                else { return }

                for i in 0..<n {
                  let p = Int(yb[i]) * bytesPerRow + (Int(xb[i]) << 2)
                  let cur = UInt8((Int(bytes[p + 2]) * 77 + Int(bytes[p + 1]) * 150 + Int(bytes[p]) * 29) >> 8)
                  ob[i] = cur
                  let diff = Int(cur) - Int(pb[i])
                  if diff > 18 || diff < -18 {
                    moved += 1
                    let t = Int(tb[i])
                    let next = cb[t] &+ 1
                    cb[t] = next
                    if next > maxTile { maxTile = next }
                  }
                }
              }
            }
          }
        }
      }
    }

    return (Double(moved) / Double(max(1, n)), Double(maxTile) / 100.0)
  }

  func sampleBGRA(_ bytes: UnsafePointer<UInt8>, bytesPerRow: Int) -> [UInt8] {
    var out = [UInt8]()
    sampleBGRA(bytes, bytesPerRow: bytesPerRow, into: &out)
    return out
  }

  func sampleBGRA(_ bytes: UnsafePointer<UInt8>, bytesPerRow: Int, into out: inout [UInt8]) {
    let n = sampleCount
    if out.count != n {
      out = [UInt8](repeating: 0, count: n)
    }
    xs.withUnsafeBufferPointer { xPtr in
      ys.withUnsafeBufferPointer { yPtr in
        out.withUnsafeMutableBufferPointer { oPtr in
          guard let xb = xPtr.baseAddress, let yb = yPtr.baseAddress, let ob = oPtr.baseAddress else { return }
          for i in 0..<n {
            let p = Int(yb[i]) * bytesPerRow + (Int(xb[i]) << 2)
            let r = Int(bytes[p + 2])
            let g = Int(bytes[p + 1])
            let b = Int(bytes[p])
            ob[i] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
          }
        }
      }
    }
  }

  func sampleLuma(_ luma: [UInt8], into out: inout [UInt8]) {
    let n = sampleCount
    if out.count != n {
      out = [UInt8](repeating: 0, count: n)
    }
    pixelIndices.withUnsafeBufferPointer { iPtr in
      luma.withUnsafeBufferPointer { lPtr in
        out.withUnsafeMutableBufferPointer { oPtr in
          guard let ib = iPtr.baseAddress, let lb = lPtr.baseAddress, let ob = oPtr.baseAddress else { return }
          for i in 0..<n {
            ob[i] = lb[ib[i]]
          }
        }
      }
    }
  }

  func brightnessShift(_ current: [UInt8], from previous: [UInt8]) -> Int {
    let n = min(current.count, previous.count)
    guard n > 0 else { return 0 }
    var histogram = [Int](repeating: 0, count: 511)
    let strideStep = max(1, n / 256)
    var samples = 0
    current.withUnsafeBufferPointer { cPtr in
      previous.withUnsafeBufferPointer { pPtr in
        guard let cb = cPtr.baseAddress, let pb = pPtr.baseAddress else { return }
        var i = 0
        while i < n {
          histogram[Int(cb[i]) - Int(pb[i]) + 255] += 1
          samples += 1
          i += strideStep
        }
      }
    }
    var cumulative = 0
    let half = samples >> 1
    for i in 0..<511 {
      cumulative += histogram[i]
      if cumulative > half { return i - 255 }
    }
    return 0
  }

  func motion(
    _ current: [UInt8],
    from previous: [UInt8],
    shift: Int = 0,
    tileCounts: inout [Int32],
    computeROI: Bool = false
  ) -> (global: Double, local: Double, roi: DartPixelRect?) {
    if tileCounts.count != tileCount {
      tileCounts = [Int32](repeating: 0, count: tileCount)
    } else {
      tileCounts.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else { return }
        for i in 0..<tileCount { base[i] = 0 }
      }
    }

    let n = sampleCount
    var moved = 0
    var maxTile: Int32 = 0
    var minX = Int32.max
    var minY = Int32.max
    var maxX = Int32.min
    var maxY = Int32.min

    current.withUnsafeBufferPointer { cPtr in
      previous.withUnsafeBufferPointer { pPtr in
        tiles.withUnsafeBufferPointer { tPtr in
          xs.withUnsafeBufferPointer { xPtr in
            ys.withUnsafeBufferPointer { yPtr in
              tileCounts.withUnsafeMutableBufferPointer { cntPtr in
                guard
                  let cb = cPtr.baseAddress,
                  let pb = pPtr.baseAddress,
                  let tb = tPtr.baseAddress,
                  let xb = xPtr.baseAddress,
                  let yb = yPtr.baseAddress,
                  let cntb = cntPtr.baseAddress
                else { return }

                for i in 0..<n {
                  let diff = Int(cb[i]) - Int(pb[i]) - shift
                  if diff > 18 || diff < -18 {
                    moved += 1
                    let t = Int(tb[i])
                    let next = cntb[t] &+ 1
                    cntb[t] = next
                    if next > maxTile { maxTile = next }
                    if computeROI {
                      let x = xb[i]
                      let y = yb[i]
                      if x < minX { minX = x }
                      if x > maxX { maxX = x }
                      if y < minY { minY = y }
                      if y > maxY { maxY = y }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }

    let roi: DartPixelRect?
    if computeROI && minX <= maxX && minY <= maxY {
      roi = DartPixelRect(
        minX: Int(minX),
        minY: Int(minY),
        maxX: Int(maxX) + step,
        maxY: Int(maxY) + step
      )
    } else {
      roi = nil
    }

    return (
      Double(moved) / Double(max(1, n)),
      Double(maxTile) / 100.0,
      roi
    )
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

    func withBGRA<T>(_ read: (UnsafePointer<UInt8>, Int) -> T) -> T? {
      guard CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess else { return nil }
      defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
      guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return nil }
      return read(base.assumingMemoryBound(to: UInt8.self), CVPixelBufferGetBytesPerRow(pixelBuffer))
    }

    func motionLuma(_ grid: DartMotionGrid) -> [UInt8]? {
      withBGRA { grid.sampleBGRA($0, bytesPerRow: $1) }
    }

    func motionLuma(_ grid: DartMotionGrid, into buffer: inout [UInt8]) -> Bool {
      withBGRA {
        grid.sampleBGRA($0, bytesPerRow: $1, into: &buffer)
        return true
      } ?? false
    }

    func fullResolution() -> DartFrameBuffer? {
      withBGRA { DartFrameBuffer(width: width, height: height, bgra: $0, bytesPerRow: $1) }
    }
  }
#endif

internal struct DartFrameBuffer: Sendable, DartFrameSource {
  let width: Int
  let height: Int
  /// Interleaved RGB bytes (3 * width * height)
  var rgb: [UInt8]
  /// Precomputed luma bytes (width * height)
  var luma: [UInt8]

  func motionLuma(_ grid: DartMotionGrid) -> [UInt8]? {
    var out = [UInt8]()
    grid.sampleLuma(luma, into: &out)
    return out
  }

  func motionLuma(_ grid: DartMotionGrid, into buffer: inout [UInt8]) -> Bool {
    grid.sampleLuma(luma, into: &buffer)
    return true
  }

  func fullResolution() -> DartFrameBuffer? { self }

  init(width srcWidth: Int, height srcHeight: Int, bgra ptr: UnsafePointer<UInt8>, bytesPerRow: Int) {
    let count = srcWidth * srcHeight
    var rgbBytes = [UInt8](repeating: 0, count: count * 3)
    var lumaBytes = [UInt8](repeating: 0, count: count)
    rgbBytes.withUnsafeMutableBufferPointer { rgbPtr in
      lumaBytes.withUnsafeMutableBufferPointer { lumaPtr in
        guard let rb = rgbPtr.baseAddress, let lb = lumaPtr.baseAddress else { return }
        for y in 0..<srcHeight {
          let rowOffset = y * bytesPerRow
          let dstRow = y * srcWidth
          for x in 0..<srcWidth {
            let p = rowOffset + (x << 2)
            let b = Int(ptr[p])
            let g = Int(ptr[p + 1])
            let r = Int(ptr[p + 2])
            let i = dstRow + x
            let i3 = i * 3
            rb[i3] = UInt8(r)
            rb[i3 + 1] = UInt8(g)
            rb[i3 + 2] = UInt8(b)
            lb[i] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
          }
        }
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

  /// Extract a cropped RGB+luma patch directly from a full BGRA frame.
  static func extractROI(
    from bgra: UnsafePointer<UInt8>,
    bytesPerRow: Int,
    roi: DartPixelRect,
    into rgbOut: inout [UInt8],
    lumaOut: inout [UInt8]
  ) {
    let w = roi.width
    let h = roi.height
    let count = w * h
    if rgbOut.count != count * 3 { rgbOut = [UInt8](repeating: 0, count: count * 3) }
    if lumaOut.count != count { lumaOut = [UInt8](repeating: 0, count: count) }
    rgbOut.withUnsafeMutableBufferPointer { rgbPtr in
      lumaOut.withUnsafeMutableBufferPointer { lumaPtr in
        guard let rb = rgbPtr.baseAddress, let lb = lumaPtr.baseAddress else { return }
        for ly in 0..<h {
          let sy = roi.minY + ly
          let srcRow = sy * bytesPerRow + (roi.minX << 2)
          let dstRow = ly * w
          for lx in 0..<w {
            let p = srcRow + (lx << 2)
            let b = Int(bgra[p])
            let g = Int(bgra[p + 1])
            let r = Int(bgra[p + 2])
            let di = dstRow + lx
            let di3 = di * 3
            rb[di3] = UInt8(r)
            rb[di3 + 1] = UInt8(g)
            rb[di3 + 2] = UInt8(b)
            lb[di] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
          }
        }
      }
    }
  }

  /// Patch an ROI directly into this buffer (exposure-normalized by `-shift`).
  mutating func patchROI(
    roi: DartPixelRect,
    roiRgb: [UInt8],
    roiLuma: [UInt8],
    shift: Int
  ) {
    let rw = roi.width
    let rh = roi.height
    let fullW = width
    rgb.withUnsafeMutableBufferPointer { dstRgbPtr in
      luma.withUnsafeMutableBufferPointer { dstLumaPtr in
        roiRgb.withUnsafeBufferPointer { srcRgbPtr in
          roiLuma.withUnsafeBufferPointer { srcLumaPtr in
            guard
              let dr = dstRgbPtr.baseAddress,
              let dl = dstLumaPtr.baseAddress,
              let sr = srcRgbPtr.baseAddress,
              let sl = srcLumaPtr.baseAddress
            else { return }
            if shift == 0 {
              for ly in 0..<rh {
                let dstIdx = (roi.minY + ly) * fullW + roi.minX
                let srcIdx = ly * rw
                memcpy(dl + dstIdx, sl + srcIdx, rw)
                memcpy(dr + dstIdx * 3, sr + srcIdx * 3, rw * 3)
              }
            } else {
              for ly in 0..<rh {
                let dstRow = (roi.minY + ly) * fullW + roi.minX
                let srcRow = ly * rw
                for lx in 0..<rw {
                  let di = dstRow + lx
                  let si = srcRow + lx
                  let r = max(0, min(255, Int(sr[si * 3]) - shift))
                  let g = max(0, min(255, Int(sr[si * 3 + 1]) - shift))
                  let b = max(0, min(255, Int(sr[si * 3 + 2]) - shift))
                  dr[di * 3] = UInt8(r)
                  dr[di * 3 + 1] = UInt8(g)
                  dr[di * 3 + 2] = UInt8(b)
                  dl[di] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
                }
              }
            }
          }
        }
      }
    }
  }

  /// A median over sparse samples resists local changes from the dart itself.
  func brightnessShift(from other: DartFrameBuffer) -> Int {
    var histogram = [Int](repeating: 0, count: 511)
    var samples = 0
    let n = luma.count
    luma.withUnsafeBufferPointer { aPtr in
      other.luma.withUnsafeBufferPointer { bPtr in
        guard let ab = aPtr.baseAddress, let bb = bPtr.baseAddress else { return }
        var i = 0
        while i < n {
          histogram[Int(ab[i]) - Int(bb[i]) + 255] += 1
          samples += 1
          i += 251
        }
      }
    }
    var cumulative = 0
    let half = samples >> 1
    for i in 0..<511 {
      cumulative += histogram[i]
      if cumulative > half { return i - 255 }
    }
    return 0
  }

  /// Sparse median brightness shift computed directly from BGRA without decoding full frame.
  static func brightnessShiftBGRA(
    _ bgra: UnsafePointer<UInt8>,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    from other: DartFrameBuffer
  ) -> Int {
    var histogram = [Int](repeating: 0, count: 511)
    var samples = 0
    let n = width * height
    let step = max(251, n / 4096)
    other.luma.withUnsafeBufferPointer { bPtr in
      guard let bb = bPtr.baseAddress else { return }
      var i = 0
      while i < n {
        let y = i / width
        let x = i - y * width
        let p = y * bytesPerRow + (x << 2)
        let luma = (Int(bgra[p + 2]) * 77 + Int(bgra[p + 1]) * 150 + Int(bgra[p]) * 29) >> 8
        histogram[luma - Int(bb[i]) + 255] += 1
        samples += 1
        i += step
      }
    }
    var cumulative = 0
    let half = samples >> 1
    for i in 0..<511 {
      cumulative += histogram[i]
      if cumulative > half { return i - 255 }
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
