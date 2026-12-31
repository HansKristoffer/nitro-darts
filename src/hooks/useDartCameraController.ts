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
  loadTrainingCollectionPreference,
  saveCameraCalibration,
  saveTrainingCollectionPreference,
} from '~/darts/calibrationStorage'
import { CALIBRATION_WIRE_STEPS, rotateCalibrationAnchors } from '~/darts/scoring'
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
  collectTrainingData: boolean
  setCollectTrainingData: (value: boolean) => void
  autoSaveFixes: boolean
  setAutoSaveFixes: (v: boolean | ((prev: boolean) => boolean)) => void
  diffThreshold: number
  setDiffThreshold: (v: number | ((prev: number) => number)) => void
  motionThreshold: number
  setMotionThreshold: (v: number | ((prev: number) => number)) => void
  calibrating: boolean
  orienting20: boolean
  calibrationDraft: CalibrationPoint[]
  startManualCalibration: () => void
  cancelCalibration: () => void
  cancelOrient20: () => void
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
  saveDebugPhoto: (kind: 'live' | 'empty') => Promise<boolean>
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
  const [collectTrainingData, setCollectTrainingData] = useState(loadTrainingCollectionPreference)
  useEffect(() => {
    saveTrainingCollectionPreference(collectTrainingData)
  }, [collectTrainingData])
  const [autoSaveFixes, setAutoSaveFixes] = useState<boolean>(true)
  const [diffThreshold, setDiffThreshold] = useState<number>(28)
  const [motionThreshold, setMotionThreshold] = useState<number>(0.015)

  const [calibrating, setCalibrating] = useState<boolean>(false)
  const [orienting20, setOrienting20] = useState<boolean>(false)
  const [calibrationDraft, setCalibrationDraft] = useState<CalibrationPoint[]>([])
  const [savingPhoto, setSavingPhoto] = useState<boolean>(false)
  const [savedPhotoCount, setSavedPhotoCount] = useState<number>(0)
  const [lastSavedNotice, setLastSavedNotice] = useState<string | null>(null)
  const [lastRealignNotice, setLastRealignNotice] = useState<string | null>(null)
  const [lastTapTest, setLastTapTest] = useState<DartHitEvent | null>(null)

  const lastSavedSignatureRef = useRef<string>('')
  const restoredForCameraRef = useRef<string>('')
  const unreadNotifiedRef = useRef(false)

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
      if (orienting20) return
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
    [orienting20, stats.activeCameraId, stats.activeCameraName]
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

  const saveDebugPhoto = useCallback(
    async (kind: 'live' | 'empty'): Promise<boolean> => {
      const view = cameraRef.current
      if (!view) return false

      setSavingPhoto(true)
      try {
        const calibration = view.getCalibrationPoints()
        const tag = kind === 'empty' ? 'Empty Ref' : 'Live Frame'
        const caption = `NitroDarts Debug · ${tag} · ${stats.detectorState} · diff=${Math.round(stats.diffPixels)}px (thr=${diffThreshold})`
        const metadataJson = JSON.stringify({
          schema: 'nitro-darts-debug-v1',
          kind: kind === 'empty' ? 'debug_empty' : 'debug_live',
          capturedAt: new Date().toISOString(),
          cameraName: stats.activeCameraName,
          resolution: {
            width: Math.round(stats.resolutionWidth),
            height: Math.round(stats.resolutionHeight),
          },
          calibrationAnchors: calibration,
          detectorState: stats.detectorState,
          diffPixels: Math.round(stats.diffPixels),
          diffThreshold,
          motionScore: Number(stats.motionScore.toFixed(4)),
          motionThreshold,
          hasReference: stats.hasReference,
        })
        const ok = await view.saveVisitPhoto(caption, metadataJson)
        if (ok) {
          setSavedPhotoCount((c) => c + 1)
          setLastSavedNotice(`${tag} saved to Photos`)
          setStatusMessage(`${tag} exported to iPad Photos with raw frame + calibration EXIF.`)
          showToast({
            title: `${tag} saved`,
            description: 'Exported untouched raw frame + calibration JSON to Photos.',
            variant: 'success',
            durationMs: 2400,
          })
          return true
        }
        setStatusMessage(
          kind === 'empty'
            ? 'No empty reference captured yet (or Photos access denied).'
            : 'Could not save to Photos — allow Photos access in iPadOS Settings.'
        )
        return false
      } catch (err) {
        setStatusMessage(`Save debug photo error: ${String(err)}`)
        return false
      } finally {
        setSavingPhoto(false)
      }
    },
    [
      stats.activeCameraName,
      stats.resolutionWidth,
      stats.resolutionHeight,
      stats.detectorState,
      stats.diffPixels,
      stats.motionScore,
      stats.hasReference,
      diffThreshold,
      motionThreshold,
    ]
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

      if (orienting20 && cameraRef.current) {
        const probe = cameraRef.current.scoreNormalizedPoint(normX, normY)
        if (probe.rMm <= 16 || probe.rMm > 170) {
          setStatusMessage('Tap inside the 20 scoring bed (between bull and double wire).')
          return
        }
        // Auto Rings has 10-fold color symmetry (every 36° = 2 sectors).
        const steps36 = ((Math.round(probe.angleDeg / 36) % 10) + 10) % 10
        const deltaDeg = steps36 * 36
        const currentAnchors = cameraRef.current.getCalibrationPoints()
        let finalAnchors = currentAnchors
        if (deltaDeg !== 0) {
          const rotated = rotateCalibrationAnchors(currentAnchors, deltaDeg)
          if (rotated && cameraRef.current.setCalibrationPoints(rotated)) {
            const refined = cameraRef.current.getCalibrationPoints()
            finalAnchors = refined.length === 4 ? refined : rotated
          }
        }
        const verified = cameraRef.current.scoreNormalizedPoint(normX, normY)
        if (verified.segment !== 20 || finalAnchors.length !== 4) {
          setStatusMessage('Could not verify sector 20. Tap the middle of the 20 bed again.')
          return
        }
        saveCameraCalibration({
          cameraId: stats.activeCameraId,
          cameraName: stats.activeCameraName,
          points: finalAnchors,
        })
        setLastTapTest(verified)
        setOrienting20(false)
        setLastRealignNotice(
          deltaDeg === 0 ? 'Auto-ring oriented (0°)' : `Auto-ring oriented (+${deltaDeg}°)`
        )
        setStatusMessage(
          `Orientation locked (${verified.label})! Now tap Capture Empty Board.`
        )
        showToast({
          title: `20 locked (${verified.label})`,
          description: 'Now tap Capture Empty Board to arm auto-scoring.',
          variant: 'success',
          durationMs: 2400,
        })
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
    [
      calibrating,
      orienting20,
      calibrationDraft,
      stats.activeCameraId,
      stats.activeCameraName,
      stats.isCalibrated,
    ]
  )

  const startManualCalibration = useCallback(() => {
    setOrienting20(false)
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
    setOrienting20(false)
    setCalibrationDraft([])
    setStatusMessage('Calibration canceled.')
  }, [])

  const cancelOrient20 = useCallback(() => {
    setOrienting20(false)
    setStatusMessage('Using this orientation for this session only. Verify the grid before capturing.')
  }, [])

  const runAutoCalibrate = useCallback(async () => {
    if (!cameraRef.current) return
    setCalibrating(false)
    setOrienting20(false)
    setCalibrationDraft([])
    setStatusMessage('Scanning red & green scoring rings...')
    try {
      const pts = await cameraRef.current.autoCalibrateBoard()
      if (pts.length === 4) {
        setLastTapTest(null)
        setOrienting20(true)
        setLastRealignNotice('Rings locked — tap 20 to orient')
        setStatusMessage(
          'Rings locked! Tap anywhere inside the 20 bed to set board orientation.'
        )
      } else {
        setStatusMessage(
          'Could not auto-detect all rings. Use 4-Wire to tap the 4 wire edges.'
        )
      }
    } catch (err) {
      setStatusMessage(`Auto-calibrate error: ${String(err)}`)
    }
  }, [])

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
        const msg = 'No new dart found. Try Recapture Empty Board or lower Diff Threshold.'
        setStatusMessage(msg)
        showToast({
          title: 'No dart detected',
          description: 'Try Recapture Empty Board or lower Diff Threshold.',
          variant: 'default',
          durationMs: 2400,
        })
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
    // The engine re-checks a hidden dart every few seconds. Tell the players once per throw.
    if (next.detectorState === 'unread_dart') {
      if (!unreadNotifiedRef.current) {
        unreadNotifiedRef.current = true
        showToast({
          title: "Can't see where that dart landed",
          description: 'Another dart is in the way. Enter the score, or pull the front dart to reveal it.',
          durationMs: 4500,
        })
      }
    } else if (next.detectorState !== 'settling') {
      unreadNotifiedRef.current = false
    }
  }, [])

  const handleCameraError = useCallback((msg: string) => {
    setCameraError(msg)
  }, [])

  const isReadyForAutoPlay = permission === 'authorized' && !orienting20 && !calibrating && stats.isCalibrated && stats.hasReference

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
    collectTrainingData,
    setCollectTrainingData,
    autoSaveFixes,
    setAutoSaveFixes,
    diffThreshold,
    setDiffThreshold,
    motionThreshold,
    setMotionThreshold,
    calibrating,
    orienting20,
    calibrationDraft,
    startManualCalibration,
    cancelCalibration,
    cancelOrient20,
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
    saveDebugPhoto,
    handleTapPoint,
    handleCalibrationUpdated,
    handleDebugStats,
    handleCameraError,
  }
}
