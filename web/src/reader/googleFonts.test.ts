import { describe, expect, it } from 'vitest'
import { searchGoogleFonts } from './googleFonts'
import { sanitizeType } from './typography'

const families = ['Noto Sans Arabic', 'Lora', 'Open Sans Condensed', 'Open Sans', 'Café Sans', 'Sansita']
  .map((name, i) => ({ name, id: String(i) }))
const search = (query: string) => searchGoogleFonts(families, query).map(({ name }) => name)

describe('Google Fonts', () => {
  it('ranks the exact family before longer names and normalizes typing', () => {
    expect(search(' OPENSANS ')).toEqual(['Open Sans', 'Open Sans Condensed'])
    expect(search('cafe')).toEqual(['Café Sans'])
    expect(search('arab noto')).toEqual(['Noto Sans Arabic'])
    expect(search('Lora')).toEqual(['Lora'])
    expect(search('no such font')).toEqual([])
    expect(search(' ')).toEqual([])
  })

  it('persists catalog selections only as verified-format device font identifiers', () => {
    expect(sanitizeType({ font: 'google-0123456789abcdef01234567' })).toEqual({ font: 'google-0123456789abcdef01234567' })
    expect(sanitizeType({ font: 'google-../../font.ttf' })).toEqual({})
  })
})
