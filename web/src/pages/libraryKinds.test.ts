import { describe, expect, it } from 'vitest'
import { excludeLines, guessKind, libraryFormats, overlaps, settingsSummary, suggestedName, usualFormats } from './libraryKinds'

describe('guessKind', () => {
  it('reads a kind from the folder path', () => {
    expect(guessKind('/Manga')).toBe('manga')
    expect(guessKind('/media/Manhwa/Solo')).toBe('manga')
    expect(guessKind('/Comics/Marvel')).toBe('comics')
    expect(guessKind('/Graphic Novels')).toBe('comics')
    expect(guessKind('/Novels')).toBe('books')
    expect(guessKind('')).toBe('books')
  })
})

describe('overlaps', () => {
  it('sees a folder inside another, but not one with a longer name', () => {
    expect(overlaps('/books/Comics', '/books/Comics/DC')).toBe(true)
    expect(overlaps('/books/Comics/DC', '/books/Comics')).toBe(true)
    expect(overlaps('/books/Comics', '/books/Comics')).toBe(true)
    expect(overlaps('/books/Comics', '/books/Comics 2')).toBe(false)
    expect(overlaps('/', '/books')).toBe(true)
  })
})

describe('settingsSummary', () => {
  const plain = { formats: [], exclude: [], watch: true, onHome: true, inSearch: true, scanInterval: -1 }
  it('says nothing for the defaults', () => {
    expect(settingsSummary(plain)).toBe('')
    expect(settingsSummary({ ...plain, formats: usualFormats })).toBe('')
    expect(settingsSummary({ ...plain, formats: libraryFormats.map((f) => f.value) })).toBe('Lists text files')
    expect(settingsSummary({ ...plain, formats: ['epub', 'kindle'] })).toBe('EPUB, Kindle and FB2 only')
  })
  it('names what is different', () => {
    expect(settingsSummary({ formats: ['cbr', 'cbz'], exclude: ['Extras'], watch: false, onHome: false, inSearch: false, scanInterval: 3600 }))
      .toBe('CBZ, CBR only · 1 exclude pattern · Not watched · Scanned every hour · Not on Home · Not in search')
  })
})

describe('excludeLines', () => {
  it('drops blanks and repeats', () => {
    expect(excludeLines(' Extras \n\n*.tmp\nExtras')).toEqual(['Extras', '*.tmp'])
  })
})

describe('suggestedName', () => {
  it('names a library after its folder, or the folder holding its folders', () => {
    expect(suggestedName([])).toBe('')
    expect(suggestedName(['/books/Comics/Marvel'])).toBe('Marvel')
    expect(suggestedName(['/books/Comics/Marvel', '/books/Comics/DC'])).toBe('Comics')
    expect(suggestedName(['/books/Comics/Marvel', '/books/Comics/Marvel 2'])).toBe('Comics')
    expect(suggestedName(['/a', '/b'])).toBe('')
  })
})
