import { createKVStore, isNitroRuntimeAvailable, type KVStore } from '@hanskristoffer/nitro-kit'
import {
  DEFAULT_MATCH_CONFIG,
  type MatchConfig,
  type Player,
  type PlayerDisplay,
} from './types'

export const PLAYER_AVATAR_COLORS = [
  '#F59E0B', // Tungsten Gold
  '#10B981', // Blade Emerald
  '#22D3EE', // Laser Cyan
  '#F43F5E', // Bullseye Rose
  '#A855F7', // Royal Violet
  '#3B82F6', // Cobalt Blue
  '#FB923C', // Copper Orange
  '#14B8A6', // Seafoam Teal
] as const

const PLAYERS_KEY = 'players:v1'
const LAST_SQUAD_KEY = 'last_squad:v1'
const LAST_CONFIG_KEY = 'last_config:v1'

let storeInstance: KVStore | null = null

function getStore(): KVStore {
  if (!isNitroRuntimeAvailable()) {
    return createKVStore('nitro-darts-players')
  }
  if (!storeInstance) {
    storeInstance = createKVStore('nitro-darts-players')
  }
  return storeInstance
}

export function getPlayerDisplay(player: Pick<Player, 'name' | 'nickname' | 'avatarColor'>): PlayerDisplay {
  const trimmedName = player.name.trim()
  const trimmedNick = player.nickname?.trim() ?? ''
  const primary = trimmedNick.length > 0 ? trimmedNick : trimmedName || 'Player'
  const secondary = trimmedNick.length > 0 && trimmedName.length > 0 ? trimmedName : null

  const words = primary.split(/\s+/).filter(Boolean)
  const initials =
    words.length >= 2
      ? `${words[0]![0] ?? ''}${words[1]![0] ?? ''}`.toUpperCase()
      : primary.slice(0, 2).toUpperCase()

  return {
    primary,
    secondary,
    initials: initials || 'PL',
    color: player.avatarColor || PLAYER_AVATAR_COLORS[0],
  }
}

function generateId(prefix: string): string {
  return `${prefix}_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 7)}`
}

export function loadPlayers(): Player[] {
  const raw = getStore().getString(PLAYERS_KEY)
  if (!raw) return []
  try {
    const parsed = JSON.parse(raw) as unknown
    if (!Array.isArray(parsed)) return []
    return parsed.filter(
      (p): p is Player =>
        p !== null &&
        typeof p === 'object' &&
        typeof (p as Player).id === 'string' &&
        typeof (p as Player).name === 'string'
    )
  } catch {
    return []
  }
}

export function savePlayers(players: readonly Player[]): void {
  getStore().set(PLAYERS_KEY, JSON.stringify(players))
}

export function addPlayer(input: {
  name: string
  nickname?: string
  avatarColor?: string
}): Player {
  const players = loadPlayers()
  const name = input.name.trim()
  if (!name) {
    throw new Error('Player name is required')
  }
  const nickname = input.nickname?.trim() || undefined
  const color =
    input.avatarColor ||
    PLAYER_AVATAR_COLORS[players.length % PLAYER_AVATAR_COLORS.length]!

  const player: Player = {
    id: generateId('pl'),
    name,
    nickname,
    avatarColor: color,
    createdAt: new Date().toISOString(),
  }
  savePlayers([...players, player])
  return player
}

export function updatePlayer(
  id: string,
  patch: Partial<Pick<Player, 'name' | 'nickname' | 'avatarColor'>>
): Player | null {
  const players = loadPlayers()
  let updated: Player | null = null
  const next = players.map((p) => {
    if (p.id !== id) return p
    const nextName = patch.name !== undefined ? patch.name.trim() || p.name : p.name
    const nextNick =
      patch.nickname !== undefined ? patch.nickname.trim() || undefined : p.nickname
    updated = {
      ...p,
      name: nextName,
      nickname: nextNick,
      avatarColor: patch.avatarColor ?? p.avatarColor,
    }
    return updated
  })
  if (updated) {
    savePlayers(next)
  }
  return updated
}

export function deletePlayer(id: string): void {
  const players = loadPlayers().filter((p) => p.id !== id)
  savePlayers(players)
  const squad = loadLastSquad().filter((pid) => pid !== id)
  saveLastSquad(squad)
}

export function loadLastSquad(): string[] {
  const raw = getStore().getString(LAST_SQUAD_KEY)
  if (!raw) return []
  try {
    const parsed = JSON.parse(raw) as unknown
    return Array.isArray(parsed) ? parsed.filter((x): x is string => typeof x === 'string') : []
  } catch {
    return []
  }
}

export function saveLastSquad(playerIds: readonly string[]): void {
  getStore().set(LAST_SQUAD_KEY, JSON.stringify(playerIds))
}

export function loadLastConfig(): Omit<MatchConfig, 'playerIds'> {
  const raw = getStore().getString(LAST_CONFIG_KEY)
  if (!raw) return DEFAULT_MATCH_CONFIG
  try {
    const parsed = JSON.parse(raw) as Partial<Omit<MatchConfig, 'playerIds'>>
    return {
      mode: parsed.mode ?? DEFAULT_MATCH_CONFIG.mode,
      x01: { ...DEFAULT_MATCH_CONFIG.x01, ...(parsed.x01 ?? {}) },
      cricket: { ...DEFAULT_MATCH_CONFIG.cricket, ...(parsed.cricket ?? {}) },
      aroundTheClock: { ...DEFAULT_MATCH_CONFIG.aroundTheClock, ...(parsed.aroundTheClock ?? {}) },
      shanghai: { ...DEFAULT_MATCH_CONFIG.shanghai, ...(parsed.shanghai ?? {}) },
      killer: { ...DEFAULT_MATCH_CONFIG.killer, ...(parsed.killer ?? {}) },
      countUp: { ...DEFAULT_MATCH_CONFIG.countUp, ...(parsed.countUp ?? {}) },
    }
  } catch {
    return DEFAULT_MATCH_CONFIG
  }
}

export function saveLastConfig(config: Omit<MatchConfig, 'playerIds'>): void {
  getStore().set(LAST_CONFIG_KEY, JSON.stringify(config))
}
