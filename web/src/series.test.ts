import { describe, expect, it } from 'vitest'
import spec from '../../design/series-page.json'
import type { LibraryKind } from './api'
import { haveText, readCount, sectionOf, sectionsOf, seriesLabel, seriesYears } from './series'

describe('a series page', () => {
  it.each(spec.labels)('labels $book.title', ({ kind, book, label, section }) => {
    expect(seriesLabel(book, kind as LibraryKind)).toBe(label)
    expect(sectionOf(book, kind as LibraryKind)).toBe(section)
  })

  it.each(spec.have)('says what of $numbers it has', ({ numbers, text }) => {
    expect(haveText(numbers)).toBe(text)
  })

  it('keeps sections in the order they come', () => {
    const books = [{ title: 'v1', volume: 1 }, { title: 'c9', chapter: 9 }, { title: 'x', special: true }, { title: 'c10', chapter: 10 }]
    expect(sectionsOf(books, 'manga').map((s) => [s.name, s.books.length])).toEqual([['Volumes', 1], ['Chapters', 2], ['Specials', 1]])
  })

  it('counts and dates', () => {
    expect(readCount({ books: 1, finished: 0, kind: 'comics' })).toBe('1 book')
    expect(readCount({ books: 12, finished: 2, kind: 'comics' })).toBe('2 of 12 read')
    expect(readCount({ books: 12, finished: 12, kind: 'comics' })).toBe('Finished')
    expect(seriesYears({ firstYear: 1963, lastYear: 1970 })).toBe('1963–1970')
    expect(seriesYears({ firstYear: 1963, lastYear: 1963 })).toBe('1963')
  })
})
