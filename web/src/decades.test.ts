import { describe, expect, it } from 'vitest'
import { isDecade, yearsOf } from './decades'

describe('decades', () => {
  it('accepts years ending in 0, and undated', () => {
    expect(['1960', '2010', 'undated'].every(isDecade)).toBe(true)
    expect(['1965', '196', '19600', '3000', ''].some(isDecade)).toBe(false)
  })

  it('lists a decade’s years', () => {
    expect(yearsOf('1960')).toEqual(['1960', '1961', '1962', '1963', '1964', '1965', '1966', '1967', '1968', '1969'])
  })
})
