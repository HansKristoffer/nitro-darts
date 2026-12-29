export const BOARD_RADII_MM = {
  innerBull: 6.35,
  outerBull: 15.9,
  innerTreble: 99.0,
  outerTreble: 107.0,
  innerDouble: 162.0,
  outerDouble: 170.0,
} as const

/** Standard steel-tip dartboard sectors clockwise from top (20 at 12 o'clock). */
export const SECTOR_ORDER = [
  20, 1, 18, 4, 13, 6, 10, 15, 2, 17, 3, 19, 7, 16, 8, 11, 14, 9, 12, 5,
] as const

export interface CalibrationStepSpec {
  readonly index: number
  readonly wireLabel: string
  readonly hint: string
  readonly angleDeg: number
  readonly xMm: number
  readonly yMm: number
}

/**
 * Four orthogonal wire intersections on the outer double ring (R = 170 mm).
 * Tapping these four points uniquely defines the full perspective homography.
 */
export const CALIBRATION_WIRE_STEPS: readonly CalibrationStepSpec[] = [
  {
    index: 0,
    wireLabel: '5 | 20',
    hint: 'Top wire between 5 and 20 (outer double edge)',
    angleDeg: -99,
    xMm: BOARD_RADII_MM.outerDouble * Math.cos((-99 * Math.PI) / 180),
    yMm: BOARD_RADII_MM.outerDouble * Math.sin((-99 * Math.PI) / 180),
  },
  {
    index: 1,
    wireLabel: '13 | 6',
    hint: 'Right wire between 13 and 6 (outer double edge)',
    angleDeg: -9,
    xMm: BOARD_RADII_MM.outerDouble * Math.cos((-9 * Math.PI) / 180),
    yMm: BOARD_RADII_MM.outerDouble * Math.sin((-9 * Math.PI) / 180),
  },
  {
    index: 2,
    wireLabel: '17 | 3',
    hint: 'Bottom wire between 17 and 3 (outer double edge)',
    angleDeg: 81,
    xMm: BOARD_RADII_MM.outerDouble * Math.cos((81 * Math.PI) / 180),
    yMm: BOARD_RADII_MM.outerDouble * Math.sin((81 * Math.PI) / 180),
  },
  {
    index: 3,
    wireLabel: '8 | 11',
    hint: 'Left wire between 8 and 11 (outer double edge)',
    angleDeg: 171,
    xMm: BOARD_RADII_MM.outerDouble * Math.cos((171 * Math.PI) / 180),
    yMm: BOARD_RADII_MM.outerDouble * Math.sin((171 * Math.PI) / 180),
  },
]

export interface DartScoreResult {
  label: string
  segment: number
  multiplier: 0 | 1 | 2 | 3
  score: number
  rMm: number
  angleDeg: number
}

/**
 * Scores a board coordinate in millimeters (origin at bullseye, +X right, +Y down).
 */
export function scoreBoardPointMm(xMm: number, yMm: number): DartScoreResult {
  const rMm = Math.hypot(xMm, yMm)
  let angleDeg = (Math.atan2(yMm, xMm) * 180) / Math.PI + 90
  if (angleDeg < 0) angleDeg += 360
  if (angleDeg >= 360) angleDeg -= 360

  if (rMm <= BOARD_RADII_MM.innerBull) {
    return { label: 'DBULL', segment: 25, multiplier: 2, score: 50, rMm, angleDeg }
  }
  if (rMm <= BOARD_RADII_MM.outerBull) {
    return { label: 'BULL', segment: 25, multiplier: 1, score: 25, rMm, angleDeg }
  }
  if (rMm > BOARD_RADII_MM.outerDouble) {
    return { label: 'MISS', segment: 0, multiplier: 0, score: 0, rMm, angleDeg }
  }

  const shifted = (angleDeg + 9) % 360
  const sectorIndex = Math.max(0, Math.min(19, Math.floor(shifted / 18)))
  const segment = SECTOR_ORDER[sectorIndex] ?? 20

  if (rMm >= BOARD_RADII_MM.innerTreble && rMm <= BOARD_RADII_MM.outerTreble) {
    return {
      label: `T${segment}`,
      segment,
      multiplier: 3,
      score: segment * 3,
      rMm,
      angleDeg,
    }
  }
  if (rMm >= BOARD_RADII_MM.innerDouble && rMm <= BOARD_RADII_MM.outerDouble) {
    return {
      label: `D${segment}`,
      segment,
      multiplier: 2,
      score: segment * 2,
      rMm,
      angleDeg,
    }
  }
  return {
    label: `S${segment}`,
    segment,
    multiplier: 1,
    score: segment,
    rMm,
    angleDeg,
  }
}

export interface Point2D {
  x: number
  y: number
}

/**
 * Solves a 3x3 projective homography mapping 4 source points -> 4 destination points.
 * Matches the Swift DartHomography solver 1:1.
 */
export function solveHomography(
  src: readonly [Point2D, Point2D, Point2D, Point2D],
  dst: readonly [Point2D, Point2D, Point2D, Point2D]
): number[] | null {
  const a: number[][] = Array.from({ length: 8 }, () => Array<number>(9).fill(0))
  for (let i = 0; i < 4; i++) {
    const s = src[i]
    const d = dst[i]
    if (!s || !d) return null
    a[i * 2] = [s.x, s.y, 1, 0, 0, 0, -d.x * s.x, -d.x * s.y, d.x]
    a[i * 2 + 1] = [0, 0, 0, s.x, s.y, 1, -d.y * s.x, -d.y * s.y, d.y]
  }

  for (let col = 0; col < 8; col++) {
    let pivotRow = col
    let maxVal = Math.abs(a[col]?.[col] ?? 0)
    for (let row = col + 1; row < 8; row++) {
      const v = Math.abs(a[row]?.[col] ?? 0)
      if (v > maxVal) {
        maxVal = v
        pivotRow = row
      }
    }
    if (maxVal < 1e-12) return null
    if (pivotRow !== col) {
      const tmp = a[col]
      const swapped = a[pivotRow]
      if (!tmp || !swapped) return null
      a[col] = swapped
      a[pivotRow] = tmp
    }

    const pivotRowArr = a[col]
    if (!pivotRowArr) return null
    const pivot = pivotRowArr[col] ?? 0
    for (let c = col; c < 9; c++) {
      pivotRowArr[c] = (pivotRowArr[c] ?? 0) / pivot
    }
    for (let row = 0; row < 8; row++) {
      if (row === col) continue
      const rowArr = a[row]
      if (!rowArr) continue
      const factor = rowArr[col] ?? 0
      if (Math.abs(factor) > 1e-15) {
        for (let c = col; c < 9; c++) {
          rowArr[c] = (rowArr[c] ?? 0) - factor * (pivotRowArr[c] ?? 0)
        }
      }
    }
  }

  return [
    a[0]?.[8] ?? 0,
    a[1]?.[8] ?? 0,
    a[2]?.[8] ?? 0,
    a[3]?.[8] ?? 0,
    a[4]?.[8] ?? 0,
    a[5]?.[8] ?? 0,
    a[6]?.[8] ?? 0,
    a[7]?.[8] ?? 0,
    1,
  ]
}

export function applyHomography(h: readonly number[], pt: Point2D): Point2D | null {
  const w = (h[6] ?? 0) * pt.x + (h[7] ?? 0) * pt.y + (h[8] ?? 1)
  if (Math.abs(w) < 1e-9) return null
  return {
    x: ((h[0] ?? 0) * pt.x + (h[1] ?? 0) * pt.y + (h[2] ?? 0)) / w,
    y: ((h[3] ?? 0) * pt.x + (h[4] ?? 0) * pt.y + (h[5] ?? 0)) / w,
  }
}

/**
 * Rotates a 4-point calibration homography clockwise by `deltaDeg` on the board plane
 * (e.g. a multiple of 36° after Auto Rings so the tapped bed becomes 20).
 */
export function rotateCalibrationAnchors(
  anchors: readonly { normX: number; normY: number }[],
  deltaDeg: number
): { normX: number; normY: number }[] | null {
  if (anchors.length !== 4) return null
  const [a0, a1, a2, a3] = anchors
  const [c0, c1, c2, c3] = CALIBRATION_WIRE_STEPS
  if (!a0 || !a1 || !a2 || !a3 || !c0 || !c1 || !c2 || !c3) return null

  const boardToNorm = solveHomography(
    [
      { x: c0.xMm, y: c0.yMm },
      { x: c1.xMm, y: c1.yMm },
      { x: c2.xMm, y: c2.yMm },
      { x: c3.xMm, y: c3.yMm },
    ],
    [
      { x: a0.normX, y: a0.normY },
      { x: a1.normX, y: a1.normY },
      { x: a2.normX, y: a2.normY },
      { x: a3.normX, y: a3.normY },
    ]
  )
  if (!boardToNorm) return null

  const out: { normX: number; normY: number }[] = []
  for (const step of CALIBRATION_WIRE_STEPS) {
    const rad = ((step.angleDeg + deltaDeg) * Math.PI) / 180
    const pt = applyHomography(boardToNorm, {
      x: BOARD_RADII_MM.outerDouble * Math.cos(rad),
      y: BOARD_RADII_MM.outerDouble * Math.sin(rad),
    })
    if (!pt || !Number.isFinite(pt.x) || !Number.isFinite(pt.y)) return null
    out.push({ normX: pt.x, normY: pt.y })
  }
  return out
}
