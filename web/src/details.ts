// A book's details as an admin edits them (B10.4), and what a source found (B10.10).

export const adminBook = (id: string) => `/api/admin/books/${encodeURIComponent(id)}`

export type DetailValue = string | number | boolean | string[] | null | undefined
export type Details = Record<string, DetailValue>
export type AdminBook = { details: Details; locked: string[]; comic: boolean; pages: number
  /** Only admins are told these. */
  path?: string; uploaded?: boolean }
export type Field = { name: string; label: string; type: 'text' | 'long' | 'names' | 'number' | 'check'
  /** Only comics have it. */ comic?: boolean
  /** It's different in every book, so a selection doesn't offer it. */ own?: boolean }

export const fields: Field[] = [
  { name: 'title', label: 'Title', type: 'text', own: true },
  { name: 'subtitle', label: 'Subtitle', type: 'text', own: true },
  { name: 'series', label: 'Series', type: 'text' },
  { name: 'number', label: 'Number in series', type: 'number', own: true },
  { name: 'volume', label: 'Volume', type: 'number', comic: true, own: true },
  { name: 'chapter', label: 'Chapter', type: 'number', comic: true, own: true },
  { name: 'special', label: 'A special: an annual, one-shot or extra', type: 'check', comic: true, own: true },
  { name: 'publisher', label: 'Publisher', type: 'text' },
  { name: 'year', label: 'Year', type: 'number' },
  { name: 'month', label: 'Month', type: 'number' },
  { name: 'language', label: 'Language, such as en', type: 'text' },
  { name: 'ageRating', label: 'Age rating', type: 'text' },
  { name: 'description', label: 'Description', type: 'long' },
  { name: 'authors', label: 'Authors', type: 'names' },
  { name: 'writers', label: 'Writers', type: 'names', comic: true },
  { name: 'pencillers', label: 'Pencillers', type: 'names', comic: true },
  { name: 'inkers', label: 'Inkers', type: 'names', comic: true },
  { name: 'colorists', label: 'Colourists', type: 'names', comic: true },
  { name: 'letterers', label: 'Letterers', type: 'names', comic: true },
  { name: 'coverArtists', label: 'Cover artists', type: 'names', comic: true },
  { name: 'editors', label: 'Editors', type: 'names' },
  { name: 'translators', label: 'Translators', type: 'names' },
  { name: 'genres', label: 'Genres', type: 'names' },
  { name: 'tags', label: 'Tags', type: 'names' },
  { name: 'characters', label: 'Characters', type: 'names', comic: true },
  { name: 'teams', label: 'Teams', type: 'names', comic: true },
  { name: 'storyArcs', label: 'Story arcs', type: 'names', comic: true },
]
export const fieldLabel = (name: string) => name === 'cover' ? 'Cover' : fields.find((f) => f.name === name)?.label ?? name

/** The fields of a form for a comic, a book, or several at once. */
export const fieldsFor = (comic: boolean, many: boolean) => fields.filter((f) =>
  (comic ? f.name !== 'authors' || many : !f.comic) && !(many && f.own))

export type FormValue = string | boolean
export function toForm(field: Field, value: DetailValue): FormValue {
  if (field.type === 'check') return value === true
  if (Array.isArray(value)) return value.join('\n')
  return value === null || value === undefined ? '' : String(value)
}
export const namesOf = (text: string) => [...new Set(text.split('\n').map((s) => s.trim()).filter(Boolean))]
export function fromForm(field: Field, value: FormValue): DetailValue {
  if (field.type === 'check') return value === true
  const text = String(value)
  if (field.type === 'names') return namesOf(text)
  if (field.type === 'number') return text.trim() === '' ? null : Number(text)
  return text.trim()
}

/** What changed in one book's form, to send. */
export function changesOf(form: Record<string, FormValue>, was: Details, list: Field[]) {
  const set: Details = {}
  for (const field of list) {
    const next = fromForm(field, form[field.name] ?? '')
    if (JSON.stringify(next) !== JSON.stringify(fromForm(field, toForm(field, was[field.name])))) set[field.name] = next
  }
  return set
}

/** What a form for several books sends: only what was filled in. Names are added, or replace those there. */
export function changesOfMany(form: Record<string, FormValue>, list: Field[], replace: boolean) {
  const set: Details = {}, add: Record<string, string[]> = {}
  for (const field of list) {
    const value = form[field.name]
    if (value === undefined || value === '' || value === false) continue
    if (field.type === 'names' && !replace) add[field.name] = namesOf(String(value))
    else set[field.name] = fromForm(field, value)
  }
  return { set, add }
}

// --- online sources ---------------------------------------------------------------------------

export type Source = { name: string; title: string; for: string; receives: string; needsKey: boolean; site: string; enabled: boolean; hasKey: boolean }
export type Match = {
  id: string; title: string; series?: string; number?: string; year?: number; month?: number; publisher?: string; description?: string
  authors?: string[]; artists?: string[]; genres?: string[]; tags?: string[]; characters?: string[]; page: string; hasCover: boolean
}

/** What a match says, by the field it goes in. `series` is for a whole series, where a title is the series' name. */
export function matchDetails(m: Match, comic: boolean, series: boolean): Details {
  const number = m.number && Number.isFinite(Number(m.number)) ? Number(m.number) : undefined
  const all: Details = {
    ...(series ? {} : { title: m.title, series: m.series, number, year: m.year, month: m.month }),
    publisher: m.publisher, description: m.description, [comic ? 'writers' : 'authors']: m.authors,
    ...(comic ? { pencillers: m.artists, characters: m.characters } : {}), genres: m.genres, tags: m.tags,
  }
  return Object.fromEntries(Object.entries(all).filter(([, v]) => v !== undefined && v !== '' && !(Array.isArray(v) && !v.length)))
}

export const showValue = (value: DetailValue) => Array.isArray(value) ? value.join(', ') : value === null || value === undefined ? '' : String(value)
const isEmpty = (value: DetailValue) => showValue(value) === '' || value === false

/** Each field a match would change. Only what's missing is ticked, and a locked field can't be. */
export function reviewMatch(found: Details, now: Details, locked: string[]) {
  return Object.entries(found).filter(([name, value]) => showValue(value) !== showValue(now[name]))
    .map(([name, value]) => ({ name, value, now: now[name], locked: locked.includes(name), take: !locked.includes(name) && isEmpty(now[name]) }))
}
