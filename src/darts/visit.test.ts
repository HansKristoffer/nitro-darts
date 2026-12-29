import { describe, expect, test } from 'bun:test'
import type { DartHitEvent } from 'app-dartcamera'
import {
  addDartToVisit,
  adjustDartInVisit,
  buildVisitPhotoPayload,
  formatDartLabel,
  hasCorrectedDart,
  visitTotalScore,
} from './visit'

function makeHit(id: number, label: string, segment: number, multiplier: number, score: number): DartHitEvent {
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
    confidence: 0.9,
    diffPixels: 240,
  }
}

describe('3-dart visit lifecycle', () => {
  test('counts darts 1, 2, 3 and ignores a 4th dart until visit is cleared', () => {
    let darts = addDartToVisit([], makeHit(1, 'T20', 20, 3, 60))
    darts = addDartToVisit(darts, makeHit(2, 'S5', 5, 1, 5))
    darts = addDartToVisit(darts, makeHit(3, 'D17', 17, 2, 34))
    expect(darts).toHaveLength(3)
    expect(visitTotalScore(darts)).toBe(99)

    // 4th dart does not overwrite slot 1 while 3 darts are still in the board
    const afterFourth = addDartToVisit(darts, makeHit(4, 'S1', 1, 1, 1))
    expect(afterFourth).toHaveLength(3)
    expect(afterFourth[0]?.label).toBe('T20')
    expect(visitTotalScore(afterFourth)).toBe(99)
  })

  test('adjusting a wrong dart preserves detected ground truth and builds photo payload', () => {
    let darts = addDartToVisit([], makeHit(1, 'T20', 20, 3, 60))
    darts = addDartToVisit(darts, makeHit(2, 'S17', 17, 1, 17))
    darts = addDartToVisit(darts, makeHit(3, 'MISS', 0, 0, 0))
    expect(hasCorrectedDart(darts)).toBe(false)

    darts = adjustDartInVisit(darts, 0, 20, 1) // Camera thought T20, actually S20
    expect(hasCorrectedDart(darts)).toBe(true)
    expect(darts[0]?.label).toBe('S20')
    expect(darts[0]?.score).toBe(20)
    expect(darts[0]?.detected.label).toBe('T20')
    expect(visitTotalScore(darts)).toBe(37)

    const payload = buildVisitPhotoPayload({
      darts,
      calibration: [
        { normX: 0.44, normY: 0.24 },
        { normX: 0.78, normY: 0.47 },
        { normX: 0.54, normY: 0.8 },
        { normX: 0.23, normY: 0.55 },
      ],
      cameraName: 'Logitech Brio 500',
      resolutionWidth: 1920,
      resolutionHeight: 1080,
      capturedAtIso: '2026-12-29T14:00:00Z',
    })

    expect(payload.caption).toContain('Detected [D1:T20 D2:S17 D3:MISS]')
    expect(payload.caption).toContain('Corrected [D1:S20 D2:S17 D3:MISS] (37 pts)')
    const parsed = JSON.parse(payload.metadataJson)
    expect(parsed.corrected).toBe(true)
    expect(parsed.darts[0].detected.label).toBe('T20')
    expect(parsed.darts[0].final.label).toBe('S20')
  })

  test('formats special beds cleanly', () => {
    expect(formatDartLabel(25, 2)).toEqual({ label: 'DBULL', score: 50 })
    expect(formatDartLabel(25, 1)).toEqual({ label: 'BULL', score: 25 })
    expect(formatDartLabel(0, 0)).toEqual({ label: 'MISS', score: 0 })
    expect(formatDartLabel(19, 3)).toEqual({ label: 'T19', score: 57 })
  })
})
