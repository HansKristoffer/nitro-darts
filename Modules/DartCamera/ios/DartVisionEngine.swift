internal import Foundation

internal final class DartVisionEngine {
  static let dartsPerVisit = 3

  private(set) var homography: DartHomography?
  private(set) var emptyReference: DartFrameBuffer?
  private(set) var previousStable: DartFrameBuffer?
  private(set) var lastVisitSnapshot: DartFrameBuffer?
  private(set) var latestFrame: (any DartFrameSource)?
  private(set) var markers: [DartVisionMarker] = []
  private(set) var detectorState: String = "needs_calibration"
  private(set) var lastMotionScore: Double = 0
  private(set) var lastDiffPixels: Int = 0

  var autoDetectEnabled: Bool = true
  var autoRealignEnabled: Bool = true
  var motionThreshold: Double = 0.015
  var diffThreshold: Int = 28

  private var pendingStartupRefine: Bool = false
  private var lastRealignAttemptTime: TimeInterval = 0
  private let minRealignIntervalSeconds: TimeInterval = 1.5
  private var pendingRealignEvent: (points: [CalibrationPoint], driftPx: Double)?

  func consumeRealignEvent() -> (points: [CalibrationPoint], driftPx: Double)? {
    let event = pendingRealignEvent
    pendingRealignEvent = nil
    return event
  }

  private var motionGrid: DartMotionGrid?
  private var previousLuma: [UInt8] = []
  private var currentLuma: [UInt8] = []
  private var emptyLuma: [UInt8] = []
  private var stableLuma: [UInt8] = []
  private var hasPreviousLuma: Bool = false
  private var tileCounts: [Int32] = []

  private var boardMask: [Bool] = []
  private var boardBounds: DartPixelRect = DartPixelRect(minX: 0, minY: 0, maxX: 0, maxY: 0)
  private var boardDiameterPx: Double = 600
  private var maskWidth: Int = 0
  private var maskHeight: Int = 0
  private var maskPixelCount: Int = 1
  private var markerBounds: [DartPixelRect] = []

  // Reusable compact ROI scratch buffers (avoids multi-MB heap allocations per dart)
  private var roiMaskScratch: [UInt8] = []
  private var roiRgbScratch: [UInt8] = []
  private var roiLumaScratch: [UInt8] = []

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
    let refined: DartHomography?
    if let src = latestFrame {
      refined = src.withBGRA { ptr, stride in
        DartRingCalibration(bgra: ptr, width: src.width, height: src.height, bytesPerRow: stride).refine(h)
      } ?? src.fullResolution().flatMap { DartRingCalibration($0).refine(h) }
      pendingStartupRefine = false
    } else {
      refined = nil
      // Defer ring refinement until the first video frame arrives (e.g. restored calibration on launch).
      pendingStartupRefine = autoRealignEnabled
    }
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
    previousLuma = []
    currentLuma = []
    emptyLuma = []
    stableLuma = []
    hasPreviousLuma = false
    tileCounts = []
    lastMotionScore = 0
    boardMask = []
    boardBounds = DartPixelRect(minX: 0, minY: 0, maxX: 0, maxY: 0)
    maskWidth = 0
    maskHeight = 0
    lastDiffPixels = 0
    markers = []
    markerBounds = []
    emptyReference = nil
    previousStable = nil
    lastVisitSnapshot = nil
    pendingStartupRefine = false
    lastRealignAttemptTime = 0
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
    emptyLuma = []
    stableLuma = []
    hasPreviousLuma = false
    pendingReferenceCompletion = completion
    referenceAccumRgb = []
    referenceAccumCount = 0
    sawMotion = false
    markers = []
    markerBounds = []
    detectorState = "capturing_ref"
  }

  func resetVisit() {
    previousStable = emptyReference
    stableLuma = emptyLuma
    markers = []
    markerBounds = []
    sawMotion = false
    calmSinceTime = 0
    updateStateLabel()
  }

  /// Returns the most recent settled frame containing the thrown darts (preserved even
  /// right after the player pulls the 3 darts so late score adjustments can still save it).
  func snapshotForPhotoExport() -> DartFrameBuffer? {
    return lastVisitSnapshot ?? previousStable ?? latestFrame?.fullResolution()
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

    // Startup refinement for a calibration restored from storage before frames started arriving.
    if pendingStartupRefine {
      pendingStartupRefine = false
      if autoRealignEnabled {
        _ = tryAutoRealignOnEmptyBoard(
          source: source, timestamp: timestamp, maxDriftPx: 80.0, minDriftPx: 0.0, autoArmIfEmpty: true)
      }
    }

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
      referenceAccumRgb.withUnsafeMutableBufferPointer { accPtr in
        frame.rgb.withUnsafeBufferPointer { fPtr in
          guard let ab = accPtr.baseAddress, let fb = fPtr.baseAddress else { return }
          for i in 0..<frame.rgb.count { ab[i] += UInt16(fb[i]) }
        }
      }
      referenceAccumCount += 1
      if referenceAccumCount >= referenceTargetFrames {
        var avgRgb = [UInt8](repeating: 0, count: frame.rgb.count)
        var avgLuma = [UInt8](repeating: 0, count: frame.width * frame.height)
        let denom = UInt16(referenceAccumCount)
        let pixelCount = frame.width * frame.height
        referenceAccumRgb.withUnsafeBufferPointer { accPtr in
          avgRgb.withUnsafeMutableBufferPointer { rPtr in
            avgLuma.withUnsafeMutableBufferPointer { lPtr in
              guard let ab = accPtr.baseAddress, let rb = rPtr.baseAddress, let lb = lPtr.baseAddress else {
                return
              }
              for i in 0..<pixelCount {
                let i3 = i * 3
                let r = UInt8(ab[i3] / denom)
                let g = UInt8(ab[i3 + 1] / denom)
                let b = UInt8(ab[i3 + 2] / denom)
                rb[i3] = r
                rb[i3 + 1] = g
                rb[i3 + 2] = b
                lb[i] = UInt8((Int(r) * 77 + Int(g) * 150 + Int(b) * 29) >> 8)
              }
            }
          }
        }
        let ref = DartFrameBuffer(width: frame.width, height: frame.height, rgb: avgRgb, luma: avgLuma)
        referenceAccumRgb = []
        emptyReference = ref
        previousStable = ref
        grid.sampleLuma(ref.luma, into: &emptyLuma)
        stableLuma = emptyLuma
        previousLuma = emptyLuma
        hasPreviousLuma = true
        markers = []
        markerBounds = []
        pendingReferenceCompletion = nil
        sawMotion = false
        updateStateLabel()
        completion(true)
      }
      return (nil, false)
    }

    guard let emptyRef = emptyReference, let prevStable = previousStable else { return (nil, false) }

    let motionGlobal: Double
    let motionLocal: Double
    if !hasPreviousLuma {
      guard source.motionLuma(grid, into: &previousLuma) else { return (nil, false) }
      hasPreviousLuma = true
      return (nil, false)
    } else if let fused = source.withBGRA({ ptr, stride in
      grid.sampleAndMotionBGRA(
        ptr, bytesPerRow: stride, from: previousLuma, into: &currentLuma, tileCounts: &tileCounts)
    }) {
      motionGlobal = fused.global
      motionLocal = fused.local
      swap(&previousLuma, &currentLuma)
    } else {
      guard source.motionLuma(grid, into: &currentLuma) else { return (nil, false) }
      let motion = grid.motion(currentLuma, from: previousLuma, tileCounts: &tileCounts)
      motionGlobal = motion.global
      motionLocal = motion.local
      swap(&previousLuma, &currentLuma)
    }
    // Note: after swap, `previousLuma` holds the CURRENT frame's luma samples!
    lastMotionScore = motionGlobal

    guard autoDetectEnabled else {
      sawMotion = false
      calmSinceTime = 0
      detectorState = "paused"
      return (nil, false)
    }

    if motionGlobal > motionThreshold || motionLocal > max(0.08, motionThreshold * 6) {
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
      // settled samples against the last accepted board before full analysis.
      let coarseShift = grid.brightnessShift(previousLuma, from: stableLuma)
      let change = grid.motion(
        previousLuma,
        from: stableLuma,
        shift: coarseShift,
        tileCounts: &tileCounts,
        computeROI: true
      )
      // Also check unshifted motion when shift is small so subtle changes aren't hidden.
      let rawChange =
        abs(coarseShift) <= 4
        ? grid.motion(previousLuma, from: stableLuma, shift: 0, tileCounts: &tileCounts, computeROI: true)
        : change
      let effectiveChange = rawChange.local >= change.local ? rawChange : change

      if effectiveChange.local < 0.03 && effectiveChange.global < motionThreshold {
        sawMotion = false
        calmSinceTime = 0
        lastDiffPixels = 0
        updateStateLabel()
        return (nil, false)
      }

      // Fast direct-BGRA path (zero full-frame 8.3 MB RGB allocation on live camera!)
      if let bgraResult = processSettledBGRA(
        source: source,
        emptyRef: emptyRef,
        prevStable: prevStable,
        changeROI: effectiveChange.roi,
        grid: grid,
        timestamp: timestamp
      ) {
        sawMotion = false
        calmSinceTime = 0
        return bgraResult
      }

      // Fallback path for synthetic DartFrameBuffer / CameraFixture without BGRA access
      guard let frame = source.fullResolution() else { return (nil, false) }
      sawMotion = false
      calmSinceTime = 0

      if !markers.isEmpty && isBoardClear(current: frame, empty: emptyRef, previous: prevStable) {
        previousStable = frame
        grid.sampleLuma(frame.luma, into: &stableLuma)
        markers = []
        markerBounds = []
        lastDiffPixels = 0
        _ = tryAutoRealignOnEmptyBoard(source: source, timestamp: timestamp, cachedFrame: frame)
        updateStateLabel()
        return (nil, true)
      }

      // After 3 darts are registered, wait for the player to pull them out before scoring again.
      if markers.count >= Self.dartsPerVisit {
        updateStateLabel()
        return (nil, false)
      }

      let roi = computeSearchROI(changeROI: effectiveChange.roi, width: frame.width, height: frame.height)
      if let (marker, bounds) = detectNewDart(current: frame, baseline: prevStable, roi: roi) {
        previousStable = frame
        lastVisitSnapshot = frame
        grid.sampleLuma(frame.luma, into: &stableLuma)
        markers.append(marker)
        markerBounds.append(bounds)
        updateStateLabel()
        return (marker, false)
      }

      // Empty board had large non-dart change (e.g. camera bump or cable sag): try auto-realign!
      if markers.isEmpty && lastDiffPixels > 350 {
        _ = tryAutoRealignOnEmptyBoard(source: source, timestamp: timestamp, cachedFrame: frame)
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
      markers.count < Self.dartsPerVisit,
      let emptyRef = emptyReference,
      let baseline = previousStable,
      let source = latestFrame,
      let grid = motionGrid
    else {
      return nil
    }

    if let bgraOutcome = source.withBGRA({ ptr, stride -> (DartVisionMarker, DartPixelRect, Int, DartPixelRect)? in
      let fullROI = DartPixelRect(minX: 0, minY: 0, maxX: source.width, maxY: source.height)
      let shift = DartFrameBuffer.brightnessShiftBGRA(
        ptr, width: source.width, height: source.height, bytesPerRow: stride, from: baseline)
      let emptyShift = markers.isEmpty
        ? shift
        : DartFrameBuffer.brightnessShiftBGRA(
          ptr, width: source.width, height: source.height, bytesPerRow: stride, from: emptyRef)
      guard
        let (marker, bounds) = self.detectNewDartBGRA(
          bgra: ptr, width: source.width, height: source.height, bytesPerRow: stride,
          baseline: baseline, empty: emptyRef, shift: shift, emptyShift: emptyShift, roi: fullROI)
      else { return nil }
      return (marker, bounds, shift, fullROI)
    }) {
      guard let (marker, bounds, shift, patchRect) = bgraOutcome else { return nil }
      sawMotion = false
      calmSinceTime = 0
      previousStable?.patchROI(
        roi: patchRect, roiRgb: roiRgbScratch, roiLuma: roiLumaScratch, shift: shift)
      lastVisitSnapshot = previousStable
      if let updated = previousStable {
        grid.sampleLuma(updated.luma, into: &stableLuma)
      }
      markers.append(marker)
      markerBounds.append(bounds)
      updateStateLabel()
      return marker
    }

    guard let frame = source.fullResolution() else { return nil }
    let fullROI = DartPixelRect(minX: 0, minY: 0, maxX: frame.width, maxY: frame.height)
    if let (marker, bounds) = detectNewDart(current: frame, baseline: baseline, roi: fullROI) {
      sawMotion = false
      calmSinceTime = 0
      previousStable = frame
      lastVisitSnapshot = frame
      grid.sampleLuma(frame.luma, into: &stableLuma)
      markers.append(marker)
      markerBounds.append(bounds)
      updateStateLabel()
      return marker
    }
    return nil
  }

  func autoCalibrateFromLatestFrame() -> [CalibrationPoint]? {
    guard let src = latestFrame else { return nil }
    let h: DartHomography?
    if let direct = src.withBGRA({ ptr, stride in
      DartRingCalibration(bgra: ptr, width: src.width, height: src.height, bytesPerRow: stride).automatic()
    }) {
      h = direct
    } else if let frame = src.fullResolution() {
      h = DartRingCalibration(frame).automatic()
    } else {
      h = nil
    }
    guard let fitted = h else { return nil }
    applyCalibration(fitted)
    return fitted.anchorPoints
  }

  // MARK: - Private helpers

  private func processSettledBGRA(
    source: any DartFrameSource,
    emptyRef: DartFrameBuffer,
    prevStable: DartFrameBuffer,
    changeROI: DartPixelRect?,
    grid: DartMotionGrid,
    timestamp: TimeInterval
  ) -> (detected: DartVisionMarker?, boardCleared: Bool)? {
    enum Outcome {
      case cleared
      case detected(DartVisionMarker, DartPixelRect, Int, DartPixelRect)
      case none
    }

    let result: Outcome? = source.withBGRA { ptr, stride in
      let w = source.width
      let h = source.height
      let shift = DartFrameBuffer.brightnessShiftBGRA(
        ptr, width: w, height: h, bytesPerRow: stride, from: prevStable)
      let emptyShift = markers.isEmpty
        ? shift
        : DartFrameBuffer.brightnessShiftBGRA(
          ptr, width: w, height: h, bytesPerRow: stride, from: emptyRef)

      // 1. Check board clear directly on previous dart bounding boxes (no full-frame decode!)
      if !markers.isEmpty
        && self.isBoardClearBGRA(
          bgra: ptr, width: w, height: h, bytesPerRow: stride,
          empty: emptyRef, previous: prevStable, afterShift: emptyShift)
      {
        return .cleared
      }

      // After 3 darts are registered, wait for the player to pull them out before scoring again.
      if markers.count >= Self.dartsPerVisit {
        return .none
      }

      // 2. Detect new dart strictly inside the padded changed-tile ROI
      let roi = self.computeSearchROI(changeROI: changeROI, width: w, height: h)
      if let (marker, bounds) = self.detectNewDartBGRA(
        bgra: ptr, width: w, height: h, bytesPerRow: stride,
        baseline: prevStable, empty: emptyRef, shift: shift, emptyShift: emptyShift, roi: roi)
      {
        return .detected(marker, bounds, shift, roi)
      }
      return .none
    }

    guard let outcome = result else { return nil }
    switch outcome {
    case .cleared:
      previousStable = emptyRef
      stableLuma = emptyLuma
      markers = []
      markerBounds = []
      lastDiffPixels = 0
      _ = tryAutoRealignOnEmptyBoard(source: source, timestamp: timestamp)
      updateStateLabel()
      return (nil, true)
    case .detected(let marker, let bounds, let shift, let roi):
      previousStable?.patchROI(
        roi: roi, roiRgb: roiRgbScratch, roiLuma: roiLumaScratch, shift: shift)
      lastVisitSnapshot = previousStable
      if shift == 0 && previousLuma.count == stableLuma.count {
        stableLuma = previousLuma
      } else if let updated = previousStable {
        grid.sampleLuma(updated.luma, into: &stableLuma)
      }
      markers.append(marker)
      markerBounds.append(bounds)
      updateStateLabel()
      return (marker, false)
    case .none:
      if markers.isEmpty && lastDiffPixels > 350 {
        _ = tryAutoRealignOnEmptyBoard(source: source, timestamp: timestamp)
      }
      updateStateLabel()
      return (nil, false)
    }
  }

  /// Checks whether the camera drifted slightly on an empty board (e.g. bumped ring or cable sag).
  /// When >= 28 of 40 coloured scoring beds match tightly and anchor drift is within bounds,
  /// snaps the homography back onto the wires and refreshes the empty-board reference.
  @discardableResult
  private func tryAutoRealignOnEmptyBoard(
    source: any DartFrameSource,
    timestamp: TimeInterval,
    cachedFrame: DartFrameBuffer? = nil,
    maxDriftPx: Double = 60.0,
    minDriftPx: Double = 0.6,
    autoArmIfEmpty: Bool = false
  ) -> Bool {
    guard autoRealignEnabled, markers.isEmpty, let currentH = homography else { return false }
    if timestamp > 0 && lastRealignAttemptTime > 0
      && timestamp - lastRealignAttemptTime < minRealignIntervalSeconds
    {
      return false
    }
    lastRealignAttemptTime = timestamp

    let fitted: (homography: DartHomography, matchedBeds: Int)?
    if let direct = source.withBGRA({ ptr, stride in
      DartRingCalibration(bgra: ptr, width: source.width, height: source.height, bytesPerRow: stride)
        .refineWithQuality(currentH)
    }) {
      fitted = direct
    } else if let frame = cachedFrame ?? source.fullResolution() {
      fitted = DartRingCalibration(frame).refineWithQuality(currentH)
    } else {
      fitted = nil
    }

    guard let result = fitted, result.matchedBeds >= 28 else { return false }

    let driftPx = anchorDriftPixels(
      from: currentH, to: result.homography, width: source.width, height: source.height)
    guard driftPx <= maxDriftPx else { return false }

    if driftPx >= minDriftPx {
      homography = result.homography
      rebuildBoardMask(width: source.width, height: source.height)
      if let refreshed = cachedFrame ?? source.fullResolution(), let grid = motionGrid {
        emptyReference = refreshed
        previousStable = refreshed
        grid.sampleLuma(refreshed.luma, into: &emptyLuma)
        stableLuma = emptyLuma
        previousLuma = emptyLuma
        hasPreviousLuma = true
      }
      pendingRealignEvent = (points: result.homography.anchorPoints, driftPx: driftPx)
      updateStateLabel()
      return true
    }

    // On startup restore with minimal drift (< minDriftPx) and a clearly empty board (>= 32/40 beds),
    // automatically capture the initial empty reference so the user can start throwing immediately.
    if autoArmIfEmpty && emptyReference == nil && result.matchedBeds >= 32 {
      beginReferenceCapture { _ in }
    }
    return false
  }

  private func anchorDriftPixels(
    from a: DartHomography,
    to b: DartHomography,
    width: Int,
    height: Int
  ) -> Double {
    var maxDist = 0.0
    for i in 0..<min(a.anchorPoints.count, b.anchorPoints.count) {
      let dx = (a.anchorPoints[i].normX - b.anchorPoints[i].normX) * Double(width)
      let dy = (a.anchorPoints[i].normY - b.anchorPoints[i].normY) * Double(height)
      maxDist = max(maxDist, hypot(dx, dy))
    }
    return maxDist
  }

  private func computeSearchROI(changeROI: DartPixelRect?, width: Int, height: Int) -> DartPixelRect {
    guard let raw = changeROI else {
      return DartPixelRect(minX: 0, minY: 0, maxX: width, maxY: height)
    }
    let padX = max(84, Int(boardDiameterPx * 0.14))
    let padY = max(110, Int(boardDiameterPx * 0.18))
    let expanded = raw.expanded(by: padX, padY: padY, maxWidth: width, maxHeight: height)
    // If changes span > 70% of frame, just scan full frame to avoid any edge clipping
    if expanded.area * 10 > width * height * 7 {
      return DartPixelRect(minX: 0, minY: 0, maxX: width, maxY: height)
    }
    return expanded
  }

  private func updateStateLabel() {
    if homography == nil {
      detectorState = "needs_calibration"
    } else if pendingReferenceCompletion != nil {
      detectorState = "capturing_ref"
    } else if emptyReference == nil {
      detectorState = "needs_reference"
    } else if !autoDetectEnabled {
      detectorState = "paused"
    } else if markers.count >= Self.dartsPerVisit {
      detectorState = "pull_darts"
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
    var minX = width
    var minY = height
    var maxX = 0
    var maxY = 0
    let invW = 1.0 / Double(width)
    let invH = 1.0 / Double(height)
    let m = h.normToMm
    let m0 = m[0], m1 = m[1], m2 = m[2]
    let m3 = m[3], m4 = m[4], m5 = m[5]
    let m6 = m[6], m7 = m[7], m8 = m[8]
    let limitSq = 215.0 * 215.0

    mask.withUnsafeMutableBufferPointer { mPtr in
      guard let mb = mPtr.baseAddress else { return }
      for y in 0..<height {
        let ny = (Double(y) + 0.5) * invH
        let rowOffset = y * width
        let baseX = m1 * ny + m2
        let baseY = m4 * ny + m5
        let baseW = m7 * ny + m8
        for x in 0..<width {
          let nx = (Double(x) + 0.5) * invW
          let w = m6 * nx + baseW
          if abs(w) <= 1e-9 { continue }
          let inv = 1.0 / w
          let bx = (m0 * nx + baseX) * inv
          let by = (m3 * nx + baseY) * inv
          if bx * bx + by * by <= limitSq {
            mb[rowOffset + x] = true
            count += 1
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
          }
        }
      }
    }

    let a = h.anchorPoints[1]
    let b = h.anchorPoints[3]
    boardDiameterPx = hypot(
      (a.normX - b.normX) * Double(width), (a.normY - b.normY) * Double(height))
    boardBounds =
      minX <= maxX && minY <= maxY
      ? DartPixelRect(minX: minX, minY: minY, maxX: maxX + 1, maxY: maxY + 1)
      : DartPixelRect(minX: 0, minY: 0, maxX: width, maxY: height)
    motionGrid = DartMotionGrid(width: width, height: height, mask: mask)
    boardMask = mask
    maskWidth = width
    maskHeight = height
    maskPixelCount = max(1, count)
  }

  private func isBoardClearBGRA(
    bgra: UnsafePointer<UInt8>,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    empty: DartFrameBuffer,
    previous: DartFrameBuffer,
    afterShift: Int
  ) -> Bool {
    let checkRect: DartPixelRect
    if let first = markerBounds.first {
      checkRect = markerBounds.dropFirst().reduce(first) { $0.union($1) }
    } else {
      checkRect = boardBounds
    }

    let before = previous.brightnessShift(from: empty)
    let thr = diffThreshold
    var occupied = 0
    var remaining = 0

    boardMask.withUnsafeBufferPointer { maskPtr in
      previous.rgb.withUnsafeBufferPointer { prevPtr in
        empty.rgb.withUnsafeBufferPointer { empPtr in
          guard
            let mb = maskPtr.baseAddress,
            let pb = prevPtr.baseAddress,
            let eb = empPtr.baseAddress
          else { return }
          for y in checkRect.minY..<checkRect.maxY {
            let rowIdx = y * width
            let bgraRow = y * bytesPerRow
            for x in checkRect.minX..<checkRect.maxX {
              let idx = rowIdx + x
              if !mb[idx] { continue }
              let p3 = idx * 3
              let er = Int(eb[p3])
              let eg = Int(eb[p3 + 1])
              let ebVal = Int(eb[p3 + 2])
              let prevChanged =
                abs(Int(pb[p3]) - er - before) >= thr
                || abs(Int(pb[p3 + 1]) - eg - before) >= thr
                || abs(Int(pb[p3 + 2]) - ebVal - before) >= thr
              if !prevChanged { continue }
              occupied += 1
              let bp = bgraRow + (x << 2)
              let curChanged =
                abs(Int(bgra[bp + 2]) - er - afterShift) >= thr
                || abs(Int(bgra[bp + 1]) - eg - afterShift) >= thr
                || abs(Int(bgra[bp]) - ebVal - afterShift) >= thr
              if curChanged { remaining += 1 }
            }
          }
        }
      }
    }
    return occupied > 0 && remaining * 10 < occupied
  }

  // Judge removal on pixels that previously belonged to darts. Background
  // noise elsewhere should not prevent a new visit from starting.
  private func isBoardClear(current: DartFrameBuffer, empty: DartFrameBuffer, previous: DartFrameBuffer)
    -> Bool
  {
    let checkRect: DartPixelRect
    if let first = markerBounds.first {
      checkRect = markerBounds.dropFirst().reduce(first) { $0.union($1) }
    } else {
      checkRect = boardBounds
    }
    let before = previous.brightnessShift(from: empty)
    let after = current.brightnessShift(from: empty)
    let thr = diffThreshold
    let width = current.width
    var occupied = 0
    var remaining = 0
    for y in checkRect.minY..<checkRect.maxY {
      let row = y * width
      for x in checkRect.minX..<checkRect.maxX {
        let i = row + x
        guard boardMask[i] else { continue }
        guard previous.changed(at: i, from: empty, shift: before, threshold: thr) else { continue }
        occupied += 1
        if current.changed(at: i, from: empty, shift: after, threshold: thr) { remaining += 1 }
      }
    }
    return occupied > 0 && remaining * 10 < occupied
  }

  private func detectNewDartBGRA(
    bgra: UnsafePointer<UInt8>,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    baseline: DartFrameBuffer,
    empty: DartFrameBuffer,
    shift: Int,
    emptyShift: Int,
    roi: DartPixelRect
  ) -> (DartVisionMarker, DartPixelRect)? {
    guard let h = homography else { return nil }
    let rw = roi.width
    let rh = roi.height
    let roiCount = rw * rh
    guard roiCount > 0 else { return nil }

    if roiMaskScratch.count != roiCount { roiMaskScratch = [UInt8](repeating: 0, count: roiCount) }
    if roiRgbScratch.count != roiCount * 3 { roiRgbScratch = [UInt8](repeating: 0, count: roiCount * 3) }
    if roiLumaScratch.count != roiCount { roiLumaScratch = [UInt8](repeating: 0, count: roiCount) }

    let thr = diffThreshold
    let checkEmpty = !markers.isEmpty
    var changed = 0
    var added = 0
    var totalAdded = 0

    roiMaskScratch.withUnsafeMutableBufferPointer { rmPtr in
      roiRgbScratch.withUnsafeMutableBufferPointer { rRgbPtr in
        roiLumaScratch.withUnsafeMutableBufferPointer { rLumPtr in
          baseline.rgb.withUnsafeBufferPointer { basePtr in
            empty.rgb.withUnsafeBufferPointer { empPtr in
              boardMask.withUnsafeBufferPointer { bmPtr in
                guard
                  let rmb = rmPtr.baseAddress,
                  let rrb = rRgbPtr.baseAddress,
                  let rlb = rLumPtr.baseAddress,
                  let bb = basePtr.baseAddress,
                  let eb = empPtr.baseAddress,
                  let bmb = bmPtr.baseAddress
                else { return }

                for ly in 0..<rh {
                  let sy = roi.minY + ly
                  let srcRow = sy * bytesPerRow + (roi.minX << 2)
                  let fullRow = sy * width + roi.minX
                  let localRow = ly * rw
                  for lx in 0..<rw {
                    let bp = srcRow + (lx << 2)
                    let b = Int(bgra[bp])
                    let g = Int(bgra[bp + 1])
                    let r = Int(bgra[bp + 2])
                    let li = localRow + lx
                    let li3 = li * 3
                    rrb[li3] = UInt8(r)
                    rrb[li3 + 1] = UInt8(g)
                    rrb[li3 + 2] = UInt8(b)
                    rlb[li] = UInt8((r * 77 + g * 150 + b * 29) >> 8)

                    let fi = fullRow + lx
                    let fi3 = fi * 3
                    let diffBase =
                      abs(r - Int(bb[fi3]) - shift) >= thr
                      || abs(g - Int(bb[fi3 + 1]) - shift) >= thr
                      || abs(b - Int(bb[fi3 + 2]) - shift) >= thr
                    if !diffBase {
                      rmb[li] = 0
                      continue
                    }

                    let isNew: Bool
                    if !checkEmpty {
                      isNew = true
                    } else {
                      isNew =
                        abs(r - Int(eb[fi3]) - emptyShift) >= thr
                        || abs(g - Int(eb[fi3 + 1]) - emptyShift) >= thr
                        || abs(b - Int(eb[fi3 + 2]) - emptyShift) >= thr
                    }
                    rmb[li] = isNew ? 1 : 0
                    if isNew { totalAdded += 1 }
                    if bmb[fi] {
                      changed += 1
                      if isNew { added += 1 }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }

    lastDiffPixels = changed
    guard totalAdded >= 24, added * 2 >= changed, changed < maskPixelCount / 4 else { return nil }
    return finalizeDetection(
      fullWidth: width, fullHeight: height, roi: roi,
      baseline: baseline, board: h, shift: shift)
  }

  private func detectNewDart(
    current: DartFrameBuffer,
    baseline: DartFrameBuffer,
    roi: DartPixelRect
  ) -> (DartVisionMarker, DartPixelRect)? {
    guard let h = homography, let empty = emptyReference,
      current.width == baseline.width, current.height == baseline.height
    else { return nil }

    let width = current.width
    let height = current.height
    let rw = roi.width
    let rh = roi.height
    let roiCount = rw * rh
    guard roiCount > 0 else { return nil }

    if roiMaskScratch.count != roiCount { roiMaskScratch = [UInt8](repeating: 0, count: roiCount) }
    if roiRgbScratch.count != roiCount * 3 { roiRgbScratch = [UInt8](repeating: 0, count: roiCount * 3) }
    if roiLumaScratch.count != roiCount { roiLumaScratch = [UInt8](repeating: 0, count: roiCount) }

    let shift = current.brightnessShift(from: baseline)
    let emptyShift = markers.isEmpty ? shift : current.brightnessShift(from: empty)
    let thr = diffThreshold
    let checkEmpty = !markers.isEmpty
    var changed = 0
    var added = 0
    var totalAdded = 0

    roiMaskScratch.withUnsafeMutableBufferPointer { rmPtr in
      roiRgbScratch.withUnsafeMutableBufferPointer { rRgbPtr in
        roiLumaScratch.withUnsafeMutableBufferPointer { rLumPtr in
          current.rgb.withUnsafeBufferPointer { curRgbPtr in
            current.luma.withUnsafeBufferPointer { curLumPtr in
              baseline.rgb.withUnsafeBufferPointer { basePtr in
                empty.rgb.withUnsafeBufferPointer { empPtr in
                  boardMask.withUnsafeBufferPointer { bmPtr in
                    guard
                      let rmb = rmPtr.baseAddress,
                      let rrb = rRgbPtr.baseAddress,
                      let rlb = rLumPtr.baseAddress,
                      let crb = curRgbPtr.baseAddress,
                      let clb = curLumPtr.baseAddress,
                      let bb = basePtr.baseAddress,
                      let eb = empPtr.baseAddress,
                      let bmb = bmPtr.baseAddress
                    else { return }

                    for ly in 0..<rh {
                      let sy = roi.minY + ly
                      let fullRow = sy * width + roi.minX
                      let localRow = ly * rw
                      memcpy(rlb + localRow, clb + fullRow, rw)
                      memcpy(rrb + localRow * 3, crb + fullRow * 3, rw * 3)
                      for lx in 0..<rw {
                        let fi = fullRow + lx
                        let fi3 = fi * 3
                        let li = localRow + lx
                        let r = Int(crb[fi3])
                        let g = Int(crb[fi3 + 1])
                        let b = Int(crb[fi3 + 2])
                        let diffBase =
                          abs(r - Int(bb[fi3]) - shift) >= thr
                          || abs(g - Int(bb[fi3 + 1]) - shift) >= thr
                          || abs(b - Int(bb[fi3 + 2]) - shift) >= thr
                        if !diffBase {
                          rmb[li] = 0
                          continue
                        }
                        let isNew =
                          !checkEmpty
                          || abs(r - Int(eb[fi3]) - emptyShift) >= thr
                          || abs(g - Int(eb[fi3 + 1]) - emptyShift) >= thr
                          || abs(b - Int(eb[fi3 + 2]) - emptyShift) >= thr
                        rmb[li] = isNew ? 1 : 0
                        if isNew { totalAdded += 1 }
                        if bmb[fi] {
                          changed += 1
                          if isNew { added += 1 }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }

    lastDiffPixels = changed
    guard totalAdded >= 24, added * 2 >= changed, changed < maskPixelCount / 4 else { return nil }
    return finalizeDetection(
      fullWidth: width, fullHeight: height, roi: roi,
      baseline: baseline, board: h, shift: shift)
  }

  private func finalizeDetection(
    fullWidth: Int,
    fullHeight: Int,
    roi: DartPixelRect,
    baseline: DartFrameBuffer,
    board h: DartHomography,
    shift: Int
  ) -> (DartVisionMarker, DartPixelRect)? {
    let detector = DartTipDetector(
      fullWidth: fullWidth,
      fullHeight: fullHeight,
      roi: roi,
      roiRgb: roiRgbScratch,
      roiLuma: roiLumaScratch,
      baseline: baseline,
      board: h,
      threshold: diffThreshold,
      shift: shift)
    guard let tip = detector.detect(roiMask: roiMaskScratch),
      let mm = h.normToBoard(normX: tip.x, normY: tip.y),
      hypot(mm.xMm, mm.yMm) <= 215
    else { return nil }

    let margin = DartBoardScorer.wireDistance(x: mm.xMm, y: mm.yMm)
    let quality = min(tip.quality, 0.3 + margin / 5)
    let hit = DartBoardScorer.score(
      id: nextDartId, xMm: mm.xMm, yMm: mm.yMm,
      normX: tip.x, normY: tip.y,
      confidence: quality, diffPixels: tip.pixels)
    nextDartId += 1
    let marker = DartVisionMarker(
      hit: hit, tipNormX: tip.x, tipNormY: tip.y,
      tailNormX: tip.tailX, tailNormY: tip.tailY)
    return (marker, tip.bounds)
  }
}
