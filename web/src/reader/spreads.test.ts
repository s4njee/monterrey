import { describe, expect, it } from 'vitest'
import spec from '../../../design/spreads.json'
import { comicGroups, type ComicLayout, type ComicPage } from './comicPages'
import { comicPairs, displayOrder, epubColumns, PAIRED_MIN_WIDTH, SPREAD_MIN_WIDTH, SPREAD_QUERY, spreadWindow } from './spreads'

// The cases are shared with the app (app/test/spreads_test.dart).
const choices = { auto: 0, one: 1, two: 2 } as const

describe('the shared window rule', () => {
  it('uses the spec’s widths', () => {
    expect(SPREAD_MIN_WIDTH).toBe(spec.window.minWidth)
    expect(PAIRED_MIN_WIDTH).toBe(spec.window.minPairedWidth)
    expect(SPREAD_QUERY).toBe(`(orientation: landscape) and (min-width: ${spec.window.minWidth}px)`)
  })
  for (const c of spec.spreadWindow) {
    it(c.name, () => expect(spreadWindow(c.width, c.height)).toBe(c.spread))
  }
})

describe('epubColumns', () => {
  for (const c of spec.epubColumns) {
    it(c.name, () => expect(epubColumns(choices[c.choice as keyof typeof choices], c.spreadWindow, c.scroll)).toBe(c.columns))
  }
})

describe('comicPairs', () => {
  for (const c of spec.comicPairs) {
    it(c.name, () => expect(comicPairs(c.layout as ComicLayout, c.spreadWindow, c.width)).toBe(c.pairs))
  }
})

describe('comicGroups', () => {
  for (const c of spec.comicGroups) {
    const pages = c.spreads.map((spread, index): ComicPage =>
      ({ index, width: spread ? 2000 : 1000, height: 1500, spread, url: `/p/${index}` }))
    it(c.name, () => expect(comicGroups(pages, c.pairs)).toEqual(c.groups))
  }
})

describe('displayOrder', () => {
  for (const c of spec.displayOrder) {
    it(c.name, () => expect(displayOrder(c.group, c.rtl)).toEqual(c.order))
  }
})
