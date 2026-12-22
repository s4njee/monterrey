import { describe, expect, it } from 'vitest'
import spec from '../../../design/lookup.json'
import { SENTENCE_MAX, sentenceAround } from './sentence'
import { TRANSLATE_MAX, translateServices, translateText, translateUrl } from './translate'

// The cases are shared with the app (app/test/lookup_test.dart).
describe('sentenceAround', () => {
  for (const c of spec.sentence) it(c.name, () => expect(sentenceAround(c.before, c.word, c.after)).toBe(c.sentence))
  it('cuts a long one at spaces around the word', () => {
    expect(SENTENCE_MAX).toBe(spec.sentenceMax)
    const long = sentenceAround('word '.repeat(200), 'lamp', ' word'.repeat(200))
    expect(long.length).toBeLessThanOrEqual(SENTENCE_MAX)
    expect(long).toMatch(/^…word .*word lamp word .*word…$/)
    expect(sentenceAround('𠮷'.repeat(200), '狐', '𠮷'.repeat(200))).not.toMatch(/[\ud800-\udfff]/u)
  })
})

describe('translateUrl', () => {
  it('uses the spec’s services', () => {
    expect(translateServices).toEqual(spec.translateServices)
    expect(TRANSLATE_MAX).toBe(spec.translateMax)
    expect(translateText('a\n b '.repeat(2000)).length).toBeLessThanOrEqual(TRANSLATE_MAX)
  })
  for (const c of spec.translateUrl) it(c.name, () => expect(translateUrl(c.service, c.text, c.to)).toBe(c.url))
})
