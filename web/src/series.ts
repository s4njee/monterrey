// A series page's sections, labels and gaps (design/series-page.json).
import type { BookSummary, LibraryKind } from './api'

type Numbered = Pick<BookSummary, 'title' | 'volume' | 'chapter' | 'special' | 'seriesIndex'>

export type Section<T> = { name: string; books: T[] }

/** The section a book of a series is listed in. */
export function sectionOf(book: Numbered, kind: LibraryKind) {
  if (book.special) return 'Specials'
  if (kind === 'books') return 'Books'
  if (book.volume != null && book.chapter == null) return 'Volumes'
  return kind === 'manga' ? 'Chapters' : 'Issues'
}

/** Books already in reading order, in the sections they come in. */
export function sectionsOf<T extends Numbered>(books: T[], kind: LibraryKind): Section<T>[] {
  const sections: Section<T>[] = []
  for (const book of books) {
    const name = sectionOf(book, kind)
    const section = sections.find((s) => s.name === name)
    if (section) section.books.push(book)
    else sections.push({ name, books: [book] })
  }
  return sections
}

/** A book's short name in its series: "Vol. 2", "Ch. 14.5", "#183", or its title. */
export function seriesLabel(book: Numbered, kind: LibraryKind) {
  if (book.special || kind === 'books') return book.title
  if (book.chapter != null) return `Ch. ${book.chapter}`
  if (book.volume != null) return `Vol. ${book.volume}`
  if (book.seriesIndex != null) return `#${book.seriesIndex}`
  return book.title
}

const mostRanges = 6

/** "You have 1–12 and 14" when whole numbers are missing in between, else "". */
export function haveText(numbers: (number | undefined)[]) {
  const whole = [...new Set(numbers.filter((n) => n != null && Number.isInteger(n)) as number[])].sort((a, b) => a - b)
  const ranges: [number, number][] = []
  for (const n of whole) {
    const last = ranges.at(-1)
    if (last && n === last[1] + 1) last[1] = n
    else ranges.push([n, n])
  }
  if (ranges.length < 2) return ''
  if (ranges.length > mostRanges) return `You have ${whole.length} of ${whole[0]}–${whole.at(-1)}`
  const text = ranges.map(([a, b]) => a === b ? `${a}` : `${a}–${b}`)
  return `You have ${text.slice(0, -1).join(', ')} and ${text.at(-1)}`
}

/** "2 of 12 read", "Finished" or "12 books". */
export function readCount(series: { books: number; finished: number; kind: LibraryKind }) {
  if (series.finished >= series.books) return 'Finished'
  if (series.finished > 0) return `${series.finished} of ${series.books} read`
  return `${series.books} ${series.books === 1 ? 'book' : 'books'}`
}

export function seriesYears(series: { firstYear?: number; lastYear?: number }) {
  if (!series.firstYear) return ''
  return series.lastYear && series.lastYear !== series.firstYear ? `${series.firstYear}–${series.lastYear}` : `${series.firstYear}`
}
