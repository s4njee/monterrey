import { describe, expect, it } from 'vitest'
import spec from '../../../design/lookup.json'
import { lookupTerm, MAX_LENGTH, MAX_WORDS, wiktionaryUrl } from './lookup'

// The cases are shared with the app (app/test/lookup_test.dart).
describe('lookupTerm', () => {
  it('uses the spec’s limits', () => {
    expect(MAX_WORDS).toBe(spec.maxWords)
    expect(MAX_LENGTH).toBe(spec.maxLength)
  })
  for (const c of spec.lookupTerm) it(c.name, () => expect(lookupTerm(c.text)).toBe(c.term))
})

describe('wiktionaryUrl', () => {
  for (const c of spec.wiktionaryUrl) it(c.name, () => expect(wiktionaryUrl(c.term, c.language)).toBe(c.url))
})
