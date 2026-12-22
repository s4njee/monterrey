import { describe, expect, it, test } from 'vitest'
import shared from '../../../design/pdf-crop.json'
import { bookCrop, cropSample, inkBox, moveSide, pageCrop, uncropped, type InkBox } from './pdfCrop'

const asBox = (raw: unknown): InkBox => {
  if (raw === null) return undefined
  if (raw === 'whole') return 'whole'
  const [left, top, right, bottom] = raw as number[]
  return { left, top, right, bottom }
}

describe('finding the text area', () => {
  for (const page of shared.boxes) {
    test(page.name, () => {
      const light = new Uint8Array(page.width * page.height).fill(page.paper)
      for (const [x, y, w, h, v, gap = 1] of page.ink) {
        for (let row = y; row < y + h; row += gap) light.fill(v, row * page.width + x, row * page.width + x + w)
      }
      const found = inkBox(light, page.width, page.height)
      const want = asBox(page.box)
      if (!want || want === 'whole') expect(found).toBe(want)
      else expect(found).toEqual({ left: want.left / page.width, top: want.top / page.height,
        right: want.right / page.width, bottom: want.bottom / page.height })
    })
  }
  for (const book of shared.books) {
    test(book.name, () => {
      const crop = bookCrop(new Map(Object.entries(book.pages).map(([page, box]) => [Number(page), asBox(box)])))
      const sides = (c: { left: number; top: number; right: number; bottom: number }) => [c.left, c.top, c.right, c.bottom]
      sides(crop.odd).forEach((v, i) => expect(v).toBeCloseTo(book.odd[i], 3))
      sides(crop.even).forEach((v, i) => expect(v).toBeCloseTo(book.even[i], 3))
      expect(crop.whole).toEqual(book.whole)
    })
  }
  test('the pages read', () => {
    for (const { count, pages } of shared.samples) expect(cropSample(count)).toEqual(pages)
  })
})

it('crops odd and even pages apart and leaves whole pages', () => {
  const crop = { odd: { left: 0.2, top: 0, right: 1, bottom: 1 }, even: { left: 0, top: 0, right: 0.8, bottom: 1 }, whole: [1] }
  expect(pageCrop(crop, 1)).toBeUndefined()
  expect(pageCrop(crop, 2)).toBe(crop.even)
  expect(pageCrop(crop, 3)).toBe(crop.odd)
  expect(pageCrop(undefined, 3)).toBeUndefined()
})

it('keeps some of the page between two sides moved by hand', () => {
  expect(moveSide(uncropped, 'left', 0.9).left).toBe(0.7)
  expect(moveSide(uncropped, 'bottom', 0.1).bottom).toBe(0.3)
  expect(moveSide(uncropped, 'top', -1).top).toBe(0)
})
