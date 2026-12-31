import { beforeEach, expect, test } from 'bun:test'
import { clearMemoryKVStores, createKVStore } from '@hanskristoffer/nitro-kit'
import {
  addManualDartToSession,
  createMatchSession,
  endTurnInSession,
  evaluateMatch,
  undoLastDartInSession,
} from './engine'
import { loadLiveMatch, loadMatches, saveLiveMatch } from './matchStorage'
import { DEFAULT_MATCH_CONFIG, type GameMode } from './types'

beforeEach(() => clearMemoryKVStores())

test('every game carries on where it stopped after a restart', () => {
  const modes: GameMode[] = ['x01', 'cricket', 'around_the_clock', 'shanghai', 'killer', 'count_up']
  for (const mode of modes) {
    let session = createMatchSession({
      ...DEFAULT_MATCH_CONFIG,
      mode,
      aroundTheClock: { ...DEFAULT_MATCH_CONFIG.aroundTheClock, order: 'random' },
      playerIds: ['a', 'b', 'c'],
    })
    session = endTurnInSession(addManualDartToSession(session, 20, 3))
    session = addManualDartToSession(session, 5, 1)
    saveLiveMatch(session)

    const restored = loadLiveMatch()!
    expect(evaluateMatch(restored)).toEqual(evaluateMatch(session))
    expect(restored.id).toBe(session.id)
    // New darts must not reuse an id, and the undo still knows which misses were assumed.
    expect(addManualDartToSession(restored, 1, 1)).toEqual(addManualDartToSession(session, 1, 1))
    const undone = undoLastDartInSession(undoLastDartInSession(restored))
    expect(undone.currentVisitDarts.map((d) => d.label)).toEqual(['T20'])
  }
  expect(loadMatches()).toEqual([])
})

test('a match that is over, or cannot be read, is not brought back', () => {
  expect(loadLiveMatch()).toBeNull()
  saveLiveMatch(createMatchSession({ ...DEFAULT_MATCH_CONFIG, playerIds: ['a'] }))
  saveLiveMatch(null)
  expect(loadLiveMatch()).toBeNull()

  for (const broken of ['{', 'null', '{}', '{"turns":[],"currentVisitDarts":[]}']) {
    createKVStore('nitro-darts-matches').set('matches:live:v1', broken)
    expect(loadLiveMatch()).toBeNull()
  }
})
