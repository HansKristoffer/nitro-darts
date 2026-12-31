import type { DartHitEvent } from 'app-dartcamera'
import type { ScoreMultiplier } from './visit'

export type GameMode =
  | 'x01'
  | 'cricket'
  | 'around_the_clock'
  | 'shanghai'
  | 'killer'
  | 'count_up'

export type X01StartScore = 170 | 301 | 501 | 701
export type X01InRule = 'straight' | 'double'
export type X01OutRule = 'straight' | 'double' | 'master'
export type CricketVariant = 'standard' | 'cut_throat' | 'no_score'
export type AroundTheClockOrder = 'ascending' | 'descending' | 'random'

export interface X01Settings {
  startScore: X01StartScore
  inRule: X01InRule
  outRule: X01OutRule
  legsToWin: number
  setsToWin: number
  showCheckoutHints: boolean
}

export interface CricketSettings {
  variant: CricketVariant
}

export interface AroundTheClockSettings {
  order: AroundTheClockOrder
  skipMultipliers: boolean
  includeBull: boolean
}

export interface ShanghaiSettings {
  rounds: 7 | 20
}

export interface KillerSettings {
  lives: 3 | 5
}

export interface CountUpSettings {
  rounds: 5 | 8 | 10
}

export interface MatchConfig {
  mode: GameMode
  playerIds: string[]
  x01: X01Settings
  cricket: CricketSettings
  aroundTheClock: AroundTheClockSettings
  shanghai: ShanghaiSettings
  killer: KillerSettings
  countUp: CountUpSettings
  /** Fixed seed for deterministic Random ATC or Killer number assignments. */
  seed?: number
}

export const DEFAULT_MATCH_CONFIG: Omit<MatchConfig, 'playerIds'> = {
  mode: 'x01',
  x01: {
    startScore: 501,
    inRule: 'straight',
    outRule: 'double',
    legsToWin: 1,
    setsToWin: 1,
    showCheckoutHints: true,
  },
  cricket: {
    variant: 'standard',
  },
  aroundTheClock: {
    order: 'ascending',
    skipMultipliers: true,
    includeBull: true,
  },
  shanghai: {
    rounds: 7,
  },
  killer: {
    lives: 3,
  },
  countUp: {
    rounds: 8,
  },
}

export interface Player {
  id: string
  name: string
  nickname?: string
  avatarColor: string
  createdAt: string
}

export interface PlayerDisplay {
  primary: string
  secondary: string | null
  initials: string
  color: string
}

export interface GameDart {
  readonly id: string
  readonly slot: 1 | 2 | 3
  readonly label: string
  readonly segment: number
  readonly multiplier: ScoreMultiplier
  readonly score: number
  readonly source: 'camera' | 'manual'
  readonly detected?: DartHitEvent
  readonly corrected: boolean
  /** Counted as a miss because the turn ended without it. Undo takes it back. */
  readonly assumed?: boolean
}

export interface TurnRecord {
  readonly turnIndex: number
  readonly playerId: string
  readonly legIndex: number
  readonly roundNumber: number
  readonly darts: readonly GameDart[]
}

export type CricketTarget = 20 | 19 | 18 | 17 | 16 | 15 | 25
export const CRICKET_TARGETS: readonly CricketTarget[] = [20, 19, 18, 17, 16, 15, 25]

export type CalloutTone = 'gold' | 'emerald' | 'crimson' | 'cyan'

export interface MatchCallout {
  title: string
  subtitle?: string
  tone: CalloutTone
}

export interface X01PlayerState {
  remaining: number
  hasCheckedIn: boolean
  legsWonInSet: number
  setsWon: number
  totalLegsWon: number
  lastVisitScore: number | null
  lastVisitBust: boolean
  dartsInLeg: number
  firstNinePoints: number
  firstNineDarts: number
  checkoutAttempts: number
  checkoutsHit: number
  highestCheckout: number
}

export interface CricketPlayerState {
  points: number
  marks: Record<CricketTarget, number>
  totalMarks: number
  roundsPlayed: number
}

export interface AroundTheClockPlayerState {
  targetIndex: number
  targets: readonly number[]
  completed: boolean
  hits: number
}

export interface ShanghaiPlayerState {
  points: number
  shanghaiWon: boolean
  bestRoundScore: number
}

export interface KillerPlayerState {
  assignedNumber: number
  lives: number
  maxLives: number
  isKiller: boolean
  eliminated: boolean
  kills: number
}

export interface CountUpPlayerState {
  points: number
  roundsCompleted: number
  bestRoundScore: number
}

export interface PlayerMatchSummary {
  playerId: string
  dartsThrown: number
  totalRawPoints: number
  threeDartAvg: number
  firstNineAvg: number | null
  bestVisit: number
  tons: number
  ton40s: number
  oneEighties: number
  checkoutAttempts: number
  checkoutsHit: number
  highestCheckout: number
  cricketMarks: number
  cricketRounds: number
  cricketMpr: number | null
  finalScore: number
  legsWon: number
  setsWon: number
  segmentHits: Record<string, number>
}

export interface MatchSnapshot {
  config: MatchConfig
  startedAt: string
  currentPlayerIndex: number
  currentPlayerId: string
  currentRound: number
  currentLegIndex: number
  legStarterIndex: number
  currentVisitDarts: readonly GameDart[]
  currentVisitTotal: number
  currentVisitEndedEarly: boolean
  currentVisitBust: boolean
  /** True when the turn is complete (3 darts, bust, or leg/match won) and waiting to advance / pull darts. */
  awaitingTurnAdvance: boolean
  legJustWonBy: string | null
  matchWinnerId: string | null
  isFinished: boolean
  callout: MatchCallout | null
  turns: readonly TurnRecord[]
  /** Mode-specific player states keyed by playerId. */
  x01: Record<string, X01PlayerState>
  cricket: Record<string, CricketPlayerState>
  aroundTheClock: Record<string, AroundTheClockPlayerState>
  shanghai: Record<string, ShanghaiPlayerState>
  killer: Record<string, KillerPlayerState>
  countUp: Record<string, CountUpPlayerState>
  /** Live per-player aggregate stats for the current match. */
  playerStats: Record<string, PlayerMatchSummary>
  /** Ranking of playerIds from 1st to last at the current moment. */
  standings: string[]
}

export interface CompletedMatchRecord {
  id: string
  mode: GameMode
  modeSummary: string
  startedAt: string
  completedAt: string
  winnerId: string
  playerIds: string[]
  standings: string[]
  players: PlayerMatchSummary[]
  config: MatchConfig
}

export type StatsTimeframe = 'week' | 'month' | 'all'
