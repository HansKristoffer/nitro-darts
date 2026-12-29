internal import Foundation

internal final class DartVisionEngine {
  private(set) var homography: DartHomography?
  private(set) var emptyReference: DartFrameBuffer?
  private(set) var previousStable: DartFrameBuffer?
  private(set) var latestFrame: DartFrameBuffer?
  private(set) var markers: [DartVisionMarker] = []
  private(set) var detectorState: String = "needs_calibration"
  private(set) var lastMotionScore: Double = 0
  private(set) var lastDiffPixels: Int = 0

  var autoDetectEnabled: Bool = true
  var motionThreshold: Double = 0.015
  var diffThreshold: Int = 28

  private var prevFrame: DartFrameBuffer?
  private var boardMask: [Bool] = []
  private var maskWidth: Int = 0
  private var maskHeight: Int = 0
  private var maskPixelCount: Int = 1

  private var referenceAccumRgb: [Int] = []
  private var referenceAccumCount: Int = 0
  private var referenceTargetFrames: Int = 8
  private var pendingReferenceCompletion: ((Bool) -> Void)?

  private var sawMotion: Bool = false
  private var calmSinceTime: TimeInterval = 0
  private var nextDartId: Int = 1
  private let settleDurationSeconds: TimeInterval = 0.35

  func setCalibrationPoints(_ points: [CalibrationPoint]) -> Bool {
    guard let h = DartHomography(calibrationPoints: points) else {
      return false
    }
    homography = h
    if let frame = latestFrame {
      rebuildBoardMask(width: frame.width, height: frame.height)
    }
    updateStateLabel()
    return true
  }

  func clearCalibration() {
    homography = nil
    boardMask = []
    markers = []
    emptyReference = nil
    previousStable = nil
    sawMotion = false
    updateStateLabel()
  }

  func beginReferenceCapture(completion: @escaping (Bool) -> Void) {
    pendingReferenceCompletion?(false)
    pendingReferenceCompletion = completion
    referenceAccumRgb = []
    referenceAccumCount = 0
    sawMotion = false
    markers = []
    detectorState = "capturing_ref"
  }

  func resetVisit() {
    previousStable = emptyReference
    markers = []
    sawMotion = false
    updateStateLabel()
  }

  func scoreNormalizedPoint(normX: Double, normY: Double) -> DartHitEvent {
    guard let h = homography, let mm = h.normToBoard(normX: normX, normY: normY) else {
      return DartHitEvent(
        id: 0,
        label: "UNCAL",
        segment: 0,
        multiplier: 0,
        score: 0,
        xMm: 0,
        yMm: 0,
        rMm: 0,
        angleDeg: 0,
        normX: normX,
        normY: normY,
        confidence: 0,
        diffPixels: 0
      )
    }
    return DartBoardScorer.score(
      id: 0,
      xMm: mm.xMm,
      yMm: mm.yMm,
      normX: normX,
      normY: normY,
      confidence: 1.0,
      diffPixels: 0
    )
  }

  /// Processes a new video frame on the capture queue.
  /// Returns an optional detected dart marker or boardCleared flag.
  func processFrame(
    _ frame: DartFrameBuffer,
    timestamp: TimeInterval
  ) -> (detected: DartVisionMarker?, boardCleared: Bool) {
    latestFrame = frame

    if homography != nil && (maskWidth != frame.width || maskHeight != frame.height) {
      rebuildBoardMask(width: frame.width, height: frame.height)
    }

    // 1. If capturing empty board reference, average N frames
    if let completion = pendingReferenceCompletion {
      if referenceAccumRgb.count != frame.rgb.count {
        referenceAccumRgb = [Int](repeating: 0, count: frame.rgb.count)
        referenceAccumCount = 0
      }
      for i in 0..<frame.rgb.count {
        referenceAccumRgb[i] += Int(frame.rgb[i])
      }
      referenceAccumCount += 1
      if referenceAccumCount >= referenceTargetFrames {
        var avgRgb = [UInt8](repeating: 0, count: frame.rgb.count)
        var avgLuma = [UInt8](repeating: 0, count: frame.width * frame.height)
        for i in 0..<(frame.width * frame.height) {
          let r = UInt8(referenceAccumRgb[i * 3] / referenceAccumCount)
          let g = UInt8(referenceAccumRgb[i * 3 + 1] / referenceAccumCount)
          let b = UInt8(referenceAccumRgb[i * 3 + 2] / referenceAccumCount)
          avgRgb[i * 3] = r
          avgRgb[i * 3 + 1] = g
          avgRgb[i * 3 + 2] = b
          avgLuma[i] = UInt8((Int(r) * 77 + Int(g) * 150 + Int(b) * 29) >> 8)
        }
        let ref = DartFrameBuffer(width: frame.width, height: frame.height, rgb: avgRgb, luma: avgLuma)
        emptyReference = ref
        previousStable = ref
        markers = []
        pendingReferenceCompletion = nil
        sawMotion = false
        updateStateLabel()
        completion(true)
      }
      prevFrame = frame
      return (nil, false)
    }

    // 2. Compute frame-to-frame motion inside board region
    let motion = computeMotionScore(current: frame, previous: prevFrame)
    lastMotionScore = motion
    prevFrame = frame

    guard homography != nil, let emptyRef = emptyReference, let prevStable = previousStable else {
      updateStateLabel()
      return (nil, false)
    }

    guard autoDetectEnabled else {
      detectorState = "paused"
      return (nil, false)
    }

    if motion > motionThreshold {
      sawMotion = true
      calmSinceTime = 0
      detectorState = "motion"
      return (nil, false)
    }

    if sawMotion {
      if calmSinceTime == 0 {
        calmSinceTime = timestamp
        detectorState = "settling"
        return (nil, false)
      }
      if timestamp - calmSinceTime < settleDurationSeconds {
        detectorState = "settling"
        return (nil, false)
      }

      // Scene settled after motion!
      sawMotion = false
      calmSinceTime = 0

      // Check if darts were pulled (board back to empty reference)
      let diffToEmpty = countChangedPixels(current: frame, reference: emptyRef)
      if !markers.isEmpty && diffToEmpty < 55 {
        previousStable = frame
        markers = []
        lastDiffPixels = diffToEmpty
        updateStateLabel()
        return (nil, true)
      }

      // Otherwise try detecting a newly landed dart vs previous stable state
      if let marker = detectNewDart(current: frame, baseline: prevStable) {
        previousStable = frame
        markers.append(marker)
        updateStateLabel()
        return (marker, false)
      }

      updateStateLabel()
      return (nil, false)
    }

    updateStateLabel()
    return (nil, false)
  }

  /// Manual trigger for debugging without waiting for motion/settle.
  func detectNow() -> DartVisionMarker? {
    guard
      homography != nil,
      let frame = latestFrame,
      let baseline = previousStable ?? emptyReference
    else {
      return nil
    }
    if let marker = detectNewDart(current: frame, baseline: baseline) {
      previousStable = frame
      markers.append(marker)
      updateStateLabel()
      return marker
    }
    return nil
  }

  /// Auto-detects the red/green scoring rings + bullseye on the latest frame and returns
  /// the 4 canonical outer-double wire points (5|20, 13|6, 17|3, 8|11).
  func autoCalibrateFromLatestFrame() -> [CalibrationPoint]? {
    guard let frame = latestFrame else { return nil }
    let w = frame.width
    let h = frame.height
    var ringMask = [Bool](repeating: false, count: w * h)
    var redMask = [Bool](repeating: false, count: w * h)

    for i in 0..<(w * h) {
      let r = Double(frame.rgb[i * 3])
      let g = Double(frame.rgb[i * 3 + 1])
      let b = Double(frame.rgb[i * 3 + 2])
      let maxC = max(r, max(g, b))
      let minC = min(r, min(g, b))
      let delta = maxC - minC
      guard maxC > 55, delta > 32 else { continue }
      let sat = delta / maxC
      guard sat > 0.32 else { continue }

      var hue: Double = 0
      if maxC == r {
        hue = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
      } else if maxC == g {
        hue = 60.0 * (((b - r) / delta) + 2.0)
      } else {
        hue = 60.0 * (((r - g) / delta) + 4.0)
      }
      if hue < 0 { hue += 360.0 }

      let isRed = hue <= 18.0 || hue >= 338.0
      let isGreen = hue >= 95.0 && hue <= 172.0
      if isRed {
        redMask[i] = true
        ringMask[i] = true
      } else if isGreen {
        ringMask[i] = true
      }
    }

    // Find approximate board centroid from ring pixels
    var sumX = 0.0
    var sumY = 0.0
    var ringCount = 0
    for y in 0..<h {
      for x in 0..<w where ringMask[y * w + x] {
        sumX += Double(x)
        sumY += Double(y)
        ringCount += 1
      }
    }
    guard ringCount > 250 else { return nil }
    let approxCx = sumX / Double(ringCount)
    let approxCy = sumY / Double(ringCount)

    // Find inner bull (compact red connected component closest to board centroid)
    var visited = [Bool](repeating: false, count: w * h)
    var bestBullX = approxCx
    var bestBullY = approxCy
    var bestBullDist = Double.greatestFiniteMagnitude
    var queue = [Int]()

    let searchR = min(w, h) / 4
    let yMin = max(0, Int(approxCy) - searchR)
    let yMax = min(h - 1, Int(approxCy) + searchR)
    let xMin = max(0, Int(approxCx) - searchR)
    let xMax = min(w - 1, Int(approxCx) + searchR)

    for y in yMin...yMax {
      for x in xMin...xMax {
        let idx = y * w + x
        guard redMask[idx] && !visited[idx] else { continue }
        visited[idx] = true
        queue.removeAll(keepingCapacity: true)
        queue.append(idx)
        var head = 0
        var cSumX = 0.0
        var cSumY = 0.0
        while head < queue.count {
          let cur = queue[head]
          head += 1
          let cx = cur % w
          let cy = cur / w
          cSumX += Double(cx)
          cSumY += Double(cy)
          let neighbors = [
            (cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1),
          ]
          for (nx, ny) in neighbors where nx >= xMin && nx <= xMax && ny >= yMin && ny <= yMax {
            let nIdx = ny * w + nx
            if redMask[nIdx] && !visited[nIdx] {
              visited[nIdx] = true
              queue.append(nIdx)
            }
          }
        }
        let area = queue.count
        if area >= 6 && area <= 350 {
          let bx = cSumX / Double(area)
          let by = cSumY / Double(area)
          let d = hypot(bx - approxCx, by - approxCy)
          if d < bestBullDist {
            bestBullDist = d
            bestBullX = bx
            bestBullY = by
          }
        }
      }
    }

    // Raycast outward from bull along 4 canonical directions (-99, -9, +81, +171 deg)
    // and pick the outermost ring pixel on each ray (averaging +-4 deg for stability)
    let anglesDeg = [-99.0, -9.0, 81.0, 171.0]
    let maxRay = Int(hypot(Double(w), Double(h)) * 0.48)
    var pts: [CalibrationPoint] = []

    for baseDeg in anglesDeg {
      var radii: [Double] = []
      for offset in stride(from: -4.0, through: 4.0, by: 2.0) {
        let rad = (baseDeg + offset) * Double.pi / 180.0
        let dx = cos(rad)
        let dy = sin(rad)
        var lastHit = -1
        for r in 20..<maxRay {
          let px = Int(round(bestBullX + dx * Double(r)))
          let py = Int(round(bestBullY + dy * Double(r)))
          if px < 0 || px >= w || py < 0 || py >= h { break }
          if ringMask[py * w + px] {
            lastHit = r
          }
        }
        if lastHit > 25 {
          radii.append(Double(lastHit))
        }
      }
      guard !radii.isEmpty else { return nil }
      radii.sort()
      let medR = radii[radii.count / 2]
      let rad = baseDeg * Double.pi / 180.0
      let normX = (bestBullX + cos(rad) * medR) / Double(w)
      let normY = (bestBullY + sin(rad) * medR) / Double(h)
      pts.append(CalibrationPoint(normX: normX, normY: normY))
    }

    guard setCalibrationPoints(pts) else { return nil }
    return pts
  }

  // MARK: - Private helpers

  private func updateStateLabel() {
    if homography == nil {
      detectorState = "needs_calibration"
    } else if emptyReference == nil {
      detectorState = "needs_reference"
    } else if !autoDetectEnabled {
      detectorState = "paused"
    } else {
      detectorState = "armed"
    }
  }

  private func rebuildBoardMask(width: Int, height: Int) {
    guard let h = homography else {
      boardMask = []
      return
    }
    var mask = [Bool](repeating: false, count: width * height)
    var count = 0
    for y in 0..<height {
      let ny = (Double(y) + 0.5) / Double(height)
      for x in 0..<width {
        let nx = (Double(x) + 0.5) / Double(width)
        if let mm = h.normToBoard(normX: nx, normY: ny) {
          // Include out to 215 mm (slightly beyond double ring to catch misses cleanly)
          if mm.xMm * mm.xMm + mm.yMm * mm.yMm <= 215.0 * 215.0 {
            mask[y * width + x] = true
            count += 1
          }
        }
      }
    }
    boardMask = mask
    maskWidth = width
    maskHeight = height
    maskPixelCount = max(1, count)
  }

  private func computeMotionScore(current: DartFrameBuffer, previous: DartFrameBuffer?) -> Double {
    guard let prev = previous, prev.width == current.width, prev.height == current.height else {
      return 0
    }
    let useMask = boardMask.count == current.width * current.height
    var moved = 0
    var total = 0
    let step = 2
    for y in stride(from: 0, to: current.height, by: step) {
      let row = y * current.width
      for x in stride(from: 0, to: current.width, by: step) {
        let idx = row + x
        if useMask && !boardMask[idx] { continue }
        total += 1
        let d = abs(Int(current.luma[idx]) - Int(prev.luma[idx]))
        if d > 18 {
          moved += 1
        }
      }
    }
    return total > 0 ? Double(moved) / Double(total) : 0
  }

  private func countChangedPixels(current: DartFrameBuffer, reference: DartFrameBuffer) -> Int {
    guard current.width == reference.width, current.height == reference.height else { return 0 }
    let useMask = boardMask.count == current.width * current.height
    var changed = 0
    for i in 0..<(current.width * current.height) {
      if useMask && !boardMask[i] { continue }
      let dr = abs(Int(current.rgb[i * 3]) - Int(reference.rgb[i * 3]))
      let dg = abs(Int(current.rgb[i * 3 + 1]) - Int(reference.rgb[i * 3 + 1]))
      let db = abs(Int(current.rgb[i * 3 + 2]) - Int(reference.rgb[i * 3 + 2]))
      if max(dr, max(dg, db)) >= diffThreshold {
        changed += 1
      }
    }
    return changed
  }

  private func detectNewDart(current: DartFrameBuffer, baseline: DartFrameBuffer) -> DartVisionMarker? {
    guard
      let h = homography,
      current.width == baseline.width,
      current.height == baseline.height
    else {
      return nil
    }
    let w = current.width
    let hPx = current.height
    let useMask = boardMask.count == w * hPx
    var fg = [Bool](repeating: false, count: w * hPx)
    var totalChanged = 0

    for i in 0..<(w * hPx) {
      if useMask && !boardMask[i] { continue }
      let dr = abs(Int(current.rgb[i * 3]) - Int(baseline.rgb[i * 3]))
      let dg = abs(Int(current.rgb[i * 3 + 1]) - Int(baseline.rgb[i * 3 + 1]))
      let db = abs(Int(current.rgb[i * 3 + 2]) - Int(baseline.rgb[i * 3 + 2]))
      if max(dr, max(dg, db)) >= diffThreshold {
        fg[i] = true
        totalChanged += 1
      }
    }

    lastDiffPixels = totalChanged
    guard totalChanged >= 35 else { return nil }

    // Connected components to isolate the newly landed dart blob
    var visited = [Bool](repeating: false, count: w * hPx)
    var bestBlob: [Int] = []
    var queue: [Int] = []

    for i in 0..<(w * hPx) where fg[i] && !visited[i] {
      visited[i] = true
      queue.removeAll(keepingCapacity: true)
      queue.append(i)
      var head = 0
      while head < queue.count {
        let cur = queue[head]
        head += 1
        let cx = cur % w
        let cy = cur / w
        let nbs = [(cx - 1, cy), (cx + 1, cy), (cx, cy - 1), (cx, cy + 1)]
        for (nx, ny) in nbs where nx >= 0 && nx < w && ny >= 0 && ny < hPx {
          let nIdx = ny * w + nx
          if fg[nIdx] && !visited[nIdx] {
            visited[nIdx] = true
            queue.append(nIdx)
          }
        }
      }
      if queue.count > bestBlob.count {
        bestBlob = queue
      }
    }

    guard bestBlob.count >= 35 else { return nil }

    // Fit principal axis (PCA) to the dart blob
    var meanX = 0.0
    var meanY = 0.0
    for idx in bestBlob {
      meanX += Double(idx % w)
      meanY += Double(idx / w)
    }
    let n = Double(bestBlob.count)
    meanX /= n
    meanY /= n

    var sxx = 0.0
    var syy = 0.0
    var sxy = 0.0
    for idx in bestBlob {
      let dx = Double(idx % w) - meanX
      let dy = Double(idx / w) - meanY
      sxx += dx * dx
      syy += dy * dy
      sxy += dx * dy
    }

    let theta = 0.5 * atan2(2.0 * sxy, sxx - syy)
    var ax = cos(theta)
    var ay = sin(theta)

    // Orient principal axis toward the top of the board (camera direction), where the dart tip enters
    let topDir = h.topBoardDirectionNorm()
    let topPxX = topDir.dx * Double(w)
    let topPxY = topDir.dy * Double(hPx)
    if ax * topPxX + ay * topPxY < 0 {
      ax = -ax
      ay = -ay
    }

    // Project blob pixels onto axis to locate tip-end (max proj) and tail-end (min proj)
    var maxProj = -Double.greatestFiniteMagnitude
    var minProj = Double.greatestFiniteMagnitude
    for idx in bestBlob {
      let dx = Double(idx % w) - meanX
      let dy = Double(idx / w) - meanY
      let proj = dx * ax + dy * ay
      if proj > maxProj { maxProj = proj }
      if proj < minProj { minProj = proj }
    }

    var tipPxX = meanX + ax * maxProj
    var tipPxY = meanY + ay * maxProj
    let tailPxX = meanX + ax * minProj
    let tailPxY = meanY + ay * minProj

    // Fine steel-point continuation: trace up to 12 px ahead along the barrel axis
    // using a gentler threshold to catch dark steel needles entering black sisal.
    let needleThreshold = max(12, diffThreshold / 2)
    var lastNeedleStep = 0.0
    var missedSteps = 0
    for step in 1...12 {
      let sx = Int(round(tipPxX + ax * Double(step)))
      let sy = Int(round(tipPxY + ay * Double(step)))
      guard sx >= 1 && sx < w - 1 && sy >= 1 && sy < hPx - 1 else { break }
      var bestDelta = 0
      for oy in -1...1 {
        for ox in -1...1 {
          let pIdx = (sy + oy) * w + (sx + ox)
          let dr = abs(Int(current.rgb[pIdx * 3]) - Int(baseline.rgb[pIdx * 3]))
          let dg = abs(Int(current.rgb[pIdx * 3 + 1]) - Int(baseline.rgb[pIdx * 3 + 1]))
          let db = abs(Int(current.rgb[pIdx * 3 + 2]) - Int(baseline.rgb[pIdx * 3 + 2]))
          bestDelta = max(bestDelta, max(dr, max(dg, db)))
        }
      }
      if bestDelta >= needleThreshold {
        lastNeedleStep = Double(step)
        missedSteps = 0
      } else {
        missedSteps += 1
        if missedSteps >= 3 { break }
      }
    }
    tipPxX += ax * lastNeedleStep
    tipPxY += ay * lastNeedleStep

    let tipNormX = tipPxX / Double(w)
    let tipNormY = tipPxY / Double(hPx)
    let tailNormX = tailPxX / Double(w)
    let tailNormY = tailPxY / Double(hPx)

    guard let mm = h.normToBoard(normX: tipNormX, normY: tipNormY) else {
      return nil
    }

    // Confidence scales with blob elongation + reasonable area
    let lengthPx = max(1.0, maxProj - minProj)
    let confidence = min(0.99, max(0.35, min(1.0, lengthPx / 45.0) * 0.7 + min(1.0, n / 250.0) * 0.3))
    let dartId = nextDartId
    nextDartId += 1

    let hit = DartBoardScorer.score(
      id: dartId,
      xMm: mm.xMm,
      yMm: mm.yMm,
      normX: tipNormX,
      normY: tipNormY,
      confidence: confidence,
      diffPixels: bestBlob.count
    )

    return DartVisionMarker(
      hit: hit,
      tipNormX: tipNormX,
      tipNormY: tipNormY,
      tailNormX: tailNormX,
      tailNormY: tailNormY
    )
  }
}
