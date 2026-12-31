import { createKVStore, isNitroRuntimeAvailable, type KVStore } from '@hanskristoffer/nitro-kit'
import { evaluateMatch, type MatchSession } from './engine'
import type { CompletedMatchRecord } from './types'

const MATCHES_KEY = 'matches:v1'
const LIVE_MATCH_KEY = 'matches:live:v1'
const MAX_STORED_MATCHES = 500

let storeInstance: KVStore | null = null

function getStore(): KVStore {
  if (!isNitroRuntimeAvailable()) {
    return createKVStore('nitro-darts-matches')
  }
  if (!storeInstance) {
    storeInstance = createKVStore('nitro-darts-matches')
  }
  return storeInstance
}

export function loadMatches(): CompletedMatchRecord[] {
  const raw = getStore().getString(MATCHES_KEY)
  if (!raw) return []
  try {
    const parsed = JSON.parse(raw) as unknown
    if (!Array.isArray(parsed)) return []
    return parsed.filter(
      (m): m is CompletedMatchRecord =>
        m !== null &&
        typeof m === 'object' &&
        typeof (m as CompletedMatchRecord).id === 'string' &&
        typeof (m as CompletedMatchRecord).winnerId === 'string'
    )
  } catch {
    return []
  }
}

export function saveMatches(matches: readonly CompletedMatchRecord[]): void {
  const trimmed = matches.slice(-MAX_STORED_MATCHES)
  getStore().set(MATCHES_KEY, JSON.stringify(trimmed))
}

export function recordCompletedMatch(record: CompletedMatchRecord): CompletedMatchRecord[] {
  const existing = loadMatches()
  if (existing.some((m) => m.id === record.id)) {
    return existing
  }
  const next = [...existing, record]
  saveMatches(next)
  return next
}

/** Keeps the running match across an app restart. Pass null once it is over. */
export function saveLiveMatch(session: MatchSession | null): void {
  if (session) getStore().set(LIVE_MATCH_KEY, JSON.stringify(session))
  else getStore().remove(LIVE_MATCH_KEY)
}

export function loadLiveMatch(): MatchSession | null {
  const raw = getStore().getString(LIVE_MATCH_KEY)
  if (!raw) return null
  try {
    const session = JSON.parse(raw) as MatchSession
    // Scoring it proves that this version of the app can still play it.
    return evaluateMatch(session).currentPlayerId ? session : null
  } catch {
    return null
  }
}

export function clearAllMatches(): void {
  getStore().remove(MATCHES_KEY)
}
