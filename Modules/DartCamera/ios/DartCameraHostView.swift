internal import AVFoundation
internal import CoreMedia
internal import CoreVideo
internal import Foundation
internal import NitroModules
internal import UIKit

internal final class DartCameraHostView: UIView, AVCaptureVideoDataOutputSampleBufferDelegate {
  override class var layerClass: AnyClass {
    AVCaptureVideoPreviewLayer.self
  }

  private let session = AVCaptureSession()
  private var previewLayer: AVCaptureVideoPreviewLayer {
    layer as! AVCaptureVideoPreviewLayer
  }
  private let overlayLayer = DartBoardOverlayLayer()
  private let sessionQueue = DispatchQueue(label: "com.nitrodarts.camera.session")
  private let videoQueue = DispatchQueue(label: "com.nitrodarts.camera.vision")
  private let engine = DartVisionEngine()
  private var brioPose: DartPoseModel?
  private func selectPoseModel() {
    engine.poseModel = videoCameraState.deviceName.localizedCaseInsensitiveContains("brio") ? brioPose : nil
  }

  private struct CameraStateSnapshot: Sendable {
    let deviceId: String
    let deviceName: String
    let isExternal: Bool
    let isExposureLocked: Bool
    let isFocusLocked: Bool
  }

  // Owned by sessionQueue
  private var currentDevice: AVCaptureDevice?
  private var currentInput: AVCaptureDeviceInput?
  private var videoOutput: AVCaptureVideoDataOutput?
  private var sessionLockIntent: Bool = true
  private var sessionWarmupUntil: TimeInterval = 0
  private var sessionExposureLocked = false
  private var sessionFocusLocked = false
  private var pendingControlLockWorkItem: DispatchWorkItem?

  // Owned by videoQueue (published via immutable snapshot from sessionQueue)
  private var videoCameraState = CameraStateSnapshot(
    deviceId: "",
    deviceName: "No Camera",
    isExternal: false,
    isExposureLocked: false,
    isFocusLocked: false
  )

  private var connectObserver: NSObjectProtocol?
  private var disconnectObserver: NSObjectProtocol?
  private var orientationObserver: NSObjectProtocol?
  private var rotationCoordinatorStorage: AnyObject?
  private var previewRotationObservation: NSKeyValueObservation?
  private var overlayResyncWorkItem: DispatchWorkItem?
  private var cachedHomography: DartHomography?
  private var overlayFrameSize = CGSize.zero
  private var cachedMarkers: [DartVisionMarker] = []

  private var frameCountWindow = 0
  private var fpsWindowStart: TimeInterval = 0
  private var measuredFps: Double = 0
  private var lastStatsEmitTime: TimeInterval = 0
  // Owned by videoQueue, alongside the detector and recording callbacks.
  private var trainingEnabled = false
  private var trainingVisible = false
  private var trainingRunning = true
  private var trainingActive = true
  private var trainingRecorder: DartSessionRecorder?
  private var lastTrainingState = ""
  private var lastTrainingHeartbeat: Double = 0
  private var trainingSourceTime: Double = 0
  private var trainingCameraDrops = 0
  private var recordingObservers: [NSObjectProtocol] = []
  private var currentResolutionW: Int = 0
  private var currentResolutionH: Int = 0

  var preferredDeviceId: String = "" {
    didSet {
      guard preferredDeviceId != oldValue else { return }
      reconfigureCamera()
    }
  }

  var wantsRunning: Bool = true {
    didSet {
      guard wantsRunning != oldValue else { return }
      let running = wantsRunning
      videoQueue.async { [weak self] in
        guard let self else { return }
        self.trainingRunning = running
        if !running { self.stopTrainingVideo(reason: "camera_stopped") }
      }
      updateSessionRunningState()
    }
  }

  var showOverlay: Bool = true {
    didSet { redrawOverlaySynchronously() }
  }

  var lockCameraControls: Bool = true {
    didSet {
      guard lockCameraControls != oldValue else { return }
      applyCurrentControlLock()
    }
  }

  private lazy var trainingStore = DartTrainingStore(
    root: URL.documentsDirectory.appendingPathComponent("Training")
  ) { [weak self] message in
    DispatchQueue.main.async { [weak self] in self?.onCameraError?.callAndForget(message) }
  }

  var collectTrainingData = false {
    didSet {
      guard collectTrainingData != oldValue else { return }
      let enabled = collectTrainingData
      videoQueue.async { [weak self] in
        guard let self else { return }
        self.trainingEnabled = enabled
        if enabled {
          self.lastTrainingState = ""
          self.lastTrainingHeartbeat = 0
          self.trainingCameraDrops = 0
          self.beginTrainingSession()
          self.engine.onTrainingExample = { [weak self] example in
            guard let self else { return }
            let camera = self.videoCameraState
            self.trainingStore.capture(example, camera: camera.deviceName, settings: [
              "fps": self.measuredFps, "exposureLocked": camera.isExposureLocked ? 1 : 0,
              "focusLocked": camera.isFocusLocked ? 1 : 0, "sourceTime": self.trainingSourceTime
            ], encode: DartPhotoExporter.trainingPNG)
          }
          self.engine.onTrainingDiagnostic = { [weak self] diagnostic in
            guard let self else { return }
            self.trainingStore.capture(diagnostic, camera: self.videoCameraState.deviceName,
              encode: DartPhotoExporter.trainingPNG)
          }
          self.engine.onTrainingReference = { [weak self] frame, anchors in
            self?.trainingStore.captureReference(frame, anchors: anchors, encode: DartPhotoExporter.trainingPNG)
          }
          if let reference = self.engine.emptyReference, let board = self.engine.homography {
            self.trainingStore.captureReference(reference, anchors: board.anchorPoints,
              encode: DartPhotoExporter.trainingPNG)
          }
        } else {
          self.stopTrainingVideo(reason: "collection_disabled")
          self.trainingStore.recordEvent("collection_stopped")
          self.trainingStore.flush()
          self.engine.onTrainingExample = nil
          self.engine.onTrainingDiagnostic = nil
          self.engine.onTrainingReference = nil
        }
      }
    }
  }

  func recordCorrection(dartId: Double, label: String) {
    videoQueue.async { [weak self] in
      guard let self, self.engine.onTrainingExample != nil else { return }
      self.trainingStore.correct(id: dartId, label: label)
    }
  }

  func recordTrainingEvent(event: String, payload: String) {
    let bytes = payload.utf8.count
    guard bytes <= 2 * 1024 * 1024 else {
      videoQueue.async { [weak self] in
        guard let self, self.trainingEnabled else { return }
        self.trainingStore.recordEvent("app_event_skipped", fields: ["name": event,
          "reason": "payload_too_large", "bytes": bytes])
      }
      return
    }
    videoQueue.async { [weak self] in
      guard let self, self.trainingEnabled,
        let data = payload.data(using: .utf8),
        let value = try? JSONSerialization.jsonObject(with: data) else { return }
      self.trainingStore.recordEvent("app_event", fields: ["name": event, "payload": value,
        "sourceTime": self.trainingSourceTime])
    }
  }

  private func beginTrainingSession() {
    #if SWIFT_PACKAGE
    let bundle = Bundle.module
    #else
    let bundle = Bundle.main
    #endif
    let resources = [bundle.url(forResource: "BrioPose", withExtension: "json"),
      bundle.url(forResource: "DartTipDetector", withExtension: "mlmodelc"),
      bundle.url(forResource: "DartNumbers", withExtension: "bin"),
      bundle.url(forResource: "DartArrival", withExtension: "bin")].compactMap { $0 }
    trainingStore.begin(metadata: [
      "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
      "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
      "system": ProcessInfo.processInfo.operatingSystemVersionString,
      "cameraId": videoCameraState.deviceId, "cameraName": videoCameraState.deviceName,
      "videoSegmentSeconds": 60, "models": resources.map(\.lastPathComponent)
    ], resources: resources)
  }

  private func startTrainingVideoIfNeeded() {
    guard trainingEnabled, trainingVisible, trainingRunning, trainingActive, trainingRecorder == nil else { return }
    trainingRecorder = DartSessionRecorder(store: trainingStore) { [weak self] message in
      DispatchQueue.main.async { [weak self] in self?.onCameraError?.callAndForget(message) }
    }
  }

  private func stopTrainingVideo(reason: String) {
    trainingRecorder?.stop(reason: reason)
    trainingRecorder = nil
  }

  private func recordTrainingState(at time: Double, force: Bool = false) {
    guard trainingEnabled else { return }
    let visible = Set(engine.visibleMarkers.map { $0.hit.id })
    let state = engine.detectorState + ":" + videoCameraState.deviceId
      + ":" + engine.lastDetectionReason + ":\(engine.lastDetectionTime)"
      + ":" + engine.markers.map { "\($0.hit.id)=\(visible.contains($0.hit.id))" }.joined(separator: ",")
    guard force || state != lastTrainingState || time - lastTrainingHeartbeat >= 1 else { return }
    lastTrainingState = state
    lastTrainingHeartbeat = time
    trainingStore.recordEvent("vision", fields: ["captureHostTime": time,
      "sourceTime": trainingSourceTime, "state": engine.detectorState,
      "motion": engine.lastMotionScore, "diffPixels": engine.lastDiffPixels,
      "autoDetect": engine.autoDetectEnabled, "autoRealign": engine.autoRealignEnabled,
      "motionThreshold": engine.motionThreshold, "diffThreshold": engine.diffThreshold,
      "cameraId": videoCameraState.deviceId, "cameraName": videoCameraState.deviceName,
      "width": currentResolutionW, "height": currentResolutionH, "fps": measuredFps,
      "exposureLocked": videoCameraState.isExposureLocked, "focusLocked": videoCameraState.isFocusLocked,
      "cameraDroppedFrames": trainingCameraDrops, "mlReady": engine.mlTipDetector?.isReady ?? false,
      "poseEnabled": engine.poseModel != nil,
      "lastDetectionReason": engine.lastDetectionReason, "lastDetectionHostTime": engine.lastDetectionTime,
      "lastMLTips": engine.lastDetectionMLTips.map { [$0.normX, $0.normY, $0.confidence] },
      "lastClassicalTip": engine.lastClassicalDetection.map { [$0.x, $0.y, $0.tailX, $0.tailY, $0.quality] } ?? [],
      "anchors": engine.homography?.anchorPoints.map { [$0.normX, $0.normY] } ?? [],
      "tracks": engine.markers.map { marker -> [String: Any] in
        ["id": marker.hit.id, "prediction": marker.hit.label, "confidence": marker.hit.confidence,
         "visible": visible.contains(marker.hit.id), "tipNorm": [marker.tipNormX, marker.tipNormY],
         "tailNorm": [marker.tailNormX, marker.tailNormY]]
      }])
  }

  var autoDetectEnabled: Bool = true {
    didSet {
      let enabled = autoDetectEnabled
      videoQueue.async { [weak self] in
        self?.engine.autoDetectEnabled = enabled
      }
    }
  }

  var autoRealignEnabled: Bool = true {
    didSet {
      let enabled = autoRealignEnabled
      videoQueue.async { [weak self] in
        self?.engine.autoRealignEnabled = enabled
      }
    }
  }

  var motionThreshold: Double = 0.015 {
    didSet {
      let value = motionThreshold
      videoQueue.async { [weak self] in
        self?.engine.motionThreshold = value
      }
    }
  }

  var diffThreshold: Double = 28.0 {
    didSet {
      let value = max(8, min(120, Int(round(diffThreshold))))
      videoQueue.async { [weak self] in
        self?.engine.diffThreshold = value
      }
    }
  }

  var onDartDetected: (any Callback<(DartHitEvent), Void>)?
  var onBoardCleared: (any Callback<(), Void>)?
  var onCalibrationUpdated: (any Callback<([CalibrationPoint], Double), Void>)?
  var onTapPoint: (any Callback<(Double, Double), Void>)?
  var onDebugStats: (any Callback<(CameraDebugStats), Void>)?
  var onCameraError: (any Callback<(String), Void>)?

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    clipsToBounds = true

    previewLayer.session = session
    previewLayer.videoGravity = .resizeAspect
    layer.addSublayer(overlayLayer)

    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    addGestureRecognizer(tap)

    observeCameraHotplug()
    for (name, active) in [(UIApplication.willResignActiveNotification, false),
                           (UIApplication.didBecomeActiveNotification, true)] {
      recordingObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in
        self?.videoQueue.async { [weak self] in
          guard let self else { return }
          self.trainingActive = active
          if !active { self.stopTrainingVideo(reason: "app_inactive") }
        }
      })
    }

    // Load and compile CoreML model off the main thread (~800ms cold on device),
    // then publish to videoQueue where DartVisionEngine runs.
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let detector = DartCoreMLTipDetector()
      #if SWIFT_PACKAGE
      let bundle = Bundle.module
      #else
      let bundle = Bundle.main
      #endif
      let pose = bundle.url(forResource: "BrioPose", withExtension: "json").flatMap(DartPoseModel.load)
      let arrival = bundle.url(forResource: "DartArrival", withExtension: "bin").flatMap(DartArrivalModel.load)
      let numbers = bundle.url(forResource: "DartNumbers", withExtension: "bin").flatMap(DartNumberRing.load)
      self?.videoQueue.async { [weak self] in
        self?.brioPose = pose
        self?.engine.arrivalModel = arrival
        self?.engine.numberRing = numbers
        self?.selectPoseModel()
        if detector.isReady { self?.engine.mlTipDetector = detector }
      }
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
    trainingRecorder?.stop(reason: "camera_disposed")
    for observer in recordingObservers { NotificationCenter.default.removeObserver(observer) }
    previewRotationObservation?.invalidate()
    overlayResyncWorkItem?.cancel()
    pendingControlLockWorkItem?.cancel()
    if let connectObserver {
      NotificationCenter.default.removeObserver(connectObserver)
    }
    if let disconnectObserver {
      NotificationCenter.default.removeObserver(disconnectObserver)
    }
    if let orientationObserver {
      NotificationCenter.default.removeObserver(orientationObserver)
    }
    let capSession = session
    sessionQueue.async {
      if capSession.isRunning {
        capSession.stopRunning()
      }
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    overlayLayer.frame = bounds
    CATransaction.commit()

    if #unavailable(iOS 17.0) {
      updateLegacyPreviewOrientation()
    }
    redrawOverlaySynchronously()
    scheduleOverlayResync()
  }

  override func didMoveToWindow() {
    super.didMoveToWindow()
    let visible = window != nil
    videoQueue.async { [weak self] in
      guard let self else { return }
      self.trainingVisible = visible
      if !visible { self.stopTrainingVideo(reason: "camera_detached") }
    }
    if window != nil {
      reconfigureCamera()
    } else {
      sessionQueue.async { [weak self] in
        guard let self else { return }
        if self.session.isRunning {
          self.session.stopRunning()
        }
      }
    }
  }

  // MARK: - Public controls from HybridDartCameraView

  func setCalibrationPoints(_ points: [CalibrationPoint]) -> Bool {
    var ok = false
    videoQueue.sync {
      ok = engine.setCalibrationPoints(points)
      recordTrainingState(at: CACurrentMediaTime(), force: true)
    }
    refreshOverlayOnMain()
    return ok
  }

  func getCalibrationPoints() -> [CalibrationPoint] {
    var pts: [CalibrationPoint] = []
    videoQueue.sync {
      pts = engine.homography?.anchorPoints ?? []
    }
    return pts
  }

  func autoCalibrateBoard(completion: @escaping (AutoCalibration) -> Void) {
    videoQueue.async { [weak self] in
      guard let self else {
        completion(AutoCalibration(points: [], foundTwenty: false))
        return
      }
      let found = self.engine.autoCalibrateFromLatestFrame() ?? ([], false)
      self.recordTrainingState(at: CACurrentMediaTime(), force: true)
      self.refreshOverlayOnMain()
      completion(AutoCalibration(points: found.points, foundTwenty: found.foundTwenty))
    }
  }

  func locateBoard(completion: @escaping (AutoCalibration) -> Void) {
    videoQueue.async { [weak self] in
      let found = self?.engine.locateBoard()
      completion(AutoCalibration(
        points: found?.board.anchorPoints ?? [], foundTwenty: found?.foundTwenty ?? false))
    }
  }

  func clearCalibration() {
    videoQueue.async { [weak self] in
      self?.engine.clearCalibration()
      self?.recordTrainingState(at: CACurrentMediaTime(), force: true)
      self?.refreshOverlayOnMain()
    }
  }

  func captureReference(completion: @escaping (Bool) -> Void) {
    videoQueue.async { [weak self] in
      guard let self else {
        completion(false)
        return
      }
      self.engine.beginReferenceCapture { [weak self] ok in
        self?.refreshOverlayOnMain()
        completion(ok)
      }
    }
  }

  func detectNow(completion: @escaping (Bool) -> Void) {
    videoQueue.async { [weak self] in
      guard let self else {
        completion(false)
        return
      }
      if let marker = self.engine.detectNow() {
        self.refreshOverlayOnMain()
        DispatchQueue.main.async { [weak self] in
          self?.onDartDetected?.callAndForget(marker.hit)
        }
        completion(true)
      } else {
        completion(false)
      }
    }
  }

  func resetVisit() {
    videoQueue.async { [weak self] in
      self?.engine.resetVisit()
      self?.recordTrainingState(at: CACurrentMediaTime(), force: true)
      self?.refreshOverlayOnMain()
    }
  }

  func scoreNormalizedPoint(normX: Double, normY: Double) -> DartHitEvent {
    var hit: DartHitEvent?
    videoQueue.sync {
      hit = engine.scoreNormalizedPoint(normX: normX, normY: normY)
    }
    return hit ?? DartBoardScorer.score(
      id: 0, xMm: 0, yMm: 0, normX: normX, normY: normY, confidence: 0, diffPixels: 0
    )
  }

  func saveVisitPhoto(
    caption: String,
    metadataJson: String,
    completion: @escaping (Bool) -> Void
  ) {
    videoQueue.async { [weak self] in
      guard let self else {
        completion(false)
        return
      }
      let snapshot: DartFrameBuffer?
      if metadataJson.contains("\"debug_live\"") {
        snapshot = self.engine.currentFrameForPhotoExport()
      } else if metadataJson.contains("\"debug_empty\"") {
        snapshot = self.engine.emptyReferenceForPhotoExport()
      } else {
        snapshot = self.engine.snapshotForPhotoExport()
      }
      guard let frame = snapshot else {
        completion(false)
        return
      }
      DispatchQueue.global(qos: .userInitiated).async {
        DartPhotoExporter.saveVisitPhoto(
          frame: frame,
          caption: caption,
          metadataJson: metadataJson,
          completion: completion
        )
      }
    }
  }

  // MARK: - Tap handling

  @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
    let layerPt = recognizer.location(in: self)
    let devicePt = previewLayer.captureDevicePointConverted(fromLayerPoint: layerPt)
    guard devicePt.x >= 0, devicePt.x <= 1, devicePt.y >= 0, devicePt.y <= 1 else { return }
    onTapPoint?.callAndForget((Double(devicePt.x), Double(devicePt.y)))
  }

  // MARK: - Camera lifecycle

  private func observeCameraHotplug() {
    connectObserver = NotificationCenter.default.addObserver(
      forName: AVCaptureDevice.wasConnectedNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.reconfigureCamera()
    }

    disconnectObserver = NotificationCenter.default.addObserver(
      forName: AVCaptureDevice.wasDisconnectedNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      self?.reconfigureCamera()
    }

    orientationObserver = NotificationCenter.default.addObserver(
      forName: UIDevice.orientationDidChangeNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      guard let self else { return }
      if #unavailable(iOS 17.0) {
        self.updateLegacyPreviewOrientation()
      }
      self.scheduleOverlayResync()
    }
  }

  private func reconfigureCamera() {
    let targetId = preferredDeviceId
    let shouldRun = wantsRunning
    let shouldLock = lockCameraControls

    sessionQueue.async { [weak self] in
      guard let self else { return }
      guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
        DispatchQueue.main.async { [weak self] in
          self?.onCameraError?.callAndForget("Camera permission not granted yet.")
        }
        return
      }
      guard let device = CameraDeviceDiscovery.selectDevice(preferredId: targetId) else {
        DispatchQueue.main.async { [weak self] in
          self?.onCameraError?.callAndForget("No camera found. Plug in your USB-C webcam or allow camera access.")
        }
        return
      }

      let cameraChanged = self.currentDevice?.uniqueID != device.uniqueID
      self.session.beginConfiguration()
      if self.session.canSetSessionPreset(.hd1920x1080) {
        self.session.sessionPreset = .hd1920x1080
      } else if self.session.canSetSessionPreset(.high) {
        self.session.sessionPreset = .high
      }

      if let existing = self.currentInput {
        self.session.removeInput(existing)
        self.currentInput = nil
      }

      do {
        let input = try AVCaptureDeviceInput(device: device)
        if self.session.canAddInput(input) {
          self.session.addInput(input)
          self.currentInput = input
          self.currentDevice = device
        }
      } catch {
        self.session.commitConfiguration()
        DispatchQueue.main.async { [weak self] in
          self?.onCameraError?.callAndForget("Failed to open \(device.localizedName): \(error.localizedDescription)")
        }
        return
      }

      if self.videoOutput == nil {
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: self.videoQueue)
        if self.session.canAddOutput(output) {
          self.session.addOutput(output)
          self.videoOutput = output
        }
      }

      if cameraChanged {
        self.videoQueue.async { [weak self] in
          self?.engine.resetCamera()
          self?.refreshOverlayOnMain()
        }
      }
      self.session.commitConfiguration()

      // Always let auto-exposure/focus/WB meter AFTER starting the session.
      // Locking before startRunning() freezes USB-C and iPad cameras at pitch-dark initial exposure.
      self.sessionLockIntent = shouldLock
      self.pendingControlLockWorkItem?.cancel()
      self.pendingControlLockWorkItem = nil
      _ = CameraDeviceDiscovery.applyControlLock(device: device, locked: false)
      self.sessionExposureLocked = false
      self.sessionFocusLocked = false

      if shouldRun && !self.session.isRunning {
        self.session.startRunning()
        self.sessionWarmupUntil = CACurrentMediaTime() + 1.5
      } else if !shouldRun && self.session.isRunning {
        self.session.stopRunning()
      }

      self.publishCameraStateOnSessionQueue()
      if shouldRun && self.sessionLockIntent {
        self.scheduleControlLockAfterWarmup(for: device, attempt: 0)
      }

      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        if #available(iOS 17.0, *) {
          self.setupRotationCoordinator(for: device)
        } else {
          self.updateLegacyPreviewOrientation()
        }
        self.refreshOverlayOnMain()
        self.scheduleOverlayResync()
      }
    }
  }

  private func updateSessionRunningState() {
    let shouldRun = wantsRunning
    let shouldLock = lockCameraControls
    sessionQueue.async { [weak self] in
      guard let self else { return }
      self.sessionLockIntent = shouldLock
      if shouldRun && !self.session.isRunning {
        self.pendingControlLockWorkItem?.cancel()
        self.pendingControlLockWorkItem = nil
        if let device = self.currentDevice {
          _ = CameraDeviceDiscovery.applyControlLock(device: device, locked: false)
          self.sessionExposureLocked = false
          self.sessionFocusLocked = false
        }
        self.session.startRunning()
        self.sessionWarmupUntil = CACurrentMediaTime() + 1.5
        self.publishCameraStateOnSessionQueue()
        if let device = self.currentDevice, self.sessionLockIntent {
          self.scheduleControlLockAfterWarmup(for: device, attempt: 0)
        }
      } else if !shouldRun && self.session.isRunning {
        self.pendingControlLockWorkItem?.cancel()
        self.pendingControlLockWorkItem = nil
        self.session.stopRunning()
        self.publishCameraStateOnSessionQueue()
      }
    }
  }

  private func applyCurrentControlLock() {
    let shouldLock = lockCameraControls
    sessionQueue.async { [weak self] in
      guard let self, let device = self.currentDevice else { return }
      self.sessionLockIntent = shouldLock
      self.pendingControlLockWorkItem?.cancel()
      self.pendingControlLockWorkItem = nil
      if shouldLock && self.session.isRunning && CACurrentMediaTime() < self.sessionWarmupUntil {
        self.scheduleControlLockAfterWarmup(for: device, attempt: 0)
        return
      }
      let lockState = CameraDeviceDiscovery.applyControlLock(device: device, locked: shouldLock)
      self.sessionExposureLocked = lockState.exposureLocked
      self.sessionFocusLocked = lockState.focusLocked
      self.publishCameraStateOnSessionQueue()
    }
  }

  private func publishCameraStateOnSessionQueue() {
    let dev = currentDevice
    let snapshot = CameraStateSnapshot(
      deviceId: dev?.uniqueID ?? "",
      deviceName: dev?.localizedName ?? "No Camera",
      isExternal: dev.map { CameraDeviceDiscovery.isExternalDevice($0) } ?? false,
      isExposureLocked: sessionExposureLocked,
      isFocusLocked: sessionFocusLocked
    )
    videoQueue.async { [weak self] in
      self?.videoCameraState = snapshot
      self?.selectPoseModel()
    }
  }

  /// Waits for auto-exposure, focus, and white balance to converge after session startup
  /// before locking camera controls, preventing dark/underexposed captures.
  private func scheduleControlLockAfterWarmup(for device: AVCaptureDevice, attempt: Int) {
    pendingControlLockWorkItem?.cancel()
    let remainingWarmup = max(0.0, sessionWarmupUntil - CACurrentMediaTime())
    let delay: TimeInterval = attempt == 0 ? max(0.35, remainingWarmup) : 0.35
    let item = DispatchWorkItem { [weak self] in
      guard let self, self.currentDevice?.uniqueID == device.uniqueID else { return }
      guard self.session.isRunning, self.sessionLockIntent else { return }
      let stillAdjusting =
        device.isAdjustingExposure
        || device.isAdjustingFocus
        || device.isAdjustingWhiteBalance
      if stillAdjusting && attempt < 6 {
        self.scheduleControlLockAfterWarmup(for: device, attempt: attempt + 1)
        return
      }
      let lockState = CameraDeviceDiscovery.applyControlLock(device: device, locked: true)
      self.sessionExposureLocked = lockState.exposureLocked
      self.sessionFocusLocked = lockState.focusLocked
      self.publishCameraStateOnSessionQueue()
    }
    pendingControlLockWorkItem = item
    sessionQueue.asyncAfter(deadline: .now() + delay, execute: item)
  }

  @available(iOS 17.0, *)
  private func setupRotationCoordinator(for device: AVCaptureDevice) {
    previewRotationObservation?.invalidate()
    previewRotationObservation = nil

    let coordinator = AVCaptureDevice.RotationCoordinator(
      device: device,
      previewLayer: previewLayer
    )
    rotationCoordinatorStorage = coordinator
    applyPreviewRotationAngle(coordinator.videoRotationAngleForHorizonLevelPreview)

    previewRotationObservation = coordinator.observe(
      \.videoRotationAngleForHorizonLevelPreview,
      options: [.new]
    ) { [weak self] _, change in
      guard let angle = change.newValue else { return }
      DispatchQueue.main.async { [weak self] in
        self?.applyPreviewRotationAngle(angle)
      }
    }
  }

  @available(iOS 17.0, *)
  private func applyPreviewRotationAngle(_ angle: CGFloat) {
    if let connection = previewLayer.connection,
      connection.isVideoRotationAngleSupported(angle),
      connection.videoRotationAngle != angle
    {
      connection.videoRotationAngle = angle
    }
    redrawOverlaySynchronously()
    scheduleOverlayResync()
  }

  private func updateLegacyPreviewOrientation() {
    guard let connection = previewLayer.connection, connection.isVideoOrientationSupported else {
      return
    }
    switch window?.windowScene?.interfaceOrientation {
    case .landscapeLeft:
      connection.videoOrientation = .landscapeLeft
    case .landscapeRight:
      connection.videoOrientation = .landscapeRight
    case .portraitUpsideDown:
      connection.videoOrientation = .portraitUpsideDown
    default:
      connection.videoOrientation = .portrait
    }
  }

  private func redrawOverlaySynchronously() {
    guard bounds.width > 0, bounds.height > 0 else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    overlayLayer.frame = bounds
    previewLayer.layoutIfNeeded()
    overlayLayer.update(
      previewLayer: previewLayer,
      homography: cachedHomography,
      markers: cachedMarkers,
      frameSize: overlayFrameSize,
      visible: showOverlay
    )
    CATransaction.commit()
  }

  /// Re-syncs the overlay on the next runloop turn and after UIKit's rotation
  /// animation completes so `previewLayer.layerPointConverted` reflects the
  /// settled video rect and rotation angle.
  private func scheduleOverlayResync() {
    overlayResyncWorkItem?.cancel()
    DispatchQueue.main.async { [weak self] in
      self?.redrawOverlaySynchronously()
    }
    let settled = DispatchWorkItem { [weak self] in
      self?.redrawOverlaySynchronously()
    }
    overlayResyncWorkItem = settled
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: settled)
  }

  private func refreshOverlayOnMain() {
    videoQueue.async { [weak self] in
      guard let self else { return }
      let homography = self.engine.homography
      let markers = self.engine.visibleMarkers
      let size = CGSize(width: self.currentResolutionW, height: self.currentResolutionH)
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.cachedHomography = homography
        self.overlayFrameSize = size
        self.cachedMarkers = markers
        self.redrawOverlaySynchronously()
      }
    }
  }

  // MARK: - AVCaptureVideoDataOutputSampleBufferDelegate

  func captureOutput(
    _ output: AVCaptureOutput,
    didOutput sampleBuffer: CMSampleBuffer,
    from connection: AVCaptureConnection
  ) {
    guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    let prevW = currentResolutionW
    let prevH = currentResolutionH
    currentResolutionW = CVPixelBufferGetWidth(pixelBuffer)
    currentResolutionH = CVPixelBufferGetHeight(pixelBuffer)
    if prevW != currentResolutionW || prevH != currentResolutionH {
      DispatchQueue.main.async { [weak self] in
        self?.scheduleOverlayResync()
      }
    }

    let now = CACurrentMediaTime()
    let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer).seconds
    trainingSourceTime = pts.isFinite ? pts : 0
    startTrainingVideoIfNeeded()
    trainingRecorder?.append(sampleBuffer, hostTime: now, camera: videoCameraState.deviceId)
    if fpsWindowStart == 0 {
      fpsWindowStart = now
    }
    frameCountWindow += 1
    if now - fpsWindowStart >= 0.5 {
      measuredFps = Double(frameCountWindow) / (now - fpsWindowStart)
      frameCountWindow = 0
      fpsWindowStart = now
    }

    guard let frame = DartCameraFrame(pixelBuffer) else { return }
    let wasCalibrated = engine.homography != nil
    let visibleBefore = engine.visibleCount
    let result = engine.processFrame(frame, timestamp: now)
    recordTrainingState(at: now)
    if wasCalibrated && engine.homography == nil { refreshOverlayOnMain() }

    if let realigned = engine.consumeRealignEvent() {
      recordTrainingState(at: now, force: true)
      refreshOverlayOnMain()
      DispatchQueue.main.async { [weak self] in
        self?.onCalibrationUpdated?.callAndForget((realigned.points, realigned.driftPx))
      }
    }

    if let detected = result.detected {
      refreshOverlayOnMain()
      DispatchQueue.main.async { [weak self] in
        self?.onDartDetected?.callAndForget(detected.hit)
      }
    } else if result.boardCleared || visibleBefore != engine.visibleCount {
      refreshOverlayOnMain()
      // Partial pulls and manually advanced visits only change the overlay.
    }
    if result.boardCleared {
      if trainingEnabled { trainingStore.recordEvent("board_cleared", fields: ["sourceTime": trainingSourceTime]) }
      DispatchQueue.main.async { [weak self] in
        self?.onBoardCleared?.callAndForget(())
      }
    }

    if now - lastStatsEmitTime >= 0.2 {
      lastStatsEmitTime = now
      let cam = videoCameraState
      let stats = CameraDebugStats(
        fps: measuredFps,
        motionScore: engine.lastMotionScore,
        diffPixels: Double(engine.lastDiffPixels),
        detectorState: engine.detectorState,
        activeCameraId: cam.deviceId,
        activeCameraName: cam.deviceName,
        activeCameraIsExternal: cam.isExternal,
        resolutionWidth: Double(currentResolutionW),
        resolutionHeight: Double(currentResolutionH),
        isCalibrated: engine.homography != nil,
        hasReference: engine.emptyReference != nil,
        isExposureLocked: cam.isExposureLocked,
        isFocusLocked: cam.isFocusLocked
      )
      DispatchQueue.main.async { [weak self] in
        self?.onDebugStats?.callAndForget(stats)
      }
    }
  }

  func captureOutput(_ output: AVCaptureOutput, didDrop sampleBuffer: CMSampleBuffer,
                     from connection: AVCaptureConnection) {
    if trainingEnabled { trainingCameraDrops += 1 }
  }
}
