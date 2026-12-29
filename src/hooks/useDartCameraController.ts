import { useCallback, useEffect, useRef, useState } from 'react'
import { showToast } from '@hanskristoffer/nitro-ui'
import {
  type CalibrationPoint,
  type CameraDebugStats,
  type CameraDeviceInfo,
  DartCamera,
  type DartCameraView,
  type DartHitEvent,
} from 'app-dartcamera'
import {
  loadCameraCalibration,
  saveCameraCalibration,
} from '~/darts/calibrationStorage'
import { CALIBRATION_WIRE_STEPS } from '~/darts/scoring'
import {
  buildEvalPhotoPayloadFromDarts,
  type EvalDartEntry,
} from '~/darts/visit'

export const DEFAULT_CAMERA_STATS: CameraDebugStats = {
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

export interface DartCameraController {
  cameraRef: React.RefObject<DartCameraView | null>
  permission: string
  cameras: CameraDeviceInfo[]
  selectedDeviceId: string
  selectCamera: (id: string) => void
  refreshCameras: () => void
  stats: CameraDebugStats
  cameraError: string | null
  statusMessage: string
  showOverlay: boolean
  setShowOverlay: (v: boolean | ((prev: boolean) => boolean)) => void
  autoDetectPref: boolean
  setAutoDetectPref: (v: boolean | ((prev: boolean) => boolean)) => void
  autoRealignEnabled: boolean
  setAutoRealignEnabled: (v: boolean | ((prev: boolean) => boolean)) => void
  lockControls: boolean
  setLockControls: (v: boolean | ((prev: boolean) => boolean)) => void
  autoSaveFixes: boolean
  setAutoSaveFixes: (v: boolean | ((prev: boolean) => boolean)) => void
  diffThreshold: number
  setDiffThreshold: (v: number | ((prev: number) => number)) => void
  motionThreshold: number
  setMotionThreshold: (v: number | ((prev: number) => number)) => void
  calibrating: boolean
  calibrationDraft: CalibrationPoint[]
  startManualCalibration: () => void
  cancelCalibration: () => void
  runAutoCalibrate: () => Promise<void>
  runCaptureReference: () => Promise<boolean>
  runDetectNow: () => Promise<boolean>
  resetCameraVisit: () => void
  savingPhoto: boolean
  savedPhotoCount: number
  lastSavedNotice: string | null
  lastRealignNotice: string | null
  lastTapTest: DartHitEvent | null
  isReadyForAutoPlay: boolean
  saveEvalPhoto: (params: {
    darts: readonly EvalDartEntry[]
    reason: 'manual' | 'auto'
    gameMode?: string
    playerName?: string
  }) => Promise<boolean>
  handleTapPoint: (normX: number, normY: number) => void
  handleCalibrationUpdated: (points: CalibrationPoint[], driftPx: number) => void
  handleDebugStats: (next: CameraDebugStats) => void
  handleCameraError: (msg: string) => void
}

export function useDartCameraController(): DartCameraController {
  const cameraRef = useRef<DartCameraView | null>(null)

  const [permission, setPermission] = useState<string>('checking')
  const [cameras, setCameras] = useState<CameraDeviceInfo[]>([])
  const [selectedDeviceId, setSelectedDeviceId] = useState<string>('')
  const [stats, setStats] = useState<CameraDebugStats>(DEFAULT_CAMERA_STATS)
  const [cameraError, setCameraError] = useState<string | null>(null)
  const [statusMessage, setStatusMessage] = useState<string>(
    'Connect your USB-C webcam, calibrate the 4 wires, then capture an empty board.'
  )

  const [showOverlay, setShowOverlay] = useState<boolean>(true)
  const [autoDetectPref, setAutoDetectPref] = useState<boolean>(true)
  const [autoRealignEnabled, setAutoRealignEnabled] = useState<boolean>(true)
  const [lockControls, setLockControls] = useState<boolean>(true)
  const [autoSaveFixes, setAutoSaveFixes] = useState<boolean>(true)
  const [diffThreshold, setDiffThreshold] = useState<number>(28)
  const [motionThreshold, setMotionThreshold] = useState<number>(0.015)

  const [calibrating, setCalibrating] = useState<boolean>(false)
  const [calibrationDraft, setCalibrationDraft] = useState<CalibrationPoint[]>([])
  const [savingPhoto, setSavingPhoto] = useState<boolean>(false)
  const [savedPhotoCount, setSavedPhotoCount] = useState<number>(0)
  const [lastSavedNotice, setLastSavedNotice] = useState<string | null>(null)
  const [lastRealignNotice, setLastRealignNotice] = useState<string | null>(null)
  const [lastTapTest, setLastTapTest] = useState<DartHitEvent | null>(null)

  const lastSavedSignatureRef = useRef<string>('')
  const restoredForCameraRef = useRef<string>('')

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
        setPermission('unavailable')
        setCameraError(String(err))
      }
    }
    void initCameraAccess()
    return () => {
      active = false
    }
  }, [refreshCameras])

  // Auto-restore saved calibration once per camera activation so the office iPad is ready daily.
  useEffect(() => {
    if (stats.isCalibrated || !stats.activeCameraId) return
    setCalibrating(false)
    setCalibrationDraft([])
    setLastTapTest(null)

    if (restoredForCameraRef.current !== stats.activeCameraId && cameraRef.current) {
      restoredForCameraRef.current = stats.activeCameraId
      const saved = loadCameraCalibration({
        cameraId: stats.activeCameraId,
        cameraName: stats.activeCameraName,
      })
      if (saved && cameraRef.current.setCalibrationPoints(saved.points)) {
        setLastRealignNotice('Restored saved calibration')
        setStatusMessage(
          `Restored calibration for ${stats.activeCameraName}. Verify the grid or capture empty board.`
        )
        return
      }
    }

    setStatusMessage('Calibrate the 4 wires for this camera, then capture an empty board.')
  }, [stats.activeCameraId, stats.activeCameraName, stats.isCalibrated])

  const selectCamera = useCallback((id: string) => {
    setCameraError(null)
    restoredForCameraRef.current = ''
    setSelectedDeviceId(id)
  }, [])

  const handleCalibrationUpdated = useCallback(
    (points: CalibrationPoint[], driftPx: number) => {
      if (points.length === 4 && (stats.activeCameraId || stats.activeCameraName)) {
        saveCameraCalibration({
          cameraId: stats.activeCameraId,
          cameraName: stats.activeCameraName,
          points,
        })
      }
      const msg =
        driftPx >= 0.5
          ? `Auto-realigned (+${driftPx.toFixed(1)} px)`
          : 'Calibration verified on empty board'
      setLastRealignNotice(msg)
      if (driftPx >= 0.5) {
        setStatusMessage(
          `Camera shifted ${driftPx.toFixed(1)} px — grid & empty board automatically re-aligned.`
        )
      }
    },
    [stats.activeCameraId, stats.activeCameraName]
  )

  const saveEvalPhoto = useCallback(
    async (params: {
      darts: readonly EvalDartEntry[]
      reason: 'manual' | 'auto'
      gameMode?: string
      playerName?: string
    }): Promise<boolean> => {
      const view = cameraRef.current
      if (!view || params.darts.length === 0) return false
      if (params.reason === 'auto' && !autoSaveFixes) return false

      const signature = params.darts
        .map((d) => `${d.detected?.id ?? d.slot}:${d.detected?.label ?? d.label}->${d.label}`)
        .join('|')
      if (params.reason === 'auto' && signature === lastSavedSignatureRef.current) {
        return false
      }

      setSavingPhoto(true)
      try {
        const calibration = view.getCalibrationPoints()
        const { caption, metadataJson } = buildEvalPhotoPayloadFromDarts({
          darts: params.darts,
          calibration,
          cameraName: stats.activeCameraName,
          resolutionWidth: stats.resolutionWidth,
          resolutionHeight: stats.resolutionHeight,
          gameMode: params.gameMode,
          playerName: params.playerName,
        })
        const ok = await view.saveVisitPhoto(caption, metadataJson)
        if (ok) {
          lastSavedSignatureRef.current = signature
          setSavedPhotoCount((c) => c + 1)
          const hasFix = params.darts.some((d) => d.corrected)
          const tag = hasFix ? 'Eval photo saved' : 'Board photo saved'
          setLastSavedNotice(`${tag} to Photos`)
          setStatusMessage(`${tag} to iPad Photos with calibration & score metadata.`)
          showToast({
            title: tag,
            description: hasFix
              ? params.darts
                  .filter((d) => d.corrected)
                  .map((d) => `${d.detected?.label ?? '?'} → ${d.label}`)
                  .join(' · ')
              : 'Saved to Photos for vision eval',
            variant: 'success',
            durationMs: 2800,
          })
          return true
        }
        setStatusMessage('Could not save to Photos — allow Photos access in iPadOS Settings.')
        return false
      } catch (err) {
        setStatusMessage(`Save photo error: ${String(err)}`)
        return false
      } finally {
        setSavingPhoto(false)
      }
    },
    [autoSaveFixes, stats.activeCameraName, stats.resolutionWidth, stats.resolutionHeight]
  )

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
        if (ok) {
          const refined = cameraRef.current?.getCalibrationPoints() ?? nextPoints
          saveCameraCalibration({
            cameraId: stats.activeCameraId,
            cameraName: stats.activeCameraName,
            points: refined.length === 4 ? refined : nextPoints,
          })
          setLastRealignNotice('Saved 4-wire calibration')
          showToast({
            title: 'Board calibrated',
            description: 'Now capture an empty board to arm auto-scoring.',
            variant: 'success',
          })
        }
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
    [calibrating, calibrationDraft, stats.activeCameraId, stats.activeCameraName, stats.isCalibrated]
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

  const cancelCalibration = useCallback(() => {
    setCalibrating(false)
    setCalibrationDraft([])
    setStatusMessage('Calibration canceled.')
  }, [])

  const runAutoCalibrate = useCallback(async () => {
    if (!cameraRef.current) return
    setCalibrating(false)
    setCalibrationDraft([])
    setStatusMessage('Scanning red & green scoring rings...')
    try {
      const pts = await cameraRef.current.autoCalibrateBoard()
      if (pts.length === 4) {
        saveCameraCalibration({
          cameraId: stats.activeCameraId,
          cameraName: stats.activeCameraName,
          points: pts,
        })
        setLastTapTest(null)
        setLastRealignNotice('Saved auto-ring calibration')
        setStatusMessage(
          'Auto rings locked! Tap single 20 to verify S20, then tap Capture Empty Board.'
        )
      } else {
        setStatusMessage(
          'Could not auto-detect all rings. Use Calibrate 4 Wires to tap the 4 wire edges.'
        )
      }
    } catch (err) {
      setStatusMessage(`Auto-calibrate error: ${String(err)}`)
    }
  }, [stats.activeCameraId, stats.activeCameraName])

  const runCaptureReference = useCallback(async (): Promise<boolean> => {
    if (!cameraRef.current) return false
    setStatusMessage('Hold still — averaging 8 empty-board frames...')
    try {
      const ok = await cameraRef.current.captureReference()
      if (ok) {
        setStatusMessage('Empty board armed! Auto-scoring is ready.')
        showToast({
          title: 'Board armed',
          description: 'Camera is ready to auto-score throws.',
          variant: 'success',
          durationMs: 2200,
        })
      } else {
        setStatusMessage('Reference capture canceled.')
      }
      return ok
    } catch (err) {
      setStatusMessage(`Capture failed: ${String(err)}`)
      return false
    }
  }, [])

  const runDetectNow = useCallback(async (): Promise<boolean> => {
    if (!cameraRef.current) return false
    setStatusMessage('Running manual dart detection against baseline...')
    try {
      const found = await cameraRef.current.detectNow()
      if (!found) {
        setStatusMessage('No new dart found. Lower Diff Threshold or check empty-board reference.')
      }
      return found
    } catch (err) {
      setStatusMessage(`Detect error: ${String(err)}`)
      return false
    }
  }, [])

  const resetCameraVisit = useCallback(() => {
    cameraRef.current?.resetVisit()
  }, [])

  const handleDebugStats = useCallback((next: CameraDebugStats) => {
    setStats(next)
  }, [])

  const handleCameraError = useCallback((msg: string) => {
    setCameraError(msg)
  }, [])

  const isReadyForAutoPlay = permission === 'authorized' && stats.isCalibrated && stats.hasReference

  return {
    cameraRef,
    permission,
    cameras,
    selectedDeviceId,
    selectCamera,
    refreshCameras,
    stats,
    cameraError,
    statusMessage,
    showOverlay,
    setShowOverlay,
    autoDetectPref,
    setAutoDetectPref,
    autoRealignEnabled,
    setAutoRealignEnabled,
    lockControls,
    setLockControls,
    autoSaveFixes,
    setAutoSaveFixes,
    diffThreshold,
    setDiffThreshold,
    motionThreshold,
    setMotionThreshold,
    calibrating,
    calibrationDraft,
    startManualCalibration,
    cancelCalibration,
    runAutoCalibrate,
    runCaptureReference,
    runDetectNow,
    resetCameraVisit,
    savingPhoto,
    savedPhotoCount,
    lastSavedNotice,
    lastRealignNotice,
    lastTapTest,
    isReadyForAutoPlay,
    saveEvalPhoto,
    handleTapPoint,
    handleCalibrationUpdated,
    handleDebugStats,
    handleCameraError,
  }
}
