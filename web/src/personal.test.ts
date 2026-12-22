import { expect, test } from 'vitest'
import { dayToMs, duration, entryName, monthsOf, moved, msToDay, readingText } from './personal'

test('moving in a list', () => {
  expect(moved(['a', 'b', 'c'], 2, 0)).toEqual(['c', 'a', 'b'])
  expect(moved(['a', 'b', 'c'], 0, 1)).toEqual(['b', 'a', 'c'])
  expect(moved(['a', 'b'], 1, 2)).toEqual(['a', 'b'])
})
test('a missing entry says what it is looked for by', () => {
  expect(entryName({ bookId: '', series: 'Paper Garden', number: '12', volume: '1994', year: '1994' })).toBe('Paper Garden #12 (1994)')
  expect(entryName({ bookId: '', series: 'Paper Garden', number: '', volume: '2', year: '' })).toBe('Paper Garden Vol. 2')
})
test('days keep their date', () => {
  expect(msToDay(dayToMs('2026-03-29'))).toBe('2026-03-29')
  expect(dayToMs('')).toBe(0)
})
test('a reading in words', () => {
  const at = dayToMs('2026-03-03')
  expect(readingText({ startedAt: at, finishedAt: at })).toMatch(/^Read on /)
  expect(readingText({ startedAt: at, stoppedAt: dayToMs('2026-03-09') })).toMatch(/ to .*, stopped$/)
  expect(readingText({ startedAt: at })).toMatch(/^Reading since /)
  expect(readingText({ finishedAt: at })).toMatch(/^Finished /)
})
test('time and months', () => {
  expect([duration(59 * 60), duration(3600), duration(5400), duration(120 * 3600)]).toEqual(['59 min', '1h', '1h 30m', '120h'])
  const months = monthsOf([{ day: '2026-01-02', seconds: 5, pages: 1 }, { day: '2026-01-09', seconds: 5, pages: 2 }, { day: '2026-12-31', seconds: 1, pages: 0 }])
  expect([months[0], months[11].seconds]).toEqual([{ seconds: 10, pages: 3 }, 1])
})
