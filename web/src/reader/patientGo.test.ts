import type { Locator } from '@readium/shared'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { patientGo } from './patientGo'

const place = {} as Locator

beforeEach(() => { vi.useFakeTimers() })
afterEach(() => { vi.useRealTimers() })

/** Refuses at once while it's busy, as Readium's navigator does. */
function navigator(busyFor: number, found = true) {
  const free = Date.now() + busyFor
  return { go: vi.fn((_to: unknown, _animated: boolean, done: (ok: boolean) => void) => {
    if (Date.now() < free) done(false)
    else setTimeout(() => done(found), 10)
  }) }
}

it('goes at once when nothing is in the way', () => {
  const nav = navigator(0), done = vi.fn()
  patientGo(nav, place, () => true, done)
  vi.advanceTimersByTime(10)
  expect(done.mock.calls).toEqual([[true]])
  expect(nav.go).toHaveBeenCalledTimes(1)
})

it('asks again while the book is still being laid out', () => {
  const done = vi.fn()
  patientGo(navigator(400), place, () => true, done)
  vi.advanceTimersByTime(390)
  expect(done).not.toHaveBeenCalled()
  vi.advanceTimersByTime(100)
  expect(done.mock.calls).toEqual([[true]])
})

it('stops when the reader has gone elsewhere, or after a while', () => {
  let wanted = true
  const left = vi.fn(), stuck = vi.fn()
  patientGo(navigator(400), place, () => wanted, left)
  patientGo(navigator(60_000), place, () => true, stuck)
  vi.advanceTimersByTime(100)
  wanted = false
  vi.advanceTimersByTime(1000)
  expect(left.mock.calls).toEqual([[false]])
  expect(stuck).not.toHaveBeenCalled()
  vi.advanceTimersByTime(5000)
  expect(stuck.mock.calls).toEqual([[false]])
})

it('takes a place that was looked for and not found as the answer', () => {
  const nav = navigator(0, false), done = vi.fn()
  patientGo(nav, place, () => true, done)
  vi.advanceTimersByTime(1000)
  expect(done.mock.calls).toEqual([[false]])
  expect(nav.go).toHaveBeenCalledTimes(1)
})
