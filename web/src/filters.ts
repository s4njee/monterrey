// Filters that combine (B10.5): who made a book, what it's about, and what it is. They
// travel in the library's URL, in a saved filter and to the server as the same query.
import type { LibraryKind } from './api'

/** Roles a book can be browsed by, in the order the Browse page lists them. */
export const roles = {
  author: 'Authors', artist: 'Artists', crew: 'Editors and translators', genre: 'Genres', tag: 'Tags', publisher: 'Publishers',
  character: 'Characters', team: 'Teams', arc: 'Story arcs',
} as const
export type Role = keyof typeof roles
/** Any of the people who made a book, as well as the roles. */
export type TermRole = Role | 'person'
export type Term = { role: TermRole; name: string }

export type BookFilters = {
  terms: Term[]
  kind: '' | LibraryKind
  format: string
  language: string
  yearFrom: string
  yearTo: string
  pagesMin: string
  pagesMax: string
  rating: string
}

export const noFilters: BookFilters = {
  terms: [], kind: '', format: '', language: '', yearFrom: '', yearTo: '', pagesMin: '', pagesMax: '', rating: '',
}
export const formats = [['', 'Any format'], ['epub', 'EPUB'], ['pdf', 'PDF'], ['comics', 'Any comic'], ['cbz', 'CBZ'],
  ['cbr', 'CBR'], ['cb7', 'CB7'], ['cbt', 'CBT'], ['images', 'Image folder']] as const
export const kinds = [['', 'Any kind'], ['books', 'Books'], ['comics', 'Comics'], ['manga', 'Manga']] as const

const termRoles = ['person', ...Object.keys(roles)] as TermRole[]
const plain = ['kind', 'format', 'language', 'yearFrom', 'yearTo', 'pagesMin', 'pagesMax', 'rating'] as const

export function readBookFilters(query: URLSearchParams): BookFilters {
  const out: BookFilters = { ...noFilters, terms: termRoles.flatMap((role) =>
    query.getAll(role).filter(Boolean).map((name) => ({ role, name }))).slice(0, 20) }
  if (kinds.some(([id]) => id === query.get('kind'))) out.kind = query.get('kind') as BookFilters['kind']
  if (formats.some(([id]) => id === query.get('format'))) out.format = query.get('format') ?? ''
  out.language = (query.get('language') ?? '').slice(0, 35)
  for (const name of ['yearFrom', 'yearTo', 'pagesMin', 'pagesMax', 'rating'] as const) {
    if (/^[1-9]\d{0,5}$/.test(query.get(name) ?? '')) out[name] = query.get(name) ?? ''
  }
  return out
}

export function writeBookFilters(filters: BookFilters, query: URLSearchParams) {
  for (const { role, name } of filters.terms) query.append(role, name)
  for (const name of plain) if (filters[name]) query.set(name, filters[name])
  return query
}

export function languageName(code: string) {
  try { return new Intl.DisplayNames(undefined, { type: 'language' }).of(code) ?? code } catch { return code }
}

function range(from: string, to: string, unit: string) {
  if (from && to) return from === to ? `${from}${unit}` : `${from}–${to}${unit}`
  return from ? `${from}${unit} or more` : `Up to ${to}${unit}`
}

/** Each filter in words, with what's left when it's taken off. */
export function filterChips(f: BookFilters): { label: string; without: BookFilters }[] {
  const chips = f.terms.map((term, i) => ({ label: term.name, without: { ...f, terms: f.terms.filter((_, j) => j !== i) } }))
  const add = (label: string, change: Partial<BookFilters>) => chips.push({ label, without: { ...f, ...change } })
  if (f.kind) add(kinds.find(([id]) => id === f.kind)?.[1] ?? f.kind, { kind: '' })
  if (f.format) add(formats.find(([id]) => id === f.format)?.[1] ?? f.format, { format: '' })
  if (f.language) add(languageName(f.language), { language: '' })
  if (f.yearFrom || f.yearTo) {
    add(f.yearFrom && f.yearTo ? range(f.yearFrom, f.yearTo, '') : f.yearFrom ? `Since ${f.yearFrom}` : `Up to ${f.yearTo}`, { yearFrom: '', yearTo: '' })
  }
  if (f.pagesMin || f.pagesMax) add(range(f.pagesMin, f.pagesMax, ' pages'), { pagesMin: '', pagesMax: '' })
  if (f.rating) add(f.rating === '5' ? 'Rated 5' : `Rated ${f.rating} or more`, { rating: '' })
  return chips
}

/** The library page a listing's query opens: its status is a tab there. */
export function shelfHref(query: string) {
  const q = new URLSearchParams(query)
  q.set('shelf', q.get('status') || 'all')
  q.delete('status')
  return `/?${q}`
}

/** The page of everything by a person, or in a genre, tag and so on. */
export const termHref = (role: TermRole, name: string) => shelfHref(String(new URLSearchParams({ [role]: name })))
