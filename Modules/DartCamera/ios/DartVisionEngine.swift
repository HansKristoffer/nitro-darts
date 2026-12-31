internal import Foundation

internal struct DartMLTipCandidate: Sendable {
  let normX: Double
  let normY: Double
  let confidence: Double
}

internal protocol DartMLTipDetecting: AnyObject {
  var isReady: Bool { get }
  /// Returns detected tip candidates, or `nil` if inference failed / model is unavailable.
  func detectTips(from source: any DartFrameSource) -> [DartMLTipCandidate]?
}

internal final class DartVisionEngine {
  static let dartsPerVisit = 3

  var onTrainingExample: ((DartTrainingExample) -> Void)?
  var onTrainingDiagnostic: ((DartTrainingDiagnostic) -> Void)?
  var onTrainingReference: ((DartFrameBuffer, [CalibrationPoint]) -> Void)?
  var poseModel: DartPoseModel?
  private(set) var history = DartFrameHistory()
  var mlTipDetector: (any DartMLTipDetecting)?
  /// Compares the board before and after a throw. Without it the tip network decides alone.
  var numberRing: DartNumberRing?
  var arrivalModel: DartArrivalModel? {
    didSet { arrivalDetector = nil }
  }
  private var arrivalDetector: DartArrivalDetector?

  private(set) var homography: DartHomography?
  private(set) var emptyReference: DartFrameBuffer?
  private(set) var previousStable: DartFrameBuffer?
  private(set) var lastVisitSnapshot: DartFrameBuffer?
  private(set) var latestFrame: (any DartFrameSource)?
  // Score history is immutable within a visit. Visibility can change independently.
  private struct Track {
    let marker: DartVisionMarker
    let bounds: DartPixelRect
    let networkSaw: Bool
    var present = true
  }
  private var tracks: [Track] = []
  var markers: [DartVisionMarker] { tracks.map(\.marker) }
  var visibleMarkers: [DartVisionMarker] { tracks.compactMap { $0.present ? $0.marker : nil } }
  var visibleCount: Int { tracks.reduce(0) { $0 + ($1.present ? 1 : 0) } }

  private var markerPresent: [Bool] {
    get { tracks.map(\.present) }
    set {
      precondition(newValue.count == tracks.count)
      for i in tracks.indices { tracks[i].present = newValue[i] }
    }
  }
  private var drainingVisit = false
  private(set) var detectorState: String = "needs_calibration"
  private(set) var lastMotionScore: Double = 0
  private(set) var lastDiffPixels: Int = 0
  private(set) var lastDetectionReason = "not_attempted"
  private(set) var lastDetectionTime: Double = 0
  /// Something dart-shaped landed, but its tip is hidden from the camera.
  private var unreadDart: Bool {
    lastDetectionReason == "unconfirmed_shaft" && !tracks.isEmpty && tracks.count < Self.dartsPerVisit
  }
  private(set) var lastDetectionMLTips: [DartMLTipCandidate] = []
  private(set) var lastClassicalDetection: DartTipDetector.Detection?
  private var frameTime: Double = 0

  var autoDetectEnabled: Bool = true
  var autoRealignEnabled: Bool = true
  var motionThreshold: Double = 0.015
  var diffThreshold: Int = 28

  private var lastArmCheckTime: TimeInterval = 0
  private var boardOccupied = false
  private var startupFirstFrameTime: TimeInterval = 0
  private var lastRealignAttemptTime: TimeInterval = 0
  private let minRealignIntervalSeconds: TimeInterval = 1.5
  private var pendingRealignEvent: (points: [CalibrationPoint], driftPx: Double)?
  private var referenceMLTips: [DartMLTipCandidate] = []
  private var pendingMultiDartRecheck: Bool = false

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
  private var lastIdleChangeCheckTime: TimeInterval = 0
  private var lastColorCheckTime: TimeInterval = 0
  private var idleCooldownUntil: TimeInterval = 0
  private var lastRejectedIdleLocal: Double = 0
  private var nextDartId: Int = 1
  private let settleDurationSeconds: TimeInterval = 0.35
  /// The network can confirm an undisturbed dart sooner than a traced shaft can be trusted.
  private let quickSettleSeconds: TimeInterval = 0.15
  private let quickConfidence = 0.6
  private var triedQuickSettle = false
  /// A hand or a lighting change covers far more of the board than any dart.
  /// Wait for a hand to leave before looking for new darts.
  private let largeChangeFraction = 0.035
  private let largeChangeSeconds: TimeInterval = 1.2
  private var bareBoardSightings = 0

  func setCalibrationPoints(_ points: [CalibrationPoint]) -> Bool {
    guard let h = DartHomography(calibrationPoints: points) else {
      return false
    }
    let refined = latestFrame.flatMap { src in
      src.withBGRA { ptr, stride in
        DartRingCalibration(bgra: ptr, width: src.width, height: src.height, bytesPerRow: stride).refine(h)
      } ?? src.fullResolution().flatMap { DartRingCalibration($0).refine(h) }
    }
    let savedFirstFrameTime = startupFirstFrameTime
    applyCalibration(refined ?? h)
    startupFirstFrameTime = savedFirstFrameTime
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
    history = DartFrameHistory()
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
    lastDetectionReason = "not_attempted"
    lastDetectionTime = 0
    lastDetectionMLTips = []
    lastClassicalDetection = nil
    tracks.removeAll()
    drainingVisit = false
    emptyReference = nil
    previousStable = nil
    lastVisitSnapshot = nil
    referenceMLTips = []
    pendingMultiDartRecheck = false
    lastArmCheckTime = 0
    boardOccupied = false
    bareBoardSightings = 0
    pendingRealignEvent = nil
    startupFirstFrameTime = 0
    lastRealignAttemptTime = 0
    sawMotion = false
    calmSinceTime = 0
    lastIdleChangeCheckTime = 0
    lastColorCheckTime = 0
    idleCooldownUntil = 0
    lastRejectedIdleLocal = 0
    updateStateLabel()
  }

  func beginReferenceCapture(completion: @escaping (Bool) -> Void) {
    if let onTrainingDiagnostic, let emptyReference, let previousStable,
      let homography, let current = latestFrame?.fullResolution()
    {
      onTrainingDiagnostic(DartTrainingDiagnostic(state: detectorState,
        frameHostTime: frameTime,
        settings: ["motionThreshold": motionThreshold, "diffThreshold": Double(diffThreshold),
          "autoDetect": autoDetectEnabled ? 1 : 0, "autoRealign": autoRealignEnabled ? 1 : 0,
          "drainingVisit": drainingVisit ? 1 : 0],
        motion: lastMotionScore, diffPixels: lastDiffPixels, markers: markers, present: markerPresent,
        anchors: homography.anchorPoints, empty: emptyReference, before: previousStable, current: current))
    }
    history = DartFrameHistory()
    pendingReferenceCompletion?(false)
    guard homography != nil else {
      completion(false)
      return
    }
    emptyReference = nil
    previousStable = nil
    referenceMLTips = []
    pendingMultiDartRecheck = false
    emptyLuma = []
    stableLuma = []
    hasPreviousLuma = false
    pendingReferenceCompletion = completion
    referenceAccumRgb = []
    referenceAccumCount = 0
    sawMotion = false
    calmSinceTime = 0
    lastIdleChangeCheckTime = 0
    lastColorCheckTime = 0
    idleCooldownUntil = 0
    lastRejectedIdleLocal = 0
    tracks.removeAll()
    drainingVisit = false
    detectorState = "capturing_ref"
  }

  func resetVisit() {
    history = DartFrameHistory()
    // A logical player change does not remove any physical darts. Consume the
    // old board clear locally, even when the camera was paused during retrieval.
    if tracks.contains(where: { $0.present }) {
      drainingVisit = true
      pendingMultiDartRecheck = false
      sawMotion = true
      calmSinceTime = 0
      updateStateLabel()
      return
    }
    resetOnEmptyBoard()
  }

  func resetOnEmptyBoard() {
    history = DartFrameHistory()
    previousStable = emptyReference
    stableLuma = emptyLuma
    tracks.removeAll()
    drainingVisit = false
    pendingMultiDartRecheck = false
    sawMotion = false
    calmSinceTime = 0
    lastIdleChangeCheckTime = 0
    lastColorCheckTime = 0
    idleCooldownUntil = 0
    lastRejectedIdleLocal = 0
    updateStateLabel()
  }

  /// Returns the most recent settled frame containing the thrown darts (preserved even
  /// right after the player pulls the 3 darts so late score adjustments can still save it).
  func snapshotForPhotoExport() -> DartFrameBuffer? {
    return lastVisitSnapshot ?? previousStable ?? latestFrame?.fullResolution()
  }

  /// Captures the current live camera frame (for debug / missed-dart eval export).
  func currentFrameForPhotoExport() -> DartFrameBuffer? {
    return latestFrame?.fullResolution() ?? previousStable ?? lastVisitSnapshot
  }

  /// Returns the stored empty-board reference frame (for paired offline vision eval).
  func emptyReferenceForPhotoExport() -> DartFrameBuffer? {
    return emptyReference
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
    frameTime = timestamp
    if startupFirstFrameTime == 0 {
      startupFirstFrameTime = timestamp
    }
    guard homography != nil else { return (nil, false) }

    if maskWidth != source.width || maskHeight != source.height {
      rebuildBoardMask(width: source.width, height: source.height)
    }
    guard let grid = motionGrid else { return (nil, false) }

    // Without an empty picture, keep looking for a bare board. The first 1.5 s
    // let a USB-C webcam (Brio 500) finish its exposure warmup.
    if emptyReference == nil, pendingReferenceCompletion == nil,
      timestamp - startupFirstFrameTime >= 1.5, timestamp - lastArmCheckTime >= 0.5
    {
      lastArmCheckTime = timestamp
      armOnBareBoard(source: source, grid: grid)
      return (nil, false)
    }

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
                lb[i] = dartLuma(Int(r), Int(g), Int(b))
              }
            }
          }
        }
        let ref = DartFrameBuffer(width: frame.width, height: frame.height, rgb: avgRgb, luma: avgLuma)
        referenceAccumRgb = []
        emptyReference = ref
        if let homography { onTrainingReference?(ref, homography.anchorPoints) }
        previousStable = ref
        referenceMLTips = mlTipDetector?.detectTips(from: ref) ?? []
        grid.sampleLuma(ref.luma, into: &emptyLuma)
        stableLuma = emptyLuma
        previousLuma = emptyLuma
        hasPreviousLuma = true
        tracks.removeAll()
        drainingVisit = false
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
      history = DartFrameHistory()
      sawMotion = false
      calmSinceTime = 0
      detectorState = "paused"
      return (nil, false)
    }

    let moving = motionGlobal > motionThreshold || motionLocal > max(0.08, motionThreshold * 6)
    history.record(previousLuma, time: timestamp, motion: motionGlobal, moving: moving,
      settling: sawMotion && !drainingVisit && tracks.count < Self.dartsPerVisit
        && (calmSinceTime == 0 || timestamp - calmSinceTime < settleDurationSeconds), source: source)
    if moving {
      sawMotion = true
      pendingMultiDartRecheck = false
      idleCooldownUntil = 0
      lastRejectedIdleLocal = 0
      calmSinceTime = 0
      triedQuickSettle = false
      detectorState = "motion"
      return (nil, false)
    }

    // Multi-dart arrival continuation: if 2+ darts landed before one settle, extract the next
    // dart against emptyReference on the very next calm frame without waiting for new motion.
    if !sawMotion && !drainingVisit && pendingMultiDartRecheck && tracks.count < Self.dartsPerVisit {
      pendingMultiDartRecheck = false
      let mlTips = mlTipDetector?.detectTips(from: source)
      if let recovered = reconcileAdditionalDart(
        source: source, emptyRef: emptyRef, grid: grid, mlTips: mlTips)
      {
        return (recovered, false)
      }
    }

    // Catch subtle darts (e.g. dark far-edge MISS darts or multi-frame blurred arrivals) whose
    // frame-to-frame motion stays below the trigger threshold but leaves a persistent local
    // difference against `stableLuma`. Uses a cooldown + growth check instead of indefinite
    // suppression so a rejected non-dart patch never hides a subsequent real dart.
    if !sawMotion && timestamp - lastIdleChangeCheckTime >= 0.25 {
      lastIdleChangeCheckTime = timestamp
      let idleShift = grid.brightnessShift(previousLuma, from: stableLuma)
      let idleChange = grid.motion(
        previousLuma, from: stableLuma, shift: idleShift, tileCounts: &tileCounts)
      let rawIdleChange =
        abs(idleShift) <= 4
        ? grid.motion(previousLuma, from: stableLuma, shift: 0, tileCounts: &tileCounts)
        : idleChange
      let bestIdleLocal = max(idleChange.local, rawIdleChange.local)
      let bestIdleGlobal = max(idleChange.global, rawIdleChange.global)
      let grownSinceReject = bestIdleLocal >= lastRejectedIdleLocal + 0.04
      let pastCooldown = timestamp >= idleCooldownUntil
      if (bestIdleLocal >= 0.06 || bestIdleGlobal >= motionThreshold) && (grownSinceReject || pastCooldown) {
        sawMotion = true
        calmSinceTime = timestamp
        detectorState = "settling"
        return (nil, false)
      }

      // Luminance alone can miss a persistent coloured shaft or its removal.
      // Audit RGB samples at most once a second, without decoding a camera frame.
      if pastCooldown && timestamp - lastColorCheckTime >= 1 {
        lastColorCheckTime = timestamp
        if let color = sampledColorChange(source: source, baseline: prevStable, grid: grid),
          color.local >= 0.06 || color.global >= motionThreshold
        {
          sawMotion = true
          calmSinceTime = timestamp
          detectorState = "settling"
          return (nil, false)
        }
      }
    }

    if sawMotion {
      if calmSinceTime == 0 {
        calmSinceTime = timestamp
        detectorState = "settling"
        return (nil, false)
      }
      if timestamp - calmSinceTime < settleDurationSeconds {
        detectorState = "settling"
        if !triedQuickSettle, timestamp - calmSinceTime >= quickSettleSeconds {
          triedQuickSettle = true
          if let marker = quickDetect(source: source, grid: grid) { return (marker, false) }
        }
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
      var effectiveChange = rawChange.local >= change.local ? rawChange : change

      // Reconfirm the colour evidence after settling. A transient colour flash
      // must disappear here just like a transient hand in the luminance path.
      if effectiveChange.local < 0.03 && effectiveChange.global < motionThreshold,
        let color = sampledColorChange(source: source, baseline: prevStable, grid: grid)
      {
        effectiveChange = color
      }

      if effectiveChange.local < 0.03 && effectiveChange.global < motionThreshold {
        history.finishMotion()
        sawMotion = false
        calmSinceTime = 0
        lastDiffPixels = 0
        updateStateLabel()
        return (nil, false)
      }

      if mlTipDetector?.isReady == true, !drainingVisit, tracks.count < Self.dartsPerVisit,
        effectiveChange.global > largeChangeFraction, timestamp - calmSinceTime < largeChangeSeconds
      {
        detectorState = "settling"
        return (nil, false)
      }

      // Look back at a brief stable view between impacts. Confirm it against
      // the final frame, then analyze the remaining change on the next tick.
      if !drainingVisit && tracks.count < Self.dartsPerVisit {
        while let earlier = history.nextInterrupted(at: timestamp) {
          guard let (hit, bounds, _) = detectNewDart(
            current: earlier.frame, baseline: prevStable, grid: grid,
            roi: DartPixelRect(minX: 0, minY: 0, maxX: earlier.frame.width, maxY: earlier.frame.height),
            allowFallthrough: true, excludePresent: markerPresent,
            mlTips: mlTipDetector?.detectTips(from: earlier.frame)),
            history.supports(hit, earlier: earlier.frame, baseline: stableLuma, grid: grid)
          else { continue }
          accept(hit, bounds: bounds, frame: earlier.frame, grid: grid, hasMore: false, capturedAt: earlier.time)
          // Leave sawMotion and calmSinceTime intact for the final board.
          return (hit, false)
        }
      }

      history.finishMotion()
      // Run CoreML ONCE outside any CVPixelBuffer CPU lock and reuse across presence/detection/realign.
      let cachedMLTips = mlTipDetector?.detectTips(from: source)

      if !tracks.isEmpty,
        let bare = confirmedBareBoard(source: source, mlTips: cachedMLTips)
      {
        let notify = !drainingVisit
        resetOnEmptyBoard()
        adoptEmptyBoard(bare, mlTips: cachedMLTips)
        return (nil, notify)
      }

      // Fast direct-BGRA path (zero full-frame 8.3 MB RGB allocation on live camera!)
      if let bgraResult = processSettledBGRA(
        source: source,
        emptyRef: emptyRef,
        prevStable: prevStable,
        changeROI: effectiveChange.roi,
        grid: grid,
        timestamp: timestamp,
        mlTips: cachedMLTips
      ) {
        sawMotion = false
        calmSinceTime = 0
        if bgraResult.detected == nil && !bgraResult.boardCleared {
          idleCooldownUntil = timestamp + 1.5
          lastRejectedIdleLocal = effectiveChange.local
        } else {
          idleCooldownUntil = 0
          lastRejectedIdleLocal = 0
        }
        return bgraResult
      }

      // Fallback path for synthetic DartFrameBuffer / CameraFixture without BGRA access
      guard let frame = source.fullResolution() else { return (nil, false) }
      sawMotion = false
      calmSinceTime = 0

      if !tracks.isEmpty {
        let presence = evaluatePresence(
          current: frame, empty: emptyRef, previous: prevStable, grid: grid, mlTips: cachedMLTips)
        if presence.anyRemoved {
          // Pull-to-reveal: if fewer than 3 darts were scored and pulling the registered dart(s)
          // uncovered a previously occluded dart still in the board, score it instead of ending the turn!
          if !drainingVisit && tracks.count < Self.dartsPerVisit,
            let (revealed, bounds, hasMore) = detectNewDart(
              current: frame, baseline: emptyRef, grid: grid, roi: boardBounds,
              checkEmptyOverride: false, allowFallthrough: true,
              excludePresent: presence.updatedPresent, mlTips: cachedMLTips)
          {
            markerPresent = presence.updatedPresent
            accept(revealed, bounds: bounds, frame: frame, grid: grid, hasMore: hasMore)
            return (revealed, false)
          }

          if presence.allRemoved {
            let notify = !drainingVisit
            resetOnEmptyBoard()
            lastDiffPixels = 0
            _ = tryAutoRealignOnEmptyBoard(
              source: source, timestamp: timestamp, cachedFrame: frame, mlTips: cachedMLTips)
            return (nil, notify)
          }
          markerPresent = presence.updatedPresent
          previousStable = frame
          grid.sampleLuma(frame.luma, into: &stableLuma)
          idleCooldownUntil = timestamp + 1.5
          lastRejectedIdleLocal = effectiveChange.local
          updateStateLabel()
          return (nil, false)
        }
      }

      // After 3 darts are registered, wait for the player to pull them out before scoring again.
      if drainingVisit || tracks.count >= Self.dartsPerVisit {
        idleCooldownUntil = timestamp + 1.5
        lastRejectedIdleLocal = effectiveChange.local
        updateStateLabel()
        return (nil, false)
      }

      let roi = computeSearchROI(changeROI: effectiveChange.roi, width: frame.width, height: frame.height)
      if let (marker, bounds, hasMore) = detectNewDart(
        current: frame, baseline: prevStable, grid: grid, roi: roi, mlTips: cachedMLTips)
      {
        accept(marker, bounds: bounds, frame: frame, grid: grid, hasMore: hasMore)
        return (marker, false)
      }

      refreshStaleReference(source: source, timestamp: timestamp, frame: frame, mlTips: cachedMLTips)

      idleCooldownUntil = timestamp + 1.5
      lastRejectedIdleLocal = effectiveChange.local
      updateStateLabel()
      return (nil, false)
    }

    updateStateLabel()
    return (nil, false)
  }

  // Every entry point (automatic, manual and reveal) commits the same state.
  private func accept(
    _ marker: DartVisionMarker, bounds: DartPixelRect, frame: DartFrameBuffer,
    grid: DartMotionGrid, hasMore: Bool, capturedAt: Double? = nil
  ) {
    lastDetectionReason = "accepted"
    if let onTrainingExample, let previousStable, let homography {
      onTrainingExample(DartTrainingExample(
        marker: marker, frameHostTime: capturedAt ?? frameTime,
        before: previousStable, after: frame, anchors: homography.anchorPoints,
        samples: history.samples, grid: grid, motionThreshold: motionThreshold, diffThreshold: diffThreshold))
    }
    previousStable = frame
    lastVisitSnapshot = frame
    grid.sampleLuma(frame.luma, into: &stableLuma)
    let networkSaw = lastDetectionMLTips.contains {
      hypot($0.normX - marker.tipNormX, $0.normY - marker.tipNormY) < 0.005
    }
    tracks.append(Track(marker: marker, bounds: bounds, networkSaw: networkSaw))
    pendingMultiDartRecheck = hasMore && tracks.count < Self.dartsPerVisit
    idleCooldownUntil = 0
    lastRejectedIdleLocal = 0
    updateStateLabel()
  }

  /// Manual trigger for debugging without waiting for motion/settle.
  func detectNow() -> DartVisionMarker? {
    guard
      !drainingVisit, homography != nil, pendingReferenceCompletion == nil,
      tracks.count < Self.dartsPerVisit,
      let emptyRef = emptyReference,
      let baseline = previousStable,
      let source = latestFrame,
      let grid = motionGrid
    else {
      return nil
    }

    // Run CoreML ONCE outside CVPixelBuffer CPU lock.
    let cachedMLTips = mlTipDetector?.detectTips(from: source)

    if let bgraOutcome = source.withBGRA({
      ptr, stride -> (DartVisionMarker, DartPixelRect, [Bool]?, Bool)? in
      let fullROI = DartPixelRect(minX: 0, minY: 0, maxX: source.width, maxY: source.height)
      let xform = DartFrameBuffer.colorTransformBGRA(
        ptr, width: source.width, height: source.height, bytesPerRow: stride, from: baseline)
      let emptyXform = tracks.isEmpty
        ? xform
        : DartFrameBuffer.colorTransformBGRA(
          ptr, width: source.width, height: source.height, bytesPerRow: stride, from: emptyRef)
      if let (marker, bounds, hasMore) = self.detectNewDartBGRA(
        bgra: ptr, width: source.width, height: source.height, bytesPerRow: stride,
        baseline: baseline, empty: emptyRef, grid: grid, transform: xform, emptyTransform: emptyXform,
        roi: fullROI, allowFallthrough: true, mlTips: cachedMLTips)
      {
        return (marker, bounds, nil, hasMore)
      }
      // Reconciliation fallback (e.g. two darts arrived before one settle so the 2nd dart
      // was absorbed into previousStable): scan against emptyRef excluding still-present darts.
      if !tracks.isEmpty {
        let presence = self.evaluatePresenceBGRA(
          bgra: ptr, width: source.width, height: source.height, bytesPerRow: stride,
          empty: emptyRef, previous: baseline, grid: grid, curToEmpty: emptyXform, mlTips: cachedMLTips)
        if let (recovered, bounds, hasMore) = self.detectNewDartBGRA(
          bgra: ptr, width: source.width, height: source.height, bytesPerRow: stride,
          baseline: emptyRef, empty: emptyRef, grid: grid, transform: emptyXform, emptyTransform: emptyXform,
          roi: fullROI, checkEmptyOverride: false, allowFallthrough: true,
          excludePresent: presence.updatedPresent, mlTips: cachedMLTips)
        {
          return (recovered, bounds, presence.updatedPresent, hasMore)
        }
      }
      return nil
    }) {
      guard let (marker, bounds, updatedPresent, hasMore) = bgraOutcome,
        let full = source.fullResolution()
      else { return nil }
      history.finishMotion()
      sawMotion = false
      calmSinceTime = 0
      if let updatedPresent {
        markerPresent = updatedPresent
      }
      accept(marker, bounds: bounds, frame: full, grid: grid, hasMore: hasMore)
      return marker
    }

    guard let frame = source.fullResolution() else { return nil }
    let fullROI = DartPixelRect(minX: 0, minY: 0, maxX: frame.width, maxY: frame.height)
    if let (marker, bounds, hasMore) = detectNewDart(
      current: frame, baseline: baseline, grid: grid, roi: fullROI,
      allowFallthrough: true, mlTips: cachedMLTips)
    {
      history.finishMotion()
      sawMotion = false
      calmSinceTime = 0
      accept(marker, bounds: bounds, frame: frame, grid: grid, hasMore: hasMore)
      return marker
    }
    if !tracks.isEmpty {
      let presence = evaluatePresence(
        current: frame, empty: emptyRef, previous: baseline, grid: grid, mlTips: cachedMLTips)
      if let (recovered, bounds, hasMore) = detectNewDart(
        current: frame, baseline: emptyRef, grid: grid, roi: fullROI,
        checkEmptyOverride: false, allowFallthrough: true,
        excludePresent: presence.updatedPresent, mlTips: cachedMLTips)
      {
        history.finishMotion()
        sawMotion = false
        calmSinceTime = 0
        markerPresent = presence.updatedPresent
        accept(recovered, bounds: bounds, frame: frame, grid: grid, hasMore: hasMore)
        return recovered
      }
    }
    return nil
  }

  /// Extracts an additional dart on a calm frame when 2+ darts arrived before one settle.
  private func reconcileAdditionalDart(
    source: any DartFrameSource,
    emptyRef: DartFrameBuffer,
    grid: DartMotionGrid,
    mlTips: [DartMLTipCandidate]?
  ) -> DartVisionMarker? {
    let fullROI = DartPixelRect(minX: 0, minY: 0, maxX: source.width, maxY: source.height)
    if let bgraOutcome = source.withBGRA({ ptr, stride -> (DartVisionMarker, DartPixelRect, Bool)? in
      let emptyXform = DartFrameBuffer.colorTransformBGRA(
        ptr, width: source.width, height: source.height, bytesPerRow: stride, from: emptyRef)
      return self.detectNewDartBGRA(
        bgra: ptr, width: source.width, height: source.height, bytesPerRow: stride,
        baseline: emptyRef, empty: emptyRef, grid: grid, transform: emptyXform, emptyTransform: emptyXform,
        roi: fullROI, checkEmptyOverride: false, allowFallthrough: true,
        excludePresent: self.markerPresent, mlTips: mlTips)
    }) {
      guard let (marker, bounds, hasMore) = bgraOutcome, let full = source.fullResolution() else {
        return nil
      }
      accept(marker, bounds: bounds, frame: full, grid: grid, hasMore: hasMore)
      return marker
    }
    guard let frame = source.fullResolution() else { return nil }
    if let (marker, bounds, hasMore) = detectNewDart(
      current: frame, baseline: emptyRef, grid: grid, roi: fullROI,
      checkEmptyOverride: false, allowFallthrough: true,
      excludePresent: markerPresent, mlTips: mlTips)
    {
      accept(marker, bounds: bounds, frame: frame, grid: grid, hasMore: hasMore)
      return marker
    }
    return nil
  }

  /// Fits the coloured rings, then reads the numbers to find the 20. Without
  /// readable numbers the rings still fit, but someone has to point out the 20.
  /// Only looks: the current calibration stays as it is.
  func locateBoard() -> (board: DartHomography, foundTwenty: Bool)? {
    guard let frame = latestFrame?.fullResolution() else { return nil }
    let rings = DartRingCalibration(frame)
    guard let fitted = rings.automatic() else { return nil }
    let sectors = numberRing?.sectorsToTwenty(fitted, width: frame.width, height: frame.height) { x, y in
      let i = (y * frame.width + x) * 3
      return 0.299 * Float(frame.rgb[i]) + 0.587 * Float(frame.rgb[i + 1]) + 0.114 * Float(frame.rgb[i + 2])
    }
    let turned = sectors.flatMap { fitted.turned(bySectors: $0) }
    return (turned ?? fitted, turned != nil)
  }

  func autoCalibrateFromLatestFrame() -> (points: [CalibrationPoint], foundTwenty: Bool)? {
    guard let found = locateBoard() else { return nil }
    applyCalibration(found.board)
    return (found.board.anchorPoints, found.foundTwenty)
  }

  // MARK: - Private helpers

  private func canAnalyzeChange(totalAdded: Int, added: Int, changed: Int,
                                mlTips: [DartMLTipCandidate]?) -> Bool {
    lastDetectionTime = frameTime
    lastDetectionMLTips = mlTips ?? []
    lastClassicalDetection = nil
    if totalAdded < 24 { lastDetectionReason = "too_little_foreground"; return false }
    if added * 2 < changed { lastDetectionReason = "mostly_removed_pixels"; return false }
    if changed >= maskPixelCount / 18 { lastDetectionReason = "widespread_change"; return false }
    lastDetectionReason = "no_supported_dart"
    return true
  }

  private func sampledColorChange(
    source: any DartFrameSource, baseline: DartFrameBuffer, grid: DartMotionGrid
  ) -> (global: Double, local: Double, roi: DartPixelRect?)? {
    func measure(_ transform: DartColorTransform, _ shift: (dx: Int, dy: Int),
                 pixel: (Int, Int) -> (Int, Int, Int)) -> (Double, Double, DartPixelRect?) {
      var counts = [Int](repeating: 0, count: grid.tileCount)
      var changed = 0, peak = 0
      var minX = source.width, minY = source.height, maxX = -1, maxY = -1
      baseline.rgb.withUnsafeBufferPointer { reference in
        guard let bytes = reference.baseAddress else { return }
        for i in grid.pixelIndices.indices {
          let x = Int(grid.xs[i]), y = Int(grid.ys[i])
          let bx = x - shift.dx, by = y - shift.dy
          guard bx >= 0, bx < source.width, by >= 0, by < source.height else { continue }
          let p = (by * source.width + bx) * 3
          let (r, g, b) = pixel(x, y)
          guard transform.diffExceeded(curR: r, curG: g, curB: b,
            baseR: Int(bytes[p]), baseG: Int(bytes[p + 1]), baseB: Int(bytes[p + 2]),
            threshold: diffThreshold) else { continue }
          changed += 1
          let tile = Int(grid.tiles[i])
          counts[tile] += 1
          peak = max(peak, counts[tile])
          minX = min(minX, x); minY = min(minY, y)
          maxX = max(maxX, x); maxY = max(maxY, y)
        }
      }
      let roi = maxX >= minX && maxY >= minY
        ? DartPixelRect(minX: minX, minY: minY,
            maxX: min(source.width, maxX + grid.step), maxY: min(source.height, maxY + grid.step))
        : nil
      return (Double(changed) / Double(max(1, grid.sampleCount)), Double(peak) / 100, roi)
    }
    if let direct = source.withBGRA({ ptr, stride in
      let transform = DartFrameBuffer.colorTransformBGRA(ptr, width: source.width,
        height: source.height, bytesPerRow: stride, from: baseline)
      let shift = DartFrameBuffer.estimateShiftBGRA(ptr, width: source.width, height: source.height,
        bytesPerRow: stride, from: baseline, grid: grid, lumaShift: transform.lumaShift)
      return measure(transform, shift) { x, y in
        let p = y * stride + x * 4
        return (Int(ptr[p + 2]), Int(ptr[p + 1]), Int(ptr[p]))
      }
    }) { return direct }
    // Replay frames already own RGB. Don't allocate a full-resolution image
    // from a lazy source merely to audit an otherwise idle camera.
    guard let frame = source as? DartFrameBuffer else { return nil }
    let transform = frame.colorTransform(from: baseline)
    let shift = frame.estimateShift(from: baseline, grid: grid, lumaShift: transform.lumaShift)
    return measure(transform, shift) { x, y in
      let p = (y * frame.width + x) * 3
      return (Int(frame.rgb[p]), Int(frame.rgb[p + 1]), Int(frame.rgb[p + 2]))
    }
  }

  private func processSettledBGRA(
    source: any DartFrameSource,
    emptyRef: DartFrameBuffer,
    prevStable: DartFrameBuffer,
    changeROI: DartPixelRect?,
    grid: DartMotionGrid,
    timestamp: TimeInterval,
    mlTips: [DartMLTipCandidate]?
  ) -> (detected: DartVisionMarker?, boardCleared: Bool)? {
    enum Outcome {
      case cleared
      case partialRemoval([Bool])
      case detected(DartVisionMarker, DartPixelRect, [Bool]?, Bool)
      case none
    }

    let result: Outcome? = source.withBGRA { ptr, stride in
      let w = source.width
      let h = source.height
      let xform = DartFrameBuffer.colorTransformBGRA(
        ptr, width: w, height: h, bytesPerRow: stride, from: prevStable)
      let emptyXform = tracks.isEmpty
        ? xform
        : DartFrameBuffer.colorTransformBGRA(
          ptr, width: w, height: h, bytesPerRow: stride, from: emptyRef)

      // 1. Evaluate per-dart occupancy independently using shift-aligned affine transforms.
      if !tracks.isEmpty {
        let presence = self.evaluatePresenceBGRA(
          bgra: ptr, width: w, height: h, bytesPerRow: stride,
          empty: emptyRef, previous: prevStable, grid: grid, curToEmpty: emptyXform, mlTips: mlTips)
        if presence.anyRemoved {
          // Pull-to-reveal: if fewer than 3 darts were scored and pulling the registered dart(s)
          // uncovered a previously occluded dart still in the board, score it instead of ending the turn!
          if !drainingVisit && tracks.count < Self.dartsPerVisit {
            let fullROI = DartPixelRect(minX: 0, minY: 0, maxX: w, maxY: h)
            if let (revealed, bounds, hasMore) = self.detectNewDartBGRA(
              bgra: ptr, width: w, height: h, bytesPerRow: stride,
              baseline: emptyRef, empty: emptyRef, grid: grid, transform: emptyXform,
              emptyTransform: emptyXform, roi: fullROI, checkEmptyOverride: false,
              allowFallthrough: true, excludePresent: presence.updatedPresent, mlTips: mlTips)
            {
              return .detected(revealed, bounds, presence.updatedPresent, hasMore)
            }
          }
          if presence.allRemoved { return .cleared }
          return .partialRemoval(presence.updatedPresent)
        }
      }

      // After 3 darts are registered, wait for the player to pull them out before scoring again.
      if drainingVisit || tracks.count >= Self.dartsPerVisit {
        return .none
      }

      // 2. Detect new dart strictly inside the padded changed-tile ROI
      let roi = self.computeSearchROI(changeROI: changeROI, width: w, height: h)
      if let (marker, bounds, hasMore) = self.detectNewDartBGRA(
        bgra: ptr, width: w, height: h, bytesPerRow: stride,
        baseline: prevStable, empty: emptyRef, grid: grid, transform: xform,
        emptyTransform: emptyXform, roi: roi, mlTips: mlTips)
      {
        return .detected(marker, bounds, nil, hasMore)
      }
      return .none
    }

    guard let outcome = result else { return nil }
    switch outcome {
    case .cleared:
      let notify = !drainingVisit
      resetOnEmptyBoard()
      lastDiffPixels = 0
      _ = tryAutoRealignOnEmptyBoard(source: source, timestamp: timestamp, mlTips: mlTips)
      updateStateLabel()
      return (nil, notify)
    case .partialRemoval(let updatedPresent):
      markerPresent = updatedPresent
      if let full = source.fullResolution() {
        previousStable = full
        grid.sampleLuma(full.luma, into: &stableLuma)
      }
      updateStateLabel()
      return (nil, false)
    case .detected(let marker, let bounds, let updatedPresent, let hasMore):
      guard let full = source.fullResolution() else {
        updateStateLabel()
        return (nil, false)
      }
      if let updatedPresent {
        markerPresent = updatedPresent
      }
      accept(marker, bounds: bounds, frame: full, grid: grid, hasMore: hasMore)
      return (marker, false)
    case .none:
      refreshStaleReference(source: source, timestamp: timestamp, mlTips: mlTips)
      updateStateLabel()
      return (nil, false)
    }
  }

  /// Scores an undisturbed dart early. Anything unusual waits for the full settle.
  private func quickDetect(source: any DartFrameSource, grid: DartMotionGrid) -> DartVisionMarker? {
    guard let mlTipDetector, mlTipDetector.isReady, !drainingVisit, tracks.count < Self.dartsPerVisit,
      !history.hasInterrupted, let baseline = previousStable
    else { return nil }
    let shift = grid.brightnessShift(previousLuma, from: stableLuma)
    let change = grid.motion(previousLuma, from: stableLuma, shift: shift, tileCounts: &tileCounts)
    guard change.local >= 0.03, change.global <= largeChangeFraction,
      let tips = mlTipDetector.detectTips(from: source), tips.contains(where: { $0.confidence >= quickConfidence }),
      let frame = source.fullResolution()
    else { return nil }
    let transform = frame.colorTransform(from: baseline)
    let baseShift = frame.estimateShift(from: baseline, grid: grid, lumaShift: transform.lumaShift)
    var emptyShift = baseShift
    if !tracks.isEmpty, let empty = emptyReference {
      emptyShift = frame.estimateShift(
        from: empty, grid: grid, lumaShift: frame.colorTransform(from: empty).lumaShift)
    }
    guard case .found((let marker, let bounds, let hasMore)) = detectLearnedDart(
      tips: tips, width: frame.width, height: frame.height, baseline: baseline, transform: transform,
      baseShift: baseShift, emptyShift: emptyShift, present: markerPresent, minConfidence: quickConfidence,
      pixel: { x, y in
        let p = (y * frame.width + x) * 3
        return (Int(frame.rgb[p]), Int(frame.rgb[p + 1]), Int(frame.rgb[p + 2]))
      })
    else { return nil }
    history.finishMotion()
    sawMotion = false
    calmSinceTime = 0
    accept(marker, bounds: bounds, frame: frame, grid: grid, hasMore: hasMore)
    return marker
  }

  /// A lamp, or a camera that sags by a few pixels over an evening, can leave
  /// pulled darts looking present or block scoring until someone recaptures the
  /// empty board. Accept a bare board after the network sees no darts twice,
  /// up to 1.5 s apart, with the calibrated beds visible (no hand covers them).
  private func confirmedBareBoard(
    source: any DartFrameSource, mlTips: [DartMLTipCandidate]?, maxDriftPx: Double = 12
  ) -> (frame: DartFrameBuffer, board: DartHomography, driftPx: Double)? {
    guard autoRealignEnabled || emptyReference == nil, let mlTips, let homography,
      // A dart the network never recognised could still be in the board.
      tracks.allSatisfy({ !$0.present || $0.networkSaw }),
      !mlTips.contains(where: { !isStaticReferenceMLTip($0, width: source.width, height: source.height) }),
      let frame = source.fullResolution(),
      let fit = DartRingCalibration(frame).refineWithQuality(homography)
    else {
      bareBoardSightings = 0
      return nil
    }
    let drift = anchorDriftPixels(from: homography, to: fit.homography, width: frame.width, height: frame.height)
    // Strong light washes out some beds. Fewer will do while they stay in place.
    guard drift < 3 ? fit.matchedBeds >= 20 : drift < maxDriftPx && fit.matchedBeds >= 32 else {
      bareBoardSightings = 0
      return nil
    }
    bareBoardSightings += 1
    guard bareBoardSightings >= 2 else { return nil }
    bareBoardSightings = 0
    return (frame, autoRealignEnabled && drift >= 2 && fit.matchedBeds >= 32 ? fit.homography : homography, drift)
  }

  /// Takes the first empty picture without anyone asking for it. The board may
  /// have moved further since its calibration was saved than it does in play.
  /// Both looks have to match, since a hand pulling darts can hide them.
  private func armOnBareBoard(source: any DartFrameSource, grid: DartMotionGrid) {
    guard source.motionLuma(grid, into: &currentLuma) else { return }
    if hasPreviousLuma {
      let change = grid.motion(currentLuma, from: previousLuma, tileCounts: &tileCounts)
      if change.global > motionThreshold || change.local > 0.08 { bareBoardSightings = 0 }
    }
    swap(&previousLuma, &currentLuma)
    hasPreviousLuma = true
    let tips = mlTipDetector?.detectTips(from: source)
    boardOccupied = tips?.isEmpty == false
    if let bare = confirmedBareBoard(source: source, mlTips: tips, maxDriftPx: 80) {
      adoptEmptyBoard(bare, mlTips: tips)
    }
    updateStateLabel()
  }

  /// An empty board that no longer matches its picture, after a bump or with new
  /// light, hides how little a dart changes. Take a new picture, but only when
  /// both networks agree that no dart is in it.
  private func refreshStaleReference(
    source: any DartFrameSource, timestamp: TimeInterval, frame: DartFrameBuffer? = nil, mlTips: [DartMLTipCandidate]?
  ) {
    guard tracks.isEmpty, lastDiffPixels > maskPixelCount / 400 else { return }
    guard !lastDetectionMLTips.contains(where: { $0.confidence >= DartTipMatcher.minConfidence }) else {
      bareBoardSightings = 0
      return
    }
    if !tryAutoRealignOnEmptyBoard(
      source: source, timestamp: timestamp, cachedFrame: frame, minDriftPx: 3, mlTips: mlTips),
      let bare = confirmedBareBoard(source: source, mlTips: mlTips)
    {
      adoptEmptyBoard(bare, mlTips: mlTips)
    }
  }

  private func adoptEmptyBoard(
    _ bare: (frame: DartFrameBuffer, board: DartHomography, driftPx: Double), mlTips: [DartMLTipCandidate]?
  ) {
    if bare.board.anchorPoints.map(\.normX) != homography?.anchorPoints.map(\.normX) {
      homography = bare.board
      rebuildBoardMask(width: bare.frame.width, height: bare.frame.height)
      pendingRealignEvent = (points: bare.board.anchorPoints, driftPx: bare.driftPx)
    }
    guard let grid = motionGrid else { return }
    emptyReference = bare.frame
    previousStable = bare.frame
    referenceMLTips = mlTips ?? []
    onTrainingReference?(bare.frame, bare.board.anchorPoints)
    grid.sampleLuma(bare.frame.luma, into: &emptyLuma)
    stableLuma = emptyLuma
    previousLuma = emptyLuma
    lastDiffPixels = 0
    lastDetectionReason = "reference_refreshed"
  }

  /// Checks whether the camera drifted slightly on an empty board (e.g. bumped ring or cable sag).
  /// When >= 28 of 40 coloured scoring beds match tightly and anchor drift is within bounds,
  /// snaps the homography back onto the wires and refreshes the empty-board reference.
  @discardableResult
  private func tryAutoRealignOnEmptyBoard(
    source: any DartFrameSource,
    timestamp: TimeInterval,
    cachedFrame: DartFrameBuffer? = nil,
    minDriftPx: Double = 2.0,
    mlTips: [DartMLTipCandidate]? = nil
  ) -> Bool {
    guard autoRealignEnabled, tracks.isEmpty, let currentH = homography else { return false }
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
    guard driftPx <= 60 else { return false }

    if driftPx >= minDriftPx {
      // Protect emptyReference from absorbing an embedded dart during a camera bump:
      // 1) Reject if CoreML detects any new (non-reference) dart tip on the board.
      if let tips = mlTips,
        tips.contains(where: {
          $0.confidence >= 0.40
            && !self.isStaticReferenceMLTip($0, width: source.width, height: source.height)
        })
      {
        return false
      }
      // 2) Warp the previous empty reference into the candidate homography at fine resolution
      //    (including surround up to 245mm) and reject if localized unexplained foreground remains.
      if let prevEmpty = emptyReference,
        let candidateFrame = cachedFrame ?? source.fullResolution(),
        hasUnexplainedForegroundAfterWarp(
          current: candidateFrame, prevEmpty: prevEmpty, from: currentH, to: result.homography)
      {
        return false
      }
      homography = result.homography
      rebuildBoardMask(width: source.width, height: source.height)
      if let refreshed = cachedFrame ?? source.fullResolution(), let grid = motionGrid {
        emptyReference = refreshed
        onTrainingReference?(refreshed, result.homography.anchorPoints)
        previousStable = refreshed
        referenceMLTips = mlTipDetector?.detectTips(from: refreshed) ?? []
        grid.sampleLuma(refreshed.luma, into: &emptyLuma)
        stableLuma = emptyLuma
        previousLuma = emptyLuma
        hasPreviousLuma = true
        lastDiffPixels = 0
      }
      pendingRealignEvent = (points: result.homography.anchorPoints, driftPx: driftPx)
      updateStateLabel()
      return true
    }

    return false
  }

  /// Warps `prevEmpty` (at `oldH`) into `current` (at `newH`) at surround-capable resolution and
  /// returns true if a localized foreground cluster (e.g. an embedded dart or MISS) remains unexplained.
  private func hasUnexplainedForegroundAfterWarp(
    current: DartFrameBuffer,
    prevEmpty: DartFrameBuffer,
    from oldH: DartHomography,
    to newH: DartHomography
  ) -> Bool {
    guard current.width == prevEmpty.width, current.height == prevEmpty.height else { return false }
    let w = current.width
    let h = current.height
    let step = max(2, w / 640)
    let tile = 8 * step
    let cols = (w + tile - 1) / tile
    let rows = (h + tile - 1) / tile
    var tileChanged = [Int](repeating: 0, count: cols * rows)
    let xform = current.colorTransform(from: prevEmpty)
    // Moderate threshold catches thin dark surround darts while tolerating 1px wire warp blur.
    let thr = max(diffThreshold + 6, 34)
    let limit = DartHomography.maxDetectionRadiusMm

    var maxTileCount = 0
    current.rgb.withUnsafeBufferPointer { curPtr in
      prevEmpty.rgb.withUnsafeBufferPointer { empPtr in
        guard let cb = curPtr.baseAddress, let eb = empPtr.baseAddress else { return }
        for y in stride(from: 0, to: h, by: step) {
          let ny = (Double(y) + 0.5) / Double(h)
          let tileRow = (y / tile) * cols
          for x in stride(from: 0, to: w, by: step) {
            let nx = (Double(x) + 0.5) / Double(w)
            guard let mm = newH.normToBoard(normX: nx, normY: ny),
              hypot(mm.xMm, mm.yMm) <= limit,
              let oldNorm = oldH.boardToNorm(xMm: mm.xMm, yMm: mm.yMm)
            else { continue }
            let ox = Int(round(oldNorm.normX * Double(w) - 0.5))
            let oy = Int(round(oldNorm.normY * Double(h) - 0.5))
            guard ox >= 1, ox < w - 1, oy >= 1, oy < h - 1 else { continue }
            let ci3 = (y * w + x) * 3
            let curR = Int(cb[ci3])
            let curG = Int(cb[ci3 + 1])
            let curB = Int(cb[ci3 + 2])
            // Check a 3x3 neighborhood in prevEmpty so 1px wire warp error is ignored.
            var matched = false
            outer: for dy in -1...1 {
              let rowOff = (oy + dy) * w
              for dx in -1...1 {
                let ei3 = (rowOff + ox + dx) * 3
                if !xform.diffExceeded(
                  curR: curR, curG: curG, curB: curB,
                  baseR: Int(eb[ei3]), baseG: Int(eb[ei3 + 1]), baseB: Int(eb[ei3 + 2]),
                  threshold: thr)
                {
                  matched = true
                  break outer
                }
              }
            }
            if !matched {
              let tIdx = tileRow + x / tile
              let next = tileChanged[tIdx] + 1
              tileChanged[tIdx] = next
              if next > maxTileCount { maxTileCount = next }
            }
          }
        }
      }
    }
    // A real dart (including thin far-edge surround MISS darts) produces >= 7 dense samples
    // in an 8x8 step tile, whereas an empty bumped board matches cleanly across all tiles.
    return maxTileCount >= 7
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
      detectorState = boardOccupied ? "clear_board" : "needs_reference"
    } else if !autoDetectEnabled {
      detectorState = "paused"
    } else if drainingVisit || tracks.count >= Self.dartsPerVisit {
      detectorState = "pull_darts"
    } else {
      detectorState = unreadDart ? "unread_dart" : "armed"
    }
  }

  private func rebuildBoardMask(width: Int, height: Int) {
    history = DartFrameHistory()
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
    let limitSq = DartHomography.maxDetectionRadiusMm * DartHomography.maxDetectionRadiusMm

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
    arrivalDetector = nil
  }

  /// Evaluates each currently-present dart independently along its own tight shaft corridor
  /// using shift-aligned affine color transforms so:
  /// 1) Camera jolts (1-4 px) never trap visits in `pull_darts` or prematurely clear a dart.
  /// 2) Pulling a dart next to a tightly-grouped neighbor (e.g. two darts in the bullseye)
  ///    doesn't let the neighbor's pixels keep the pulled dart marked present.
  /// 3) Pulling a front dart that was occluding a hidden dart directly behind it (while
  ///    `tracks.count < dartsPerVisit`) detects that the original front dart is gone so
  ///    pull-to-reveal immediately registers the uncovered dart.
  private func evaluatePresenceBGRA(
    bgra: UnsafePointer<UInt8>,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    empty: DartFrameBuffer,
    previous: DartFrameBuffer,
    grid: DartMotionGrid,
    curToEmpty: DartColorTransform,
    mlTips: [DartMLTipCandidate]?
  ) -> (updatedPresent: [Bool], anyRemoved: Bool, allRemoved: Bool) {
    let prevToEmpty = previous.colorTransform(from: empty)
    let curToPrev = DartFrameBuffer.colorTransformBGRA(
      bgra, width: width, height: height, bytesPerRow: bytesPerRow, from: previous)
    let shiftCurToEmpty = DartFrameBuffer.estimateShiftBGRA(
      bgra, width: width, height: height, bytesPerRow: bytesPerRow,
      from: empty, grid: grid, lumaShift: curToEmpty.lumaShift)
    return measureTracks(empty: empty, previous: previous, grid: grid, prevToEmpty: prevToEmpty,
      curToEmpty: curToEmpty, curToPrev: curToPrev, shiftCurToEmpty: shiftCurToEmpty, mlTips: mlTips
    ) { x, y in
      let p = y * bytesPerRow + x * 4
      return (Int(bgra[p + 2]), Int(bgra[p + 1]), Int(bgra[p]))
    }
  }

  private func evaluatePresence(
    current: DartFrameBuffer,
    empty: DartFrameBuffer,
    previous: DartFrameBuffer,
    grid: DartMotionGrid,
    mlTips: [DartMLTipCandidate]?
  ) -> (updatedPresent: [Bool], anyRemoved: Bool, allRemoved: Bool) {
    let prevToEmpty = previous.colorTransform(from: empty)
    let curToEmpty = current.colorTransform(from: empty)
    let curToPrev = current.colorTransform(from: previous)
    let shiftCurToEmpty = current.estimateShift(
      from: empty, grid: grid, lumaShift: curToEmpty.lumaShift)
    return measureTracks(empty: empty, previous: previous, grid: grid, prevToEmpty: prevToEmpty,
      curToEmpty: curToEmpty, curToPrev: curToPrev, shiftCurToEmpty: shiftCurToEmpty, mlTips: mlTips
    ) { x, y in
      let p = (y * current.width + x) * 3
      return (Int(current.rgb[p]), Int(current.rgb[p + 1]), Int(current.rgb[p + 2]))
    }
  }

  private func measureTracks(
    empty: DartFrameBuffer, previous: DartFrameBuffer, grid: DartMotionGrid,
    prevToEmpty: DartColorTransform, curToEmpty: DartColorTransform, curToPrev: DartColorTransform,
    shiftCurToEmpty: (dx: Int, dy: Int), mlTips: [DartMLTipCandidate]?,
    pixel: (Int, Int) -> (Int, Int, Int)
  ) -> (updatedPresent: [Bool], anyRemoved: Bool, allRemoved: Bool) {
    let shiftPrevToEmpty = previous.estimateShift(
      from: empty, grid: grid, lumaShift: prevToEmpty.lumaShift)
    let shiftCurToPrevDx = shiftCurToEmpty.dx - shiftPrevToEmpty.dx
    let shiftCurToPrevDy = shiftCurToEmpty.dy - shiftPrevToEmpty.dy

    let thr = diffThreshold
    let width = previous.width
    let height = previous.height
    let corridorR = max(4.0, boardDiameterPx * 0.005)
    let corridorRSq = corridorR * corridorR
    let canRevealHidden = !drainingVisit && tracks.count < Self.dartsPerVisit
    var updated = markerPresent

    var anyRemoved = false
    var remainingPresent = 0
    var ambiguousIndices: [Int] = []
    var replaced: Set<Int> = []

    for idx in 0..<tracks.count {
      guard updated[idx] else { continue }
      let rect = tracks[idx].bounds
      let m = tracks[idx].marker
      let tipX = m.tipNormX * Double(width)
      let tipY = m.tipNormY * Double(height)
      let segDx = m.tailNormX * Double(width) - tipX
      let segDy = m.tailNormY * Double(height) - tipY
      let segLenSq = segDx * segDx + segDy * segDy

      var boxOcc = 0
      var boxRem = 0
      var boxMatch = 0
      var boxCleared = 0
      var boxNew = 0
      var corOcc = 0
      var corRem = 0
      var corMatch = 0

      for y in rect.minY..<rect.maxY {
        let ey = y - shiftPrevToEmpty.dy
        let cy = y + shiftCurToPrevDy
        guard ey >= 0 && ey < height && cy >= 0 && cy < height else { continue }
        let row = y * width
        let emptyRow = ey * width
        let fy = Double(y) + 0.5
        let py = fy - tipY
        for x in rect.minX..<rect.maxX {
          let ex = x - shiftPrevToEmpty.dx
          let cx = x + shiftCurToPrevDx
          guard ex >= 0 && ex < width && cx >= 0 && cx < width else { continue }
          let i = row + x
          guard boardMask[i] else { continue }
          let p3 = i * 3
          let ei3 = (emptyRow + ex) * 3
          let er = Int(empty.rgb[ei3])
          let eg = Int(empty.rgb[ei3 + 1])
          let ebVal = Int(empty.rgb[ei3 + 2])
          let pr = Int(previous.rgb[p3])
          let pg = Int(previous.rgb[p3 + 1])
          let pbVal = Int(previous.rgb[p3 + 2])
          let (cr, cg, cb) = pixel(cx, cy)

          let wasOcc = prevToEmpty.diffExceeded(
            curR: pr, curG: pg, curB: pbVal,
            baseR: er, baseG: eg, baseB: ebVal, threshold: thr)
          let isOcc = curToEmpty.diffExceeded(
            curR: cr, curG: cg, curB: cb,
            baseR: er, baseG: eg, baseB: ebVal, threshold: thr)

          if !wasOcc {
            if isOcc { boxNew += 1 }
            continue
          }

          let matchesPrev = !curToPrev.diffExceeded(
            curR: cr, curG: cg, curB: cb,
            baseR: pr, baseG: pg, baseB: pbVal, threshold: thr)

          boxOcc += 1
          if isOcc { boxRem += 1 } else { boxCleared += 1 }
          if matchesPrev { boxMatch += 1 }

          let px = Double(x) + 0.5 - tipX
          let t = segLenSq > 1e-6 ? max(0.0, min(1.0, (px * segDx + py * segDy) / segLenSq)) : 0.0
          let dx = px - t * segDx
          let dy = py - t * segDy
          if dx * dx + dy * dy <= corridorRSq {
            corOcc += 1
            if isOcc { corRem += 1 }
            if matchesPrev { corMatch += 1 }
          }
        }
      }

      let useCorridor = corOcc >= 24
      let occupied = useCorridor ? corOcc : boxOcc
      let remaining = useCorridor ? corRem : boxRem
      let stillMatchesPrev = useCorridor ? corMatch : boxMatch

      // If the revealed shaft is nearly parallel, the old barrel may still look
      // occupied. Follow the old axis past the barrel to the end of the flight.
      // Only count a contiguous run of foreground returning to the board.
      let length = hypot(segDx, segDy)
      var lostRun = 0
      var longestLoss = 0
      if canRevealHidden && length > 20 && boxCleared >= 24 && stillMatchesPrev < occupied {
        for step in Int(length)...Int(length * 2) {
          let x = Int(tipX + Double(step) * segDx / length)
          let y = Int(tipY + Double(step) * segDy / length)
          let ex = x - shiftPrevToEmpty.dx, ey = y - shiftPrevToEmpty.dy
          let cx = x + shiftCurToPrevDx, cy = y + shiftCurToPrevDy
          guard min(x, ex, cx) >= 0, max(x, ex, cx) < width,
            min(y, ey, cy) >= 0, max(y, ey, cy) < height else { break }
          let i = (y * width + x) * 3, j = (ey * width + ex) * 3
          let r = Int(empty.rgb[j]), g = Int(empty.rgb[j + 1]), b = Int(empty.rgb[j + 2])
          let (cr, cg, cb) = pixel(cx, cy)
          let lost = prevToEmpty.diffExceeded(
            curR: Int(previous.rgb[i]), curG: Int(previous.rgb[i + 1]), curB: Int(previous.rgb[i + 2]),
            baseR: r, baseG: g, baseB: b, threshold: thr)
            && !curToEmpty.diffExceeded(curR: cr, curG: cg, curB: cb,
              baseR: r, baseG: g, baseB: b, threshold: thr)
          lostRun = lost ? lostRun + 1 : 0
          longestLoss = max(longestLoss, lostRun)
        }
      }
      let replacedByHiddenDart = canRevealHidden && occupied >= 24 && boxCleared >= 35
        && ((stillMatchesPrev * 4 < occupied * 3 && boxCleared > boxNew)
          || (stillMatchesPrev * 10 < occupied * 9 && longestLoss >= max(8, Int(length / 14))))

      if occupied < 12 || remaining * 4 < occupied || replacedByHiddenDart {
        updated[idx] = false
        anyRemoved = true
        if replacedByHiddenDart { replaced.insert(idx) }
      } else {
        if remaining * 10 < occupied * 4 && stillMatchesPrev * 3 < occupied {
          ambiguousIndices.append(idx)
        }
        remainingPresent += 1
      }
    }

    if !ambiguousIndices.isEmpty, let tips = mlTips {
      let clearRadiusPx = max(56.0, boardDiameterPx * 0.05)
      for idx in ambiguousIndices {
        let m = tracks[idx].marker
        let hasTipNear = tips.contains { cand in
          guard cand.confidence >= 0.35,
            !isStaticReferenceMLTip(cand, width: width, height: height)
          else { return false }
          let dx = (cand.normX - m.tipNormX) * Double(width) - Double(shiftCurToPrevDx)
          let dy = (cand.normY - m.tipNormY) * Double(height) - Double(shiftCurToPrevDy)
          return hypot(dx, dy) <= clearRadiusPx
        }
        if !hasTipNear {
          updated[idx] = false
          anyRemoved = true
          remainingPresent -= 1
        }
      }
    }

    // Pixels can suggest a removal when light or a neighbour changes a shaft.
    // A tip still standing in the same hole settles it.
    if anyRemoved, let tips = mlTips, let board = homography {
      for idx in tracks.indices where markerPresent[idx] && !updated[idx] && !replaced.contains(idx) {
        let hit = tracks[idx].marker.hit
        let standing = tips.contains { tip in
          guard tip.confidence >= 0.5, let mm = board.normToBoard(
            normX: tip.normX - Double(shiftCurToEmpty.dx) / Double(width),
            normY: tip.normY - Double(shiftCurToEmpty.dy) / Double(height))
          else { return false }
          return hypot(mm.xMm - hit.xMm, mm.yMm - hit.yMm) <= DartTipMatcher.sameTipMm
        }
        if standing {
          updated[idx] = true
          remainingPresent += 1
        }
      }
      anyRemoved = updated != markerPresent
    }

    return (updated, anyRemoved, anyRemoved && remainingPresent == 0)
  }

  /// Associates a recovered candidate with still-present darts using tip proximity and
  /// shaft alignment to avoid double-scoring while allowing tightly
  /// grouped darts (e.g. 7-11 mm apart in the bullseye) uncovered by pulling a neighbor
  /// can still register cleanly.
  private func matchesStillPresentMarker(
    normX: Double, normY: Double,
    tail: (x: Double, y: Double)? = nil,
    xMm: Double,
    yMm: Double,
    present: [Bool],
    emptyShift: (dx: Int, dy: Int)
  ) -> Bool {
    for i in 0..<min(tracks.count, present.count) where present[i] {
      let existing = tracks[i].marker
      let tipDist = hypot(existing.hit.xMm - xMm, existing.hit.yMm - yMm)
      if tipDist < 6.0 && tail == nil { return true }
      // Reproject the tracked board entry into this frame. Its original image
      // coordinates may predate a small camera translation.
      guard let tip = homography?.boardToNorm(xMm: existing.hit.xMm, yMm: existing.hit.yMm) else { continue }
      let dx = (normX - tip.normX) * Double(maskWidth) - Double(emptyShift.dx)
      let dy = (normY - tip.normY) * Double(maskHeight) - Double(emptyShift.dy)
      let sx = (existing.tailNormX - existing.tipNormX) * Double(maskWidth)
      let sy = (existing.tailNormY - existing.tipNormY) * Double(maskHeight)
      let length = hypot(sx, sy)
      guard length >= 20 else { continue }
      let lateral = abs(dx * sy - dy * sx) / length
      // The fitted centre line can move to the edge of a reflective barrel.
      // Allow its half-width; direction and overlap distinguish nearby shafts.
      let radius = max(6, boardDiameterPx * 0.008)
      if tail == nil && tipDist < 24 && lateral < radius { return true }
      let along = (dx * sx + dy * sy) / length
      // A collar or a changed barrel can yield an apparent entry much farther
      // down the same shaft. It is not a new dart. Removed tracks are excluded
      // by `present`, so pull-to-reveal can still discover the dart behind one.
      // The dense barrel endpoint precedes the shaft and flight. Use the same
      // extended axis as presence tracking, rather than treating that endpoint
      // as the end of the physical dart.
      let supportLength = length * 2
      guard lateral < radius, along >= -8, along <= supportLength else { continue }
      if let tail {
        let tx = (tail.x - normX) * Double(maskWidth)
        let ty = (tail.y - normY) * Double(maskHeight)
        let newLength = hypot(tx, ty)
        guard newLength >= 20, (tx * sx + ty * sy) / (newLength * length) >= 0.96 else { continue }
        let tailLateral = abs((dx + tx) * sy - (dy + ty) * sx) / length
        let overlap = min(supportLength, along + newLength) - max(0, along)
        if tailLateral < radius && overlap >= max(20, min(length, newLength) * 0.5) { return true }
      } else {
        return true
      }
    }
    return false
  }

  private func detectNewDartBGRA(
    bgra: UnsafePointer<UInt8>,
    width: Int,
    height: Int,
    bytesPerRow: Int,
    baseline: DartFrameBuffer,
    empty: DartFrameBuffer,
    grid: DartMotionGrid,
    transform: DartColorTransform,
    emptyTransform: DartColorTransform,
    roi: DartPixelRect,
    checkEmptyOverride: Bool? = nil,
    allowFallthrough: Bool = false,
    excludePresent: [Bool]? = nil,
    mlTips: [DartMLTipCandidate]? = nil
  ) -> (DartVisionMarker, DartPixelRect, Bool)? {
    guard let h = homography else { return nil }
    let rw = roi.width
    let rh = roi.height
    let roiCount = rw * rh
    guard roiCount > 0 else { return nil }

    if roiMaskScratch.count != roiCount { roiMaskScratch = [UInt8](repeating: 0, count: roiCount) }
    if roiRgbScratch.count != roiCount * 3 { roiRgbScratch = [UInt8](repeating: 0, count: roiCount * 3) }
    if roiLumaScratch.count != roiCount { roiLumaScratch = [UInt8](repeating: 0, count: roiCount) }

    let thr = diffThreshold
    let checkEmpty = checkEmptyOverride ?? !tracks.isEmpty
    let baseShift = DartFrameBuffer.estimateShiftBGRA(
      bgra, width: width, height: height, bytesPerRow: bytesPerRow,
      from: baseline, grid: grid, lumaShift: transform.lumaShift)
    let emptyShift =
      !checkEmpty
      ? baseShift
      : DartFrameBuffer.estimateShiftBGRA(
        bgra, width: width, height: height, bytesPerRow: bytesPerRow,
        from: empty, grid: grid, lumaShift: emptyTransform.lumaShift)

    var corroboration: [DartMLTipCandidate]?
    if let mlTips {
      switch detectLearnedDart(
        tips: mlTips, width: width, height: height, baseline: baseline, transform: transform,
        baseShift: baseShift, emptyShift: emptyShift, present: excludePresent ?? markerPresent,
        fromEmpty: checkEmptyOverride == false, pixel: { x, y in
          let p = y * bytesPerRow + x * 4
          return (Int(bgra[p + 2]), Int(bgra[p + 1]), Int(bgra[p]))
        })
      {
      case .found(let result): return result
      case .unsupported(let nearby): corroboration = nearby
      }
    }

    var changed = 0
    var added = 0
    var totalAdded = 0
    var tileBins = [Int](repeating: 0, count: 256)
    let tileW = max(1, (width + 15) / 16)
    let tileH = max(1, (height + 15) / 16)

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
                  let bsy = min(height - 1, max(0, sy - baseShift.dy))
                  let esy = min(height - 1, max(0, sy - emptyShift.dy))
                  let baseRow = bsy * width
                  let empRow = esy * width
                  let tileRow = (sy / tileH) * 16
                  for lx in 0..<rw {
                    let sx = roi.minX + lx
                    let bp = srcRow + (lx << 2)
                    let b = Int(bgra[bp])
                    let g = Int(bgra[bp + 1])
                    let r = Int(bgra[bp + 2])
                    let li = localRow + lx
                    let li3 = li * 3
                    rrb[li3] = UInt8(r)
                    rrb[li3 + 1] = UInt8(g)
                    rrb[li3 + 2] = UInt8(b)
                    rlb[li] = dartLuma(r, g, b)

                    let fi = fullRow + lx
                    let bsx = min(width - 1, max(0, sx - baseShift.dx))
                    let bi3 = (baseRow + bsx) * 3
                    let diffBase = transform.diffExceeded(
                      curR: r, curG: g, curB: b,
                      baseR: Int(bb[bi3]), baseG: Int(bb[bi3 + 1]), baseB: Int(bb[bi3 + 2]),
                      threshold: thr)
                    if !diffBase {
                      rmb[li] = 0
                      continue
                    }

                    let isNew: Bool
                    if !checkEmpty {
                      isNew = true
                    } else {
                      let esx = min(width - 1, max(0, sx - emptyShift.dx))
                      let ei3 = (empRow + esx) * 3
                      isNew = emptyTransform.diffExceeded(
                        curR: r, curG: g, curB: b,
                        baseR: Int(eb[ei3]), baseG: Int(eb[ei3 + 1]), baseB: Int(eb[ei3 + 2]),
                        threshold: thr)
                    }
                    rmb[li] = isNew ? 1 : 0
                    if isNew { totalAdded += 1 }
                    if bmb[fi] {
                      changed += 1
                      if isNew {
                        added += 1
                        tileBins[tileRow + sx / tileW] += 1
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
    // Even the largest near-camera dart is ~1% of board pixels (and 3 darts combined ~1.5-4%).
    // Reject > 5.5% board-wide diffs (directional lighting shifts, bumped camera) before detection.
    guard canAnalyzeChange(totalAdded: totalAdded, added: added, changed: changed, mlTips: mlTips) else { return nil }
    let tileThreshold = max(25, (width * height) / 40000)
    var activeTiles = 0
    for c in tileBins where c >= tileThreshold { activeTiles += 1 }
    let canFallthrough = allowFallthrough || changed < maskPixelCount / 20
    return finalizeDetection(
      fullWidth: width, fullHeight: height, roi: roi,
      baseline: baseline, board: h, transform: transform,
      baseShift: baseShift, emptyShift: emptyShift,
      addedOnBoard: added, activeTiles: activeTiles,
      allowFallthrough: canFallthrough, excludePresent: excludePresent,
      corroboration: corroboration)
  }

  private func detectNewDart(
    current: DartFrameBuffer,
    baseline: DartFrameBuffer,
    grid: DartMotionGrid,
    roi: DartPixelRect,
    checkEmptyOverride: Bool? = nil,
    allowFallthrough: Bool = false,
    excludePresent: [Bool]? = nil,
    mlTips: [DartMLTipCandidate]? = nil
  ) -> (DartVisionMarker, DartPixelRect, Bool)? {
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

    let xform = current.colorTransform(from: baseline)
    let emptyXform = tracks.isEmpty ? xform : current.colorTransform(from: empty)
    let thr = diffThreshold
    let checkEmpty = checkEmptyOverride ?? !tracks.isEmpty
    let baseShift = current.estimateShift(from: baseline, grid: grid, lumaShift: xform.lumaShift)
    let emptyShift =
      !checkEmpty
      ? baseShift
      : current.estimateShift(from: empty, grid: grid, lumaShift: emptyXform.lumaShift)

    var corroboration: [DartMLTipCandidate]?
    if let mlTips {
      switch detectLearnedDart(
        tips: mlTips, width: width, height: height, baseline: baseline, transform: xform,
        baseShift: baseShift, emptyShift: emptyShift, present: excludePresent ?? markerPresent,
        fromEmpty: checkEmptyOverride == false, pixel: { x, y in
          let p = (y * width + x) * 3
          return (Int(current.rgb[p]), Int(current.rgb[p + 1]), Int(current.rgb[p + 2]))
        })
      {
      case .found(let result): return result
      case .unsupported(let nearby): corroboration = nearby
      }
    }

    var changed = 0
    var added = 0
    var totalAdded = 0
    var tileBins = [Int](repeating: 0, count: 256)
    let tileW = max(1, (width + 15) / 16)
    let tileH = max(1, (height + 15) / 16)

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
                      let bsy = min(height - 1, max(0, sy - baseShift.dy))
                      let esy = min(height - 1, max(0, sy - emptyShift.dy))
                      let baseRow = bsy * width
                      let empRow = esy * width
                      let tileRow = (sy / tileH) * 16
                      memcpy(rlb + localRow, clb + fullRow, rw)
                      memcpy(rrb + localRow * 3, crb + fullRow * 3, rw * 3)
                      for lx in 0..<rw {
                        let sx = roi.minX + lx
                        let fi = fullRow + lx
                        let fi3 = fi * 3
                        let li = localRow + lx
                        let r = Int(crb[fi3])
                        let g = Int(crb[fi3 + 1])
                        let b = Int(crb[fi3 + 2])
                        let bsx = min(width - 1, max(0, sx - baseShift.dx))
                        let bi3 = (baseRow + bsx) * 3
                        let diffBase = xform.diffExceeded(
                          curR: r, curG: g, curB: b,
                          baseR: Int(bb[bi3]), baseG: Int(bb[bi3 + 1]), baseB: Int(bb[bi3 + 2]),
                          threshold: thr)
                        if !diffBase {
                          rmb[li] = 0
                          continue
                        }
                        let isNew: Bool
                        if !checkEmpty {
                          isNew = true
                        } else {
                          let esx = min(width - 1, max(0, sx - emptyShift.dx))
                          let ei3 = (empRow + esx) * 3
                          isNew = emptyXform.diffExceeded(
                            curR: r, curG: g, curB: b,
                            baseR: Int(eb[ei3]), baseG: Int(eb[ei3 + 1]), baseB: Int(eb[ei3 + 2]),
                            threshold: thr)
                        }
                        rmb[li] = isNew ? 1 : 0
                        if isNew { totalAdded += 1 }
                        if bmb[fi] {
                          changed += 1
                          if isNew {
                            added += 1
                            tileBins[tileRow + sx / tileW] += 1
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
    }

    lastDiffPixels = changed
    // Even the largest near-camera dart is ~1% of board pixels (and 3 darts combined ~1.5-4%).
    // Reject > 5.5% board-wide diffs (directional lighting shifts, bumped camera) before detection.
    guard canAnalyzeChange(totalAdded: totalAdded, added: added, changed: changed, mlTips: mlTips) else { return nil }
    let tileThreshold = max(25, (width * height) / 40000)
    var activeTiles = 0
    for c in tileBins where c >= tileThreshold { activeTiles += 1 }
    let canFallthrough = allowFallthrough || changed < maskPixelCount / 20
    return finalizeDetection(
      fullWidth: width, fullHeight: height, roi: roi,
      baseline: baseline, board: h, transform: xform,
      baseShift: baseShift, emptyShift: emptyShift,
      addedOnBoard: added, activeTiles: activeTiles,
      allowFallthrough: canFallthrough, excludePresent: excludePresent,
      corroboration: corroboration)
  }

  private enum LearnedResult {
    case found((DartVisionMarker, DartPixelRect, Bool))
    /// No scorable tip. Predictions that no dart explains may still back up a traced shaft.
    case unsupported([DartMLTipCandidate])
  }

  /// Scores from the network's tips. Shared by both frame formats and every entry point.
  private func detectLearnedDart(
    tips: [DartMLTipCandidate], width: Int, height: Int,
    baseline: DartFrameBuffer, transform: DartColorTransform,
    baseShift: (dx: Int, dy: Int), emptyShift: (dx: Int, dy: Int), present: [Bool],
    minConfidence: Double = DartTipMatcher.minConfidence, fromEmpty: Bool = false,
    pixel: (Int, Int) -> (Int, Int, Int)
  ) -> LearnedResult {
    guard let board = homography else { return .unsupported([]) }
    lastDetectionTime = frameTime
    lastDetectionMLTips = tips
    lastClassicalDetection = nil
    let matcher = DartTipMatcher(
      width: width, height: height, board: board, boardDiameterPx: boardDiameterPx, threshold: diffThreshold)
    let changed: (Int, Int, Int) -> Bool = { x, y, threshold in
      let bx = min(width - 1, max(0, x - baseShift.dx)), by = min(height - 1, max(0, y - baseShift.dy))
      let p = (by * width + bx) * 3
      let (r, g, b) = pixel(x, y)
      return transform.diffExceeded(
        curR: r, curG: g, curB: b, baseR: Int(baseline.rgb[p]), baseG: Int(baseline.rgb[p + 1]),
        baseB: Int(baseline.rgb[p + 2]), threshold: threshold)
    }
    // Scores belong to the image in which the empty board was calibrated.
    let position: (DartMLTipCandidate) -> (xMm: Double, yMm: Double)? = {
      board.normToBoard(
        normX: $0.normX - Double(emptyShift.dx) / Double(width),
        normY: $0.normY - Double(emptyShift.dy) / Double(height))
    }
    let standing = tracks.indices.filter { $0 < present.count && present[$0] }.map { tracks[$0].marker.hit }
    let tracked = standing.map { (xMm: $0.xMm, yMm: $0.yMm) }
    // While a dart's own tip is visible, a second tip along its shaft is a second dart.
    let hidden = tracks.indices.map { i in
      i < present.count && present[i] && !tips.contains { tip in
        position(tip).map {
          hypot($0.xMm - tracks[i].marker.hit.xMm, $0.yMm - tracks[i].marker.hit.yMm)
            <= DartTipMatcher.sameTipMm
        } ?? false
      }
    }
    let arrivals = arrivals(width: width, height: height, board: board, baseline: baseline,
      transform: transform, baseShift: baseShift, pixel: pixel)
    var found: [DartTipMatcher.Match] = []
    if let arrivals {
      lastDetectionMLTips = tips + arrivals
      found = matcher.newDarts(arrivals: arrivals, tips: tips, tracked: tracked, fromEmpty: fromEmpty,
        minConfidence: minConfidence, position: position)
    }
    // Nothing can hide a first dart, so the tip network alone may report it.
    if arrivals == nil || found.isEmpty && tracks.isEmpty {
      found = matcher.newDarts(
      in: tips, tracked: tracked, position: position, minConfidence: minConfidence,
      ignore: { tip in
        guard !isStaticReferenceMLTip(tip, width: width, height: height), let mm = position(tip) else { return true }
        return matchesStillPresentMarker(
          normX: tip.normX, normY: tip.normY, xMm: mm.xMm, yMm: mm.yMm, present: hidden, emptyShift: emptyShift)
      },
      boardLuma: { x, y in
        let bx = min(width - 1, max(0, x - baseShift.dx)), by = min(height - 1, max(0, y - baseShift.dy))
        let p = (by * width + bx) * 3
        return transform.predictLuma(
          baseR: Int(baseline.rgb[p]), baseG: Int(baseline.rgb[p + 1]), baseB: Int(baseline.rgb[p + 2]))
      }, changed: changed)
    }
    guard let best = found.first else {
      return .unsupported(tips.filter { tip in
        guard !isStaticReferenceMLTip(tip, width: width, height: height), let mm = position(tip) else { return false }
        return !tracked.contains { hypot($0.xMm - mm.xMm, $0.yMm - mm.yMm) <= DartTipMatcher.sameTipMm }
      })
    }

    let tip = best.tip
    let tail = matcher.tail(from: tip, changed: changed)
    let x = tip.normX * Double(width), y = tip.normY * Double(height)
    let pad = max(24, Int(boardDiameterPx * 0.04))
    let bounds = DartPixelRect(
      minX: max(0, Int(min(x, tail.x)) - pad), minY: max(0, Int(min(y, tail.y)) - pad),
      maxX: min(width, Int(max(x, tail.x)) + pad), maxY: min(height, Int(max(y, tail.y)) + pad))
    let margin = DartBoardScorer.wireDistance(x: best.mm.xMm, y: best.mm.yMm)
    let hit = DartBoardScorer.score(
      id: nextDartId, xMm: best.mm.xMm, yMm: best.mm.yMm, normX: tip.normX, normY: tip.normY,
      confidence: min(tip.confidence, 0.3 + margin / 5), diffPixels: best.changedPixels)
    nextDartId += 1
    let marker = DartVisionMarker(
      hit: hit, tipNormX: tip.normX, tipNormY: tip.normY,
      tailNormX: tail.x / Double(width), tailNormY: tail.y / Double(height),
      pose: learnedPose(tip: (x, y), tail: tail, width: width, height: height, pixel: pixel))
    lastDiffPixels = best.changedPixels
    return .found((marker, bounds, found.dropFirst().contains { $0.tip.confidence >= 0.5 }))
  }

  /// Tips the arrival network finds between the last accepted board and now.
  /// Empty when it sees none or the change is far too large for a dart, nil
  /// when it cannot judge.
  private func arrivals(
    width: Int, height: Int, board: DartHomography, baseline: DartFrameBuffer, transform: DartColorTransform,
    baseShift: (dx: Int, dy: Int), pixel: (Int, Int) -> (Int, Int, Int)
  ) -> [DartMLTipCandidate]? {
    guard let arrivalModel, width == maskWidth, height == maskHeight else { return nil }
    let detector = arrivalDetector
      ?? DartArrivalDetector(model: arrivalModel, width: width, height: height, board: board)
    arrivalDetector = detector
    return detector.arrivals(bounds: boardBounds, onBoard: { x, y in boardMask[y * width + x] }, after: pixel,
      before: { x, y in
        let bx = min(width - 1, max(0, x - baseShift.dx)), by = min(height - 1, max(0, y - baseShift.dy))
        let p = (by * width + bx) * 3
        return (transform.predictR(Int(baseline.rgb[p])), transform.predictG(Int(baseline.rgb[p + 1])),
          transform.predictB(Int(baseline.rgb[p + 2])))
      })
  }

  private func learnedPose(
    tip: (x: Double, y: Double), tail: (x: Double, y: Double), width: Int, height: Int,
    pixel: (Int, Int) -> (Int, Int, Int)
  ) -> DartPose? {
    guard let poseModel else { return nil }
    let end = (x: tip.x + (tail.x - tip.x) * 1.4, y: tip.y + (tail.y - tip.y) * 1.4)
    let roi = DartPixelRect(
      minX: max(0, Int(min(tip.x, end.x)) - 24), minY: max(0, Int(min(tip.y, end.y)) - 24),
      maxX: min(width, Int(max(tip.x, end.x)) + 24), maxY: min(height, Int(max(tip.y, end.y)) + 24))
    guard roi.area > 0 else { return nil }
    var rgb = [UInt8]()
    rgb.reserveCapacity(roi.area * 3)
    for y in roi.minY..<roi.maxY {
      for x in roi.minX..<roi.maxX {
        let (r, g, b) = pixel(x, y)
        rgb.append(UInt8(r)); rgb.append(UInt8(g)); rgb.append(UInt8(b))
      }
    }
    return poseModel.predict(
      rgb: rgb, roi: roi, origin: .init(x: tip.x, y: tip.y), end: .init(x: tail.x, y: tail.y))
  }

  private func finalizeDetection(
    fullWidth: Int,
    fullHeight: Int,
    roi: DartPixelRect,
    baseline: DartFrameBuffer,
    board h: DartHomography,
    transform: DartColorTransform,
    baseShift: (dx: Int, dy: Int), emptyShift: (dx: Int, dy: Int),
    addedOnBoard: Int,
    activeTiles: Int,
    allowFallthrough: Bool = false,
    excludePresent: [Bool]? = nil,
    corroboration: [DartMLTipCandidate]? = nil
  ) -> (DartVisionMarker, DartPixelRect, Bool)? {
    // Keep overlays in live image coordinates. Scores belong to the coordinate
    // system in which the empty board and its calibration were captured.
    func scorePosition(normX: Double, normY: Double) -> (xMm: Double, yMm: Double)? {
      h.normToBoard(normX: normX - Double(emptyShift.dx) / Double(fullWidth),
        normY: normY - Double(emptyShift.dy) / Double(fullHeight))
    }
    // A far-edge dart can leave only a few hundred pixels inside the surround.
    // This schedules another scan only. Each new score still needs its own shaft.
    let recheckPixels = max(96, maskPixelCount / 5000)
    let detector = DartTipDetector(
      fullWidth: fullWidth,
      fullHeight: fullHeight,
      roi: roi,
      roiRgb: roiRgbScratch,
      roiLuma: roiLumaScratch,
      baseline: baseline,
      baseShift: baseShift,
      board: h,
      threshold: diffThreshold,
      transform: transform)
    let present = excludePresent ?? markerPresent
    let exclusion: (DartTipDetector.Detection, Double, Double) -> Bool = { [self] det, _, _ in
      guard let mm = scorePosition(normX: det.x, normY: det.y) else { return true }
      let excluded = self.matchesStillPresentMarker(normX: det.x, normY: det.y,
        tail: (det.tailX, det.tailY), xMm: mm.xMm, yMm: mm.yMm,
        present: present, emptyShift: emptyShift)
      if excluded {
        self.lastDetectionReason = "existing_shaft"
        self.lastClassicalDetection = det
      }
      return excluded
    }
    let classicalTip = detector.detect(
      roiMask: roiMaskScratch, allowFallthrough: allowFallthrough, isExcluded: exclusion)
    if let classicalTip { lastClassicalDetection = classicalTip }

    let pose: DartPose? = classicalTip.flatMap { c in
      poseModel?.predict(rgb: roiRgbScratch, roi: roi,
        origin: .init(x: c.x * Double(fullWidth), y: c.y * Double(fullHeight)),
        end: .init(x: c.tailX * Double(fullWidth), y: c.tailY * Double(fullHeight)))
    }

    // Helper: verify spatial concentration so widespread lighting/wire shifts never score a phantom dart.
    // When a shaft segment is provided, measure explained foreground inside an oriented corridor
    // around the shaft rather than an inflated axis-aligned bounding box.
    func passesSpatialConcentration(
      bounds: DartPixelRect,
      shaftSegment: (x0: Double, y0: Double, x1: Double, y1: Double)? = nil
    ) -> (ok: Bool, unexplained: Int) {
      let present = excludePresent ?? markerPresent
      var boxes: [DartPixelRect] = []
      if shaftSegment == nil {
        boxes.append(bounds.expanded(by: 48, padY: 48, maxWidth: fullWidth, maxHeight: fullHeight))
      }
      if excludePresent != nil {
        for i in 0..<min(tracks.count, present.count) where present[i] {
          boxes.append(tracks[i].bounds.expanded(by: 32, padY: 32, maxWidth: fullWidth, maxHeight: fullHeight))
        }
      }
      let corridorRadius = max(48.0, boardDiameterPx * 0.04)
      let explained = foregroundCountInSupport(
        boxes: boxes, shaftSegment: shaftSegment, corridorRadius: corridorRadius,
        roi: roi, onBoardOnly: true)
      let unexplained = max(0, addedOnBoard - explained)
      // Pure classical candidate (e.g. MISS or occluded tip): reject widespread directional
      // shadows / wire shifts spread across dozens of tiles where the candidate explains < 15-25%.
      if activeTiles > 42 && explained * 4 < addedOnBoard {
        return (false, unexplained)
      }
      if activeTiles > 28 && explained * 7 < addedOnBoard {
        return (false, unexplained)
      }
      return (true, unexplained)
    }

    guard let tip = classicalTip,
      let mm = scorePosition(normX: tip.x, normY: tip.y),
      hypot(mm.xMm, mm.yMm) <= DartHomography.maxDetectionRadiusMm
    else { return nil }

    // On recorded webcam sessions a shaft the network does not see at all is
    // almost always a shadow, wire or flight edge (118 of 123 were wrong).
    if let corroboration, !corroboration.contains(where: { seen in
      guard let at = scorePosition(normX: seen.normX, normY: seen.normY) else { return false }
      return hypot(at.xMm - mm.xMm, at.yMm - mm.yMm) <= 12
    }) {
      lastDetectionReason = "unconfirmed_shaft"
      return nil
    }

    let spatial = passesSpatialConcentration(
      bounds: tip.bounds,
      shaftSegment: (
        tip.x * Double(fullWidth), tip.y * Double(fullHeight),
        tip.tailX * Double(fullWidth), tip.tailY * Double(fullHeight)
      ))
    guard spatial.ok else { return nil }

    let margin = DartBoardScorer.wireDistance(x: mm.xMm, y: mm.yMm)
    let quality = min(tip.quality, 0.3 + margin / 5)
    let hit = DartBoardScorer.score(
      id: nextDartId, xMm: mm.xMm, yMm: mm.yMm,
      normX: tip.x, normY: tip.y,
      confidence: quality, diffPixels: tip.pixels)
    nextDartId += 1
    let marker = DartVisionMarker(
      hit: hit, tipNormX: tip.x, tipNormY: tip.y,
      tailNormX: tip.tailX, tailNormY: tip.tailY, pose: pose)
    let hasMore = spatial.unexplained >= recheckPixels
    return (marker, tip.bounds, hasMore)
  }

  private func isStaticReferenceMLTip(_ cand: DartMLTipCandidate, width: Int, height: Int) -> Bool {
    guard !referenceMLTips.isEmpty else { return false }
    let tolPx = max(20.0, boardDiameterPx * 0.018)
    for ref in referenceMLTips {
      let dx = (cand.normX - ref.normX) * Double(width)
      let dy = (cand.normY - ref.normY) * Double(height)
      if hypot(dx, dy) <= tolPx && cand.confidence < ref.confidence + 0.20 {
        return true
      }
    }
    return false
  }

  private func foregroundCountInSupport(
    boxes: [DartPixelRect],
    shaftSegment: (x0: Double, y0: Double, x1: Double, y1: Double)?,
    corridorRadius: Double,
    roi: DartPixelRect,
    onBoardOnly: Bool
  ) -> Int {
    guard !boxes.isEmpty || shaftSegment != nil else { return 0 }
    let rw = roi.width
    var minX = roi.maxX
    var minY = roi.maxY
    var maxX = roi.minX
    var maxY = roi.minY
    for b in boxes {
      minX = min(minX, max(roi.minX, b.minX))
      minY = min(minY, max(roi.minY, b.minY))
      maxX = max(maxX, min(roi.maxX, b.maxX))
      maxY = max(maxY, min(roi.maxY, b.maxY))
    }
    let pad = Int(ceil(corridorRadius))
    if let seg = shaftSegment {
      minX = min(minX, max(roi.minX, Int(floor(min(seg.x0, seg.x1))) - pad))
      minY = min(minY, max(roi.minY, Int(floor(min(seg.y0, seg.y1))) - pad))
      maxX = max(maxX, min(roi.maxX, Int(ceil(max(seg.x0, seg.x1))) + pad + 1))
      maxY = max(maxY, min(roi.maxY, Int(ceil(max(seg.y0, seg.y1))) + pad + 1))
    }
    guard minX < maxX, minY < maxY else { return 0 }

    let segDx: Double
    let segDy: Double
    let segLenSq: Double
    let radSq = corridorRadius * corridorRadius
    if let seg = shaftSegment {
      segDx = seg.x1 - seg.x0
      segDy = seg.y1 - seg.y0
      segLenSq = segDx * segDx + segDy * segDy
    } else {
      segDx = 0
      segDy = 0
      segLenSq = 0
    }

    var count = 0
    roiMaskScratch.withUnsafeBufferPointer { ptr in
      boardMask.withUnsafeBufferPointer { bmPtr in
        guard let base = ptr.baseAddress, let bm = bmPtr.baseAddress else { return }
        for y in minY..<maxY {
          let localRow = (y - roi.minY) * rw
          let fullRow = y * maskWidth
          let fy = Double(y) + 0.5
          for x in minX..<maxX {
            if base[localRow + (x - roi.minX)] == 0 { continue }
            if onBoardOnly && !bm[fullRow + x] { continue }
            var inside = false
            if let seg = shaftSegment {
              let fx = Double(x) + 0.5
              let px = fx - seg.x0
              let py = fy - seg.y0
              let t = segLenSq > 1e-6 ? max(0.0, min(1.0, (px * segDx + py * segDy) / segLenSq)) : 0.0
              let dx = px - t * segDx
              let dy = py - t * segDy
              if dx * dx + dy * dy <= radSq {
                inside = true
              }
            }
            if !inside {
              for b in boxes {
                if x >= b.minX && x < b.maxX && y >= b.minY && y < b.maxY {
                  inside = true
                  break
                }
              }
            }
            if inside { count += 1 }
          }
        }
      }
    }
    return count
  }
}
