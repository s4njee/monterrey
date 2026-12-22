import { describe, expect, it } from 'vitest'
import spec from '../../../design/spreads.json'
import { comicGroups, type ComicLayout, type ComicPage } from './comicPages'
import { comicPairs, displayOrder, epubColumns, PAIRED_MIN_WIDTH, isWebtoon, shiftAt, SPREAD_MIN_WIDTH, SPREAD_QUERY, spreadWindow, stripWidth, TEXT_SPREAD_MIN_WIDTH, TEXT_SPREAD_QUERY, textSpreadWindow, wideParts, type StripWidth, type WidePages } from './spreads'

// The cases are shared with the app (app/test/spreads_test.dart).
const choices = { auto: 0, one: 1, two: 2 } as const

describe('the shared window rule', () => {
  it('uses the spec’s widths', () => {
    expect(SPREAD_MIN_WIDTH).toBe(spec.window.minWidth)
    expect(PAIRED_MIN_WIDTH).toBe(spec.window.minPairedWidth)
    expect(SPREAD_QUERY).toBe(`(orientation: landscape) and (min-width: ${spec.window.minWidth}px)`)
    expect(TEXT_SPREAD_MIN_WIDTH).toBe(spec.window.minTextWidth)
    expect(TEXT_SPREAD_QUERY).toBe(`(orientation: landscape) and (min-width: ${spec.window.minTextWidth}px)`)
  })
  for (const c of spec.textSpreadWindow) {
    it(`text: ${c.name}`, () => expect(textSpreadWindow(c.width, c.height)).toBe(c.spread))
  }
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
    it(c.name, () => expect(comicGroups(pages, c.pairs, false, 'shifts' in c ? c.shifts : [])).toEqual(c.groups))
  }
})

describe('displayOrder', () => {
  for (const c of spec.displayOrder) {
    it(c.name, () => expect(displayOrder(c.group, c.rtl)).toEqual(c.order))
  }
})

describe('shiftAt', () => {
  type Case = { name: string; shifts: number[]; page: number; result: number[] }
  for (const c of spec.shiftAt.filter((c) => 'name' in c) as Case[]) {
    it(c.name, () => expect(shiftAt(c.shifts, c.page)).toEqual(c.result))
  }
})

describe('wideParts', () => {
  type Case = { name: string; spread: boolean; pairs: boolean; wide: WidePages; rtl: boolean; parts: string[] }
  for (const c of spec.wideParts.filter((c) => 'name' in c) as Case[]) {
    it(c.name, () => expect(wideParts(c.spread, c.pairs, c.wide, c.rtl)).toEqual(c.parts))
  }
})

describe('isWebtoon', () => {
  type Case = { name: string; pages: number[][]; webtoon: boolean }
  for (const c of spec.webtoon.filter((c) => 'name' in c) as Case[]) {
    it(c.name, () => expect(isWebtoon(c.pages.map(([width, height]) => ({ width, height })))).toBe(c.webtoon))
  }
})

describe('stripWidth', () => {
  type Case = { name: string; chosen: StripWidth | null; spreadWindow: boolean; strip: number }
  for (const c of spec.stripWidth.filter((c) => 'name' in c) as Case[]) {
    it(c.name, () => expect(stripWidth(c.chosen ?? undefined, c.spreadWindow)).toBe(c.strip))
  }
})
