import type {
  CompletedMatchRecord,
  GameMode,
  Player,
  PlayerMatchSummary,
  StatsTimeframe,
} from './types'

export interface LeaderboardEntry {
  playerId: string
  rank: number
  rating: number
  ratingDeltaWeek: number
  matchesPlayed: number
  wins: number
  winRate: number
  threeDartAvg: number
  prevWeekThreeDartAvg: number | null
  avgDeltaWeek: number | null
  firstNineAvg: number | null
  bestVisit: number
  tons: number
  ton40s: number
  oneEighties: number
  checkoutRate: number | null
  highestCheckout: number
  cricketMpr: number | null
  currentStreak: number
  bestStreak: number
  dartsThrown: number
  favoriteBed: string | null
  favoriteBedHits: number
}

export interface OfficePulseSummary {
  totalMatches: number
  totalDarts: number
  leaderOfPeriod: LeaderboardEntry | null
  hottestAverage: LeaderboardEntry | null
  longestStreak: LeaderboardEntry | null
  highestVisitRecord: { playerId: string; score: number } | null
}

export interface HeadToHeadRecord {
  opponentId: string
  wins: number
  losses: number
  matches: number
}

export interface ModeRecord {
  mode: GameMode
  played: number
  wins: number
  winRate: number
}

export interface ChartBucket {
  label: string
  avg: number
  wins: number
  matches: number
}

export interface PlayerDetailAnalytics {
  entry: LeaderboardEntry
  headToHead: HeadToHeadRecord[]
  modeBreakdown: ModeRecord[]
  recentMatches: CompletedMatchRecord[]
  progressBuckets: ChartBucket[]
  topSegments: { label: string; hits: number }[]
}

const INITIAL_ELO = 1000

/** Returns Monday 00:00:00 local time for the ISO week containing `date`. */
export function startOfWeek(date: Date): Date {
  const d = new Date(date.getFullYear(), date.getMonth(), date.getDate())
  const day = d.getDay() // 0 = Sun, 1 = Mon...
  const diff = day === 0 ? -6 : 1 - day
  d.setDate(d.getDate() + diff)
  return d
}

export function startOfMonth(date: Date): Date {
  return new Date(date.getFullYear(), date.getMonth(), 1)
}

export function filterMatchesByTimeframe(
  matches: readonly CompletedMatchRecord[],
  timeframe: StatsTimeframe,
  now = new Date()
): CompletedMatchRecord[] {
  if (timeframe === 'all') return [...matches]
  const cutoff = timeframe === 'week' ? startOfWeek(now).getTime() : startOfMonth(now).getTime()
  return matches.filter((m) => new Date(m.completedAt).getTime() >= cutoff)
}

/**
 * Multi-player pairwise ELO rating across chronological matches.
 * Solo practice matches (1 player) do not change ELO.
 */
export function computeRatings(
  playerIds: readonly string[],
  matches: readonly CompletedMatchRecord[],
  cutoffIso?: number
): Record<string, number> {
  const ratings: Record<string, number> = {}
  for (const id of playerIds) ratings[id] = INITIAL_ELO

  const sorted = [...matches].sort(
    (a, b) => new Date(a.completedAt).getTime() - new Date(b.completedAt).getTime()
  )

  for (const match of sorted) {
    const ts = new Date(match.completedAt).getTime()
    if (cutoffIso !== undefined && ts >= cutoffIso) break
    if (match.standings.length < 2) continue

    const participants = match.standings
    const k = 28 / Math.max(1, participants.length - 1)
    const deltas: Record<string, number> = {}
    for (const id of participants) {
      if (ratings[id] === undefined) ratings[id] = INITIAL_ELO
      deltas[id] = 0
    }

    for (let i = 0; i < participants.length; i++) {
      for (let j = i + 1; j < participants.length; j++) {
        const winner = participants[i]!
        const loser = participants[j]!
        const rw = ratings[winner]!
        const rl = ratings[loser]!
        const expectedW = 1 / (1 + Math.pow(10, (rl - rw) / 400))
        const shift = k * (1 - expectedW)
        deltas[winner] = (deltas[winner] ?? 0) + shift
        deltas[loser] = (deltas[loser] ?? 0) - shift
      }
    }

    for (const id of participants) {
      ratings[id] = Math.round((ratings[id] ?? INITIAL_ELO) + (deltas[id] ?? 0))
    }
  }

  return ratings
}

function aggregatePlayerMatches(
  playerId: string,
  matches: readonly CompletedMatchRecord[]
): {
  matchesPlayed: number
  wins: number
  dartsThrown: number
  totalRawPoints: number
  firstNineSum: number
  firstNineCount: number
  bestVisit: number
  tons: number
  ton40s: number
  oneEighties: number
  checkoutAttempts: number
  checkoutsHit: number
  highestCheckout: number
  cricketMarks: number
  cricketRounds: number
  currentStreak: number
  bestStreak: number
  segmentHits: Record<string, number>
} {
  const chronological = matches
    .filter((m) => m.playerIds.includes(playerId))
    .sort((a, b) => new Date(a.completedAt).getTime() - new Date(b.completedAt).getTime())

  let wins = 0
  let dartsThrown = 0
  let totalRawPoints = 0
  let firstNineSum = 0
  let firstNineCount = 0
  let bestVisit = 0
  let tons = 0
  let ton40s = 0
  let oneEighties = 0
  let checkoutAttempts = 0
  let checkoutsHit = 0
  let highestCheckout = 0
  let cricketMarks = 0
  let cricketRounds = 0
  let currentStreak = 0
  let bestStreak = 0
  const segmentHits: Record<string, number> = {}

  for (const m of chronological) {
    const p: PlayerMatchSummary | undefined = m.players.find((x) => x.playerId === playerId)
    const isWin = m.winnerId === playerId && m.playerIds.length > 1
    const isSoloWin = m.winnerId === playerId && m.playerIds.length === 1

    if (isWin || isSoloWin) {
      wins += 1
      currentStreak += 1
      if (currentStreak > bestStreak) bestStreak = currentStreak
    } else {
      currentStreak = 0
    }

    if (!p) continue
    dartsThrown += p.dartsThrown
    totalRawPoints += p.totalRawPoints
    if (p.firstNineAvg !== null) {
      firstNineSum += p.firstNineAvg
      firstNineCount += 1
    }
    if (p.bestVisit > bestVisit) bestVisit = p.bestVisit
    tons += p.tons
    ton40s += p.ton40s
    oneEighties += p.oneEighties
    checkoutAttempts += p.checkoutAttempts
    checkoutsHit += p.checkoutsHit
    if (p.highestCheckout > highestCheckout) highestCheckout = p.highestCheckout
    cricketMarks += p.cricketMarks
    cricketRounds += p.cricketRounds
    for (const [seg, count] of Object.entries(p.segmentHits)) {
      segmentHits[seg] = (segmentHits[seg] ?? 0) + count
    }
  }

  return {
    matchesPlayed: chronological.length,
    wins,
    dartsThrown,
    totalRawPoints,
    firstNineSum,
    firstNineCount,
    bestVisit,
    tons,
    ton40s,
    oneEighties,
    checkoutAttempts,
    checkoutsHit,
    highestCheckout,
    cricketMarks,
    cricketRounds,
    currentStreak,
    bestStreak,
    segmentHits,
  }
}

export function computeLeaderboard(
  players: readonly Player[],
  allMatches: readonly CompletedMatchRecord[],
  timeframe: StatsTimeframe,
  now = new Date()
): { entries: LeaderboardEntry[]; pulse: OfficePulseSummary } {
  const playerIds = players.map((p) => p.id)
  const scopedMatches = filterMatchesByTimeframe(allMatches, timeframe, now)

  const weekStartMs = startOfWeek(now).getTime()
  const prevWeekStartMs = weekStartMs - 7 * 24 * 60 * 60 * 1000
  const prevWeekMatches = allMatches.filter((m) => {
    const t = new Date(m.completedAt).getTime()
    return t >= prevWeekStartMs && t < weekStartMs
  })

  const currentRatings = computeRatings(playerIds, allMatches)
  const beforeWeekRatings = computeRatings(playerIds, allMatches, weekStartMs)

  const entries: LeaderboardEntry[] = players.map((player) => {
    const agg = aggregatePlayerMatches(player.id, scopedMatches)
    const prevAgg = aggregatePlayerMatches(player.id, prevWeekMatches)

    const threeDartAvg =
      agg.dartsThrown > 0 ? Number(((agg.totalRawPoints / agg.dartsThrown) * 3).toFixed(1)) : 0
    const prevWeekThreeDartAvg =
      prevAgg.dartsThrown > 0
        ? Number(((prevAgg.totalRawPoints / prevAgg.dartsThrown) * 3).toFixed(1))
        : null
    const avgDeltaWeek =
      agg.dartsThrown > 0 && prevWeekThreeDartAvg !== null
        ? Number((threeDartAvg - prevWeekThreeDartAvg).toFixed(1))
        : null

    let favoriteBed: string | null = null
    let favoriteBedHits = 0
    for (const [bed, hits] of Object.entries(agg.segmentHits)) {
      if (hits > favoriteBedHits) {
        favoriteBedHits = hits
        favoriteBed = bed
      }
    }

    const rating = currentRatings[player.id] ?? INITIAL_ELO
    const ratingBeforeWeek = beforeWeekRatings[player.id] ?? INITIAL_ELO

    return {
      playerId: player.id,
      rank: 0,
      rating,
      ratingDeltaWeek: rating - ratingBeforeWeek,
      matchesPlayed: agg.matchesPlayed,
      wins: agg.wins,
      winRate: agg.matchesPlayed > 0 ? Math.round((agg.wins / agg.matchesPlayed) * 100) : 0,
      threeDartAvg,
      prevWeekThreeDartAvg,
      avgDeltaWeek,
      firstNineAvg:
        agg.firstNineCount > 0
          ? Number((agg.firstNineSum / agg.firstNineCount).toFixed(1))
          : null,
      bestVisit: agg.bestVisit,
      tons: agg.tons,
      ton40s: agg.ton40s,
      oneEighties: agg.oneEighties,
      checkoutRate:
        agg.checkoutAttempts > 0
          ? Math.round((agg.checkoutsHit / agg.checkoutAttempts) * 100)
          : null,
      highestCheckout: agg.highestCheckout,
      cricketMpr:
        agg.cricketRounds > 0
          ? Number((agg.cricketMarks / agg.cricketRounds).toFixed(2))
          : null,
      currentStreak: agg.currentStreak,
      bestStreak: agg.bestStreak,
      dartsThrown: agg.dartsThrown,
      favoriteBed,
      favoriteBedHits,
    }
  })

  // Sort: active players first; in 'week'/'month' sort by Wins -> WinRate -> 3DA -> ELO;
  // in 'all' sort by ELO -> Wins -> 3DA
  entries.sort((a, b) => {
    const aActive = a.matchesPlayed > 0 ? 1 : 0
    const bActive = b.matchesPlayed > 0 ? 1 : 0
    if (bActive !== aActive) return bActive - aActive

    if (timeframe === 'all') {
      if (b.rating !== a.rating) return b.rating - a.rating
      if (b.wins !== a.wins) return b.wins - a.wins
      return b.threeDartAvg - a.threeDartAvg
    }

    if (b.wins !== a.wins) return b.wins - a.wins
    if (b.winRate !== a.winRate) return b.winRate - a.winRate
    if (b.threeDartAvg !== a.threeDartAvg) return b.threeDartAvg - a.threeDartAvg
    return b.rating - a.rating
  })

  entries.forEach((e, idx) => {
    e.rank = idx + 1
  })

  const activeEntries = entries.filter((e) => e.matchesPlayed > 0)
  const totalDarts = activeEntries.reduce((s, e) => s + e.dartsThrown, 0)

  const hottestAverage =
    activeEntries.length > 0
      ? [...activeEntries].sort((a, b) => b.threeDartAvg - a.threeDartAvg)[0]!
      : null
  const longestStreak =
    activeEntries.length > 0
      ? [...activeEntries].sort((a, b) => b.currentStreak - a.currentStreak || b.bestStreak - a.bestStreak)[0]!
      : null

  let highestVisitRecord: { playerId: string; score: number } | null = null
  for (const e of activeEntries) {
    if (e.bestVisit > 0 && (!highestVisitRecord || e.bestVisit > highestVisitRecord.score)) {
      highestVisitRecord = { playerId: e.playerId, score: e.bestVisit }
    }
  }

  return {
    entries,
    pulse: {
      totalMatches: scopedMatches.length,
      totalDarts,
      leaderOfPeriod: activeEntries[0] ?? null,
      hottestAverage,
      longestStreak: longestStreak && longestStreak.currentStreak > 0 ? longestStreak : null,
      highestVisitRecord,
    },
  }
}

const DAY_LABELS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'] as const

export function computePlayerDetail(
  playerId: string,
  players: readonly Player[],
  allMatches: readonly CompletedMatchRecord[],
  timeframe: StatsTimeframe,
  now = new Date()
): PlayerDetailAnalytics | null {
  const { entries } = computeLeaderboard(players, allMatches, timeframe, now)
  const entry = entries.find((e) => e.playerId === playerId)
  if (!entry) return null

  const scopedMatches = filterMatchesByTimeframe(allMatches, timeframe, now)
  const playerMatches = scopedMatches
    .filter((m) => m.playerIds.includes(playerId))
    .sort((a, b) => new Date(b.completedAt).getTime() - new Date(a.completedAt).getTime())

  // Head-to-head against every other player in allMatches (or scopedMatches)
  const h2hMap = new Map<string, HeadToHeadRecord>()
  for (const m of playerMatches) {
    if (m.standings.length < 2) continue
    const myRank = m.standings.indexOf(playerId)
    if (myRank < 0) continue
    for (const oppId of m.playerIds) {
      if (oppId === playerId) continue
      const oppRank = m.standings.indexOf(oppId)
      if (oppRank < 0) continue
      const cur = h2hMap.get(oppId) ?? { opponentId: oppId, wins: 0, losses: 0, matches: 0 }
      cur.matches += 1
      if (myRank < oppRank) cur.wins += 1
      else cur.losses += 1
      h2hMap.set(oppId, cur)
    }
  }
  const headToHead = [...h2hMap.values()].sort((a, b) => b.matches - a.matches || b.wins - a.wins)

  // Mode breakdown
  const modeMap = new Map<GameMode, { played: number; wins: number }>()
  for (const m of playerMatches) {
    const cur = modeMap.get(m.mode) ?? { played: 0, wins: 0 }
    cur.played += 1
    if (m.winnerId === playerId) cur.wins += 1
    modeMap.set(m.mode, cur)
  }
  const modeBreakdown: ModeRecord[] = [...modeMap.entries()]
    .map(([mode, v]) => ({
      mode,
      played: v.played,
      wins: v.wins,
      winRate: v.played > 0 ? Math.round((v.wins / v.played) * 100) : 0,
    }))
    .sort((a, b) => b.played - a.played)

  // Top segments
  const segTotals: Record<string, number> = {}
  for (const m of playerMatches) {
    const p = m.players.find((x) => x.playerId === playerId)
    if (!p) continue
    for (const [seg, hits] of Object.entries(p.segmentHits)) {
      segTotals[seg] = (segTotals[seg] ?? 0) + hits
    }
  }
  const topSegments = Object.entries(segTotals)
    .map(([label, hits]) => ({ label, hits }))
    .sort((a, b) => b.hits - a.hits)
    .slice(0, 6)

  // Progress buckets for BarChartView:
  // - 'week': Mon..Sun of current week
  // - 'month' / 'all': last 6 ISO weeks
  const progressBuckets: ChartBucket[] = []
  if (timeframe === 'week') {
    const weekStart = startOfWeek(now)
    for (let d = 0; d < 7; d++) {
      const dayStart = new Date(weekStart.getFullYear(), weekStart.getMonth(), weekStart.getDate() + d).getTime()
      const dayEnd = dayStart + 24 * 60 * 60 * 1000
      const dayMatches = playerMatches.filter((m) => {
        const t = new Date(m.completedAt).getTime()
        return t >= dayStart && t < dayEnd
      })
      let pts = 0
      let darts = 0
      let wins = 0
      for (const m of dayMatches) {
        if (m.winnerId === playerId) wins += 1
        const p = m.players.find((x) => x.playerId === playerId)
        if (p) {
          pts += p.totalRawPoints
          darts += p.dartsThrown
        }
      }
      progressBuckets.push({
        label: DAY_LABELS[d]!,
        avg: darts > 0 ? Number(((pts / darts) * 3).toFixed(1)) : 0,
        wins,
        matches: dayMatches.length,
      })
    }
  } else {
    const thisWeekStart = startOfWeek(now)
    const weekMs = 7 * 24 * 60 * 60 * 1000
    for (let w = 5; w >= 0; w--) {
      const wStart = thisWeekStart.getTime() - w * weekMs
      const wEnd = wStart + weekMs
      const wMatches = allMatches.filter((m) => {
        if (!m.playerIds.includes(playerId)) return false
        const t = new Date(m.completedAt).getTime()
        return t >= wStart && t < wEnd
      })
      let pts = 0
      let darts = 0
      let wins = 0
      for (const m of wMatches) {
        if (m.winnerId === playerId) wins += 1
        const p = m.players.find((x) => x.playerId === playerId)
        if (p) {
          pts += p.totalRawPoints
          darts += p.dartsThrown
        }
      }
      progressBuckets.push({
        label: w === 0 ? 'Now' : `W-${w}`,
        avg: darts > 0 ? Number(((pts / darts) * 3).toFixed(1)) : 0,
        wins,
        matches: wMatches.length,
      })
    }
  }

  return {
    entry,
    headToHead,
    modeBreakdown,
    recentMatches: playerMatches.slice(0, 12),
    progressBuckets,
    topSegments,
  }
}

export function buildBarChartJson(
  buckets: readonly ChartBucket[],
  metric: 'avg' | 'wins',
  color: string
): string {
  const maxVal = Math.max(
    metric === 'avg' ? 60 : 3,
    ...buckets.map((b) => (metric === 'avg' ? b.avg : b.wins))
  )
  return JSON.stringify({
    maxValue: Math.ceil(maxVal * 1.15),
    sections: 3,
    buckets: buckets.map((b) => ({
      segments: [{ value: metric === 'avg' ? b.avg : b.wins, color }],
    })),
  })
}
