export interface CameraDeviceInfo {
  id: string
  name: string
  position: string
  isExternal: boolean
  isConnected: boolean
}

export interface CalibrationPoint {
  normX: number
  normY: number
}

export interface DartHitEvent {
  id: number
  label: string
  segment: number
  multiplier: number
  score: number
  xMm: number
  yMm: number
  rMm: number
  angleDeg: number
  normX: number
  normY: number
  confidence: number
  diffPixels: number
}

export interface CameraDebugStats {
  fps: number
  motionScore: number
  diffPixels: number
  detectorState: string
  activeCameraId: string
  activeCameraName: string
  activeCameraIsExternal: boolean
  resolutionWidth: number
  resolutionHeight: number
  isCalibrated: boolean
  hasReference: boolean
  isExposureLocked: boolean
  isFocusLocked: boolean
}
