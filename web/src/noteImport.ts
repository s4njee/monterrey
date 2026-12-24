// Highlights from a Kindle's "My Clippings.txt" and from KOReader, brought in here (B7.4). Books are
// matched as a reading history's are (history.ts), and each quote is looked for in its book.
import { api, bookPath, type BookDetail, type ReadingLocator } from './api'
import { historyOf, matcher } from './history'
import type { NoteRecord } from './reader/notes'

export type Clipping = {
  text: string; note: string; color: string; style: 'highlight' | 'underline'
  /** When it was made, or 0. */
  at: number
  page?: number
  /** How far through the book, from 0 to 1. */
  through?: number
}
export type ClippedBook = { title: string; author: string; clippings: Clipping[] }

const plain = (text: string) => text.replace(/\s+/g, ' ').trim()
const book = (books: Map<string, ClippedBook>, title: string, author: string) => {
  const key = `${title}\n${author}`
  if (!books.has(key)) books.set(key, { title, author, clippings: [] })
  return books.get(key)!
}

// --- Kindle ---------------------------------------------------------------------------------

const months = new Map<string, number>()
for (const language of ['en', 'de', 'fr', 'es', 'it', 'pt', 'nl']) {
  const name = new Intl.DateTimeFormat(language, { month: 'long', timeZone: 'UTC' })
  for (let month = 0; month < 12; month++) months.set(name.format(Date.UTC(2024, month, 15)).toLowerCase(), month)
}

/** "Added on Monday, April 21, 2014 10:08:07 PM", in the Kindle's language; 0 when it can't be read. */
function kindleTime(text: string) {
  const clock = /(\d{1,2}):(\d{2})(?::(\d{2}))?/.exec(text)
  const day = text.slice(0, clock?.index)
  let year = Number(/\d{4}/.exec(day)?.[0]), month: number | undefined, date: number
  const numbers = /(\d{4})\D+(\d{1,2})\D+(\d{1,2})/.exec(day)
  for (const word of day.toLowerCase().match(/\p{L}+/gu) ?? []) month ??= months.get(word)
  if (month !== undefined) date = Number(/(?<!\d)\d{1,2}(?!\d)/.exec(day)?.[0])
  else if (numbers) { year = Number(numbers[1]); month = Number(numbers[2]) - 1; date = Number(numbers[3]) } else return 0
  let hour = Number(clock?.[1] ?? 12)
  if (/PM|下午|午後/i.test(text) && hour < 12) hour += 12
  if (/AM|上午|午前/.test(text) && hour === 12) hour = 0
  return new Date(year, month, date, hour, Number(clock?.[2] ?? 0), Number(clock?.[3] ?? 0)).getTime() || 0
}

const noteWords = new Set(['note', 'notiz', 'nota', 'notitie', 'notatka', 'anteckning', 'заметка'])
const isNote = (kind: string) => (kind.toLowerCase().match(/[\p{L}]+/gu) ?? []).some((word) => noteWords.has(word)) || /メモ|笔记|筆記/.test(kind)

export function readKindle(text: string) {
  const books = new Map<string, ClippedBook>()
  const places = new Map<ClippedBook, { clipping?: Clipping; note?: string; from: number; to: number }[]>()
  for (const entry of text.replace(/\uFEFF/g, '').split(/^={10}\s*$/m)) {
    const [head = '', about = '', ...rest] = entry.trim().split(/\r?\n/)
    const words = rest.join('\n').trim()
    if (!about.startsWith('-') || !words) continue // a bookmark has none
    const [, title = head, author = ''] = /^(.*\S)\s*\(((?:[^()]|\([^()]*\))*)\)$/.exec(head.trim()) ?? []
    const of = book(books, title.trim(), author.split(';')[0].trim())
    const parts = about.split('|')
    const added = parts.length > 1 ? parts.pop()! : ''
    // "page 5 | Location 100-102": the last is the finer one.
    const [, from = '0', to = from] = /(\d+)(?:-(\d+))?\D*$/.exec(parts.at(-1)!) ?? []
    // A range is shortened: 1234-38.
    const last = to.length < from.length ? from.slice(0, -to.length) + to : to
    const place = { from: Number(from), to: Number(last) }
    const list = places.get(of) ?? []
    places.set(of, list)
    if (isNote(parts[0])) { list.push({ ...place, note: words }); continue }
    const page = /(?:page|seite|p[áa]gina|页|頁|ページ)\D{0,3}(\d+)/i.exec(parts[0])?.[1] ?? /(\d+)\s*(?:页|頁|ページ)/.exec(parts[0])?.[1]
    list.push({ ...place, clipping: { text: words, note: '', color: 'paper', style: 'highlight', at: kindleTime(added), page: page ? Number(page) : undefined } })
  }
  let loose = 0
  for (const [of, list] of places) {
    const quotes = list.filter((item) => item.clipping)
    for (const { note, to } of list) if (note !== undefined) {
      const on = quotes.findLast((q) => q.from <= to && to <= q.to)
      if (on) on.clipping!.note = note
      else loose++
    }
    // A highlight made longer or shorter leaves the one before in the file.
    of.clippings = quotes.filter((q, at) => !quotes.slice(at + 1).some((later) => q.from <= later.to && later.from <= q.to
      && (plain(later.clipping!.text).includes(plain(q.clipping!.text)) || plain(q.clipping!.text).includes(plain(later.clipping!.text)))
      && (later.clipping!.note ||= q.clipping!.note, true))).map((q) => q.clipping!)
  }
  return { books: [...books.values()], loose }
}

// --- KOReader -------------------------------------------------------------------------------

type Lua = string | number | boolean | null | { [key: string]: Lua }

/** Reads the table a KOReader sidecar (metadata.epub.lua) returns. It only holds values, and nothing in it is run. */
export function readLua(source: string): Lua {
  let at = 0
  const fail = () => { throw new Error('This KOReader file could not be read.') }
  const space = () => {
    for (;;) {
      at += /^\s*/.exec(source.slice(at, at + 4096))![0].length
      if (source.startsWith('--', at)) at = (source.indexOf('\n', at) + 1) || source.length
      else if (!/\s/.test(source[at] ?? '')) return
    }
  }
  const take = (sign: string) => { space(); if (source[at] !== sign) return false; at++; return true }
  function text() {
    const quote = source[at++]
    const bytes: number[] = []
    const encoder = new TextEncoder()
    for (;;) {
      const start = at
      while (at < source.length && source[at] !== quote && source[at] !== '\\') at++
      bytes.push(...encoder.encode(source.slice(start, at)))
      if (at >= source.length) fail()
      if (source[at++] === quote) return new TextDecoder().decode(new Uint8Array(bytes))
      const code = /^\d{1,3}/.exec(source.slice(at, at + 3))?.[0]
      if (code) { bytes.push(Number(code)); at += code.length } else {
        const sign = source[at++]
        bytes.push(...encoder.encode(({ n: '\n', r: '\r', t: '\t' } as Record<string, string>)[sign] ?? sign))
      }
    }
  }
  function value(depth: number): Lua {
    space()
    if (depth > 50) fail()
    if (source[at] === '"' || source[at] === "'") return text()
    const word = /^(?:-?[\w.]+(?:[eE][+-]?\d+)?)/.exec(source.slice(at, at + 40))?.[0]
    if (word) {
      at += word.length
      if (word === 'true' || word === 'false') return word === 'true'
      if (word === 'nil') return null
      return Number.isNaN(Number(word)) ? fail()! : Number(word)
    }
    if (!take('{')) fail()
    const table: { [key: string]: Lua } = {}
    let next = 1
    while (!take('}')) {
      let key = String(next)
      const name = /^([A-Za-z_]\w*)\s*=(?!=)/.exec(source.slice(at, at + 200))
      if (name) { key = name[1]; at += name[0].length } else if (source[at] === '[') {
        at++
        key = String(value(depth + 1))
        if (!take(']') || !take('=')) fail()
      } else next++
      Object.defineProperty(table, key, { value: value(depth + 1), enumerable: true, configurable: true })
      if (!take(',')) take(';')
    }
    return table
  }
  space()
  if (source.startsWith('return', at)) at += 6
  return value(0)
}

const colors: Record<string, string> = { red: 'rose', green: 'sage', olive: 'sage', cyan: 'lavender', blue: 'lavender', purple: 'lavender' }
type Fields = Record<string, unknown>
const listed = (value: unknown): Fields[] => Object.values((value ?? {}) as Fields).filter((v): v is Fields => !!v && typeof v === 'object')
const words = (value: unknown) => typeof value === 'string' ? value.trim() : ''
const luaTime = (value: unknown) => typeof value === 'number' ? value * 1000 : Date.parse(words(value).replace(' ', 'T')) || 0

function koreaderClipping(item: Fields, pages: unknown, note = words(item.note)): Clipping | undefined {
  const text = words(item.text)
  if (!text) return undefined
  const page = Number(item.pageno ?? item.page) || undefined
  return {
    text, note, at: luaTime(item.datetime ?? item.time), page, color: colors[words(item.color)] ?? 'paper',
    style: item.drawer === 'underscore' ? 'underline' : 'highlight',
    through: page && typeof pages === 'number' && pages > 0 ? Math.min(1, page / pages) : undefined,
  }
}

/** A book's sidecar, metadata.epub.lua, of this KOReader or an older one. */
function readSidecar(source: string): ClippedBook[] {
  const saved = readLua(source) as Fields
  const about = (saved.doc_props ?? saved.stats ?? {}) as Fields
  const pages = saved.doc_pages ?? (saved.stats as Fields | undefined)?.pages
  let clippings: (Clipping | undefined)[]
  if (saved.annotations) clippings = listed(saved.annotations).filter((item) => item.drawer).map((item) => koreaderClipping(item, pages))
  else {
    // The note was in a bookmark made at the same time, whose text is otherwise the quote again.
    const notes = new Map(listed(saved.bookmarks).map((mark) => [mark.datetime, words(mark.text)]))
    clippings = Object.entries((saved.highlight ?? {}) as Fields).flatMap(([page, items]) => listed(items).map((item) => {
      const note = notes.get(item.datetime) ?? ''
      const automatic = !note || note === words(item.text) || /\d{4}-\d\d-\d\d \d\d:\d\d:\d\d$/.test(note)
      return koreaderClipping({ ...item, pageno: page }, pages, automatic ? '' : note)
    }))
  }
  return [{ title: words(about.title), author: words(about.authors).split('\n')[0], clippings: clippings.filter((c) => c !== undefined) }]
}

/** What KOReader's "Export highlights" writes as JSON, for one book or for all. */
function readExport(source: string): ClippedBook[] {
  const saved = JSON.parse(source) as { documents?: Fields[] } & Fields
  return (saved.documents ?? [saved]).map((document) => ({
    title: words(document.title), author: words(document.author).split('\n')[0],
    clippings: listed(document.entries).map((item) => koreaderClipping(item, document.number_of_pages)).filter((c) => c !== undefined),
  }))
}

/** Reads any of the files. Throws when it's none of them. */
export function readClippings(text: string): { books: ClippedBook[]; loose: number } {
  const start = text.replace(/^\uFEFF/, '').trimStart()
  let read: { books: ClippedBook[]; loose: number } | undefined
  if (/^={10}\s*$/m.test(start)) read = readKindle(start)
  else if (start.startsWith('{')) try { read = { books: readExport(start), loose: 0 } } catch { /* not one of these */ }
  else if (/^(?:--.*\s+)*return\s*\{/.test(start)) read = { books: readSidecar(start), loose: 0 }
  const books = read?.books.filter((b) => b.title && b.clippings.length) ?? []
  if (!read || !books.length) {
    throw new Error('No highlights were found in this file. Choose My Clippings.txt from a Kindle, or a JSON export or a metadata.lua file from KOReader.')
  }
  return { books, loose: read.loose }
}

// --- finding their places -------------------------------------------------------------------

/** The start, the end and the middle of a quote, short enough to look for. */
export function phrases(quote: string) {
  const all = plain(quote)
  const encoder = new TextEncoder()
  const fit = (part: string, end = false) => {
    const chars = [...part]
    while (chars.length > 100 || encoder.encode(chars.join('')).length > 190) { if (end) chars.shift(); else chars.pop() }
    const cut = chars.join('')
    if (cut === part) return part
    const whole = end ? cut.replace(/^\S*\s+/, '') : cut.replace(/\s+\S*$/, '')
    return whole.length > 20 ? whole : cut
  }
  const middle = all.slice(Math.floor(all.length / 3)).replace(/^\S*\s+/, '')
  return [...new Set([fit(all), ...(all.length > 60 ? [fit(all.slice(-60), true), fit(middle.slice(0, 40))] : [])])].filter((p) => p.length > 1)
}

type Found = { results?: { locator: ReadingLocator }[] }
type Placed = Pick<BookDetail, 'id' | 'format' | 'pageCount'>

async function place(of: Placed, clipping: Clipping): Promise<ReadingLocator | undefined> {
  const highlight = plain(clipping.text)
  const look = async (phrase: string) => (await api<Found>('GET', `${bookPath(of.id)}/search?${new URLSearchParams({ q: phrase, limit: '50' })}`)).results ?? []
  const onPage = (page: number): ReadingLocator =>
    ({ href: 'publication.pdf', type: 'application/pdf', locations: { position: page, fragments: [`page=${page}`] }, text: { highlight } })
  if (of.format === 'pdf' && clipping.page && clipping.page <= of.pageCount) return onPage(clipping.page)
  for (const [at, phrase] of phrases(highlight).entries()) {
    const results = await look(phrase).catch(() => [])
    if (!results.length) continue
    const off = ({ locator }: { locator: ReadingLocator }) => Math.abs((locator.locations?.totalProgression ?? 0) - (clipping.through ?? 0))
    const { locator } = clipping.through === undefined ? results[0] : results.reduce((a, b) => off(b) < off(a) ? b : a)
    if (of.format === 'pdf') return onPage(locator.locations?.position ?? 1)
    return { ...locator, text: { highlight, ...(at === 0 && locator.text?.before ? { before: locator.text.before } : {}) } }
  }
  return undefined
}

/** The same quote has the same id each time its file is brought in. */
export function importId(quote: string) {
  let a = 0xdeadbeef, b = 0x41c6ce57
  for (const char of plain(quote)) {
    const code = char.codePointAt(0)!
    a = Math.imul(a ^ code, 2654435761)
    b = Math.imul(b ^ code, 1597334677)
  }
  a = Math.imul(a ^ a >>> 16, 2246822507) ^ Math.imul(b ^ b >>> 13, 3266489909)
  b = Math.imul(b ^ b >>> 16, 2246822507) ^ Math.imul(a ^ a >>> 13, 3266489909)
  return `import-${(a >>> 0).toString(16).padStart(8, '0')}${(b >>> 0).toString(16).padStart(8, '0')}`
}

export type ImportEntry = { id: string; clipping: Clipping; locator: ReadingLocator }
export type ImportBook = { id: string; title: string; authors: string[]; add: ImportEntry[]; have: number; lost: Clipping[] }
export type ImportPlan = { books: ImportBook[]; missing: ClippedBook[]; loose: number }

/** What bringing a file in would add. Saves nothing. */
export async function planImport({ books, loose }: { books: ClippedBook[]; loose: number }, onDone: (done: number, all: number) => void, signal: AbortSignal): Promise<ImportPlan> {
  const find = matcher(await historyOf(true, signal))
  const plan: ImportPlan = { books: [], missing: [], loose }
  const all = books.reduce((n, b) => n + b.clippings.length, 0)
  let done = 0
  for (const theirs of books) {
    const match = find({ id: '', title: theirs.title, author: theirs.author, isbns: [], rating: 0, text: '', status: '', readings: [] })
    const detail = match && await api<BookDetail>('GET', bookPath(match.id), undefined, { signal })
    if (!detail || detail.format !== 'epub' && detail.format !== 'pdf') {
      plan.missing.push(theirs)
      onDone(done += theirs.clippings.length, all)
      continue
    }
    const records = await api<NoteRecord[]>('GET', `${bookPath(detail.id)}/highlights`, undefined, { signal })
    const ids = new Set(records.map((r) => r.id)) // one removed here stays removed
    const quotes = new Set(records.filter((r) => !r.value.deleted).map((r) => plain((r.value.locator as ReadingLocator | undefined)?.text?.highlight ?? '')))
    let into = plan.books.find((b) => b.id === detail.id)
    if (!into) plan.books.push(into = { id: detail.id, title: detail.title, authors: detail.authors, add: [], have: 0, lost: [] })
    for (const entry of into.add) ids.add(entry.id)
    for (const clipping of theirs.clippings) {
      signal.throwIfAborted()
      const id = importId(clipping.text)
      if (ids.has(id) || quotes.has(plain(clipping.text))) into.have++
      else {
        ids.add(id)
        const locator = await place(detail, clipping)
        if (locator) into.add.push({ id, clipping, locator })
        else into.lost.push(clipping)
      }
      onDone(++done, all)
    }
  }
  return plan
}

export async function applyImport(books: ImportBook[], onDone: (done: number) => void) {
  let done = 0
  for (const { id: bookId, add } of books) {
    for (const { id, clipping, locator } of add) {
      await api('PUT', `${bookPath(bookId)}/highlights/${id}`, {
        locator, note: clipping.note.slice(0, 4000), color: clipping.color, style: clipping.style, tags: [],
        updatedAt: clipping.at > 0 ? Math.min(clipping.at, Date.now()) : Date.now(),
      })
      onDone(++done)
    }
  }
}
