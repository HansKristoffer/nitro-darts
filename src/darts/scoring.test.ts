import { describe, expect, test } from 'bun:test'
import {
  applyHomography,
  CALIBRATION_WIRE_STEPS,
  rotateCalibrationAnchors,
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

  test('rotates calibration anchors by 180° and 36° under perspective', () => {
    const anchors = [
      { normX: 0.365, normY: 0.256 },
      { normX: 0.791, normY: 0.33 },
      { normX: 0.777, normY: 0.844 },
      { normX: 0.093, normY: 0.635 },
    ]
    const dst = [
      { x: CALIBRATION_WIRE_STEPS[0]!.xMm, y: CALIBRATION_WIRE_STEPS[0]!.yMm },
      { x: CALIBRATION_WIRE_STEPS[1]!.xMm, y: CALIBRATION_WIRE_STEPS[1]!.yMm },
      { x: CALIBRATION_WIRE_STEPS[2]!.xMm, y: CALIBRATION_WIRE_STEPS[2]!.yMm },
      { x: CALIBRATION_WIRE_STEPS[3]!.xMm, y: CALIBRATION_WIRE_STEPS[3]!.yMm },
    ] as const

    // 180° rotation should swap opposite anchors (0<->2, 1<->3)
    const rot180 = rotateCalibrationAnchors(anchors, 180)
    expect(rot180).not.toBeNull()
    expect(rot180![0]!.normX).toBeCloseTo(anchors[2]!.normX, 4)
    expect(rot180![0]!.normY).toBeCloseTo(anchors[2]!.normY, 4)
    expect(rot180![1]!.normX).toBeCloseTo(anchors[3]!.normX, 4)
    expect(rot180![1]!.normY).toBeCloseTo(anchors[3]!.normY, 4)

    // 36° rotation should move old S18 (+36° clockwise from 20) to S20 (0°)
    const rot36 = rotateCalibrationAnchors(anchors, 36)!
    const oldBoardToNorm = solveHomography(
      dst,
      anchors.map((p) => ({ x: p.normX, y: p.normY })) as [
        { x: number; y: number },
        { x: number; y: number },
        { x: number; y: number },
        { x: number; y: number },
      ]
    )!
    const newNormToBoard = solveHomography(
      rot36.map((p) => ({ x: p.normX, y: p.normY })) as [
        { x: number; y: number },
        { x: number; y: number },
        { x: number; y: number },
        { x: number; y: number },
      ],
      dst
    )!
    // Point at center of S18 (r=130, angle=-54° in math coords = +36° clockwise from 20)
    const s18Norm = applyHomography(oldBoardToNorm, {
      x: 130 * Math.cos((-54 * Math.PI) / 180),
      y: 130 * Math.sin((-54 * Math.PI) / 180),
    })!
    const mapped = applyHomography(newNormToBoard, s18Norm)!
    expect(scoreBoardPointMm(mapped.x, mapped.y).label).toBe('S20')
  })
})
