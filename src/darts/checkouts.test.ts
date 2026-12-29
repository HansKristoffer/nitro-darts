import { describe, expect, test } from 'bun:test'
import { getCheckoutSuggestion, isOneDartCheckoutAvailable } from './checkouts'

describe('X01 checkouts', () => {
  test('returns classic pro double-out paths', () => {
    expect(getCheckoutSuggestion(170, 3, 'double')).toEqual(['T20', 'T20', 'DBULL'])
    expect(getCheckoutSuggestion(121, 3, 'double')).toEqual(['T20', 'T11', 'D14'])
    expect(getCheckoutSuggestion(40, 3, 'double')).toEqual(['D20'])
    expect(getCheckoutSuggestion(50, 1, 'double')).toEqual(['DBULL'])
    expect(getCheckoutSuggestion(32, 1, 'double')).toEqual(['D16'])
  })

  test('returns null on bogey numbers or when darts left are insufficient', () => {
    for (const bogey of [169, 168, 166, 165, 163, 162, 159]) {
      expect(getCheckoutSuggestion(bogey, 3, 'double')).toBeNull()
    }
    expect(getCheckoutSuggestion(170, 2, 'double')).toBeNull()
    expect(getCheckoutSuggestion(100, 1, 'double')).toBeNull()
    expect(getCheckoutSuggestion(1, 3, 'double')).toBeNull()
    expect(getCheckoutSuggestion(171, 3, 'double')).toBeNull()
  })

  test('supports straight out and master out finishes', () => {
    expect(getCheckoutSuggestion(15, 1, 'straight')).toEqual(['S15'])
    expect(getCheckoutSuggestion(60, 1, 'master')).toEqual(['T20'])
    expect(getCheckoutSuggestion(57, 1, 'master')).toEqual(['T19'])
    expect(getCheckoutSuggestion(57, 1, 'double')).toBeNull()
  })

  test('detects 1-dart checkout availability accurately', () => {
    expect(isOneDartCheckoutAvailable(40, 'double')).toBe(true)
    expect(isOneDartCheckoutAvailable(50, 'double')).toBe(true)
    expect(isOneDartCheckoutAvailable(39, 'double')).toBe(false)
    expect(isOneDartCheckoutAvailable(60, 'master')).toBe(true)
    expect(isOneDartCheckoutAvailable(19, 'straight')).toBe(true)
  })
})
