// What the footer says about the place in the book (B4.5), and how long a chapter is in Contents
// (B4.4). The app has the same rules (app/lib/reader/reading_place.dart); their cases are in
// design/reading-tools.json.

import type { BookDetail } from '../api'

type Span = { startPosition: number; pages: number; level: number }
export type PlaceBook = {
  pageCount: number
  wordCount: number
  wordsPerMinute: number
  /** Comics, PDFs and fixed layouts: pages to look at, not prose with a reading time. */
  countsPages: boolean
  chapters: readonly Span[]
}
export const footerChoices = ['pages', 'chapter', 'book', 'percent', 'none'] as const
export type FooterChoice = typeof footerChoices[number]

export function placeBook(book: BookDetail, pageCount = book.pageCount): PlaceBook {
  return {
    pageCount, wordCount: book.wordCount ?? 0, wordsPerMinute: book.wordsPerMinute ?? 250,
    countsPages: book.format !== 'epub' || book.layout === 'fixed', chapters: book.contents ?? [],
  }
}

function minutes(book: PlaceBook, pages: number) {
  if (book.countsPages || book.wordCount <= 0 || book.pageCount <= 0) return
  return Math.ceil(pages * book.wordCount / book.pageCount / (book.wordsPerMinute || 250))
}

export function duration(minutes: number) {
  const hours = Math.floor(minutes / 60)
  return [hours && `${hours} h`, (minutes % 60 || !hours) && `${minutes % 60} min`].filter(Boolean).join(' ')
}

/** Minutes to the end of the chapter, not the section within it. */
function chapterMinutes(book: PlaceBook, page: number) {
  const chapter = book.chapters.findLast((c) => c.level === 0 && c.pages > 0 && c.startPosition <= page)
  return chapter && minutes(book, Math.max(0, chapter.startPosition + chapter.pages - page))
}

/** What a tap goes through on this page, in order. */
export function footerOffered(book: PlaceBook, page: number): FooterChoice[] {
  return footerChoices.filter((choice) => choice === 'chapter' ? chapterMinutes(book, page) !== undefined
    : choice !== 'book' || minutes(book, 1) !== undefined)
}

export function footerShown(book: PlaceBook, page: number, choice?: FooterChoice): FooterChoice {
  const wanted = choice ?? (book.countsPages ? 'pages' : 'chapter')
  return footerOffered(book, page).includes(wanted) ? wanted : 'pages'
}

export function nextFooter(book: PlaceBook, page: number, choice?: FooterChoice): FooterChoice {
  const offered = footerOffered(book, page)
  return offered[(offered.indexOf(footerShown(book, page, choice)) + 1) % offered.length]
}

export function footerText(book: PlaceBook, page: number, progress: number, choice?: FooterChoice) {
  const left = Math.max(0, book.pageCount - page)
  switch (footerShown(book, page, choice)) {
    case 'chapter': return `${duration(chapterMinutes(book, page)!)} left in chapter`
    case 'book': return `${duration(minutes(book, left + 1)!)} left in book`
    case 'percent': return `${Math.round(Math.max(0, Math.min(1, progress)) * 100)}%`
    case 'none': return ''
    default: return left === 1 ? '1 page left' : `${left} pages left`
  }
}

export const pagesText = (pages: number) => pages === 1 ? '1 p.' : `${pages} pp.`

/** A chapter's time to read, or its pages where there is no such time. */
export function chapterLength(book: PlaceBook, pages: number) {
  if (pages <= 0) return ''
  const time = minutes(book, pages)
  return time !== undefined ? duration(time) : pagesText(pages)
}

const footerKey = 'monterrey.reader.footer'

export function savedFooter(): FooterChoice | undefined {
  try {
    const value = localStorage.getItem(footerKey)
    return footerChoices.find((choice) => choice === value)
  } catch { return undefined }
}

export function saveFooter(choice: FooterChoice) {
  try { localStorage.setItem(footerKey, choice) } catch { /* this visit only */ }
}
