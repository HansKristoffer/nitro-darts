import { beforeEach, describe, expect, test } from 'bun:test'
import { clearMemoryKVStores } from '@hanskristoffer/nitro-kit'
import type { DartHitEvent } from 'app-dartcamera'
import {
  addCameraDartToSession,
  addManualDartToSession,
  adjustDartInSession,
  advanceTurnInSession,
  buildCompletedMatchRecord,
  createMatchSession,
  evaluateMatch,
  formatModeSummary,
} from './engine'
import { clearAllMatches, loadMatches, recordCompletedMatch } from './matchStorage'
import {
  addPlayer,
  getPlayerDisplay,
  loadLastConfig,
  loadLastSquad,
  saveLastConfig,
  saveLastSquad,
} from './playerStorage'
import { computeLeaderboard, computePlayerDetail } from './stats'
import { DEFAULT_MATCH_CONFIG } from './types'
import { buildEvalPhotoPayloadFromDarts } from './visit'

function camHit(id: number, label: string, segment: number, multiplier: number, score: number): DartHitEvent {
  return {
    id,
    label,
    segment,
    multiplier,
    score,
    xMm: 1.5,
    yMm: -102.5,
    rMm: 102.5,
    angleDeg: 0.8,
    normX: 0.51,
    normY: 0.31,
    confidence: 0.62,
    diffPixels: 185,
  }
}

describe('full office game flow & eval photo export', () => {
  beforeEach(() => {
    clearMemoryKVStores()
    clearAllMatches()
  })

  test('runs a complete office session: roster -> camera auto-score + error fix photo -> victory -> weekly leaderboard', () => {
    // 1. Add office players (with & without nicknames)
    const hans = addPlayer({ name: 'Hans', nickname: 'The Sniper' })
    const mads = addPlayer({ name: 'Mads' })
    const sofie = addPlayer({ name: 'Sofie', nickname: 'Bullseye' })

    expect(getPlayerDisplay(hans)).toMatchObject({ primary: 'The Sniper', secondary: 'Hans' })
    expect(getPlayerDisplay(mads)).toMatchObject({ primary: 'Mads', secondary: null })
    expect(getPlayerDisplay(sofie)).toMatchObject({ primary: 'Bullseye', secondary: 'Sofie' })

    saveLastSquad([hans.id, mads.id, sofie.id])
    expect(loadLastSquad()).toEqual([hans.id, mads.id, sofie.id])

    const configBase = {
      ...DEFAULT_MATCH_CONFIG,
      mode: 'x01' as const,
      x01: { ...DEFAULT_MATCH_CONFIG.x01, startScore: 170 as const, outRule: 'double' as const },
    }
    saveLastConfig(configBase)
    expect(loadLastConfig().x01.startScore).toBe(170)

    // 2. Start 170 Double-Out match
    let session = createMatchSession({ ...configBase, playerIds: [hans.id, mads.id, sofie.id] })

    // Hans throws T20, camera misreads 2nd dart as S5 (really T20!), 3rd dart S10
    session = addCameraDartToSession(session, camHit(1, 'T20', 20, 3, 60))
    session = addCameraDartToSession(session, camHit(2, 'S5', 5, 1, 5))
    session = addCameraDartToSession(session, camHit(3, 'S10', 10, 1, 10))

    // User fixes Dart 2 (S5 -> T20): remaining drops from 95 -> 40!
    session = adjustDartInSession(session, { turnIndex: null, slotIndex: 1 }, 20, 3)
    let snap = evaluateMatch(session)
    expect(snap.x01[hans.id]?.remaining).toBe(40)
    expect(snap.currentVisitDarts[1]?.corrected).toBe(true)
    expect(snap.currentVisitDarts[1]?.detected?.label).toBe('S5')
    expect(snap.currentVisitDarts[1]?.label).toBe('T20')

    // Build Photos eval payload — must preserve detected S5 vs corrected T20 + game mode + player
    const evalPayload = buildEvalPhotoPayloadFromDarts({
      darts: snap.currentVisitDarts,
      calibration: [
        { normX: 0.44, normY: 0.24 },
        { normX: 0.78, normY: 0.47 },
        { normX: 0.54, normY: 0.8 },
        { normX: 0.23, normY: 0.55 },
      ],
      cameraName: 'Logitech Brio 500',
      resolutionWidth: 1920,
      resolutionHeight: 1080,
      gameMode: formatModeSummary(session.config),
      playerName: getPlayerDisplay(hans).primary,
      capturedAtIso: '2026-12-29T15:00:00Z',
    })
    expect(evalPayload.caption).toContain('170 DO')
    expect(evalPayload.caption).toContain('Detected [D1:T20 D2:S5 D3:S10]')
    expect(evalPayload.caption).toContain('Corrected [D1:T20 D2:T20 D3:S10] (130 pts)')
    const meta = JSON.parse(evalPayload.metadataJson)
    expect(meta.schema).toBe('nitro-darts-visit-v2')
    expect(meta.playerName).toBe('The Sniper')
    expect(meta.corrected).toBe(true)
    expect(meta.darts[1].detected.label).toBe('S5')
    expect(meta.darts[1].final.label).toBe('T20')

    // Darts pulled -> advance to Mads -> Mads throws 3x S20 -> pull -> Sofie throws 3x S1 -> pull
    session = advanceTurnInSession(session)
    session = addManualDartToSession(session, 20, 1)
    session = addManualDartToSession(session, 20, 1)
    session = addManualDartToSession(session, 20, 1)
    session = advanceTurnInSession(session)

    // Realize Mads's 3rd dart was actually T20 while Sofie is up -> fix previous turn (turnIndex 1)!
    session = adjustDartInSession(session, { turnIndex: 1, slotIndex: 2 }, 20, 3)
    expect(evaluateMatch(session).x01[mads.id]?.remaining).toBe(70)

    session = addManualDartToSession(session, 1, 1)
    session = addManualDartToSession(session, 1, 1)
    session = addManualDartToSession(session, 1, 1)
    session = advanceTurnInSession(session)

    // Hans checks out 40 with D20!
    session = addCameraDartToSession(session, camHit(4, 'D20', 20, 2, 40))
    snap = evaluateMatch(session)
    expect(snap.isFinished).toBe(true)
    expect(snap.matchWinnerId).toBe(hans.id)
    expect(snap.standings).toEqual([hans.id, mads.id, sofie.id])

    // 3. Persist match & verify weekly leaderboard + player stats
    const now = new Date(2026, 11, 29, 15, 30, 0)
    const record = buildCompletedMatchRecord(session, snap, now.toISOString())!
    recordCompletedMatch(record)
    expect(loadMatches()).toHaveLength(1)

    const { entries, pulse } = computeLeaderboard([hans, mads, sofie], loadMatches(), 'week', now)
    expect(pulse.totalMatches).toBe(1)
    expect(entries[0]?.playerId).toBe(hans.id)
    expect(entries[0]?.wins).toBe(1)
    expect(entries[0]?.rating).toBeGreaterThan(1000)
    expect(entries[0]?.highestCheckout).toBe(40)

    const hansDetail = computePlayerDetail(hans.id, [hans, mads, sofie], loadMatches(), 'week', now)!
    expect(hansDetail.headToHead).toHaveLength(2)
    expect(hansDetail.headToHead.every((h) => h.wins === 1 && h.losses === 0)).toBe(true)
    expect(hansDetail.progressBuckets).toHaveLength(7)
  })
})
