import { createContext } from 'react'
import type { PdfMark } from './pdfHighlights'
import type { PdfQuoteAnchor, Quote, QuoteInput, TextOffset } from './quotes'

/** The synced highlights to draw on a PDF's pages (B6.5). */
export const PdfMarks = createContext<{ pages: ReadonlyMap<number, PdfMark[]>; dark: boolean } | undefined>(undefined)
export const PdfQuotes = createContext<{ pages: ReadonlyMap<number, Quote[]>; focused?: string } | undefined>(undefined)

function position(root: Element, node: Node, offset: number): TextOffset | undefined {
  const parent = node.nodeType === Node.ELEMENT_NODE ? node as Element : node.parentElement
  const item = parent?.closest('[data-quote-item]')
  const index = item?.getAttribute('data-quote-item')
  if (!item || !root.contains(item) || index == null) return
  const preceding = root.ownerDocument.createRange()
  preceding.selectNodeContents(item)
  preceding.setEnd(node, offset)
  return { item: Number(index), offset: preceding.toString().length }
}

export function pdfQuoteAt(root: Element, range: Range): QuoteInput | undefined {
  const page = Number(root.getAttribute('data-quote-page'))
  if (!Number.isInteger(page) || page < 1 || !root.contains(range.commonAncestorContainer)) return
  const text = range.toString()
  const first = position(root, range.startContainer, range.startOffset)
  const last = position(root, range.endContainer, range.endOffset)
  if (!text.trim() || !first || !last || first.item > last.item || (first.item === last.item && first.offset >= last.offset)) return
  return { text, anchor: { format: 'pdf', page, first, last } }
}

export function pdfQuoteRange(divs: HTMLElement[], anchor: PdfQuoteAnchor) {
  const start = divs[anchor.first.item]?.firstChild
  const end = divs[anchor.last.item]?.firstChild
  if (!(start instanceof Text) || !(end instanceof Text) || !start.isConnected || !end.isConnected
    || anchor.first.offset > start.length || anchor.last.offset > end.length) return
  const range = start.ownerDocument.createRange()
  range.setStart(start, anchor.first.offset)
  range.setEnd(end, anchor.last.offset)
  return range
}
