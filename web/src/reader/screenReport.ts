// What part of an EPUB's file is on the screen, and which printed pages start there (B4.1). The
// app injects the same measuring into its pages (app/assets/reader/printed-page.js), and
// appPrintedPage.test.ts runs its cases on both.
import type { ScreenReport } from './printedPages'

const LIMIT = 1000 // ids before the screen; books with an id on every word have more
const EDGE = 2
const MEDIA = 'img, svg, video, audio, canvas, object, iframe, math, hr'
const SHOW_ELEMENT = 1
const SHOW_TEXT = 4
const TEXT_NODE = 3
const FOLLOWING = 4

type Boxes = ArrayLike<DOMRect>

function runsLeft(win: Window, doc: Document) {
  const body = win.getComputedStyle(doc.body)
  return win.getComputedStyle(doc.documentElement).direction === 'rtl' || body.direction === 'rtl' || body.writingMode === 'vertical-rl'
}

/** Where a box starts: -1 before the screen, 0 on it, 1 after it. */
function side(win: Window, box: DOMRect, right: boolean) {
  if (box.top >= win.innerHeight - EDGE) return 1
  if (box.top < -EDGE) return -1
  if (right) return box.right > win.innerWidth + EDGE ? -1 : box.right <= EDGE ? 1 : 0
  return box.left < -EDGE ? -1 : box.left >= win.innerWidth - EDGE ? 1 : 0
}

function textBoxes(doc: Document, node: Node): Boxes {
  if (!(node as Text).data.trim()) return []
  const range = doc.createRange()
  range.selectNodeContents(node)
  return range.getClientRects()
}

const isEmpty = (element: Element) =>
  !element.textContent?.trim() && !element.matches(MEDIA) && !element.querySelector(MEDIA)

/** The box of the first text or picture from an element on. */
function content(doc: Document, element: Element): DOMRect | undefined {
  const walker = doc.createTreeWalker(doc.body, SHOW_ELEMENT | SHOW_TEXT)
  walker.currentNode = element
  for (let node = walker.nextNode(), i = 0; node && i < 500; node = walker.nextNode(), i++) {
    const boxes: Boxes = node.nodeType === TEXT_NODE ? textBoxes(doc, node)
      : (node as Element).matches(MEDIA) ? (node as Element).getClientRects() : []
    if (boxes.length) return boxes[0]
  }
}

/** Where an element starts. A page's marker is often empty or hidden, and an empty one can end a
 * screen when its page's text starts the next: there it's where the text after it starts. */
function start(doc: Document, element: Element): DOMRect | undefined {
  const boxes = element.getClientRects()
  return (!boxes.length || isEmpty(element)) && content(doc, element) || boxes[0]
}

/** Readium goes to an id by its element's bounding box, which would stop a screen early at an
 * empty marker, or at the chapter's start for a hidden one. */
export function placeMarkers(doc: Document, marked: Iterable<Element>) {
  for (const element of marked) {
    if (element.getClientRects().length && !isEmpty(element)) continue
    element.getBoundingClientRect = () => start(doc, element) ?? Element.prototype.getBoundingClientRect.call(element)
  }
}

/** The first text on the screen after `from` that isn't a heading: a heading just before a page's
 * number belongs to that page, as no page ends with one. */
function firstText(win: Window, doc: Document, from: Element, right: boolean) {
  const walker = doc.createTreeWalker(doc.body, SHOW_TEXT)
  walker.currentNode = from
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const boxes = Array.from(textBoxes(doc, node))
    if (boxes.some((box) => side(win, box, right) === 0) &&
      !node.parentElement?.closest('h1, h2, h3, h4, h5, h6, header')) return node
  }
}

export function screenReport(win: Window, doc: Document): ScreenReport {
  const right = runsLeft(win, doc)
  const before: Element[] = []
  const on: Element[] = []
  for (const element of doc.querySelectorAll('body[id], body [id], body a[name]')) {
    const box = start(doc, element)
    const at = box && side(win, box, right)
    if (at === -1) before.push(element)
    else if (at === 0) on.push(element)
  }
  const text = on.length ? firstText(win, doc, before.at(-1) ?? doc.body, right) : undefined
  const clear = text ? on.filter((e) => e.compareDocumentPosition(text) & FOLLOWING).length : on.length
  const name = (element: Element) => element.id || element.getAttribute('name') || ''
  return { on: on.map(name), clear, before: before.slice(-LIMIT).reverse().map(name), more: before.length > LIMIT }
}

/** How far through its file the screen starts and ends, from 0 to 1. */
export function screenSpan(win: Window, doc: Document) {
  const root = doc.scrollingElement ?? doc.documentElement
  const across = root.scrollWidth > win.innerWidth + EDGE
  const total = across ? root.scrollWidth : Math.max(root.scrollHeight, win.innerHeight)
  const start = Math.min(1, Math.abs(across ? root.scrollLeft : root.scrollTop) / total)
  return { start, end: Math.min(1, start + (across ? win.innerWidth : win.innerHeight) / total) }
}
