import type { X01OutRule } from './types'

interface BedOption {
  label: string
  score: number
  isDouble: boolean
  isMaster: boolean
  priority: number
}

function buildAllBeds(): BedOption[] {
  const beds: BedOption[] = []

  // Prefer D20, D16, D18, D12, D10, D8, DBULL for classic pro finishes
  const doublePreference: Record<number, number> = {
    20: 100,
    16: 99,
    18: 95,
    12: 92,
    10: 90,
    8: 88,
    14: 84,
    6: 82,
    4: 80,
    25: 78,
  }

  // Trebles 20..1
  for (let seg = 20; seg >= 1; seg--) {
    beds.push({
      label: `T${seg}`,
      score: seg * 3,
      isDouble: false,
      isMaster: true,
      priority: 60 + seg,
    })
  }

  // Bullseye
  beds.push({
    label: 'DBULL',
    score: 50,
    isDouble: true,
    isMaster: true,
    priority: doublePreference[25] ?? 70,
  })
  beds.push({
    label: 'BULL',
    score: 25,
    isDouble: false,
    isMaster: false,
    priority: 55,
  })

  // Doubles 20..1
  for (let seg = 20; seg >= 1; seg--) {
    beds.push({
      label: `D${seg}`,
      score: seg * 2,
      isDouble: true,
      isMaster: true,
      priority: doublePreference[seg] ?? 50 + seg,
    })
  }

  // Singles 20..1
  for (let seg = 20; seg >= 1; seg--) {
    beds.push({
      label: `S${seg}`,
      score: seg,
      isDouble: false,
      isMaster: false,
      priority: 20 + seg,
    })
  }

  return beds
}

const ALL_BEDS = buildAllBeds()
const DOUBLE_FINISHERS = ALL_BEDS.filter((b) => b.isDouble).sort((a, b) => b.priority - a.priority)
const MASTER_FINISHERS = ALL_BEDS.filter((b) => b.isMaster).sort((a, b) => b.priority - a.priority)
const STRAIGHT_FINISHERS = [...ALL_BEDS].sort((a, b) => {
  const ease = (o: BedOption) => (!o.isDouble && !o.isMaster ? 3 : o.isDouble ? 2 : 1)
  return ease(b) - ease(a) || b.score - a.score || b.priority - a.priority
})

/** Standard pro-preferred double-out routes for tricky 2- and 3-dart totals. */
const DOUBLE_OUT_OVERRIDES: Record<number, readonly string[]> = {
  170: ['T20', 'T20', 'DBULL'],
  167: ['T20', 'T19', 'DBULL'],
  164: ['T20', 'T18', 'DBULL'],
  161: ['T20', 'T17', 'DBULL'],
  160: ['T20', 'T20', 'D20'],
  158: ['T20', 'T20', 'D19'],
  157: ['T20', 'T19', 'D20'],
  156: ['T20', 'T20', 'D18'],
  155: ['T20', 'T19', 'D19'],
  154: ['T20', 'T18', 'D20'],
  153: ['T20', 'T19', 'D18'],
  152: ['T20', 'T20', 'D16'],
  151: ['T20', 'T17', 'D20'],
  150: ['T20', 'T18', 'D18'],
  149: ['T20', 'T19', 'D16'],
  148: ['T20', 'T16', 'D20'],
  147: ['T20', 'T17', 'D18'],
  146: ['T20', 'T18', 'D16'],
  145: ['T20', 'T15', 'D20'],
  144: ['T20', 'T20', 'D12'],
  143: ['T20', 'T17', 'D16'],
  142: ['T20', 'T14', 'D20'],
  141: ['T20', 'T19', 'D12'],
  140: ['T20', 'T20', 'D10'],
  132: ['BULL', 'BULL', 'D16'],
  130: ['T20', 'T20', 'D5'],
  125: ['BULL', 'T20', 'D20'],
  121: ['T20', 'T11', 'D14'],
  120: ['T20', 'S20', 'D20'],
  100: ['T20', 'D20'],
  99: ['T19', 'S10', 'D16'],
  98: ['T20', 'D19'],
  97: ['T19', 'D20'],
  96: ['T20', 'D18'],
  95: ['T19', 'D19'],
  94: ['T18', 'D20'],
  93: ['T19', 'D18'],
  92: ['T20', 'D16'],
  91: ['T17', 'D20'],
  90: ['T20', 'D15'],
  88: ['T20', 'D14'],
  84: ['T20', 'D12'],
  80: ['T20', 'D10'],
  72: ['T16', 'D12'],
  68: ['T20', 'D4'],
  64: ['T16', 'D8'],
  60: ['S20', 'D20'],
  52: ['S20', 'D16'],
  48: ['S16', 'D16'],
  40: ['D20'],
  36: ['D18'],
  32: ['D16'],
  24: ['D12'],
  20: ['D10'],
  16: ['D8'],
}

function getFinishers(outRule: X01OutRule): BedOption[] {
  if (outRule === 'double') return DOUBLE_FINISHERS
  if (outRule === 'master') return MASTER_FINISHERS
  return STRAIGHT_FINISHERS
}

/**
 * Returns the recommended checkout sequence (e.g. `['T20', 'D20']`) for a given
 * remaining X01 score, darts left in the visit (1..3), and out-rule.
 * Returns `null` when no checkout is possible with the remaining darts.
 */
export function getCheckoutSuggestion(
  remaining: number,
  dartsLeft: number,
  outRule: X01OutRule
): readonly string[] | null {
  if (remaining <= 0 || dartsLeft <= 0) return null
  const maxDarts = Math.min(3, Math.max(1, Math.floor(dartsLeft)))

  if (outRule === 'double' && remaining > 170) return null
  if (outRule !== 'double' && remaining > 180) return null

  const finishers = getFinishers(outRule)

  // 1-dart finish
  const oneDart = finishers.find((b) => b.score === remaining)
  if (oneDart) {
    return [oneDart.label]
  }
  if (maxDarts === 1) return null

  // Pro override if it fits in maxDarts
  if (outRule === 'double') {
    const preset = DOUBLE_OUT_OVERRIDES[remaining]
    if (preset && preset.length <= maxDarts) {
      return preset
    }
  }

  // 2-dart finish: prefer single/treble setup into a top double (D20/D16/D18/D12/D8)
  let best2: { route: string[]; rank: number } | null = null
  for (const finish of finishers) {
    const need = remaining - finish.score
    if (need <= 0 || need > 60) continue
    for (const first of ALL_BEDS) {
      if (first.score !== need) continue
      // Prefer single over treble when both achieve the same setup
      const simplicityBonus = !first.isDouble && !first.isMaster ? 30 : 0
      const rank = finish.priority * 3 + first.priority + simplicityBonus
      if (!best2 || rank > best2.rank) {
        best2 = { route: [first.label, finish.label], rank }
      }
    }
  }
  if (best2) return best2.route
  if (maxDarts === 2) return null

  // 3-dart finish
  let best3: { route: string[]; rank: number } | null = null
  const setupBeds = ALL_BEDS.filter((b) => b.score >= 15)
  for (const finish of finishers) {
    const remAfterFinish = remaining - finish.score
    if (remAfterFinish <= 0 || remAfterFinish > 120) continue
    for (const first of setupBeds) {
      const remForSecond = remAfterFinish - first.score
      if (remForSecond <= 0 || remForSecond > 60) continue
      const second = ALL_BEDS.find((b) => b.score === remForSecond)
      if (!second) continue
      const rank = finish.priority * 3 + first.priority + second.priority
      if (!best3 || rank > best3.rank) {
        best3 = { route: [first.label, second.label, finish.label], rank }
      }
    }
  }

  return best3 ? best3.route : null
}

/**
 * Returns true if the player has a mathematical 1-dart finish available right now
 * (used for accurate Checkout Attempt tracking!).
 */
export function isOneDartCheckoutAvailable(remaining: number, outRule: X01OutRule): boolean {
  if (remaining <= 0) return false
  if (outRule === 'double') {
    return remaining === 50 || (remaining <= 40 && remaining % 2 === 0)
  }
  if (outRule === 'master') {
    return (
      remaining === 50 ||
      (remaining <= 40 && remaining % 2 === 0) ||
      (remaining <= 60 && remaining % 3 === 0)
    )
  }
  return remaining <= 20 || remaining === 25 || remaining === 50 ||
    (remaining <= 40 && remaining % 2 === 0) ||
    (remaining <= 60 && remaining % 3 === 0)
}
