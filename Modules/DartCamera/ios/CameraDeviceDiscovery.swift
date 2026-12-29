internal import AVFoundation
internal import Foundation

internal enum CameraDeviceDiscovery {
  static func permissionStatus() -> String {
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      return "authorized"
    case .denied:
      return "denied"
    case .restricted:
      return "restricted"
    case .notDetermined:
      return "notDetermined"
    @unknown default:
      return "unknown"
    }
  }

  static func discoveryDeviceTypes() -> [AVCaptureDevice.DeviceType] {
    var types: [AVCaptureDevice.DeviceType] = [
      .builtInWideAngleCamera,
      .builtInUltraWideCamera,
    ]
    if #available(iOS 17.0, *) {
      types.insert(.external, at: 0)
    }
    return types
  }

  static func discoverRawDevices() -> [AVCaptureDevice] {
    let session = AVCaptureDevice.DiscoverySession(
      deviceTypes: discoveryDeviceTypes(),
      mediaType: .video,
      position: .unspecified
    )
    return session.devices.sorted { lhs, rhs in
      let lhsExt = isExternalDevice(lhs)
      let rhsExt = isExternalDevice(rhs)
      if lhsExt != rhsExt {
        return lhsExt
      }
      if lhs.position != rhs.position {
        return lhs.position == .back
      }
      return lhs.localizedName < rhs.localizedName
    }
  }

  static func isExternalDevice(_ device: AVCaptureDevice) -> Bool {
    if #available(iOS 17.0, *) {
      return device.deviceType == .external
    }
    return false
  }

  static func positionLabel(for device: AVCaptureDevice) -> String {
    if isExternalDevice(device) {
      return "external"
    }
    switch device.position {
    case .back:
      return "back"
    case .front:
      return "front"
    case .unspecified:
      return "unspecified"
    @unknown default:
      return "unspecified"
    }
  }

  static func listCameraInfos() -> [CameraDeviceInfo] {
    return discoverRawDevices().map { device in
      CameraDeviceInfo(
        id: device.uniqueID,
        name: device.localizedName,
        position: positionLabel(for: device),
        isExternal: isExternalDevice(device),
        isConnected: device.isConnected
      )
    }
  }

  static func selectDevice(preferredId: String) -> AVCaptureDevice? {
    let devices = discoverRawDevices()
    if !preferredId.isEmpty,
      let match = devices.first(where: { $0.uniqueID == preferredId && $0.isConnected })
    {
      return match
    }
    if let external = devices.first(where: { isExternalDevice($0) && $0.isConnected }) {
      return external
    }
    if let backWide = devices.first(where: {
      $0.position == .back && $0.deviceType == .builtInWideAngleCamera
    }) {
      return backWide
    }
    return devices.first
  }

  static func applyControlLock(
    device: AVCaptureDevice,
    locked: Bool
  ) -> (exposureLocked: Bool, focusLocked: Bool) {
    var exposureLocked = false
    var focusLocked = false
    do {
      try device.lockForConfiguration()
      defer { device.unlockForConfiguration() }

      if locked {
        if device.isFocusModeSupported(.locked) {
          device.focusMode = .locked
          focusLocked = true
        }
        if device.isExposureModeSupported(.locked) {
          device.exposureMode = .locked
          exposureLocked = true
        }
        if device.isWhiteBalanceModeSupported(.locked) {
          device.whiteBalanceMode = .locked
        }
      } else {
        if device.isFocusModeSupported(.continuousAutoFocus) {
          device.focusMode = .continuousAutoFocus
        }
        if device.isExposureModeSupported(.continuousAutoExposure) {
          device.exposureMode = .continuousAutoExposure
        }
        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
          device.whiteBalanceMode = .continuousAutoWhiteBalance
        }
      }
    } catch {
      return (exposureLocked: device.exposureMode == .locked, focusLocked: device.focusMode == .locked)
    }
    return (exposureLocked: exposureLocked, focusLocked: focusLocked)
  }
}
