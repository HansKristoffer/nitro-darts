import { beforeEach, describe, expect, test } from 'bun:test'
import { clearMemoryKVStores } from '@hanskristoffer/nitro-kit'
import {
  addPlayer,
  deletePlayer,
  getPlayerDisplay,
  loadPlayers,
  updatePlayer,
} from './playerStorage'
import { clearAllMatches, loadMatches, recordCompletedMatch } from './matchStorage'
import {
  buildBarChartJson,
  computeLeaderboard,
  computePlayerDetail,
  startOfWeek,
} from './stats'
import { DEFAULT_MATCH_CONFIG, type CompletedMatchRecord } from './types'

function makeCompletedMatch(params: {
  id: string
  completedAt: string
  winnerId: string
  loserId: string
  winnerAvgPts: number
  loserAvgPts: number
  winnerBestVisit?: number
}): CompletedMatchRecord {
  const darts = 15
  return {
    id: params.id,
    mode: 'x01',
    modeSummary: '501 DO',
    startedAt: params.completedAt,
    completedAt: params.completedAt,
    winnerId: params.winnerId,
    playerIds: [params.winnerId, params.loserId],
    standings: [params.winnerId, params.loserId],
    players: [
      {
        playerId: params.winnerId,
        dartsThrown: darts,
        totalRawPoints: Math.round((params.winnerAvgPts / 3) * darts),
        threeDartAvg: params.winnerAvgPts,
        firstNineAvg: params.winnerAvgPts + 5,
        bestVisit: params.winnerBestVisit ?? 140,
        tons: 1,
        ton40s: 1,
        oneEighties: 0,
        checkoutAttempts: 2,
        checkoutsHit: 1,
        highestCheckout: 80,
        cricketMarks: 0,
        cricketRounds: 0,
        cricketMpr: null,
        finalScore: 0,
        legsWon: 1,
        setsWon: 1,
        segmentHits: { T20: 5, S20: 8, D20: 2 },
      },
      {
        playerId: params.loserId,
        dartsThrown: darts,
        totalRawPoints: Math.round((params.loserAvgPts / 3) * darts),
        threeDartAvg: params.loserAvgPts,
        firstNineAvg: params.loserAvgPts,
        bestVisit: 85,
        tons: 0,
        ton40s: 0,
        oneEighties: 0,
        checkoutAttempts: 1,
        checkoutsHit: 0,
        highestCheckout: 0,
        cricketMarks: 0,
        cricketRounds: 0,
        cricketMpr: null,
        finalScore: 112,
        legsWon: 0,
        setsWon: 0,
        segmentHits: { S20: 9, S5: 6 },
      },
    ],
    config: { ...DEFAULT_MATCH_CONFIG, playerIds: [params.winnerId, params.loserId] },
  }
}

describe('playerStorage & display formatting', () => {
  beforeEach(() => {
    clearMemoryKVStores()
  })

  test('shows nickname as primary with real name as small secondary when nickname is set', () => {
    const withNick = getPlayerDisplay({
      name: 'Hans Kristoffer',
      nickname: 'The Sniper',
      avatarColor: '#F59E0B',
    })
    expect(withNick.primary).toBe('The Sniper')
    expect(withNick.secondary).toBe('Hans Kristoffer')
    expect(withNick.initials).toBe('TS')

    const noNick = getPlayerDisplay({
      name: 'Mads',
      avatarColor: '#10B981',
    })
    expect(noNick.primary).toBe('Mads')
    expect(noNick.secondary).toBeNull()
    expect(noNick.initials).toBe('MA')
  })

  test('persists add, update, and delete players in MMKV store', () => {
    const p1 = addPlayer({ name: 'Hans', nickname: 'Bullseye' })
    const p2 = addPlayer({ name: 'Emma' })
    expect(loadPlayers()).toHaveLength(2)

    const updated = updatePlayer(p2.id, { nickname: 'Triple Twenty' })
    expect(updated?.nickname).toBe('Triple Twenty')
    expect(loadPlayers().find((p) => p.id === p2.id)?.nickname).toBe('Triple Twenty')

    deletePlayer(p1.id)
    expect(loadPlayers().map((p) => p.id)).toEqual([p2.id])
  })
})

describe('leaderboard & player analytics', () => {
  beforeEach(() => {
    clearMemoryKVStores()
    clearAllMatches()
  })

  test('computes weekly vs all-time rankings, ELO deltas, head-to-head, and chart data', () => {
    const p1 = addPlayer({ name: 'Hans', nickname: 'Sniper' })
    const p2 = addPlayer({ name: 'Mads' })
    const p3 = addPlayer({ name: 'Sofie', nickname: 'Ace' })
    const players = [p1, p2, p3]

    // Fixed reference "now": Wednesday 2026-12-30 14:00 local time
    const now = new Date(2026, 11, 30, 14, 0, 0)
    const weekStart = startOfWeek(now)
    const prevWeekDay = new Date(weekStart.getTime() - 2 * 24 * 60 * 60 * 1000)
    const thisWeekMon = new Date(weekStart.getTime() + 10 * 60 * 60 * 1000)
    const thisWeekTue = new Date(weekStart.getTime() + 34 * 60 * 60 * 1000)

    recordCompletedMatch(
      makeCompletedMatch({
        id: 'm1',
        completedAt: prevWeekDay.toISOString(),
        winnerId: p2.id,
        loserId: p1.id,
        winnerAvgPts: 60,
        loserAvgPts: 48,
      })
    )
    recordCompletedMatch(
      makeCompletedMatch({
        id: 'm2',
        completedAt: thisWeekMon.toISOString(),
        winnerId: p1.id,
        loserId: p2.id,
        winnerAvgPts: 72,
        loserAvgPts: 54,
        winnerBestVisit: 140,
      })
    )
    recordCompletedMatch(
      makeCompletedMatch({
        id: 'm3',
        completedAt: thisWeekTue.toISOString(),
        winnerId: p1.id,
        loserId: p3.id,
        winnerAvgPts: 78,
        loserAvgPts: 45,
        winnerBestVisit: 160,
      })
    )

    const allMatches = loadMatches()
    expect(allMatches).toHaveLength(3)

    // Weekly view: only m2 & m3 count! P1 is #1 with 2 wins and positive avg delta vs last week (75 vs 48)
    const weekly = computeLeaderboard(players, allMatches, 'week', now)
    expect(weekly.pulse.totalMatches).toBe(2)
    expect(weekly.entries[0]?.playerId).toBe(p1.id)
    expect(weekly.entries[0]?.wins).toBe(2)
    expect(weekly.entries[0]?.threeDartAvg).toBe(75)
    expect(weekly.entries[0]?.avgDeltaWeek).toBe(27)
    expect(weekly.entries[0]?.ratingDeltaWeek).toBeGreaterThan(0)
    expect(weekly.entries[0]?.checkoutRate).toBe(50)

    // Player detail for P1
    const detail = computePlayerDetail(p1.id, players, allMatches, 'all', now)
    expect(detail).not.toBeNull()
    expect(detail?.headToHead).toHaveLength(2)
    const vsMads = detail?.headToHead.find((h) => h.opponentId === p2.id)
    expect(vsMads).toEqual({ opponentId: p2.id, wins: 1, losses: 1, matches: 2 })
    expect(detail?.progressBuckets).toHaveLength(6)

    const chartJson = buildBarChartJson(detail!.progressBuckets, 'avg', '#F59E0B')
    const parsedChart = JSON.parse(chartJson)
    expect(parsedChart.buckets).toHaveLength(6)
    expect(parsedChart.maxValue).toBeGreaterThanOrEqual(60)
  })
})
