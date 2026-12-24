import type { ReadingLocator } from '../api'
import type { NoteRecord } from './notes'
import { pdfLocator } from './pdfLocator'
import { textOffsets } from './quotes'

/** A line's box on a page: [left, top, right, bottom] as fractions of the whole page, cropped or not. */
export type LineBox = [number, number, number, number]
export type PdfHighlightLocator = ReadingLocator & {
  locations: { rects: LineBox[] }
  text: { before: string; highlight: string; after: string }
}
export type PdfMark = { record: NoteRecord; rects: LineBox[] }

const context = 100
const mostLines = 200
const tidy = (n: number) => Math.round(Math.min(1, Math.max(0, n)) * 1e5) / 1e5

/** Joins the boxes of words on one line, so a highlight isn't striped and stays small to sync. */
export function lineBoxes(boxes: LineBox[]): LineBox[] {
  const lines: LineBox[] = []
  for (const box of boxes) {
    if (box[2] - box[0] <= 0 || box[3] - box[1] <= 0) continue
    const last = lines.at(-1)
    const overlap = last ? Math.min(last[3], box[3]) - Math.max(last[1], box[1]) : 0
    // The same line: level with the last box, and next to it rather than in another column.
    if (last && overlap > 0.5 * Math.min(last[3] - last[1], box[3] - box[1]) && box[0] < last[2] + 0.02 && box[2] > last[0] - 0.02) {
      lines[lines.length - 1] = [Math.min(last[0], box[0]), Math.min(last[1], box[1]), Math.max(last[2], box[2]), Math.max(last[3], box[3])]
    } else lines.push(box)
  }
  return lines.slice(0, mostLines).map((line) => line.map(tidy) as LineBox)
}

/** Where selected text is, for a highlight every client can place: the page, the lines' boxes and the words around it.
 * `root` is the page's text layer. Undefined when the selection isn't all on that page. */
export function pdfHighlightAt(root: Element, range: Range, total: number): PdfHighlightLocator | undefined {
  const page = Number(root.getAttribute('data-quote-page'))
  if (!Number.isInteger(page) || page < 1 || !root.contains(range.commonAncestorContainer)) return undefined
  const highlight = pageWords(range)
  if (!highlight.trim()) return undefined
  const sheet = root.getBoundingClientRect()
  if (!sheet.width || !sheet.height) return undefined
  const rects = lineBoxes([...range.getClientRects()].map((r) => [(r.left - sheet.left) / sheet.width,
    (r.top - sheet.top) / sheet.height, (r.right - sheet.left) / sheet.width, (r.bottom - sheet.top) / sheet.height]))
  if (!rects.length) return undefined
  const before = document.createRange()
  before.selectNodeContents(root)
  before.setEnd(range.startContainer, range.startOffset)
  const after = document.createRange()
  after.selectNodeContents(root)
  after.setStart(range.endContainer, range.endOffset)
  const place = pdfLocator(page - 1, total)
  return {
    ...place, locations: { ...place.locations, rects },
    text: { before: pageWords(before).slice(-context), highlight, after: pageWords(after).slice(0, context) },
  }
}

/** A range's text with a space where one line of the text layer ends and the next begins. */
function pageWords(range: Range) {
  const holder = range.cloneContents()
  for (const br of holder.querySelectorAll('br')) br.replaceWith('\n')
  return (holder.textContent ?? '').replace(/-\n(?=\p{Ll})/gu, '').replace(/\s*\n\s*/g, ' ')
}

/** The lines to draw for a highlight from any client; none when it only names its page. */
export function highlightRects(locator: unknown): LineBox[] {
  const rects = (locator as { locations?: { rects?: unknown } } | undefined)?.locations?.rects
  if (!Array.isArray(rects)) return []
  return rects.slice(0, mostLines).filter((r): r is LineBox => Array.isArray(r) && r.length === 4 &&
    r.every((n) => typeof n === 'number' && n >= 0 && n <= 1) && r[2] > r[0] && r[3] > r[1])
}

export const highlightPage = (locator: unknown) =>
  Number((locator as { locations?: { position?: unknown } } | undefined)?.locations?.position) || 0

/** The marks to draw, by page. */
export function pageMarks(records: NoteRecord[]): Map<number, PdfMark[]> {
  const pages = new Map<number, PdfMark[]>()
  for (const record of records) {
    if (record.value.deleted) continue
    const page = highlightPage(record.value.locator), rects = highlightRects(record.value.locator)
    if (page < 1 || !rects.length) continue
    pages.set(page, [...(pages.get(page) ?? []), { record, rects }])
  }
  return pages
}

/** The highlights without boxes that the page's text can give them, by page. */
export function unplacedMarks(records: NoteRecord[]): Map<number, NoteRecord[]> {
  const pages = new Map<number, NoteRecord[]>()
  for (const record of records) {
    const { deleted, locator } = record.value
    if (deleted || highlightRects(locator).length || !textOffsets(locator)) continue
    const page = highlightPage(locator)
    pages.set(page, [...(pages.get(page) ?? []), record])
  }
  return pages
}

/** The mark at a point of a page, the smallest when they overlap. */
export function markAt(marks: PdfMark[] | undefined, x: number, y: number): PdfMark | undefined {
  const size = (mark: PdfMark) => mark.rects.reduce((sum, [l, t, r, b]) => sum + (r - l) * (b - t), 0)
  // The gap between two lines is part of it too.
  const near = (t: number, b: number) => (b - t) * 0.3
  return marks?.filter(({ rects }) => rects.some(([l, t, r, b]) => x >= l && x <= r && y >= t - near(t, b) && y <= b + near(t, b)))
    .sort((a, b) => size(a) - size(b))[0]
}
