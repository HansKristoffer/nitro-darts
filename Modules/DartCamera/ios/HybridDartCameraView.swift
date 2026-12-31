internal import NitroModules
internal import NitroUIRenderer
internal import UIKit

final class HybridDartCameraView: HybridDartCameraViewSpec {
  typealias AllowedChildrenType = Never

  let view = DartCameraHostView()
  let layoutNode = LayoutNode()
  var parentReference: (any HybridViewSpec)?
  var gestureRecognizers: [any HybridGestureRecognizerSpec] = []

  var deviceId: String = "" {
    didSet { view.preferredDeviceId = deviceId }
  }

  var running: Bool = true {
    didSet { view.wantsRunning = running }
  }

  var collectTrainingData = false {
    didSet { view.collectTrainingData = collectTrainingData }
  }

  func recordCorrection(dartId: Double, label: String) throws {
    view.recordCorrection(dartId: dartId, label: label)
  }

  func recordTrainingEvent(event: String, payload: String) throws {
    view.recordTrainingEvent(event: event, payload: payload)
  }

  var autoDetectEnabled: Bool = true {
    didSet { view.autoDetectEnabled = autoDetectEnabled }
  }

  var autoRealignEnabled: Bool = true {
    didSet { view.autoRealignEnabled = autoRealignEnabled }
  }

  var showOverlay: Bool = true {
    didSet { view.showOverlay = showOverlay }
  }

  var lockCameraControls: Bool = true {
    didSet { view.lockCameraControls = lockCameraControls }
  }

  var motionThreshold: Double = 0.015 {
    didSet { view.motionThreshold = motionThreshold }
  }

  var diffThreshold: Double = 28.0 {
    didSet { view.diffThreshold = diffThreshold }
  }

  var onDartDetected: (any Callback<(DartHitEvent), Void>)? {
    didSet { view.onDartDetected = onDartDetected }
  }

  var onBoardCleared: (any Callback<(), Void>)? {
    didSet { view.onBoardCleared = onBoardCleared }
  }

  var onCalibrationUpdated: (any Callback<([CalibrationPoint], Double), Void>)? {
    didSet { view.onCalibrationUpdated = onCalibrationUpdated }
  }

  var onTapPoint: (any Callback<(Double, Double), Void>)? {
    didSet { view.onTapPoint = onTapPoint }
  }

  var onDebugStats: (any Callback<(CameraDebugStats), Void>)? {
    didSet { view.onDebugStats = onDebugStats }
  }

  var onCameraError: (any Callback<(String), Void>)? {
    didSet { view.onCameraError = onCameraError }
  }

  func setCalibrationPoints(points: [CalibrationPoint]) throws -> Bool {
    return view.setCalibrationPoints(points)
  }

  func getCalibrationPoints() throws -> [CalibrationPoint] {
    return view.getCalibrationPoints()
  }

  func autoCalibrateBoard() throws -> any Promise<AutoCalibration> {
    let hostView = view
    return .async {
      await withCheckedContinuation { continuation in
        hostView.autoCalibrateBoard { found in
          continuation.resume(returning: found)
        }
      }
    }
  }

  func locateBoard() throws -> any Promise<AutoCalibration> {
    let hostView = view
    return .async {
      await withCheckedContinuation { continuation in
        hostView.locateBoard { found in
          continuation.resume(returning: found)
        }
      }
    }
  }

  func clearCalibration() throws {
    view.clearCalibration()
  }

  func captureReference() throws -> any Promise<Bool> {
    let hostView = view
    return .async {
      await withCheckedContinuation { continuation in
        hostView.captureReference { ok in
          continuation.resume(returning: ok)
        }
      }
    }
  }

  func detectNow() throws -> any Promise<Bool> {
    let hostView = view
    return .async {
      await withCheckedContinuation { continuation in
        hostView.detectNow { detected in
          continuation.resume(returning: detected)
        }
      }
    }
  }

  func resetVisit() throws {
    view.resetVisit()
  }

  func scoreNormalizedPoint(normX: Double, normY: Double) throws -> DartHitEvent {
    return view.scoreNormalizedPoint(normX: normX, normY: normY)
  }

  func saveVisitPhoto(caption: String, metadataJson: String) throws -> any Promise<Bool> {
    let hostView = view
    return .async {
      await withCheckedContinuation { continuation in
        hostView.saveVisitPhoto(caption: caption, metadataJson: metadataJson) { saved in
          continuation.resume(returning: saved)
        }
      }
    }
  }
}
