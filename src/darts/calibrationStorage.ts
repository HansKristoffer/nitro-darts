import { createKVStore, isNitroRuntimeAvailable, type KVStore } from '@hanskristoffer/nitro-kit'
import type { CalibrationPoint } from 'app-dartcamera'

export interface SavedCalibration {
  points: CalibrationPoint[]
  cameraId: string
  cameraName: string
  updatedAt: string
}

let storeInstance: KVStore | null = null

function getStore(): KVStore {
  if (!isNitroRuntimeAvailable()) {
    return createKVStore('nitro-darts-calibration')
  }
  if (!storeInstance) {
    storeInstance = createKVStore('nitro-darts-calibration')
  }
  return storeInstance
}

export function loadTrainingCollectionPreference(): boolean {
  return getStore().getString('training:collect') === 'on'
}

export function saveTrainingCollectionPreference(enabled: boolean): void {
  getStore().set('training:collect', enabled ? 'on' : 'off')
}

function keyForId(cameraId: string): string {
  return `cal:id:${cameraId}`
}

function keyForName(cameraName: string): string {
  return `cal:name:${cameraName.trim().toLowerCase()}`
}

function parseSaved(raw: string | undefined): SavedCalibration | null {
  if (!raw) return null
  try {
    const parsed = JSON.parse(raw) as Partial<SavedCalibration>
    if (!Array.isArray(parsed.points) || parsed.points.length !== 4) return null
    const valid = parsed.points.every(
      (p) =>
        p !== null &&
        typeof p === 'object' &&
        typeof p.normX === 'number' &&
        typeof p.normY === 'number' &&
        Number.isFinite(p.normX) &&
        Number.isFinite(p.normY) &&
        p.normX >= 0 &&
        p.normX <= 1 &&
        p.normY >= 0 &&
        p.normY <= 1
    )
    if (!valid) return null
    return {
      points: parsed.points,
      cameraId: typeof parsed.cameraId === 'string' ? parsed.cameraId : '',
      cameraName: typeof parsed.cameraName === 'string' ? parsed.cameraName : '',
      updatedAt: typeof parsed.updatedAt === 'string' ? parsed.updatedAt : '',
    }
  } catch {
    return null
  }
}

export function saveCameraCalibration(params: {
  cameraId: string
  cameraName: string
  points: readonly CalibrationPoint[]
}): boolean {
  if (params.points.length !== 4 || (!params.cameraId && !params.cameraName)) {
    return false
  }
  const payload: SavedCalibration = {
    points: params.points.map((p) => ({ normX: p.normX, normY: p.normY })),
    cameraId: params.cameraId,
    cameraName: params.cameraName,
    updatedAt: new Date().toISOString(),
  }
  const serialized = JSON.stringify(payload)
  const store = getStore()
  if (params.cameraId) {
    store.set(keyForId(params.cameraId), serialized)
  }
  if (params.cameraName) {
    store.set(keyForName(params.cameraName), serialized)
  }
  return true
}

export function loadCameraCalibration(params: {
  cameraId: string
  cameraName: string
}): SavedCalibration | null {
  const store = getStore()
  if (params.cameraId) {
    const byId = parseSaved(store.getString(keyForId(params.cameraId)))
    if (byId) return byId
  }
  if (params.cameraName) {
    const byName = parseSaved(store.getString(keyForName(params.cameraName)))
    if (byName) return byName
  }
  return null
}

export function clearCameraCalibration(params: {
  cameraId: string
  cameraName: string
}): void {
  const store = getStore()
  if (params.cameraId) {
    store.remove(keyForId(params.cameraId))
  }
  if (params.cameraName) {
    store.remove(keyForName(params.cameraName))
  }
}
