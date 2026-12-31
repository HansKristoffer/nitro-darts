import './app.css'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { device } from '@hanskristoffer/nitro-device'
import { showToast } from '@hanskristoffer/nitro-ui'
import { View } from '@nucss/nitro-ui'
import { DartCamera, type DartHitEvent } from 'app-dartcamera'
import { CameraPreviewPane, type CameraPaneMode } from '~/components/CameraPreviewPane'
import { type AppRoute, TopNavBar } from '~/components/TopNavBar'
import {
  addCameraDartToSession,
  addManualDartToSession,
  adjustDartInSession,
  advanceOnBoardClear,
  buildCompletedMatchRecord,
  createMatchSession,
  endTurnInSession,
  evaluateMatch,
  formatModeSummary,
  type MatchSession,
  undoLastDartInSession,
  visitKey,
} from '~/darts/engine'
import {
  loadLiveMatch,
  loadMatches,
  recordCompletedMatch,
  saveLiveMatch,
} from '~/darts/matchStorage'
import {
  addPlayer,
  deletePlayer,
  getPlayerDisplay,
  loadLastConfig,
  loadLastSquad,
  loadPlayers,
  saveLastConfig,
  saveLastSquad,
  updatePlayer,
} from '~/darts/playerStorage'
import type {
  CompletedMatchRecord,
  GameDart,
  MatchConfig,
  Player,
} from '~/darts/types'
import { DARTS_PER_VISIT, type ScoreMultiplier } from '~/darts/visit'
import { useDartCameraController } from '~/hooks/useDartCameraController'
import { CalibrationScreen } from '~/screens/CalibrationScreen'
import { LeaderboardScreen } from '~/screens/LeaderboardScreen'
import { MatchScreen } from '~/screens/MatchScreen'
import { PlaySetupScreen, type SetupStep } from '~/screens/PlaySetupScreen'

/** An abandoned match stops holding the screen on after this long without a dart. */
const KEEP_AWAKE_MS = 30 * 60_000

export function App() {
  const camera = useDartCameraController()

  // Persistent Office Players & Match History
  const [players, setPlayers] = useState<Player[]>(() => loadPlayers())
  const [matches, setMatches] = useState<CompletedMatchRecord[]>(() => loadMatches())
  const [lastSquadIds, setLastSquadIds] = useState<string[]>(() => loadLastSquad())
  const [selectedPlayerIds, setSelectedPlayerIds] = useState<string[]>(() => {
    const existing = new Set(loadPlayers().map((p) => p.id))
    return loadLastSquad().filter((id) => existing.has(id))
  })
  const [draftConfig, setDraftConfig] = useState<Omit<MatchConfig, 'playerIds'>>(() =>
    loadLastConfig()
  )

  // Navigation & Active Match
  const [setupStep, setSetupStep] = useState<SetupStep>('players')
  const [matchSession, setMatchSession] = useState<MatchSession | null>(() => loadLiveMatch())
  const [route, setRoute] = useState<AppRoute>(() => (matchSession ? 'match' : 'play'))
  /** The visit whose darts left the board before the turn was over. */
  const [clearedVisit, setClearedVisit] = useState<string | null>(null)
  const [cameraVisible, setShowMatchCamera] = useState<boolean | null>(null)
  const automaticScoring = camera.isReadyForAutoPlay && camera.autoDetectPref
  const showMatchCamera = cameraVisible ?? automaticScoring

  const matchSessionRef = useRef<MatchSession | null>(matchSession)
  const routeRef = useRef<AppRoute>(route)
  const recordedMatchIdsRef = useRef<Set<string>>(new Set())

  useEffect(() => {
    matchSessionRef.current = matchSession
  }, [matchSession])

  useEffect(() => {
    routeRef.current = route
  }, [route])

  useEffect(() => {
    if (!camera.collectTrainingData) return
    // Keep user edits, manual entries, undo and turn changes alongside the
    // camera timeline. Predictions remain distinct from corrected scores.
    camera.cameraRef.current?.recordTrainingEvent(
      'match_state',
      JSON.stringify({ route, match: matchSession })
    )
  }, [camera.collectTrainingData, camera.cameraRef, matchSession, route])

  const matchSnapshot = useMemo(
    () => (matchSession ? evaluateMatch(matchSession) : null),
    [matchSession]
  )

  const playerMap = useMemo(() => {
    const map = new Map<string, Player>()
    for (const p of players) map.set(p.id, p)
    return map
  }, [players])

  const getPlayerName = useCallback(
    (playerId: string) => {
      const pl = playerMap.get(playerId)
      return pl ? getPlayerDisplay(pl).primary : 'Player'
    },
    [playerMap]
  )

  // Record finished matches automatically to MMKV + update leaderboard immediately
  useEffect(() => {
    if (!matchSession || !matchSnapshot?.isFinished || !matchSnapshot.matchWinnerId) return
    if (recordedMatchIdsRef.current.has(matchSession.id)) return
    recordedMatchIdsRef.current.add(matchSession.id)

    const record = buildCompletedMatchRecord(matchSession, matchSnapshot)
    if (record) {
      const updated = recordCompletedMatch(record)
      setMatches(updated)
      device.notification('success')
      camera.resetCameraVisit()
    }
  }, [matchSession, matchSnapshot, camera])

  // Declared after the recording above, so a finished match reaches the leaderboard before it is let go.
  const matchIsLive = matchSession !== null && !matchSnapshot?.isFinished
  useEffect(() => {
    saveLiveMatch(matchIsLive ? matchSession : null)
  }, [matchIsLive, matchSession])

  // Every dart or turn restarts the clock.
  useEffect(() => {
    if (!matchIsLive && route !== 'camera') return
    DartCamera.setKeepAwake(true)
    const timer = setTimeout(() => DartCamera.setKeepAwake(false), KEEP_AWAKE_MS)
    return () => {
      clearTimeout(timer)
      DartCamera.setKeepAwake(false)
    }
  }, [matchIsLive, matchSession, route])

  // Player roster CRUD
  const handleAddPlayer = useCallback(
    (input: { name: string; nickname?: string; avatarColor: string }): Player => {
      const created = addPlayer(input)
      setPlayers(loadPlayers())
      return created
    },
    []
  )

  const handleUpdatePlayer = useCallback(
    (id: string, patch: { name: string; nickname?: string; avatarColor: string }) => {
      updatePlayer(id, patch)
      setPlayers(loadPlayers())
    },
    []
  )

  const handleDeletePlayer = useCallback((id: string) => {
    deletePlayer(id)
    setPlayers(loadPlayers())
    setSelectedPlayerIds((prev) => prev.filter((pid) => pid !== id))
    setLastSquadIds(loadLastSquad())
  }, [])

  const handleChangeDraftConfig = useCallback((next: Omit<MatchConfig, 'playerIds'>) => {
    setDraftConfig(next)
    saveLastConfig(next)
  }, [])

  // Start / Rematch
  const startMatchWithConfig = useCallback(
    (config: MatchConfig) => {
      saveLastSquad(config.playerIds)
      setLastSquadIds(config.playerIds)
      const session = createMatchSession(config)
      matchSessionRef.current = session
      setMatchSession(session)
      camera.resetCameraVisit()
      setRoute('match')
    },
    [camera]
  )

  const handleStartMatch = useCallback(() => {
    if (selectedPlayerIds.length === 0) return
    startMatchWithConfig({
      ...draftConfig,
      playerIds: [...selectedPlayerIds],
    })
  }, [draftConfig, selectedPlayerIds, startMatchWithConfig])

  const handleRematch = useCallback(() => {
    if (!matchSession) return
    startMatchWithConfig({
      ...matchSession.config,
      seed: undefined,
    })
  }, [matchSession, startMatchWithConfig])

  // Camera Auto-Detection Callbacks wired straight into the Game Engine
  const handleCameraDartDetected = useCallback(
    (hit: DartHitEvent) => {
      if (routeRef.current === 'camera') {
        showToast({
          title: `Detected ${hit.label}`,
          description: `${hit.score} pts · r=${hit.rMm.toFixed(1)} mm`,
          durationMs: 1800,
        })
        return
      }

      if (routeRef.current !== 'match') return
      const cur = matchSessionRef.current
      if (!cur) return

      const prevSnap = evaluateMatch(cur)
      if (prevSnap.isFinished || prevSnap.awaitingTurnAdvance) return

      const nextSession = addCameraDartToSession(cur, hit)
      if (nextSession === cur) return

      matchSessionRef.current = nextSession
      setMatchSession(nextSession)

      const nextSnap = evaluateMatch(nextSession)
      if (nextSnap.isFinished || nextSnap.legJustWonBy) {
        device.notification('success')
      } else if (nextSnap.currentVisitBust) {
        device.notification('warning')
      } else {
        device.impact('medium')
      }

      // If Dart 1 or 2 was corrected earlier in this visit and the visit is now complete,
      // auto-save the complete 3-dart frame to Photos for vision evaluation.
      if (
        nextSession.currentVisitDarts.some((d) => d.corrected) &&
        (nextSession.currentVisitDarts.length >= DARTS_PER_VISIT || nextSnap.awaitingTurnAdvance || nextSnap.isFinished)
      ) {
        void camera.saveEvalPhoto({
          darts: nextSession.currentVisitDarts,
          reason: 'auto',
          gameMode: formatModeSummary(nextSession.config),
          playerName: getPlayerName(nextSnap.currentPlayerId),
        })
      }
    },
    [camera, getPlayerName]
  )

  const handleCameraBoardCleared = useCallback(() => {
    if (routeRef.current !== 'match') return
    const cur = matchSessionRef.current
    if (!cur) return

    const snap = evaluateMatch(cur)
    if (snap.isFinished) return

    // A fallen dart and early retrieval can look identical to one camera.
    const advanced = advanceOnBoardClear(cur)
    if (advanced === cur) {
      // The match screen counts down to the next player unless another dart lands.
      if (cur.currentVisitDarts.length > 0) setClearedVisit(visitKey(cur))
      return
    }

    // Save any pending corrected visit before advancing
    if (cur.currentVisitDarts.some((d) => d.corrected)) {
      void camera.saveEvalPhoto({
        darts: cur.currentVisitDarts,
        reason: 'auto',
        gameMode: formatModeSummary(cur.config),
        playerName: getPlayerName(snap.currentPlayerId),
      })
    }

    matchSessionRef.current = advanced
    setMatchSession(advanced)
    device.impact('light')
  }, [camera, getPlayerName])

  // Manual Dart Entry, Score Adjustment (with auto Photos eval export!), Turn Advance, Undo
  const handleManualDart = useCallback((segment: number, multiplier: ScoreMultiplier) => {
    setMatchSession((prev) => {
      if (!prev) return prev
      const next = addManualDartToSession(prev, segment, multiplier)
      matchSessionRef.current = next
      return next
    })
  }, [])

  const handleAdjustDart = useCallback(
    (
      target: { turnIndex: number | null; slotIndex: number },
      segment: number,
      multiplier: ScoreMultiplier
    ) => {
      const cur = matchSessionRef.current
      if (!cur) return

      const next = adjustDartInSession(cur, target, segment, multiplier)
      matchSessionRef.current = next
      setMatchSession(next)

      const updatedDarts: readonly GameDart[] =
        target.turnIndex === null
          ? next.currentVisitDarts
          : (next.turns[target.turnIndex]?.darts ?? [])

      const edited = updatedDarts[target.slotIndex]
      if (camera.collectTrainingData && edited?.detected) {
        camera.cameraRef.current?.recordCorrection(edited.detected.id, edited.label)
      }

      const hasCameraCorrection = updatedDarts.some(
        (d) => d.source === 'camera' && d.corrected
      )

      // Whenever a camera misread is adjusted, automatically save the board photo
      // (untouched raw frame + detected vs corrected metadata) to iPad Photos!
      if (hasCameraCorrection) {
        const snap = evaluateMatch(next)
        const pid =
          target.turnIndex === null
            ? snap.currentPlayerId
            : (next.turns[target.turnIndex]?.playerId ?? snap.currentPlayerId)
        void camera.saveEvalPhoto({
          darts: updatedDarts,
          reason: 'auto',
          gameMode: formatModeSummary(next.config),
          playerName: getPlayerName(pid),
        })
      }
    },
    [camera, getPlayerName]
  )

  const handleAdvanceTurn = useCallback(() => {
    setMatchSession((prev) => {
      if (!prev) return prev
      const next = endTurnInSession(prev)
      matchSessionRef.current = next
      return next
    })
    camera.resetCameraVisit()
  }, [camera])

  /** The board is already empty here, so the camera has nothing to forget. */
  const handleClearedTurnOver = useCallback(() => {
    const cur = matchSessionRef.current
    if (!cur || visitKey(cur) !== clearedVisit) return
    const next = endTurnInSession(cur)
    matchSessionRef.current = next
    setMatchSession(next)
    device.impact('light')
  }, [clearedVisit])

  const handleUndoDart = useCallback(() => {
    setMatchSession((prev) => {
      if (!prev) return prev
      const next = undoLastDartInSession(prev)
      matchSessionRef.current = next
      return next
    })
  }, [])

  const handleSaveEvalPhotoManual = useCallback(
    (darts: readonly GameDart[], playerName: string) => {
      const cur = matchSessionRef.current
      void camera.saveEvalPhoto({
        darts,
        reason: 'manual',
        gameMode: cur ? formatModeSummary(cur.config) : undefined,
        playerName,
      })
    },
    [camera]
  )

  const handleEndMatchEarly = useCallback(() => {
    matchSessionRef.current = null
    setMatchSession(null)
    camera.resetCameraVisit()
    setRoute('play')
  }, [camera])

  const cameraPaneMode: CameraPaneMode =
    route === 'camera'
      ? 'full'
      : route === 'match' && showMatchCamera && matchSnapshot && !matchSnapshot.isFinished
        ? 'compact'
        : 'hidden'

  const autoDetectActive =
    camera.autoDetectPref && !camera.orienting20 && !camera.calibrating &&
    ((route === 'match' && matchIsLive) || route === 'camera')

  return (
    <View className="flex flex-col flex-1 min-h-0 h-full bg-background pt-safe pb-safe">
      {/* Persistent Top Navigation Bar — 1-tap switching across every screen */}
      <TopNavBar
        route={route}
        onSelectRoute={(nextRoute) => {
          device.selection()
          setRoute(nextRoute)
        }}
        hasActiveMatch={matchIsLive}
        cameraStats={camera.stats}
        cameraPermission={camera.permission}
        isCameraReady={camera.isReadyForAutoPlay}
      />

      {/* Main Workspace: Child 0 is ALWAYS the persistent CameraPreviewPane so the USB-C session never resets */}
      <View className="flex flex-1 flex-row min-h-0 h-0 overflow-hidden">
        <CameraPreviewPane
          camera={camera}
          mode={cameraPaneMode}
          autoDetectActive={autoDetectActive}
          onDartDetected={handleCameraDartDetected}
          onBoardCleared={handleCameraBoardCleared}
          onOpenFullCalibration={() => setRoute('camera')}
        />

        {/* Child 1: Active Screen */}
        {route === 'camera' ? (
          <CalibrationScreen
            camera={camera}
            hasActiveMatch={matchIsLive}
            onReturnToMatch={() => setRoute('match')}
            onGoToPlay={() => setRoute('play')}
          />
        ) : route === 'match' && matchSnapshot ? (
          <View className="flex flex-col flex-1 min-h-0">
            <MatchScreen
              snapshot={matchSnapshot}
              players={players}
              isCameraReady={automaticScoring}
              showMatchCamera={showMatchCamera}
              onToggleMatchCamera={() => setShowMatchCamera(!showMatchCamera)}
              onOpenCalibration={() => setRoute('camera')}
              onManualDart={handleManualDart}
              onAdjustDart={handleAdjustDart}
              boardClearedEarly={matchSession !== null && visitKey(matchSession) === clearedVisit}
              onStillThrowing={() => setClearedVisit(null)}
              onClearedTurnOver={handleClearedTurnOver}
              onAdvanceTurn={handleAdvanceTurn}
              onUndoDart={handleUndoDart}
              onSaveEvalPhotoManual={handleSaveEvalPhotoManual}
              savingPhoto={camera.savingPhoto}
              onRematch={handleRematch}
              onNewGame={() => {
                setRoute('play')
                setSetupStep('mode')
              }}
              onOpenLeaderboard={() => setRoute('leaderboard')}
              onEndMatchEarly={handleEndMatchEarly}
            />
          </View>
        ) : route === 'leaderboard' ? (
          <View className="flex flex-col flex-1 min-h-0">
            <LeaderboardScreen
              players={players}
              matches={matches}
              onStartNewGame={() => {
                setRoute('play')
                setSetupStep('players')
              }}
            />
          </View>
        ) : (
          <View className="flex flex-col flex-1 min-h-0">
            <PlaySetupScreen
              players={players}
              selectedPlayerIds={selectedPlayerIds}
              matches={matches}
              lastSquadIds={lastSquadIds}
              step={setupStep}
              onChangeStep={setSetupStep}
              onChangeSelectedPlayers={setSelectedPlayerIds}
              onAddPlayer={handleAddPlayer}
              onUpdatePlayer={handleUpdatePlayer}
              onDeletePlayer={handleDeletePlayer}
              draftConfig={draftConfig}
              onChangeDraftConfig={handleChangeDraftConfig}
              onStartMatch={handleStartMatch}
            />
          </View>
        )}
      </View>
    </View>
  )
}
