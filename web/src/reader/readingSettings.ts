// Reading settings shared with the user's other devices (GET/PUT /api/me/settings),
// plus reading-speed samples (POST /api/me/reading-speed). Mirrors
// app/lib/data/reading_settings.dart.
import { useCallback, useEffect, useState } from 'react'
import { api } from '../api'
import { mixColor } from '../colors'
import { readerThemes } from '../styles/tokens'
import { basePx, designPx, readingChoices, readingDefaults, readingRanges, readingVersion, textSizePx, v1 } from './readingDefaults'

export type PageTheme = (typeof readingChoices.pageTheme)[number]
export type ReadingFont = (typeof readingChoices.font)[number]
export type MarginChoice = (typeof readingChoices.margins)[number]

/** Reading settings in effect: the reader's choices over the defaults. */
export type ReadingSettings = {
  pageTheme: PageTheme
  warmth: number // 0 (off) … 1 (≈2200 K)
  /** Step into textSizePx (0 … 10); follows the system size until chosen. */
  textSize: number
  font: ReadingFont
  layout: 'paged' | 'scroll'
  lineHeight: number // 1.2 … 2.2
  /** A target line length: about 80, 66 or 55 characters (backlog R2.3). */
  margins: MarginChoice
  justify: boolean
  hyphens: boolean
  publisherStyles: boolean
}

/**
 * The values a reader chose (format v2, backlog R2.7). What the server and the
 * local cache store; anything absent follows design/reading-settings.json.
 */
export type ChosenSettings = Partial<ReadingSettings>

export const pageThemes: { id: PageTheme; label: string }[] = [
  { id: 'auto', label: 'Auto' }, { id: 'paper', label: 'Paper' }, { id: 'sepia', label: 'Sepia' },
  { id: 'dusk', label: 'Dusk' }, { id: 'night', label: 'Night' },
]

export const fonts: { id: ReadingFont; label: string; family?: string }[] = [
  { id: 'literata', label: 'Literata', family: 'Literata' },
  { id: 'newsreader', label: 'Newsreader', family: 'Newsreader' },
  { id: 'sourceSerif', label: 'Source Serif 4', family: 'Source Serif 4' },
  { id: 'atkinson', label: 'Atkinson Hyperlegible', family: 'Atkinson Hyperlegible Next' },
  { id: 'publisher', label: 'Book’s own' },
]

export const margins: { id: MarginChoice; label: string }[] = [
  { id: 'minimal', label: 'Minimal' }, { id: 'slim', label: 'Slim' },
  { id: 'narrow', label: 'Narrow' }, { id: 'normal', label: 'Normal' }, { id: 'wide', label: 'Wide' },
]

export const textSizes = textSizePx.length

/** Readium font scale (1.0 = 16 px) for a text size step. */
export const fontScale = (step: number) => textSizePx[Math.min(textSizes - 1, Math.max(0, step))] / basePx

/** The step whose size is closest to px. */
export function nearestTextSize(px: number) {
  let best = 0
  textSizePx.forEach((size, i) => { if (Math.abs(size - px) < Math.abs(textSizePx[best] - px)) best = i })
  return best
}

/**
 * The browser's default text size relative to 16 px: what the reader set in the
 * browser's font settings (backlog R2.1). Page zoom is applied on top by the browser.
 */
export function systemTextScale() {
  try {
    const probe = document.createElement('div')
    probe.style.cssText = 'position:absolute;visibility:hidden;font-size:medium'
    document.body.append(probe)
    const px = parseFloat(getComputedStyle(probe).fontSize)
    probe.remove()
    return px > 0 ? px / basePx : 1
  } catch {
    return 1
  }
}

/** The settings in effect for the reader's choices. */
export function resolve(chosen: ChosenSettings, systemScale = 1): ReadingSettings {
  return {
    ...readingDefaults,
    textSize: nearestTextSize(designPx * systemScale),
    ...chosen,
  }
}

export const fontFamily = (id: ReadingFont) => fonts.find((f) => f.id === id)?.family
export const kelvin = (warmth: number) => Math.round(6500 - warmth * 4300)

/** Amber wash for warmth, or undefined when off. */
export const warmthTint = (warmth: number) => warmth > 0 ? `rgba(224, 138, 58, ${(0.24 * warmth).toFixed(3)})` : undefined

/** Resolves the page palette. Auto follows the app's light/dark theme. */
export function pagePalette(theme: PageTheme, appDark: boolean, warmth = 0) {
  const name = theme === 'auto' ? (appDark ? 'night' : 'paper') : theme
  const { bg, ...palette } = readerThemes[name]
  // Tint the paper, not the book's artwork. The desktop reader passes the
  // saved warmth here instead of placing a colour wash over the publication.
  return { name, ...palette, bg: warmth > 0 ? mixColor(bg, '#E08A3A', 0.24 * warmth) : bg }
}

const within = (n: unknown, [lo, hi]: readonly [number, number]) =>
  typeof n === 'number' && Number.isFinite(n) && n >= lo && n <= hi ? n : undefined
const oneOf = <T extends string>(v: unknown, choices: readonly T[]) =>
  choices.includes(v as T) ? (v as T) : undefined
const flag = (v: unknown) => typeof v === 'boolean' ? v : undefined

/** Keeps the valid chosen values (format v2); anything invalid follows the default. */
export function sanitize(raw: Record<string, unknown> | undefined): ChosenSettings {
  if (!raw) return {}
  const size = raw.textSize
  const chosen: ChosenSettings = {
    pageTheme: oneOf(raw.pageTheme, readingChoices.pageTheme),
    warmth: within(raw.warmth, readingRanges.warmth),
    textSize: Number.isInteger(size) && (size as number) >= 0 && (size as number) < textSizes ? size as number : undefined,
    font: oneOf(raw.font, readingChoices.font),
    layout: oneOf(raw.layout, readingChoices.layout),
    lineHeight: within(raw.lineHeight, readingRanges.lineHeight),
    margins: oneOf(raw.margins, readingChoices.margins),
    justify: flag(raw.justify),
    hyphens: flag(raw.hyphens),
    publisherStyles: flag(raw.publisherStyles),
  }
  return Object.fromEntries(Object.entries(chosen).filter(([, v]) => v !== undefined)) as ChosenSettings
}

/**
 * Converts the M5 format, where every value was stored: values equal to the old
 * defaults were never chosen, and the 7 text-size and 4 margin steps map to the
 * nearest new ones. Mirrors the server's fromV1.
 */
export function fromV1(raw: Record<string, unknown>): ChosenSettings {
  const old = v1.defaults as Record<string, unknown>
  const picked: Record<string, unknown> = {}
  for (const [key, value] of Object.entries(raw)) {
    if (value === undefined || value === null || value === old[key]) continue
    if (key === 'textSize') {
      const step = Number(value)
      if (Number.isInteger(step) && step >= 0 && step < v1.textScales.length) picked.textSize = nearestTextSize(v1.textScales[step] * basePx)
    } else if (key === 'margins') {
      const choice = v1.margins[Number(value)]
      if (choice) picked.margins = choice
    } else {
      picked[key] = value
    }
  }
  return sanitize(picked)
}

type Stored = { settings: ChosenSettings; updatedAt: number; dirty: boolean; v?: number }
const storageKey = (user: number) => `monterrey.reading.${user}`

function load(user: number): Stored {
  try {
    const raw = localStorage.getItem(storageKey(user))
    if (raw) {
      const value = JSON.parse(raw) as Stored
      // Caches from before format v2 hold every value.
      const settings = value.v === readingVersion ? sanitize(value.settings) : fromV1(value.settings ?? {})
      return { settings, updatedAt: value.updatedAt || 0, dirty: !!value.dirty }
    }
  } catch { /* storage may be blocked */ }
  return { settings: {}, updatedAt: 0, dirty: false }
}

function store(user: number, value: Stored) {
  try { localStorage.setItem(storageKey(user), JSON.stringify({ ...value, v: readingVersion })) } catch { /* optional cache */ }
}

type Remote = { settings: Record<string, unknown>; version?: number; updatedAt: number }

/**
 * The user's reading settings: cached locally, saved to the server on change
 * (last write wins by updatedAt) and refreshed when the tab regains focus. Only
 * chosen values are stored; `settings` is what's in effect.
 */
export function useReadingSettings(user: number) {
  const [state, setState] = useState<Stored>(() => load(user))
  const [systemScale] = useState(systemTextScale)

  const adopt = useCallback((remote: Remote, sentAt?: number) => {
    setState((current) => {
      // A change made while the request was in flight is sent next time.
      if (sentAt !== undefined && current.updatedAt !== sentAt) return current
      if (sentAt === undefined && remote.updatedAt <= current.updatedAt) return current
      const settings = remote.version === readingVersion ? sanitize(remote.settings) : fromV1(remote.settings ?? {})
      const next = { settings, updatedAt: Math.max(remote.updatedAt, sentAt ?? 0), dirty: false }
      store(user, next)
      return next
    })
  }, [user])

  const exchange = useCallback(async (current: Stored, signal?: AbortSignal) => {
    try {
      if (current.dirty) {
        adopt(await api<Remote>('PUT', '/api/me/settings',
          { settings: current.settings, version: readingVersion, updatedAt: current.updatedAt }, { signal }), current.updatedAt)
      } else {
        adopt(await api<Remote>('GET', '/api/me/settings', undefined, { signal }))
      }
    } catch { /* offline: kept for the next exchange */ }
  }, [adopt])

  useEffect(() => {
    const controller = new AbortController()
    const sync = () => { void exchange(load(user), controller.signal) }
    sync()
    const onVisible = () => { if (!document.hidden) sync() }
    addEventListener('focus', sync)
    document.addEventListener('visibilitychange', onVisible)
    return () => {
      controller.abort()
      removeEventListener('focus', sync)
      document.removeEventListener('visibilitychange', onVisible)
    }
  }, [exchange, user])

  const save = useCallback((settings: (current: ChosenSettings) => ChosenSettings) => {
    setState((current) => {
      const next = { settings: sanitize(settings(current.settings)), updatedAt: Math.max(Date.now(), current.updatedAt + 1), dirty: true }
      store(user, next)
      void exchange(next)
      return next
    })
  }, [exchange, user])

  /** Marks the given values as chosen. */
  const update = useCallback((change: ChosenSettings) => save((current) => ({ ...current, ...change })), [save])
  /** Back to the defaults for everything (backlog R1.4). */
  const reset = useCallback(() => save(() => ({})), [save])

  return {
    settings: resolve(state.settings, systemScale),
    isDefault: Object.keys(state.settings).length === 0,
    update,
    reset,
  }
}

// --- reading speed -----------------------------------------------------------------

let samples: { words: number; seconds: number }[] = []

/** Sends queued samples (on hide, or once 20 have built up). */
export function flushReadingSpeed() {
  if (!samples.length) return
  const batch = samples
  samples = []
  void api('POST', '/api/me/reading-speed', { samples: batch }).catch(() => {})
}

/** Records the words on pages just read and the seconds spent; pauses are dropped. */
export function recordReading(words: number, seconds: number) {
  if (words <= 0 || seconds < 3 || seconds > 300) return
  samples.push({ words, seconds })
  if (samples.length >= 20) flushReadingSpeed()
}
