// Clicks on links and pictures in an EPUB's frames. Readium follows a link by itself, without
// saying so; the reader needs to know, to show a note over the page or offer the way back (B4.1).

import { mediaAt } from './bookMedia'
import { drawingAt, drawnPicture, paperBehind } from './drawings'

export type FrameTaps = {
  /** A link in the text, as written there. */
  link: (href: string, doc: Document) => void
  /** A picture to look at closely. */
  picture: (picture: Picture) => void
}
/** [paper] is the colour behind it, for one with clear parts. */
export type Picture = { src: string; caption: string; paper?: string }

const slip = 6 // pixels a click may move
const smallest = 32 // pixels: ornaments and icons aren't pictures to open
const smallestDrawing = 64
const XLINK = 'http://www.w3.org/1999/xlink'

const elementOf = (target: EventTarget | null): Element | null => {
  const node = target as Node | null
  return node?.nodeType === 1 ? node as Element : node?.parentElement ?? null
}

export function linkAt(target: EventTarget | null) {
  const link = elementOf(target)?.closest('a[href], a[*|href]')
  const href = link?.getAttribute('href') ?? link?.getAttributeNS(XLINK, 'href')
  return href ? href.trim() : undefined
}

export function pictureAt(target: EventTarget | null): Picture | undefined {
  const element = elementOf(target)
  const image = element?.closest('img, image') ??
    // A cover is often one picture in an SVG, whose empty edges can be clicked.
    (element?.closest('svg')?.querySelectorAll('image').length === 1 ? element.closest('svg')!.querySelector('image') : null)
  if (!image) return
  const box = image.getBoundingClientRect()
  if (Math.min(box.width, box.height) < smallest) return
  const src = image.localName === 'img' ? (image as HTMLImageElement).currentSrc || (image as HTMLImageElement).src
    : image.getAttribute('href') ?? image.getAttributeNS(XLINK, 'href')
  if (!src) return
  const caption = image.closest('figure')?.querySelector('figcaption')?.textContent ||
    image.getAttribute('alt') || image.closest('svg')?.querySelector('title')?.textContent || ''
  return { src: new URL(src, image.ownerDocument.baseURI).href, caption: caption.replace(/\s+/g, ' ').trim() }
}

/** A drawing in the page itself, such as a diagram (B3.3). */
export function inlineDrawing(target: EventTarget | null) {
  const svg = drawingAt(elementOf(target))
  if (!svg) return
  const box = svg.getBoundingClientRect()
  if (Math.min(box.width, box.height) < smallestDrawing) return
  const caption = svg.closest('figure')?.querySelector('figcaption')?.textContent ||
    svg.getAttribute('aria-label') || svg.querySelector('title')?.textContent || ''
  return { svg, caption: caption.replace(/\s+/g, ' ').trim() }
}

/** A link's place in the publication, or undefined when it leads out of the book. */
export function insideBook(href: string, file: string, root: string) {
  try {
    const base = new URL('.', root).href
    const target = new URL(href, new URL(file.replace(/^\/+/, ''), base))
    return target.href.startsWith(base) ? target.href.slice(base.length) : undefined
  } catch { return undefined }
}

export function watchEpubTaps(host: HTMLElement, taps: FrameTaps) {
  const attached = new Map<HTMLIFrameElement, { doc: Document; detach: () => void }>()

  function attach(frame: HTMLIFrameElement, doc: Document) {
    let from: { id: number; x: number; y: number } | undefined
    const down = (event: PointerEvent) => {
      from = event.isPrimary && event.button === 0 && !event.ctrlKey && !event.metaKey
        ? { id: event.pointerId, x: event.clientX, y: event.clientY } : undefined
    }
    const up = (event: PointerEvent) => {
      const start = from
      from = undefined
      if (!start || start.id !== event.pointerId || Math.hypot(event.clientX - start.x, event.clientY - start.y) > slip) return
      if (mediaAt(event.target)) return // its own controls
      if (doc.getSelection()?.isCollapsed === false) return
      const href = linkAt(event.target)
      const picture = href ? undefined : pictureAt(event.target)
      const drawing = href || picture ? undefined : inlineDrawing(event.target)
      if (!href && !picture && !drawing) return
      // Not to Readium, which would follow the link too or turn the page.
      event.stopPropagation()
      if (href) taps.link(href, doc)
      else if (picture) taps.picture(picture)
      else if (drawing) {
        const paper = paperBehind(drawing.svg)
        void drawnPicture(drawing.svg).then((src) => {
          if (attached.get(frame)?.doc === doc) taps.picture({ src, caption: drawing.caption, paper })
        })
      }
    }
    // Enter on a focused link is a click without a pointer.
    const click = (event: MouseEvent) => {
      const href = event.detail === 0 && event.isTrusted ? linkAt(event.target) : undefined
      if (!href) return
      event.preventDefault()
      event.stopPropagation()
      taps.link(href, doc)
    }
    doc.addEventListener('pointerdown', down, true)
    doc.addEventListener('pointerup', up, true)
    doc.addEventListener('click', click, true)
    attached.set(frame, { doc, detach: () => {
      doc.removeEventListener('pointerdown', down, true)
      doc.removeEventListener('pointerup', up, true)
      doc.removeEventListener('click', click, true)
    } })
  }

  function sync() {
    const frames = Array.from(host.querySelectorAll('iframe'))
    for (const [frame, old] of attached) {
      if (frames.includes(frame) && frame.contentDocument === old.doc) continue
      old.detach()
      attached.delete(frame)
    }
    for (const frame of frames) {
      const doc = frame.contentDocument
      if (doc?.body && !attached.has(frame)) attach(frame, doc)
    }
  }
  const observer = new MutationObserver(sync)
  observer.observe(host, { childList: true, subtree: true })
  host.addEventListener('load', sync, true)
  sync()
  return () => {
    observer.disconnect()
    host.removeEventListener('load', sync, true)
    for (const { detach } of attached.values()) detach()
  }
}
