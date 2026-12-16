import { describe, expect, it } from 'vitest'
import { fromV1, nearestTextSize, resolve, sanitize } from './readingSettings'

// The same cases as the server (TestReaderSettingsAndReadingSpeed) and the app
// (reading_settings_test.dart): all three must convert stored settings alike.
describe('reading settings', () => {
  it('converts the M5 format: old defaults dropped, steps mapped', () => {
    expect(fromV1({
      pageTheme: 'auto', warmth: 0, textSize: 5, font: 'literata', layout: 'paged',
      lineHeight: 1.65, margins: 0, justify: true, hyphens: false, publisherStyles: false,
    })).toEqual({ textSize: 6, margins: 'narrow', hyphens: false })
    expect(fromV1({ pageTheme: 'dusk', textSize: 3, font: 'newsreader', margins: 3 }))
      .toEqual({ pageTheme: 'dusk', font: 'newsreader', margins: 'wide' })
  })

  it('keeps only valid chosen values', () => {
    expect(sanitize({ pageTheme: 'neon', font: 'comic-sans', textSize: 42, warmth: -1, lineHeight: 9, margins: 2, justify: 'yes' }))
      .toEqual({})
    expect(sanitize({ font: 'atkinson', textSize: 8, margins: 'wide' })).toEqual({ font: 'atkinson', textSize: 8, margins: 'wide' })
  })

  it('keeps the shared format separate from desktop-only typography', () => {
    expect(sanitize({ textSize: 10, size: 64, paragraph: 1, letter: 0.1, mode: 'publisher', font: 'local-0123456789abcdef01234567' }))
      .toEqual({ textSize: 10 })
    expect(fromV1({ margins: 3, size: 64, measure: 42, presets: [{ name: 'Large print' }] }))
      .toEqual({ margins: 'wide' })
  })

  it('follows the system text size until a size is chosen', () => {
    expect(resolve({}).textSize).toBe(4) // 19 px
    expect(resolve({}, 1.3).textSize).toBe(6) // 24.7 px → 23.5
    expect(resolve({}, 2).textSize).toBe(10)
    expect(resolve({ textSize: 1 }, 2).textSize).toBe(1)
    expect(nearestTextSize(16.15)).toBe(2)
  })

  it('fills in the defaults for anything not chosen', () => {
    const s = resolve({ pageTheme: 'sepia' })
    expect(s).toMatchObject({ pageTheme: 'sepia', font: 'literata', margins: 'narrow', layout: 'paged', justify: true })
  })
})
