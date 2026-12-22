import { describe, expect, it } from 'vitest'
import spec from '../../../design/panels.json'
import { findPanels } from './panels'

describe('panels in reading order (B8.11, design/panels.json)', () => {
  for (const c of spec.cases) {
    it(c.name, () => {
      const data = new Uint8ClampedArray(c.width * c.height * 4)
      const ground = c.gutter === 'black' ? [0, 0, 0] : c.gutter === 'newsprint' ? [236, 220, 178] : [255, 255, 255]
      const ink = c.gutter === 'black' ? [210, 190, 170] : [90, 110, 130]
      for (let p = 0; p < c.width * c.height; p++) data.set([...ground, 255], p * 4)
      for (const [x0, y0, x1, y1] of c.rects) {
        for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) data.set([...ink, 255], (y * c.width + x) * 4)
      }
      for (const [x0, y0, x1, y1] of 'frames' in c ? c.frames as number[][] : []) {
        for (let y = y0; y < y1; y++) for (let x = x0; x < x1; x++) {
          if (x === x0 || x === x1 - 1 || y === y0 || y === y1 - 1) data.set([...ink, 255], (y * c.width + x) * 4)
        }
      }
      const boxes = 'boxes' in c ? c.boxes as number[][] : (c.panels as number[]).map((n) => c.rects[n])
      const expected = boxes.map(([x0, y0, x1, y1]) => {
        return { left: x0 / c.width, top: y0 / c.height, right: x1 / c.width, bottom: y1 / c.height }
      })
      const found = findPanels(data, c.width, c.height, c.rtl)
      expect(found).toHaveLength(expected.length)
      found.forEach((crop, n) => {
        for (const side of ['left', 'top', 'right', 'bottom'] as const) expect(crop[side]).toBeCloseTo(expected[n][side], 3)
      })
    })
  }
})
