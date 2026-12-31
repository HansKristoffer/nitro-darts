import { expect, test } from 'bun:test'
import { NEW_BOARD_SEARCH, stepBoardSearch } from './boardSearch'

const board = (dx = 0) => [
  { normX: 0.44 + dx, normY: 0.24 },
  { normX: 0.78 + dx, normY: 0.47 },
  { normX: 0.54 + dx, normY: 0.8 },
  { normX: 0.23 + dx, normY: 0.55 },
]
const sure = (dx = 0) => ({ points: board(dx), foundTwenty: true })
const nothing = { points: [], foundTwenty: false }

/** Runs the looks in order and lists the ones that would set the calibration. */
function applied(looks: (typeof nothing | ReturnType<typeof sure>)[], current = board().slice(4)) {
  let search = NEW_BOARD_SEARCH
  return looks.map((look) => {
    const step = stepBoardSearch(search, look, current)
    search = step.search
    return step.apply
  })
}

test('locks on when the board sits still for two looks', () => {
  expect(applied([sure(), sure(0.001)])).toEqual([false, true])
})

test('waits while someone moves the camera or stands in the way', () => {
  expect(applied([sure(), sure(0.05), sure(0.1), sure(0.1)])).toEqual([false, false, false, true])
  expect(applied([sure(), nothing, sure(), sure()])).toEqual([false, false, false, true])
})

test('replaces a saved calibration only when the board is somewhere else', () => {
  expect(applied([sure(), sure(), sure()], board(0.003))).toEqual([false, false, false])
  expect(applied([sure(), sure()], board(0.08))).toEqual([false, true])
  // Same rings, wrong 20.
  const turned = [...board().slice(1), board()[0]!]
  expect(applied([sure(), sure()], turned)).toEqual([false, true])
})

test('never locks on without the numbers, and counts how often they were unreadable', () => {
  const rings = { points: board(), foundTwenty: false }
  let search = NEW_BOARD_SEARCH
  for (let i = 1; i <= 3; i++) {
    const step = stepBoardSearch(search, rings, [])
    expect(step.apply).toBe(false)
    search = step.search
    expect(search.unreadable).toBe(i)
  }
  expect(stepBoardSearch(search, sure(), []).search.unreadable).toBe(0)
})
