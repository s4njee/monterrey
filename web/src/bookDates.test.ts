import { describe, expect, it } from 'vitest'
import { coverDate } from './bookDates'

describe('coverDate', () => {
  it('shows a comic’s cover month, else the year', () => {
    expect(coverDate({ year: 1974, month: 6 }, 'en-US')).toBe('Jun 1974')
    expect(coverDate({ year: 1974 }, 'en-US')).toBe('1974')
    expect(coverDate({ year: 1974, month: 13 }, 'en-US')).toBe('1974')
    expect(coverDate({}, 'en-US')).toBe('')
  })
})
