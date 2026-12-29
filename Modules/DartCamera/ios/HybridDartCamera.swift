internal import AVFoundation
internal import NitroModules

final class HybridDartCamera: HybridDartCameraSpec {
  static func requestPermission() throws -> any Promise<Bool> {
    return .async {
      let status = AVCaptureDevice.authorizationStatus(for: .video)
      switch status {
      case .authorized:
        return true
      case .notDetermined:
        return await AVCaptureDevice.requestAccess(for: .video)
      default:
        return false
      }
    }
  }

  static func getPermissionStatus() throws -> String {
    return CameraDeviceDiscovery.permissionStatus()
  }

  static func listCameras() throws -> [CameraDeviceInfo] {
    return CameraDeviceDiscovery.listCameraInfos()
  }
}
