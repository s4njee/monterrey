// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { parseAids, setReadingAids, turnNow, turnPage } from './readingAids'
import { setEInk } from '../eInk'

let still = false
beforeEach(() => {
  localStorage.clear()
  still = false
  vi.stubGlobal('matchMedia', () => ({ matches: still }))
})
afterEach(() => vi.unstubAllGlobals())

it('keeps only choices there are', () => {
  expect(parseAids(null)).toEqual({ ruler: 0, scroll: false, speed: 4, turn: 'none' })
  expect(parseAids('{"ruler":9,"scroll":1,"speed":7,"turn":"toString"}')).toEqual({ ruler: 0, scroll: false, speed: 7, turn: 'none' })
})

it('moves nothing with Reduce Motion or on e-ink', () => {
  setReadingAids({ turn: 'slide' })
  expect(turnNow()).toBe('slide')
  still = true
  expect(turnNow()).toBe('none')
  setReadingAids({ turn: 'fade' })
  expect(turnNow()).toBe('fade')
  setEInk({ on: true })
  expect(turnNow()).toBe('none')
  setEInk({ on: false })
})

it('turns once for each ask, also while a page is fading', async () => {
  setReadingAids({ turn: 'fade' })
  const page = document.createElement('div')
  let faded!: () => void
  page.animate = vi.fn(() => ({ finished: new Promise<void>((resolve) => { faded = resolve }), cancel() {} })) as never
  const act = vi.fn()
  turnPage(page, 1, act)
  expect(act).not.toHaveBeenCalled()
  turnPage(page, 1, act)
  expect(act).toHaveBeenCalledTimes(1)
  faded()
  await Promise.resolve()
  await Promise.resolve()
  expect(act).toHaveBeenCalledTimes(2)
})
