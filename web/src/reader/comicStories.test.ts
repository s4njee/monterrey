import { describe, expect, it } from 'vitest'
import { avifOutputSize, checkAvifDimensions } from './avifDimensions'
import { comicGroups, comicTurnTarget, comicWidth } from './comicPages'

const dims = (index: number, width: number, height: number) => ({ index, width, height, spread: width > height })

function box(kind: string, body: Uint8Array) {
  const bytes = new Uint8Array(body.length + 8)
  const meta = new DataView(bytes.buffer)
  meta.setUint32(0, bytes.length)
  bytes.set(new TextEncoder().encode(kind), 4)
  bytes.set(body, 8)
  return bytes
}

function imageMeta(width: number, height: number) {
  const extents = new Uint8Array(12)
  const meta = new DataView(extents.buffer)
  meta.setUint32(4, width)
  meta.setUint32(8, height)
  const properties = box('iprp', box('ipco', box('ispe', extents)))
  const full = new Uint8Array(properties.length + 4)
  full.set(properties, 4)
  return box('meta', full).buffer
}

describe('desktop comic layout and image limits', () => {
  it('uses the forward turn target for spreads, the final page and scroll', () => {
    const groups = [[0], [1, 2], [3, 4]]
    expect(comicTurnTarget('spread', groups, 1, 1, 5, 1)).toBe(3)
    expect(comicTurnTarget('spread', groups, 2, 3, 5, 1)).toBe(4)
    expect(comicTurnTarget('spread', groups, 2, 4, 5, 1)).toBe(4)
    expect(comicTurnTarget('spread', groups, 2, 3, 5, -1)).toBe(1)
    expect(comicTurnTarget('scroll', groups, 1, 1, 5, 1)).toBe(2)
  })

  it('holds uncertain archive pages alone until it can pair real portraits', () => {
    expect(comicGroups([dims(0, 200, 300), dims(1, 0, 0), dims(2, 0, 0)], true, true))
      .toEqual([[0], [1], [2]])
    expect(comicGroups([dims(0, 200, 300), dims(1, 200, 300), dims(2, 600, 300), dims(3, 200, 300), dims(4, 200, 300)], true, true))
      .toEqual([[0], [1], [2], [3, 4]])
  })

  it('computes width, height and pixel-size fits before zoom', () => {
    const page = dims(0, 200, 400)
    expect(comicWidth(page, 1, 800, 600, 'width', 1)).toBe(800)
    expect(comicWidth(page, 1, 800, 600, 'height', 1)).toBe(300)
    expect(comicWidth(page, 1, 800, 600, 'original', 1.25)).toBe(250)
  })

  it('checks AVIF extents before decoding and bounds the result', () => {
    expect(() => checkAvifDimensions(imageMeta(2000, 3200))).not.toThrow()
    expect(() => checkAvifDimensions(imageMeta(5000, 5000))).toThrow(/size limit/)
    expect(avifOutputSize(2000, 3200, 320)).toEqual({ width: 320, height: 512 })
    const { width, height } = avifOutputSize(2000, 3200, 4096)
    expect(width * height).toBeLessThanOrEqual(4_000_000)
  })
})
