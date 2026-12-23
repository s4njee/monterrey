import { describe, expect, it } from 'vitest'
import { bookPagePolicy } from './bookContent'

describe('the policy on a book page', () => {
  const policy = bookPagePolicy({ base: 'B', style: 'S blob:', image: 'I data:', font: 'F', media: 'M' })

  it('starts from nothing and never allows scripts, frames or requests', () => {
    expect(policy).toContain("default-src 'none'")
    expect(policy).toContain("connect-src 'none'")
    expect(policy).toContain("form-action 'none'")
    expect(policy).not.toMatch(/script-src|frame-src|object-src|unsafe-eval/)
  })

  it('lets the book keep its styles, pictures, fonts and sound', () => {
    expect(policy).toContain("style-src S blob: 'unsafe-inline'")
    expect(policy).toContain('img-src I data:')
    expect(policy).toContain('font-src F')
    expect(policy).toContain('media-src M')
  })
})
