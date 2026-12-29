internal import Foundation

/// Work in scanlines running across the shaft. Uses unbiased geometric run
/// centres (invariant to black/cream sector wire crossings), flight-downweighted
/// axis fitting, gap-bridging bidirectional RGB + flank-contrast needle tracing
/// (handles dark points crossing black sisal, bright chrome points, and grey steel
/// on green rings), and sub-pixel coverage edge localization.
internal struct DartTipDetector {
  struct Detection {
    let x, y, tailX, tailY, quality: Double
    let pixels: Int
    let bounds: DartPixelRect
  }

  private struct Run {
    let row: Int
    let centre: Double
    let width: Int
    var previous: Int?
    var support = 1
  }

  private struct Line {
    let slope, intercept: Double
    @inline(__always)
    func x(_ row: Double) -> Double { intercept + slope * row }

    init?(_ runs: [Run], scale: Double = 1.0) {
      guard runs.count >= 4 else { return nil }
      var sw = 0.0
      var sx = 0.0
      var sy = 0.0
      var syy = 0.0
      var sxy = 0.0
      let barrelMax = 13.0 * scale
      for run in runs {
        let y = Double(run.row) + 0.5
        let excess = max(0.0, Double(run.width) - barrelMax)
        let w = 1.0 / (1.0 + 0.4 * excess)
        sw += w
        sx += w * run.centre
        sy += w * y
        syy += w * y * y
        sxy += w * y * run.centre
      }
      let denom = sw * syy - sy * sy
      guard denom > 1e-6 else { return nil }
      slope = (sw * sxy - sx * sy) / denom
      intercept = (sx - slope * sy) / sw
    }
  }

  private let fullWidth, fullHeight: Int
  private let roi: DartPixelRect
  private let roiRgb: [UInt8]
  private let roiLuma: [UInt8]
  private let baseline: DartFrameBuffer
  private let baseShift: (dx: Int, dy: Int)
  private let board: DartHomography
  private let transpose, reverse: Bool
  private let rows, columns: Int
  private let rowStartIdx, rowEndIdx, colStartIdx, colEndIdx: Int
  private let scale: Double
  private let threshold: Int
  private let transform: DartColorTransform

  init(
    fullWidth: Int,
    fullHeight: Int,
    roi: DartPixelRect,
    roiRgb: [UInt8],
    roiLuma: [UInt8],
    baseline: DartFrameBuffer,
    baseShift: (dx: Int, dy: Int) = (0, 0),
    board: DartHomography,
    threshold: Int,
    transform: DartColorTransform
  ) {
    self.fullWidth = fullWidth
    self.fullHeight = fullHeight
    self.roi = roi
    self.roiRgb = roiRgb
    self.roiLuma = roiLuma
    self.baseline = baseline
    self.baseShift = baseShift
    self.board = board
    self.threshold = threshold
    let direction = board.topBoardDirectionNorm()
    let dx = direction.dx * Double(fullWidth)
    let dy = direction.dy * Double(fullHeight)
    transpose = abs(dx) > abs(dy)
    reverse = (transpose ? dx : dy) > 0
    rows = transpose ? fullWidth : fullHeight
    columns = transpose ? fullHeight : fullWidth

    if transpose {
      let rMin = reverse ? (rows - roi.maxX) : roi.minX
      let rMax = reverse ? (rows - roi.minX) : roi.maxX
      rowStartIdx = max(0, rMin)
      rowEndIdx = min(rows, rMax)
      colStartIdx = max(0, roi.minY)
      colEndIdx = min(columns, roi.maxY)
    } else {
      let rMin = reverse ? (rows - roi.maxY) : roi.minY
      let rMax = reverse ? (rows - roi.minY) : roi.maxY
      rowStartIdx = max(0, rMin)
      rowEndIdx = min(rows, rMax)
      colStartIdx = max(0, roi.minX)
      colEndIdx = min(columns, roi.maxX)
    }

    let a = board.anchorPoints[1]
    let b = board.anchorPoints[3]
    let diameter = hypot(
      (a.normX - b.normX) * Double(fullWidth), (a.normY - b.normY) * Double(fullHeight))
    scale = min(3, max(0.45, diameter / 600))
    self.transform = transform
  }

  /// Measures the local along-row perspective scale (normalized to the ~1.12 px/mm baseline)
  /// so both steep camera foreshortening (e.g. bullseye vertically compressed 2.3x vs horizontal)
  /// and far-edge compression tighten tracing without starving mid/near-board steel points.
  private func localTipScale(column: Double, row: Double) -> Double {
    let delta = 8.0
    let (x1, y1) = point(column, row)
    let (x2, y2) = point(column, row + delta)
    guard
      let m1 = board.normToBoard(normX: x1, normY: y1),
      let m2 = board.normToBoard(normX: x2, normY: y2)
    else {
      return scale
    }
    let mmSpan = hypot(m2.xMm - m1.xMm, m2.yMm - m1.yMm)
    guard mmSpan > 0.25 else { return scale }
    let rowPxPerMm = delta / mmSpan
    return min(scale, max(0.45, rowPxPerMm / 1.12))
  }

  /// Rejects chains that lie collinearly along one of the 20 calibrated radial spider wires
  /// (e.g. sub-pixel board vibration, lighting shift, or cast shadow along a sector wire).
  private func isRadialWireArtifact(cluster: [Run], line: Line, p75Width: Int) -> Bool {
    guard let first = cluster.first, let last = cluster.last else { return false }
    let mid = cluster[cluster.count / 2]
    let r0 = Double(first.row) + 0.5
    let r1 = Double(mid.row) + 0.5
    let r2 = Double(last.row) + 0.5
    let p0 = point(line.x(r0), r0)
    let p1 = point(line.x(r1), r1)
    let p2 = point(line.x(r2), r2)
    guard
      let m0 = board.normToBoard(normX: p0.0, normY: p0.1),
      let m1 = board.normToBoard(normX: p1.0, normY: p1.1),
      let m2 = board.normToBoard(normX: p2.0, normY: p2.1)
    else {
      return false
    }

    var alignedWithWire = false
    for k in 0..<20 {
      let rad = (-99.0 + 18.0 * Double(k)) * Double.pi / 180.0
      let ux = cos(rad)
      let uy = sin(rad)
      let proj0 = m0.xMm * ux + m0.yMm * uy
      let proj1 = m1.xMm * ux + m1.yMm * uy
      let proj2 = m2.xMm * ux + m2.yMm * uy
      guard proj0 >= 12.0, proj1 >= 12.0, proj2 >= 12.0 else { continue }
      let radialSpan = max(proj0, max(proj1, proj2)) - min(proj0, min(proj1, proj2))
      guard radialSpan >= 40.0 else { continue }
      let perp0 = abs(-m0.xMm * uy + m0.yMm * ux)
      let perp1 = abs(-m1.xMm * uy + m1.yMm * ux)
      let perp2 = abs(-m2.xMm * uy + m2.yMm * ux)
      if perp0 <= 4.0 && perp1 <= 4.0 && perp2 <= 4.0 {
        alignedWithWire = true
        break
      }
    }
    guard alignedWithWire else { return false }

    // A real dart sticking out of the board never runs diagonally (> ~19 deg) along a radial wire.
    if abs(line.slope) > 0.35 {
      return true
    }

    // Even on nearly vertical radial wires (e.g. 20|1, 20|5, 3|19, 3|17), a shifted 1 mm wire
    // stays much thinner than a real 6.5-7.5 mm tungsten barrel at the local horizontal scale.
    let cMid = line.x(r1)
    let pMidPlus = point(cMid + 8.0, r1)
    if let mMidPlus = board.normToBoard(normX: pMidPlus.0, normY: pMidPlus.1) {
      let colMmSpan = hypot(mMidPlus.xMm - m1.xMm, mMidPlus.yMm - m1.yMm)
      if colMmSpan > 0.25 {
        let colPxPerMm = 8.0 / colMmSpan
        if Double(p75Width) < max(5.0, 3.2 * colPxPerMm) {
          return true
        }
      }
    }
    return false
  }

  @inline(__always)
  private func fullCoords(_ column: Int, _ row: Int) -> (x: Int, y: Int) {
    let y = reverse ? rows - 1 - row : row
    return transpose ? (y, column) : (column, y)
  }

  @inline(__always)
  private func baselineIndex(_ column: Int, _ row: Int) -> Int {
    let (fx, fy) = fullCoords(column, row)
    let x = min(fullWidth - 1, max(0, fx - baseShift.dx))
    let y = min(fullHeight - 1, max(0, fy - baseShift.dy))
    return y * fullWidth + x
  }

  @inline(__always)
  private func roiIndex(_ column: Int, _ row: Int) -> Int {
    let (fx, fy) = fullCoords(column, row)
    return (fy - roi.minY) * roi.width + (fx - roi.minX)
  }

  private func point(_ column: Double, _ row: Double) -> (Double, Double) {
    let y = reverse ? Double(rows) - row : row
    return transpose
      ? (y / Double(fullWidth), column / Double(fullHeight))
      : (column / Double(fullWidth), y / Double(fullHeight))
  }

  @inline(__always)
  private func pixelRGBDiff(
    _ column: Int,
    _ row: Int,
    roiRgbPtr: UnsafePointer<UInt8>,
    baseRgbPtr: UnsafePointer<UInt8>
  ) -> (l1: Int, maxCh: Int) {
    let ri3 = roiIndex(column, row) * 3
    let fi3 = baselineIndex(column, row) * 3
    return transform.rgbDiff(
      curR: Int(roiRgbPtr[ri3]), curG: Int(roiRgbPtr[ri3 + 1]), curB: Int(roiRgbPtr[ri3 + 2]),
      baseR: Int(baseRgbPtr[fi3]), baseG: Int(baseRgbPtr[fi3 + 1]), baseB: Int(baseRgbPtr[fi3 + 2]))
  }

  /// Connect thin runs across small holes from wires, highlights and dark beds.
  /// Scans strictly within ROI bounds using fast contiguous pointer access.
  private func shaftChains(_ roiMask: [UInt8]) -> [[Run]] {
    var runs = [Run]()
    runs.reserveCapacity(512)
    let maxWidth = Int(32 * scale)
    // Perspective shrinks barrels at the far edge of the board (~2.5x narrower than near edge).
    let minWidth = max(2, Int(1.4 * scale))
    let gap = max(1, Int(scale * 2))
    let maxSkip = max(3, Int(scale * 6))
    let rW = roi.width
    var best = 0

    roiMask.withUnsafeBufferPointer { mPtr in
      guard let mb = mPtr.baseAddress else { return }

      if !transpose {
        for row in rowStartIdx..<rowEndIdx {
          let fy = reverse ? (rows - 1 - row) : row
          let rowBase = (fy - roi.minY) * rW - roi.minX
          let rowStart = runs.count
          var x = colStartIdx
          while x < colEndIdx {
            if mb[rowBase + x] == 0 {
              x += 1
              continue
            }
            let start = x
            var end = x
            while x < colEndIdx && x - end <= gap + 1 {
              if mb[rowBase + x] != 0 { end = x }
              x += 1
            }
            let width = end - start + 1
            guard width >= minWidth, width <= maxWidth else { continue }
            var run = Run(row: row, centre: Double(start + end + 1) / 2, width: width)
            var j = rowStart
            while j > 0 && rowStart - j < 100 {
              j -= 1
              let prev = runs[j]
              let skip = row - prev.row
              if skip > maxSkip { break }
              if prev.support >= run.support
                && abs(prev.centre - run.centre) <= Double(skip) * 1.25 + 2 * scale
              {
                run.previous = j
                run.support = prev.support + 1
              }
            }
            if runs.isEmpty || run.support > runs[best].support { best = runs.count }
            runs.append(run)
          }
        }
      } else {
        for row in rowStartIdx..<rowEndIdx {
          let rowStart = runs.count
          var x = colStartIdx
          while x < colEndIdx {
            if mb[roiIndex(x, row)] == 0 {
              x += 1
              continue
            }
            let start = x
            var end = x
            while x < colEndIdx && x - end <= gap + 1 {
              if mb[roiIndex(x, row)] != 0 { end = x }
              x += 1
            }
            let width = end - start + 1
            guard width >= minWidth, width <= maxWidth else { continue }
            var run = Run(row: row, centre: Double(start + end + 1) / 2, width: width)
            var j = rowStart
            while j > 0 && rowStart - j < 100 {
              j -= 1
              let prev = runs[j]
              let skip = row - prev.row
              if skip > maxSkip { break }
              if prev.support >= run.support
                && abs(prev.centre - run.centre) <= Double(skip) * 1.25 + 2 * scale
              {
                run.previous = j
                run.support = prev.support + 1
              }
            }
            if runs.isEmpty || run.support > runs[best].support { best = runs.count }
            runs.append(run)
          }
        }
      }
    }

    let minSupport = max(12, Int(20 * scale))
    guard !runs.isEmpty, runs[best].support >= minSupport else { return [] }

    // Bound candidate work on noisy/hand/bump frames by keeping only chain tips (runs that
    // are not immediately extended by a higher-support run) and capping the sort input.
    var isExtended = [Bool](repeating: false, count: runs.count)
    for r in runs {
      if let p = r.previous { isExtended[p] = true }
    }
    var remainingIndices = [Int]()
    remainingIndices.reserveCapacity(64)
    for i in runs.indices where runs[i].support >= minSupport && !isExtended[i] {
      remainingIndices.append(i)
    }
    if remainingIndices.count > 96 {
      remainingIndices.sort { runs[$0].support > runs[$1].support }
      remainingIndices.removeSubrange(96...)
    } else {
      remainingIndices.sort { runs[$0].support > runs[$1].support }
    }

    // Filter off-board clutter and clearly horizontal/diagonal wire edges BEFORE counting
    // toward the candidate cap so background cables or spider wires never starve real darts.
    var used = [Bool](repeating: false, count: runs.count)
    var candidates = [[Run]]()
    let maxTipRadius = DartHomography.maxDetectionRadiusMm + 15.0

    for startIdx in remainingIndices {
      if candidates.count >= 10 { break }
      if used[startIdx] { continue }
      var chain = [Run]()
      var overlaps = false
      var next: Int? = startIdx
      while let i = next {
        if used[i] {
          overlaps = true
          break
        }
        chain.append(runs[i])
        next = runs[i].previous
      }
      if overlaps || chain.count < minSupport { continue }
      next = startIdx
      while let i = next {
        used[i] = true
        next = runs[i].previous
      }
      let ordered = Array(chain.reversed())
      if let tipRun = ordered.first, let tailRun = ordered.last {
        let rowSpan = max(1, tailRun.row - tipRun.row)
        if abs(tailRun.centre - tipRun.centre) > Double(rowSpan) * 1.1 {
          continue
        }
        let (tx, ty) = point(tipRun.centre, Double(tipRun.row) + 0.5)
        if let mm = board.normToBoard(normX: tx, normY: ty), hypot(mm.xMm, mm.yMm) > maxTipRadius {
          continue
        }
      }
      candidates.append(ordered)
    }
    return candidates
  }

  func detect(
    roiMask: [UInt8],
    allowFallthrough: Bool = false,
    isExcluded: ((Detection, Double, Double) -> Bool)? = nil
  ) -> Detection? {
    for chain in shaftChains(roiMask) {
      if let det = detectFromChain(chain, roiMask: roiMask),
        let mm = board.normToBoard(normX: det.x, normY: det.y),
        hypot(mm.xMm, mm.yMm) <= DartHomography.maxDetectionRadiusMm
      {
        if let isExcluded, isExcluded(det, mm.xMm, mm.yMm) {
          continue
        }
        return det
      } else if !allowFallthrough {
        return nil
      }
    }
    return nil
  }

  private func fitDenseBarrel(_ chain: [Run]) -> (line: Line, inliers: [Run])? {
    let minInliers = max(12, Int(18 * scale))
    let maxClusterGap = max(14, Int(18 * scale))

    func fitFromSeed(_ seed: [Run]) -> (line: Line, inliers: [Run], score: Double)? {
      guard var line = Line(seed, scale: scale) else { return nil }
      var inliers = chain
      for tolerance in [5.0, 2.5, 1.6] {
        let next = chain.filter {
          abs($0.centre - line.x(Double($0.row) + 0.5)) <= max(1.0, tolerance * scale)
        }
        guard let fit = Line(next, scale: scale) else { return nil }
        line = fit
        inliers = next
      }

      // Split inliers at large row gaps and score each surviving cluster, favoring
      // tip-side dense barrel clusters with real width transition over flight-edge wings.
      var bestResult: (line: Line, inliers: [Run], score: Double)?
      var clusterStart = 0
      let chainStartRow = chain.first?.row ?? 0
      for i in inliers.indices {
        let isEnd = i + 1 == inliers.count
        let hasGap = !isEnd && (inliers[i + 1].row - inliers[i].row > maxClusterGap)
        if isEnd || hasGap {
          let cluster = Array(inliers[clusterStart...i])
          clusterStart = i + 1
          guard cluster.count >= minInliers,
            let refined = Line(cluster, scale: scale),
            let first = cluster.first, let last = cluster.last,
            abs(refined.slope) < 0.85,
            cluster.count * 2 > last.row - first.row
          else { continue }
          let sortedWidths = cluster.map(\.width).sorted()
          let narrow = sortedWidths.first ?? 0
          let wide = sortedWidths.last ?? 0
          let p10 = sortedWidths[sortedWidths.count / 10]
          let p75 = sortedWidths[(sortedWidths.count * 3) / 4]
          let p90 = sortedWidths[(sortedWidths.count * 9) / 10]
          guard wide > narrow + 1,
            p90 >= p10 + 2 || p75 >= max(6, Int(round(4.5 * scale))),
            !isRadialWireArtifact(cluster: cluster, line: refined, p75Width: p75)
          else { continue }
          let density = Double(cluster.count) / Double(max(1, last.row - first.row + 1))
          let tipProximity = 1.0 / (1.0 + Double(max(0, first.row - chainStartRow)) / (80.0 * scale))
          let score = Double(cluster.count) * density * (0.6 + 0.4 * tipProximity)
          if bestResult == nil || score > bestResult!.score {
            bestResult = (refined, cluster, score)
          }
        }
      }
      return bestResult
    }

    if let fullFit = fitFromSeed(chain) {
      return (fullFit.line, fullFit.inliers)
    }
    // If a wide or translucent flight pulled the initial line away from the barrel,
    // re-seed from the tip-side prefix (works for both long and shorter far-edge chains).
    if chain.count >= minInliers + 6 {
      let barrelPrefix = max(minInliers, min(Int(110 * scale), chain.count * 2 / 3))
      if barrelPrefix < chain.count, let prefixFit = fitFromSeed(Array(chain.prefix(barrelPrefix))) {
        return (prefixFit.line, prefixFit.inliers)
      }
    }
    return nil
  }

  private func detectFromChain(_ chain: [Run], roiMask: [UInt8]) -> Detection? {
    guard let fitted = fitDenseBarrel(chain) else { return nil }
    let line = fitted.line
    let inliers = fitted.inliers
    guard let first = inliers.first, let last = inliers.last else { return nil }

    // A flat strip of uniform width (e.g. a shifted wire) lacks the transition
    // between the thin point, wider barrel and shaft.
    guard let narrow = inliers.map(\.width).min(), let wide = inliers.map(\.width).max(),
      wide > narrow + 1
    else { return nil }

    // Start in a dense barrel/point section to ignore isolated highlights.
    guard
      let start = inliers.indices.first(where: { i in
        i + 4 < inliers.count && inliers[i + 3].row - inliers[i].row <= 4
          && inliers[i + 4].row - inliers[i + 3].row <= max(4, Int(8 * scale))
      })
    else { return nil }

    let startRow = inliers[start].row
    let tipScale = localTipScale(column: line.x(Double(startRow) + 0.5), row: Double(startRow) + 0.5)
    let half = max(1, Int(1.6 * scale))
    let searchRadius = max(2, Int(round(2.5 * scale)))
    let flank = max(3, Int(4 * scale))
    let maxTrace = Int(55 * scale)
    let stopRow = max(rowStartIdx, startRow - maxTrace)
    let stepCount = max(0, startRow - stopRow)

    // Pre-scan the entire forward needle window along the barrel axis so we can:
    // 1. Track slight lateral needle offset (+-2.5*scale px from barrel line, e.g. from side shadows)
    // 2. Detect dark-on-black (coherent darkening), chrome-on-black (coherent brightening),
    //    AND grey-on-green (RGB chrominance) steel points cleanly without noise overshoots
    // 3. Bridge across a low-contrast black-on-black sisal gap into a strong on-axis needle segment
    struct RowSample {
      let row: Int
      let peakX: Double
      let netL1: Double
      let baseLuma: Int
      let isNeedle: Bool
      let isStrongNeedle: Bool
    }

    var profile = [RowSample]()
    profile.reserveCapacity(stepCount)

    let minDarkening = max(7, threshold / 3)
    let minBrightening = max(10, threshold / 2 - 2)
    let minRgbL1Signal = Double(max(36, threshold + 10))
    let minMaxChSignal = Double(max(13, threshold / 2))
    let bridgeStrongL1 = Double(max(65, threshold * 2 + 12))

    roiRgb.withUnsafeBufferPointer { rPtr in
      roiLuma.withUnsafeBufferPointer { lPtr in
        baseline.rgb.withUnsafeBufferPointer { bPtr in
          baseline.luma.withUnsafeBufferPointer { blPtr in
            roiMask.withUnsafeBufferPointer { mPtr in
              guard
                let rb = rPtr.baseAddress,
                let lb = lPtr.baseAddress,
                let bb = bPtr.baseAddress,
                let mb = mPtr.baseAddress
              else { return }

              for step in 1...max(1, stepCount) {
                let row = startRow - step
                if row < stopRow { break }
                let cxF = line.x(Double(row) + 0.5)
                let baseCx = Int(floor(cxF))
                let margin = searchRadius + flank
                guard baseCx - margin >= colStartIdx && baseCx + margin < colEndIdx else { break }

                // Locate the needle ridge within +-searchRadius of the barrel line
                var peakCol = baseCx
                var peakL1 = -1
                for col in (baseCx - searchRadius)...(baseCx + searchRadius) {
                  let d = pixelRGBDiff(col, row, roiRgbPtr: rb, baseRgbPtr: bb)
                  if d.l1 > peakL1 {
                    peakL1 = d.l1
                    peakCol = col
                  }
                }

                // Sub-pixel 3-tap L1 centroid around peakCol (locks tightly onto thin 2.5px needle)
                let pLeft = Double(pixelRGBDiff(peakCol - 1, row, roiRgbPtr: rb, baseRgbPtr: bb).l1)
                let pMid = Double(peakL1)
                let pRight = Double(pixelRGBDiff(peakCol + 1, row, roiRgbPtr: rb, baseRgbPtr: bb).l1)
                let pFloor = min(pLeft, pRight)
                let wL = max(0.0, pLeft - pFloor)
                let wM = max(0.0, pMid - pFloor)
                let wR = max(0.0, pRight - pFloor)
                let wSum = wL + wM + wR
                let subPeakX =
                  Double(peakCol) + 0.5 + (wSum > 1.0 ? (wR - wL) / wSum : 0.0)

                // Evaluate flanks around the tracked peakCol (and baseline line)
                let leftFlank = pixelRGBDiff(peakCol - flank, row, roiRgbPtr: rb, baseRgbPtr: bb)
                let rightFlank = pixelRGBDiff(peakCol + flank, row, roiRgbPtr: rb, baseRgbPtr: bb)
                let flankBgL1 = min(leftFlank.l1, rightFlank.l1)
                let flankCleanMask =
                  mb[roiIndex(peakCol - flank, row)] == 0 || mb[roiIndex(peakCol + flank, row)] == 0

                let leftLuma = Int(lb[roiIndex(peakCol - flank, row)])
                let rightLuma = Int(lb[roiIndex(peakCol + flank, row)])
                let sidesLuma = (leftLuma + rightLuma) / 2

                var darkCount = 0
                var brightCount = 0
                var strongCount = 0
                var coreBestL1 = 0
                var coreSecondL1 = 0
                var coreBestMaxCh = 0

                for col in (peakCol - half)...(peakCol + half) {
                  let ri = roiIndex(col, row)
                  let fi3 = baselineIndex(col, row) * 3
                  if mb[ri] != 0 { strongCount += 1 }
                  let curL = Int(lb[ri])
                  let baseL = transform.predictLuma(
                    baseR: Int(bb[fi3]), baseG: Int(bb[fi3 + 1]), baseB: Int(bb[fi3 + 2]))
                  let darkDelta = baseL - curL
                  if darkDelta >= minDarkening && (sidesLuma - curL >= 7 || darkDelta >= threshold * 2) {
                    darkCount += 1
                  }
                  let brightDelta = curL - baseL
                  if brightDelta >= minBrightening
                    && (curL - sidesLuma >= 8 || brightDelta >= threshold * 2)
                  {
                    brightCount += 1
                  }
                  let d = pixelRGBDiff(col, row, roiRgbPtr: rb, baseRgbPtr: bb)
                  if d.l1 > coreBestL1 {
                    coreSecondL1 = coreBestL1
                    coreBestL1 = d.l1
                  } else if d.l1 > coreSecondL1 {
                    coreSecondL1 = d.l1
                  }
                  if d.maxCh > coreBestMaxCh { coreBestMaxCh = d.maxCh }
                }

                let corePairL1 = Double(coreBestL1 + coreSecondL1) * 0.5
                let netL1 = max(0.0, corePairL1 - Double(flankBgL1) * 0.8)
                let isStrongNarrow = strongCount >= half + 1 && flankCleanMask
                let isCoherentDark = darkCount >= half + 1
                let isCoherentBright = brightCount >= half + 1 && flankCleanMask
                let isChromaNeedle =
                  netL1 >= minRgbL1Signal
                  && Double(coreBestMaxCh) >= minMaxChSignal
                  && (flankBgL1 < threshold * 2 || isStrongNarrow)
                let isNeedle = isCoherentDark || isCoherentBright || isChromaNeedle || isStrongNarrow
                let isStrongNeedle =
                  flankCleanMask
                  && netL1 >= bridgeStrongL1
                  && Double(coreBestMaxCh) >= Double(threshold)

                let peakFi3 = baselineIndex(peakCol, row) * 3
                let peakBaseLuma = transform.predictLuma(
                  baseR: Int(bb[peakFi3]), baseG: Int(bb[peakFi3 + 1]), baseB: Int(bb[peakFi3 + 2]))

                profile.append(
                  RowSample(
                    row: row,
                    peakX: subPeakX,
                    netL1: netL1,
                    baseLuma: peakBaseLuma,
                    isNeedle: isNeedle,
                    isStrongNeedle: isStrongNeedle))
              }
            }
          }
        }
      }
    }

    // Pass 1: Walk forward contiguously from startRow (tolerating brief 1-3 row dips).
    // After any gap (weakRows >= 1), require either a strong needle row OR 2 consecutive
    // needle rows so isolated 1-row noise spikes ahead of the tip can never cause overshoots,
    // while real multi-row dark needles on black sisal always pass through cleanly.
    var bestIdx = -1
    var weakRows = 0
    let minResumeL1 = Double(max(55, threshold * 2))
    for i in profile.indices {
      let s = profile[i]
      if s.isNeedle {
        let strongEnough = s.baseLuma < 50 || s.netL1 >= minResumeL1
        let nextConfirmed =
          i + 1 < profile.count
          && profile[i + 1].isNeedle
          && (profile[i + 1].baseLuma < 50 || profile[i + 1].netL1 >= minResumeL1)
        let confirmedAfterGap =
          weakRows == 0 || s.isStrongNeedle || (strongEnough && nextConfirmed)
        if confirmedAfterGap {
          bestIdx = i
          weakRows = 0
        } else {
          weakRows += 1
          if weakRows >= 4 { break }
        }
      } else {
        weakRows += 1
        if weakRows >= 4 { break }
      }
    }

    // Pass 2: Black-on-black gap bridge!
    // If a sustained, high-contrast, narrow needle segment (>= 4 consecutive strong rows)
    // appears along the extrapolated barrel axis within physical point length, bridge to it —
    // BUT never bridge across colored or bright sisal (red DBULL, green BULL, rings, cream;
    // baseLuma >= 62): a steel needle has clear contrast on non-black beds and cannot vanish
    // across 5+ colored rows only to reappear on a bull/spider wire ahead.
    let headWidth = inliers[start...].prefix(5).map(\.width).min() ?? wide
    let maxBridgeIdx = min(profile.count - 1, Int(34 * tipScale))
    if bestIdx + 4 < maxBridgeIdx {
      var runLen = 0
      var brightGapRows = 0
      var bridgeEnd = -1
      var i = max(0, bestIdx + 1)
      while i <= maxBridgeIdx {
        if profile[i].isStrongNeedle {
          runLen += 1
          brightGapRows = 0
          if runLen >= 4 {
            bridgeEnd = i
          }
        } else {
          if bridgeEnd >= 0 { break }
          runLen = 0
          if !profile[i].isNeedle && profile[i].baseLuma >= 62 {
            brightGapRows += 1
            if brightGapRows >= 5 { break }
          } else {
            brightGapRows = 0
          }
        }
        i += 1
      }
      if bridgeEnd >= 0 {
        bestIdx = bridgeEnd
        var tailWeak = 0
        var j = bridgeEnd + 1
        while j < profile.count {
          let s = profile[j]
          if s.isNeedle {
            let strongEnough = s.baseLuma < 50 || s.netL1 >= minResumeL1
            let nextConfirmed =
              j + 1 < profile.count
              && profile[j + 1].isNeedle
              && (profile[j + 1].baseLuma < 50 || profile[j + 1].netL1 >= minResumeL1)
            let confirmed =
              tailWeak == 0 || s.isStrongNeedle || (strongEnough && nextConfirmed)
            if confirmed {
              bestIdx = j
              tailWeak = 0
            } else {
              tailWeak += 1
              if tailWeak >= 3 { break }
            }
          } else {
            tailWeak += 1
            if tailWeak >= 3 { break }
          }
          j += 1
        }
      }
    }

    var bestTipRow = bestIdx >= 0 ? profile[bestIdx].row : startRow

    // Trim a 1-row optical blur halo in front of a high-contrast tip edge (works whether
    // bestTipRow came from the forward needle trace OR directly from inliers[start]).
    // A 3x3 camera/lens blur bleeds ~12-22% of a high-contrast needle one row ahead of the
    // physical entry point; comparing bestTipRow against bestTipRow+1 trims the halo cleanly
    // without touching uniform faint needles (ratio ~0.85-1.0).
    roiRgb.withUnsafeBufferPointer { rPtr in
      baseline.rgb.withUnsafeBufferPointer { bPtr in
        guard let rb = rPtr.baseAddress, let bb = bPtr.baseAddress else { return }
        if bestTipRow + 1 < rowEndIdx {
          func rowCoreL1(_ r: Int) -> Double {
            let cx = Int(floor(line.x(Double(r) + 0.5)))
            guard cx - half >= colStartIdx && cx + half < colEndIdx else { return 0 }
            var best1 = 0
            var best2 = 0
            for col in (cx - half)...(cx + half) {
              let l1 = pixelRGBDiff(col, r, roiRgbPtr: rb, baseRgbPtr: bb).l1
              if l1 > best1 { best2 = best1; best1 = l1 } else if l1 > best2 { best2 = l1 }
            }
            return Double(best1 + best2) * 0.5
          }
          let curL1 = rowCoreL1(bestTipRow)
          let behindL1 = rowCoreL1(bestTipRow + 1)
          if behindL1 > 90.0 && curL1 < behindL1 * 0.30 {
            bestTipRow += 1
            if bestIdx >= 0 { bestIdx -= 1 }
          }
        }
      }
    }

    // Sub-pixel edge localization:
    // Use partial needle coverage on the pixel immediately ahead of bestTipRow.
    var tipRowContinuous = Double(bestTipRow)
    if bestIdx >= 0 && bestIdx + 1 < profile.count {
      let atTip = profile[bestIdx]
      let ahead = profile[bestIdx + 1]
      if atTip.netL1 > minRgbL1Signal * 1.8 && ahead.netL1 > 10.0 && ahead.netL1 < atTip.netL1 {
        let cov = min(0.55, max(0.0, (ahead.netL1 - 8.0) / max(1.0, atTip.netL1)))
        tipRowContinuous = Double(bestTipRow) - cov
      }
    }

    // Snap lateral tipCol onto the median sub-pixel RGB-L1 ridge of the tip-most
    // needle rows. Searching +-5*scale px with local-ridge prominence cleanly locks
    // onto the steel point even when a unilateral cast shadow shifted the barrel line.
    var tipCol = line.x(tipRowContinuous)
    var ridgeOffsets = [Double]()
    roiRgb.withUnsafeBufferPointer { rPtr in
      baseline.rgb.withUnsafeBufferPointer { bPtr in
        guard let rb = rPtr.baseAddress, let bb = bPtr.baseAddress else { return }
        let sampleRows = min(7, max(3, Int(round(6.0 * scale))))
        let ridgeRadius = max(4, Int(round(5.0 * scale)))
        let wing = max(2, Int(round(2.5 * scale)))
        for offsetRow in 0..<sampleRows {
          let row = bestTipRow + offsetRow
          guard row >= rowStartIdx && row < rowEndIdx else { continue }
          let lineX = line.x(Double(row) + 0.5)
          let baseCx = Int(floor(lineX))
          guard baseCx - ridgeRadius - wing >= colStartIdx
            && baseCx + ridgeRadius + wing < colEndIdx
          else { continue }
          var bestCol = baseCx
          var bestScore = -1
          var bestL1 = 0
          for col in (baseCx - ridgeRadius)...(baseCx + ridgeRadius) {
            let d = pixelRGBDiff(col, row, roiRgbPtr: rb, baseRgbPtr: bb)
            let wL = pixelRGBDiff(col - wing, row, roiRgbPtr: rb, baseRgbPtr: bb).l1
            let wR = pixelRGBDiff(col + wing, row, roiRgbPtr: rb, baseRgbPtr: bb).l1
            // Ridge score favors narrow steel points over broad soft shadows
            let score = d.l1 * 2 - min(wL, wR)
            if score > bestScore {
              bestScore = score
              bestL1 = d.l1
              bestCol = col
            }
          }
          guard bestL1 >= threshold else { continue }
          let pL = Double(pixelRGBDiff(bestCol - 1, row, roiRgbPtr: rb, baseRgbPtr: bb).l1)
          let pM = Double(bestL1)
          let pR = Double(pixelRGBDiff(bestCol + 1, row, roiRgbPtr: rb, baseRgbPtr: bb).l1)
          let pFloor = min(pL, pR)
          let wL = max(0.0, pL - pFloor)
          let wM = max(0.0, pM - pFloor)
          let wR = max(0.0, pR - pFloor)
          let wSum = wL + wM + wR
          let subX = Double(bestCol) + 0.5 + (wSum > 1.0 ? (wR - wL) / wSum : 0.0)
          ridgeOffsets.append(subX - lineX)
        }
      }
    }
    if ridgeOffsets.count >= 3 {
      ridgeOffsets.sort()
      let medOffset = ridgeOffsets[ridgeOffsets.count / 2]
      if abs(medOffset) <= Double(max(4, Int(round(5.0 * scale)))) {
        tipCol += medOffset
      }
    }
    let (x, y) = point(tipCol, tipRowContinuous)
    let (tx, ty) = point(line.x(Double(last.row) + 0.5), Double(last.row) + 0.5)
    let support = Double(inliers.count) / Double(last.row - first.row + 1)
    let visiblePoint = bestTipRow < startRow - 1 || Double(headWidth) <= 5 * scale
    let quality = min(visiblePoint ? 0.95 : 0.6, support * min(1, Double(inliers.count) / (65 * scale)))

    let tipCoords = fullCoords(Int(round(tipCol)), bestTipRow)
    let tailCoords = fullCoords(Int(round(line.x(Double(last.row) + 0.5))), last.row)
    let pad = max(24, Int(24 * scale))
    let bounds = DartPixelRect(
      minX: max(0, min(tipCoords.x, tailCoords.x) - pad),
      minY: max(0, min(tipCoords.y, tailCoords.y) - pad),
      maxX: min(fullWidth, max(tipCoords.x, tailCoords.x) + pad),
      maxY: min(fullHeight, max(tipCoords.y, tailCoords.y) + pad)
    )

    return Detection(
      x: x, y: y, tailX: tx, tailY: ty, quality: quality,
      pixels: inliers.reduce(0) { $0 + $1.width },
      bounds: bounds)
  }
}
