// Page numbers as the book prints them (B4.1): a PDF's page labels or an EPUB's page list. The
// app has the same rules (app/lib/reader/print_page_list.dart and go_to_page.dart); their cases
// are in design/reading-tools.json.
import { splitHref } from './footnotes'

/** The ids that start on the screen, how many of them come before any other text, and the
 * nearest ids before the screen (`more` when there were too many to list). */
export type ScreenReport = { on: string[]; clear: number; before: string[]; more: boolean }
export type PageListEntry = { href: string; title?: string }

/** Where each page of the print edition starts in an EPUB. */
export class PrintPageList {
  readonly labels: string[]
  private readonly order = new Map<string, number>()
  /** By file, then by id in it ('' for the file's own start): the page. */
  private readonly starts = new Map<number, Map<string, number>>()

  constructor(pages: PageListEntry[], files: string[]) {
    this.labels = pages.map((page) => (page.title ?? '').trim())
    files.forEach((file, i) => {
      const [path] = splitHref(file)
      if (!this.order.has(path)) this.order.set(path, i)
    })
    pages.forEach((page, i) => {
      const [file, id] = splitHref(page.href)
      const at = this.order.get(file)
      if (!this.labels[i] || at === undefined) return
      const starts = this.starts.get(at) ?? new Map<string, number>()
      this.starts.set(at, starts)
      if (!starts.has(id)) starts.set(id, i)
    })
  }

  get isEmpty() { return this.starts.size === 0 }

  /** The ids in a file where a printed page starts. */
  idsIn(href: string) {
    const file = this.order.get(splitHref(href)[0])
    return [...(file === undefined ? undefined : this.starts.get(file))?.keys() ?? []].filter(Boolean)
  }

  /** The printed page or pages on the screen, such as "213" or "213–214", when that's known. */
  onScreen(href: string, report?: ScreenReport): string | undefined {
    const file = this.order.get(splitHref(href)[0])
    if (file === undefined) return
    const starts = this.starts.get(file) ?? new Map<string, number>()
    // Text before a file's first page is still on the last page of the files before it.
    const carried = starts.get('') ?? this.lastBefore(file)
    if ([...starts.keys()].every((id) => !id)) return this.label(carried, carried)
    if (!report) return
    const known = report.before.find((id) => starts.has(id))
    const before = known !== undefined ? starts.get(known) : report.more ? undefined : carried
    const first = report.on.findIndex((id) => starts.has(id))
    if (first < 0) return this.label(before, before)
    const last = report.on.findLast((id) => starts.has(id))!
    const start = starts.get(report.on[first])
    return this.label(first < report.clear ? start : before ?? start, starts.get(last))
  }

  /** A fixed-layout book's printed page: its files are its pages. */
  ofFile(href: string): string | undefined {
    const file = this.order.get(splitHref(href)[0])
    const here = [...(file === undefined ? undefined : this.starts.get(file))?.values() ?? []]
    return this.label(here[0], here.at(-1))
  }

  private lastBefore(file: number) {
    const nearest = [...this.starts.keys()].filter((at) => at < file).reduce((a, b) => Math.max(a, b), -1)
    return [...this.starts.get(nearest)?.values() ?? []].at(-1)
  }

  private label(from?: number, to?: number) {
    if (from === undefined || to === undefined) return
    const a = this.labels[from], b = this.labels[to]
    return a === b ? a : `${a}–${b}`
  }
}

/** What Go to page can find: `labels` has one entry per printed place, `pages` counts the file's. */
export type PrintedPages = { labels: readonly string[]; pages: number }
/** The index into the labels of a printed number, or a page of the file, from 1. */
export type FoundPage = { index: number } | { page: number }

export function findPage({ labels, pages }: PrintedPages, input: string): FoundPage | undefined {
  const wanted = input.trim().toLowerCase()
  if (!wanted) return
  const index = labels.findIndex((label) => label.trim().toLowerCase() === wanted)
  if (index >= 0) return { index }
  const page = /^[0-9]+$/.test(wanted) ? Number(wanted) : 0
  return !labels.length && page >= 1 && page <= pages ? { page } : undefined
}

export function pagesHint({ labels, pages }: PrintedPages) {
  if (!labels.length) return `1 to ${pages}`
  const last = labels.at(-1)
  return labels[0] === last ? last : `${labels[0]} to ${last}, as printed`
}

/** The labels of a book with one per page, or none when they only repeat the page's number. */
export function pageLabels(labels: readonly string[] | null | undefined, pages: number): readonly string[] {
  return labels?.length === pages && labels.some((label, i) => label !== String(i + 1)) ? labels : []
}
