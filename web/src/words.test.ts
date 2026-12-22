import { describe, expect, it } from 'vitest'
import spec from '../../design/words.json'
import { BOX_DAYS, CSV_HEADER, csvRow, review, wordId } from './words'

// The cases are shared with the app (app/test/words_test.dart).
describe('kept words', () => {
  it('uses the spec’s boxes and header', () => {
    expect(BOX_DAYS).toEqual(spec.days)
    expect(CSV_HEADER).toBe(spec.csvHeader)
  })
  for (const c of spec.review) it(c.name, () => expect(review(c.box, c.known, c.now)).toEqual(c.after))
  for (const c of spec.id) it(`the id of ${c.word}`, () => expect(wordId(c.word)).toBe(c.id))
  for (const c of spec.csv) it(`a row: ${c.name}`, () => expect(csvRow(c.word, c.meaning, c.sentence, c.book)).toBe(c.row))
})
