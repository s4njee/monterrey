// @vitest-environment jsdom
import { describe, expect, test } from 'vitest'
import shared from '../../../design/narration.json'
import { clipsOf, clockSeconds, narrationOf } from './narration'

describe('narration (design/narration.json)', () => {
  test.each(shared.clocks)('clock $text', ({ text, seconds }) => {
    const found = clockSeconds(text)
    if (seconds === null) expect(found).toBeUndefined()
    else expect(found).toBeCloseTo(seconds, 6)
  })

  test.each(shared.files)('$name', ({ smil, path, clips }) => {
    expect(clipsOf(smil, path).map((clip) => ({ ...clip, end: clip.end ?? null }))).toEqual(clips)
  })
})

test('a chapter’s SMIL file is an alternate of it', () => {
  const link = (href: string, type: string) => ({ href, type })
  expect(narrationOf({ items: [
    { href: 'front.xhtml' },
    { href: 'part%201.xhtml', alternates: { items: [link('part%201.smil', 'application/smil+xml')] } },
    { href: 'old.xhtml', alternates: { items: [link('old.pdf', 'application/pdf')] } },
  ] })).toEqual(new Map([['part 1.xhtml', 'part 1.smil']]))
})
