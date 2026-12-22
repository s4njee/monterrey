import { api } from '../api'
import { desktop } from '../platform'
import type { ComicLayout, ComicView } from './comicPages'

const defaults: ComicView = { layout: 'auto', direction: 'book', fit: 'page', zoom: 1 }

/** This browser's saved view of a comic, or undefined when there is none. */
function saved(id: string): ComicView | undefined {
  try {
    const saved = localStorage.getItem(`monterrey.comic.view.${id}`)
    if (saved && !desktop) return { ...defaults, ...JSON.parse(saved) }
    const layout = localStorage.getItem(`monterrey.comic.layout.${id}`) as ComicLayout
    if (layout === 'single' || layout === 'spread' || layout === 'scroll') return { ...defaults, layout }
  } catch { /* Optional localStorage. */ }
  return undefined
}

/** The volumes of a series share a direction chosen for any of them (B8.5). */
export type ComicSeries = { libraryId?: number; series?: string }

function seriesKey({ libraryId, series }: ComicSeries) {
  const name = series?.trim().toLowerCase()
  return name ? `monterrey.comic.series.${libraryId ?? 0}.${name}` : undefined
}

export function seriesDirection(book: ComicSeries): ComicView['direction'] | undefined {
  const key = seriesKey(book)
  try {
    const value = key && localStorage.getItem(key)
    if (value === 'ltr' || value === 'rtl') return value
  } catch { /* Optional localStorage. */ }
  return undefined
}

/** Remembers a direction chosen for one volume for the rest of its series; "As the
 * book says" forgets it. */
export function rememberSeriesDirection(book: ComicSeries, direction: ComicView['direction']) {
  const key = seriesKey(book)
  if (!key) return
  try {
    if (direction === 'book') localStorage.removeItem(key)
    else localStorage.setItem(key, direction)
  } catch { /* Optional localStorage. */ }
}

/** The layout and fit last chosen for any volume of a series, which a volume
 * without its own view opens with (B8.1). */
export type SeriesView = Partial<Pick<ComicView, 'layout' | 'fit'>>

export function seriesView(book: ComicSeries): SeriesView {
  const key = seriesKey(book)
  try {
    const value = key && localStorage.getItem(`${key}.view`)
    if (!value) return {}
    const { layout, fit } = JSON.parse(value) as SeriesView
    return {
      ...(layout && ['auto', 'single', 'spread', 'scroll'].includes(layout) ? { layout } : {}),
      ...(fit && ['page', 'width', 'height', 'original'].includes(fit) ? { fit } : {}),
    }
  } catch { return {} }
}

export function rememberSeriesView(book: ComicSeries, change: SeriesView) {
  const key = seriesKey(book)
  if (!key || (!change.layout && !change.fit)) return
  const next = { ...seriesView(book) }
  if (change.layout) next.layout = change.layout
  if (change.fit) next.fit = change.fit
  try { localStorage.setItem(`${key}.view`, JSON.stringify(next)) } catch { /* Optional localStorage. */ }
}

const path = (id: string) => `/api/local/comics/${encodeURIComponent(id)}/view`

/** The comic's own saved view; without one, its series' layout and fit; and its
 * series' direction unless it has its own. */
export async function loadComicView(id: string, signal: AbortSignal, series: ComicSeries = {}) {
  const own = desktop
    ? (await api<ComicView | null>('GET', path(id), undefined, { signal }).catch(() => null)) ?? saved(id)
    : saved(id)
  const view = own ?? { ...defaults, ...seriesView(series) }
  if (view.direction !== 'book') return view
  const direction = seriesDirection(series)
  return direction ? { ...view, direction } : view
}

/** Coalesce pinch and wheel updates and keep writes ordered while the page is alive. */
export function comicViewWriter(id: string, failed: (message: string) => void) {
  let pending: ComicView | undefined
  let timer: number | undefined
  let running: Promise<void> | undefined
  async function flush() {
    clearTimeout(timer)
    if (running) await running
    if (!pending) return
    const view = pending
    pending = undefined
    if (!desktop) {
      try { localStorage.setItem(`monterrey.comic.view.${id}`, JSON.stringify(view)) } catch { /* Optional localStorage. */ }
      return
    }
    const request = api<void>('PUT', path(id), view, { keepalive: true }).then(
      () => failed(''),
      (error) => failed((error as Error).message),
    )
    running = request
    await request
    if (running === request) running = undefined
  }
  return {
    update(view: ComicView) {
      pending = view
      clearTimeout(timer)
      timer = window.setTimeout(() => { void flush() }, 200)
    },
    flush,
  }
}
