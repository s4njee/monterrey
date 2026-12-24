import { describe, expect, it } from 'vitest'
import { notePage, type NoteTarget } from './bookNotesData'

describe('book notes', () => {
  const excerpt: NoteTarget = { kind: 'text', text: 'First line\nSecond line',
    locator: { href: 'publication.pdf', type: 'application/pdf', locations: { position: 4 } } }

  it('reports the saved location for text and page notes', () => {
    expect(notePage(excerpt)).toBe(4)
    expect(notePage({ kind: 'page', page: 2 })).toBe(2)
    expect(notePage({ kind: 'text', text: 'Text',
      locator: { href: 'chapter.xhtml', type: 'application/xhtml+xml', locations: { position: 7 } } })).toBe(7)
  })
})
