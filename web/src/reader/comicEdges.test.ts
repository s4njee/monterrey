import { describe, expect, it } from 'vitest'
import { backgroundColor, cropStyle, pageEdges, trimmed } from './comicEdges'

/** A page of `w`×`h` pixels: `fill` everywhere, `art` inside the box. */
function page(w: number, h: number, fill: number, art?: { x: number; y: number; w: number; h: number; value: number }) {
  const data = new Uint8ClampedArray(w * h * 4)
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      const inside = art && x >= art.x && x < art.x + art.w && y >= art.y && y < art.y + art.h
      const v = inside ? art.value : fill
      data.set([v, v, v, 255], (y * w + x) * 4)
    }
  }
  return data
}

describe('pageEdges', () => {
  it('finds a white border and keeps a pixel of it', () => {
    const { color, crop } = pageEdges(page(100, 150, 255, { x: 10, y: 15, w: 80, h: 120, value: 90 }), 100, 150)
    expect(color).toBe('#ffffff')
    expect(crop).toEqual({ left: 0.09, top: 14 / 150, right: 0.91, bottom: 1 - 14 / 150 })
  })
  it('finds a black border', () => {
    const { color, crop } = pageEdges(page(100, 100, 0, { x: 5, y: 0, w: 90, h: 100, value: 160 }), 100, 100)
    expect(color).toBe('#494949') // the art runs to the top and bottom: the edge's colour is the mix
    expect(crop.left).toBeCloseTo(0.04)
    expect(crop.right).toBeCloseTo(0.96)
    expect([crop.top, crop.bottom]).toEqual([0, 1])
  })
  it('leaves art that runs to the edge, and a coloured edge, alone', () => {
    expect(pageEdges(page(60, 90, 120), 60, 90)).toEqual({ color: '#787878', crop: { left: 0, top: 0, right: 1, bottom: 1 } })
  })
  it('never takes more than a fifth from a side, and keeps a blank page whole', () => {
    const sky = pageEdges(page(100, 100, 255, { x: 0, y: 60, w: 100, h: 40, value: 30 }), 100, 100)
    expect(sky.crop.top).toBeCloseTo(0.19)
    expect(pageEdges(page(40, 40, 255), 40, 40).crop).toEqual({ left: 0, top: 0, right: 1, bottom: 1 })
  })
  it('passes over specks of dust in a border', () => {
    const data = page(100, 100, 255, { x: 10, y: 10, w: 80, h: 80, value: 50 })
    data.set([0, 0, 0, 255], (2 * 100 + 50) * 4) // one dark speck on row 2
    expect(pageEdges(data, 100, 100).crop.top).toBeCloseTo(0.09)
  })
})

describe('trimmed pages', () => {
  it('measure the part shown, and place the image to show it', () => {
    const crop = { left: 0.1, top: 0.2, right: 0.9, bottom: 0.8 }
    const shown = trimmed({ index: 0, width: 1000, height: 1500, spread: false }, crop)
    expect(shown.width).toBeCloseTo(800)
    expect(shown.height).toBeCloseTo(900)
    expect(shown.crop).toEqual(crop)
    expect(cropStyle(crop)).toMatchObject({ width: '125%', height: '166.6667%', left: '-12.5%' })
    const whole = { index: 0, width: 10, height: 10, spread: false }
    expect(trimmed(whole, { left: 0, top: 0, right: 1, bottom: 1 })).toBe(whole)
  })
})

describe('backgroundColor', () => {
  it('follows the choice, or the reading theme', () => {
    expect(backgroundColor('black', '#123456', '#eee')).toBe('#000000')
    expect(backgroundColor('paper', '#123456', '#eee')).toBe('#eee')
    expect(backgroundColor('edge', '#123456', '#eee')).toBe('#123456')
    expect(backgroundColor('theme', '#123456', '#eee')).toBeUndefined()
  })
})
