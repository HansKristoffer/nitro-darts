import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import { ScrollView, Text, View } from '@nucss/nitro-ui'
import {
  type CalibrationPoint,
  type CameraDebugStats,
  type CameraDeviceInfo,
  DartCamera,
  DartCameraSurface,
  type DartCameraView,
  type DartHitEvent,
} from 'app-dartcamera'
import { ActionButton } from '~/components/ActionButton'
import { CALIBRATION_WIRE_STEPS } from '~/darts/scoring'

// The native heuristic combines shaft support and distance to a scoring wire.
const needsReview = (hit: DartHitEvent) => hit.confidence < 0.7

const DEFAULT_STATS: CameraDebugStats = {
  fps: 0,
  motionScore: 0,
  diffPixels: 0,
  detectorState: 'starting',
  activeCameraId: '',
  activeCameraName: 'Connecting...',
  activeCameraIsExternal: false,
  resolutionWidth: 0,
  resolutionHeight: 0,
  isCalibrated: false,
  hasReference: false,
  isExposureLocked: false,
  isFocusLocked: false,
}

export function DebugCameraScreen() {
  const cameraRef = useRef<DartCameraView>(null)

  const [permission, setPermission] = useState<string>('checking')
  const [cameras, setCameras] = useState<CameraDeviceInfo[]>([])
  const [selectedDeviceId, setSelectedDeviceId] = useState<string>('')
  const [stats, setStats] = useState<CameraDebugStats>(DEFAULT_STATS)
  const [cameraError, setCameraError] = useState<string | null>(null)
  const [statusMessage, setStatusMessage] = useState<string>(
    'Connect your USB-C webcam, calibrate the 4 wires, then capture an empty board.'
  )

  const [showOverlay, setShowOverlay] = useState<boolean>(true)
  const [autoDetectEnabled, setAutoDetectEnabled] = useState<boolean>(true)
  const [lockControls, setLockControls] = useState<boolean>(true)
  const [diffThreshold, setDiffThreshold] = useState<number>(28)
  const [motionThreshold, setMotionThreshold] = useState<number>(0.015)

  const [calibrating, setCalibrating] = useState<boolean>(false)
  const [calibrationDraft, setCalibrationDraft] = useState<CalibrationPoint[]>([])

  const [visitDarts, setVisitDarts] = useState<DartHitEvent[]>([])
  const [lastTapTest, setLastTapTest] = useState<DartHitEvent | null>(null)

  const refreshCameras = useCallback(() => {
    try {
      const list = DartCamera.listCameras()
      setCameras(list)
    } catch (err) {
      setCameraError(String(err))
    }
  }, [])

  useEffect(() => {
    let active = true
    async function initCameraAccess() {
      try {
        const current = DartCamera.getPermissionStatus()
        if (current === 'authorized') {
          if (!active) return
          setPermission('authorized')
          refreshCameras()
          return
        }
        const granted = await DartCamera.requestPermission()
        if (!active) return
        setPermission(granted ? 'authorized' : 'denied')
        if (granted) {
          refreshCameras()
        }
      } catch (err) {
        if (!active) return
        setPermission('error')
        setCameraError(String(err))
      }
    }
    void initCameraAccess()
    return () => {
      active = false
    }
  }, [refreshCameras])

  useEffect(() => {
    if (stats.isCalibrated || !stats.activeCameraId) return
    setVisitDarts([])
    setLastTapTest(null)
    setCalibrating(false)
    setCalibrationDraft([])
    setStatusMessage('Calibrate the board for this camera, then capture an empty board.')
  }, [stats.activeCameraId, stats.isCalibrated])

  const handleDartDetected = useCallback((hit: DartHitEvent) => {
    setVisitDarts((prev) => {
      const next = prev.length >= 3 ? [hit] : [...prev, hit]
      return next
    })
    setStatusMessage(
      `${needsReview(hit) ? 'Check the tip' : 'Detected'} · ${hit.label} (${hit.score} pts) at (${hit.xMm.toFixed(1)}, ${hit.yMm.toFixed(1)}) mm`
    )
  }, [])

  const handleBoardCleared = useCallback(() => {
    setVisitDarts([])
    setStatusMessage('Board cleared — ready for next 3 darts.')
  }, [])

  const handleTapPoint = useCallback(
    (normX: number, normY: number) => {
      if (calibrating) {
        const nextPoints = [...calibrationDraft, { normX, normY }]
        if (nextPoints.length < 4) {
          setCalibrationDraft(nextPoints)
          const step = CALIBRATION_WIRE_STEPS[nextPoints.length]
          if (step) {
            setStatusMessage(`Tap ${nextPoints.length + 1}/4: ${step.wireLabel} (${step.hint})`)
          }
          return
        }

        const ok = cameraRef.current?.setCalibrationPoints(nextPoints) ?? false
        if (ok) setVisitDarts([])
        setCalibrating(false)
        setCalibrationDraft([])
        setStatusMessage(
          ok
            ? '4-wire calibration applied! Verify the cyan grid, then tap Capture Empty Board.'
            : 'Calibration failed (points too close or collinear). Try again.'
        )
        return
      }

      if (stats.isCalibrated && cameraRef.current) {
        const probe = cameraRef.current.scoreNormalizedPoint(normX, normY)
        setLastTapTest(probe)
        setStatusMessage(
          `Tap probe: ${probe.label} (${probe.score} pts) · r=${probe.rMm.toFixed(1)} mm`
        )
      }
    },
    [calibrating, calibrationDraft, stats.isCalibrated]
  )

  const startManualCalibration = useCallback(() => {
    setCalibrating(true)
    setCalibrationDraft([])
    setLastTapTest(null)
    const first = CALIBRATION_WIRE_STEPS[0]
    if (first) {
      setStatusMessage(`Tap 1/4: ${first.wireLabel} — ${first.hint}`)
    }
  }, [])

  const runAutoCalibrate = useCallback(async () => {
    if (!cameraRef.current) return
    setCalibrating(false)
    setCalibrationDraft([])
    setStatusMessage('Scanning red & green scoring rings...')
    try {
      const pts = await cameraRef.current.autoCalibrateBoard()
      if (pts.length === 4) {
        setVisitDarts([])
        setLastTapTest(null)
        setStatusMessage(
          'Tap the middle of single 20 to check orientation. If it reads S20 and the grid fits, capture the empty board. Otherwise use Calibrate 4 Wires.'
        )
      } else {
        setStatusMessage(
          'Could not auto-detect all rings. Use Calibrate 4 Wires to tap the 4 wire edges.'
        )
      }
    } catch (err) {
      setStatusMessage(`Auto-calibrate error: ${String(err)}`)
    }
  }, [])

  const runCaptureReference = useCallback(async () => {
    if (!cameraRef.current) return
    setStatusMessage('Hold still — averaging 8 empty-board frames...')
    try {
      const ok = await cameraRef.current.captureReference()
      if (ok) {
        setVisitDarts([])
        setStatusMessage('Empty board captured & detector armed! Throw a dart or tap Detect Now.')
      } else {
        setStatusMessage('Reference capture canceled.')
      }
    } catch (err) {
      setStatusMessage(`Capture failed: ${String(err)}`)
    }
  }, [])

  const runDetectNow = useCallback(async () => {
    if (!cameraRef.current) return
    setStatusMessage('Running manual dart detection against baseline...')
    try {
      const found = await cameraRef.current.detectNow()
      if (!found) {
        setStatusMessage('No new dart found. Lower Diff Threshold or check calibration/reference.')
      }
    } catch (err) {
      setStatusMessage(`Detect error: ${String(err)}`)
    }
  }, [])

  const handleClearVisit = useCallback(() => {
    cameraRef.current?.resetVisit()
    setVisitDarts([])
    setStatusMessage('Visit cleared — baseline reset to empty board.')
  }, [])

  const handleUndoLastDart = useCallback(() => {
    setVisitDarts((prev) => prev.slice(0, -1))
  }, [])

  const visitTotal = useMemo(
    () => visitDarts.reduce((sum, dart) => sum + dart.score, 0),
    [visitDarts]
  )

  const currentCalibrationStep = calibrating
    ? CALIBRATION_WIRE_STEPS[calibrationDraft.length]
    : undefined

  return (
    <View className="flex-1 flex-row bg-background pt-safe pb-safe">
      {/* Left: Live Camera Preview & Wire Overlay */}
      <View className="flex-1 p-3 gap-2.5">
        <View className="flex-1 rounded-2xl overflow-hidden border border-border bg-black">
          {permission === 'authorized' ? (
            <DartCameraSurface
              ref={cameraRef}
              deviceId={selectedDeviceId}
              running={true}
              autoDetectEnabled={autoDetectEnabled}
              showOverlay={showOverlay}
              lockCameraControls={lockControls}
              motionThreshold={motionThreshold}
              diffThreshold={diffThreshold}
              onDartDetected={handleDartDetected}
              onBoardCleared={handleBoardCleared}
              onTapPoint={handleTapPoint}
              onDebugStats={setStats}
              onCameraError={setCameraError}
              layout={{ flex: 1 }}
            />
          ) : (
            <View className="flex-1 items-center justify-center p-6 gap-3">
              <Text className="text-foreground text-lg font-semibold">
                {permission === 'denied'
                  ? 'Camera permission denied'
                  : 'Requesting camera access...'}
              </Text>
              <Text className="text-muted text-sm text-center">
                Allow camera access in iPadOS Settings so NitroDarts can open your USB-C Logitech
                Brio 500.
              </Text>
            </View>
          )}
        </View>

        {/* Bottom Camera Status Bar */}
        <View className="flex-row items-center justify-between rounded-xl bg-surface border border-border px-3.5 py-2.5">
          <View className="flex-row items-center gap-2">
            <View
              className={cn(
                'w-2.5 h-2.5 rounded-full',
                stats.activeCameraIsExternal ? 'bg-success' : 'bg-warning'
              )}
            />
            <Text className="text-foreground text-sm font-semibold">
              {stats.activeCameraName}
            </Text>
            {stats.activeCameraIsExternal ? (
              <View className="rounded-md bg-success-soft px-2 py-0.5 border border-success">
                <Text className="text-success text-xs font-semibold">USB-C</Text>
              </View>
            ) : null}
          </View>

          <View className="flex-row items-center gap-3">
            <Text className="text-muted text-xs font-mono">
              {stats.resolutionWidth > 0
                ? `${Math.round(stats.resolutionWidth)}x${Math.round(stats.resolutionHeight)}`
                : '—'}
            </Text>
            <Text className="text-muted text-xs font-mono">
              {stats.fps.toFixed(1)} fps
            </Text>
            <View className="rounded-md bg-surface-secondary px-2 py-0.5 border border-border">
              <Text className="text-accent text-xs font-mono">
                {stats.detectorState}
              </Text>
            </View>
          </View>
        </View>

        {/* Calibration / Status Banner */}
        <View
          className={cn(
            'rounded-xl border px-3.5 py-2.5',
            calibrating
              ? 'bg-warning-soft border-warning'
              : cameraError
                ? 'bg-danger-soft border-danger'
                : 'bg-surface border-border'
          )}
        >
          <Text
            className={cn(
              'text-sm',
              calibrating
                ? 'text-warning font-semibold'
                : cameraError
                  ? 'text-danger font-semibold'
                  : 'text-muted'
            )}
          >
            {currentCalibrationStep
              ? `CALIBRATE ${calibrationDraft.length + 1}/4 · Tap ${currentCalibrationStep.wireLabel} (${currentCalibrationStep.hint})`
              : (cameraError ?? statusMessage)}
          </Text>
        </View>
      </View>

      {/* Right: Score & Debug Control Sidebar */}
      <View className="w-[360px] border-l border-border bg-surface">
        <ScrollView className="flex-1">
          <View className="p-3.5 gap-3.5 pb-6">
          {/* Score Card */}
          <View className="rounded-2xl bg-background border border-border p-4 gap-3">
            <View className="flex-row items-center justify-between">
              <Text className="text-muted text-xs font-semibold uppercase">
                Current Visit
              </Text>
              <Text className="text-accent text-3xl font-bold font-mono">
                {visitTotal}
              </Text>
            </View>

            <View className="flex-row gap-2">
              {[0, 1, 2].map((slot) => {
                const dart = visitDarts[slot]
                return (
                  <View
                    key={slot}
                    className={cn(
                      'flex-1 rounded-xl border p-2.5 items-center gap-0.5',
                      dart
                        ? 'bg-surface-secondary border-accent'
                        : 'bg-surface border-border'
                    )}
                  >
                    <Text className={cn('text-xs', dart && needsReview(dart) ? 'text-warning' : 'text-muted')}>
                      {dart && needsReview(dart) ? 'Check tip' : `Dart ${slot + 1}`}
                    </Text>
                    <Text className="text-foreground text-lg font-bold font-mono">
                      {dart ? dart.label : '—'}
                    </Text>
                    <Text className="text-muted text-xs font-mono">
                      {dart ? `${dart.score} pts` : ' '}
                    </Text>
                  </View>
                )
              })}
            </View>

            <View className="flex-row gap-2">
              <ActionButton
                label="Undo"
                onPress={handleUndoLastDart}
                disabled={visitDarts.length === 0}
                className="flex-1"
              />
              <ActionButton
                label="Clear Visit"
                onPress={handleClearVisit}
                variant="danger"
                className="flex-1"
              />
            </View>
          </View>

          {/* Setup & Calibration Card */}
          <View className="rounded-2xl bg-background border border-border p-3.5 gap-2.5">
            <Text className="text-muted text-xs font-semibold uppercase">
              1. Calibration & Reference
            </Text>

            <View className="flex-row gap-2">
              <ActionButton
                label={calibrating ? 'Restart 4 Wires' : 'Calibrate 4 Wires'}
                onPress={startManualCalibration}
                variant={calibrating ? 'active' : 'primary'}
                className="flex-1"
              />
              <ActionButton
                label="Auto Rings"
                onPress={() => void runAutoCalibrate()}
                className="flex-1"
              />
            </View>

            <View className="flex-row gap-2">
              <ActionButton
                label={stats.hasReference ? 'Recapture Empty' : 'Capture Empty Board'}
                onPress={() => void runCaptureReference()}
                variant={stats.isCalibrated && !stats.hasReference ? 'primary' : 'secondary'}
                disabled={!stats.isCalibrated}
                className="flex-1"
              />
              <ActionButton
                label="Detect Now"
                onPress={() => void runDetectNow()}
                disabled={!stats.isCalibrated || !stats.hasReference}
              />
            </View>

            <View className="flex-row gap-2">
              <ActionButton
                label={autoDetectEnabled ? 'Auto-Detect: ON' : 'Auto-Detect: OFF'}
                onPress={() => setAutoDetectEnabled((v) => !v)}
                variant={autoDetectEnabled ? 'active' : 'secondary'}
                className="flex-1"
              />
              <ActionButton
                label={showOverlay ? 'Grid: ON' : 'Grid: OFF'}
                onPress={() => setShowOverlay((v) => !v)}
                variant={showOverlay ? 'active' : 'secondary'}
                className="flex-1"
              />
            </View>
          </View>

          {/* Camera Picker Card */}
          <View className="rounded-2xl bg-background border border-border p-3.5 gap-2.5">
            <View className="flex-row items-center justify-between">
              <Text className="text-muted text-xs font-semibold uppercase">
                2. Camera Source
              </Text>
              <Pressable onPress={refreshCameras} className="btn-press px-2 py-1">
                <Text className="text-accent text-xs font-semibold">Refresh</Text>
              </Pressable>
            </View>

            <View className="gap-1.5">
              {cameras.length === 0 ? (
                <Text className="text-muted text-xs">
                  No cameras listed yet. Plug in USB-C webcam and tap Refresh.
                </Text>
              ) : (
                cameras.map((cam) => {
                  const isActive =
                    selectedDeviceId === cam.id ||
                    (selectedDeviceId === '' && stats.activeCameraId === cam.id)
                  return (
                    <Pressable
                      key={cam.id}
                      onPress={() => {
                        setCameraError(null)
                        setSelectedDeviceId(cam.id)
                      }}
                      className={cn(
                        'btn-press flex-row items-center justify-between rounded-xl border px-3 py-2',
                        isActive
                          ? 'bg-accent-soft border-accent'
                          : 'bg-surface border-border'
                      )}
                    >
                      <Text
                        className={cn(
                          'text-xs font-medium flex-1',
                          isActive ? 'text-accent' : 'text-foreground'
                        )}
                      >
                        {cam.name}
                      </Text>
                      <Text className="text-muted text-xs font-mono">
                        {cam.isExternal ? 'USB-C' : cam.position}
                      </Text>
                    </Pressable>
                  )
                })
              )}
            </View>

            <ActionButton
              label={
                lockControls
                  ? `Focus/Exp Lock: ON (${stats.isExposureLocked ? 'Locked' : 'Auto'})`
                  : 'Focus/Exp Lock: OFF'
              }
              onPress={() => setLockControls((v) => !v)}
              variant={lockControls ? 'active' : 'secondary'}
            />
          </View>

          {/* Debug Telemetry & Threshold Tuning */}
          <View className="rounded-2xl bg-background border border-border p-3.5 gap-2">
            <Text className="text-muted text-xs font-semibold uppercase">
              3. Vision Debug
            </Text>

            <View className="flex-row justify-between">
              <Text className="text-muted text-xs">Motion</Text>
              <Text className="text-foreground text-xs font-mono">
                {(stats.motionScore * 100).toFixed(2)}% (thr {(motionThreshold * 100).toFixed(1)}%)
              </Text>
            </View>
            <View className="flex-row justify-between">
              <Text className="text-muted text-xs">Changed Pixels</Text>
              <Text className="text-foreground text-xs font-mono">
                {Math.round(stats.diffPixels)} px (diff thr {diffThreshold})
              </Text>
            </View>

            <View className="flex-row gap-2 pt-1">
              <ActionButton
                label="Diff -"
                onPress={() => setDiffThreshold((v) => Math.max(10, v - 4))}
                className="flex-1"
              />
              <ActionButton
                label="Diff +"
                onPress={() => setDiffThreshold((v) => Math.min(80, v + 4))}
                className="flex-1"
              />
              <ActionButton
                label="Mot -"
                onPress={() =>
                  setMotionThreshold((v) => Math.max(0.004, Number((v - 0.003).toFixed(3))))
                }
                className="flex-1"
              />
              <ActionButton
                label="Mot +"
                onPress={() =>
                  setMotionThreshold((v) => Math.min(0.08, Number((v + 0.003).toFixed(3))))
                }
                className="flex-1"
              />
            </View>

            {visitDarts.length > 0 ? (
              <View className="rounded-xl bg-surface border border-border p-2.5 mt-1 gap-1">
                <Text className="text-muted text-xs font-semibold">Last Detected Dart</Text>
                {(() => {
                  const last = visitDarts[visitDarts.length - 1]
                  if (!last) return null
                  return (
                    <Text className="text-foreground text-xs font-mono">
                      {last.label} ({last.score}) · ({last.xMm.toFixed(1)}, {last.yMm.toFixed(1)}) mm
                      · r={last.rMm.toFixed(1)} · {needsReview(last) ? 'Check tip' : 'Clear'} ·{' '}
                      {Math.round(last.diffPixels)}px
                    </Text>
                  )
                })()}
              </View>
            ) : null}

            {lastTapTest ? (
              <View className="rounded-xl bg-surface border border-border p-2.5 gap-1">
                <Text className="text-muted text-xs font-semibold">Last Tap Probe</Text>
                <Text className="text-accent text-xs font-mono">
                  {lastTapTest.label} ({lastTapTest.score} pts) · ({lastTapTest.xMm.toFixed(1)},{' '}
                  {lastTapTest.yMm.toFixed(1)}) mm
                </Text>
              </View>
            ) : null}
          </View>
          </View>
        </ScrollView>
      </View>
    </View>
  )
}
