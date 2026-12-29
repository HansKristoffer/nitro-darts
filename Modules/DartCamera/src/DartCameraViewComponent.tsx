import type { SharedViewProps } from 'nitro-ui-renderer'
import type { ComponentType, Ref, RefAttributes } from 'react'
import type {
  CalibrationPoint,
  CameraDebugStats,
  DartHitEvent,
} from './DartCameraTypes'
import type { DartCameraView as NativeDartCameraView } from './DartCameraView.nitro'

export interface DartCameraSurfaceProps extends SharedViewProps {
  ref?: Ref<NativeDartCameraView>
  deviceId?: string
  running?: boolean
  collectTrainingData?: boolean
  autoDetectEnabled?: boolean
  autoRealignEnabled?: boolean
  showOverlay?: boolean
  lockCameraControls?: boolean
  motionThreshold?: number
  diffThreshold?: number
  onDartDetected?: (hit: DartHitEvent) => void
  onBoardCleared?: () => void
  onCalibrationUpdated?: (points: CalibrationPoint[], driftPx: number) => void
  onTapPoint?: (normX: number, normY: number) => void
  onDebugStats?: (stats: CameraDebugStats) => void
  onCameraError?: (message: string) => void
}

declare module 'nitro-ui-renderer' {
  interface ViewDefinitionMap {
    DartCameraView: {
      view: NativeDartCameraView
      props: DartCameraSurfaceProps
    }
  }
}

type DartCameraHost = ComponentType<
  DartCameraSurfaceProps & RefAttributes<NativeDartCameraView>
>

let cachedHost: DartCameraHost | null | undefined

function isNitroRuntime(): boolean {
  return typeof globalThis !== 'undefined' && 'NitroModulesProxy' in globalThis
}

function getDartCameraHost(): DartCameraHost | null {
  if (cachedHost !== undefined) return cachedHost
  if (!isNitroRuntime()) {
    cachedHost = null
    return null
  }
  const { registerView, viewPropsSetters } =
    require('nitro-ui-renderer') as typeof import('nitro-ui-renderer')
  const { DartCameraView: HybridViewClass } =
    require('#nitro/DartCameraView') as {
      DartCameraView: new () => NativeDartCameraView
    }

  cachedHost = registerView('DartCameraView', () => new HybridViewClass(), {
    ...viewPropsSetters,
    deviceId: (view, value) => {
      view.deviceId = value ?? ''
    },
    running: (view, value) => {
      view.running = value ?? true
    },
    collectTrainingData: (view, value) => {
      view.collectTrainingData = value ?? false
    },
    autoDetectEnabled: (view, value) => {
      view.autoDetectEnabled = value ?? true
    },
    autoRealignEnabled: (view, value) => {
      view.autoRealignEnabled = value ?? true
    },
    showOverlay: (view, value) => {
      view.showOverlay = value ?? true
    },
    lockCameraControls: (view, value) => {
      view.lockCameraControls = value ?? true
    },
    motionThreshold: (view, value) => {
      view.motionThreshold = value ?? 0.015
    },
    diffThreshold: (view, value) => {
      view.diffThreshold = value ?? 28
    },
    onDartDetected: (view, cb) => {
      view.onDartDetected = cb
    },
    onBoardCleared: (view, cb) => {
      view.onBoardCleared = cb
    },
    onCalibrationUpdated: (view, cb) => {
      view.onCalibrationUpdated = cb
    },
    onTapPoint: (view, cb) => {
      view.onTapPoint = cb
    },
    onDebugStats: (view, cb) => {
      view.onDebugStats = cb
    },
    onCameraError: (view, cb) => {
      view.onCameraError = cb
    },
  }) as unknown as DartCameraHost

  return cachedHost
}

export function DartCameraSurface({
  ref,
  deviceId = '',
  running = true,
  collectTrainingData = false,
  autoDetectEnabled = true,
  autoRealignEnabled = true,
  showOverlay = true,
  lockCameraControls = true,
  motionThreshold = 0.015,
  diffThreshold = 28,
  onDartDetected,
  onBoardCleared,
  onCalibrationUpdated,
  onTapPoint,
  onDebugStats,
  onCameraError,
  ...rest
}: DartCameraSurfaceProps) {
  const Host = getDartCameraHost()
  if (!Host) return null

  return (
    <Host
      ref={ref}
      deviceId={deviceId}
      running={running}
      collectTrainingData={collectTrainingData}
      autoDetectEnabled={autoDetectEnabled}
      autoRealignEnabled={autoRealignEnabled}
      showOverlay={showOverlay}
      lockCameraControls={lockCameraControls}
      motionThreshold={motionThreshold}
      diffThreshold={diffThreshold}
      onDartDetected={onDartDetected}
      onBoardCleared={onBoardCleared}
      onCalibrationUpdated={onCalibrationUpdated}
      onTapPoint={onTapPoint}
      onDebugStats={onDebugStats}
      onCameraError={onCameraError}
      {...rest}
    />
  )
}
