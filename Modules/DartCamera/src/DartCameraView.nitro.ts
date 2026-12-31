import { Android, iOS } from 'nitro-core'
import type { View } from 'nitro-ui-renderer/hybrids'
import type {
  AutoCalibration,
  CalibrationPoint,
  CameraDebugStats,
  DartHitEvent,
} from './DartCameraTypes'

export * from '#nitro/DartCameraView'

@iOS({ language: 'swift', implementation: { className: 'HybridDartCameraView' } })
@Android({ language: 'kotlin', implementation: { className: 'HybridDartCameraView' } })
export declare class DartCameraView extends View {
  public constructor()
  deviceId: string
  running: boolean
  collectTrainingData: boolean
  recordCorrection(dartId: number, label: string): void
  recordTrainingEvent(event: string, payload: string): void
  autoDetectEnabled: boolean
  autoRealignEnabled: boolean
  showOverlay: boolean
  lockCameraControls: boolean
  motionThreshold: number
  diffThreshold: number

  setCalibrationPoints(points: CalibrationPoint[]): boolean
  getCalibrationPoints(): CalibrationPoint[]
  autoCalibrateBoard(): Promise<AutoCalibration>
  /** Looks for the board without changing the calibration. */
  locateBoard(): Promise<AutoCalibration>
  clearCalibration(): void
  captureReference(): Promise<boolean>
  detectNow(): Promise<boolean>
  resetVisit(): void
  scoreNormalizedPoint(normX: number, normY: number): DartHitEvent
  saveVisitPhoto(caption: string, metadataJson: string): Promise<boolean>

  onDartDetected?: (hit: DartHitEvent) => void
  onBoardCleared?: () => void
  onCalibrationUpdated?: (points: CalibrationPoint[], driftPx: number) => void
  onTapPoint?: (normX: number, normY: number) => void
  onDebugStats?: (stats: CameraDebugStats) => void
  onCameraError?: (message: string) => void
}
