// Grouping, filtering and Markdown export for notes. The rules are the app's too
// (app/lib/data/notes_export.dart); the cases are in design/notes.json.
import type { Chapter } from '../api'
import { liveMarks, markPlace, type Mark, type MarkRecord } from './marks'

export type NoteRecord = {
  id: string
  updatedAt: number
  value: {
    locator?: unknown
    color?: string
    note?: string
    deleted?: boolean
  }
}

export const colorNames: Record<string, string> = { paper: 'Paper', rose: 'Rose', sage: 'Sage', lavender: 'Lavender' }

type LocatorShape = { href?: string; locations?: { position?: number; totalProgression?: number }; text?: { highlight?: string } }
export type NoteEntry = { record: NoteRecord; position: number; quote: string; note: string; color: string }

const file = (href = '') => href.split('#')[0]

/** The page a highlight is on: its own, or else the start of its file, for one saved without a place in the book. */
function pageOf({ href, locations }: LocatorShape, chapters: Chapter[], pageCount: number) {
  if (locations?.position !== undefined) return locations.position
  if (locations?.totalProgression !== undefined) return Math.round(locations.totalProgression * pageCount)
  return (href && chapters.find((c) => c.pages > 0 && file(c.href) === file(href))?.startPosition) || 0
}

export function groupNotes(records: NoteRecord[], chapters: Chapter[], pageCount: number, query = '', color?: string) {
  const q = query.trim().toLowerCase()
  const entries: NoteEntry[] = []
  for (const record of records) {
    if (record.value.deleted) continue
    const locator = record.value.locator as LocatorShape | undefined
    const entry = {
      record, position: pageOf(locator ?? {}, chapters, pageCount),
      quote: locator?.text?.highlight ?? '',
      note: (record.value.note ?? '').trim(),
      color: record.value.color ?? 'paper',
    }
    if (color && entry.color !== color) continue
    if (q && !entry.quote.toLowerCase().includes(q) && !entry.note.toLowerCase().includes(q)) continue
    entries.push(entry)
  }
  entries.sort((a, b) => a.position - b.position)
  const groups: { chapter: string; notes: NoteEntry[] }[] = []
  for (const e of entries) {
    const chapter = chapters.findLast((c) => c.pages > 0 && c.startPosition <= e.position)?.title ?? ''
    if (groups.at(-1)?.chapter !== chapter) groups.push({ chapter, notes: [] })
    groups.at(-1)!.notes.push(e)
  }
  return groups
}

const isoDate = (ms: number) => {
  const d = new Date(ms)
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
}

/** A book with what's been marked in it, from `GET /api/notes` (B7.1). */
export type NotesBook = {
  id: string; title: string; authors: string[]; format: string; pageCount: number; pageLabels?: string[]
  contents: Chapter[]; highlights: NoteRecord[]; marks: MarkRecord[]
  /** On the desktop, whether the book is on the server too, so its notes sync (B7.6). */
  synced?: boolean
}

/** Page notes, the first written first. */
export const pageNotesOf = (marks: readonly MarkRecord[]): Mark[] =>
  liveMarks(marks).filter((mark) => mark.kind === 'pageNote').sort((a, b) => a.createdAt - b.createdAt)

export type NotesFilter = { book?: string; color?: string; query?: string }

/** The books with something to show, and what: a colour leaves page notes out, which have none. */
export function filterNotes(books: readonly NotesBook[], { book, color, query = '' }: NotesFilter) {
  const q = query.trim().toLowerCase()
  return books.filter(({ id }) => !book || id === book).map((of) => ({
    book: of,
    groups: groupNotes(of.highlights, of.contents, of.pageCount, query, color),
    pageNotes: color ? [] : pageNotesOf(of.marks).filter(({ note }) => note.toLowerCase().includes(q)),
  })).filter(({ groups, pageNotes }) => groups.length || pageNotes.length)
}

export type MarkdownBook = Pick<NotesBook, 'title' | 'authors' | 'pageCount' | 'pageLabels' | 'contents' | 'highlights'> & { marks?: MarkRecord[] }

export function notesMarkdown({ title, authors, highlights, contents, pageCount, pageLabels = [], marks = [] }: MarkdownBook) {
  let out = `# ${title}\n`
  if (authors.length) out += `\n*${authors.join(', ')}*\n`
  const groups = groupNotes(highlights, contents, pageCount)
  const pageNotes = pageNotesOf(marks)
  if (!groups.length && !pageNotes.length) out += '\nNo notes or highlights yet.\n'
  for (const { chapter, notes } of groups) {
    out += `\n## ${chapter || 'Notes'}\n`
    for (const n of notes) {
      out += '\n' + n.quote.trim().split('\n').map((line) => `> ${line}\n`).join('')
      if (n.note) out += `\n${n.note}\n`
      out += `\n<sub>Page ${n.position} · ${n.color} · ${isoDate(n.record.updatedAt)}</sub>\n`
    }
  }
  if (pageNotes.length) {
    out += '\n## Page notes\n'
    for (const { note, locator, updatedAt } of pageNotes) {
      out += `\n${note}\n\n<sub>${markPlace(locator, contents, pageLabels)} · ${isoDate(updatedAt)}</sub>\n`
    }
  }
  return out
}

/** A file name for a book's notes, without characters that Files, Windows or Obsidian refuse. */
export function notesFileName({ title, authors }: Pick<NotesBook, 'title' | 'authors'>, taken: Set<string>) {
  const base = [title, authors.join(', ')].filter(Boolean).join(' - ')
    // eslint-disable-next-line no-control-regex
    .replace(/[\\/:*?"<>|#^[\]\u0000-\u001f]/g, ' ').replace(/\s+/g, ' ').trim()
  const short = base.slice(0, 120).trim() || 'Notes'
  let name = `${short}.md`
  for (let n = 2; taken.has(name.toLowerCase()); n++) name = `${short} (${n}).md`
  taken.add(name.toLowerCase())
  return name
}

/** Every book's notes, a file for each. */
export function notesFiles(books: readonly NotesBook[]) {
  const taken = new Set<string>()
  return books.map((book) => ({ name: notesFileName(book, taken), text: notesMarkdown(book) }))
}
