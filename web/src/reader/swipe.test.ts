import { describe, expect, it } from 'vitest'
import { pinchStep, swipeStep, tapSide } from './swipe'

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

describe('pinchStep', () => {
  it('goes one size with the fingers, however far they move', () => {
    expect(pinchStep(100, 130)).toBe(1)
    expect(pinchStep(100, 400)).toBe(1)
    expect(pinchStep(200, 90)).toBe(-1)
  })
  it('ignores two fingers that hardly moved', () => {
    expect(pinchStep(100, 118)).toBe(0)
    expect(pinchStep(400, 440)).toBe(0)
    expect(pinchStep(0, 200)).toBe(0)
  })
})
