import { Android, iOS, type HybridObject } from 'nitro-core'
import type { CameraDeviceInfo } from './DartCameraTypes'

export * from '#nitro/DartCamera'

@iOS({ language: 'swift', implementation: { className: 'HybridDartCamera' } })
@Android({ language: 'kotlin', implementation: { className: 'HybridDartCamera' } })
export declare class DartCamera extends HybridObject {
  static requestPermission(): Promise<boolean>
  static getPermissionStatus(): string
  static listCameras(): CameraDeviceInfo[]
  /** Stops the tablet from going to sleep on its own. */
  static setKeepAwake(enabled: boolean): void
}
