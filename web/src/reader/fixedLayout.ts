// Fixed-layout EPUBs (backlog F1.2, R3.5): picture books, cookbooks and some manga, shown page
// by page at the publisher's size. Readium fits each page (or spread) inside its area. Fitting
// to the page's width and zooming make that area bigger than the reader, which then scrolls:
// Readium places its pages by measuring them as drawn, so scaling them with a transform would
// throw its layout out. The fit and zoom are remembered per book. Readium's own pinch zoom
// still works on touch screens, until the next page turn.
import type { EpubNavigator, FXLFramePoolManager } from '@readium/navigator'

export type FixedFit = 'page' | 'width'
export type FixedView = { fit: FixedFit; zoom: number }

export const MIN_ZOOM = 1
export const MAX_ZOOM = 4
const STEP = 1.25

export const defaultView: FixedView = { fit: 'page', zoom: 1 }

export function clampZoom(zoom: number) {
  if (!Number.isFinite(zoom)) return 1
  return Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, Math.round(zoom * 100) / 100))
}

export function zoomStep(zoom: number, direction: 1 | -1) {
  const next = direction > 0 ? zoom * STEP : zoom / STEP
  return clampZoom(Math.abs(next - 1) < 0.05 ? 1 : next)
}

const key = (bookId: string) => `monterrey.fxl.${bookId}`

export function savedView(bookId: string): FixedView {
  try {
    const value = JSON.parse(localStorage.getItem(key(bookId)) ?? 'null') as Partial<FixedView> | null
    return { fit: value?.fit === 'width' ? 'width' : 'page', zoom: clampZoom(value?.zoom ?? 1) }
  } catch {
    return defaultView
  }
}

export function saveView(bookId: string, view: FixedView) {
  try {
    localStorage.setItem(key(bookId), JSON.stringify(view))
  } catch { /* optional storage */ }
}

export type Size = { width: number; height: number }

/**
 * The size of Readium's area for a view. The whole page fits the reader; the page's width makes
 * the area tall enough for the pages to fill it across ([perPage] of them, each [page] big).
 * Zoom makes either bigger.
 */
export function areaFor(view: FixedView, reader: Size, page: Size | undefined, perPage: number): Size {
  let height = reader.height
  if (view.fit === 'width' && page && page.width > 0) {
    height = Math.max(height, page.height * (reader.width / perPage) / page.width)
  }
  return { width: Math.round(reader.width * view.zoom), height: Math.round(height * view.zoom) }
}

const pool = (navigator: EpubNavigator) => navigator.pool as FXLFramePoolManager

/** The publisher's size of the pages on show, once Readium has loaded one. */
function pageSize(navigator: EpubNavigator): Size | undefined {
  const p = pool(navigator)
  const items = navigator.publication.readingOrder.items
  for (const link of p.makeSpread(p.currentSlide)) {
    if (!link) continue // A two-page spread can briefly point at a virtual slot.
    const frame = p.spineElement.children[items.findIndex((item) => item.href === link.href)]?.querySelector('iframe')
    const width = parseFloat(frame?.style.width ?? ''), height = parseFloat(frame?.style.height ?? '')
    if (width > 0 && height > 0) return { width, height }
  }
  return undefined
}

/**
 * Shows one page at a time or two. Readium takes this from its preferences only when they
 * change, so a book opened with one page set needs telling.
 */
export function setPages(navigator: EpubNavigator, columns: number) {
  // perPage can already be one in portrait without actually disabling spreads.
  const p = pool(navigator)
  p.setPerPage(columns)
  // Readium schedules its resize for the next frame. Clamp the slide now so
  // leaving spreads can't read a virtual page that no longer exists.
  p.resizeHandler()
}

/**
 * Sizes Readium's area inside [reader] (the element that scrolls) for the view, and has Readium
 * lay its pages out again if that changed it. Returns whether the area is bigger than the reader.
 */
export function applyView(navigator: EpubNavigator, view: FixedView, reader: HTMLElement) {
  const p = pool(navigator)
  const area = areaFor(view, { width: reader.clientWidth, height: reader.offsetHeight }, pageSize(navigator), p.perPage)
  const width = `${area.width}px`, height = `${area.height}px`
  if (reader.style.getPropertyValue('--fxl-width') !== width || reader.style.getPropertyValue('--fxl-height') !== height) {
    reader.style.setProperty('--fxl-width', width)
    reader.style.setProperty('--fxl-height', height)
    p.resizeHandler(true, true)
  }
  return area.width > reader.clientWidth + 1 || area.height > reader.offsetHeight + 1
}
