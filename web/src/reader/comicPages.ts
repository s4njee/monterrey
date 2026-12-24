import type { ReadingLocator } from '../api'
import type { StripWidth, WidePages, WidePart } from './spreads'
import type { ComicBackground, Crop } from './comicEdges'

/** A page with its size. Comic pages have an image URL; a PDF's pages are drawn by the reader instead. */
export type ComicPage = {
  index: number; href?: string; width: number; height: number; spread: boolean; url?: string
  /** The part shown when borders are trimmed (B8.7) or a wide page is split (B8.8); width
   * and height are that part's. */
  crop?: Crop
  /** Turned a quarter anticlockwise to fill a tall screen (B8.8); width and height are as shown. */
  rotated?: boolean
}
export type ComicManifest = { readingDirection: 'rtl' | 'ltr'; pages: ComicPage[]; localCbr?: boolean; comicSource?: string
  /** Fetched a page at a time from another server: sizes are known once a page arrives (B13.4). */
  streamed?: boolean
}
export type ComicLayout = 'auto' | 'single' | 'spread' | 'scroll'
export type ComicFit = 'page' | 'width' | 'height' | 'original'
export type ComicView = {
  layout: ComicLayout; direction: 'book' | 'ltr' | 'rtl'; fit: ComicFit; zoom: number
  /** Per comic, on this device (B8.7, B8.8); missing in views saved before. */
  background?: ComicBackground; trim?: boolean; shifts?: number[]; wide?: WidePages
  /** A vertical strip's share of the width, in percent (B8.2). */
  strip?: StripWidth
  /** Brightness, contrast, sharpness and greyscale (B8.10). */
  look?: PageLook
  /** Each tap moves to the next panel (B8.11). */
  panels?: boolean
}

/** For faded scans and e-ink (B8.10): brightness and contrast in percent from −50
 * to 50, sharpness from 0 (off) to 3 (strong). */
export type PageLook = { brightness: number; contrast: number; sharpness: number; greyscale: boolean }
export const plainLook: PageLook = { brightness: 0, contrast: 0, sharpness: 0, greyscale: false }
const sharpenAmounts = [0, 0.25, 0.5, 1]

/** The CSS filter for a look, or undefined for none; sharpness names an SVG
 * filter made from `sharpenKernel`. */
export function lookFilter(look: PageLook | undefined, sharpen = 'comic-sharpen') {
  if (!look) return undefined
  const parts = [
    look.brightness && `brightness(${(1 + look.brightness / 100).toFixed(2)})`,
    look.contrast && `contrast(${(1 + look.contrast / 100).toFixed(2)})`,
    look.greyscale && 'grayscale(1)',
    look.sharpness && `url(#${sharpen}-${look.sharpness})`,
  ].filter(Boolean)
  return parts.length ? parts.join(' ') : undefined
}

/** A 3×3 sharpening kernel: the page plus a share of its difference from its neighbours. */
export function sharpenKernel(level: number) {
  const a = sharpenAmounts[level] ?? 0
  return [0, -a, 0, -a, 1 + 4 * a, -a, 0, -a, 0].map((n) => n === 0 ? 0 : n).join(' ')
}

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
 * A page the reader shifted at (B8.8) is alone too, so the pairs after it move by a page.
 */
export function comicGroups(pages: ComicPage[], pair: boolean, needGeometry = false, shifts: readonly number[] = []) {
  const result: number[][] = []
  const portrait = (page: ComicPage) => !page.spread && (!needGeometry || (page.width > 0 && page.height > 0))
  const shifted = new Set(shifts)
  for (let index = 0; index < pages.length; index++) {
    if (pair && index > 0 && portrait(pages[index]) && index + 1 < pages.length && portrait(pages[index + 1]) &&
      !shifted.has(index) && !shifted.has(index + 1))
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

/** How a page turned sideways is drawn in its box `width` px wide: its picture, upright in
 * the file, is turned a quarter anticlockwise about the box's centre. */
const formatNames: Record<string, string> = { jxl: 'JPEG XL', heic: 'HEIC', heif: 'HEIC', tif: 'TIFF', tiff: 'TIFF' }

/** Why a page didn't show, naming its format when only some browsers can show it (B8.14). */
export function pageFormat(href: string | undefined): string | undefined {
  return formatNames[href?.split('.').at(-1)?.toLowerCase() ?? '']
}

export function pageFailure(href: string | undefined, what = 'this page') {
  const extension = href?.includes('.') ? href.split('.').at(-1)!.toLowerCase() : ''
  const format = pageFormat(href)
  if (format) return `This page is ${format}, which this browser can't show. Safari shows ${format} pages.`
  return `Could not display ${what}${extension ? ` (${extension.toUpperCase()})` : ''}.`
}

export function rotatedStyle(page: ComicPage, width: number) {
  if (!page.rotated) return undefined
  const height = width / pageAspect(page)
  return {
    position: 'absolute' as const, width: height, height: width,
    left: (width - height) / 2, top: (height - width) / 2, transform: 'rotate(-90deg)',
  }
}

/** A page as one of its views (B8.8): a half of a split page, measured as that half
 * (within its trimmed part, if trimmed), or the page turned sideways. */
export function pagePart(page: ComicPage, part: WidePart): ComicPage {
  if (part === 'left' || part === 'right') {
    const crop = page.crop ?? { left: 0, top: 0, right: 1, bottom: 1 }
    const middle = (crop.left + crop.right) / 2
    return {
      ...page, width: page.width / 2,
      crop: part === 'left' ? { ...crop, right: middle } : { ...crop, left: middle },
    }
  }
  if (part === 'rotate') return { ...page, width: page.height, height: page.width, rotated: true }
  return page
}
