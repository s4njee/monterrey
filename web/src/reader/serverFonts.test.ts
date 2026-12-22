import { describe, expect, it } from 'vitest'
import { fontFamily, fontStack, sanitize } from './readingSettings'
import { serverFontId, serverFontRule } from './serverFonts'

describe('fonts an admin uploaded (B3.9)', () => {
  it('are chosen as server:<id>', () => {
    expect(sanitize({ font: 'server:0123456789abcdef' })).toEqual({ font: 'server:0123456789abcdef' })
    for (const bad of ['server:../etc', 'server:0123', 'comic-sans']) expect(sanitize({ font: bad })).toEqual({})
    expect(serverFontId('server:0123456789abcdef')).toBe('0123456789abcdef')
    expect(serverFontId('literata')).toBeUndefined()
  })

  it('go by a family of their own, loaded from the server', () => {
    expect(fontFamily('server:0123456789abcdef')).toBe('cafe-font-0123456789abcdef')
    expect(fontStack('cafe-font-0123456789abcdef')).toBe('"cafe-font-0123456789abcdef", serif')
    expect(serverFontRule({ id: '0123456789abcdef', format: 'woff2' }, 'https://books.example'))
      .toBe('@font-face{font-family:"cafe-font-0123456789abcdef";src:url("https://books.example/api/fonts/0123456789abcdef") format("woff2");font-display:swap}')
  })
})
