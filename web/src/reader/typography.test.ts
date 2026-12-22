import { describe, expect, it } from 'vitest'
import { resolve } from './readingSettings'
import {
  applyTypeChange, desktopSizes, parsePresentation, presentationCapabilities, presentationKind, readingPresets,
  resolveTypography, sanitizeType, steppedSize, typeMeasure,
} from './typography'

describe('desktop reading presentation', () => {
  it('keeps the old scale indices intact and extends into large print', () => {
    expect(desktopSizes.slice(0, 11)).toEqual([13, 14, 15.5, 17, 19, 21, 23.5, 26, 29, 32.5, 36])
    expect(resolveTypography(resolve({ textSize: 7 })).size).toBe(26)
    expect(resolveTypography(resolve({}, 1.5)).size).toBe(resolveTypography(resolve({ textSize: 8 })).size)
    expect(steppedSize(36, 1)).toBe(40)
    expect(steppedSize(64, 1)).toBe(64)
  })

  it('inherits profile and device values by field and resets without touching neighbours', () => {
    const shared = resolve({ textSize: 4, lineHeight: 1.8, justify: false })
    const device = { size: 40, letter: 0.1 }
    const book = applyTypeChange({ size: 46, word: 0.15 }, { size: null, measure: 50 })
    const effective = resolveTypography(shared, device, book)
    expect(effective).toMatchObject({ size: 40, letter: 0.1, word: 0.15, lineHeight: 1.8, justify: false })
    expect(typeMeasure(effective)).toBe(50)
    expect(applyTypeChange(book, { word: undefined })).toEqual(book)
  })

  it('sanitizes device records without introducing unknown synced fields', () => {
    expect(sanitizeType({
      size: 96, layout: 'scroll', font: '../../private', paragraph: -1, measure: 101,
      lineHeight: 2, pageTheme: 'night', padding: 24, word: 0.12,
    })).toEqual({ lineHeight: 2, pageTheme: 'night', padding: 24, word: 0.12 })
    expect(sanitizeType({ font: 'local-0123456789abcdef01234567' }).font).toBe('local-0123456789abcdef01234567')
    expect(parsePresentation('{"version":4}').presets).toEqual(readingPresets)
  })

  it('defines identical format capabilities for Aa and Settings', () => {
    expect(presentationCapabilities[presentationKind({ format: 'epub' })].text).toBe('epub')
    expect(presentationCapabilities[presentationKind({ format: 'epub', layout: 'fixed' })].text).toBe('none')
    expect(presentationCapabilities[presentationKind({ format: 'pdf' })].text).toBe('transcript')
    expect(presentationCapabilities[presentationKind({ format: 'cbr' })].text).toBe('none')
  })

  it('copies preset fields rather than linking to preset lifecycle', () => {
    const large = readingPresets.find((p) => p.id === 'large-print')!
    const books = { sample: applyTypeChange({ padding: 28 }, large.values) }
    const presets = [{ ...large, values: { size: 64 } }]
    const state = parsePresentation(JSON.stringify({ version: 1, books, presets }))
    expect(state.books.sample).toMatchObject({ size: 46, padding: 28 })
    expect(state.presets[0].values.size).toBe(64)
    expect(Object.hasOwn(state.books.sample, 'layout')).toBe(false)
  })
})

describe('spacing chosen in the app or on the web (B3.2)', () => {
  it('reaches the desktop through the synced settings, and 0 leaves the book’s own', () => {
    const shared = resolve({ paragraphSpacing: 1, letterSpacing: 0.04, wordSpacing: 0 })
    expect(resolveTypography(shared)).toMatchObject({ paragraph: 1, letter: 0.04 })
    expect(Object.hasOwn(resolveTypography(shared), 'word')).toBe(false)
    expect(resolveTypography(shared, {}, { letter: 0.1 }).letter).toBe(0.1)
  })

  it('offers Easier to read: Atkinson Hyperlegible, wider spacing, no justification', () => {
    const easier = readingPresets.find((p) => p.id === 'easier')!
    expect(easier.values).toMatchObject({ font: 'atkinson', justify: false })
    expect(easier.values.letter).toBeGreaterThan(0)
    expect(easier.values.word).toBeGreaterThan(0)
  })
})
