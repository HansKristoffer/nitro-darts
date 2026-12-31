import { useEffect, useMemo, useRef, useState } from 'react'
import { device } from '@hanskristoffer/nitro-device'
import { cn, Pressable } from '@hanskristoffer/nitro-kit'
import dartArt from '~/assets/dart.png'
import { Display, Mascot, modeArt } from '~/components/Arcade'
import cup from '~/assets/cup.png'
import confetti from '~/assets/confetti.png'
import { Image, ScrollView, Text, View } from '@nucss/nitro-ui'
import { ActionButton } from '~/components/ActionButton'
import { DartScoreEditor } from '~/components/DartScoreEditor'
import { PlayerBadge } from '~/components/PlayerBadge'
import { getCheckoutSuggestion } from '~/darts/checkouts'
import { formatModeSummary } from '~/darts/engine'
import { getPlayerDisplay } from '~/darts/playerStorage'
import {
  CRICKET_TARGETS,
  type GameDart,
  type MatchSnapshot,
  type Player,
  type TurnRecord,
} from '~/darts/types'
import { DARTS_PER_VISIT, type ScoreMultiplier } from '~/darts/visit'

const needsReview = (dart: GameDart) =>
  dart.source === 'camera' && !dart.corrected && (dart.detected?.confidence ?? 1) < 0.7

/** Long enough to throw again after a dart fell out, short enough not to hold up the next player. */
const NEXT_PLAYER_SECONDS = 8

export interface MatchScreenProps {
  snapshot: MatchSnapshot
  players: readonly Player[]
  isCameraReady: boolean
  showMatchCamera: boolean
  onToggleMatchCamera: () => void
  onOpenCalibration: () => void
  onManualDart: (segment: number, multiplier: ScoreMultiplier) => void
  onAdjustDart: (
    target: { turnIndex: number | null; slotIndex: number },
    segment: number,
    multiplier: ScoreMultiplier
  ) => void
  /** The darts were pulled, or fell out, before the turn was over. */
  boardClearedEarly: boolean
  onStillThrowing: () => void
  onClearedTurnOver: () => void
  onAdvanceTurn: () => void
  onUndoDart: () => void
  onSaveEvalPhotoManual: (darts: readonly GameDart[], playerName: string) => void
  savingPhoto: boolean
  onRematch: () => void
  onNewGame: () => void
  onOpenLeaderboard: () => void
  onEndMatchEarly: () => void
}

function cricketMarkSymbol(marks: number): string {
  if (marks <= 0) return '·'
  if (marks === 1) return '/'
  if (marks === 2) return 'X'
  return '⊗'
}

export function MatchScreen({
  snapshot,
  players,
  isCameraReady,
  showMatchCamera,
  onToggleMatchCamera,
  onOpenCalibration,
  onManualDart,
  onAdjustDart,
  boardClearedEarly,
  onStillThrowing,
  onClearedTurnOver,
  onAdvanceTurn,
  onUndoDart,
  onSaveEvalPhotoManual,
  savingPhoto,
  onRematch,
  onNewGame,
  onOpenLeaderboard,
  onEndMatchEarly,
}: MatchScreenProps) {
  const [editingTarget, setEditingTarget] = useState<{
    turnIndex: number | null
    slotIndex: number
  } | null>(null)
  // Until someone picks, the keypad is there exactly when the camera is not.
  const [manualPad, setManualPad] = useState<boolean | null>(null)
  const showManualPad = manualPad ?? !isCameraReady

  // Fixing a score holds the countdown, and the full time starts again afterwards.
  const countingDown = boardClearedEarly && !editingTarget
  const [secondsLeft, setSecondsLeft] = useState(NEXT_PLAYER_SECONDS)
  const clearedTurnOverRef = useRef(onClearedTurnOver)
  useEffect(() => {
    clearedTurnOverRef.current = onClearedTurnOver
  }, [onClearedTurnOver])
  useEffect(() => {
    if (!countingDown) return
    setSecondsLeft(NEXT_PLAYER_SECONDS)
    const endsAt = Date.now() + NEXT_PLAYER_SECONDS * 1000
    const timer = setInterval(() => {
      const left = Math.ceil((endsAt - Date.now()) / 1000)
      if (left > 0) return setSecondsLeft(left)
      clearInterval(timer)
      clearedTurnOverRef.current()
    }, 250)
    return () => clearInterval(timer)
  }, [countingDown])

  const playerMap = useMemo(() => {
    const map = new Map<string, Player>()
    for (const p of players) map.set(p.id, p)
    return map
  }, [players])

  const getPlayer = (id: string): Player =>
    playerMap.get(id) ?? {
      id,
      name: 'Player',
      avatarColor: '#f59e0b',
      createdAt: '',
    }

  const currentPlayer = getPlayer(snapshot.currentPlayerId)
  const currentDisplay = getPlayerDisplay(currentPlayer)
  const modeSummary = useMemo(() => formatModeSummary(snapshot.config), [snapshot.config])

  const previousTurn: TurnRecord | null =
    snapshot.turns.length > 0 ? snapshot.turns[snapshot.turns.length - 1]! : null

  const editingDart: GameDart | null = useMemo(() => {
    if (!editingTarget) return null
    if (editingTarget.turnIndex === null) {
      return snapshot.currentVisitDarts[editingTarget.slotIndex] ?? null
    }
    const turn = snapshot.turns[editingTarget.turnIndex]
    return turn?.darts[editingTarget.slotIndex] ?? null
  }, [editingTarget, snapshot.currentVisitDarts, snapshot.turns])

  const dartsLeftInVisit = Math.max(0, DARTS_PER_VISIT - snapshot.currentVisitDarts.length)

  const activeX01Checkout = useMemo(() => {
    if (snapshot.config.mode !== 'x01' || !snapshot.config.x01.showCheckoutHints) return null
    if (snapshot.awaitingTurnAdvance || snapshot.isFinished) return null
    const p = snapshot.x01[snapshot.currentPlayerId]
    if (!p || !p.hasCheckedIn) return null
    return getCheckoutSuggestion(p.remaining, dartsLeftInVisit, snapshot.config.x01.outRule)
  }, [
    snapshot.config.mode,
    snapshot.config.x01.showCheckoutHints,
    snapshot.config.x01.outRule,
    snapshot.awaitingTurnAdvance,
    snapshot.isFinished,
    snapshot.x01,
    snapshot.currentPlayerId,
    dartsLeftInVisit,
  ])

  const handleConfirmEnd = async () => {
    const ok = await device.confirm({
      title: 'End this match?',
      message: 'Unfinished matches are not saved to the leaderboard.',
      confirmLabel: 'End Match',
      cancelLabel: 'Keep Playing',
      destructive: true,
    })
    if (ok) onEndMatchEarly()
  }

  // MARK: - Victory View
  if (snapshot.isFinished && snapshot.matchWinnerId) {
    const winner = getPlayer(snapshot.matchWinnerId)
    return (
      <View className="flex flex-col flex-1 min-h-0 bg-background p-5 gap-4">
        <ScrollView className="flex flex-col flex-1 h-0 min-h-0" showsVerticalScrollIndicator={false}>
          <View className="flex flex-col gap-5 pb-8">
            {/* Winner Banner */}
            <View className="relative overflow-hidden flex flex-col rounded-3xl bg-arena p-6 items-center gap-2">
              <Image
                image={confetti}
                className="absolute top-0 left-0 h-full w-full"
                resizeMode="stretch"
              />
              <Image image={cup} className="score-pop" layout={{ width: 108, height: 108 }} />
              <Display className="text-[50px] text-gold">MATCH WINNER!</Display>
              <Text numberOfLines={1} className="text-foreground font-bold text-sm">
                {modeSummary}
              </Text>
              <PlayerBadge player={winner} size="lg" />
              {snapshot.callout ? (
                <View className="rounded-xl bg-success-soft border border-success px-3.5 py-1.5">
                  <Text numberOfLines={1} className="text-success text-sm font-bold">
                    {snapshot.callout.title}
                    {snapshot.callout.subtitle ? ` · ${snapshot.callout.subtitle}` : ''}
                  </Text>
                </View>
              ) : null}

              <View className="flex flex-row gap-3 pt-2">
                <ActionButton
                  label="Rematch"
                  icon="arrow.counterclockwise"
                  variant="primary"
                  size="lg"
                  onPress={() => {
                    device.notification('success')
                    onRematch()
                  }}
                />
                <ActionButton
                  label="New Game"
                  icon="target"
                  variant="secondary"
                  size="lg"
                  onPress={onNewGame}
                />
                <ActionButton
                  label="Leaderboard"
                  icon="trophy.fill"
                  variant="secondary"
                  size="lg"
                  onPress={onOpenLeaderboard}
                />
              </View>
            </View>

            {/* Match Box Score */}
            <View className="flex flex-col rounded-2xl bg-surface border border-border p-4 gap-3">
              <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                Final standings
              </Text>
              {snapshot.standings.map((pid, idx) => {
                const pl = getPlayer(pid)
                const st = snapshot.playerStats[pid]!
                const isWinner = idx === 0
                return (
                  <View
                    key={pid}
                    className={cn(
                      'flex flex-row items-center justify-between rounded-xl border px-4 py-3',
                      isWinner ? 'bg-gold-soft border-gold' : 'bg-background border-border'
                    )}
                  >
                    <View className="flex flex-row items-center gap-3 flex-1">
                      <Text
                        numberOfLines={1}
                        className={cn(
                          'text-base font-bold font-mono w-7',
                          isWinner ? 'text-gold' : 'text-muted'
                        )}
                      >
                        #{idx + 1}
                      </Text>
                      <PlayerBadge player={pl} size="md" highlight={isWinner} />
                    </View>

                    <View className="flex flex-row items-center gap-5">
                      <View className="flex flex-col items-end">
                        <Text numberOfLines={1} className="text-muted text-xs">
                          3DA
                        </Text>
                        <Text
                          numberOfLines={1}
                          className="text-foreground text-base font-bold font-mono"
                        >
                          {st.threeDartAvg.toFixed(1)}
                        </Text>
                      </View>
                      <View className="flex flex-col items-end">
                        <Text numberOfLines={1} className="text-muted text-xs">
                          Best
                        </Text>
                        <Text
                          numberOfLines={1}
                          className="text-foreground text-base font-bold font-mono"
                        >
                          {st.bestVisit}
                        </Text>
                      </View>
                      <View className="flex flex-col items-end">
                        <Text numberOfLines={1} className="text-muted text-xs">
                          Darts
                        </Text>
                        <Text
                          numberOfLines={1}
                          className="text-foreground text-base font-bold font-mono"
                        >
                          {st.dartsThrown}
                        </Text>
                      </View>
                      {snapshot.config.mode === 'cricket' && st.cricketMpr !== null ? (
                        <View className="flex flex-col items-end">
                          <Text numberOfLines={1} className="text-muted text-xs">
                            MPR
                          </Text>
                          <Text numberOfLines={1} className="text-success text-base font-bold font-mono">
                            {st.cricketMpr.toFixed(2)}
                          </Text>
                        </View>
                      ) : null}
                      {snapshot.config.mode === 'x01' && st.highestCheckout > 0 ? (
                        <View className="flex flex-col items-end">
                          <Text numberOfLines={1} className="text-muted text-xs">
                            High Out
                          </Text>
                          <Text numberOfLines={1} className="text-success text-base font-bold font-mono">
                            {st.highestCheckout}
                          </Text>
                        </View>
                      ) : null}
                    </View>
                  </View>
                )
              })}
            </View>
          </View>
        </ScrollView>
      </View>
    )
  }

  // MARK: - Active Match View
  const calloutBgClass =
    snapshot.callout?.tone === 'gold'
      ? 'bg-gold-soft border-gold'
      : snapshot.callout?.tone === 'emerald'
        ? 'bg-success-soft border-success'
        : snapshot.callout?.tone === 'crimson'
          ? 'bg-danger-soft border-danger'
          : 'bg-accent-soft border-accent'

  const calloutTextClass =
    snapshot.callout?.tone === 'gold'
      ? 'text-gold'
      : snapshot.callout?.tone === 'emerald'
        ? 'text-success'
        : snapshot.callout?.tone === 'crimson'
          ? 'text-danger'
          : 'text-accent'

  // Rotate only the display order. The engine owns the actual throwing order.
  const { playerIds } = snapshot.config
  const atLine = playerIds.indexOf(snapshot.currentPlayerId)
  const throwOrder = [...playerIds.slice(atLine), ...playerIds.slice(0, atLine)]
  const nextId = throwOrder.slice(1).find((id) => !snapshot.killer[id]?.eliminated)
  const nextPlayer = getPlayer(nextId ?? snapshot.currentPlayerId)
  const nextPlayerDisplay = getPlayerDisplay(nextPlayer)

  const split = !showMatchCamera
  const compactScores = showMatchCamera && throwOrder.length > 2
  return (
    <View className="flex flex-col flex-1 min-h-0 bg-background">
      {/* Top Match Action Strip */}
      <View className="flex flex-row items-center justify-between px-4 py-2.5 border-b border-border bg-surface gap-2">
        <View className="flex flex-1 min-w-0 flex-row items-center gap-2.5">
          <Image image={modeArt[snapshot.config.mode]} layout={{ width: 36, height: 36 }} />
          <Display className="text-[24px] shrink text-gold">{modeSummary.toUpperCase()}</Display>
          <Text numberOfLines={1} className="text-muted text-sm font-bold">
            {snapshot.config.mode === 'x01'
              ? `Leg ${snapshot.currentLegIndex + 1} · Round ${snapshot.currentRound}`
              : snapshot.config.mode === 'shanghai'
                ? `Round ${snapshot.currentRound} / ${snapshot.config.shanghai.rounds}`
                : snapshot.config.mode === 'count_up'
                  ? `Round ${snapshot.currentRound} / ${snapshot.config.countUp.rounds}`
                  : `Round ${snapshot.currentRound}`}
          </Text>
        </View>

        <View className="flex flex-row items-center gap-2">
          <ActionButton
            size="sm"
            label={showMatchCamera ? 'Hide Cam' : 'Show Cam'}
            icon="camera.viewfinder"
            variant={showMatchCamera ? 'active' : 'secondary'}
            onPress={onToggleMatchCamera}
          />
          <ActionButton
            size="sm"
            label={showManualPad && !snapshot.awaitingTurnAdvance ? 'Hide Keypad' : 'Keypad'}
            icon="keyboard"
            variant={showManualPad ? 'cyan' : 'secondary'}
            disabled={snapshot.awaitingTurnAdvance}
            onPress={() => {
              device.selection()
              setManualPad(!showManualPad)
            }}
          />
          <ActionButton
            size="sm"
            label="Undo"
            icon="arrow.uturn.backward"
            disabled={snapshot.currentVisitDarts.length === 0 && snapshot.turns.length === 0}
            onPress={() => {
              device.impact('light')
              setEditingTarget(null)
              onUndoDart()
            }}
          />
          <ActionButton size="sm" label="End" variant="danger" onPress={() => void handleConfirmEnd()} />
        </View>
      </View>

      <View className={cn('flex flex-1 min-h-0 gap-4 p-4', split ? 'flex-row' : 'flex-col')}>
        <ScrollView key={snapshot.currentPlayerId} className="flex-1 min-h-0 min-w-0">
          <View className="flex flex-col gap-3 pb-2">
            {snapshot.config.mode === 'x01' ? (
              <View className="flex flex-col gap-2">
                {throwOrder.map((pid) => {
                  const xp = snapshot.x01[pid]!
                  const active = pid === snapshot.currentPlayerId
                  const rules = snapshot.config.x01
                  const checkout = active
                    ? activeX01Checkout
                    : rules.showCheckoutHints && xp.hasCheckedIn
                      ? getCheckoutSuggestion(xp.remaining, 3, rules.outRule)
                      : null
                  const last = xp.lastVisitBust
                    ? 'Bust'
                    : xp.lastVisitScore === null
                      ? null
                      : `Last ${xp.lastVisitScore}`
                  const legScore =
                    rules.legsToWin > 1 || rules.setsToWin > 1
                      ? `${rules.setsToWin > 1 ? `Sets ${xp.setsWon}   ` : ''}Legs ${xp.legsWonInSet}/${rules.legsToWin}`
                      : null
                  return (
                    <View
                      key={pid}
                      className={cn(
                        'flex flex-row items-center justify-between gap-2 px-4 rounded-2xl border-2',
                        compactScores ? 'py-1' : 'py-3',
                        active ? 'bg-arena border-gold' : 'bg-surface border-surface'
                      )}
                    >
                      <View className="flex flex-1 flex-col gap-1 min-w-0">
                        <PlayerBadge player={getPlayer(pid)} size={compactScores ? 'sm' : 'lg'} />
                        <View
                          className={cn(
                            'flex gap-1',
                            compactScores ? 'flex-row items-center justify-between' : 'flex-col'
                          )}
                        >
                          <Text
                            numberOfLines={1}
                            className={cn(
                              'text-sm font-semibold',
                              active ? 'text-foreground' : 'text-muted'
                            )}
                          >
                            {[
                              `Avg ${snapshot.playerStats[pid]!.threeDartAvg.toFixed(1)}`,
                              last,
                              legScore,
                            ]
                              .filter(Boolean)
                              .join('   ·   ')}
                          </Text>
                          {checkout || !xp.hasCheckedIn ? (
                            <Text
                              numberOfLines={1}
                              className={cn(
                                'text-base font-bold',
                                active ? 'text-gold' : 'text-success'
                              )}
                            >
                              {checkout ? `Out   ${checkout.join('  →  ')}` : 'Double in'}
                            </Text>
                          ) : null}
                        </View>
                      </View>
                      <View className="flex flex-col items-end">
                        {active && !compactScores ? (
                          <Text className="text-gold text-xs font-bold">AT THE LINE</Text>
                        ) : null}
                        <Display
                          key={xp.remaining}
                          className={cn(
                            'score-pop',
                            active && 'text-gold',
                            compactScores ? 'text-[56px]' : active ? 'text-[84px]' : 'text-[68px]'
                          )}
                        >
                          {String(xp.remaining)}
                        </Display>
                      </View>
                    </View>
                  )
                })}
              </View>
            ) : null}

            {/* Cricket Matrix Scoreboard */}
            {snapshot.config.mode === 'cricket' ? (
              <View
                className={cn('flex flex-col rounded-2xl bg-surface', split ? 'p-3 gap-2' : 'p-2 gap-1')}
              >
                {/* Header row with player names & points */}
                <View className="flex flex-row items-center pb-2 border-b border-border">
                  <View className="w-[72px]">
                    <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                      Target
                    </Text>
                  </View>
                  {throwOrder.map((pid) => {
                    const pl = getPlayer(pid)
                    const cp = snapshot.cricket[pid]!
                    const st = snapshot.playerStats[pid]!
                    const isActive = pid === snapshot.currentPlayerId
                    const disp = getPlayerDisplay(pl)
                    return (
                      <View
                        key={pid}
                        className={cn(
                          'flex flex-col flex-1 min-w-[84px] items-center rounded-xl px-1.5',
                          split ? 'py-2' : 'py-0.5',
                          isActive ? 'bg-arena border border-gold' : ''
                        )}
                      >
                        {split ? <Mascot color={pl.avatarColor} size={34} /> : null}
                        <Text
                          numberOfLines={1}
                          className={cn('text-sm font-bold', isActive ? 'text-gold' : 'text-foreground')}
                        >
                          {disp.primary}
                        </Text>
                        {disp.secondary ? (
                          <Text numberOfLines={1} className="text-muted text-xs">
                            {disp.secondary}
                          </Text>
                        ) : null}
                        {snapshot.config.cricket.variant !== 'no_score' ? (
                          <Text numberOfLines={1} className="text-foreground text-[30px] display-type">
                            {cp.points}
                          </Text>
                        ) : null}
                        <Text
                          numberOfLines={1}
                          className={cn(
                            'text-xs font-mono',
                            isActive ? 'text-foreground' : 'text-muted'
                          )}
                        >
                          MPR {(st.cricketMpr ?? 0).toFixed(2)}
                        </Text>
                      </View>
                    )
                  })}
                </View>

                {/* Target rows 20..15 & Bull */}
                {CRICKET_TARGETS.map((target) => {
                  const allClosed = snapshot.config.playerIds.every(
                    (pid) => snapshot.cricket[pid]!.marks[target] >= 3
                  )
                  return (
                    <View
                      key={target}
                      className={cn(
                        'flex flex-row items-center rounded-xl px-2',
                        split ? 'py-1.5' : 'py-0.5',
                        allClosed ? 'bg-background opacity-50' : 'bg-surface-secondary'
                      )}
                    >
                      <View className="w-[64px]">
                        <Text numberOfLines={1} className="text-foreground text-lg font-bold font-mono">
                          {target === 25 ? 'BULL' : String(target)}
                        </Text>
                      </View>
                      {throwOrder.map((pid) => {
                        const marks = snapshot.cricket[pid]!.marks[target]
                        return (
                          <View key={pid} className="flex flex-col flex-1 min-w-[84px] items-center">
                            <Text
                              numberOfLines={1}
                              className={cn(
                                'text-xl font-bold font-mono',
                                marks >= 3 ? 'text-success' : marks > 0 ? 'text-gold' : 'text-muted'
                              )}
                            >
                              {cricketMarkSymbol(marks)}
                            </Text>
                          </View>
                        )
                      })}
                    </View>
                  )
                })}
              </View>
            ) : null}

            {/* Around the Clock Scoreboard */}
            {snapshot.config.mode === 'around_the_clock' ? (
              <View className="flex flex-col gap-2.5">
                {throwOrder.map((pid) => {
                  const pl = getPlayer(pid)
                  const atc = snapshot.aroundTheClock[pid]!
                  const isActive = pid === snapshot.currentPlayerId
                  const currentTarget = atc.targets[atc.targetIndex]
                  const progressPct = Math.round((atc.targetIndex / atc.targets.length) * 100)
                  return (
                    <View
                      key={pid}
                      className={cn(
                        'flex flex-col rounded-2xl border p-4 gap-2.5',
                        isActive ? 'bg-arena border-2 border-gold' : 'bg-surface border-border'
                      )}
                    >
                      <View className="flex flex-row items-center justify-between">
                        <PlayerBadge player={pl} size="md" highlight={isActive} />
                        <View className="flex flex-row items-baseline gap-2">
                          <Text numberOfLines={1} className="text-muted text-xs uppercase font-bold">
                            Target
                          </Text>
                          <Text
                            numberOfLines={1}
                            className={cn(
                              'text-[42px] display-type',
                              isActive ? 'text-gold' : 'text-foreground'
                            )}
                          >
                            {currentTarget === 25
                              ? 'BULL'
                              : currentTarget !== undefined
                                ? String(currentTarget)
                                : 'DONE'}
                          </Text>
                        </View>
                      </View>
                      <View className="h-2.5 rounded-full bg-background overflow-hidden">
                        <View
                          layout={{ width: `${progressPct}%` }}
                          className={cn('h-full rounded-full', isActive ? 'bg-gold' : 'bg-success')}
                        />
                      </View>
                      <Text numberOfLines={1} className="text-muted text-xs font-mono">
                        {atc.targetIndex} / {atc.targets.length} cleared · {atc.hits} hits
                      </Text>
                    </View>
                  )
                })}
              </View>
            ) : null}

            {/* Shanghai Scoreboard */}
            {snapshot.config.mode === 'shanghai' ? (
              <View className="flex flex-col gap-3">
                <View className="flex rounded-2xl bg-gold-soft border border-gold p-4 flex-row items-center justify-between">
                  <View className="flex flex-col gap-0.5">
                    <Text numberOfLines={1} className="text-gold text-xs font-bold uppercase">
                      Round {snapshot.currentRound} of {snapshot.config.shanghai.rounds}
                    </Text>
                    <Text numberOfLines={1} className="text-foreground text-[34px] display-type">
                      AIM FOR {snapshot.currentRound}
                    </Text>
                  </View>
                  <View className="flex flex-row gap-2">
                    {([1, 2, 3] as const).map((m) => {
                      const hit = snapshot.currentVisitDarts.some(
                        (d) => d.segment === snapshot.currentRound && d.multiplier === m
                      )
                      const prefix = m === 1 ? 'S' : m === 2 ? 'D' : 'T'
                      return (
                        <View
                          key={m}
                          className={cn(
                            'flex flex-col rounded-xl border px-3 py-2 items-center',
                            hit ? 'bg-success border-success' : 'bg-background border-border'
                          )}
                        >
                          <Text
                            numberOfLines={1}
                            className={cn(
                              'text-sm font-bold font-mono',
                              hit ? 'text-background' : 'text-muted'
                            )}
                          >
                            {prefix}
                            {snapshot.currentRound}
                          </Text>
                        </View>
                      )
                    })}
                  </View>
                </View>

                <View className="flex flex-row flex-wrap gap-2.5">
                  {throwOrder.map((pid) => {
                    const pl = getPlayer(pid)
                    const sp = snapshot.shanghai[pid]!
                    const isActive = pid === snapshot.currentPlayerId
                    return (
                      <View
                        key={pid}
                        className={cn(
                          'flex flex-col flex-1 min-w-[200px] rounded-2xl border p-4 gap-1.5',
                          isActive ? 'bg-arena border-2 border-gold' : 'bg-surface border-border'
                        )}
                      >
                        <PlayerBadge player={pl} size="md" highlight={isActive} />
                        <Text numberOfLines={1} className="text-foreground text-[52px] display-type">
                          {sp.points}
                        </Text>
                        <Text numberOfLines={1} className="text-muted text-xs font-mono">
                          Best round: {sp.bestRoundScore}
                        </Text>
                      </View>
                    )
                  })}
                </View>
              </View>
            ) : null}

            {/* Killer Scoreboard */}
            {snapshot.config.mode === 'killer' ? (
              <View className="flex flex-col gap-2.5">
                {throwOrder.map((pid) => {
                  const pl = getPlayer(pid)
                  const kp = snapshot.killer[pid]!
                  const isActive = pid === snapshot.currentPlayerId
                  return (
                    <View
                      key={pid}
                      className={cn(
                        'flex flex-row items-center justify-between rounded-2xl border p-4',
                        kp.eliminated
                          ? 'bg-background border-border opacity-45'
                          : isActive
                            ? 'bg-arena border-2 border-gold'
                            : 'bg-surface border-border'
                      )}
                    >
                      <View className="flex flex-row items-center gap-3 flex-1">
                        <View
                          className={cn(
                            'flex flex-col w-12 h-12 rounded-2xl items-center justify-center border',
                            kp.isKiller ? 'bg-danger-soft border-danger' : 'bg-background border-border'
                          )}
                        >
                          <Text
                            numberOfLines={1}
                            className={cn(
                              'text-xl font-bold font-mono',
                              kp.isKiller ? 'text-danger' : 'text-gold'
                            )}
                          >
                            {kp.assignedNumber}
                          </Text>
                        </View>
                        <View className="flex flex-col gap-1">
                          <PlayerBadge player={pl} size="md" highlight={isActive} />
                          <View className="flex flex-row items-center gap-1.5">
                            {Array.from({ length: kp.maxLives }, (_, i) => (
                              <View
                                key={i}
                                className={cn(
                                  'w-4 h-4 rounded-full',
                                  i < kp.lives ? 'bg-danger' : 'bg-surface-elevated'
                                )}
                              />
                            ))}
                            <Text numberOfLines={1} className="text-muted text-xs font-mono pl-1">
                              {kp.lives}/{kp.maxLives}
                            </Text>
                          </View>
                        </View>
                      </View>

                      {kp.eliminated ? (
                        <View className="rounded-xl bg-surface-secondary px-3 py-1.5">
                          <Text numberOfLines={1} className="text-muted text-xs font-bold uppercase">
                            ELIMINATED
                          </Text>
                        </View>
                      ) : kp.isKiller ? (
                        <View className="rounded-xl bg-danger-soft border border-danger px-3 py-1.5">
                          <Text numberOfLines={1} className="text-danger text-xs font-bold uppercase">
                            KILLER · {kp.kills} KO
                          </Text>
                        </View>
                      ) : (
                        <View className="rounded-xl bg-surface-secondary px-3 py-1.5">
                          <Text numberOfLines={1} className="text-muted text-xs font-semibold">
                            Hit #{kp.assignedNumber}
                          </Text>
                        </View>
                      )}
                    </View>
                  )
                })}
              </View>
            ) : null}

            {/* Count Up Scoreboard */}
            {snapshot.config.mode === 'count_up' ? (
              <View className="flex flex-col gap-2.5">
                {Array.from({ length: Math.ceil(throwOrder.length / 2) }, (_, rowIdx) => {
                  const pair = throwOrder.slice(rowIdx * 2, rowIdx * 2 + 2)
                  return (
                    <View key={rowIdx} className="flex flex-row gap-2.5">
                      {pair.map((pid) => {
                        const pl = getPlayer(pid)
                        const cp = snapshot.countUp[pid]!
                        const st = snapshot.playerStats[pid]!
                        const isActive = pid === snapshot.currentPlayerId
                        const isLeader = snapshot.standings[0] === pid && cp.points > 0
                        return (
                          <View
                            key={pid}
                            className={cn(
                              'flex flex-col flex-1 rounded-2xl border p-4 gap-2',
                              isActive ? 'bg-arena border-2 border-gold' : 'bg-surface border-border'
                            )}
                          >
                            <View className="flex flex-row items-center justify-between">
                              <PlayerBadge player={pl} size="md" highlight={isActive} />
                              {isLeader ? (
                                <Image image={cup} layout={{ width: 30, height: 30 }} />
                              ) : null}
                            </View>
                            <View className="flex flex-row items-baseline justify-between">
                              <Text
                                numberOfLines={1}
                                className="text-foreground text-[62px] display-type"
                              >
                                {cp.points}
                              </Text>
                              <View className="flex flex-col items-end">
                                <Text numberOfLines={1} className="text-muted text-xs font-mono">
                                  3DA {st.threeDartAvg.toFixed(1)}
                                </Text>
                                <Text numberOfLines={1} className="text-muted text-xs font-mono">
                                  Best {cp.bestRoundScore}
                                </Text>
                              </View>
                            </View>
                          </View>
                        )
                      })}
                    </View>
                  )
                })}
              </View>
            ) : null}
          </View>
        </ScrollView>
        <ScrollView
          key={`turn-${snapshot.currentPlayerId}`}
          className={split ? 'w-[45%] min-h-0' : 'max-h-[48%] min-h-0'}
        >
          <View className="flex flex-col gap-2">
            {/* Active Callout / Pull Darts Banner */}
            {snapshot.awaitingTurnAdvance ? (
              <View
                className={cn(
                  'flex flex-row items-center justify-between rounded-2xl px-4 py-3 gap-3 border',
                  snapshot.currentVisitBust
                    ? 'bg-danger-soft border-danger'
                    : 'bg-success-soft border-success'
                )}
              >
                <View className="flex flex-col flex-1 gap-0.5">
                  <Text
                    numberOfLines={1}
                    className={cn(
                      'display-type text-[24px]',
                      snapshot.currentVisitBust ? 'text-danger' : 'text-success'
                    )}
                  >
                    {snapshot.callout?.title ??
                      `${currentDisplay.primary} scored ${snapshot.currentVisitTotal}`}
                  </Text>
                  <Text className="text-foreground text-xs">
                    {snapshot.callout?.subtitle ? `${snapshot.callout.subtitle} · ` : ''}
                    {isCameraReady ? 'Pull your darts to continue.' : 'Tap a dart to correct it.'}
                  </Text>
                </View>
                <ActionButton
                  label={snapshot.legJustWonBy ? 'Next Leg →' : `Next  →  ${nextPlayerDisplay.primary}`}
                  variant="emerald"
                  className="max-w-[48%]"
                  size="md"
                  onPress={() => {
                    device.impact('medium')
                    setEditingTarget(null)
                    onAdvanceTurn()
                  }}
                />
              </View>
            ) : boardClearedEarly ? (
              <View className="flex flex-col rounded-2xl px-4 py-3 gap-3 border bg-warning-soft border-warning">
                <View className="flex flex-col gap-0.5">
                  <Text numberOfLines={1} className="display-type text-[38px] text-warning">
                    {editingTarget
                      ? 'Next player when you are done'
                      : `${nextPlayerDisplay.primary} in ${secondsLeft}`}
                  </Text>
                  <Text className="text-foreground text-xs">
                    The board is empty. Darts that did not score count as misses.
                  </Text>
                </View>
                <View className="flex flex-row gap-2">
                  <ActionButton
                    label="Still throwing"
                    size="lg"
                    className="flex-1"
                    onPress={() => {
                      device.selection()
                      onStillThrowing()
                    }}
                  />
                  <ActionButton
                    label={`Next  →  ${nextPlayerDisplay.primary}`}
                    variant="emerald"
                    size="lg"
                    className="flex-1"
                    onPress={() => {
                      device.impact('medium')
                      setEditingTarget(null)
                      onClearedTurnOver()
                    }}
                  />
                </View>
              </View>
            ) : snapshot.callout ? (
              <View
                className={cn(
                  'flex rounded-2xl border px-4 py-2.5 flex-row items-center justify-between',
                  calloutBgClass
                )}
              >
                <Text numberOfLines={1} className={cn('text-base font-bold', calloutTextClass)}>
                  {snapshot.callout.title}
                </Text>
                {snapshot.callout.subtitle ? (
                  <Text numberOfLines={1} className="text-foreground text-xs font-semibold">
                    {snapshot.callout.subtitle}
                  </Text>
                ) : null}
              </View>
            ) : null}

            {/* Current 3-Dart Turn Card */}
            <View className="flex flex-col rounded-2xl bg-surface p-3 gap-2">
              <View className={cn('flex gap-2', split ? 'flex-col' : 'flex-row items-center')}>
                <View
                  className={cn(
                    'flex gap-2 justify-between',
                    split ? 'flex-row items-center h-10' : 'flex-col w-[32%]'
                  )}
                >
                  <View className={cn('flex min-w-0 flex-row items-center gap-2', split && 'flex-1')}>
                    <Image image={dartArt} layout={{ width: 30, height: 30 }} />
                    <Text numberOfLines={1} className="text-foreground text-lg font-bold shrink">
                      {currentDisplay.primary}&apos;s turn
                    </Text>
                  </View>
                  <View className="flex flex-row items-center gap-3">
                    <Text numberOfLines={1} className="text-gold text-[32px] display-type">
                      +{snapshot.currentVisitTotal}
                    </Text>
                    {!snapshot.awaitingTurnAdvance && !boardClearedEarly ? (
                      <ActionButton
                        size="sm"
                        label={snapshot.currentVisitDarts.length > 0 ? 'End Turn' : 'Missed all 3'}
                        onPress={() => {
                          device.impact('light')
                          setEditingTarget(null)
                          onAdvanceTurn()
                        }}
                      />
                    ) : null}
                  </View>
                </View>

                {/* 3 Dart Slots */}
                <View className={cn('flex flex-row gap-2.5', !split && 'flex-1')}>
                  {[0, 1, 2].map((slot) => {
                    const dart = snapshot.currentVisitDarts[slot]
                    const isEditing =
                      editingTarget?.turnIndex === null && editingTarget.slotIndex === slot
                    const lowConf = dart ? needsReview(dart) : false

                    return (
                      <Pressable
                        key={slot}
                        disabledClassName=""
                        disabled={!dart}
                        onPress={() => {
                          device.selection()
                          setEditingTarget((cur) =>
                            cur?.turnIndex === null && cur.slotIndex === slot
                              ? null
                              : { turnIndex: null, slotIndex: slot }
                          )
                        }}
                        className={cn(
                          'flex flex-col btn-press flex-1 rounded-xl border h-[88px] px-2 justify-center items-center',
                          isEditing
                            ? 'bg-warning-soft border-warning'
                            : dart?.corrected
                              ? 'bg-accent-soft border-accent'
                              : lowConf
                                ? 'bg-warning-soft border-warning'
                                : dart
                                  ? 'bg-surface-secondary border-border'
                                  : slot === snapshot.currentVisitDarts.length &&
                                      !snapshot.awaitingTurnAdvance
                                    ? 'bg-gold-soft border-gold'
                                    : 'bg-background border-border'
                        )}
                      >
                        <Text
                          numberOfLines={1}
                          className={cn(
                            'text-xs font-semibold',
                            dart?.corrected ? 'text-accent' : lowConf ? 'text-warning' : 'text-muted'
                          )}
                        >
                          {dart?.corrected
                            ? `Fixed #${slot + 1}`
                            : lowConf
                              ? 'Check tip'
                              : `Dart ${slot + 1}`}
                        </Text>
                        <Text numberOfLines={1} className="text-foreground text-[30px] display-type">
                          {dart ? dart.label : '—'}
                        </Text>
                        <Text numberOfLines={1} className="text-muted text-xs font-mono">
                          {dart
                            ? dart.corrected && dart.detected
                              ? `cam: ${dart.detected.label}`
                              : `${dart.score} pts`
                            : slot === snapshot.currentVisitDarts.length && !snapshot.awaitingTurnAdvance
                              ? 'Throw'
                              : ' '}
                        </Text>
                      </Pressable>
                    )
                  })}
                </View>
              </View>

              {/* Quick Save Eval Photo if camera darts exist in current visit */}
              {snapshot.currentVisitDarts.some((d) => d.source === 'camera') ? (
                <View className="flex flex-row items-center justify-between pt-0.5">
                  <Text className="text-muted text-xs">Corrections save a photo of the board.</Text>
                  <Pressable
                    disabled={savingPhoto}
                    onPress={() =>
                      onSaveEvalPhotoManual(snapshot.currentVisitDarts, currentDisplay.primary)
                    }
                    className="btn-press rounded-lg bg-surface-secondary border border-border px-2.5 py-1"
                  >
                    <Text numberOfLines={1} className="text-accent text-xs font-semibold">
                      {savingPhoto ? 'Saving...' : 'Save Photo'}
                    </Text>
                  </Pressable>
                </View>
              ) : null}

              {/* Inline Score Adjuster */}
              {editingDart && editingTarget ? (
                <DartScoreEditor
                  key={editingDart.id}
                  dart={editingDart}
                  onApply={(seg, mult) => {
                    device.impact('light')
                    onAdjustDart(editingTarget, seg, mult)
                    setEditingTarget(null)
                  }}
                  onClose={() => setEditingTarget(null)}
                />
              ) : null}
            </View>

            {/* Optional Manual Throw Pad (always 1 tap away, or open by default when no camera is armed) */}
            {showManualPad && !editingDart && !snapshot.awaitingTurnAdvance ? (
              <DartScoreEditor
                title="Tap a number to score"
                subtitle="Tap a scored dart above to correct it."
                onApply={(seg, mult) => {
                  device.impact('light')
                  setManualPad(true)
                  onManualDart(seg, mult)
                }}
                onClose={() => setManualPad(false)}
              />
            ) : null}

            {/* Previous Turn Quick Fix (if darts were just pulled before noticing an error) */}
            {snapshot.currentVisitDarts.length === 0 && previousTurn && previousTurn.darts.length > 0 ? (
              <View className="flex flex-row items-center justify-between rounded-xl px-2 gap-2">
                <Text numberOfLines={1} className="text-muted text-xs shrink">
                  Prev ({getPlayerDisplay(getPlayer(previousTurn.playerId)).primary}):
                </Text>
                <View className="flex flex-row items-center gap-1.5 flex-1">
                  {previousTurn.darts.map((d, idx) => {
                    const isEd =
                      editingTarget?.turnIndex === previousTurn.turnIndex &&
                      editingTarget.slotIndex === idx
                    return (
                      <Pressable
                        key={d.id}
                        onPress={() => {
                          device.selection()
                          setEditingTarget((cur) =>
                            cur?.turnIndex === previousTurn.turnIndex && cur.slotIndex === idx
                              ? null
                              : { turnIndex: previousTurn.turnIndex, slotIndex: idx }
                          )
                        }}
                        className={cn(
                          'btn-press rounded-lg border px-2.5 py-2',
                          isEd
                            ? 'bg-warning-soft border-warning'
                            : d.corrected
                              ? 'bg-accent-soft border-accent'
                              : 'bg-surface border-border'
                        )}
                      >
                        <Text numberOfLines={1} className="text-foreground text-sm font-bold">
                          {d.label}
                        </Text>
                      </Pressable>
                    )
                  })}
                </View>
                <Text numberOfLines={1} className="text-muted text-xs">
                  Tap to fix
                </Text>
              </View>
            ) : null}

            {!isCameraReady && !showManualPad && !showMatchCamera ? (
              <Pressable
                onPress={onOpenCalibration}
                className="flex btn-press flex-row items-center justify-between rounded-xl bg-warning-soft border border-warning px-4 py-2.5"
              >
                <Text className="text-warning text-xs font-semibold">Set up automatic scoring.</Text>
                <Text numberOfLines={1} className="text-warning text-xs font-bold">
                  Calibrate →
                </Text>
              </Pressable>
            ) : null}
          </View>
        </ScrollView>
      </View>
    </View>
  )
}
