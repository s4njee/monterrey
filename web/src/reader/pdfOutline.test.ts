import { expect, it } from 'vitest'
import { outlineLengths } from './pdfOutline'

it('measures each entry up to the next one that is not inside it', () => {
  const leaf = (id: string, page?: number) => ({ id, title: id, page, children: [] })
  const lengths = outlineLengths([
    { ...leaf('a', 1), children: [leaf('a1', 1), leaf('a2', 4)] },
    { ...leaf('part'), children: [leaf('b', 9), leaf('c', 9), leaf('d', 12)] },
  ], 20)
  expect(Object.fromEntries(lengths)).toEqual({ a: 8, a1: 3, a2: 5, part: 12, b: 3, c: 3, d: 9 })
})
