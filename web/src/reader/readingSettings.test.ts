import { describe, expect, it } from 'vitest'
import { fontFamily, fontFor, fontStack, fromV1, nearestTextSize, presets, resolve, sanitize } from './readingSettings'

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

describe('reading fonts (B3.1)', () => {
  it('quotes named families and leaves generic ones bare, with a fallback for missing characters', () => {
    expect(fontStack('Source Serif 4')).toBe('"Source Serif 4", serif')
    expect(fontStack('Atkinson Hyperlegible Next')).toBe('"Atkinson Hyperlegible Next", sans-serif')
    expect(fontStack('system-ui')).toBe('system-ui, sans-serif')
    expect(fontFamily('system')).toBe('system-ui')
  })

  it("reads in Literata when Book's own is chosen and the book names no font", () => {
    expect(fontFor('publisher', false)).toBe('literata')
    expect(fontFor('publisher', true)).toBe('publisher')
    expect(fontFor('publisher', undefined)).toBe('publisher')
    expect(fontFor('system', false)).toBe('system')
  })

  it('keeps System as a choice', () => {
    expect(sanitize({ font: 'system' })).toEqual({ font: 'system' })
  })
})

describe('spacing and presets (B3.2)', () => {
  it('keeps spacing within its range, as the server does', () => {
    expect(sanitize({ paragraphSpacing: 1, letterSpacing: 0.04, wordSpacing: 0.12 }))
      .toEqual({ paragraphSpacing: 1, letterSpacing: 0.04, wordSpacing: 0.12 })
    expect(sanitize({ paragraphSpacing: 3, letterSpacing: -0.1, wordSpacing: 0.5 })).toEqual({})
    expect(resolve({})).toMatchObject({ paragraphSpacing: 0, letterSpacing: 0, wordSpacing: 0 })
  })

  it('has an Easier to read preset whose values are all valid settings', () => {
    const easier = presets.find((p) => p.id === 'easier')!
    expect(easier.name).toBe('Easier to read')
    expect(easier.values).toMatchObject({ font: 'atkinson', justify: false })
    for (const p of presets) expect(sanitize(p.values)).toEqual(p.values)
  })
})
