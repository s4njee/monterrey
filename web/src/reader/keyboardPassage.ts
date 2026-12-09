import type { Locator } from '@readium/shared'
import { anchorOffsets } from './pageAnchor'
import { rangeAnchor } from './selectionAnchor'

// Bound the dialog to a short excerpt starting at the current page. Turning
// the page changes the starting point, even inside a very long chapter.
const excerptLimit = 12_000
const block = 'p,li,h1,h2,h3,h4,h5,h6,blockquote,figure,div,pre,dt,dd,td,th'

type Segment = { node: Node; first: number; length: number; offset: number }
export type KeyboardPassage = {
  label: string
  text: string
  locatorAt: (start: number, end: number) => Locator | undefined
}

export function keyboardPassage(doc: Document, locator: Locator, label: string): KeyboardPassage | undefined {
  if (!doc.body || !doc.defaultView) return undefined
  const view = doc.defaultView
  const { innerWidth, innerHeight } = view
  const range = doc.createRange()
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
  const parts: Segment[] = []
  let text = ''
  let previousBlock: Element | null | undefined
  for (let node = walker.nextNode(); node && text.length < excerptLimit; node = walker.nextNode()) {
    const content = node.textContent ?? ''
    if (!node.parentElement || node.parentElement.closest('script,style,[aria-hidden=true]') ||
      view.getComputedStyle(node.parentElement).visibility !== 'visible') continue
    range.selectNodeContents(node)
    const rects = Array.from(range.getClientRects())
    if (!rects.length) continue
    let offset = 0
    if (!parts.length) {
      const visible = (r: DOMRect) => r.width > 0 && r.right > 0 && r.left < innerWidth && r.bottom > 0 && r.top < innerHeight
      if (!content.trim() || !rects.some(visible)) continue
      // A single DOM text node can span columns or the top of a scrolled page.
      // Probe anchor starts to avoid returning text from previous pages.
      let wordStart = -1
      for (const { start, end } of anchorOffsets(content)) {
        range.setStart(node, start)
        range.setEnd(node, end)
        if (Array.from(range.getClientRects()).some(visible)) { wordStart = start; break }
      }
      if (wordStart < 0) continue
      offset = wordStart
    }
    const section = node.parentElement.closest(block)
    if (text && section !== previousBlock && content.trim()) text = text + '\n'
    previousBlock = section
    const part = content.slice(offset, offset + excerptLimit - text.length)
    if (!part) continue
    parts.push({ node, first: text.length, length: part.length, offset })
    text += part
  }
  if (!text.trim()) return undefined
  return { text, label, locatorAt: (start, end) => {
    while (start < end && /\s/.test(text[start])) start++
    while (end > start && /\s/.test(text[end - 1])) end--
    if (start >= end) return undefined
    const first = parts.find((segment) => segment.first <= start && start < segment.first + segment.length)
    const last = parts.find((segment) => segment.first < end && end <= segment.first + segment.length)
    if (!first?.node.isConnected || !last?.node.isConnected) return undefined
    const selection = doc.createRange()
    selection.setStart(first.node, first.offset + start - first.first)
    selection.setEnd(last.node, last.offset + end - last.first)
    return rangeAnchor(locator, selection) ?? undefined
  } }
}
