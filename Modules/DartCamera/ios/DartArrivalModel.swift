internal import Dispatch
internal import Foundation

/// A small convolutional network that compares the board before and after a
/// throw and points at the tip that arrived. The tip network sees one picture
/// and reports every dart; this one only answers "what is new?".
///
/// It runs in plain Swift, so the tests execute exactly what the iPad does.
/// Weights and layer order come from tools/arrival/network.py.
internal final class DartArrivalModel: @unchecked Sendable {
  struct Peak {
    let x, y: Double  // pixels in the network's input
    let confidence: Double
  }

  /// Width of the double ring, in pixels, that the network sees. It learned
  /// from 650 px at 0.7 to 1.45 times that size, and is most precise a bit larger.
  static let boardWidth = 812.0
  /// Input sides must be a multiple of this.
  static let stride = 32
  /// Bounds the time one look can take.
  static let maxInputArea = 640 * 800

  private struct Layer {
    let kernel, step, inputs, outputs: Int
    let blocks: Int
    /// block, kernel row, kernel column, input channel
    let weights: [SIMD16<Float>]
    let bias: [SIMD16<Float>]
    let rectified: Bool
  }

  /// Height x width x channels, with channels padded to a multiple of 16.
  private struct Tensor {
    let height, width, channels: Int
    var data: [Float]
  }

  private let layers: [Layer]

  init?(data: Data) {
    var at = 0
    func uint32() -> Int? {
      guard at + 4 <= data.count else { return nil }
      defer { at += 4 }
      return (0..<4).reduce(0) { $0 | Int(data[data.startIndex + at + $1]) << ($1 * 8) }
    }
    guard let magic = uint32(), magic == 0x3152_5241 /* ARR1 */, let count = uint32(), count == Self.rectified.count else { return nil }
    var parsed: [Layer] = []
    for index in 0..<count {
      guard let kernel = uint32(), let step = uint32(), let inputs = uint32(), let outputs = uint32(),
        (1...4).contains(kernel), (1...2).contains(step), (1...256).contains(inputs), (1...256).contains(outputs),
        at + 2 * outputs * (kernel * kernel * inputs + 1) <= data.count
      else { return nil }
      func half() -> Float {
        let bits = UInt16(data[data.startIndex + at]) | UInt16(data[data.startIndex + at + 1]) << 8
        at += 2
        return Self.float(half: bits)
      }
      let blocks = (outputs + 15) / 16
      var weights = [SIMD16<Float>](repeating: .zero, count: blocks * kernel * kernel * inputs)
      var bias = [SIMD16<Float>](repeating: .zero, count: blocks)
      for output in 0..<outputs {
        for tap in 0..<(kernel * kernel * inputs) {
          weights[output / 16 * kernel * kernel * inputs + tap][output % 16] = half()
        }
        bias[output / 16][output % 16] = half()
      }
      parsed.append(Layer(
        kernel: kernel, step: step, inputs: inputs, outputs: outputs, blocks: blocks,
        weights: weights, bias: bias, rectified: Self.rectified[index]))
    }
    guard at == data.count else { return nil }
    layers = parsed
  }

  static func load(_ url: URL) -> DartArrivalModel? {
    (try? Data(contentsOf: url)).flatMap(DartArrivalModel.init(data:))
  }

  // d0, d1, d2, d3, d4, l3, u3, l2, u2, l1, u1, out
  private static let rectified = [
    true, true, true, true, true, true, true, true, true,
    false, true, false, true, false, true, true, false,
  ]

  /// `input` holds after RGB then before RGB for each pixel, as value / 255 - 0.5.
  func peaks(input: [Float], width: Int, height: Int) -> [Peak] {
    guard width % Self.stride == 0, height % Self.stride == 0, input.count == width * height * 6 else { return [] }
    var layer = layers.makeIterator()
    func apply(_ t: Tensor) -> Tensor { Self.convolve(t, layer.next()!) }
    let x0 = apply(Tensor(height: height, width: width, channels: 6, data: input))
    let x1 = apply(apply(x0))
    let x2 = apply(apply(x1))
    let x3 = apply(apply(x2))
    let x4 = apply(apply(x3))
    var y = apply(Self.upsample(apply(x4), adding: x3))
    y = apply(Self.upsample(apply(y), adding: x2))
    y = apply(apply(Self.upsample(apply(y), adding: x1)))
    let out = apply(y)
    return Self.peaks(out)
  }

  private static func peaks(_ t: Tensor) -> [Peak] {
    var found: [Peak] = []
    func logit(_ x: Int, _ y: Int) -> Float { t.data[(y * t.width + x) * t.channels] }
    for y in 0..<t.height {
      for x in 0..<t.width {
        let v = logit(x, y)
        guard v > -3 else { continue }
        var highest = true
        for ny in max(0, y - 1)...min(t.height - 1, y + 1) {
          for nx in max(0, x - 1)...min(t.width - 1, x + 1) where logit(nx, ny) > v { highest = false }
        }
        guard highest else { continue }
        let i = (y * t.width + x) * t.channels
        found.append(Peak(
          x: 4 * (Double(x) + 0.5 + Double(t.data[i + 1])), y: 4 * (Double(y) + 0.5 + Double(t.data[i + 2])),
          confidence: 1 / (1 + exp(-Double(v)))))
      }
    }
    return found.sorted { $0.confidence > $1.confidence }
  }

  private static func upsample(_ t: Tensor, adding other: Tensor) -> Tensor {
    var out = other
    out.data.withUnsafeMutableBufferPointer { d in
      t.data.withUnsafeBufferPointer { s in
        for y in 0..<other.height {
          for x in 0..<other.width {
            let from = (y / 2 * t.width + x / 2) * t.channels, to = (y * other.width + x) * other.channels
            for c in 0..<other.channels { d[to + c] += s[from + c] }
          }
        }
      }
    }
    return out
  }

  private static func convolve(_ t: Tensor, _ layer: Layer) -> Tensor {
    let k = layer.kernel, inputs = layer.inputs, blocks = layer.blocks
    let pad = (k - 1) / 2
    // Zero border, so the inner loop never checks bounds.
    let paddedWidth = t.width + 2 * pad, paddedHeight = t.height + 2 * pad
    var padded = [Float](repeating: 0, count: paddedWidth * paddedHeight * inputs)
    let height = (t.height + 2 * pad - k) / layer.step + 1, width = (t.width + 2 * pad - k) / layer.step + 1
    let channels = blocks * 16
    padded.withUnsafeMutableBufferPointer { p in
      t.data.withUnsafeBufferPointer { s in
        for y in 0..<t.height {
          for x in 0..<t.width {
            let to = ((y + pad) * paddedWidth + x + pad) * inputs, from = (y * t.width + x) * t.channels
            for c in 0..<inputs { p[to + c] = s[from + c] }
          }
        }
      }
    }
    let data = [Float](unsafeUninitializedCapacity: height * width * channels) { out, count in
      let target = SendablePointer(out.baseAddress!)
      padded.withUnsafeBufferPointer { source in
        layer.weights.withUnsafeBufferPointer { weights in
          let source = SendablePointer(UnsafeMutablePointer(mutating: source.baseAddress!))
          let weights = SendablePointer(UnsafeMutablePointer(mutating: weights.baseAddress!))
          let strips = min(4, height)
          DispatchQueue.concurrentPerform(iterations: strips) { strip in
            for y in (height * strip / strips)..<(height * (strip + 1) / strips) {
              for x in 0..<width {
                let corner = source.pointer + (y * layer.step * paddedWidth + x * layer.step) * inputs
                for block in 0..<blocks {
                  var sum = layer.bias[block]
                  var w = weights.pointer + block * k * k * inputs
                  for row in 0..<k {
                    let line = corner + row * paddedWidth * inputs
                    for i in 0..<(k * inputs) { sum += w[i] * line[i] }
                    w += k * inputs
                  }
                  if layer.rectified { sum.replace(with: 0, where: sum .< 0) }
                  UnsafeMutableRawPointer(target.pointer + (y * width + x) * channels + block * 16)
                    .storeBytes(of: sum, as: SIMD16<Float>.self)
                }
              }
            }
          }
        }
      }
      count = height * width * channels
    }
    return Tensor(height: height, width: width, channels: channels, data: data)
  }

  private struct SendablePointer<T>: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<T>
    init(_ pointer: UnsafeMutablePointer<T>) { self.pointer = pointer }
  }

  /// Float16 is missing on Intel, where the tests also run.
  private static func float(half: UInt16) -> Float {
    let sign: Float = half & 0x8000 == 0 ? 1 : -1
    let exponent = Int(half >> 10 & 0x1f), fraction = Float(half & 0x3ff)
    if exponent == 0 { return sign * fraction * 0x1p-24 }
    return sign * (1 + fraction / 1024) * Float(sign: .plus, exponent: exponent - 15, significand: 1)
  }
}
