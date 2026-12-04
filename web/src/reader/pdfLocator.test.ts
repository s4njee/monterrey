import { describe, expect, it } from 'vitest'
import { pdfLocator, restorePdf } from './pdfLocator'

describe('PDF positions', () => {
  it('saves the page as the position', () => {
    expect(pdfLocator(5, 12)).toEqual({
      href: 'publication.pdf', type: 'application/pdf',
      locations: { position: 6, fragments: ['page=6'], progression: 0, totalProgression: 0.5 },
    })
  })

  it('reads positions from other clients', () => {
    expect(restorePdf(12, pdfLocator(5, 12))).toBe(5)
    // Readium's navigators on another device may name the file differently.
    expect(restorePdf(12, { href: '/book.pdf', type: 'application/pdf', locations: { fragments: ['page=9'] } })).toBe(8)
    expect(restorePdf(12, { href: 'book.pdf#page=3', type: 'application/pdf' })).toBe(2)
    expect(restorePdf(12, { href: 'x', type: 'application/pdf', locations: { totalProgression: 0.25 } })).toBe(2)
    expect(restorePdf(12, { href: 'x', type: 'application/pdf', locations: { position: 40 } })).toBe(11)
    expect(restorePdf(12, undefined)).toBe(0)
  })
})
