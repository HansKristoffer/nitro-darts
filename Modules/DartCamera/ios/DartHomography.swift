internal import Foundation

internal struct DartHomography: Sendable {
  /// Shared maximum board detection radius (includes full Blade 6 black surround).
  static let maxDetectionRadiusMm: Double = 245.0

  /// Standard 4 orthogonal outer-double wire intersections (radius = 170 mm):
  /// 1) 5|20 (-99 deg), 2) 13|6 (-9 deg), 3) 17|3 (+81 deg), 4) 8|11 (+171 deg)
  static let canonicalWirePointsMm: [(Double, Double)] = {
    let radius = 170.0
    let anglesDeg = [-99.0, -9.0, 81.0, 171.0]
    return anglesDeg.map { deg in
      let rad = deg * Double.pi / 180.0
      return (radius * cos(rad), radius * sin(rad))
    }
  }()

  /// Row-major 3x3 matrix mapping normalized image (x, y, 1) -> board (xMm, yMm, w)
  let normToMm: [Double]
  /// Row-major 3x3 matrix mapping board (xMm, yMm, 1) -> normalized image (x, y, w)
  let mmToNorm: [Double]
  /// The 4 normalized calibration anchor points
  let anchorPoints: [CalibrationPoint]

  init?(calibrationPoints: [CalibrationPoint]) {
    guard calibrationPoints.count == 4,
      calibrationPoints.allSatisfy({
        (0...1).contains($0.normX) && (0...1).contains($0.normY)
      })
    else { return nil }
    // A convex, clockwise quadrilateral is required for unmirrored capture.
    for i in 0..<4 {
      let a = calibrationPoints[i]
      let b = calibrationPoints[(i + 1) % 4]
      let c = calibrationPoints[(i + 2) % 4]
      let cross = (b.normX - a.normX) * (c.normY - b.normY) - (b.normY - a.normY) * (c.normX - b.normX)
      guard cross > 0.002 else { return nil }
    }
    let src = calibrationPoints.map { ($0.normX, $0.normY) }
    let dst = Self.canonicalWirePointsMm
    guard
      let forward = Self.solveHomography(from: src, to: dst),
      let inverse = Self.invert3x3(forward)
    else {
      return nil
    }
    // Reject a projective horizon inside the area used for detection.
    guard abs(inverse[8]) > Self.maxDetectionRadiusMm * hypot(inverse[6], inverse[7]) else { return nil }
    self.normToMm = forward
    self.mmToNorm = inverse
    self.anchorPoints = calibrationPoints
  }

  /// The same board seen with its 20 moved clockwise by whole sectors.
  func turned(bySectors sectors: Int) -> DartHomography? {
    let angle = Double(sectors) * .pi / 10
    let anchors = Self.canonicalWirePointsMm.compactMap { x, y in
      boardToNorm(xMm: x * cos(angle) - y * sin(angle), yMm: x * sin(angle) + y * cos(angle))
    }
    return DartHomography(calibrationPoints: anchors.map { CalibrationPoint(normX: $0.normX, normY: $0.normY) })
  }

  func normToBoard(normX: Double, normY: Double) -> (xMm: Double, yMm: Double)? {
    let m = normToMm
    let w = m[6] * normX + m[7] * normY + m[8]
    guard abs(w) > 1e-9 else { return nil }
    let x = (m[0] * normX + m[1] * normY + m[2]) / w
    let y = (m[3] * normX + m[4] * normY + m[5]) / w
    guard x.isFinite && y.isFinite else { return nil }
    return (x, y)
  }

  func boardToNorm(xMm: Double, yMm: Double) -> (normX: Double, normY: Double)? {
    let m = mmToNorm
    let w = m[6] * xMm + m[7] * yMm + m[8]
    guard abs(w) > 1e-9 else { return nil }
    let x = (m[0] * xMm + m[1] * yMm + m[2]) / w
    let y = (m[3] * xMm + m[4] * yMm + m[5]) / w
    guard x.isFinite && y.isFinite else { return nil }
    return (x, y)
  }

  /// Direction in normalized video coordinates pointing toward the camera-near edge of the board
  /// (the direction dart tips point relative to their shafts/flights under perspective).
  /// Derived automatically from the homography's projective depth gradient so top-, bottom-,
  /// and side-mounted cameras all scan darts tip-first.
  func topBoardDirectionNorm() -> (dx: Double, dy: Double) {
    let m = mmToNorm
    let sign = m[8] >= 0 ? 1.0 : -1.0
    let wx = m[6] * sign
    let wy = m[7] * sign
    let wLen = hypot(wx, wy)
    if wLen > 1e-6,
      let near = boardToNorm(xMm: -170.0 * wx / wLen, yMm: -170.0 * wy / wLen),
      let far = boardToNorm(xMm: 170.0 * wx / wLen, yMm: 170.0 * wy / wLen)
    {
      let dx = near.normX - far.normX
      let dy = near.normY - far.normY
      let len = hypot(dx, dy)
      if len > 1e-6 {
        return (dx / len, dy / len)
      }
    }

    guard
      let top = boardToNorm(xMm: 0.0, yMm: -170.0),
      let bottom = boardToNorm(xMm: 0.0, yMm: 170.0)
    else {
      return (0.0, -1.0)
    }
    let dx = top.normX - bottom.normX
    let dy = top.normY - bottom.normY
    let len = hypot(dx, dy)
    guard len > 1e-6 else { return (0.0, -1.0) }
    return (dx / len, dy / len)
  }

  static func fit(image: [(Double, Double)], board: [(Double, Double)]) -> DartHomography? {
    guard let m = solveHomography(from: board, to: image) else { return nil }
    let anchors = canonicalWirePointsMm.compactMap { x, y -> CalibrationPoint? in
      let z = m[6] * x + m[7] * y + m[8]
      guard abs(z) > 1e-9 else { return nil }
      return CalibrationPoint(
        normX: (m[0] * x + m[1] * y + m[2]) / z, normY: (m[3] * x + m[4] * y + m[5]) / z)
    }
    return DartHomography(calibrationPoints: anchors)
  }

  /// Hartley isotropic point normalization: zero mean, average radius sqrt(2).
  private static func normalize(_ pts: [(Double, Double)]) -> (pts: [(Double, Double)], T: [Double], Tinv: [Double])? {
    let n = Double(pts.count)
    guard n >= 4 else { return nil }
    var mx = 0.0
    var my = 0.0
    for (x, y) in pts {
      mx += x
      my += y
    }
    mx /= n
    my /= n
    var meanDist = 0.0
    for (x, y) in pts {
      meanDist += hypot(x - mx, y - my)
    }
    meanDist /= n
    guard meanDist > 1e-12 else { return nil }
    let s = sqrt(2.0) / meanDist
    let invS = 1.0 / s
    let normalized = pts.map { (($0.0 - mx) * s, ($0.1 - my) * s) }
    let T = [s, 0, -s * mx, 0, s, -s * my, 0, 0, 1]
    let Tinv = [invS, 0, mx, 0, invS, my, 0, 0, 1]
    return (normalized, T, Tinv)
  }

  private static func mul3x3(_ a: [Double], _ b: [Double]) -> [Double] {
    var out = [Double](repeating: 0, count: 9)
    for r in 0..<3 {
      for c in 0..<3 {
        out[r * 3 + c] =
          a[r * 3] * b[c]
          + a[r * 3 + 1] * b[3 + c]
          + a[r * 3 + 2] * b[6 + c]
      }
    }
    return out
  }

  private static func solveHomography(
    from src: [(Double, Double)],
    to dst: [(Double, Double)]
  ) -> [Double]? {
    guard src.count == dst.count, src.count >= 4,
      let nSrc = normalize(src),
      let nDst = normalize(dst)
    else { return nil }

    var a = Array(repeating: Array(repeating: 0.0, count: 9), count: 8)
    for i in nSrc.pts.indices {
      let (x, y) = nSrc.pts[i]
      let (u, v) = nDst.pts[i]
      let rows = [
        [x, y, 1, 0, 0, 0, -u * x, -u * y, u],
        [0, 0, 0, x, y, 1, -v * x, -v * y, v],
      ]
      if src.count == 4 {
        a[i * 2] = rows[0]
        a[i * 2 + 1] = rows[1]
      } else {
        // Well-conditioned least squares over all matching double and treble beds.
        for row in rows {
          for j in 0..<8 {
            for k in 0..<9 { a[j][k] += row[j] * row[k] }
          }
        }
      }
    }

    // Gaussian elimination with partial pivoting on 8x9 augmented matrix
    for col in 0..<8 {
      var pivotRow = col
      var maxVal = abs(a[col][col])
      for row in (col + 1)..<8 {
        let v = abs(a[row][col])
        if v > maxVal {
          maxVal = v
          pivotRow = row
        }
      }
      guard maxVal > 1e-12 else { return nil }
      if pivotRow != col {
        a.swapAt(col, pivotRow)
      }
      let pivot = a[col][col]
      for c in col..<9 {
        a[col][c] /= pivot
      }
      for row in 0..<8 where row != col {
        let factor = a[row][col]
        if abs(factor) > 1e-15 {
          for c in col..<9 {
            a[row][c] -= factor * a[col][c]
          }
        }
      }
    }

    let hNorm = [
      a[0][8], a[1][8], a[2][8],
      a[3][8], a[4][8], a[5][8],
      a[6][8], a[7][8], 1.0,
    ]
    let h = mul3x3(mul3x3(nDst.Tinv, hNorm), nSrc.T)
    guard abs(h[8]) > 1e-12 else { return nil }
    let invH8 = 1.0 / h[8]
    return h.map { $0 * invH8 }
  }

  private static func invert3x3(_ m: [Double]) -> [Double]? {
    let a = m[0]
    let b = m[1]
    let c = m[2]
    let d = m[3]
    let e = m[4]
    let f = m[5]
    let g = m[6]
    let h = m[7]
    let i = m[8]

    let c00 = e * i - f * h
    let c01 = -(d * i - f * g)
    let c02 = d * h - e * g
    let c10 = -(b * i - c * h)
    let c11 = a * i - c * g
    let c12 = -(a * h - b * g)
    let c20 = b * f - c * e
    let c21 = -(a * f - c * d)
    let c22 = a * e - b * d

    let det = a * c00 + b * c01 + c * c02
    guard abs(det) > 1e-12 else { return nil }
    let invDet = 1.0 / det

    return [
      c00 * invDet, c10 * invDet, c20 * invDet,
      c01 * invDet, c11 * invDet, c21 * invDet,
      c02 * invDet, c12 * invDet, c22 * invDet,
    ]
  }
}
