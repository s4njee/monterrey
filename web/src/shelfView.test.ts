import { expect, it } from 'vitest'
import { shelfViewOf } from './shelfView'

it('shows series in comics and manga libraries, and books elsewhere, until told otherwise', () => {
  expect(shelfViewOf(undefined, 'manga')).toEqual({ show: 'series', layout: 'titles' })
  expect(shelfViewOf(undefined, 'comics').show).toBe('series')
  expect(shelfViewOf(undefined, 'books')).toEqual({ show: 'books', layout: 'covers' })
  expect(shelfViewOf(undefined, undefined).show).toBe('books')
  expect(shelfViewOf({ show: 'books', layout: 'list' }, 'manga')).toEqual({ show: 'books', layout: 'list' })
  expect(shelfViewOf({ layout: 'nonsense' as never }, 'books').layout).toBe('covers')
})
