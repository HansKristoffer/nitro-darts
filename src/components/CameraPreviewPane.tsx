import { cn } from '@hanskristoffer/nitro-kit'
import { modeArt, Display } from './Arcade'
import { Image, Text, View } from '@nucss/nitro-ui'
import { DartCameraSurface, type DartHitEvent } from 'app-dartcamera'
import { ActionButton } from '~/components/ActionButton'
import { CALIBRATION_WIRE_STEPS } from '~/darts/scoring'
import type { DartCameraController } from '~/hooks/useDartCameraController'

export type CameraPaneMode = 'full' | 'compact' | 'hidden'

export interface CameraPreviewPaneProps {
  camera: DartCameraController
  mode: CameraPaneMode
  autoDetectActive: boolean
  onDartDetected: (hit: DartHitEvent) => void
  onBoardCleared: () => void
  onOpenFullCalibration: () => void
}

/**
 * Keeps a single native `DartCameraSurface` mounted across all screens so the USB-C
 * webcam stays warm and never loses its calibration or 8-frame empty-board reference
 * when switching between Setup, Live Match, Leaderboard, and Calibration.
 */
export function CameraPreviewPane({
  camera,
  mode,
  autoDetectActive,
  onDartDetected,
  onBoardCleared,
  onOpenFullCalibration,
}: CameraPreviewPaneProps) {
  const isHidden = mode === 'hidden'
  const isCompact = mode === 'compact'
  const currentStep = camera.calibrating
    ? CALIBRATION_WIRE_STEPS[camera.calibrationDraft.length]
    : undefined

  return (
    <View
      isUserInteractionEnabled={!isHidden}
      className={cn(
        isHidden
          ? 'w-0 h-0 overflow-hidden opacity-0'
          : isCompact
            ? 'flex flex-col w-[330px] border-r border-border bg-surface p-3 gap-2.5'
            : 'flex flex-col flex-1 bg-background p-3 gap-2.5'
      )}
    >
      {/* Live Native Camera Preview */}
      <View
        className={cn(
          'rounded-2xl overflow-hidden border border-border bg-black',
          isCompact ? 'flex flex-col h-[230px]' : 'flex flex-col flex-1'
        )}
      >
        {camera.permission === 'authorized' ? (
          <DartCameraSurface
            ref={camera.cameraRef}
            deviceId={camera.selectedDeviceId}
            running={true}
            collectTrainingData={camera.collectTrainingData}
            autoDetectEnabled={autoDetectActive}
            autoRealignEnabled={camera.autoRealignEnabled}
            showOverlay={camera.showOverlay}
            lockCameraControls={camera.lockControls}
            motionThreshold={camera.motionThreshold}
            diffThreshold={camera.diffThreshold}
            onDartDetected={onDartDetected}
            onBoardCleared={onBoardCleared}
            onCalibrationUpdated={camera.handleCalibrationUpdated}
            onTapPoint={camera.handleTapPoint}
            onDebugStats={camera.handleDebugStats}
            onCameraError={camera.handleCameraError}
            layout={{ flex: 1 }}
          />
        ) : !isHidden ? (
          <View className="flex flex-col flex-1 items-center justify-center bg-surface p-4 gap-2">
            <Image
              image={modeArt.x01}
              layout={{ width: isCompact ? 65 : 158, height: isCompact ? 65 : 158 }}
            />
            <Display className={isCompact ? 'text-[22px]' : 'text-[36px]'}>
              {camera.permission === 'denied'
                ? 'CAMERA ACCESS OFF'
                : camera.permission === 'unavailable'
                  ? 'CAMERA UNAVAILABLE'
                  : 'CONNECTING…'}
            </Display>
            <Text className="text-muted text-sm text-center">
              {camera.permission === 'denied'
                ? 'Allow camera access in Settings or use the keypad to play.'
                : 'You can still score by hand.'}
            </Text>
          </View>
        ) : null}
      </View>

      {!isHidden ? (
        <>
          {camera.permission === 'authorized' ? (
            <View className="flex flex-row items-center justify-between rounded-xl bg-background border border-border px-3 py-2 gap-2">
              <View className="flex flex-row items-center gap-2 flex-1">
                <View
                  className={cn(
                    'w-2.5 h-2.5 rounded-full',
                    camera.isReadyForAutoPlay
                      ? 'bg-success'
                      : camera.stats.isCalibrated
                        ? 'bg-warning'
                        : 'bg-muted'
                  )}
                />
                <Text
                  numberOfLines={1}
                  className="flex flex-col text-foreground text-xs font-semibold flex-1"
                >
                  {camera.stats.activeCameraName}
                </Text>
                {camera.stats.activeCameraIsExternal ? (
                  <View className="rounded-md bg-success-soft px-1.5 py-0.5 border border-success">
                    <Text numberOfLines={1} className="text-success text-xs font-bold">
                      USB-C
                    </Text>
                  </View>
                ) : null}
              </View>

              <View className="flex flex-row items-center gap-2">
                {!isCompact && camera.stats.resolutionWidth > 0 ? (
                  <Text numberOfLines={1} className="text-muted text-xs font-mono">
                    {Math.round(camera.stats.resolutionWidth)}×
                    {Math.round(camera.stats.resolutionHeight)}
                  </Text>
                ) : null}
                <Text numberOfLines={1} className="text-muted text-xs font-mono">
                  {camera.stats.fps.toFixed(0)}fps
                </Text>
                <View className="rounded-md bg-surface-secondary px-2 py-0.5 border border-border">
                  <Text numberOfLines={1} className="text-accent text-xs font-mono">
                    {camera.stats.detectorState}
                  </Text>
                </View>
              </View>
            </View>
          ) : null}

          {/* Compact Match Camera Controls */}
          {isCompact ? (
            <View className="flex flex-col gap-2 flex-1">
              <View className="flex flex-row gap-2">
                <ActionButton
                  size="sm"
                  label={camera.stats.hasReference ? 'Recapture Empty' : 'Arm Empty'}
                  variant={
                    camera.stats.isCalibrated && !camera.stats.hasReference ? 'emerald' : 'secondary'
                  }
                  disabled={!camera.stats.isCalibrated}
                  onPress={() => void camera.runCaptureReference()}
                  className="flex-1"
                />
                <ActionButton
                  size="sm"
                  label="Detect Now"
                  disabled={!camera.isReadyForAutoPlay}
                  onPress={() => void camera.runDetectNow()}
                  className="flex-1"
                />
              </View>

              <View className="flex flex-row gap-2">
                <ActionButton
                  size="sm"
                  label={camera.showOverlay ? 'Grid: ON' : 'Grid: OFF'}
                  variant={camera.showOverlay ? 'active' : 'secondary'}
                  onPress={() => camera.setShowOverlay((v) => !v)}
                  className="flex-1"
                />
                <ActionButton
                  size="sm"
                  label="Calibrate"
                  icon="scope"
                  onPress={onOpenFullCalibration}
                  className="flex-1"
                />
              </View>

              <View className="flex flex-col rounded-xl bg-background border border-border p-3 gap-1">
                <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                  Auto-Scoring Status
                </Text>
                <Text className="text-muted text-xs">
                  {camera.cameraError ??
                    (camera.isReadyForAutoPlay
                      ? 'Throw 1 dart at a time. Tap any dart slot on the right to fix a misread — fixed frames auto-save to Photos.'
                      : camera.statusMessage)}
                </Text>
                {camera.savedPhotoCount > 0 ? (
                  <Text numberOfLines={1} className="text-success text-xs font-mono pt-1">
                    Eval photos saved: {camera.savedPhotoCount}
                  </Text>
                ) : null}
              </View>
            </View>
          ) : (
            /* Full Calibration Banner */
            <View
              className={cn(
                'rounded-xl border px-3.5 py-2.5',
                camera.calibrating || camera.orienting20
                  ? 'bg-warning-soft border-warning'
                  : camera.cameraError
                    ? 'bg-danger-soft border-danger'
                    : camera.isReadyForAutoPlay
                      ? 'bg-success-soft border-success'
                      : 'bg-surface border-border'
              )}
            >
              <Text
                className={cn(
                  'text-sm',
                  camera.calibrating || camera.orienting20
                    ? 'text-warning font-bold'
                    : camera.cameraError
                      ? 'text-danger font-semibold'
                      : camera.isReadyForAutoPlay
                        ? 'text-success font-semibold'
                        : 'text-muted'
                )}
              >
                {currentStep
                  ? `CALIBRATE ${camera.calibrationDraft.length + 1}/4 · Tap ${currentStep.wireLabel} (${currentStep.hint})`
                  : camera.orienting20
                    ? 'ORIENT BOARD · Tap anywhere inside the 20 bed on the live video'
                    : (camera.cameraError ?? camera.statusMessage)}
              </Text>
            </View>
          )}
        </>
      ) : null}
    </View>
  )
}
