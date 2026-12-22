import type { BookDetail } from '../api'
import { marginChars, textSizePx } from './readingDefaults'
import { fonts, type MarginChoice, type PageTheme, type ReadingSettings } from './readingSettings'

export type PresentationKind = 'epub' | 'fixed' | 'pdf' | 'comic' | 'defaults'
export function presentationKind(book?: Pick<BookDetail, 'format' | 'layout'>): PresentationKind {
  if (!book) return 'defaults'
  if (book.format === 'epub') return book.layout === 'fixed' ? 'fixed' : 'epub'
  return book.format === 'pdf' ? 'pdf' : 'comic'
}

export const presentationCapabilities = {
  defaults: { text: 'epub', layout: true, note: 'Defaults for reflowable books. PDFs can use supported settings in Page text.' },
  epub: { text: 'epub', layout: true, note: 'Text settings reflow this EPUB.' },
  fixed: { text: 'none', layout: false, note: 'Fixed-layout EPUB keeps its authored text and artwork. Use Pages, Fit or Zoom in Aa.' },
  pdf: { text: 'transcript', layout: false, note: 'Text settings affect only Page text when text is available. Use Fit or Zoom for the original PDF page.' },
  comic: { text: 'none', layout: false, note: 'Comics and image folders preserve their artwork. Use Aa for fit, zoom, spreads and reading direction.' },
} as const

// Keep the original synced scale indices and values. Larger sizes and the
// desktop-specific fields are device-only, so old clients never receive them.
// Readium supports up to 4× the 16 px base, and ignores out-of-range sizes.
export const desktopSizes = [...textSizePx, 40, 46, 52, 60, 64] as const
export const typeRanges = {
  lineHeight: { min: 1.2, max: 2.2, step: 0.05, label: 'Line spacing', unit: '×' },
  paragraph: { min: 0, max: 2, step: 0.1, label: 'Paragraph spacing', unit: 'em' },
  letter: { min: 0, max: 0.15, step: 0.01, label: 'Letter spacing', unit: 'em' },
  word: { min: 0, max: 0.3, step: 0.02, label: 'Word spacing', unit: 'em' },
  measure: { min: 36, max: 100, step: 1, label: 'Line width', unit: 'characters' },
  padding: { min: 8, max: 64, step: 2, label: 'Side padding', unit: 'px' },
} as const
export type TypeRange = keyof typeof typeRanges
export type DesktopTypography = {
  size: number
  mode: 'reader' | 'publisher'
  font: string
  margins: MarginChoice
  lineHeight: number
  paragraph?: number
  letter?: number
  word?: number
  measure?: number
  padding: number
  justify: boolean
  hyphens: boolean
}

export type TypePatch = Partial<DesktopTypography> & { pageTheme?: PageTheme; warmth?: number }
export type TypeChange = { [K in keyof TypePatch]?: TypePatch[K] | null }
export type TypeField = keyof TypePatch

export const localFontId = (v: unknown): v is string => typeof v === 'string' && /^(local|google)-[a-f0-9]{24}$/.test(v)
const record = (v: unknown): Record<string, unknown> =>
  v && typeof v === 'object' && !Array.isArray(v) ? v as Record<string, unknown> : {}

export function sanitizeType(value: unknown): TypePatch {
  const raw = record(value)
  const clean: TypePatch = {}
  if (desktopSizes.some((size) => size === raw.size)) clean.size = raw.size as number
  if (raw.mode === 'reader' || raw.mode === 'publisher') clean.mode = raw.mode
  if (fonts.some((font) => font.id === raw.font) || localFontId(raw.font)) clean.font = raw.font as string
  if (typeof raw.margins === 'string' && Object.hasOwn(marginChars, raw.margins)) clean.margins = raw.margins as MarginChoice
  for (const key of Object.keys(typeRanges) as TypeRange[]) {
    const n = raw[key]
    const { min, max } = typeRanges[key]
    if (typeof n === 'number' && Number.isFinite(n) && n >= min && n <= max) clean[key] = n
  }
  if (typeof raw.justify === 'boolean') clean.justify = raw.justify
  if (typeof raw.hyphens === 'boolean') clean.hyphens = raw.hyphens
  if (['auto', 'paper', 'sepia', 'dusk', 'night'].some((theme) => theme === raw.pageTheme)) clean.pageTheme = raw.pageTheme as PageTheme
  if (typeof raw.warmth === 'number' && raw.warmth >= 0 && raw.warmth <= 1) clean.warmth = raw.warmth
  return clean
}

export function applyTypeChange(current: TypePatch, update: TypeChange) {
  const next = { ...current }
  for (const key of Object.keys(update) as TypeField[]) if (update[key] === null) delete next[key]
  return { ...next, ...sanitizeType(update) }
}

export function resolveTypography(shared: ReadingSettings, device: TypePatch = {}, book: TypePatch = {}): DesktopTypography {
  const base: DesktopTypography = {
    size: textSizePx[shared.textSize] ?? 19, mode: 'reader', font: shared.font, margins: shared.margins,
    lineHeight: shared.lineHeight, padding: 24, justify: shared.justify, hyphens: shared.hyphens,
    // Spacing chosen in the app or on the web (B3.2); 0 leaves the book's own.
    ...(shared.paragraphSpacing ? { paragraph: shared.paragraphSpacing } : {}),
    ...(shared.letterSpacing ? { letter: shared.letterSpacing } : {}),
    ...(shared.wordSpacing ? { word: shared.wordSpacing } : {}),
  }
  const { pageTheme: _pageTheme, warmth: _warmth, ...text } = { ...device, ...book }
  return { ...base, ...text }
}

export function typeMeasure(type: DesktopTypography) { return type.measure ?? marginChars[type.margins] }
export function steppedSize(current: number, step: -1 | 1) {
  const i = desktopSizes.findIndex((size) => size === current)
  return desktopSizes[Math.min(desktopSizes.length - 1, Math.max(0, i + step))]
}

export type ReadingPreset = { id: string; name: string; values: TypePatch }
export const readingPresets: ReadingPreset[] = [
  { id: 'easier', name: 'Easier to read', values: { mode: 'reader', font: 'atkinson', lineHeight: 1.9, letter: 0.04, word: 0.12, paragraph: 1, justify: false, hyphens: false } },
  { id: 'large-print', name: 'Large print', values: { size: 46, mode: 'reader', font: 'atkinson', lineHeight: 1.8, measure: 50, justify: false } },
  { id: 'compact', name: 'Compact', values: { size: 17, mode: 'reader', lineHeight: 1.35, measure: 80, padding: 14, paragraph: 0.5 } },
  { id: 'low-light', name: 'Low light', values: { pageTheme: 'night', warmth: 0.45 } },
]

export type PresentationStore = { defaults: TypePatch; books: Record<string, TypePatch>; presets: ReadingPreset[] }

export function parsePresentation(raw: string | null): PresentationStore {
  const empty = { defaults: {}, books: {}, presets: readingPresets }
  try {
    const input = record(JSON.parse(raw ?? 'null'))
    if (input.version !== 1) return empty
    const books: Record<string, TypePatch> = Object.create(null)
    for (const [id, value] of Object.entries(record(input.books))) {
      if (/^[A-Za-z0-9_-]{1,96}$/.test(id)) books[id] = sanitizeType(value)
    }
    const ids = new Set<string>()
    const presets = Array.isArray(input.presets) ? input.presets.slice(0, 48).flatMap((item) => {
      const { id, name, values } = record(item)
      if (typeof id !== 'string' || !/^[a-z0-9-]{1,60}$/.test(id) || ids.has(id) ||
        typeof name !== 'string' || !name.trim() || name.length > 60) return []
      ids.add(id)
      return [{ id, name: name.trim(), values: sanitizeType(values) }]
    }) : readingPresets
    return { defaults: sanitizeType(input.defaults), books, presets }
  } catch { return empty }
}
