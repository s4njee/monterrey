// A book's date as a reader sees it: a comic's cover month and year ("Jun 1974"),
// else the year (backlog-desktop.md PAR-1, backlog-comics C3.5).

export function coverDate(book: { year?: number | null; month?: number | null }, locale?: string) {
  if (!book.year) return ''
  if (!book.month || book.month < 1 || book.month > 12) return String(book.year)
  return new Intl.DateTimeFormat(locale, { month: 'short', year: 'numeric', timeZone: 'UTC' })
    .format(new Date(Date.UTC(book.year, book.month - 1, 15)))
}
