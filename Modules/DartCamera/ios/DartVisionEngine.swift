internal import Foundation

internal final class DartVisionEngine {
  private(set) var homography: DartHomography?
  private(set) var emptyReference: DartFrameBuffer?
  private(set) var previousStable: DartFrameBuffer?
  private(set) var latestFrame: (any DartFrameSource)?
  private(set) var markers: [DartVisionMarker] = []
  private(set) var detectorState: String = "needs_calibration"
  private(set) var lastMotionScore: Double = 0
  private(set) var lastDiffPixels: Int = 0

  var autoDetectEnabled: Bool = true
  var motionThreshold: Double = 0.015
  var diffThreshold: Int = 28

  private var motionGrid: DartMotionGrid?
  private var previousLuma: [UInt8]?
  private var boardMask: [Bool] = []
  private var maskWidth: Int = 0
  private var maskHeight: Int = 0
  private var maskPixelCount: Int = 1

  private var referenceAccumRgb: [UInt16] = []
  private var referenceAccumCount: Int = 0
  private let referenceTargetFrames: Int = 8
  private var pendingReferenceCompletion: ((Bool) -> Void)?

  private var sawMotion: Bool = false
  private var calmSinceTime: TimeInterval = 0
  private var nextDartId: Int = 1
  private let settleDurationSeconds: TimeInterval = 0.35

  func setCalibrationPoints(_ points: [CalibrationPoint]) -> Bool {
    guard let h = DartHomography(calibrationPoints: points) else {
      return false
    }
    let refined = latestFrame?.fullResolution().flatMap { DartRingCalibration($0).refine(h) }
    applyCalibration(refined ?? h)
    return true
  }

  private func applyCalibration(_ h: DartHomography) {
    clearCalibration()
    homography = h
    if let frame = latestFrame {
      rebuildBoardMask(width: frame.width, height: frame.height)
    }
    updateStateLabel()
  }

  func resetCamera() {
    clearCalibration()
    latestFrame = nil
  }

  func clearCalibration() {
    pendingReferenceCompletion?(false)
    pendingReferenceCompletion = nil
    referenceAccumRgb = []
    homography = nil
    motionGrid = nil
    previousLuma = nil
    lastMotionScore = 0
    boardMask = []
    maskWidth = 0
    maskHeight = 0
    lastDiffPixels = 0
    markers = []
    emptyReference = nil
    previousStable = nil
    sawMotion = false
    calmSinceTime = 0
    updateStateLabel()
  }

  func beginReferenceCapture(completion: @escaping (Bool) -> Void) {
    pendingReferenceCompletion?(false)
    guard homography != nil else {
      completion(false)
      return
    }
    emptyReference = nil
    previousStable = nil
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
    calmSinceTime = 0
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
    _ source: any DartFrameSource,
    timestamp: TimeInterval
  ) -> (detected: DartVisionMarker?, boardCleared: Bool) {
    if let previous = latestFrame, previous.width != source.width || previous.height != source.height {
      clearCalibration()
    }
    latestFrame = source
    guard homography != nil else { return (nil, false) }
    if maskWidth != source.width || maskHeight != source.height {
      rebuildBoardMask(width: source.width, height: source.height)
    }
    guard let grid = motionGrid else { return (nil, false) }

    // Only the explicit reference capture needs consecutive full frames.
    if let completion = pendingReferenceCompletion {
      guard let frame = source.fullResolution() else { return (nil, false) }
      if referenceAccumRgb.count != frame.rgb.count {
        referenceAccumRgb = [UInt16](repeating: 0, count: frame.rgb.count)
        referenceAccumCount = 0
      }
      for i in 0..<frame.rgb.count {
        referenceAccumRgb[i] += UInt16(frame.rgb[i])
      }
      referenceAccumCount += 1
      if referenceAccumCount >= referenceTargetFrames {
        var avgRgb = [UInt8](repeating: 0, count: frame.rgb.count)
        var avgLuma = [UInt8](repeating: 0, count: frame.width * frame.height)
        for i in 0..<(frame.width * frame.height) {
          let r = UInt8(referenceAccumRgb[i * 3] / UInt16(referenceAccumCount))
          let g = UInt8(referenceAccumRgb[i * 3 + 1] / UInt16(referenceAccumCount))
          let b = UInt8(referenceAccumRgb[i * 3 + 2] / UInt16(referenceAccumCount))
          avgRgb[i * 3] = r
          avgRgb[i * 3 + 1] = g
          avgRgb[i * 3 + 2] = b
          avgLuma[i] = UInt8((Int(r) * 77 + Int(g) * 150 + Int(b) * 29) >> 8)
        }
        let ref = DartFrameBuffer(width: frame.width, height: frame.height, rgb: avgRgb, luma: avgLuma)
        referenceAccumRgb = []
        emptyReference = ref
        previousStable = ref
        previousLuma = frame.motionLuma(grid)
        markers = []
        pendingReferenceCompletion = nil
        sawMotion = false
        updateStateLabel()
        completion(true)
      }
      return (nil, false)
    }

    guard let emptyRef = emptyReference, let prevStable = previousStable,
      let samples = source.motionLuma(grid)
    else { return (nil, false) }
    let previous = previousLuma
    previousLuma = samples
    guard let previous else { return (nil, false) }
    let motion = grid.motion(samples, from: previous)
    lastMotionScore = motion.global

    guard autoDetectEnabled else {
      sawMotion = false
      calmSinceTime = 0
      detectorState = "paused"
      return (nil, false)
    }

    if motion.global > motionThreshold || motion.local > max(0.08, motionThreshold * 6) {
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

      // A hand or a brief shake can leave the board unchanged. Check the
      // settled samples against the last accepted board before decoding RGB.
      guard let stable = prevStable.motionLuma(grid) else { return (nil, false) }
      let change = grid.motion(samples, from: stable)
      if change.local < 0.03 && change.global < motionThreshold {
        sawMotion = false
        calmSinceTime = 0
        lastDiffPixels = 0
        updateStateLabel()
        return (nil, false)
      }
      // If the buffer is temporarily unavailable, retry on the next calm frame.
      guard let frame = source.fullResolution() else { return (nil, false) }
      sawMotion = false
      calmSinceTime = 0

      // Check if darts were pulled (board back to empty reference)
      if !markers.isEmpty && isBoardClear(current: frame, empty: emptyRef, previous: prevStable) {
        previousStable = frame
        markers = []
        lastDiffPixels = 0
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
      homography != nil, pendingReferenceCompletion == nil,
      let baseline = previousStable,
      let frame = latestFrame?.fullResolution()
    else {
      return nil
    }
    if let marker = detectNewDart(current: frame, baseline: baseline) {
      sawMotion = false
      calmSinceTime = 0
      previousStable = frame
      markers.append(marker)
      updateStateLabel()
      return marker
    }
    return nil
  }

  func autoCalibrateFromLatestFrame() -> [CalibrationPoint]? {
    guard let frame = latestFrame?.fullResolution(), let h = DartRingCalibration(frame).automatic() else {
      return nil
    }
    applyCalibration(h)
    return h.anchorPoints
  }

  // MARK: - Private helpers

  private func updateStateLabel() {
    if homography == nil {
      detectorState = "needs_calibration"
    } else if pendingReferenceCompletion != nil {
      detectorState = "capturing_ref"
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
    motionGrid = DartMotionGrid(width: width, height: height, mask: mask)
    boardMask = mask
    maskWidth = width
    maskHeight = height
    maskPixelCount = max(1, count)
  }

  // Judge removal on pixels that previously belonged to darts. Background
  // noise elsewhere should not prevent a new visit from starting.
  private func isBoardClear(current: DartFrameBuffer, empty: DartFrameBuffer, previous: DartFrameBuffer)
    -> Bool
  {
    let before = previous.brightnessShift(from: empty)
    let after = current.brightnessShift(from: empty)
    var occupied = 0
    var remaining = 0
    for i in boardMask.indices where boardMask[i] {
      guard previous.changed(at: i, from: empty, shift: before, threshold: diffThreshold) else { continue }
      occupied += 1
      if current.changed(at: i, from: empty, shift: after, threshold: diffThreshold) { remaining += 1 }
    }
    return occupied > 0 && remaining * 10 < occupied
  }

  private func detectNewDart(current: DartFrameBuffer, baseline: DartFrameBuffer) -> DartVisionMarker? {
    guard let h = homography, let empty = emptyReference,
      current.width == baseline.width, current.height == baseline.height
    else { return nil }

    let shift = current.brightnessShift(from: baseline)
    let emptyShift = markers.isEmpty ? shift : current.brightnessShift(from: empty)
    var mask = [Bool](repeating: false, count: current.luma.count)
    var changed = 0
    var added = 0
    var totalAdded = 0
    for i in mask.indices {
      guard current.changed(at: i, from: baseline, shift: shift, threshold: diffThreshold) else { continue }
      // A shaft may extend beyond the board. Only gate its entry point.
      let isNew =
        markers.isEmpty || current.changed(at: i, from: empty, shift: emptyShift, threshold: diffThreshold)
      mask[i] = isNew
      if isNew { totalAdded += 1 }
      if boardMask[i] {
        changed += 1
        if isNew { added += 1 }
      }
    }
    lastDiffPixels = changed
    // A low-contrast point can be the only part inside the board mask.
    guard totalAdded >= 24, added * 2 >= changed, changed < maskPixelCount / 4 else { return nil }
    let detector = DartTipDetector(
      current: current, baseline: baseline, board: h, threshold: diffThreshold, shift: shift)
    guard let tip = detector.detect(mask: mask),
      let mm = h.normToBoard(normX: tip.x, normY: tip.y),
      hypot(mm.xMm, mm.yMm) <= 215
    else { return nil }

    let margin = DartBoardScorer.wireDistance(x: mm.xMm, y: mm.yMm)
    // A movement of 1–2 sensor pixels may cross a wire at the far end.
    // Confidence is a review heuristic, not a probability.
    let quality = min(tip.quality, 0.3 + margin / 5)
    let hit = DartBoardScorer.score(
      id: nextDartId, xMm: mm.xMm, yMm: mm.yMm,
      normX: tip.x, normY: tip.y,
      confidence: quality, diffPixels: tip.pixels)
    nextDartId += 1
    return DartVisionMarker(
      hit: hit, tipNormX: tip.x, tipNormY: tip.y,
      tailNormX: tip.tailX, tailNormY: tip.tailY)
  }
}
