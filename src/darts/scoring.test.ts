import { describe, expect, test } from 'bun:test'
import {
  applyHomography,
  CALIBRATION_WIRE_STEPS,
  scoreBoardPointMm,
  solveHomography,
} from './scoring'

describe('scoreBoardPointMm', () => {
  test('scores inner and outer bullseye accurately', () => {
    expect(scoreBoardPointMm(0, 0).label).toBe('DBULL')
    expect(scoreBoardPointMm(0, 0).score).toBe(50)
    expect(scoreBoardPointMm(4, 4).label).toBe('DBULL')
    expect(scoreBoardPointMm(10, 0).label).toBe('BULL')
    expect(scoreBoardPointMm(10, 0).score).toBe(25)
  })

  test('scores 20, T20, D20, and misses above D20', () => {
    expect(scoreBoardPointMm(0, -60)).toMatchObject({ label: 'S20', score: 20 })
    expect(scoreBoardPointMm(0, -103)).toMatchObject({ label: 'T20', score: 60 })
    expect(scoreBoardPointMm(0, -166)).toMatchObject({ label: 'D20', score: 40 })
    expect(scoreBoardPointMm(0, -172)).toMatchObject({ label: 'MISS', score: 0 })
  })

  test('scores clockwise sectors around the board', () => {
    // 6 is at 3 o'clock (+X)
    expect(scoreBoardPointMm(130, 0)).toMatchObject({ label: 'S6', score: 6 })
    // 3 is at 6 o'clock (+Y)
    expect(scoreBoardPointMm(0, 103)).toMatchObject({ label: 'T3', score: 9 })
    // 11 is at 9 o'clock (-X)
    expect(scoreBoardPointMm(-166, 0)).toMatchObject({ label: 'D11', score: 22 })
    // 5 is just counter-clockwise from 20 (-18 deg from top)
    const ang5 = ((-90 - 18) * Math.PI) / 180
    expect(scoreBoardPointMm(103 * Math.cos(ang5), 103 * Math.sin(ang5))).toMatchObject({
      label: 'T5',
      score: 15,
    })
  })
})

describe('solveHomography', () => {
  test('maps 4 perspective-warped outer-double wires back to canonical board mm', () => {
    const dst = CALIBRATION_WIRE_STEPS.map((s) => ({ x: s.xMm, y: s.yMm })) as [
      { x: number; y: number },
      { x: number; y: number },
      { x: number; y: number },
      { x: number; y: number },
    ]
    // Simulate a top-mounted camera trapezoid where bottom is compressed
    const src = [
      { x: 0.44, y: 0.24 }, // 5|20
      { x: 0.78, y: 0.47 }, // 13|6
      { x: 0.54, y: 0.80 }, // 17|3
      { x: 0.23, y: 0.55 }, // 8|11
    ] as const

    const h = solveHomography(src, dst)
    expect(h).not.toBeNull()
    if (!h) return

    for (let i = 0; i < 4; i++) {
      const projected = applyHomography(h, src[i]!)
      expect(projected).not.toBeNull()
      expect(projected!.x).toBeCloseTo(dst[i]!.x, 4)
      expect(projected!.y).toBeCloseTo(dst[i]!.y, 4)
    }

    // Center point should map near the bullseye
    const center = applyHomography(h, { x: 0.5, y: 0.53 })
    expect(center).not.toBeNull()
    expect(Math.hypot(center!.x, center!.y)).toBeLessThan(30)
  })
})
