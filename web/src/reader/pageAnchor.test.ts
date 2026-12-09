import { describe, expect, it } from 'vitest'
import { anchorOffsets } from './pageAnchor'

describe('visible EPUB anchor candidates', () => {
  const starts = (text: string) => Array.from(anchorOffsets(text), ({ start }) => start)

  it('uses word starts in spaced prose, even when partially offscreen', () => {
    expect(starts('  Chapter three\nمرحبًا بالعالم')).toEqual([2, 10, 16, 23])
  })

  it('can start mid-paragraph in Japanese and Thai', () => {
    expect(starts('日本語カタカナひらがな')).toEqual([0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    expect(starts('ภาษาไทย')).toEqual([0, 1, 2, 3, 4, 5, 6])
  })

  it('does not split supplementary characters in DOM ranges', () => {
    expect(Array.from(anchorOffsets('𠀋日 😀'))).toEqual([
      { start: 0, end: 2 }, { start: 2, end: 3 }, { start: 4, end: 6 },
    ])
  })
})
