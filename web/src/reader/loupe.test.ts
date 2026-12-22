import { describe, expect, it } from 'vitest'
import { drawnBox, loupeView } from './loupe'

describe('the magnifier (B8.10)', () => {
  it('finds where a contained page is drawn in its box', () => {
    expect(drawnBox({ left: 0, top: 0, width: 400, height: 400 }, { width: 100, height: 200 }, 'contain'))
      .toEqual({ left: 100, top: 0, width: 200, height: 400 })
    expect(drawnBox({ left: 5, top: 5, width: 40, height: 40 }, { width: 100, height: 200 }, 'fill'))
      .toEqual({ left: 5, top: 5, width: 40, height: 40 })
  })
  it('puts the point under the pointer in the middle of the loupe, magnified', () => {
    const drawn = { left: 100, top: 0, width: 200, height: 400 }
    expect(loupeView(drawn, { x: 100, y: 0 }, 200, 2.5))
      .toEqual({ backgroundSize: '500px 1000px', backgroundPosition: '100px 100px' })
    expect(loupeView(drawn, { x: 200, y: 200 }, 200, 2.5).backgroundPosition).toBe('-150px -400px')
  })
})
