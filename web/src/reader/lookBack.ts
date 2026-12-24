// A daily handful of past highlights, and a quote to share (B7.7). The rules are the app's too
// (app/lib/data/look_back.dart); the cases are in design/notes.json.
import { useSyncExternalStore } from 'react'
import { groupNotes, type NoteEntry, type NotesBook } from './notes'

const setting = 'monterrey.look-back'
const changed = 'monterrey:look-back'
const read = () => { try { return localStorage.getItem(setting) === '1' } catch { return false } }
const listen = (then: () => void) => {
  addEventListener(changed, then)
  addEventListener('storage', then)
  return () => { removeEventListener(changed, then); removeEventListener('storage', then) }
}
/** Off until the reader turns it on, on each device. */
export const useLooksBack = () => useSyncExternalStore(listen, read)
export function setLooksBack(on: boolean) {
  try { localStorage.setItem(setting, on ? '1' : '0') } catch { /* Stays as it was. */ }
  dispatchEvent(new Event(changed))
}

/** FNV-1a, over characters that are all ASCII here. */
function hash(text: string) {
  let h = 0x811c9dc5
  for (let i = 0; i < text.length; i++) h = Math.imul(h ^ text.charCodeAt(i), 0x01000193) >>> 0
  return h
}

export type PastNote = { book: NotesBook; entry: NoteEntry }

/** Five highlights made before `day` ("2026-12-23") began, others each day. */
export function lookBack(books: readonly NotesBook[], day: string): PastNote[] {
  const [year, month, date] = day.split('-').map(Number)
  const start = new Date(year, month - 1, date).getTime()
  return books.flatMap((book) => groupNotes(book.highlights, book.contents, book.pageCount).flatMap(({ notes }) => notes)
    .filter(({ quote, record }) => quote.trim() && record.updatedAt < start)
    .map((entry) => ({ book, entry, rank: hash(`${day}:${entry.record.id}`) })))
    .sort((a, b) => a.rank - b.rank || (a.entry.record.id < b.entry.record.id ? -1 : 1)).slice(0, 5)
}

export const quoteWithSource = (quote: string, { title, authors }: Pick<NotesBook, 'title' | 'authors'>) =>
  `“${quote.trim()}”\n— ${[authors.join(', '), title].filter(Boolean).join(', ')}`
