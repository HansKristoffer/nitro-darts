import { useState } from 'react'
import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { Display } from '~/components/Arcade'
import { SwitchView } from '@hanskristoffer/nitro-ui'
import { ScrollView, Text, View } from '@nucss/nitro-ui'
import { ActionButton } from '~/components/ActionButton'
import { CALIBRATION_WIRE_STEPS } from '~/darts/scoring'
import type { DartCameraController } from '~/hooks/useDartCameraController'

export interface CalibrationScreenProps {
  camera: DartCameraController
  hasActiveMatch: boolean
  onReturnToMatch: () => void
  onGoToPlay: () => void
}

function StepCheckRow({
  stepNumber,
  label,
  detail,
  done,
}: {
  stepNumber: number
  label: string
  detail: string
  done: boolean
}) {
  return (
    <View className="flex flex-row items-center gap-2.5">
      <View
        className={cn(
          'flex flex-col w-8 h-8 rounded-full items-center justify-center border',
          done ? 'bg-success border-success' : 'bg-arena border-arena'
        )}
      >
        {done ? (
          <Text className="text-sm font-bold text-background">✓</Text>
        ) : (
          <Text numberOfLines={1} className="text-foreground text-sm font-bold">
            {stepNumber}
          </Text>
        )}
      </View>
      <View className="flex-1">
        <Text
          numberOfLines={1}
          className={cn('text-sm font-semibold', done ? 'text-success' : 'text-foreground')}
        >
          {label}
        </Text>
        <Text numberOfLines={1} className="text-muted text-xs">
          {detail}
        </Text>
      </View>
    </View>
  )
}

export function CalibrationScreen({
  camera,
  hasActiveMatch,
  onReturnToMatch,
  onGoToPlay,
}: CalibrationScreenProps) {
  const [showAdvanced, setShowAdvanced] = useState(false)

  const currentStep = camera.calibrating
    ? CALIBRATION_WIRE_STEPS[camera.calibrationDraft.length]
    : undefined

  return (
    <View className="flex flex-col w-[390px] border-l border-border bg-surface">
      <ScrollView className="flex-1 h-0 min-h-0" showsVerticalScrollIndicator={false}>
        <View className="flex flex-col p-4 gap-3.5 pb-8">
          {/* Quick Return Action */}
          {hasActiveMatch ? (
            <ActionButton
              label="← Return to Live Match"
              icon="flame.fill"
              variant="primary"
              size="lg"
              onPress={onReturnToMatch}
            />
          ) : camera.isReadyForAutoPlay ? (
            <ActionButton
              label="Camera Ready · Start Playing →"
              icon="play.fill"
              variant="emerald"
              size="lg"
              onPress={onGoToPlay}
            />
          ) : null}

          {/* 3-Step Guided Readiness Card */}
          <View className="flex flex-col rounded-2xl bg-surface-secondary p-4 gap-3">
            <View className="flex flex-row items-center justify-between">
              <Display className="text-[30px]">BOARD SETUP</Display>
              <View
                className={cn(
                  'rounded-lg px-2 py-0.5 border',
                  camera.isReadyForAutoPlay
                    ? 'bg-success-soft border-success'
                    : 'bg-warning-soft border-warning'
                )}
              >
                <Text
                  numberOfLines={1}
                  className={cn(
                    'text-xs font-bold',
                    camera.isReadyForAutoPlay ? 'text-success' : 'text-warning'
                  )}
                >
                  {camera.isReadyForAutoPlay ? 'READY' : 'SETUP'}
                </Text>
              </View>
            </View>

            <StepCheckRow
              stepNumber={1}
              label="Camera Connected"
              detail={
                camera.permission === 'denied' ? 'Camera access is off' : camera.stats.activeCameraName
              }
              done={camera.permission === 'authorized' && camera.stats.resolutionWidth > 0}
            />
            <StepCheckRow
              stepNumber={2}
              label="Board Calibrated"
              detail={
                camera.stats.isCalibrated
                  ? (camera.lastRealignNotice ?? 'Grid locked to board wires')
                  : camera.stats.activeCameraIsExternal
                    ? 'Looking for the board…'
                    : 'Choose 4-Wire or Auto Rings'
              }
              done={camera.stats.isCalibrated}
            />
            <StepCheckRow
              stepNumber={3}
              label="Empty Board Seen"
              detail={
                camera.stats.hasReference
                  ? 'Watching for darts'
                  : camera.stats.detectorState === 'clear_board'
                    ? 'Pull the darts out to start'
                    : 'Happens by itself after calibration'
              }
              done={camera.stats.hasReference}
            />
          </View>

          {/* Active 4-Wire Calibration Guide or Auto-Rings Tap-20 Orientation */}
          {currentStep ? (
            <View className="flex flex-col rounded-2xl bg-warning-soft border-2 border-warning p-4 gap-2">
              <View className="flex flex-row items-center justify-between">
                <Text numberOfLines={1} className="text-warning text-xs font-bold uppercase">
                  Tap Point {camera.calibrationDraft.length + 1} of 4
                </Text>
                <Pressable onPress={camera.cancelCalibration} className="btn-press px-2 py-0.5">
                  <Text numberOfLines={1} className="text-warning text-xs font-semibold">
                    Cancel
                  </Text>
                </Pressable>
              </View>
              <Text numberOfLines={1} className="text-foreground text-xl font-bold font-mono">
                Wire {currentStep.wireLabel}
              </Text>
              <Text className="text-foreground text-xs">{currentStep.hint}</Text>
            </View>
          ) : camera.orienting20 ? (
            <View className="flex flex-col rounded-2xl bg-warning-soft border-2 border-warning p-4 gap-2">
              <View className="flex flex-row items-center justify-between">
                <Text numberOfLines={1} className="text-warning text-xs font-bold uppercase">
                  1-Tap Orientation
                </Text>
                <Pressable onPress={camera.cancelOrient20} className="btn-press px-2 py-0.5">
                  <Text numberOfLines={1} className="text-warning text-xs font-semibold">
                    Keep as-is
                  </Text>
                </Pressable>
              </View>
              <Text numberOfLines={1} className="text-foreground text-xl font-bold font-mono">
                Tap the 20 Bed
              </Text>
              <Text className="text-foreground text-xs">
                Tap anywhere inside the 20 sector on the live video to lock rotation.
              </Text>
            </View>
          ) : null}

          {/* Calibration & Reference Controls */}
          <View className="flex flex-col rounded-2xl bg-background p-3.5 gap-2.5">
            <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
              Scoring
            </Text>

            <View className="flex flex-row gap-2">
              <ActionButton
                label={camera.calibrating ? 'Restart 4-Wire' : '4-Wire'}
                icon="scope"
                variant={camera.calibrating ? 'active' : 'primary'}
                onPress={camera.startManualCalibration}
                className="flex-1"
              />
              <ActionButton
                label="Auto Rings"
                icon="wand.and.stars"
                variant="cyan"
                onPress={() => void camera.runAutoCalibrate()}
                className="flex-1"
              />
            </View>

            <View className="flex flex-row items-center justify-between rounded-xl bg-surface border border-border px-3 py-2">
              <View className="flex-1">
                <Text numberOfLines={1} className="text-foreground text-xs font-semibold">
                  Show Wire Grid
                </Text>
                <Text className="text-muted text-xs">Verify alignment on live video</Text>
              </View>
              <SwitchView
                value={camera.showOverlay}
                tintColor="#63dfff"
                onValueChange={(v) => camera.setShowOverlay(v)}
              />
            </View>

            <View className="flex flex-row items-center justify-between rounded-xl bg-surface border border-border px-3 py-2">
              <View className="flex-1">
                <Text numberOfLines={1} className="text-foreground text-xs font-semibold">
                  Auto-Detect Throws
                </Text>
                <Text className="text-muted text-xs">Score darts automatically in matches</Text>
              </View>
              <SwitchView
                value={camera.autoDetectPref}
                tintColor="#44ebbd"
                onValueChange={(v) => camera.setAutoDetectPref(v)}
              />
            </View>

            <View className="flex flex-row items-center justify-between rounded-xl bg-surface border border-border px-3 py-2">
              <View className="flex-1">
                <Text numberOfLines={1} className="text-foreground text-xs font-semibold">
                  Auto-Save Error Photos
                </Text>
                <Text className="text-muted text-xs">Export to Photos when you fix a misread</Text>
              </View>
              <SwitchView
                value={camera.autoSaveFixes}
                tintColor="#ffdc37"
                onValueChange={(v) => camera.setAutoSaveFixes(v)}
              />
            </View>

            <View className="flex flex-row items-center justify-between rounded-xl bg-surface border border-border px-3 py-2">
              <View className="flex-1">
                <Text className="text-foreground text-xs font-semibold">Collect Training Data</Text>
                <Text className="text-muted text-xs">
                  Record camera video, throws and corrections in Files. Pauses when storage is low.
                </Text>
              </View>
              <SwitchView
                value={camera.collectTrainingData}
                tintColor="#63dfff"
                onValueChange={camera.setCollectTrainingData}
              />
            </View>

            {camera.savedPhotoCount > 0 ? (
              <Text numberOfLines={1} className="text-success text-xs font-mono text-center">
                {camera.lastSavedNotice ?? 'Photos saved'} · {camera.savedPhotoCount} saved this session
              </Text>
            ) : null}
          </View>

          {/* Camera Source Picker */}
          <View className="flex flex-col rounded-2xl bg-background p-3.5 gap-2.5">
            <View className="flex flex-row items-center justify-between">
              <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                Camera source
              </Text>
              <Pressable onPress={camera.refreshCameras} className="btn-press px-2 py-1">
                <Text numberOfLines={1} className="text-accent text-xs font-semibold">
                  Refresh
                </Text>
              </Pressable>
            </View>

            <View className="flex flex-col gap-1.5">
              {camera.cameras.length === 0 ? (
                <Text className="text-muted text-xs">
                  No cameras listed yet. Plug in your USB-C Logitech Brio 500 and tap Refresh.
                </Text>
              ) : (
                camera.cameras.map((cam) => {
                  const isActive =
                    camera.selectedDeviceId === cam.id ||
                    (camera.selectedDeviceId === '' && camera.stats.activeCameraId === cam.id)
                  return (
                    <Pressable
                      key={cam.id}
                      onPress={() => camera.selectCamera(cam.id)}
                      className={cn(
                        'flex btn-press flex-row items-center justify-between rounded-xl border px-3 py-2',
                        isActive ? 'bg-accent-soft border-accent' : 'bg-surface border-border'
                      )}
                    >
                      <Text
                        numberOfLines={1}
                        className={cn(
                          'flex flex-col text-xs font-semibold flex-1',
                          isActive ? 'text-accent' : 'text-foreground'
                        )}
                      >
                        {cam.name}
                      </Text>
                      <Text numberOfLines={1} className="text-muted text-xs font-mono">
                        {cam.isExternal ? 'USB-C' : cam.position}
                      </Text>
                    </Pressable>
                  )
                })
              )}
            </View>
          </View>

          {/* Collapsible Advanced Vision Tuning */}
          <View className="flex flex-col rounded-2xl bg-background p-3.5 gap-2.5">
            <Pressable
              onPress={() => setShowAdvanced((v) => !v)}
              className="flex btn-press flex-row items-center justify-between"
            >
              <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                Advanced settings
              </Text>
              <Text className="text-xl text-muted">{showAdvanced ? '−' : '+'}</Text>
            </Pressable>

            {showAdvanced ? (
              <View className="flex flex-col gap-2.5 pt-1">
                <ActionButton
                  size="sm"
                  label={
                    camera.autoRealignEnabled
                      ? 'Auto-Realign on Drift: ON'
                      : 'Auto-Realign on Drift: OFF'
                  }
                  variant={camera.autoRealignEnabled ? 'active' : 'secondary'}
                  onPress={() => camera.setAutoRealignEnabled((v) => !v)}
                />

                <ActionButton
                  size="sm"
                  label={
                    camera.lockControls
                      ? `Focus/Exp Lock: ON (${camera.stats.isExposureLocked ? 'Locked' : 'Auto'})`
                      : 'Focus/Exp Lock: OFF'
                  }
                  variant={camera.lockControls ? 'active' : 'secondary'}
                  onPress={() => camera.setLockControls((v) => !v)}
                />

                <ActionButton
                  size="sm"
                  label="Use This View as Empty Board"
                  disabled={!camera.stats.isCalibrated}
                  onPress={() => void camera.runCaptureReference()}
                />

                <View className="flex flex-row gap-2">
                  <ActionButton
                    size="sm"
                    label="Detect Now"
                    disabled={!camera.stats.isCalibrated || !camera.stats.hasReference}
                    onPress={() => void camera.runDetectNow()}
                    className="flex-1"
                  />
                  <ActionButton
                    size="sm"
                    label="Reset Visit"
                    onPress={camera.resetCameraVisit}
                    className="flex-1"
                  />
                </View>

                <View className="flex flex-row gap-2">
                  <ActionButton
                    size="sm"
                    label={camera.savingPhoto ? 'Saving…' : 'Save Live Frame'}
                    icon="photo.badge.arrow.down"
                    variant="cyan"
                    disabled={camera.savingPhoto || camera.stats.resolutionWidth === 0}
                    onPress={() => void camera.saveDebugPhoto('live')}
                    className="flex-1"
                  />
                  <ActionButton
                    size="sm"
                    label="Save Empty Ref"
                    icon="photo"
                    variant="secondary"
                    disabled={camera.savingPhoto || !camera.stats.hasReference}
                    onPress={() => void camera.saveDebugPhoto('empty')}
                    className="flex-1"
                  />
                </View>

                <View className="flex flex-row justify-between">
                  <Text numberOfLines={1} className="text-muted text-xs">
                    Motion
                  </Text>
                  <Text numberOfLines={1} className="text-foreground text-xs font-mono">
                    {(camera.stats.motionScore * 100).toFixed(2)}% (thr{' '}
                    {(camera.motionThreshold * 100).toFixed(1)}%)
                  </Text>
                </View>
                <View className="flex flex-row justify-between">
                  <Text numberOfLines={1} className="text-muted text-xs">
                    Changed Pixels
                  </Text>
                  <Text numberOfLines={1} className="text-foreground text-xs font-mono">
                    {Math.round(camera.stats.diffPixels)} px (diff thr {camera.diffThreshold})
                  </Text>
                </View>

                <View className="flex flex-row gap-1.5">
                  <ActionButton
                    size="sm"
                    label="Diff -"
                    onPress={() => camera.setDiffThreshold((v) => Math.max(10, v - 4))}
                    className="flex-1"
                  />
                  <ActionButton
                    size="sm"
                    label="Diff +"
                    onPress={() => camera.setDiffThreshold((v) => Math.min(80, v + 4))}
                    className="flex-1"
                  />
                  <ActionButton
                    size="sm"
                    label="Mot -"
                    onPress={() =>
                      camera.setMotionThreshold((v) => Math.max(0.004, Number((v - 0.003).toFixed(3))))
                    }
                    className="flex-1"
                  />
                  <ActionButton
                    size="sm"
                    label="Mot +"
                    onPress={() =>
                      camera.setMotionThreshold((v) => Math.min(0.08, Number((v + 0.003).toFixed(3))))
                    }
                    className="flex-1"
                  />
                </View>

                {camera.lastTapTest ? (
                  <View className="flex flex-col rounded-xl bg-surface border border-border p-2.5 gap-0.5">
                    <Text numberOfLines={1} className="text-muted text-xs font-semibold">
                      Last Tap Probe
                    </Text>
                    <Text numberOfLines={1} className="text-accent text-xs font-mono">
                      {camera.lastTapTest.label} ({camera.lastTapTest.score} pts) · (
                      {camera.lastTapTest.xMm.toFixed(1)}, {camera.lastTapTest.yMm.toFixed(1)}) mm
                    </Text>
                  </View>
                ) : null}
              </View>
            ) : null}
          </View>
        </View>
      </ScrollView>
    </View>
  )
}
