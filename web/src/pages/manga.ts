// The Manga page's list (desktop/core/src/manga.rs) and how it's shelved.

export type MangaSeries = {
  id: number
  title: string
  publisher: string
  /** The services offering it in the reader's country, in the list's order. */
  services: string[]
  /** The page on each service: only from a server. The desktop shell looks its own up. */
  links?: Record<string, string>
  anilist: string
  /** Whether a cover can be asked for. */
  cover: boolean
  followed: boolean
}
export type MangaService = { name: string; about: string; home: string; regions: string[] | null; available: boolean }
export type MangaListing = {
  country: string
  countries: string[]
  /** Followed series, newest first. */
  follows: number[]
  services: MangaService[]
  series: MangaSeries[]
}
export type MangaShelf = { key: string; title: string; about?: string; service?: string; series: MangaSeries[] }

/** A comic that may be kept: in the public domain, or openly licensed (backlog B9.5). */
export type FreeComic = {
  id: string
  title: string
  author: string
  year?: number
  number?: number
  page: string
  size?: number
  /** Came out after the reader followed the series. */
  new: boolean
  /** Set once it's in the library. */
  bookId?: string
  state?: 'downloading' | 'failed'
  error?: string
}
export type FreeShelf = {
  id: string
  title: string
  about: string
  page: string
  source: string
  licence: { name: string; url: string }
  /** Still published, so it can be followed. */
  followable: boolean
  followed: boolean
  /** The newest issues couldn't be looked up. */
  unavailable: boolean
  items: FreeComic[]
}
export type FreeListing = { canDownload: boolean; shelves: FreeShelf[] }

/** The country picked as "somewhere else": only services offered everywhere are shown. */
export const elsewhere = 'ZZ'

export function fold(text: string) {
  return text.normalize('NFKD').replace(/\p{M}/gu, '').toLowerCase()
}

/** Following first, then a shelf for each service offered in the reader's country. */
export function mangaShelves(listing: MangaListing, filter = ''): MangaShelf[] {
  const term = fold(filter.trim())
  const matches = (series: MangaSeries) =>
    !term || fold(series.title).includes(term) || fold(series.publisher).includes(term)
  const byId = new Map(listing.series.map((series) => [series.id, series]))
  const shelves: MangaShelf[] = []
  const following = listing.follows.flatMap((id) => byId.get(id) ?? []).filter(matches)
  if (following.length) shelves.push({ key: 'following', title: 'Following', series: following })
  for (const service of listing.services) {
    if (!service.available) continue
    const series = listing.series.filter((s) => s.services.includes(service.name) && matches(s))
    if (series.length) {
      shelves.push({ key: `service:${service.name}`, title: service.name, about: service.about, service: service.name, series })
    }
  }
  return shelves
}

export function countryName(code: string, locale?: string) {
  if (code === elsewhere) return 'Somewhere else'
  try {
    return new Intl.DisplayNames(locale, { type: 'region' }).of(code) ?? code
  } catch {
    return code
  }
}
