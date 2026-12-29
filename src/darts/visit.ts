import type { CalibrationPoint, DartHitEvent } from 'app-dartcamera'

export const DARTS_PER_VISIT = 3

export type ScoreMultiplier = 0 | 1 | 2 | 3

export interface VisitDart {
  readonly slot: 1 | 2 | 3
  readonly detected: DartHitEvent
  readonly label: string
  readonly segment: number
  readonly multiplier: ScoreMultiplier
  readonly score: number
  readonly corrected: boolean
}

export function formatDartLabel(segment: number, multiplier: ScoreMultiplier): {
  label: string
  score: number
} {
  if (multiplier === 0 || segment === 0) {
    return { label: 'MISS', score: 0 }
  }
  if (segment === 25) {
    return multiplier === 2
      ? { label: 'DBULL', score: 50 }
      : { label: 'BULL', score: 25 }
  }
  const prefix = multiplier === 3 ? 'T' : multiplier === 2 ? 'D' : 'S'
  return { label: `${prefix}${segment}`, score: segment * multiplier }
}

export function addDartToVisit(prev: readonly VisitDart[], hit: DartHitEvent): VisitDart[] {
  if (prev.length >= DARTS_PER_VISIT) {
    return [...prev]
  }
  const slot = (prev.length + 1) as 1 | 2 | 3
  const multiplier = Math.max(0, Math.min(3, Math.round(hit.multiplier))) as ScoreMultiplier
  const entry: VisitDart = {
    slot,
    detected: hit,
    label: hit.label,
    segment: Math.round(hit.segment),
    multiplier,
    score: Math.round(hit.score),
    corrected: false,
  }
  return [...prev, entry]
}

export function adjustDartInVisit(
  prev: readonly VisitDart[],
  slotIndex: number,
  segment: number,
  multiplier: ScoreMultiplier
): VisitDart[] {
  const existing = prev[slotIndex]
  if (!existing) return [...prev]
  const { label, score } = formatDartLabel(segment, multiplier)
  const corrected = label !== existing.detected.label || score !== Math.round(existing.detected.score)
  return prev.map((dart, idx) =>
    idx === slotIndex
      ? {
          ...dart,
          label,
          segment,
          multiplier,
          score,
          corrected,
        }
      : dart
  )
}

export function visitTotalScore(darts: readonly VisitDart[]): number {
  return darts.reduce((sum, dart) => sum + dart.score, 0)
}

export function hasCorrectedDart(darts: readonly VisitDart[]): boolean {
  return darts.some((dart) => dart.corrected)
}

export function buildVisitPhotoPayload(params: {
  darts: readonly VisitDart[]
  calibration: readonly CalibrationPoint[]
  cameraName: string
  resolutionWidth: number
  resolutionHeight: number
  capturedAtIso?: string
}): { caption: string; metadataJson: string } {
  const detectedSummary = params.darts
    .map((d) => `D${d.slot}:${d.detected.label}`)
    .join(' ')
  const finalSummary = params.darts
    .map((d) => `D${d.slot}:${d.label}`)
    .join(' ')
  const total = visitTotalScore(params.darts)
  const corrected = hasCorrectedDart(params.darts)

  const caption = corrected
    ? `NitroDarts · Detected [${detectedSummary}] -> Corrected [${finalSummary}] (${total} pts)`
    : `NitroDarts · [${finalSummary}] (${total} pts)`

  const metadata = {
    schema: 'nitro-darts-visit-v1',
    capturedAt: params.capturedAtIso ?? new Date().toISOString(),
    cameraName: params.cameraName,
    resolution: {
      width: Math.round(params.resolutionWidth),
      height: Math.round(params.resolutionHeight),
    },
    calibrationAnchors: params.calibration,
    corrected,
    totalScore: total,
    darts: params.darts.map((d) => ({
      slot: d.slot,
      corrected: d.corrected,
      final: {
        label: d.label,
        segment: d.segment,
        multiplier: d.multiplier,
        score: d.score,
      },
      detected: {
        label: d.detected.label,
        segment: Math.round(d.detected.segment),
        multiplier: Math.round(d.detected.multiplier),
        score: Math.round(d.detected.score),
        xMm: Number(d.detected.xMm.toFixed(2)),
        yMm: Number(d.detected.yMm.toFixed(2)),
        rMm: Number(d.detected.rMm.toFixed(2)),
        angleDeg: Number(d.detected.angleDeg.toFixed(2)),
        normX: Number(d.detected.normX.toFixed(5)),
        normY: Number(d.detected.normY.toFixed(5)),
        confidence: Number(d.detected.confidence.toFixed(3)),
        diffPixels: Math.round(d.detected.diffPixels),
      },
    })),
  }

  return {
    caption,
    metadataJson: JSON.stringify(metadata),
  }
}

export interface EvalDartEntry {
  readonly slot: 1 | 2 | 3
  readonly label: string
  readonly segment: number
  readonly multiplier: ScoreMultiplier
  readonly score: number
  readonly corrected: boolean
  readonly detected?: DartHitEvent
}

export function buildEvalPhotoPayloadFromDarts(params: {
  darts: readonly EvalDartEntry[]
  calibration: readonly CalibrationPoint[]
  cameraName: string
  resolutionWidth: number
  resolutionHeight: number
  gameMode?: string
  playerName?: string
  capturedAtIso?: string
}): { caption: string; metadataJson: string } {
  const detectedSummary = params.darts
    .map((d) => `D${d.slot}:${d.detected?.label ?? d.label}`)
    .join(' ')
  const finalSummary = params.darts.map((d) => `D${d.slot}:${d.label}`).join(' ')
  const total = params.darts.reduce((sum, d) => sum + d.score, 0)
  const corrected = params.darts.some((d) => d.corrected)

  const prefix = params.gameMode ? `NitroDarts (${params.gameMode})` : 'NitroDarts'
  const caption = corrected
    ? `${prefix} · Detected [${detectedSummary}] -> Corrected [${finalSummary}] (${total} pts)`
    : `${prefix} · [${finalSummary}] (${total} pts)`

  const metadata = {
    schema: 'nitro-darts-visit-v2',
    capturedAt: params.capturedAtIso ?? new Date().toISOString(),
    gameMode: params.gameMode ?? null,
    playerName: params.playerName ?? null,
    cameraName: params.cameraName,
    resolution: {
      width: Math.round(params.resolutionWidth),
      height: Math.round(params.resolutionHeight),
    },
    calibrationAnchors: params.calibration,
    corrected,
    totalScore: total,
    darts: params.darts.map((d) => ({
      slot: d.slot,
      corrected: d.corrected,
      final: {
        label: d.label,
        segment: d.segment,
        multiplier: d.multiplier,
        score: d.score,
      },
      detected: d.detected
        ? {
            label: d.detected.label,
            segment: Math.round(d.detected.segment),
            multiplier: Math.round(d.detected.multiplier),
            score: Math.round(d.detected.score),
            xMm: Number(d.detected.xMm.toFixed(2)),
            yMm: Number(d.detected.yMm.toFixed(2)),
            rMm: Number(d.detected.rMm.toFixed(2)),
            angleDeg: Number(d.detected.angleDeg.toFixed(2)),
            normX: Number(d.detected.normX.toFixed(5)),
            normY: Number(d.detected.normY.toFixed(5)),
            confidence: Number(d.detected.confidence.toFixed(3)),
            diffPixels: Math.round(d.detected.diffPixels),
          }
        : null,
    })),
  }

  return {
    caption,
    metadataJson: JSON.stringify(metadata),
  }
}
