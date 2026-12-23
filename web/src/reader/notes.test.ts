import { describe, expect, it } from 'vitest'
import shared from '../../../design/notes.json'
import { lookBack, quoteWithSource } from './lookBack'
import type { Chapter } from '../api'
import { filterNotes, groupNotes, readwiseCsv, tagsIn, typedTags, notesFiles, notesMarkdown, type NoteRecord, type NotesBook } from './notes'

const at = new Date(2026, 10, 23, 12).getTime()
const note = (id: string, position: number, quote: string, extra: Partial<NoteRecord['value']> = {}): NoteRecord =>
  ({ id, updatedAt: at, value: { locator: { locations: { position }, text: { highlight: quote } }, color: 'paper', ...extra } })
const chapters = [
  { title: 'Book I', href: 'b1.xhtml', level: 0, startPosition: 1, pages: 50, state: 'unread' },
  { title: 'Book II', href: 'b2.xhtml', level: 0, startPosition: 51, pages: 50, state: 'unread' },
] as Chapter[]
const records = [
  note('c', 70, 'a later passage', { color: 'rose' }),
  note('a', 10, 'Miss Brooke had that kind of beauty', { note: 'Opening line' }),
  note('b', 20, 'a second passage'),
  note('d', 30, 'gone', { deleted: true }),
]

describe('notes', () => {
  it('groups by chapter in reading order and filters', () => {
    const groups = groupNotes(records, chapters, 100)
    expect(groups.map((g) => g.chapter)).toEqual(['Book I', 'Book II'])
    expect(groups[0].notes.map((n) => n.record.id)).toEqual(['a', 'b'])
    expect(groupNotes(records, chapters, 100, 'BEAUTY')[0].notes[0].record.id).toBe('a')
    expect(groupNotes(records, chapters, 100, '', 'rose')[0].chapter).toBe('Book II')
  })

  const books = shared.books as unknown as NotesBook[]
  it.each(shared.filters.cases)('lists the same notes as the app: $name', ({ book, color, query, tag, ids }) => {
    expect(filterNotes(books, { book, color, query, tag }).flatMap(({ groups, pageNotes }) =>
      [...groups.flatMap((group) => group.notes.map((n) => n.record.id)), ...pageNotes.map((n) => n.id)])).toEqual(ids)
  })

  it('has the same tags as the app', () => {
    expect(tagsIn(books)).toEqual(shared.tags.used)
    for (const { text, tags } of shared.tags.typed) expect(typedTags(text)).toEqual(tags)
  })

  it('looks back at the same highlights as the app, others each day (B7.7)', () => {
    for (const { day, ids } of shared.lookBack) expect(lookBack(books, day).map(({ entry }) => entry.record.id)).toEqual(ids)
    expect(quoteWithSource(' a quote\n', books[0])).toBe('“a quote”\n— George Eliot, Middlemarch')
  })

  it('exports the same Markdown as the app', () => {
    expect(notesFiles(books, shared.colorNames).map(({ name, text }) => ({ name, text }))).toEqual(shared.files)
    expect(readwiseCsv(books)).toBe(shared.readwise)
    expect(notesMarkdown({ title: 'New', authors: [], highlights: [], contents: [], pageCount: 1 }))
      .toBe('# New\n\nNo notes or highlights yet.\n')
  })
})
