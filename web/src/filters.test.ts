import { expect, test } from 'vitest'
import { filterChips, readBookFilters, shelfHref, termHref, writeBookFilters } from './filters'

const query = 'person=Ada+Writer&tag=Space&tag=Old+%26+new&kind=manga&format=cbz&language=en&yearFrom=1990&yearTo=1999&pagesMin=100&rating=4'

test('filters survive the URL', () => {
  const read = readBookFilters(new URLSearchParams(query))
  expect(read.terms).toEqual([{ role: 'person', name: 'Ada Writer' }, { role: 'tag', name: 'Space' }, { role: 'tag', name: 'Old & new' }])
  expect(String(writeBookFilters(read, new URLSearchParams()))).toBe(query)
})

test('what is not a filter is left out', () => {
  expect(readBookFilters(new URLSearchParams('kind=films&format=doc&yearFrom=soon&rating=-1&pagesMax=0')))
    .toEqual(readBookFilters(new URLSearchParams()))
})

test('a chip takes its own filter off', () => {
  const chips = filterChips(readBookFilters(new URLSearchParams(query)))
  expect(chips.map((c) => c.label)).toEqual(['Ada Writer', 'Space', 'Old & new', 'Manga', 'CBZ', 'English', '1990–1999', '100 pages or more', 'Rated 4 or more'])
  expect(chips[1].without.terms.map((t) => t.name)).toEqual(['Ada Writer', 'Old & new'])
  expect(chips[6].without).toMatchObject({ yearFrom: '', yearTo: '', rating: '4' })
})

test('a listing opens as a shelf', () => {
  expect(shelfHref('status=want&tag=Space')).toBe('/?tag=Space&shelf=want')
  expect(termHref('author', 'A & B')).toBe('/?author=A+%26+B&shelf=all')
})
