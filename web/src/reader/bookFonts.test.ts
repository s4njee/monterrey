import { describe, expect, it } from 'vitest'
import cases from '../../../design/book-fonts.json'
import { namesFont } from './bookFonts'

describe('namesFont (design/book-fonts.json)', () => {
  for (const c of cases.cases) {
    it(c.name, () => {
      expect(namesFont(c.css, c.resources)).toBe(c.names)
    })
  }
})
