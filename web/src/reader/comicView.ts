import { api } from '../api'
import { desktop } from '../platform'
import type { ComicLayout, ComicView } from './comicPages'

function fallback(id: string): ComicView {
  const defaults: ComicView = { layout: 'auto', direction: 'book', fit: 'page', zoom: 1 }
  try {
    const saved = localStorage.getItem(`monterrey.comic.view.${id}`)
    if (saved && !desktop) return { ...defaults, ...JSON.parse(saved) }
    const layout = localStorage.getItem(`monterrey.comic.layout.${id}`) as ComicLayout
    if (layout === 'single' || layout === 'spread' || layout === 'scroll') return { ...defaults, layout }
  } catch { /* Optional localStorage. */ }
  return defaults
}

const path = (id: string) => `/api/local/comics/${encodeURIComponent(id)}/view`

export async function loadComicView(id: string, signal: AbortSignal) {
  return desktop ? (await api<ComicView | null>('GET', path(id), undefined, { signal }).catch(() => null)) ?? fallback(id) : fallback(id)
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
