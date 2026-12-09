import { contrast, contrastingInk, hexColor, legibleColor, luminance, mixColor } from './colors'
import { appThemes } from './styles/tokens'

export { appThemes }
export type BuiltinTheme = keyof typeof appThemes
export type CustomTheme = `custom:${string}`
export type ThemeChoice = 'system' | BuiltinTheme | CustomTheme
export type PaletteColors = { bg: string; surface: string; ink: string; accent: string }
export type PaletteDraft = { name: string; base: BuiltinTheme; colors: PaletteColors }
export type CustomPalette = PaletteDraft & { id: CustomTheme }
export const PALETTE_LIMIT = 24
export const PALETTE_FILE_LIMIT = 8192
export const THEME_KEY = 'monterrey.theme'
export const PALETTES_KEY = 'monterrey.palettes'
const format = 'monterrey-palette'
const colorKeys = ['bg', 'surface', 'ink', 'accent'] as const
const customId = (value: unknown): value is CustomTheme =>
  typeof value === 'string' && /^custom:[0-9a-f]{24}$/.test(value)
const builtin = (value: unknown): value is BuiltinTheme => typeof value === 'string' && Object.hasOwn(appThemes, value)
const object = (value: unknown): Record<string, unknown> | undefined =>
  value !== null && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : undefined

function validate(input: unknown): PaletteDraft | undefined {
  const row = object(input)
  if (!row || !builtin(row.base) || typeof row.name !== 'string') return
  const name = row.name.trim()
  if (!name || name.length > 48 || Array.from(name).some((c) => c.charCodeAt(0) < 32 || c.charCodeAt(0) === 127)) return
  const raw = object(row.colors)
  if (!raw || Object.keys(raw).length !== colorKeys.length) return
  const [bg, surface, ink, accent] = colorKeys.map((key) => hexColor(raw[key]))
  if (bg && surface && ink && accent) return { name, base: row.base, colors: { bg, surface, ink, accent } }
}

export function decodePalette(text: string): PaletteDraft {
  if (new TextEncoder().encode(text).length > PALETTE_FILE_LIMIT) throw new Error('This palette file is too large.')
  let data: Record<string, unknown> | undefined
  try { data = object(JSON.parse(text)) } catch { throw new Error('This file is not valid palette JSON.') }
  if (data?.kind !== format || data.version !== 1) throw new Error('This palette format is not supported.')
  if (Object.keys(data).some((key) => !['kind', 'version', 'name', 'base', 'colors'].includes(key))) {
    throw new Error('A palette can contain only its name, base theme and four colours.')
  }
  const draft = validate(data)
  if (!draft) throw new Error('Use a name, a built-in base and four hexadecimal colours (#RRGGBB).')
  return draft
}

export function encodePalette({ name, base, colors }: PaletteDraft) {
  return { kind: format, version: 1, name, base, colors }
}

export function parsePalettes(raw: string | null): CustomPalette[] {
  try {
    const data = object(JSON.parse(raw ?? 'null'))
    if (data?.version !== 1 || !Array.isArray(data.palettes)) return []
    const seen = new Set<string>()
    return data.palettes.slice(0, PALETTE_LIMIT).flatMap((entry) => {
      const row = object(entry)
      const draft = validate(row)
      if (!row || !draft || !customId(row.id) || seen.has(row.id) || !bodyContrast(draft.colors).pass) return []
      seen.add(row.id)
      return [{ ...draft, id: row.id }]
    })
  } catch { return [] }
}

export function newPaletteId(): CustomTheme {
  return `custom:${Array.from(crypto.getRandomValues(new Uint8Array(12)), (b) => b.toString(16).padStart(2, '0')).join('')}`
}

export function checkedDraft(draft: PaletteDraft) {
  const data = validate(draft)
  if (!data) throw new Error('Enter a palette name and four valid colours.')
  if (!bodyContrast(data.colors).pass) throw new Error('Choose a text colour with at least 4.5:1 contrast on both surfaces.')
  return data
}

export function bodyContrast({ bg, surface, ink }: PaletteColors) {
  const window = contrast(ink, bg)
  const panels = contrast(ink, surface)
  return { window, panels, pass: Math.min(window, panels) >= 4.5 }
}

export function effectiveBuiltin(choice: ThemeChoice, systemDark: boolean): BuiltinTheme {
  return builtin(choice) ? choice : systemDark ? 'paper-night' : 'paper'
}

export function paletteFor(choice: ThemeChoice, palettes: CustomPalette[], systemDark: boolean) {
  const custom = palettes.find(({ id }) => id === choice)
  return custom?.colors ?? appThemes[effectiveBuiltin(choice, systemDark)].colors
}

export function appIsDark(choice: ThemeChoice, palettes: CustomPalette[], systemDark: boolean) {
  const custom = palettes.find(({ id }) => id === choice)
  if (custom) return luminance(custom.colors.bg) < luminance(custom.colors.ink)
  return appThemes[effectiveBuiltin(choice, systemDark)].dark
}

export function readThemeChoice(raw: string | null, palettes: CustomPalette[]): ThemeChoice {
  if (raw === 'system' || builtin(raw)) return raw
  if (customId(raw)) return palettes.some(({ id }) => id === raw) ? raw : 'paper'
  return 'system'
}

/** Only these known semantic properties can be set by a palette. */
export function paletteVariables(colors: PaletteColors, increasedContrast = false): Record<`--color-${string}`, string> {
  const { bg, surface, ink, accent } = colors
  const surfaces = [bg, surface]
  const legible = (color: string, target = increasedContrast ? 7 : 4.5) => legibleColor(color, ink, surfaces, target)
  const active = legible(accent)
  const line = mixColor(surface, ink, increasedContrast ? 0.55 : 0.21)
  const focus = contrastingInk(bg)
  const highlight = mixColor(bg, active, 0.23)
  return {
    '--color-bg': bg, '--color-surface': surface, '--color-ink': ink,
    '--color-text-body': ink, '--color-text-secondary': legible(mixColor(ink, bg, 0.25)),
    '--color-text-tertiary': legible(mixColor(ink, bg, 0.34)), '--color-text-faint': legible(mixColor(ink, bg, 0.37)),
    '--color-line': line, '--color-line-strong': line, '--color-line-button': line,
    '--color-track': mixColor(bg, ink, 0.24), '--color-accent': active,
    '--color-on-accent': contrastingInk(active), '--color-progress-soft': active,
    '--color-highlight': highlight, '--color-highlight-ink': contrastingInk(highlight),
    '--color-drop-cap': active, '--color-sheet': surface, '--color-sheet-border': line,
    '--color-handle': legible(mixColor(ink, bg, 0.55), 3), '--color-fill-subtle': mixColor(bg, ink, 0.08),
    '--color-accent-soft': mixColor(surface, active, 0.13), '--color-glow': 'transparent',
    '--color-focus-ring': focus, '--color-focus-offset': contrastingInk(focus),
    '--color-disabled-ink': legible(mixColor(ink, bg, 0.42)), '--color-disabled-bg': surface,
  }
}
