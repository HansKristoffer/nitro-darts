import type { AutoCalibration, CalibrationPoint } from 'app-dartcamera'

/** What the automatic search for the board has seen so far. */
export interface BoardSearch {
  seen: readonly CalibrationPoint[]
  /** Looks that found the rings but could not read the numbers. */
  unreadable: number
}

export const NEW_BOARD_SEARCH: BoardSearch = { seen: [], unreadable: 0 }

function within(
  a: readonly CalibrationPoint[],
  b: readonly CalibrationPoint[],
  limit: number
): boolean {
  return (
    a.length === 4 &&
    b.length === 4 &&
    a.every((p, i) => Math.hypot(p.normX - b[i]!.normX, p.normY - b[i]!.normY) <= limit)
  )
}

/**
 * Takes one look at the board. It has to sit in the same place twice, so nothing
 * locks on while someone is still mounting the camera. A calibration that already
 * fits stays: then the camera is only waiting for an empty board.
 */
export function stepBoardSearch(
  search: BoardSearch,
  found: AutoCalibration,
  current: readonly CalibrationPoint[]
): { search: BoardSearch; apply: boolean } {
  const { points, foundTwenty } = found
  if (points.length !== 4) return { search: { ...search, seen: [] }, apply: false }
  if (!foundTwenty) {
    return { search: { seen: [], unreadable: search.unreadable + 1 }, apply: false }
  }
  return {
    search: { seen: points, unreadable: 0 },
    apply: within(search.seen, points, 0.004) && !within(current, points, 0.01),
  }
}
