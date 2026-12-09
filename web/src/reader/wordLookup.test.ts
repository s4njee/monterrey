import { describe, expect, it } from 'vitest'
import { wordBounds } from './wordLookup'

const at = (text: string, offset: number, lang?: string) => {
  const word = wordBounds(text, offset, lang)
  return word && text.slice(word.start, word.end)
}

describe('word lookup gestures', () => {
  it('identifies full words at the browser’s caret boundary', () => {
    expect(at('the reader opens a book', 7, 'en')).toBe('reader')
    expect(at('reader.', 6, 'en')).toBe('reader')
    expect(at('“l’été”', 4, 'fr')).toBe('l’été')
    expect(at('  ', 1, 'en')).toBeUndefined()
    expect(at('123', 2, 'en')).toBeUndefined()
  })

  it('uses locale segmentation for text without whitespace and accepts non-Latin words', () => {
    expect(at('東京都に住んでいる', 1, 'ja')).toBe('東京')
    expect(at('كتاب جميل', 2, 'ar')).toBe('كتاب')
    expect(at('reader', 1, 'invalid_lang')).toBe('reader')
  })
})
