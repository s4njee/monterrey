// Grouping, filtering and Markdown export for notes. The rules are the app's too
// (app/lib/data/notes_export.dart); the cases are in design/notes.json.
import { readerHref, type Chapter, type ReadingLocator } from '../api'
import { csvField } from '../words'
import { liveMarks, markPlace, type Mark, type MarkRecord } from './marks'

export type NoteRecord = {
  id: string
  updatedAt: number
  value: {
    locator?: unknown
    color?: string
    style?: 'highlight' | 'underline'
    note?: string
    tags?: string[]
    deleted?: boolean
  }
}

type LocatorShape = { href?: string; locations?: { position?: number; totalProgression?: number }; text?: { highlight?: string } }
export type NoteEntry = { record: NoteRecord; position: number; quote: string; note: string; color: string }

const file = (href = '') => href.split('#')[0]

/** The page a highlight is on: its own, or else the start of its file, for one saved without a place in the book. */
function pageOf({ href, locations }: LocatorShape, chapters: Chapter[], pageCount: number) {
  if (locations?.position !== undefined) return locations.position
  if (locations?.totalProgression !== undefined) return Math.round(locations.totalProgression * pageCount)
  return (href && chapters.find((c) => c.pages > 0 && file(c.href) === file(href))?.startPosition) || 0
}

export function groupNotes(records: NoteRecord[], chapters: Chapter[], pageCount: number, query = '', color?: string, tag = '') {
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
    if (color && entry.color !== color || !hasTag(record.value.tags, tag)) continue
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

const hasTag = (tags: string[] = [], tag: string) => !tag || tags.some((t) => t.toLowerCase() === tag.toLowerCase())

/** Tags as they're typed, "nature, to read": 20 at most, each once whatever its case (B7.3). */
export function typedTags(text: string) {
  const tags: string[] = []
  for (const part of text.split(',')) {
    const tag = [...part.trim().replace(/^#+/, '').replace(/\s+/g, ' ').trim()].slice(0, 40).join('').trim()
    if (tag && tags.length < 20 && !hasTag(tags, tag)) tags.push(tag)
  }
  return tags
}

/** Every tag in the books, spelled as it's first met, in order. */
export function tagsIn(books: readonly Pick<NotesBook, 'highlights' | 'marks'>[]) {
  const tags = new Map<string, string>()
  for (const { value } of books.flatMap((b) => [...b.highlights, ...b.marks])) {
    for (const tag of value.deleted ? [] : value.tags ?? []) if (!tags.has(tag.toLowerCase())) tags.set(tag.toLowerCase(), tag)
  }
  return [...tags].sort(([a], [b]) => a < b ? -1 : 1).map(([, tag]) => tag)
}

/** After a note's date in an export, as Obsidian and others read them. */
const hashtags = (tags: string[] = []) => tags.length ? ` · ${tags.map((tag) => `#${tag.replace(/\s+/g, '-')}`).join(' ')}` : ''

const isoDate = (ms: number) => {
  const d = new Date(ms)
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
}

/** A book with what's been marked in it, from `GET /api/notes` (B7.1). */
export type NotesBook = {
  id: string; title: string; authors: string[]; format: string; pageCount: number; pageLabels?: readonly string[]
  contents: Chapter[]; highlights: NoteRecord[]; marks: MarkRecord[]
  /** On the desktop, whether the book is on the server too, so its notes sync (B7.6). */
  synced?: boolean
}

/** Page notes, the first written first. */
export const pageNotesOf = (marks: readonly MarkRecord[]): Mark[] =>
  liveMarks(marks).filter((mark) => mark.kind === 'pageNote').sort((a, b) => a.createdAt - b.createdAt)

export type NotesFilter = { book?: string; color?: string; query?: string; tag?: string }

/** The books with something to show, and what: a colour leaves page notes out, which have none. */
export function filterNotes<T extends Omit<NotesBook, 'id' | 'format'> & { id?: string }>(
  books: readonly T[], { book, color, query = '', tag = '' }: NotesFilter = {}) {
  const q = query.trim().toLowerCase()
  return books.filter(({ id }) => !book || id === book).map((of) => ({
    book: of,
    groups: groupNotes(of.highlights, of.contents, of.pageCount, query, color, tag),
    pageNotes: color ? [] : pageNotesOf(of.marks).filter(({ note, tags }) => note.toLowerCase().includes(q) && hasTag(tags, tag)),
  })).filter(({ groups, pageNotes }) => groups.length || pageNotes.length)
}

export type MarkdownBook = Pick<NotesBook, 'title' | 'authors' | 'pageCount' | 'pageLabels' | 'contents' | 'highlights'> & { marks?: MarkRecord[] }

export function notesMarkdown({ title, authors, highlights, contents, pageCount, pageLabels = [], marks = [] }: MarkdownBook,
  colorNames: Record<string, string> = {}) {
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
      out += `\n<sub>Page ${n.position} · ${colorNames[n.color] ?? n.color} · ${isoDate(n.record.updatedAt)}${hashtags(n.record.value.tags)}</sub>\n`
    }
  }
  if (pageNotes.length) {
    out += '\n## Page notes\n'
    for (const { note, locator, updatedAt, tags } of pageNotes) {
      out += `\n${note}\n\n<sub>${markPlace(locator, contents, pageLabels)} · ${isoDate(updatedAt)}${hashtags(tags)}</sub>\n`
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
export function notesFiles(books: readonly NotesBook[], colorNames?: Record<string, string>) {
  const taken = new Set<string>()
  return books.map((book) => ({ id: book.id, name: notesFileName(book, taken), text: notesMarkdown(book, colorNames) }))
}

/** Every highlight as a CSV file for Readwise's import (B7.4), which reads tags from the start of a note.
 * A page note has no words of the book, so it goes in as a highlight of its own. */
export function readwiseCsv(books: readonly NotesBook[]) {
  const rows = books.flatMap(({ title, authors, highlights, marks, contents, pageCount }) => {
    const row = (quote: string, note: string, tags: string[] = [], page: number, at: number) => [quote, title, authors.join(', '), '',
      [tags.map((tag) => `.${tag.replace(/\s+/g, '-')}`).join(' '), note].filter(Boolean).join('\n'),
      page ? String(page) : '', new Date(at).toISOString().slice(0, 19).replace('T', ' ')]
    return [
      ...groupNotes(highlights, contents, pageCount).flatMap(({ notes }) => notes)
        .map(({ quote, note, position, record }) => row(quote.trim(), note, record.value.tags, position, record.updatedAt)),
      ...pageNotesOf(marks).map(({ note, tags, locator, updatedAt }) => row(note, '', tags, locator.locations?.position ?? 0, updatedAt)),
    ]
  })
  return [['Highlight', 'Title', 'Author', 'URL', 'Note', 'Location', 'Date'], ...rows]
    .map((row) => row.map(csvField).join(',') + '\n').join('')
}

/** Where a note opens: comics by page, and books by the passage. */
export function noteHref({ id, format }: NotesBook, position: number, place: unknown) {
  const locator = place as ReadingLocator | undefined
  if (format !== 'epub' && format !== 'pdf' || !locator?.href) return readerHref(id, { page: position || undefined })
  const { progression, totalProgression } = locator.locations ?? {}
  return readerHref(id, { locator: {
    href: locator.href, type: locator.type, locations: { position: Math.max(1, position), progression, totalProgression },
    ...(format === 'epub' && locator.text ? { text: locator.text } : {}),
  } })
}
