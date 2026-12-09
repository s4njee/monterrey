import { describe, expect, it } from 'vitest'
import { countryName, elsewhere, mangaShelves, type MangaListing, type MangaSeries } from './manga'

const series = (id: number, title: string, services: string[]): MangaSeries =>
  ({ id, title, publisher: 'Shueisha', services, anilist: '', cover: true, followed: false })

const listing: MangaListing = {
  country: 'FR',
  countries: ['GB', 'US'],
  follows: [3, 1, 99],
  services: [
    { name: 'MANGA Plus', about: 'Free chapters.', home: '', regions: null, available: true },
    { name: 'VIZ Shonen Jump', about: 'Latest three.', home: '', regions: ['GB', 'US'], available: false },
    { name: 'WEBTOON', about: 'Episodes.', home: '', regions: null, available: true },
  ],
  series: [series(1, 'One Piece', ['MANGA Plus']), series(2, 'Pokémon Adventures', ['MANGA Plus']), series(3, 'Lookism', ['WEBTOON'])],
}

describe('mangaShelves', () => {
  it('puts followed series first, newest first, then a shelf per offered service', () => {
    const shelves = mangaShelves(listing)
    expect(shelves.map((s) => s.title)).toEqual(['Following', 'MANGA Plus', 'WEBTOON'])
    expect(shelves[0]?.series.map((s) => s.id)).toEqual([3, 1])
    expect(shelves[1]).toMatchObject({ service: 'MANGA Plus', about: 'Free chapters.' })
    expect(shelves[1]?.series.map((s) => s.id)).toEqual([1, 2])
  })

  it('filters by title or publisher, ignoring case and accents, and drops empty shelves', () => {
    expect(mangaShelves(listing, ' pokemon ').map((s) => [s.title, s.series.length])).toEqual([['MANGA Plus', 1]])
    expect(mangaShelves(listing, 'shueisha').map((s) => s.title)).toEqual(['Following', 'MANGA Plus', 'WEBTOON'])
    expect(mangaShelves(listing, 'nothing like it')).toEqual([])
  })
})

describe('countryName', () => {
  it('names countries, and the somewhere-else choice', () => {
    expect(countryName('GB', 'en')).toBe('United Kingdom')
    expect(countryName(elsewhere, 'en')).toBe('Somewhere else')
  })
})
