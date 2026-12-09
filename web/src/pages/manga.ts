// The Manga page's list (desktop/core/src/manga.rs) and how it's shelved.

export type MangaSeries = {
  id: number
  title: string
  publisher: string
  /** The services offering it in the reader's country, in the list's order. */
  services: string[]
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

/** The country picked as "somewhere else": only services offered everywhere are shown. */
export const elsewhere = 'ZZ'

function fold(text: string) {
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
