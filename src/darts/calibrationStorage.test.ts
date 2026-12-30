import { beforeEach, describe, expect, test } from 'bun:test'
import { clearMemoryKVStores } from '@hanskristoffer/nitro-kit'
import {
  clearCameraCalibration,
  loadCameraCalibration,
  loadTrainingCollectionPreference,
  saveCameraCalibration,
  saveTrainingCollectionPreference,
} from './calibrationStorage'

const SAMPLE_POINTS = [
  { normX: 0.44, normY: 0.24 },
  { normX: 0.78, normY: 0.47 },
  { normX: 0.54, normY: 0.8 },
  { normX: 0.23, normY: 0.55 },
]

describe('calibrationStorage', () => {
  beforeEach(() => {
    clearMemoryKVStores()
  })

  test('keeps training collection off until enabled and remembers the chosen setting', () => {
    expect(loadTrainingCollectionPreference()).toBe(false)
    saveTrainingCollectionPreference(true)
    expect(loadTrainingCollectionPreference()).toBe(true)
    saveTrainingCollectionPreference(false)
    expect(loadTrainingCollectionPreference()).toBe(false)
  })

  test('saves and restores calibration by cameraId and falls back to cameraName on USB-C re-plug', () => {
    expect(
      saveCameraCalibration({
        cameraId: 'usb-cam-1',
        cameraName: 'Logitech Brio 500',
        points: SAMPLE_POINTS,
      })
    ).toBe(true)

    const exact = loadCameraCalibration({
      cameraId: 'usb-cam-1',
      cameraName: 'Logitech Brio 500',
    })
    expect(exact?.points).toEqual(SAMPLE_POINTS)

    // Re-plugged into another USB-C hub: uniqueID changed, localizedName stayed the same
    const replugged = loadCameraCalibration({
      cameraId: 'usb-cam-99',
      cameraName: 'Logitech Brio 500',
    })
    expect(replugged?.points).toEqual(SAMPLE_POINTS)

    clearCameraCalibration({ cameraId: 'usb-cam-1', cameraName: 'Logitech Brio 500' })
    expect(
      loadCameraCalibration({ cameraId: 'usb-cam-1', cameraName: 'Logitech Brio 500' })
    ).toBeNull()
  })
})
