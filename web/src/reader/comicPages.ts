import type { ReadingLocator } from '../api'

/** A page with its size. Comic pages have an image URL; a PDF's pages are drawn by the reader instead. */
export type ComicPage = { index: number; href?: string; width: number; height: number; spread: boolean; url?: string }
export type ComicManifest = { readingDirection: 'rtl' | 'ltr'; pages: ComicPage[]; localCbr?: boolean; comicSource?: string }
export type ComicLayout = 'auto' | 'single' | 'spread' | 'scroll'
export type ComicFit = 'page' | 'width' | 'height' | 'original'
export type ComicView = { layout: ComicLayout; direction: 'book' | 'ltr' | 'rtl'; fit: ComicFit; zoom: number }

export function comicWidth(page: ComicPage, count: number, width: number, height: number, fit: ComicFit, zoom: number) {
  const cell = Math.max(1, (width - (count - 1) * 8) / count)
  const byHeight = Math.max(1, height) * pageAspect(page)
  const base = fit === 'width' ? cell : fit === 'height' ? byHeight
    : fit === 'original' ? page.width || cell : Math.min(cell, byHeight)
  return Math.max(1, base) * zoom
}

const imageTypes: Record<string, string> = {
  jpg: 'image/jpeg', jpeg: 'image/jpeg', png: 'image/png', webp: 'image/webp',
  gif: 'image/gif', avif: 'image/avif', bmp: 'image/bmp',
}

export function pageName(page: ComicPage) {
  return page.href ?? `page-${page.index + 1}`
}

export function comicLocator(page: ComicPage, index: number, total: number): ReadingLocator {
  const href = pageName(page)
  const extension = href.split('.').at(-1)?.toLowerCase()
  return {
    href,
    type: imageTypes[extension ?? ''] ?? 'image/png',
    locations: { position: index + 1, progression: 0, totalProgression: (index + 1) / total },
  }
}

export function restoreComic(pages: ComicPage[], locator: ReadingLocator | undefined) {
  if (!locator) return 0
  const href = pages.findIndex((page) => pageName(page) === locator.href)
  if (href >= 0) return href
  return Math.max(0, Math.min(pages.length - 1, (locator.locations?.position ?? 1) - 1))
}

/**
 * The pages shown together. In pairs, the cover is alone (it's a right-hand page in print),
 * a double-page spread is alone across the whole width, and pairing starts again after it.
 */
export function comicGroups(pages: ComicPage[], pair: boolean, needGeometry = false) {
  const result: number[][] = []
  const portrait = (page: ComicPage) => !page.spread && (!needGeometry || (page.width > 0 && page.height > 0))
  for (let index = 0; index < pages.length; index++) {
    if (pair && index > 0 && portrait(pages[index]) && index + 1 < pages.length && portrait(pages[index + 1]))
      result.push([index, ++index])
    else result.push([index])
  }
  return result
}

/** Forward always follows archive order. RTL mirrors the controls and the
 * visual order within a spread, not the sequence of reading positions. */
export function comicTurnTarget(layout: ComicLayout, groups: number[][], groupIndex: number,
  index: number, count: number, step: number): number {
  if (count <= 0) return index
  if (layout === 'scroll') return Math.max(0, Math.min(count - 1, index + step))
  if (step > 0 && groupIndex === groups.length - 1) return count - 1
  return groups[Math.max(0, Math.min(groups.length - 1, groupIndex + step))]?.[0] ?? index
}

export function pageAspect(page: ComicPage) {
  return page.width > 0 && page.height > 0 ? page.width / page.height : 2 / 3
}

export function comicImageURL(page: ComicPage, width: number, density = window.devicePixelRatio || 1) {
  const needed = Math.ceil(width * density / 160) * 160
  const variant = Math.max(160, Math.min(4096, needed))
  const url = new URL(page.url ?? '', location.origin)
  url.searchParams.set('w', String(variant))
  return url.href
}
