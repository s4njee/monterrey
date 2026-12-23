import { expect, test } from 'vitest'
import { placeText } from './koreader'

test('a place says how far, on what and when', () => {
  const place = { device: 'Kobo Libra', updatedAt: Date.parse('2026-12-23T18:04:00'), percentage: 0.426, locator: { href: 'a', type: 'b' } }
  expect(placeText(place, 'en-GB')).toBe('43% on Kobo Libra, 23 Dec 2026, 18:04')
  expect(placeText({ ...place, device: '' }, 'en-GB')).toMatch(/^43% on KOReader, /)
})
