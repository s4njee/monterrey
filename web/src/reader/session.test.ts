import { expect, test } from 'vitest'
import spec from '../../../design/reading-session.json'
import { leastSeconds, SessionClock } from './session'

for (const c of spec.cases) {
  test(c.name, () => {
    const clock = new SessionClock(() => 'id')
    for (const [day, at, page] of c.turns as [string, number, number][]) clock.turn(day, at, page)
    clock.pause(...(c.end as [string, number]))
    expect(clock.sittings.filter((s) => s.seconds >= leastSeconds).map(({ day, seconds, pages }) => ({ day, seconds, pages })))
      .toEqual(c.sessions)
  })
}

test('time away does not count', () => {
  const clock = new SessionClock(() => 'id')
  clock.turn('2026-12-21', 0, 1)
  clock.pause('2026-12-21', 50)
  clock.turn('2026-12-21', 250, 1)
  clock.pause('2026-12-21', 260)
  expect(clock.sittings[0].seconds).toBe(60)
})
