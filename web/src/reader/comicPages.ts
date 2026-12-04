import type { ReadingLocator } from '../api'

/** A page with its size. Comic pages have an image URL; a PDF's pages are drawn by the reader instead. */
export type ComicPage = { index: number; href?: string; width: number; height: number; spread: boolean; url?: string }
export type ComicManifest = { readingDirection: 'rtl' | 'ltr'; pages: ComicPage[] }
export type ComicLayout = 'auto' | 'single' | 'spread' | 'scroll'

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
export function comicGroups(pages: ComicPage[], pair: boolean) {
  const result: number[][] = []
  for (let index = 0; index < pages.length; index++) {
    if (pair && index > 0 && !pages[index].spread && index + 1 < pages.length && !pages[index + 1].spread)
      result.push([index, ++index])
    else result.push([index])
  }
  return result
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
