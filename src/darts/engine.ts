import type { DartHitEvent } from 'app-dartcamera'
import { isOneDartCheckoutAvailable } from './checkouts'
import {
  CRICKET_TARGETS,
  type AroundTheClockPlayerState,
  type CompletedMatchRecord,
  type CountUpPlayerState,
  type CricketPlayerState,
  type CricketTarget,
  type GameDart,
  type KillerPlayerState,
  type MatchCallout,
  type MatchConfig,
  type MatchSnapshot,
  type PlayerMatchSummary,
  type ShanghaiPlayerState,
  type TurnRecord,
  type X01PlayerState,
} from './types'
import { DARTS_PER_VISIT, formatDartLabel, type ScoreMultiplier } from './visit'

export interface MatchSession {
  readonly id: string
  readonly config: MatchConfig
  readonly startedAt: string
  readonly turns: readonly TurnRecord[]
  readonly currentVisitDarts: readonly GameDart[]
  /** Set when a player manually taps Next Turn early (e.g., fewer than 3 darts thrown). */
  readonly nextDartSeq: number
}

function mulberry32(seed: number): () => number {
  let a = seed >>> 0
  return () => {
    a |= 0
    a = (a + 0x6d2b79f5) | 0
    let t = Math.imul(a ^ (a >>> 15), 1 | a)
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296
  }
}

function shuffledNumbers(count: number, seed: number): number[] {
  const arr = Array.from({ length: count }, (_, i) => i + 1)
  const rand = mulberry32(seed)
  for (let i = arr.length - 1; i > 0; i--) {
    const j = Math.floor(rand() * (i + 1))
    const tmp = arr[i]!
    arr[i] = arr[j]!
    arr[j] = tmp
  }
  return arr
}

export function formatModeSummary(config: MatchConfig): string {
  switch (config.mode) {
    case 'x01': {
      const outLabel =
        config.x01.outRule === 'double'
          ? 'DO'
          : config.x01.outRule === 'master'
            ? 'MO'
            : 'SO'
      const inLabel = config.x01.inRule === 'double' ? 'DI/' : ''
      const legLabel =
        config.x01.setsToWin > 1
          ? ` · Best of ${config.x01.setsToWin * 2 - 1}S`
          : config.x01.legsToWin > 1
            ? ` · First to ${config.x01.legsToWin}`
            : ''
      return `${config.x01.startScore} ${inLabel}${outLabel}${legLabel}`
    }
    case 'cricket': {
      if (config.cricket.variant === 'cut_throat') return 'Cut-Throat Cricket'
      if (config.cricket.variant === 'no_score') return 'No-Score Cricket'
      return 'Cricket'
    }
    case 'around_the_clock': {
      const ord =
        config.aroundTheClock.order === 'descending'
          ? '20→1'
          : config.aroundTheClock.order === 'random'
            ? 'Random'
            : '1→20'
      return `Clock ${ord}${config.aroundTheClock.includeBull ? '+Bull' : ''}`
    }
    case 'shanghai':
      return `Shanghai (${config.shanghai.rounds}R)`
    case 'killer':
      return `Killer (${config.killer.lives} Lives)`
    case 'count_up':
      return `Count Up (${config.countUp.rounds}R)`
  }
}

export function createMatchSession(config: MatchConfig, startedAt?: string): MatchSession {
  if (config.playerIds.length === 0) {
    throw new Error('At least one player is required to start a match')
  }
  const seed = config.seed ?? Math.floor(Math.random() * 1_000_000) + 1
  return {
    id: `m_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 6)}`,
    config: { ...config, seed },
    startedAt: startedAt ?? new Date().toISOString(),
    turns: [],
    currentVisitDarts: [],
    nextDartSeq: 1,
  }
}

function makeManualDart(
  id: string,
  slot: 1 | 2 | 3,
  segment: number,
  multiplier: ScoreMultiplier
): GameDart {
  const { label, score } = formatDartLabel(segment, multiplier)
  return {
    id,
    slot,
    label,
    segment,
    multiplier,
    score,
    source: 'manual',
    corrected: false,
  }
}

function makeCameraDart(id: string, slot: 1 | 2 | 3, hit: DartHitEvent): GameDart {
  const multiplier = Math.max(0, Math.min(3, Math.round(hit.multiplier))) as ScoreMultiplier
  const segment = Math.round(hit.segment)
  const { label, score } = formatDartLabel(segment, multiplier)
  return {
    id,
    slot,
    label,
    segment,
    multiplier,
    score,
    source: 'camera',
    detected: hit,
    corrected: false,
  }
}

function createEmptyCricketMarks(): Record<CricketTarget, number> {
  return { 20: 0, 19: 0, 18: 0, 17: 0, 16: 0, 15: 0, 25: 0 }
}

function isCricketTarget(segment: number): segment is CricketTarget {
  return (
    segment === 20 ||
    segment === 19 ||
    segment === 18 ||
    segment === 17 ||
    segment === 16 ||
    segment === 15 ||
    segment === 25
  )
}

function createEmptyStats(playerId: string): PlayerMatchSummary {
  return {
    playerId,
    dartsThrown: 0,
    totalRawPoints: 0,
    threeDartAvg: 0,
    firstNineAvg: null,
    bestVisit: 0,
    tons: 0,
    ton40s: 0,
    oneEighties: 0,
    checkoutAttempts: 0,
    checkoutsHit: 0,
    highestCheckout: 0,
    cricketMarks: 0,
    cricketRounds: 0,
    cricketMpr: null,
    finalScore: 0,
    legsWon: 0,
    setsWon: 0,
    segmentHits: {},
  }
}

interface MutableRuntime {
  config: MatchConfig
  playerIds: string[]
  currentPlayerIndex: number
  currentRound: number
  currentLegIndex: number
  legStarterIndex: number
  turnsPlayedInLeg: number
  legJustWonBy: string | null
  matchWinnerId: string | null
  x01: Record<string, X01PlayerState>
  cricket: Record<string, CricketPlayerState>
  aroundTheClock: Record<string, AroundTheClockPlayerState>
  shanghai: Record<string, ShanghaiPlayerState>
  killer: Record<string, KillerPlayerState>
  countUp: Record<string, CountUpPlayerState>
  stats: Record<string, PlayerMatchSummary>
  firstNinePts: Record<string, number>
  firstNineDarts: Record<string, number>
}

function initRuntime(config: MatchConfig): MutableRuntime {
  const playerIds = [...config.playerIds]
  const seed = config.seed ?? 42

  const x01: Record<string, X01PlayerState> = {}
  const cricket: Record<string, CricketPlayerState> = {}
  const aroundTheClock: Record<string, AroundTheClockPlayerState> = {}
  const shanghai: Record<string, ShanghaiPlayerState> = {}
  const killer: Record<string, KillerPlayerState> = {}
  const countUp: Record<string, CountUpPlayerState> = {}
  const stats: Record<string, PlayerMatchSummary> = {}
  const firstNinePts: Record<string, number> = {}
  const firstNineDarts: Record<string, number> = {}

  const baseClockTargets =
    config.aroundTheClock.order === 'descending'
      ? Array.from({ length: 20 }, (_, i) => 20 - i)
      : config.aroundTheClock.order === 'random'
        ? shuffledNumbers(20, seed)
        : Array.from({ length: 20 }, (_, i) => i + 1)
  const clockTargets = config.aroundTheClock.includeBull
    ? [...baseClockTargets, 25]
    : baseClockTargets

  const killerNumbers = shuffledNumbers(20, seed + 1337)

  playerIds.forEach((pid, idx) => {
    x01[pid] = {
      remaining: config.x01.startScore,
      hasCheckedIn: config.x01.inRule === 'straight',
      legsWonInSet: 0,
      setsWon: 0,
      totalLegsWon: 0,
      lastVisitScore: null,
      lastVisitBust: false,
      dartsInLeg: 0,
      firstNinePoints: 0,
      firstNineDarts: 0,
      checkoutAttempts: 0,
      checkoutsHit: 0,
      highestCheckout: 0,
    }
    cricket[pid] = {
      points: 0,
      marks: createEmptyCricketMarks(),
      totalMarks: 0,
      roundsPlayed: 0,
    }
    aroundTheClock[pid] = {
      targetIndex: 0,
      targets: clockTargets,
      completed: false,
      hits: 0,
    }
    shanghai[pid] = {
      points: 0,
      shanghaiWon: false,
      bestRoundScore: 0,
    }
    killer[pid] = {
      assignedNumber: killerNumbers[idx % killerNumbers.length]!,
      lives: 1,
      maxLives: config.killer.lives,
      isKiller: false,
      eliminated: false,
      kills: 0,
    }
    countUp[pid] = {
      points: 0,
      roundsCompleted: 0,
      bestRoundScore: 0,
    }
    stats[pid] = createEmptyStats(pid)
    firstNinePts[pid] = 0
    firstNineDarts[pid] = 0
  })

  return {
    config,
    playerIds,
    currentPlayerIndex: 0,
    currentRound: 1,
    currentLegIndex: 0,
    legStarterIndex: 0,
    turnsPlayedInLeg: 0,
    legJustWonBy: null,
    matchWinnerId: null,
    x01,
    cricket,
    aroundTheClock,
    shanghai,
    killer,
    countUp,
    stats,
    firstNinePts,
    firstNineDarts,
  }
}

function nextActivePlayerIndex(rt: MutableRuntime, fromIndex: number): {
  nextIndex: number
  wrappedRound: boolean
} {
  const n = rt.playerIds.length
  if (n <= 1) return { nextIndex: 0, wrappedRound: true }
  for (let step = 1; step <= n; step++) {
    const candidate = (fromIndex + step) % n
    const pid = rt.playerIds[candidate]!
    if (rt.config.mode === 'killer' && rt.killer[pid]?.eliminated) {
      continue
    }
    const wrappedRound = candidate <= fromIndex
    return { nextIndex: candidate, wrappedRound }
  }
  return { nextIndex: fromIndex, wrappedRound: true }
}

interface VisitEvalResult {
  visitScore: number
  endedEarly: boolean
  bust: boolean
  legWon: boolean
  matchWon: boolean
  callout: MatchCallout | null
}

function applyVisit(
  rt: MutableRuntime,
  playerId: string,
  darts: readonly GameDart[],
  commitTurn: boolean
): VisitEvalResult {
  const stat = rt.stats[playerId]!
  const mode = rt.config.mode

  let visitScore = 0
  let endedEarly = false
  let bust = false
  let legWon = false
  let matchWon = false
  let callout: MatchCallout | null = null

  if (mode === 'x01') {
    const p = rt.x01[playerId]!
    const startRemaining = p.remaining
    const startCheckedIn = p.hasCheckedIn
    let workingRemaining = startRemaining
    let workingCheckedIn = startCheckedIn
    let validVisitPoints = 0
    let dartsCounted = 0

    for (const dart of darts) {
      dartsCounted += 1
      stat.dartsThrown += 1
      if (dart.label !== 'MISS') {
        stat.segmentHits[dart.label] = (stat.segmentHits[dart.label] ?? 0) + 1
      }

      if (workingCheckedIn && isOneDartCheckoutAvailable(workingRemaining, rt.config.x01.outRule)) {
        p.checkoutAttempts += 1
        stat.checkoutAttempts += 1
      }

      if (!workingCheckedIn) {
        if (dart.multiplier === 2) {
          workingCheckedIn = true
        } else {
          // Did not check in yet
          continue
        }
      }

      const nextRem = workingRemaining - dart.score
      const outRule = rt.config.x01.outRule
      const validFinishMultiplier =
        outRule === 'straight'
          ? true
          : outRule === 'double'
            ? dart.multiplier === 2
            : dart.multiplier === 2 || dart.multiplier === 3

      const isBust =
        nextRem < 0 ||
        (outRule !== 'straight' && nextRem === 1) ||
        (nextRem === 0 && !validFinishMultiplier)

      if (isBust) {
        bust = true
        endedEarly = true
        workingRemaining = startRemaining
        workingCheckedIn = startCheckedIn
        validVisitPoints = 0
        callout = { title: 'BUST!', subtitle: `Back to ${startRemaining}`, tone: 'crimson' }
        break
      }

      workingRemaining = nextRem
      validVisitPoints += dart.score

      if (workingRemaining === 0) {
        legWon = true
        endedEarly = true
        p.checkoutsHit += 1
        stat.checkoutsHit += 1
        if (startRemaining > p.highestCheckout) p.highestCheckout = startRemaining
        if (startRemaining > stat.highestCheckout) stat.highestCheckout = startRemaining
        p.legsWonInSet += 1
        p.totalLegsWon += 1
        stat.legsWon = p.totalLegsWon
        if (p.legsWonInSet >= rt.config.x01.legsToWin) {
          p.setsWon += 1
          stat.setsWon = p.setsWon
          if (p.setsWon >= rt.config.x01.setsToWin) {
            matchWon = true
            rt.matchWinnerId = playerId
          } else {
            for (const otherId of rt.playerIds) {
              rt.x01[otherId]!.legsWonInSet = 0
            }
          }
        }
        rt.legJustWonBy = playerId
        callout = {
          title: matchWon ? 'GAME SHOT!' : 'CHECKOUT!',
          subtitle: `${startRemaining} out on ${dart.label}`,
          tone: 'emerald',
        }
        break
      }
    }

    p.remaining = workingRemaining
    p.hasCheckedIn = workingCheckedIn
    p.dartsInLeg += dartsCounted
    visitScore = validVisitPoints

    if (!bust) {
      stat.totalRawPoints += validVisitPoints
      const priorFirstNineDarts = p.firstNineDarts
      if (priorFirstNineDarts < 9) {
        const eligibleDarts = Math.min(dartsCounted, 9 - priorFirstNineDarts)
        // Approximate proportionally when a visit crosses dart 9, exact for visits 1..3
        p.firstNineDarts += eligibleDarts
        p.firstNinePoints += validVisitPoints
        rt.firstNineDarts[playerId] = (rt.firstNineDarts[playerId] ?? 0) + eligibleDarts
        rt.firstNinePts[playerId] = (rt.firstNinePts[playerId] ?? 0) + validVisitPoints
      }
    }

    if (commitTurn || darts.length >= DARTS_PER_VISIT || endedEarly) {
      p.lastVisitScore = bust ? 0 : validVisitPoints
      p.lastVisitBust = bust
      if (!bust && validVisitPoints > stat.bestVisit) {
        stat.bestVisit = validVisitPoints
      }
      if (!bust) {
        if (validVisitPoints === 180) {
          stat.oneEighties += 1
          if (!callout) callout = { title: '180!!', subtitle: 'Maximum score!', tone: 'gold' }
        } else if (validVisitPoints >= 140) {
          stat.ton40s += 1
          if (!callout) callout = { title: `TON ${validVisitPoints - 100}!`, subtitle: `${validVisitPoints} pts`, tone: 'gold' }
        } else if (validVisitPoints >= 100) {
          stat.tons += 1
          if (!callout) callout = { title: 'TON+!', subtitle: `${validVisitPoints} pts`, tone: 'cyan' }
        }
      }
    }

    if (commitTurn && legWon && !matchWon) {
      // Advance to the next leg
      rt.currentLegIndex += 1
      rt.legStarterIndex = (rt.legStarterIndex + 1) % rt.playerIds.length
      rt.currentPlayerIndex = rt.legStarterIndex
      rt.currentRound = 1
      rt.turnsPlayedInLeg = 0
      rt.legJustWonBy = null
      for (const pid of rt.playerIds) {
        const xp = rt.x01[pid]!
        xp.remaining = rt.config.x01.startScore
        xp.hasCheckedIn = rt.config.x01.inRule === 'straight'
        xp.lastVisitScore = null
        xp.lastVisitBust = false
        xp.dartsInLeg = 0
        xp.firstNineDarts = 0
        xp.firstNinePoints = 0
      }
    }
  } else if (mode === 'cricket') {
    const p = rt.cricket[playerId]!
    const variant = rt.config.cricket.variant
    let visitMarks = 0

    for (const dart of darts) {
      stat.dartsThrown += 1
      stat.totalRawPoints += dart.score
      if (dart.label !== 'MISS') {
        stat.segmentHits[dart.label] = (stat.segmentHits[dart.label] ?? 0) + 1
      }

      if (isCricketTarget(dart.segment) && dart.multiplier > 0) {
        const target = dart.segment
        const marksAdded = target === 25 ? Math.min(2, dart.multiplier) : dart.multiplier
        const prevMarks = p.marks[target]
        const nextMarks = Math.min(3, prevMarks + marksAdded)
        const overflow = Math.max(0, prevMarks + marksAdded - 3)
        p.marks[target] = nextMarks
        p.totalMarks += marksAdded
        stat.cricketMarks += marksAdded
        visitMarks += marksAdded

        if (overflow > 0 && variant !== 'no_score') {
          const segVal = target === 25 ? 25 : target
          const openOpponents = rt.playerIds.filter(
            (oid) => oid !== playerId && rt.cricket[oid]!.marks[target] < 3
          )
          if (variant === 'standard') {
            if (rt.playerIds.length === 1 || openOpponents.length > 0) {
              const pts = overflow * segVal
              p.points += pts
              visitScore += pts
            }
          } else if (variant === 'cut_throat') {
            for (const oid of openOpponents) {
              rt.cricket[oid]!.points += overflow * segVal
            }
            if (openOpponents.length > 0) {
              visitScore += overflow * segVal
            }
          }
        }

        // Check Cricket win
        const allClosed = CRICKET_TARGETS.every((t) => p.marks[t] >= 3)
        if (allClosed) {
          const others = rt.playerIds.filter((oid) => oid !== playerId)
          const won =
            variant === 'no_score' ||
            others.length === 0 ||
            (variant === 'standard'
              ? others.every((oid) => p.points >= rt.cricket[oid]!.points)
              : others.every((oid) => p.points <= rt.cricket[oid]!.points))
          if (won) {
            matchWon = true
            endedEarly = true
            rt.matchWinnerId = playerId
            callout = { title: 'CRICKET WON!', subtitle: 'All targets closed', tone: 'emerald' }
            break
          }
        }
      }
    }

    if (commitTurn || darts.length >= DARTS_PER_VISIT || endedEarly) {
      p.roundsPlayed += 1
      stat.cricketRounds = p.roundsPlayed
      const rawVisit = darts.reduce((s, d) => s + d.score, 0)
      if (rawVisit > stat.bestVisit) stat.bestVisit = rawVisit
      if (!callout && visitMarks >= 5) {
        callout = { title: `${visitMarks} MARKS!`, subtitle: 'Big Cricket round', tone: 'gold' }
      }
    }
  } else if (mode === 'around_the_clock') {
    const p = rt.aroundTheClock[playerId]!
    let hitsThisVisit = 0
    for (const dart of darts) {
      stat.dartsThrown += 1
      stat.totalRawPoints += dart.score
      if (dart.label !== 'MISS') {
        stat.segmentHits[dart.label] = (stat.segmentHits[dart.label] ?? 0) + 1
      }
      const target = p.targets[p.targetIndex]
      if (target !== undefined && dart.segment === target && dart.multiplier > 0) {
        hitsThisVisit += 1
        p.hits += 1
        visitScore += dart.score
        const advance =
          target === 25 ? 1 : rt.config.aroundTheClock.skipMultipliers ? dart.multiplier : 1
        const lastIndex = p.targets.length - 1
        if (target === 25 || !rt.config.aroundTheClock.includeBull) {
          p.targetIndex = Math.min(p.targets.length, p.targetIndex + advance)
        } else {
          // Stop on Bull (lastIndex) instead of skipping past it
          p.targetIndex = Math.min(lastIndex, p.targetIndex + advance)
        }
        if (p.targetIndex >= p.targets.length) {
          p.completed = true
          matchWon = true
          endedEarly = true
          rt.matchWinnerId = playerId
          callout = { title: 'CLOCK COMPLETE!', subtitle: `Finished on ${dart.label}`, tone: 'emerald' }
          break
        }
      }
    }
    if (commitTurn || darts.length >= DARTS_PER_VISIT || endedEarly) {
      const rawVisit = darts.reduce((s, d) => s + d.score, 0)
      if (rawVisit > stat.bestVisit) stat.bestVisit = rawVisit
      if (!callout && hitsThisVisit === 3) {
        callout = { title: '3 FOR 3!', subtitle: 'Clean sweep', tone: 'gold' }
      }
    }
  } else if (mode === 'shanghai') {
    const p = rt.shanghai[playerId]!
    const targetSeg = rt.currentRound
    const hitMults = new Set<number>()
    for (const dart of darts) {
      stat.dartsThrown += 1
      stat.totalRawPoints += dart.score
      if (dart.label !== 'MISS') {
        stat.segmentHits[dart.label] = (stat.segmentHits[dart.label] ?? 0) + 1
      }
      if (dart.segment === targetSeg && dart.multiplier > 0) {
        const pts = targetSeg * dart.multiplier
        p.points += pts
        visitScore += pts
        hitMults.add(dart.multiplier)
      }
    }

    if (hitMults.has(1) && hitMults.has(2) && hitMults.has(3)) {
      p.shanghaiWon = true
      matchWon = true
      endedEarly = true
      rt.matchWinnerId = playerId
      callout = {
        title: 'SHANGHAI!!',
        subtitle: `S${targetSeg} + D${targetSeg} + T${targetSeg} instant win!`,
        tone: 'gold',
      }
    } else if (commitTurn || darts.length >= DARTS_PER_VISIT) {
      if (visitScore > p.bestRoundScore) p.bestRoundScore = visitScore
      if (visitScore > stat.bestVisit) stat.bestVisit = visitScore
      if (visitScore >= targetSeg * 4 && visitScore > 0) {
        callout = { title: `+${visitScore} PTS!`, subtitle: `Locked on ${targetSeg}`, tone: 'cyan' }
      }
    }
  } else if (mode === 'killer') {
    const p = rt.killer[playerId]!
    let unlockedKiller = false
    let eliminatedSomeone: string | null = null

    for (const dart of darts) {
      stat.dartsThrown += 1
      stat.totalRawPoints += dart.score
      if (dart.label !== 'MISS') {
        stat.segmentHits[dart.label] = (stat.segmentHits[dart.label] ?? 0) + 1
      }
      if (dart.multiplier === 0 || dart.segment === 0) continue

      if (dart.segment === p.assignedNumber) {
        const prevKiller = p.isKiller
        p.lives = Math.min(p.maxLives, p.lives + dart.multiplier)
        visitScore += dart.multiplier
        if (!prevKiller && p.lives >= p.maxLives) {
          p.isKiller = true
          unlockedKiller = true
          if (rt.playerIds.length === 1) {
            matchWon = true
            endedEarly = true
            rt.matchWinnerId = playerId
            callout = { title: 'KILLER UNLOCKED!', subtitle: 'Solo target reached', tone: 'emerald' }
            break
          }
        }
      } else if (p.isKiller) {
        const victimId = rt.playerIds.find(
          (oid) =>
            oid !== playerId &&
            !rt.killer[oid]!.eliminated &&
            rt.killer[oid]!.assignedNumber === dart.segment
        )
        if (victimId) {
          const victim = rt.killer[victimId]!
          victim.lives = Math.max(0, victim.lives - dart.multiplier)
          visitScore += dart.multiplier
          if (victim.lives <= 0) {
            victim.eliminated = true
            victim.isKiller = false
            p.kills += 1
            eliminatedSomeone = victimId
            const alive = rt.playerIds.filter((oid) => !rt.killer[oid]!.eliminated)
            if (alive.length <= 1) {
              matchWon = true
              endedEarly = true
              rt.matchWinnerId = playerId
              callout = { title: 'LAST ONE STANDING!', subtitle: 'Killer victory!', tone: 'emerald' }
              break
            }
          }
        }
      }
    }

    if (!callout) {
      if (eliminatedSomeone) {
        callout = { title: 'ELIMINATED!', subtitle: 'Player knocked out', tone: 'crimson' }
      } else if (unlockedKiller) {
        callout = { title: 'KILLER ARMED!', subtitle: 'Hunt opponent numbers', tone: 'gold' }
      }
    }

    if (commitTurn || darts.length >= DARTS_PER_VISIT || endedEarly) {
      const rawVisit = darts.reduce((s, d) => s + d.score, 0)
      if (rawVisit > stat.bestVisit) stat.bestVisit = rawVisit
    }
  } else if (mode === 'count_up') {
    const p = rt.countUp[playerId]!
    for (const dart of darts) {
      stat.dartsThrown += 1
      stat.totalRawPoints += dart.score
      p.points += dart.score
      visitScore += dart.score
      if (dart.label !== 'MISS') {
        stat.segmentHits[dart.label] = (stat.segmentHits[dart.label] ?? 0) + 1
      }
    }

    if (commitTurn || darts.length >= DARTS_PER_VISIT) {
      p.roundsCompleted += 1
      if (visitScore > p.bestRoundScore) p.bestRoundScore = visitScore
      if (visitScore > stat.bestVisit) stat.bestVisit = visitScore
      if (visitScore === 180) {
        stat.oneEighties += 1
        callout = { title: '180!!', subtitle: 'Maximum visit!', tone: 'gold' }
      } else if (visitScore >= 140) {
        stat.ton40s += 1
        callout = { title: `TON ${visitScore - 100}!`, subtitle: `${visitScore} pts`, tone: 'gold' }
      } else if (visitScore >= 100) {
        stat.tons += 1
        callout = { title: 'TON+!', subtitle: `${visitScore} pts`, tone: 'cyan' }
      }
    }
  }

  return { visitScore, endedEarly, bust, legWon, matchWon, callout }
}

function computeStandings(rt: MutableRuntime): string[] {
  const mode = rt.config.mode
  const ids = [...rt.playerIds]

  ids.sort((a, b) => {
    if (rt.matchWinnerId === a) return -1
    if (rt.matchWinnerId === b) return 1

    if (mode === 'x01') {
      const pa = rt.x01[a]!
      const pb = rt.x01[b]!
      if (pb.setsWon !== pa.setsWon) return pb.setsWon - pa.setsWon
      if (pb.totalLegsWon !== pa.totalLegsWon) return pb.totalLegsWon - pa.totalLegsWon
      return pa.remaining - pb.remaining
    }
    if (mode === 'cricket') {
      const pa = rt.cricket[a]!
      const pb = rt.cricket[b]!
      if (rt.config.cricket.variant === 'cut_throat') {
        if (pa.points !== pb.points) return pa.points - pb.points
        return pb.totalMarks - pa.totalMarks
      }
      if (rt.config.cricket.variant === 'no_score') {
        const closedA = CRICKET_TARGETS.filter((t) => pa.marks[t] >= 3).length
        const closedB = CRICKET_TARGETS.filter((t) => pb.marks[t] >= 3).length
        if (closedB !== closedA) return closedB - closedA
        return pb.totalMarks - pa.totalMarks
      }
      if (pb.points !== pa.points) return pb.points - pa.points
      return pb.totalMarks - pa.totalMarks
    }
    if (mode === 'around_the_clock') {
      const pa = rt.aroundTheClock[a]!
      const pb = rt.aroundTheClock[b]!
      if (pb.targetIndex !== pa.targetIndex) return pb.targetIndex - pa.targetIndex
      return pb.hits - pa.hits
    }
    if (mode === 'shanghai') {
      const pa = rt.shanghai[a]!
      const pb = rt.shanghai[b]!
      if (pa.shanghaiWon !== pb.shanghaiWon) return pa.shanghaiWon ? -1 : 1
      return pb.points - pa.points
    }
    if (mode === 'killer') {
      const pa = rt.killer[a]!
      const pb = rt.killer[b]!
      if (pa.eliminated !== pb.eliminated) return pa.eliminated ? 1 : -1
      if (pa.isKiller !== pb.isKiller) return pa.isKiller ? -1 : 1
      if (pb.lives !== pa.lives) return pb.lives - pa.lives
      return pb.kills - pa.kills
    }
    // count_up
    return rt.countUp[b]!.points - rt.countUp[a]!.points
  })

  return ids
}

function finalizeStats(rt: MutableRuntime): Record<string, PlayerMatchSummary> {
  const out: Record<string, PlayerMatchSummary> = {}
  for (const pid of rt.playerIds) {
    const s = rt.stats[pid]!
    const f9Darts = rt.firstNineDarts[pid] ?? 0
    const f9Pts = rt.firstNinePts[pid] ?? 0
    let finalScore = 0
    if (rt.config.mode === 'x01') finalScore = rt.x01[pid]!.remaining
    else if (rt.config.mode === 'cricket') finalScore = rt.cricket[pid]!.points
    else if (rt.config.mode === 'around_the_clock') finalScore = rt.aroundTheClock[pid]!.targetIndex
    else if (rt.config.mode === 'shanghai') finalScore = rt.shanghai[pid]!.points
    else if (rt.config.mode === 'killer') finalScore = rt.killer[pid]!.lives
    else if (rt.config.mode === 'count_up') finalScore = rt.countUp[pid]!.points

    out[pid] = {
      ...s,
      threeDartAvg: s.dartsThrown > 0 ? Number(((s.totalRawPoints / s.dartsThrown) * 3).toFixed(1)) : 0,
      firstNineAvg:
        rt.config.mode === 'x01' && f9Darts > 0
          ? Number(((f9Pts / f9Darts) * 3).toFixed(1))
          : null,
      cricketMpr:
        rt.config.mode === 'cricket' && s.cricketRounds > 0
          ? Number((s.cricketMarks / s.cricketRounds).toFixed(2))
          : null,
      finalScore,
    }
  }
  return out
}

export function evaluateMatch(session: MatchSession): MatchSnapshot {
  const rt = initRuntime(session.config)
  const resolvedTurns: TurnRecord[] = []

  // Replay all committed turns
  for (let i = 0; i < session.turns.length; i++) {
    if (rt.matchWinnerId) break
    const rawTurn = session.turns[i]!
    const playerId = rt.playerIds[rt.currentPlayerIndex]!
    const turnLeg = rt.currentLegIndex
    const turnRound = rt.currentRound

    resolvedTurns.push({
      turnIndex: i,
      playerId,
      legIndex: turnLeg,
      roundNumber: turnRound,
      darts: rawTurn.darts,
    })

    const res = applyVisit(rt, playerId, rawTurn.darts, true)
    rt.turnsPlayedInLeg += 1

    if (res.matchWon) {
      break
    }

    if (rt.config.mode === 'x01' && res.legWon) {
      // applyVisit already reset leg state and updated currentPlayerIndex to next leg starter
      continue
    }

    const { nextIndex, wrappedRound } = nextActivePlayerIndex(rt, rt.currentPlayerIndex)
    const finishedFinalRound =
      wrappedRound &&
      ((rt.config.mode === 'count_up' && rt.currentRound >= rt.config.countUp.rounds) ||
        (rt.config.mode === 'shanghai' && rt.currentRound >= rt.config.shanghai.rounds))

    if (finishedFinalRound) {
      const standings = computeStandings(rt)
      rt.matchWinnerId = standings[0] ?? playerId
      break
    }

    rt.currentPlayerIndex = nextIndex
    if (wrappedRound) {
      rt.currentRound += 1
    }
  }

  // Evaluate in-progress current visit darts
  const currentPlayerId = rt.playerIds[rt.currentPlayerIndex]!
  let currentVisitTotal = 0
  let currentVisitEndedEarly = false
  let currentVisitBust = false
  let callout: MatchCallout | null = null

  if (!rt.matchWinnerId && session.currentVisitDarts.length > 0) {
    const res = applyVisit(rt, currentPlayerId, session.currentVisitDarts, false)
    currentVisitTotal = res.visitScore
    currentVisitEndedEarly = res.endedEarly
    currentVisitBust = res.bust
    callout = res.callout

    // Check if the final player in Count Up or Shanghai just threw dart 3 of the final round
    if (!rt.matchWinnerId && session.currentVisitDarts.length >= DARTS_PER_VISIT) {
      const { wrappedRound } = nextActivePlayerIndex(rt, rt.currentPlayerIndex)
      const isFinalTurn =
        wrappedRound &&
        ((rt.config.mode === 'count_up' && rt.currentRound >= rt.config.countUp.rounds) ||
          (rt.config.mode === 'shanghai' && rt.currentRound >= rt.config.shanghai.rounds))
      if (isFinalTurn) {
        const standings = computeStandings(rt)
        rt.matchWinnerId = standings[0] ?? currentPlayerId
        callout = { title: 'MATCH COMPLETE!', subtitle: 'Final scores locked', tone: 'emerald' }
      }
    }
  }

  const awaitingTurnAdvance =
    !rt.matchWinnerId &&
    (session.currentVisitDarts.length >= DARTS_PER_VISIT || currentVisitEndedEarly)

  const standings = computeStandings(rt)
  const playerStats = finalizeStats(rt)

  return {
    config: session.config,
    startedAt: session.startedAt,
    currentPlayerIndex: rt.currentPlayerIndex,
    currentPlayerId,
    currentRound: rt.currentRound,
    currentLegIndex: rt.currentLegIndex,
    legStarterIndex: rt.legStarterIndex,
    currentVisitDarts: session.currentVisitDarts,
    currentVisitTotal,
    currentVisitEndedEarly,
    currentVisitBust,
    awaitingTurnAdvance,
    legJustWonBy: rt.legJustWonBy,
    matchWinnerId: rt.matchWinnerId,
    isFinished: rt.matchWinnerId !== null,
    callout,
    turns: resolvedTurns,
    x01: rt.x01,
    cricket: rt.cricket,
    aroundTheClock: rt.aroundTheClock,
    shanghai: rt.shanghai,
    killer: rt.killer,
    countUp: rt.countUp,
    playerStats,
    standings,
  }
}

export function addCameraDartToSession(session: MatchSession, hit: DartHitEvent): MatchSession {
  const snap = evaluateMatch(session)
  if (snap.isFinished || snap.awaitingTurnAdvance) {
    return session
  }
  if (session.currentVisitDarts.length >= DARTS_PER_VISIT) {
    return session
  }
  const slot = (session.currentVisitDarts.length + 1) as 1 | 2 | 3
  const dart = makeCameraDart(`d_${session.nextDartSeq}`, slot, hit)
  return {
    ...session,
    currentVisitDarts: [...session.currentVisitDarts, dart],
    nextDartSeq: session.nextDartSeq + 1,
  }
}

export function addManualDartToSession(
  session: MatchSession,
  segment: number,
  multiplier: ScoreMultiplier
): MatchSession {
  const snap = evaluateMatch(session)
  if (snap.isFinished || snap.awaitingTurnAdvance) {
    return session
  }
  if (session.currentVisitDarts.length >= DARTS_PER_VISIT) {
    return session
  }
  const slot = (session.currentVisitDarts.length + 1) as 1 | 2 | 3
  const dart = makeManualDart(`d_${session.nextDartSeq}`, slot, segment, multiplier)
  return {
    ...session,
    currentVisitDarts: [...session.currentVisitDarts, dart],
    nextDartSeq: session.nextDartSeq + 1,
  }
}

/** A clear can also be a fallen dart. Only finish a visit already closed by the rules. */
export function advanceOnBoardClear(session: MatchSession): MatchSession {
  return evaluateMatch(session).awaitingTurnAdvance ? advanceTurnInSession(session) : session
}

/**
 * Commits the current visit and moves to the next player (or next leg).
 * Safe to call when `currentVisitDarts` is empty (commits a 0-dart / skipped turn only if `allowEmpty` is true).
 */
export function advanceTurnInSession(session: MatchSession, allowEmpty = false): MatchSession {
  const snap = evaluateMatch(session)
  if (snap.isFinished) return session
  if (session.currentVisitDarts.length === 0 && !allowEmpty) return session

  const newTurn: TurnRecord = {
    turnIndex: session.turns.length,
    playerId: snap.currentPlayerId,
    legIndex: snap.currentLegIndex,
    roundNumber: snap.currentRound,
    darts: session.currentVisitDarts,
  }
  return {
    ...session,
    turns: [...session.turns, newTurn],
    currentVisitDarts: [],
  }
}

/**
 * Ends the turn of a player who may have thrown darts that never reached the board.
 * They count as misses, which keeps averages honest and leaves a slot to correct.
 */
export function endTurnInSession(session: MatchSession): MatchSession {
  const snap = evaluateMatch(session)
  if (snap.isFinished) return session
  if (snap.awaitingTurnAdvance) return advanceTurnInSession(session)
  const darts = [...session.currentVisitDarts]
  while (darts.length < DARTS_PER_VISIT) {
    const slot = (darts.length + 1) as 1 | 2 | 3
    const id = `d_${session.nextDartSeq + darts.length - session.currentVisitDarts.length}`
    darts.push({ ...makeManualDart(id, slot, 0, 0), assumed: true })
  }
  return advanceTurnInSession({
    ...session,
    currentVisitDarts: darts,
    nextDartSeq: session.nextDartSeq + DARTS_PER_VISIT - session.currentVisitDarts.length,
  })
}

/** Names the darts thrown so far this turn. A new dart, a new turn and an undo all give another name. */
export function visitKey(session: MatchSession): string {
  return [session.id, session.turns.length, session.currentVisitDarts.length, session.nextDartSeq].join(':')
}

/**
 * Undoes the last thrown dart. If no darts have been thrown in the current turn yet,
 * reopens the previous committed turn and pops its last dart!
 * A turn that ended with assumed misses reopens with every dart that was really thrown.
 */
export function undoLastDartInSession(session: MatchSession): MatchSession {
  if (session.currentVisitDarts.length > 0) {
    return {
      ...session,
      currentVisitDarts: session.currentVisitDarts.slice(0, -1),
    }
  }
  if (session.turns.length === 0) return session
  const { darts } = session.turns[session.turns.length - 1]!
  let thrown = darts.length
  while (thrown > 0 && darts[thrown - 1]!.assumed) thrown--
  return {
    ...session,
    turns: session.turns.slice(0, -1),
    currentVisitDarts: darts.slice(0, thrown < darts.length ? thrown : -1),
  }
}

/**
 * Edits a dart either in the active visit (`turnIndex === null`) or in a committed turn
 * (e.g. fixing a camera misread right after darts were pulled!).
 * Preserves `detected` camera ground truth so Photos eval export captures detected vs corrected!
 */
export function adjustDartInSession(
  session: MatchSession,
  target: { turnIndex: number | null; slotIndex: number },
  segment: number,
  multiplier: ScoreMultiplier
): MatchSession {
  const { label, score } = formatDartLabel(segment, multiplier)

  const patchList = (list: readonly GameDart[]): GameDart[] =>
    list.map((d, idx) => {
      if (idx !== target.slotIndex) return d
      const corrected = d.detected
        ? label !== d.detected.label || score !== Math.round(d.detected.score)
        : d.corrected
      return {
        ...d,
        label,
        segment,
        multiplier,
        score,
        corrected,
        assumed: undefined,
      }
    })

  if (target.turnIndex === null) {
    if (!session.currentVisitDarts[target.slotIndex]) return session
    return {
      ...session,
      currentVisitDarts: patchList(session.currentVisitDarts),
    }
  }

  const existingTurn = session.turns[target.turnIndex]
  if (!existingTurn || !existingTurn.darts[target.slotIndex]) return session

  return {
    ...session,
    turns: session.turns.map((t, i) =>
      i === target.turnIndex ? { ...t, darts: patchList(t.darts) } : t
    ),
  }
}

/**
 * Converts a finished MatchSnapshot into a persistent CompletedMatchRecord for leaderboard & history.
 */
export function buildCompletedMatchRecord(
  session: MatchSession,
  snapshot: MatchSnapshot,
  completedAt?: string
): CompletedMatchRecord | null {
  if (!snapshot.isFinished || !snapshot.matchWinnerId) return null
  return {
    id: session.id,
    mode: session.config.mode,
    modeSummary: formatModeSummary(session.config),
    startedAt: session.startedAt,
    completedAt: completedAt ?? new Date().toISOString(),
    winnerId: snapshot.matchWinnerId,
    playerIds: [...session.config.playerIds],
    standings: [...snapshot.standings],
    players: session.config.playerIds.map((pid) => snapshot.playerStats[pid]!),
    config: session.config,
  }
}
