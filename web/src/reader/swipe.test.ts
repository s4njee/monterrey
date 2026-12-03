import { describe, expect, it } from 'vitest'
import { swipeStep, tapSide } from './swipe'

describe('swipeStep', () => {
  it('turns forward on a left swipe and back on a right swipe', () => {
    expect(swipeStep(-120, 10, 200, false)).toBe(1)
    expect(swipeStep(120, -10, 200, false)).toBe(-1)
  })

  it('reverses for right-to-left books', () => {
    expect(swipeStep(120, 0, 200, true)).toBe(1)
    expect(swipeStep(-120, 0, 200, true)).toBe(-1)
  })

  it('ignores taps, vertical drags and slow drags', () => {
    expect(swipeStep(-20, 0, 100, false)).toBe(0)
    expect(swipeStep(-80, 90, 200, false)).toBe(0)
    expect(swipeStep(-200, 0, 1500, false)).toBe(0)
  })
})

describe('tapSide', () => {
  it('splits the page into thirds', () => {
    expect(tapSide(0.1)).toBe(-1)
    expect(tapSide(0.5)).toBe(0)
    expect(tapSide(0.9)).toBe(1)
  })
})
