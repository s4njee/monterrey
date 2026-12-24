import { expect, test } from 'vitest'
import { eInkLook, parseEInk } from './eInk'
import { contrast } from './colors'

test('off until it is turned on, and unreadable settings fall back', () => {
  for (const saved of [null, '', '{', 'null', '{"on":"yes"}']) expect(parseEInk(saved)).toEqual({ on: false, every: 5 })
  expect(parseEInk('{"on":true,"every":0}')).toEqual({ on: true, every: 0 })
  expect(parseEInk('{"on":true,"every":7}')).toEqual({ on: true, every: 5 })
})

test('the page has all the contrast there is', () => {
  expect(contrast(eInkLook.pageColors.ink, eInkLook.pageColors.bg)).toBeCloseTo(21)
})
