import { describe, expect, test } from 'bun:test'
import type { DartHitEvent } from 'app-dartcamera'
import {
  addCameraDartToSession,
  addManualDartToSession,
  adjustDartInSession,
  advanceOnBoardClear,
  advanceTurnInSession,
  buildCompletedMatchRecord,
  createMatchSession,
  endTurnInSession,
  evaluateMatch,
  type MatchSession,
  undoLastDartInSession,
  visitKey,
} from './engine'
import { DEFAULT_MATCH_CONFIG, type MatchConfig } from './types'

function makeConfig(overrides: Partial<MatchConfig> = {}): MatchConfig {
  return {
    ...DEFAULT_MATCH_CONFIG,
    playerIds: ['p1', 'p2'],
    seed: 100,
    ...overrides,
    x01: { ...DEFAULT_MATCH_CONFIG.x01, ...(overrides.x01 ?? {}) },
    cricket: { ...DEFAULT_MATCH_CONFIG.cricket, ...(overrides.cricket ?? {}) },
    aroundTheClock: {
      ...DEFAULT_MATCH_CONFIG.aroundTheClock,
      ...(overrides.aroundTheClock ?? {}),
    },
    shanghai: { ...DEFAULT_MATCH_CONFIG.shanghai, ...(overrides.shanghai ?? {}) },
    killer: { ...DEFAULT_MATCH_CONFIG.killer, ...(overrides.killer ?? {}) },
    countUp: { ...DEFAULT_MATCH_CONFIG.countUp, ...(overrides.countUp ?? {}) },
  }
}

function makeCameraHit(id: number, label: string, segment: number, multiplier: number, score: number): DartHitEvent {
  return {
    id,
    label,
    segment,
    multiplier,
    score,
    xMm: 0,
    yMm: -103,
    rMm: 103,
    angleDeg: 0,
    normX: 0.5,
    normY: 0.3,
    confidence: 0.85,
    diffPixels: 210,
  }
}

describe('game engine: X01', () => {
  test('scores 180, handles double-out bust, mid-turn camera fix, and checkout win', () => {
    let s = createMatchSession(
      makeConfig({
        mode: 'x01',
        x01: {
          startScore: 170,
          inRule: 'straight',
          outRule: 'double',
          legsToWin: 1,
          setsToWin: 1,
          showCheckoutHints: true,
        },
      })
    )

    // P1 throws T20, T20, S20 -> 140 (leaves 30)
    s = addCameraDartToSession(s, makeCameraHit(1, 'T20', 20, 3, 60))
    s = addCameraDartToSession(s, makeCameraHit(2, 'T20', 20, 3, 60))
    s = addCameraDartToSession(s, makeCameraHit(3, 'S20', 20, 1, 20))

    let snap = evaluateMatch(s)
    expect(snap.x01['p1']?.remaining).toBe(30)
    expect(snap.awaitingTurnAdvance).toBe(true)
    expect(snap.callout?.title).toBe('TON 40!')

    // Advance to P2
    s = advanceTurnInSession(s)
    snap = evaluateMatch(s)
    expect(snap.currentPlayerId).toBe('p2')

    // P2 throws T20 (110 left), T20 (50 left), S20 (30 left)
    s = addManualDartToSession(s, 20, 3)
    s = addManualDartToSession(s, 20, 3)
    s = addManualDartToSession(s, 20, 1)
    s = advanceTurnInSession(s)

    // P1 has 30 left: camera misreads D15 as T15 (45 -> bust!)
    s = addCameraDartToSession(s, makeCameraHit(4, 'T15', 15, 3, 45))
    snap = evaluateMatch(s)
    expect(snap.currentVisitBust).toBe(true)
    expect(snap.x01['p1']?.remaining).toBe(30)
    expect(snap.awaitingTurnAdvance).toBe(true)

    // User fixes Dart 1 from T15 -> D15 (30) -> instant checkout & win!
    s = adjustDartInSession(s, { turnIndex: null, slotIndex: 0 }, 15, 2)
    snap = evaluateMatch(s)
    expect(snap.currentVisitBust).toBe(false)
    expect(snap.isFinished).toBe(true)
    expect(snap.matchWinnerId).toBe('p1')
    expect(snap.x01['p1']?.highestCheckout).toBe(30)
    expect(snap.currentVisitDarts[0]?.corrected).toBe(true)
    expect(snap.currentVisitDarts[0]?.detected?.label).toBe('T15')

    const record = buildCompletedMatchRecord(s, snap)
    expect(record).not.toBeNull()
    expect(record?.winnerId).toBe('p1')
    expect(record?.standings).toEqual(['p1', 'p2'])
  })

  test('supports multi-leg X01 with alternating leg starter and Double-In', () => {
    let s = createMatchSession(
      makeConfig({
        mode: 'x01',
        x01: {
          startScore: 170,
          inRule: 'double',
          outRule: 'straight',
          legsToWin: 2,
          setsToWin: 1,
          showCheckoutHints: true,
        },
      })
    )

    // P1 fails to double in with S20, then doubles in with D20 (40), then T20 (60) -> 70 left
    s = addManualDartToSession(s, 20, 1)
    s = addManualDartToSession(s, 20, 2)
    s = addManualDartToSession(s, 20, 3)
    let snap = evaluateMatch(s)
    expect(snap.x01['p1']?.hasCheckedIn).toBe(true)
    expect(snap.x01['p1']?.remaining).toBe(70)

    s = advanceTurnInSession(s)
    // P2 misses all 3
    s = addManualDartToSession(s, 0, 0)
    s = addManualDartToSession(s, 0, 0)
    s = addManualDartToSession(s, 0, 0)
    s = advanceTurnInSession(s)

    // P1 checks out 70: T20 (10) + S10 (0) -> wins leg 1
    s = addManualDartToSession(s, 20, 3)
    s = addManualDartToSession(s, 10, 1)
    snap = evaluateMatch(s)
    expect(snap.legJustWonBy).toBe('p1')
    expect(snap.isFinished).toBe(false)
    expect(snap.awaitingTurnAdvance).toBe(true)

    // Advance into leg 2 -> P2 starts leg 2 and scores reset to 170
    s = advanceTurnInSession(s)
    snap = evaluateMatch(s)
    expect(snap.currentLegIndex).toBe(1)
    expect(snap.currentPlayerId).toBe('p2')
    expect(snap.x01['p1']?.remaining).toBe(170)
    expect(snap.x01['p1']?.totalLegsWon).toBe(1)
  })

  test('undo pops last dart and can reopen the previous committed turn', () => {
    let s = createMatchSession(makeConfig({ mode: 'x01' }))
    s = addManualDartToSession(s, 20, 3)
    s = addManualDartToSession(s, 20, 1)
    s = addManualDartToSession(s, 5, 1)
    s = advanceTurnInSession(s)
    expect(evaluateMatch(s).currentPlayerId).toBe('p2')

    // Undo reopens P1's turn with 2 darts
    s = undoLastDartInSession(s)
    const snap = evaluateMatch(s)
    expect(snap.currentPlayerId).toBe('p1')
    expect(snap.currentVisitDarts).toHaveLength(2)
    expect(snap.x01['p1']?.remaining).toBe(501 - 80)
  })
})

describe('game engine: Cricket', () => {
  test('standard cricket scores overflow marks on open opponent and wins when all closed with lead', () => {
    let s = createMatchSession(
      makeConfig({ mode: 'cricket', cricket: { variant: 'standard' } })
    )

    // P1 closes 20 (T20), scores +60 on 20 (T20), closes 19 (T19)
    s = addManualDartToSession(s, 20, 3)
    s = addManualDartToSession(s, 20, 3)
    s = addManualDartToSession(s, 19, 3)
    let snap = evaluateMatch(s)
    expect(snap.cricket['p1']?.marks[20]).toBe(3)
    expect(snap.cricket['p1']?.marks[19]).toBe(3)
    expect(snap.cricket['p1']?.points).toBe(60)
    expect(snap.callout?.title).toBe('9 MARKS!')

    s = advanceTurnInSession(s)
    // P2 misses
    s = addManualDartToSession(s, 1, 1)
    s = addManualDartToSession(s, 1, 1)
    s = addManualDartToSession(s, 1, 1)
    s = advanceTurnInSession(s)

    // P1 closes 18, 17, 16
    s = addManualDartToSession(s, 18, 3)
    s = addManualDartToSession(s, 17, 3)
    s = addManualDartToSession(s, 16, 3)
    s = advanceTurnInSession(s)

    // P2 misses
    s = addManualDartToSession(s, 0, 0)
    s = addManualDartToSession(s, 0, 0)
    s = addManualDartToSession(s, 0, 0)
    s = advanceTurnInSession(s)

    // P1 closes 15 (T15) + Bull (DBULL + BULL = 3 marks) -> wins!
    s = addManualDartToSession(s, 15, 3)
    s = addManualDartToSession(s, 25, 2)
    s = addManualDartToSession(s, 25, 1)
    snap = evaluateMatch(s)
    expect(snap.isFinished).toBe(true)
    expect(snap.matchWinnerId).toBe('p1')
  })

  test('cut-throat cricket gives overflow points to open opponents', () => {
    let s = createMatchSession(
      makeConfig({ mode: 'cricket', cricket: { variant: 'cut_throat' } })
    )
    s = addManualDartToSession(s, 20, 3) // closes 20
    s = addManualDartToSession(s, 20, 2) // +40 to p2
    const snap = evaluateMatch(s)
    expect(snap.cricket['p1']?.points).toBe(0)
    expect(snap.cricket['p2']?.points).toBe(40)
    expect(snap.standings[0]).toBe('p1')
  })
})

describe('game engine: Around the Clock, Shanghai, Killer & Count Up', () => {
  test('Around the Clock advances by multiplier when skipMultipliers is enabled and stops on Bull', () => {
    let s = createMatchSession(
      makeConfig({
        mode: 'around_the_clock',
        playerIds: ['p1'],
        aroundTheClock: { order: 'ascending', skipMultipliers: true, includeBull: true },
      })
    )
    // T1 advances 1 -> 4, D4 advances 4 -> 6, S6 advances 6 -> 7
    s = addManualDartToSession(s, 1, 3)
    s = addManualDartToSession(s, 4, 2)
    s = addManualDartToSession(s, 6, 1)
    const snap = evaluateMatch(s)
    expect(snap.aroundTheClock['p1']?.targetIndex).toBe(6) // targets[6] === 7
    expect(snap.aroundTheClock['p1']?.targets[6]).toBe(7)
    expect(snap.callout?.title).toBe('3 FOR 3!')
  })

  test('Shanghai triggers instant victory on Single + Double + Treble of round number', () => {
    let s = createMatchSession(
      makeConfig({ mode: 'shanghai', shanghai: { rounds: 7 } })
    )
    // Round 1: S1, D1, T1 -> SHANGHAI!
    s = addManualDartToSession(s, 1, 1)
    s = addManualDartToSession(s, 1, 2)
    s = addManualDartToSession(s, 1, 3)
    const snap = evaluateMatch(s)
    expect(snap.isFinished).toBe(true)
    expect(snap.matchWinnerId).toBe('p1')
    expect(snap.shanghai['p1']?.shanghaiWon).toBe(true)
    expect(snap.callout?.title).toBe('SHANGHAI!!')
  })

  test('Killer builds lives to unlock Killer and eliminates opponents', () => {
    let s = createMatchSession(
      makeConfig({ mode: 'killer', killer: { lives: 3 }, seed: 777 })
    )
    const init = evaluateMatch(s)
    const p1Num = init.killer['p1']!.assignedNumber
    const p2Num = init.killer['p2']!.assignedNumber
    expect(p1Num).not.toBe(p2Num)

    // P1 starts at 1 life, hits Double own number -> 3/3 -> KILLER! Then hits Single p2Num -> eliminates P2 (1 -> 0)!
    s = addManualDartToSession(s, p1Num, 2)
    let snap = evaluateMatch(s)
    expect(snap.killer['p1']?.isKiller).toBe(true)

    s = addManualDartToSession(s, p2Num, 1)
    snap = evaluateMatch(s)
    expect(snap.killer['p2']?.eliminated).toBe(true)
    expect(snap.isFinished).toBe(true)
    expect(snap.matchWinnerId).toBe('p1')
  })

  test('Count Up finishes after configured rounds and crowns highest score', () => {
    let s = createMatchSession(
      makeConfig({ mode: 'count_up', countUp: { rounds: 5 } })
    )
    for (let round = 1; round <= 5; round++) {
      // P1 throws 60 per turn
      s = addManualDartToSession(s, 20, 1)
      s = addManualDartToSession(s, 20, 1)
      s = addManualDartToSession(s, 20, 1)
      s = advanceTurnInSession(s)

      // P2 throws 30 per turn
      s = addManualDartToSession(s, 10, 1)
      s = addManualDartToSession(s, 10, 1)
      s = addManualDartToSession(s, 10, 1)
      if (round < 5) {
        s = advanceTurnInSession(s)
      }
    }
    const snap = evaluateMatch(s)
    expect(snap.isFinished).toBe(true)
    expect(snap.matchWinnerId).toBe('p1')
    expect(snap.countUp['p1']?.points).toBe(300)
    expect(snap.countUp['p2']?.points).toBe(150)
  })
})

describe('camera board clear', () => {
  test('keeps an incomplete visit and consumes a completed visit only once', () => {
    let session = createMatchSession(makeConfig({ mode: 'x01' }))
    for (const id of [1, 2]) {
      session = addCameraDartToSession(session, makeCameraHit(id, 'BULL', 25, 1, 25))
      expect(advanceOnBoardClear(session)).toBe(session)
    }
    session = addCameraDartToSession(session, makeCameraHit(3, 'DBULL', 25, 2, 50))
    const next = advanceOnBoardClear(session)
    expect(next.turns[0]?.darts).toHaveLength(3)
    expect(evaluateMatch(next).currentPlayerId).toBe('p2')
    expect(advanceOnBoardClear(next)).toBe(next)
  })

  test('advances after a first-dart bust', () => {
    const config = makeConfig({ mode: 'x01' })
    const session = createMatchSession({
      ...config,
      x01: { ...config.x01, startScore: 170, inRule: 'straight' },
    })
    const twoTrebles = addManualDartToSession(addManualDartToSession(session, 20, 3), 20, 3)
    const onFifty = advanceTurnInSession(advanceTurnInSession(twoTrebles), true)
    const bust = addCameraDartToSession(onFifty, makeCameraHit(1, 'T20', 20, 3, 60))
    expect(evaluateMatch(bust).currentVisitBust).toBe(true)
    expect(evaluateMatch(advanceOnBoardClear(bust)).currentPlayerId).toBe('p2')
  })
})

describe('ending a turn with darts that never scored', () => {
  const labels = (session: MatchSession, turn: number) => session.turns[turn]?.darts.map((d) => d.label)

  test('counts the missing darts as misses and passes the turn', () => {
    let s = createMatchSession(makeConfig({ mode: 'x01' }))
    s = addCameraDartToSession(s, makeCameraHit(1, 'T20', 20, 3, 60))
    s = endTurnInSession(s)
    expect(labels(s, 0)).toEqual(['T20', 'MISS', 'MISS'])
    let snap = evaluateMatch(s)
    expect(snap.currentPlayerId).toBe('p2')
    expect(snap.playerStats['p1']).toMatchObject({ dartsThrown: 3, threeDartAvg: 60 })

    // Three darts in the wall still hand the turn over.
    s = endTurnInSession(s)
    snap = evaluateMatch(s)
    expect(labels(s, 1)).toEqual(['MISS', 'MISS', 'MISS'])
    expect(snap.currentPlayerId).toBe('p1')
    const ids = s.turns.flatMap((t) => t.darts.map((d) => d.id))
    expect(new Set(ids).size).toBe(6)
  })

  test('undo gives the turn back with every dart that was thrown', () => {
    const start = createMatchSession(makeConfig({ mode: 'x01' }))
    const two = addManualDartToSession(addManualDartToSession(start, 20, 1), 5, 1)
    let back = undoLastDartInSession(endTurnInSession(two))
    expect(back.currentVisitDarts.map((d) => d.label)).toEqual(['S20', 'S5'])
    expect(evaluateMatch(back).currentPlayerId).toBe('p1')
    back = addManualDartToSession(back, 1, 1)
    expect(back.currentVisitDarts.map((d) => d.slot)).toEqual([1, 2, 3])

    expect(undoLastDartInSession(endTurnInSession(start)).currentVisitDarts).toEqual([])
  })

  test('a miss that turns out to be a dart is no longer assumed', () => {
    let s = endTurnInSession(createMatchSession(makeConfig({ mode: 'x01' })))
    s = adjustDartInSession(s, { turnIndex: 0, slotIndex: 2 }, 20, 3)
    expect(evaluateMatch(s).x01['p1']?.lastVisitScore).toBe(60)
    expect(undoLastDartInSession(s).currentVisitDarts.map((d) => d.label)).toEqual(['MISS', 'MISS'])
  })

  test('leaves a bust or a full turn as it was thrown', () => {
    let s = createMatchSession(makeConfig({ mode: 'x01' }))
    for (let i = 0; i < 3; i++) s = addManualDartToSession(s, 20, 1)
    expect(labels(endTurnInSession(s), 0)).toEqual(['S20', 'S20', 'S20'])
  })

  test('the last turn of a round game can end on misses', () => {
    const config = makeConfig({ mode: 'count_up' })
    let s = createMatchSession({ ...config, countUp: { rounds: 5 } })
    s = endTurnInSession(addManualDartToSession(s, 20, 1))
    for (let i = 0; i < 9; i++) s = endTurnInSession(s)
    expect(evaluateMatch(s)).toMatchObject({ isFinished: true, matchWinnerId: 'p1' })
    expect(endTurnInSession(s)).toBe(s)
  })

  test('the countdown stops for a new dart, an undo and the next turn', () => {
    const start = createMatchSession(makeConfig({ mode: 'x01' }))
    const one = addManualDartToSession(start, 20, 1)
    const over = endTurnInSession(one)
    const others = [
      addManualDartToSession(one, 5, 1),
      undoLastDartInSession(one),
      over,
      undoLastDartInSession(over),
    ]
    for (const other of others) expect(visitKey(other)).not.toBe(visitKey(one))
    // Correcting a score does not mean someone is still throwing.
    const fixed = adjustDartInSession(one, { turnIndex: null, slotIndex: 0 }, 1, 1)
    expect(visitKey(fixed)).toBe(visitKey(one))
  })
})
