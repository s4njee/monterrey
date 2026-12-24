import { describe, expect, it } from 'vitest'
import cases from '../../../design/note-text.json'
import { markNote, noteBlocks, type NoteMark } from './noteText'

describe('a note’s text, as in the app', () => {
  it.each(cases.shown)('shows $name', ({ note, blocks }) => expect(noteBlocks(note)).toEqual(blocks))
  it.each(cases.edits)('edits: $name', ({ mark, text, start, end, result }) =>
    expect(markNote(text, start, end, mark as NoteMark)).toEqual(result))
})
