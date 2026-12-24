import { describe, expect, it } from 'vitest'
import { pdfSentences, pdfSource } from './pdfAloud'

/** A page's text from its pieces, as pdfText() puts them together. */
function page(...pieces: string[]) {
  let value = ''
  const runs = pieces.map((piece, item) => {
    const start = value.length
    value += piece
    return { start, end: value.length, item }
  })
  return { value, runs } as Parameters<typeof pdfSentences>[0]
}

describe('the sentences of a PDF', () => {
  it('joins lines and knows where each sentence is among the pieces', () => {
    const [first, second] = pdfSentences(page('The lamp was\n', 'lit. The light-\n', 'house stood.'), 3)
    expect(first).toMatchObject({ text: 'The lamp was lit.', page: 3, hit: { first: { item: 0, offset: 0 }, last: { item: 1, offset: 4 } } })
    expect(second).toMatchObject({ text: 'The lighthouse stood.', hit: { first: { item: 1, offset: 5 }, last: { item: 2, offset: 12 } } })
  })

  it('says a page it can’t point to, such as a scan’s', () => {
    expect(pdfSentences({ value: 'The lamp was lit.', runs: [] } as unknown as Parameters<typeof pdfSentences>[0], 1))
      .toEqual([{ text: 'The lamp was lit.', page: 1, index: 0, hit: undefined }])
  })

  it('goes over pages without words, both ways', async () => {
    const pages = [page('One. Two.'), page(''), page('Three.')]
    const source = pdfSource({ total: 3, here: () => 1, text: (number) => Promise.resolve(pages[number - 1]), show: () => {}, chapter: () => 1 })
    const one = await source.first(), two = await source.after(one!), three = await source.after(two!)
    expect([one, two, three].map((said) => said?.text)).toEqual(['One.', 'Two.', 'Three.'])
    expect(await source.after(three!)).toBeUndefined()
    expect((await source.before(three!))?.text).toBe('Two.')
    expect(await source.before(one!)).toBeUndefined()
  })
})
