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
  private let transpose, reverse: Bool
  private let rows, columns: Int
  private let rowStartIdx, rowEndIdx, colStartIdx, colEndIdx: Int
  private let scale: Double
  private let threshold: Int
  private let shift: Int

  init(
    fullWidth: Int,
    fullHeight: Int,
    roi: DartPixelRect,
    roiRgb: [UInt8],
    roiLuma: [UInt8],
    baseline: DartFrameBuffer,
    board: DartHomography,
    threshold: Int,
    shift: Int
  ) {
    self.fullWidth = fullWidth
    self.fullHeight = fullHeight
    self.roi = roi
    self.roiRgb = roiRgb
    self.roiLuma = roiLuma
    self.baseline = baseline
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
    self.shift = shift
  }

  @inline(__always)
  private func fullCoords(_ column: Int, _ row: Int) -> (x: Int, y: Int) {
    let y = reverse ? rows - 1 - row : row
    return transpose ? (y, column) : (column, y)
  }

  @inline(__always)
  private func fullIndex(_ column: Int, _ row: Int) -> Int {
    let (fx, fy) = fullCoords(column, row)
    return fy * fullWidth + fx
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
    let fi3 = fullIndex(column, row) * 3
    let dr = abs(Int(roiRgbPtr[ri3]) - Int(baseRgbPtr[fi3]) - shift)
    let dg = abs(Int(roiRgbPtr[ri3 + 1]) - Int(baseRgbPtr[fi3 + 1]) - shift)
    let db = abs(Int(roiRgbPtr[ri3 + 2]) - Int(baseRgbPtr[fi3 + 2]) - shift)
    return (dr + dg + db, max(dr, max(dg, db)))
  }

  /// Connect thin runs across small holes from wires, highlights and dark beds.
  /// Scans strictly within ROI bounds using fast contiguous pointer access.
  private func shaft(_ roiMask: [UInt8]) -> [Run] {
    var runs = [Run]()
    runs.reserveCapacity(512)
    let maxWidth = Int(23 * scale)
    let minWidth = max(2, Int(2.5 * scale))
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

    guard !runs.isEmpty, runs[best].support >= max(12, Int(30 * scale)) else { return [] }
    var chain = [Run]()
    var next: Int? = best
    while let i = next {
      chain.append(runs[i])
      next = runs[i].previous
    }
    return chain.reversed()
  }

  func detect(roiMask: [UInt8]) -> Detection? {
    let chain = shaft(roiMask)
    guard var line = Line(chain, scale: scale) else { return nil }
    var inliers = chain
    for tolerance in [5.0, 2.5, 1.6] {
      let next = chain.filter {
        abs($0.centre - line.x(Double($0.row) + 0.5)) <= max(1.0, tolerance * scale)
      }
      guard let fit = Line(next, scale: scale) else { return nil }
      line = fit
      inliers = next
    }
    guard let first = inliers.first, let last = inliers.last,
      abs(line.slope) < 1.3, inliers.count >= max(12, Int(26 * scale)),
      inliers.count * 2 > last.row - first.row
    else { return nil }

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
                let blb = blPtr.baseAddress,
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
                  let fi = fullIndex(col, row)
                  if mb[ri] != 0 { strongCount += 1 }
                  let curL = Int(lb[ri])
                  let baseL = Int(blb[fi]) + shift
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

                profile.append(
                  RowSample(
                    row: row,
                    peakX: subPeakX,
                    netL1: netL1,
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
    for i in profile.indices {
      let s = profile[i]
      if s.isNeedle {
        let confirmedAfterGap =
          weakRows == 0 || s.isStrongNeedle || (i + 1 < profile.count && profile[i + 1].isNeedle)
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
    // appears along the extrapolated barrel axis within physical point length, bridge to it!
    let headWidth = inliers[start...].prefix(5).map(\.width).min() ?? wide
    let maxBridgeIdx = min(profile.count - 1, Int(44 * scale))
    if bestIdx + 4 < maxBridgeIdx {
      var runLen = 0
      var bridgeEnd = -1
      var i = max(0, bestIdx + 1)
      while i <= maxBridgeIdx {
        if profile[i].isStrongNeedle {
          runLen += 1
          if runLen >= 4 {
            bridgeEnd = i
          }
        } else {
          if bridgeEnd >= 0 { break }
          runLen = 0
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
            let confirmed =
              tailWeak == 0 || s.isStrongNeedle || (j + 1 < profile.count && profile[j + 1].isNeedle)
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
