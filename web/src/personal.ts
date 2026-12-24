// What a reader keeps for themselves: saved filters, the home page's shelves, the order of
// their collections, goals, reading lists, reviews and statistics (B10.3–B10.9).
import { api, bookPath, type BookSummary, type SeriesSummary } from './api'

type Item<T> = { kind: string; id: string; updatedAt: number; value: T }
export type SavedFilter = { name: string; query: string; series: boolean; pinned: boolean }
export type ShelfLayoutChoice = { order: string[]; hidden: string[] }

export const newId = () => crypto.randomUUID?.().replaceAll('-', '') ?? `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 10)}`

export const savedFilters = (signal?: AbortSignal) => api<Item<SavedFilter>[]>('GET', '/api/me/items?kind=filter', undefined, { signal })
  .then((items) => items.sort((a, b) => a.value.name.localeCompare(b.value.name)))
const put = (kind: string, id: string, value: unknown) =>
  api('PUT', `/api/me/items/${kind}/${encodeURIComponent(id)}`, { value, updatedAt: Date.now() })
export const saveFilter = (id: string, value: SavedFilter) => put('filter', id, value)
export const forgetFilter = (id: string) => api('PUT', `/api/me/items/filter/${encodeURIComponent(id)}`, { deleted: true, updatedAt: Date.now() })
export const saveShelves = (value: ShelfLayoutChoice) => put('shelves', 'home', value)
export const saveCollectionOrder = (order: string[]) => put('collections', 'order', { order })
export const saveGoal = (year: number, books: number) => books > 0 ? put('goal', String(year), { books })
  : api('PUT', `/api/me/items/goal/${year}`, { deleted: true, updatedAt: Date.now() })
export const highlightNames = (signal?: AbortSignal) =>
  api<Item<{ names: Record<string, string> }>[]>('GET', '/api/me/items?kind=colors', undefined, { signal }).then((items) => items[0]?.value.names ?? {})
export const saveHighlightNames = (names: Record<string, string>) => put('colors', 'names', { names })
export const goalFor = (year: number, signal?: AbortSignal) => api<Item<{ books: number }>[]>('GET', '/api/me/items?kind=goal', undefined, { signal })
  .then((items) => items.find((i) => i.id === String(year))?.value.books ?? 0)

export type HomeShelf = { id: string; name: string; hidden?: boolean; query: string; books?: BookSummary[]; series?: SeriesSummary[] }
export const homeShelves = (signal?: AbortSignal) => api<{ shelves: HomeShelf[] }>('GET', '/api/home/shelves', undefined, { signal }).then((r) => r.shelves)

/** `list` with the item at `from` moved to `to`. */
export function moved<T>(list: T[], from: number, to: number) {
  if (to < 0 || to >= list.length || from === to) return list
  const next = [...list]
  next.splice(to, 0, ...next.splice(from, 1))
  return next
}

// --- reading lists (B10.6) ---------------------------------------------------------------

export type ListEntry = { bookId: string; series: string; number: string; volume: string; year: string }
export type ListItem = ListEntry & { book: BookSummary | null }
export type ListSummary = {
  id: string; name: string; description?: string; owner: string; mine: boolean; shared: boolean
  entries: number; books: number; finished: number; updatedAt: number; cover: BookSummary['cover']
}
export type ListDetail = ListSummary & { continue: BookSummary | null; items: ListItem[] }
export const listsPage = '/lists'
export const listPath = (id: string) => `/api/lists/${encodeURIComponent(id)}`
export const listHref = (id: string) => `${listsPage}/${encodeURIComponent(id)}`
export const readingLists = (signal?: AbortSignal) => api<ListSummary[]>('GET', '/api/lists', undefined, { signal })
export const bookEntry = (bookId: string): ListEntry => ({ bookId, series: '', number: '', volume: '', year: '' })
/** The order a list's books are read in, for what comes after one (B10.2). */
export const listOrder = (id: string) => String(new URLSearchParams({ list: id }))
const entryOf = ({ bookId, series, number, volume, year }: ListEntry): ListEntry => ({ bookId, series, number, volume, year })
export const saveEntries = (id: string, items: ListEntry[]) => api<ListDetail>('PATCH', listPath(id), { entries: items.map(entryOf) })

/** Adds books to a list, leaving out those it has. Returns how many were added. */
export async function addToList(id: string, books: string[]) {
  const list = await api<ListDetail>('GET', listPath(id))
  const added = books.filter((book) => !list.items.some((item) => item.bookId === book))
  if (added.length) await saveEntries(id, [...list.items, ...added.map(bookEntry)])
  return added.length
}

/** What a missing entry is looked for by: "Paper Garden #12 (1994)". */
export function entryName(e: ListEntry) {
  return [e.series, e.volume && e.volume !== e.year ? `Vol. ${e.volume}` : '', e.number ? `#${e.number}` : '', e.year ? `(${e.year})` : ''].filter(Boolean).join(' ')
}

// --- ratings and the diary (B10.8) ---------------------------------------------------------

export type Review = { rating: number; text: string }
export type Reading = { startedAt?: number; finishedAt?: number; stoppedAt?: number }
export type DiaryItem = { kind: 'review'; id: ''; updatedAt: number; value: Review } | { kind: 'reading'; id: string; updatedAt: number; value: Reading }
export const diaryOf = (book: string, signal?: AbortSignal) => api<DiaryItem[]>('GET', `${bookPath(book)}/diary`, undefined, { signal })
export const saveReview = (book: string, { rating, text }: Review) => api('PUT', `${bookPath(book)}/review`, { rating, text, updatedAt: Date.now() })
export const saveReading = (book: string, id: string, reading: Reading & { deleted?: boolean }) =>
  api('PUT', `${bookPath(book)}/readings/${encodeURIComponent(id)}`, { ...reading, updatedAt: Date.now() })

/** A day of a date input, in this time zone, as the middle of that day. */
export function dayToMs(day: string) {
  const [y, m, d] = day.split('-').map(Number)
  return y && m && d ? new Date(y, m - 1, d, 12).getTime() : 0
}
export function msToDay(ms: number | undefined) {
  if (!ms) return ''
  const d = new Date(ms)
  return `${String(d.getFullYear()).padStart(4, '0')}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
}
export const dayText = (ms: number) => new Date(ms).toLocaleDateString(undefined, { day: 'numeric', month: 'short', year: 'numeric' })

/** "3 – 12 Mar 2026", "Since 3 Mar 2026", "Finished 12 Mar 2026". */
export function readingText(r: Reading) {
  const end = r.finishedAt ?? r.stoppedAt
  const how = r.stoppedAt ? 'Stopped' : 'Finished'
  if (!end) return r.startedAt ? `Reading since ${dayText(r.startedAt)}` : ''
  if (!r.startedAt) return `${how} ${dayText(end)}`
  return msToDay(r.startedAt) === msToDay(end) ? `${r.stoppedAt ? 'Stopped' : 'Read'} on ${dayText(end)}`
    : `${dayText(r.startedAt)} to ${dayText(end)}${r.stoppedAt ? ', stopped' : ''}`
}

// --- statistics (B10.9) --------------------------------------------------------------------

export type StatTotal = { seconds: number; pages: number; finished: number }
export type Stats = {
  year: number; total: StatTotal; days: { day: string; seconds: number; pages: number }[]
  years: (StatTotal & { year: number })[]; currentStreak: number; longestStreak: number
  authors: { name: string; books: number; seconds: number }[]
  finished: { bookId: string; title: string; authors: string[]; startedAt?: number; finishedAt: number }[]
}
export const timeZone = () => Intl.DateTimeFormat().resolvedOptions().timeZone || 'UTC'

export function duration(seconds: number) {
  const minutes = Math.round(seconds / 60)
  if (seconds > 0 && !minutes) return 'under a minute'
  if (minutes < 60) return `${minutes} min`
  const hours = Math.floor(minutes / 60)
  return hours < 100 && minutes % 60 ? `${hours}h ${minutes % 60}m` : `${hours.toLocaleString()}h`
}

/** Seconds and pages of each month of the year. */
export function monthsOf(days: Stats['days']) {
  const months = Array.from({ length: 12 }, () => ({ seconds: 0, pages: 0 }))
  for (const d of days) {
    const month = months[Number(d.day.slice(5, 7)) - 1]
    if (month) { month.seconds += d.seconds; month.pages += d.pages }
  }
  return months
}

/** Runs `work` on each item, a few at a time. Throws the first failure, after the rest have run. */
export async function eachOf<T>(items: T[], work: (item: T) => Promise<unknown>) {
  const waiting = [...items]
  let failed: unknown
  await Promise.all(Array.from({ length: Math.min(4, items.length) }, async () => {
    for (let item = waiting.shift(); item !== undefined; item = waiting.shift()) {
      try { await work(item) } catch (e) { failed ??= e }
    }
  }))
  if (failed) throw failed
}
