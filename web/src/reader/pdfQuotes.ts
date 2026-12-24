import { createContext } from 'react'
import type { NoteRecord } from './notes'
import type { PdfMark } from './pdfHighlights'
import type { TextOffset } from './quotes'

/** The highlights to draw on a PDF's pages (B6.5), and those that still need their boxes. */
export const PdfMarks = createContext<{
  pages: ReadonlyMap<number, PdfMark[]>; dark: boolean
  /** The one gone to from a list. */
  focused?: string
  /** Quotes an earlier desktop version kept by their place in the page's text (B7.6), by page. */
  unplaced: ReadonlyMap<number, NoteRecord[]>
  total: number
  place: (record: NoteRecord, locator: unknown) => void
} | undefined>(undefined)

export function pdfTextRange(divs: HTMLElement[], { first, last }: { first: TextOffset; last: TextOffset }) {
  const start = divs[first.item]?.firstChild
  const end = divs[last.item]?.firstChild
  if (!(start instanceof Text) || !(end instanceof Text) || !start.isConnected || !end.isConnected
    || first.offset > start.length || last.offset > end.length) return
  const range = start.ownerDocument.createRange()
  range.setStart(start, first.offset)
  range.setEnd(end, last.offset)
  return range
}
