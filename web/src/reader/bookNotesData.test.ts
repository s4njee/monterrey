import { describe, expect, it } from 'vitest'
import { bookNotesMarkdown, notePage, type BookNote, type NoteTarget } from './bookNotesData'

describe('book notes', () => {
  const excerpt: NoteTarget = { kind: 'text', text: 'First line\nSecond line', anchor: {
    format: 'pdf', page: 4, first: { item: 0, offset: 0 }, last: { item: 1, offset: 11 },
  } }

  it('reports the saved location for text and page notes', () => {
    expect(notePage(excerpt)).toBe(4)
    expect(notePage({ kind: 'page', page: 2 })).toBe(2)
    expect(notePage({ kind: 'text', text: 'Text', anchor: {
      format: 'epub', locator: { href: 'chapter.xhtml', type: 'application/xhtml+xml', locations: { position: 7 } },
    } })).toBe(7)
  })

  it('exports page numbers, selected text and multiline notes in Markdown', () => {
    const summary = { createdAt: 1, updatedAt: 1, body: 'Thought\nAnother thought' }
    const entries: BookNote[] = [
      { ...summary, id: 'one', target: excerpt },
      { ...summary, id: 'two', target: { kind: 'page', page: 2 } },
    ]
    expect(bookNotesMarkdown('A Book', entries)).toBe(
      '# Notes — A Book\n\n## Page 4\n\n> First line\n> Second line\n\nThought\nAnother thought\n\n## Page 2\n\nThought\nAnother thought\n',
    )
  })
})
