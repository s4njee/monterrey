// @vitest-environment jsdom
import { act, createElement } from 'react'
import { createRoot } from 'react-dom/client'
import { afterEach, beforeEach, expect, it, vi } from 'vitest'

const api = vi.hoisted(() => vi.fn<(method: string, path: string, body?: { value?: object; deleted?: boolean; updatedAt: number }) => Promise<unknown>>())
vi.mock('../api', () => ({ api }))
const { bookInEffect, useBookSettings } = await import('./bookSettings')
const { resolve } = await import('./readingSettings')
;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true

const key = 'monterrey.reading.1.book.b1'
const saved = () => JSON.parse(localStorage.getItem(key) ?? 'null') as { settings?: object; dirty: boolean } | null
const close: (() => void)[] = []

async function open(book = 'b1') {
  let shown!: ReturnType<typeof useBookSettings>
  const Reader = () => { shown = useBookSettings(1, book); return null }
  const root = createRoot(document.createElement('div'))
  await act(async () => root.render(createElement(Reader)))
  close.push(() => act(() => root.unmount()))
  return { get own() { return shown.own }, do: (change: (s: typeof shown) => void) => act(async () => change(shown)) }
}

/** A server that keeps the newest edit. */
function server(kept?: { updatedAt: number; value: object }) {
  api.mockImplementation(async (method, path, body) => {
    if (method === 'GET') return kept && path.endsWith('id=b1') ? [kept] : []
    if (!kept || body!.updatedAt > kept.updatedAt) kept = { updatedAt: body!.updatedAt, value: body!.deleted ? { deleted: true } : body!.value! }
    return kept
  })
  return () => kept?.value
}

beforeEach(() => { localStorage.clear(); api.mockReset() })
afterEach(() => close.splice(0).forEach((end) => end()))

it('keeps changes for one book and sends them, and forgets them when switched off', async () => {
  const there = server()
  const book = await open()
  expect(book.own).toBeUndefined()
  await book.do((s) => s.keep(true))
  expect([book.own, there()]).toEqual([{}, {}])
  await book.do((s) => s.update({ textSize: 7, font: 'atkinson' }))
  await book.do((s) => s.update({ textSize: undefined, warmth: 0.4 }))
  expect(book.own).toEqual({ font: 'atkinson', warmth: 0.4 })
  expect(there()).toEqual({ font: 'atkinson', warmth: 0.4 })
  expect(saved()).toMatchObject({ dirty: false, settings: { font: 'atkinson', warmth: 0.4 } })
  expect((await open('b2')).own).toBeUndefined()
  await book.do((s) => s.reset())
  expect(book.own).toEqual({})
  await book.do((s) => s.keep(false))
  expect([book.own, there(), saved()]).toEqual([undefined, { deleted: true }, null])
})

it('takes a newer edit from another device, and keeps a change made offline until it’s sent', async () => {
  server({ updatedAt: 50, value: { layout: 'scroll', themeSchedule: {} } })
  const book = await open()
  expect(book.own).toEqual({ layout: 'scroll' })
  api.mockRejectedValue(new Error('offline'))
  await book.do((s) => s.update({ warmth: 0.2 }))
  expect(saved()).toMatchObject({ dirty: true, settings: { layout: 'scroll', warmth: 0.2 } })
  const there = server({ updatedAt: 60, value: { deleted: true } })
  await act(async () => { dispatchEvent(new Event('focus')) })
  expect(there()).toEqual({ layout: 'scroll', warmth: 0.2 })
  expect(saved()).toMatchObject({ dirty: false })
})

it('puts a book’s own page colour before the schedule’s', () => {
  const look = { pageTheme: 'night', warmth: 0.5 } as const
  const settings = resolve({ themeSchedule: { mode: 'times', day: look, night: look, dayAt: '07:00', nightAt: '20:00' } })
  expect(bookInEffect(settings, undefined, new Date())).toMatchObject(look)
  expect(bookInEffect(settings, { pageTheme: 'sepia' }, new Date())).toMatchObject({ pageTheme: 'sepia', warmth: 0.5 })
})
