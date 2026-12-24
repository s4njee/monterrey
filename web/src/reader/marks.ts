// Bookmarks and page notes, in every format (B4.2). They sync as `mark` changes. Whether one is on
// the page being shown is the app's rule too (app/lib/data/reading_marks.dart); the cases are in
// design/reading-tools.json.
import type { Chapter, ReadingLocator } from '../api'
import { splitHref } from './footnotes'

export type MarkKind = 'bookmark' | 'pageNote'
/** `note` is a page note's text, or a bookmark's name. */
export type MarkValue = { kind?: MarkKind; locator?: ReadingLocator; note?: string; tags?: string[]; createdAt?: number; deleted?: boolean }
export type MarkRecord = { id: string; updatedAt: number; value: MarkValue }
export type Mark = { id: string; updatedAt: number; kind: MarkKind; locator: ReadingLocator; note: string; tags?: string[]; createdAt: number }

/** The page being shown: page numbers for comics, PDFs and fixed layouts; otherwise a file and
 * how far through it the screen starts and ends. */
export type ShownPage = { positions: readonly number[] } | { href: string; start: number; end: number }

/** Room for rounding in a place saved by another client. */
const nearly = 0.0005

export function markShown(page: ShownPage | undefined, locator: ReadingLocator) {
  if (!page) return false
  if ('positions' in page) return page.positions.includes(locator.locations?.position ?? 0)
  if (splitHref(locator.href)[0] !== splitHref(page.href)[0]) return false
  const at = locator.locations?.progression ?? 0
  return at >= page.start - nearly && (at < page.end - nearly || page.end >= 1)
}

/** What can be shown of the records, newest first. */
export function liveMarks(records: readonly MarkRecord[]): Mark[] {
  return records.flatMap(({ id, updatedAt, value }) =>
    value.deleted || !value.locator?.href || (value.kind !== 'bookmark' && value.kind !== 'pageNote') ? []
      : [{ id, updatedAt, kind: value.kind, locator: value.locator, note: value.note ?? '', tags: value.tags, createdAt: value.createdAt ?? updatedAt }])
    .sort((a, b) => b.createdAt - a.createdAt)
}

/** "Page 14 · Chapter 2", by the number the book prints when it has one per page. */
export function markPlace(locator: ReadingLocator, chapters: readonly Chapter[], labels: readonly string[]) {
  const position = locator.locations?.position
  if (!position) return locator.title?.trim() || 'Saved position'
  const chapter = chapters.findLast((c) => c.pages > 0 && c.startPosition <= position)?.title || locator.title?.trim()
  const page = `Page ${labels[position - 1] ?? position}`
  return chapter ? `${page} · ${chapter}` : page
}
