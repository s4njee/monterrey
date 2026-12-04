import { describe, expect, it } from 'vitest'
import { areaFor, clampZoom, zoomStep } from './fixedLayout'

const reader = { width: 1000, height: 600 }
const page = { width: 600, height: 800 }

describe('areaFor', () => {
  it('fits the whole page in the reader', () => {
    expect(areaFor({ fit: 'page', zoom: 1 }, reader, page, 1)).toEqual(reader)
  })
  it('makes room for one page at the reader’s width', () => {
    expect(areaFor({ fit: 'width', zoom: 1 }, reader, page, 1)).toEqual({ width: 1000, height: 1333 })
  })
  it('makes room for a spread at the reader’s width', () => {
    expect(areaFor({ fit: 'width', zoom: 1 }, reader, page, 2)).toEqual({ width: 1000, height: 667 })
  })
  it('never makes a wide page shorter than the reader', () => {
    expect(areaFor({ fit: 'width', zoom: 1 }, reader, { width: 1600, height: 800 }, 1)).toEqual(reader)
  })
  it('fits the page until its size is known', () => {
    expect(areaFor({ fit: 'width', zoom: 1 }, reader, undefined, 1)).toEqual(reader)
  })
  it('zooms on top of the fit', () => {
    expect(areaFor({ fit: 'page', zoom: 2 }, reader, page, 1)).toEqual({ width: 2000, height: 1200 })
    expect(areaFor({ fit: 'width', zoom: 1.5 }, reader, page, 1)).toEqual({ width: 1500, height: 2000 })
  })
})

describe('zoom steps', () => {
  it('steps by a quarter and stays within 100–400%', () => {
    expect(zoomStep(1, 1)).toBe(1.25)
    expect(zoomStep(1.25, -1)).toBe(1)
    expect(zoomStep(1, -1)).toBe(1)
    expect(zoomStep(4, 1)).toBe(4)
    expect(clampZoom(Number.NaN)).toBe(1)
  })
})
