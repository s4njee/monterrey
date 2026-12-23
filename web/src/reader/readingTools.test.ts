// @vitest-environment jsdom
import { describe, expect, it } from 'vitest'
import spec from '../../../design/reading-tools.json'
import type { ReadingLocator } from '../api'
import { footnoteIn, parseMarkup } from './footnotes'
import { arrive, leave } from './jumpBack'
import { liveMarks, markPlace, markShown, type ShownPage } from './marks'
import { chapterLength, footerOffered, footerShown, footerText, nextFooter, type FooterChoice, type PlaceBook } from './readingPlace'
import { findPage, pageLabels, pagesHint, PrintPageList } from './printedPages'

// The cases are shared with the app (app/test/reading_tools_test.dart).
describe('footnotes', () => {
  for (const c of spec.footnotes.cases) {
    it(c.name, () => {
      const source = 'source' in c && c.source ? parseMarkup(c.source) : undefined
      expect(footnoteIn(parseMarkup(c.target), c.targetHref, source) ?? null).toBe(c.note)
    })
  }
})

describe('jump back', () => {
  type Step = { left?: number; arrived?: number; back?: number | null; target?: number }
  const same = (a: number, b: number) => a === b
  for (const c of spec.jumpBack.cases) {
    it(c.name, () => {
      let places: readonly number[] = []
      for (const step of c.steps as Step[]) {
        if (step.left !== undefined) places = leave(places, step.left, same, 'limit' in c ? c.limit : spec.jumpBack.limit)
        else if (step.arrived !== undefined) places = arrive(places, step.arrived, same)
        else if (step.target !== undefined) expect(places.at(-1)).toBe(step.target)
        else {
          expect(places.at(-1) ?? null).toBe(step.back)
          places = places.slice(0, -1)
        }
      }
    })
  }
})

describe('printed pages', () => {
  const { pages, files, labels, onScreen, ofFile } = spec.printedPages
  const list = new PrintPageList(pages.map(([href, title]) => ({ href, title })), files)
  it('are as printed', () => {
    expect(list.labels).toEqual(labels)
    expect(list.isEmpty).toBe(false)
    expect(list.idsIn('OEBPS/one.xhtml')).toEqual(['p1', 'p2', 'p3'])
    expect(new PrintPageList([], []).isEmpty).toBe(true)
  })
  for (const c of onScreen) {
    it(c.name, () => expect(list.onScreen(`OEBPS/${c.file}.xhtml`, 'report' in c ? c.report : undefined) ?? null).toBe(c.label))
  }
  for (const c of ofFile) {
    it(c.name, () => expect(list.ofFile(`OEBPS/${c.file}.xhtml`) ?? null).toBe(c.label))
  }
})

describe('go to page', () => {
  for (const c of spec.goToPage.cases) {
    it(c.name, () => {
      expect(pagesHint(c)).toBe(c.hint)
      for (const [input, found] of Object.entries(c.find)) expect(findPage(c, input) ?? null).toEqual(found)
    })
  }
  it('accepts only whole numbers in the file', () => {
    const pages = { labels: [], pages: 12 }
    expect([' 1 ', '05', '12'].map((value) => findPage(pages, value))).toEqual([{ page: 1 }, { page: 5 }, { page: 12 }])
    for (const value of ['-1', '13', '1.0', '2e0', '2a', '9007199254740999']) expect(findPage(pages, value)).toBeUndefined()
  })
  it('drops labels that only repeat the page numbers', () => {
    expect(pageLabels(['1', '2'], 2)).toEqual([])
    expect(pageLabels(['i', '2'], 2)).toEqual(['i', '2'])
    expect(pageLabels(['i'], 2)).toEqual([])
    expect(pageLabels(null, 2)).toEqual([])
  })
})

describe('marks on the page', () => {
  for (const c of spec.marks.cases) {
    it(c.name, () => expect(markShown(c.page as ShownPage, c.locator as ReadingLocator)).toBe(c.shown))
  }
  const locator = (position?: number, title?: string): ReadingLocator => ({ href: 'a', type: 'b', title, locations: { position } })
  it('leaves out deleted and unknown ones', () => {
    const marks = liveMarks([
      { id: 'a', updatedAt: 1, value: { kind: 'bookmark', locator: locator(1), createdAt: 1 } },
      { id: 'b', updatedAt: 2, value: { kind: 'pageNote', locator: locator(2), note: 'n' } },
      { id: 'c', updatedAt: 3, value: { kind: 'bookmark', deleted: true } },
      { id: 'd', updatedAt: 4, value: { kind: 'sticker' as 'bookmark', locator: locator(1) } },
    ])
    expect(marks.map((m) => m.id)).toEqual(['b', 'a'])
  })
  it('names a place', () => {
    const chapters = [{ title: 'One', href: '', level: 0, startPosition: 1, pages: 3, state: 'unread' as const }]
    expect(markPlace(locator(2), chapters, ['i', 'ii', 'iii'])).toBe('Page ii · One')
    expect(markPlace(locator(2), [], [])).toBe('Page 2')
    expect(markPlace(locator(undefined, 'Preface'), [], [])).toBe('Preface')
  })
})

describe('the place in the footer', () => {
  const book = (name: string): PlaceBook => {
    const { chapters, ...rest } = spec.footer.books[name as keyof typeof spec.footer.books]
    return { ...rest, chapters: (chapters as { start: number; pages: number; level: number }[])
      .map(({ start, ...c }) => ({ ...c, startPosition: start })) }
  }
  for (const c of spec.footer.cases) {
    it(c.name, () => {
      expect(footerText(book(c.book), c.page, c.progress, c.choice as FooterChoice | undefined)).toBe(c.text)
      if (c.offered) expect(footerOffered(book(c.book), c.page)).toEqual(c.offered)
    })
  }
  it('is tapped through and around', () => {
    let choice: FooterChoice | undefined
    const seen = Array.from({ length: 5 }, () => choice = nextFooter(book('prose'), 31, choice))
    expect(seen).toEqual(['book', 'percent', 'none', 'pages', 'chapter'])
    expect(footerShown(book('comic'), 1, 'chapter')).toBe('pages')
  })
  for (const c of spec.chapterLength.cases) {
    it(`gives a chapter's length: ${c.name}`, () => expect(chapterLength(book(c.book), c.pages)).toBe(c.text))
  }
})
