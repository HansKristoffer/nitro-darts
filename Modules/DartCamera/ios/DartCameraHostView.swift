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
      let enabled = collectTrainingData
      videoQueue.async { [weak self] in
        guard let self else { return }
        if enabled {
          self.engine.onTrainingExample = { [weak self] example in
            guard let self else { return }
            let camera = self.videoCameraState
            self.trainingStore.capture(example, camera: camera.deviceName, settings: [
              "fps": self.measuredFps, "exposureLocked": camera.isExposureLocked ? 1 : 0,
              "focusLocked": camera.isFocusLocked ? 1 : 0
            ], encode: DartPhotoExporter.trainingPNG)
          }
          self.engine.onTrainingDiagnostic = { [weak self] diagnostic in
            guard let self else { return }
            self.trainingStore.capture(diagnostic, camera: self.videoCameraState.deviceName,
              encode: DartPhotoExporter.trainingPNG)
          }
        } else {
          self.engine.onTrainingExample = nil
          self.engine.onTrainingDiagnostic = nil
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
      self?.videoQueue.async { [weak self] in
        self?.brioPose = pose
        self?.selectPoseModel()
        if detector.isReady { self?.engine.mlTipDetector = detector }
      }
    }
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  deinit {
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

  func autoCalibrateBoard(completion: @escaping ([CalibrationPoint]) -> Void) {
    videoQueue.async { [weak self] in
      guard let self else {
        completion([])
        return
      }
      let pts = self.engine.autoCalibrateFromLatestFrame() ?? []
      self.refreshOverlayOnMain()
      completion(pts)
    }
  }

  func clearCalibration() {
    videoQueue.async { [weak self] in
      self?.engine.clearCalibration()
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
    if wasCalibrated && engine.homography == nil { refreshOverlayOnMain() }

    if let realigned = engine.consumeRealignEvent() {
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
}
