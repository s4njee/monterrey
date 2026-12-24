// The sentences of a PDF, page by page, for reading aloud (backlog B15.5).
import type { AloudSource, Said } from './readAloud'
import { sentencesOf, speakable } from './readAloudRules'
import { flowText } from './pdfFlow'
import type { PdfHit, pdfText } from './pdfText'

type PageText = ReturnType<typeof pdfText>
export type PdfSentence = Said & { page: number; index: number; hit?: PdfHit }

/**
 * The sentences of a page's running text, with where each is among the page's pieces of text.
 * The running text has the same letters in the same order, so the two are followed side by side.
 */
export function pdfSentences({ value, runs }: PageText, page: number): PdfSentence[] {
  const found: PdfSentence[] = []
  let at = 0
  const seek = (letter: string) => {
    const next = value.indexOf(letter, at)
    // Only a line's hyphen and white space are left out; anything further on is another letter.
    if (next < 0 || /[^\s\u00AD\u2010-]/u.test(value.slice(at, next))) return undefined
    at = next + 1
    return next
  }
  for (const paragraph of flowText(value)) {
    const places = [...paragraph].flatMap((letter) => {
      const place = /\s/u.test(letter) ? undefined : seek(letter[0])
      if (place !== undefined && letter.length > 1) at = place + letter.length
      return letter.length > 1 ? [place, place] : [place]
    })
    for (const { start, end } of sentencesOf(paragraph)) {
      const text = speakable(paragraph.slice(start, end))
      if (!text) continue
      const inside = places.slice(start, end).filter((place) => place !== undefined)
      const from = inside[0], to = inside.at(-1)
      const left = from === undefined ? undefined : runs.find((run) => run.start <= from && from < run.end)
      const right = to === undefined ? undefined : runs.find((run) => run.start <= to && to < run.end)
      found.push({
        text, page, index: found.length,
        hit: left && right && from !== undefined && to !== undefined ? {
          page, before: '', text, after: '',
          first: { item: left.item, offset: from - left.start }, last: { item: right.item, offset: to + 1 - right.start },
        } : undefined,
      })
    }
  }
  return found
}

export type PdfPages = {
  language?: string
  total: number
  /** The first page on the screen, from 1. */
  here: () => number
  text: (page: number) => Promise<PageText>
  show: (said: PdfSentence | undefined) => void
  chapter: (page: number) => unknown
}

export function pdfSource(pages: PdfPages): AloudSource<PdfSentence> {
  const read = new Map<number, Promise<PdfSentence[]>>()
  const on = (page: number) => {
    let sentences = read.get(page)
    if (!sentences) {
      sentences = pages.text(page).then((text) => pdfSentences(text, page))
      read.set(page, sentences)
      if (read.size > 6) read.delete(read.keys().next().value!)
    }
    return sentences
  }
  async function from(page: number, step: 1 | -1) {
    for (let next = page; next >= 1 && next <= pages.total; next += step) {
      const said = (await on(next)).at(step > 0 ? 0 : -1)
      if (said) return said
    }
    return undefined
  }
  return {
    language: pages.language,
    first: () => from(pages.here(), 1),
    after: async (said) => (await on(said.page))[said.index + 1] ?? from(said.page + 1, 1),
    before: async (said) => (await on(said.page))[said.index - 1] ?? from(said.page - 1, -1),
    show: pages.show,
    chapter: (said) => pages.chapter(said.page),
  }
}
