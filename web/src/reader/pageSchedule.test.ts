import { describe, expect, it } from 'vitest'
import spec from '../../../design/reading-settings.json'
import { isNight, nextChange, sunEvent } from './pageSchedule'
import { inEffect, lowContrast, pagePalette, resolve, sanitize, type ThemeSchedule } from './readingSettings'

// The sun cases are shared with the app (app/test/page_schedule_test.dart).
describe('sunrise and sunset (B3.8)', () => {
  const tolerance = spec.sunCases.toleranceMinutes * 60_000
  for (const c of spec.sunCases.cases) {
    it(`at ${c.lat}, ${c.lon} on ${c.date}`, () => {
      const [y, m, d] = c.date.split('-').map(Number)
      for (const [rising, want] of [[true, c.rise], [false, c.set]] as const) {
        const got = sunEvent(c.lat, c.lon, y, m, d, rising)
        if (want === null) expect(got).toBe(c.up ? 'up' : 'down')
        else {
          expect(got).toBeInstanceOf(Date)
          expect(Math.abs((got as Date).getTime() - Date.parse(want))).toBeLessThan(tolerance)
        }
      }
    })
  }
})

const looks = { day: { pageTheme: 'paper', warmth: 0 }, night: { pageTheme: 'night', warmth: 0.3 } } as const

describe('the schedule', () => {
  it('switches at set local times, across midnight too', () => {
    const times = { mode: 'times', dayAt: '07:00', nightAt: '21:00' } as const
    const at = (h: number, m = 0) => new Date(2026, 11, 21, h, m)
    expect(isNight(times, at(6, 59))).toBe(true)
    expect(isNight(times, at(7))).toBe(false)
    expect(isNight(times, at(20, 59))).toBe(false)
    expect(isNight(times, at(21))).toBe(true)
    expect(nextChange(times, at(12))).toEqual(at(21))
    expect(nextChange(times, at(22))).toEqual(new Date(2026, 11, 22, 7))
    // Night shifts: day from 22:00, night from 06:00.
    const shift = { mode: 'times', dayAt: '22:00', nightAt: '06:00' } as const
    expect(isNight(shift, at(23))).toBe(false)
    expect(isNight(shift, at(12))).toBe(true)
  })

  it('switches at sunrise and sunset for the place, whatever the device’s time zone', () => {
    const sydney = { mode: 'sunset', dayAt: '07:00', nightAt: '21:00', place: { name: 'Sydney', lat: -33.87, lon: 151.21 } } as const
    expect(isNight(sydney, new Date('2026-12-20T18:30Z'))).toBe(true) // 05:30 there
    expect(isNight(sydney, new Date('2026-12-20T19:00Z'))).toBe(false)
    expect(isNight(sydney, new Date('2026-12-21T09:30Z'))).toBe(true) // 20:30 there
    const next = nextChange(sydney, new Date('2026-12-21T02:00Z'))!
    expect(Math.abs(next.getTime() - Date.parse('2026-12-21T09:05Z'))).toBeLessThan(4 * 60_000)
    // Polar night and midnight sun: one look all day.
    const tromso = { ...sydney, place: { name: 'Tromsø', lat: 69.65, lon: 18.96 } }
    expect(isNight(tromso, new Date('2026-12-21T12:00Z'))).toBe(true)
    expect(isNight(tromso, new Date('2026-06-21T00:00Z'))).toBe(false)
    expect(nextChange(tromso, new Date('2026-12-21T12:00Z'))).toBeUndefined()
  })

  it('sets the page colour and warmth in effect', () => {
    const schedule: ThemeSchedule = { mode: 'times', dayAt: '07:00', nightAt: '21:00', ...looks }
    const chosen = resolve({ pageTheme: 'sepia', warmth: 0.1, themeSchedule: schedule })
    expect(inEffect(chosen, new Date(2026, 11, 21, 23))).toMatchObject({ pageTheme: 'night', warmth: 0.3 })
    expect(inEffect(chosen, new Date(2026, 11, 21, 12))).toMatchObject({ pageTheme: 'paper', warmth: 0 })
    expect(inEffect(resolve({ pageTheme: 'sepia' }), new Date())).toMatchObject({ pageTheme: 'sepia' })
  })
})

describe('custom page colours', () => {
  it('make the page palette, dark when the page is darker than the text', () => {
    expect(pagePalette('custom', false, 0, { bg: '#203040', ink: '#F0E0C0' })).toMatchObject({ bg: '#203040', ink: '#F0E0C0', isDark: true })
    expect(pagePalette('custom', true, 0, { bg: '#FFFFFF', ink: '#111111' }).isDark).toBe(false)
    expect(pagePalette('custom', false).bg).toBe(spec.pageColors.bg)
  })

  it('warn below 4.5:1', () => {
    expect(lowContrast({ bg: '#FFFFFF', ink: '#777777' })).toBe(true) // 4.48:1
    expect(lowContrast({ bg: '#FFFFFF', ink: '#767676' })).toBe(false) // 4.54:1
  })

  it('keep only what the server accepts', () => {
    const schedule = { mode: 'sunset', dayAt: '07:00', nightAt: '21:00', ...looks, place: { name: 'Oslo', lat: 59.91, lon: 10.75 } }
    expect(sanitize({ pageTheme: 'custom', pageColors: { bg: '#203040', ink: '#f0e0c0' }, themeSchedule: schedule }))
      .toEqual({ pageTheme: 'custom', pageColors: { bg: '#203040', ink: '#F0E0C0' }, themeSchedule: schedule })
    for (const bad of [
      { ...schedule, mode: 'moon' }, { ...schedule, place: undefined }, { ...schedule, dayAt: '7:00' },
      { ...schedule, day: { pageTheme: 'auto', warmth: 0 } }, { ...schedule, night: { pageTheme: 'night', warmth: 2 } },
      { ...schedule, place: { name: 'Pole', lat: 91, lon: 0 } },
    ]) expect(sanitize({ themeSchedule: bad })).toEqual({})
    expect(sanitize({ pageColors: { bg: 'red', ink: '#000000' } })).toEqual({})
  })
})
