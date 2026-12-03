import { describe, expect, it } from 'vitest'
import { comicGroups, type ComicPage } from './comicPages'
import { comicPairs, epubColumns } from './spreads'

const page = (index: number, spread = false): ComicPage =>
  ({ index, width: spread ? 2000 : 1000, height: 1500, spread, url: `/p/${index}` })

describe('epubColumns', () => {
  it('shows two pages in landscape on Auto', () => {
    expect(epubColumns(0, true, false)).toBe(2)
    expect(epubColumns(0, false, false)).toBe(1)
  })
  it('keeps a fixed choice', () => {
    expect(epubColumns(1, true, false)).toBe(1)
    expect(epubColumns(2, false, false)).toBe(2)
  })
  it('never splits the scrolled layout', () => {
    expect(epubColumns(2, true, true)).toBe(1)
    expect(epubColumns(0, true, true)).toBe(1)
  })
})

describe('comicPairs', () => {
  it('pairs on Auto only in landscape', () => {
    expect(comicPairs('auto', true, 1180)).toBe(true)
    expect(comicPairs('auto', false, 820)).toBe(false)
  })
  it('follows a fixed choice, but not on narrow screens', () => {
    expect(comicPairs('spread', false, 820)).toBe(true)
    expect(comicPairs('spread', true, 600)).toBe(false)
    expect(comicPairs('single', true, 1180)).toBe(false)
    expect(comicPairs('scroll', true, 1180)).toBe(false)
  })
})

describe('comicGroups', () => {
  it('shows the cover alone, then pairs', () => {
    expect(comicGroups([0, 1, 2, 3, 4].map((i) => page(i)), true)).toEqual([[0], [1, 2], [3, 4]])
  })
  it('shows a double-page spread alone and pairs again after it', () => {
    const pages = [page(0), page(1), page(2, true), page(3), page(4), page(5)]
    expect(comicGroups(pages, true)).toEqual([[0], [1], [2], [3, 4], [5]])
  })
  it('shows every page alone without pairs', () => {
    expect(comicGroups([0, 1, 2].map((i) => page(i)), false)).toEqual([[0], [1], [2]])
  })
})
