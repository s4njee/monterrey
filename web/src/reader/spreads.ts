// Two pages side by side, like an open book (backlog R3.1 for EPUB, R5.2 for comics).
import type { ComicLayout } from './comicPages'

/**
 * Where Auto shows two pages: landscape windows at least 900 px wide. That's every iPad
 * held sideways (1,080–1,366 px, and wide Split View panes) and most laptop windows, but
 * not phones or portrait tablets.
 */
export const SPREAD_QUERY = '(orientation: landscape) and (min-width: 900px)'

/** The EPUB page choice, as stored: 0 is Auto, 1 and 2 are one or two pages always. */
export type PageChoice = 0 | 1 | 2

/**
 * Columns to ask Readium for. Two pages only make sense for page turns. Readium still
 * falls back to one when two wouldn't each fit the shortest line (minimalLineLength).
 */
export function epubColumns(choice: number, landscape: boolean, scroll: boolean): 1 | 2 {
  if (scroll) return 1
  if (choice === 1 || choice === 2) return choice
  return landscape ? 2 : 1
}

/** Whether comic pages are shown in pairs, for a viewport `width` px wide. */
export function comicPairs(layout: ComicLayout, landscape: boolean, width: number) {
  if (width < 640) return false
  return layout === 'spread' || (layout === 'auto' && landscape)
}
