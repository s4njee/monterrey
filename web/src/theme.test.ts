import { describe, expect, it } from 'vitest'
import { contrast, mixColor } from './colors'
import {
  appIsDark, appThemes, bodyContrast, checkedDraft, decodePalette, encodePalette, paletteFor,
  paletteVariables, parsePalettes, readThemeChoice, type PaletteDraft,
} from './theme'
import { pagePalette } from './reader/readingSettings'

const draft: PaletteDraft = { name: 'Blue hour', base: 'slate', colors: { ...appThemes.slate.colors } }
const id = 'custom:0123456789abcdef01234567'

describe('app and page palettes', () => {
  it('keeps existing selections and resolves Follow system and Follow app independently', () => {
    expect(readThemeChoice('paper-night', [])).toBe('paper-night')
    expect(appIsDark('paper-night', [], false)).toBe(true)
    expect(appIsDark('paper', [], true)).toBe(false)
    expect(appIsDark('slate', [], false)).toBe(true)
    expect(paletteFor('system', [], true)).toEqual(appThemes['paper-night'].colors)
    expect(pagePalette('auto', appIsDark('slate', [], false)).name).toBe('night')
    expect(pagePalette('paper', true).name).toBe('paper')
    expect(pagePalette('night', false).name).toBe('night')
  })

  it('composites the warmth into paper without changing ink', () => {
    const cool = pagePalette('paper', false)
    expect(pagePalette('paper', false, 0)).toEqual(cool)
    const warm = pagePalette('paper', false, 1)
    expect(warm.bg).toBe(mixColor(cool.bg, '#E08A3A', 0.24))
    expect(warm.ink).toBe(cool.ink)
    expect(contrast(warm.ink, warm.bg)).toBeGreaterThan(4.5)
  })

  it('round-trips the bounded, data-only palette format', () => {
    const encoded = encodePalette(draft)
    expect(decodePalette(JSON.stringify(encoded))).toEqual(draft)
    expect(() => decodePalette(JSON.stringify({ ...encoded, version: 33 }))).toThrow()
    expect(() => decodePalette(JSON.stringify({ ...encoded, base: 'constructor' }))).toThrow()
    expect(() => decodePalette(JSON.stringify({ ...encoded, resource: 'https://example.org' }))).toThrow()
    expect(() => decodePalette(JSON.stringify({ ...encoded, colors: { ...draft.colors, accent: 'url(x)' } }))).toThrow()
    expect(() => decodePalette(' '.repeat(8500))).toThrow()
  })

  it('keeps usable local palettes and recovers missing or invalid choices', () => {
    const bad = { ...draft, id: 'custom:ffffffffffffffffffffffff', colors: { ...draft.colors, ink: draft.colors.bg } }
    const rows = parsePalettes(JSON.stringify({ version: 1, palettes: [{ ...draft, id }, { ...draft, id }, bad] }))
    expect(rows).toEqual([{ ...draft, id }])
    expect(readThemeChoice(id, rows)).toBe(id)
    expect(readThemeChoice(id, [])).toBe('paper')
    expect(appIsDark(id, rows, false)).toBe(true)
    expect(parsePalettes('not JSON')).toEqual([])
  })

  it('flags low contrast in the preview and derives legible accents for a usable palette', () => {
    expect(bodyContrast(draft.colors).pass).toBe(true)
    expect(() => checkedDraft({ ...draft, colors: { ...draft.colors, ink: draft.colors.surface } })).toThrow(/contrast/)
    const vars = paletteVariables({ ...draft.colors, accent: draft.colors.bg })
    const accent = vars['--color-accent']
    expect(contrast(accent, draft.colors.bg)).toBeGreaterThanOrEqual(4.5)
    expect(contrast(accent, draft.colors.surface)).toBeGreaterThanOrEqual(4.5)
    expect(contrast(vars['--color-on-accent'], accent)).toBeGreaterThanOrEqual(4.5)
  })
})
