// Your reading history as a CSV file that Goodreads, StoryGraph and spreadsheets read, and
// theirs brought in here (B11.8). Books are matched by our own id, ISBN, or title and
// author, and nothing you have already is changed.
import { api, bookPath } from './api'
import { dayToMs, eachOf, msToDay, saveReading, saveReview, type Reading } from './personal'
import { csvField } from './words'

export type HistoryBook = {
  id: string; title: string; authors: string[]; isbns?: string[]; publisher?: string; pages?: number; year?: number
  addedAt?: number; status?: string; rating?: number; text?: string; collections?: string[]; readings?: Reading[]
}
export const historyOf = (all = false, signal?: AbortSignal) => api<HistoryBook[]>('GET', `/api/me/history${all ? '?of=all' : ''}`, undefined, { signal })

const columns = ['Book Id', 'Title', 'Author', 'Additional Authors', 'ISBN', 'ISBN13', 'My Rating', 'Publisher', 'Number of Pages',
  'Year Published', 'Date Read', 'Date Added', 'Bookshelves', 'Exclusive Shelf', 'Private Notes', 'Read Count', 'Dates Read']
const shelves: Record<string, string> = { finished: 'read', reading: 'currently-reading', want: 'to-read', stopped: 'did-not-finish' }
const statuses: Record<string, string> = {
  read: 'finished', finished: 'finished', 'currently-reading': 'reading', reading: 'reading', 'to-read': 'want', want: 'want',
  'did-not-finish': 'stopped', dnf: 'stopped', abandoned: 'stopped', stopped: 'stopped',
}
const slashed = (ms: number | undefined) => msToDay(ms).replaceAll('-', '/')

export function historyCsv(books: HistoryBook[]) {
  const rows = books.map((b) => {
    const ends = (b.readings ?? []).filter((r) => r.finishedAt || r.stoppedAt)
    const read = ends.filter((r) => r.finishedAt)
    const last = Math.max(0, ...read.map((r) => r.finishedAt!))
    const span = (r: Reading) => {
      const end = slashed(r.finishedAt ?? r.stoppedAt)
      return `${r.startedAt ? `${slashed(r.startedAt)}-${end}` : end}${r.stoppedAt ? ' stopped' : ''}`
    }
    const isbn = (length: number) => b.isbns?.find((n) => n.length === length) ?? ''
    return [b.id, b.title, b.authors[0] ?? '', b.authors.slice(1).join(', '), isbn(10), isbn(13), b.rating || 0, b.publisher ?? '', b.pages || '',
      b.year ?? '', slashed(last), slashed(b.addedAt), (b.collections ?? []).join(', '), shelves[b.status ?? ''] ?? (read.length ? 'read' : ''),
      b.text ?? '', read.length || (b.status === 'finished' ? 1 : 0), ends.map(span).join(', ')]
  })
  return [columns, ...rows].map((row) => row.map((v) => csvField(String(v))).join(',')).join('\r\n') + '\r\n'
}

/** The rows of a CSV file, quotes and line breaks inside them included. */
export function parseCsv(text: string) {
  const rows: string[][] = []
  let row: string[] = []
  let cell = ''
  let quoted = false
  const s = text.replace(/^\uFEFF/, '')
  const endCell = () => { row.push(cell); cell = '' }
  const endRow = () => { endCell(); if (row.some((c) => c.trim())) rows.push(row); row = [] }
  for (let i = 0; i < s.length; i++) {
    const c = s[i]
    if (quoted) {
      if (c !== '"') cell += c
      else if (s[i + 1] === '"') { cell += '"'; i++ } else quoted = false
    } else if (c === '"' && (!cell || cell === '=')) { quoted = true; cell = '' } // Goodreads writes ="0441172717"
    else if (c === ',') endCell()
    else if (c === '\n') endRow()
    else if (c !== '\r') cell += c
  }
  endRow()
  return rows
}

export type HistoryRow = {
  id: string; title: string; author: string; isbns: string[]; rating: number; text: string; status: string; readings: Reading[]
}

/** A day as "2024/01/31", "2024-01-31" or "2024/01"; 0 for none and for days to come. */
function dayOf(s: string) {
  const m = /^(\d{4})[/-](\d{1,2})(?:[/-](\d{1,2}))?$/.exec(s.trim())
  if (!m) return 0
  const [month, day] = [Number(m[2]), Number(m[3] ?? 1)]
  const ms = dayToMs(`${m[1]}-${month}-${day}`)
  // A day that isn't in its month would come back as another.
  return month >= 1 && month <= 12 && new Date(ms).getDate() === day && ms <= Date.now() + 86_400_000 ? ms : 0
}

function plain(html: string) {
  const named: Record<string, string> = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' }
  return html.replace(/<br\s*\/?>|<\/p>/gi, '\n').replace(/<\/?[a-z][^>]*>/gi, '')
    .replace(/&(?:#(\d{1,6})|([a-z]+));/gi, (all, n: string, name: string) => n ? String.fromCodePoint(Math.min(Number(n), 0x10ffff)) : named[name] ?? all).trim()
}

/** Reads a history from Goodreads, StoryGraph or here. Throws when it isn't one. */
export function readHistory(text: string): HistoryRow[] {
  const [head = [], ...rows] = parseCsv(text)
  const names = head.map((h) => h.trim().toLowerCase())
  if (!names.includes('title')) throw new Error('This file has no Title column. Choose a CSV file exported from Goodreads, StoryGraph or Cafe.')
  return rows.map((row) => {
    const get = (...keys: string[]) => {
      for (const key of keys) {
        const value = row[names.indexOf(key)]?.trim()
        if (value) return value.replace(/^'(?=[=+\-@\t])/, '')
      }
      return ''
    }
    const shelf = get('exclusive shelf', 'read status').toLowerCase().replaceAll(' ', '-')
    const readings: Reading[] = []
    for (const part of get('dates read').split(',')) {
      const stopped = /\sstopped$/.test(part)
      const days = part.replace(/\sstopped$/, '').trim().match(/\d{4}[/-]\d{1,2}(?:[/-]\d{1,2})?/g) ?? []
      const [start, end] = days.length > 1 ? [dayOf(days[0] ?? ''), dayOf(days[1] ?? '')] : [0, dayOf(days[0] ?? '')]
      if (end) readings.push({ ...(start && start <= end && { startedAt: start }), [stopped ? 'stoppedAt' : 'finishedAt']: end })
    }
    const last = dayOf(get('date read', 'last date read'))
    if (last && !readings.some((r) => r.finishedAt === last)) readings.push({ finishedAt: last })
    const status = statuses[shelf] ?? (readings.some((r) => r.finishedAt) ? 'finished' : '')
    return {
      id: get('book id'), title: get('title'), author: get('author', 'authors'),
      isbns: [get('isbn13'), get('isbn'), get('isbn/uid')].map(isbn13).filter(Boolean),
      rating: Math.min(5, Math.max(0, Math.round(Number(get('my rating', 'star rating', 'rating')) || 0))),
      text: [plain(get('my review', 'review')), get('private notes')].filter(Boolean).join('\n\n').slice(0, 16_000), status, readings,
    }
  }).filter((r) => r.title || r.isbns.length)
}

/** An ISBN as thirteen digits, or '' when it isn't one. */
export function isbn13(text: string) {
  const s = text.toUpperCase().replace(/[^0-9X]/g, '')
  if (/^97[89]\d{10}$/.test(s)) return s
  if (!/^\d{9}[\dX]$/.test(s)) return ''
  const body = `978${s.slice(0, 9)}`
  const sum = [...body].reduce((n, d, i) => n + Number(d) * (i % 2 ? 3 : 1), 0)
  return body + (10 - sum % 10) % 10
}

const words = (s: string) => s.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase().replaceAll('&', ' and ').replace(/['’]/g, '')
  .replace(/[^\p{L}\p{N}]+/gu, ' ').trim()
const titleKey = (s: string) => words(s.replace(/\s*\([^()]*\)\s*$/, '')).replace(/^(?:the|an?) (?=.)/, '')
const shortKey = (s: string) => titleKey(s.split(/:\s| - /)[0])
/** Whether a name is one of these: the surname and the first letter have to agree. */
function wrote(author: string, authors: string[]) {
  const parts = (name: string) => {
    const [last, first] = name.split(',')
    const list = words(first ? `${first} ${last}` : name).split(' ')
    return [list.at(-1) ?? '', list[0]?.[0] ?? '']
  }
  const [last, first] = parts(author)
  return authors.some((a) => { const [l, f] = parts(a); return l === last && f === first })
}

const kept = (b: HistoryBook) => Boolean(b.status || b.rating || b.text || b.readings?.length)

/** Finds a row's book. Of several copies, the one you have read here comes first. */
export function matcher(books: HistoryBook[]) {
  const index = (keys: (b: HistoryBook) => string[]) => {
    const map = new Map<string, HistoryBook[]>()
    for (const b of books) for (const key of new Set(keys(b))) if (key) map.set(key, [...map.get(key) ?? [], b])
    return map
  }
  const ids = new Map(books.map((b) => [b.id, b]))
  const isbns = index((b) => (b.isbns ?? []).map(isbn13))
  const titles = index((b) => [titleKey(b.title)])
  const shorts = index((b) => [shortKey(b.title)])
  const best = (list: HistoryBook[]) => list.find(kept) ?? list[0]
  return (row: HistoryRow): HistoryBook | undefined => {
    const own = ids.get(row.id)
    if (own && titleKey(own.title) === titleKey(row.title)) return own
    const byIsbn = row.isbns.flatMap((n) => isbns.get(n) ?? [])
    if (byIsbn.length) return best(byIsbn)
    const same = titles.get(titleKey(row.title)) ?? []
    const theirs = same.filter((b) => wrote(row.author, b.authors))
    if (theirs.length) return best(theirs)
    // Without an author on either side, only the whole title will do.
    const unnamed = same.filter((b) => !row.author || !b.authors.length)
    if (unnamed.length) return best(unnamed)
    const near = (shorts.get(shortKey(row.title)) ?? []).filter((b) => wrote(row.author, b.authors)
      && (titleKey(b.title) === shortKey(b.title) || titleKey(row.title) === shortKey(row.title)))
    return best(near)
  }
}

export type HistoryChange = { book: HistoryBook; status?: string; review?: { rating: number; text: string }; readings: Reading[] }
export type HistoryPlan = { rows: number; matched: number; changes: HistoryChange[]; missing: HistoryRow[] }

/** What bringing `rows` in would add. What a book has already stays as it is. */
export function planHistory(rows: HistoryRow[], books: HistoryBook[]): HistoryPlan {
  const find = matcher(books)
  const now = new Map<string, HistoryBook>() // as it will be, for a book in several rows
  const changes = new Map<string, HistoryChange>()
  const missing: HistoryRow[] = []
  for (const row of rows) {
    const found = find(row)
    if (!found) { missing.push(row); continue }
    const book = now.get(found.id) ?? { ...found, readings: [...found.readings ?? []] }
    now.set(found.id, book)
    const change = changes.get(found.id) ?? { book: found, readings: [] }
    changes.set(found.id, change)
    for (const reading of row.readings) {
      const day = msToDay(reading.finishedAt ?? reading.stoppedAt)
      if (book.readings!.some((r) => msToDay(r.finishedAt ?? r.stoppedAt) === day)) continue
      book.readings!.push(reading)
      change.readings.push(reading)
    }
    if (row.status && row.status !== book.status && (!book.status || book.status === 'want')) change.status = book.status = row.status
    const rating = book.rating || row.rating
    const text = book.text || row.text
    if (rating !== (book.rating || 0) || text !== (book.text ?? '')) {
      change.review = { rating, text }
      Object.assign(book, change.review)
    }
  }
  return {
    rows: rows.length, matched: rows.length - missing.length, missing,
    changes: [...changes.values()].filter((c) => c.status || c.review || c.readings.length),
  }
}

const readingId = (r: Reading) => `csv-${msToDay(r.startedAt)}-${msToDay(r.finishedAt ?? r.stoppedAt)}`.replaceAll('--', '-')

export async function applyHistory(changes: HistoryChange[], onDone: (done: number) => void) {
  let done = 0
  await eachOf(changes, async ({ book, status, review, readings }) => {
    // The dates go first, so that marking it finished doesn't add a reading today.
    for (const r of readings) await saveReading(book.id, readingId(r), r)
    if (review) await saveReview(book.id, review)
    if (status) await api('PUT', `${bookPath(book.id)}/state`, { status, updatedAt: Date.now() })
    onDone(++done)
  })
}
