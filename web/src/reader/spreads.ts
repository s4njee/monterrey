// Two pages side by side, like an open book (backlog R3.1 for EPUB, R5.2 for comics).
import type { ComicLayout } from './comicPages'

// The rules and their cases are shared with the app: design/spreads.json.

/**
 * Where Auto shows two pages of a comic or a fixed-layout book: landscape windows at least
 * 900 px wide. That's every iPad held sideways (1,080–1,366 px, and wide Split View panes)
 * and most laptop windows, but not phones or portrait tablets.
 */
export const SPREAD_MIN_WIDTH = 900
export const SPREAD_QUERY = `(orientation: landscape) and (min-width: ${SPREAD_MIN_WIDTH}px)`

/**
 * Where Auto shows two pages of text (B3.10). Text doesn't scale to fit as a comic's pages
 * do: in a narrower window, such as an iPad mini held sideways, its columns are too narrow.
 */
export const TEXT_SPREAD_MIN_WIDTH = 1150
export const TEXT_SPREAD_QUERY = `(orientation: landscape) and (min-width: ${TEXT_SPREAD_MIN_WIDTH}px)`

/** Comics never pair in a view narrower than this. */
export const PAIRED_MIN_WIDTH = 640

/** What SPREAD_QUERY matches, for a window `width` × `height` px. */
export function spreadWindow(width: number, height: number) {
  return width > height && width >= SPREAD_MIN_WIDTH
}

/** What TEXT_SPREAD_QUERY matches, for a window `width` × `height` px. */
export function textSpreadWindow(width: number, height: number) {
  return width > height && width >= TEXT_SPREAD_MIN_WIDTH
}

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
  if (width < PAIRED_MIN_WIDTH) return false
  return layout === 'spread' || (layout === 'auto' && landscape)
}

/** Pages of a group from left to right: right-to-left books put the earlier page on the right. */
export function displayOrder(group: number[], rtl: boolean) {
  return rtl ? [...group].reverse() : group
}

/** What a wide page does where one page shows at a time (B8.8). */
export type WidePages = 'whole' | 'split' | 'rotate'
export type WidePart = 'whole' | 'left' | 'right' | 'rotate'

/** The views of a page, in reading order: a wide page shown alone is whole, its two halves,
 * or turned sideways. */
export function wideParts(spread: boolean, pairs: boolean, wide: WidePages, rtl: boolean): WidePart[] {
  if (!spread || pairs || wide === 'whole') return ['whole']
  if (wide === 'rotate') return ['rotate']
  return rtl ? ['right', 'left'] : ['left', 'right']
}

/** Shift by one page, pressed on the pages shown from `page`: adds a shift there, or takes
 * it away. */
export function shiftAt(shifts: readonly number[], page: number) {
  return shifts.includes(page) ? shifts.filter((n) => n !== page) : [...shifts, page].sort((a, b) => a - b)
}

/** A webtoon (B8.2): most pages of known size are more than three times taller than wide.
 * On Auto it opens in vertical scroll. */
export function isWebtoon(pages: readonly { width: number; height: number }[]) {
  const known = pages.filter((page) => page.width > 0 && page.height > 0)
  return known.length > 0 && known.filter((page) => page.height > 3 * page.width).length * 2 > known.length
}

/** How much of the width a vertical strip takes, in percent (B8.2). */
export type StripWidth = 60 | 75 | 100
export function stripWidth(chosen: StripWidth | undefined, spreadWindow: boolean): StripWidth {
  return chosen ?? (spreadWindow ? 75 : 100)
}
