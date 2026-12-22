// How a library's shelf looks: its series or its books (B10.1), and covers, covers with
// titles or a list (B10.13). Remembered per library in this browser.
import { useState } from 'react'
import type { LibraryKind } from './api'

export const layouts = { covers: 'Covers', titles: 'Covers and titles', list: 'List' } as const
export type ShelfLayout = keyof typeof layouts
export type ShelfView = { show: 'books' | 'series'; layout: ShelfLayout }

const key = 'monterrey.shelfView'

function read(): Record<string, Partial<ShelfView>> {
  try {
    const saved = JSON.parse(localStorage.getItem(key) ?? '{}') as Record<string, Partial<ShelfView>>
    return saved && typeof saved === 'object' ? saved : {}
  } catch { return {} }
}

/** What's chosen for a library, else its kind's: Comics and Manga show their series. */
export function shelfViewOf(saved: Partial<ShelfView> | undefined, kind: LibraryKind | undefined): ShelfView {
  const show = saved?.show === 'books' || saved?.show === 'series' ? saved.show
    : kind === 'comics' || kind === 'manga' ? 'series' : 'books'
  const layout = saved?.layout && Object.hasOwn(layouts, saved.layout) ? saved.layout : show === 'series' ? 'titles' : 'covers'
  return { show, layout }
}

/** `library` is a library's or folder's id, or '' for all of them. */
export function useShelfView(library: string, kind: LibraryKind | undefined) {
  const [saved, setSaved] = useState(read)
  const at = library || 'all'
  return [shelfViewOf(saved[at], kind), (change: Partial<ShelfView>) => {
    const next = { ...read(), [at]: { ...read()[at], ...change } }
    setSaved(next)
    try { localStorage.setItem(key, JSON.stringify(next)) } catch { /* optional */ }
  }] as const
}
