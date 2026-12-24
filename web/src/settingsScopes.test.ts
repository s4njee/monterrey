// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'

// Each "window" is its own copy of the modules, over the one storage they share.
vi.mock('./platform', () => ({ desktop: true }))
const api = vi.hoisted(() => vi.fn<(method: string, path: string, body?: unknown) => Promise<unknown>>())
vi.mock('./api', () => ({ api }))
;(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true

async function openWindow() {
  vi.resetModules()
  const { act, createElement } = await import('react')
  const { createRoot } = await import('react-dom/client')
  const appearance = await import('./libraryAppearance')
  const input = await import('./inputSettings')
  const eInk = await import('./eInk')
  const saving = await import('./deviceSetting')
  const presentation = await import('./reader/usePresentation')
  const reading = await import('./reader/readingSettings')
  let shown!: ReturnType<typeof reading.useReadingSettings>
  let type!: ReturnType<typeof presentation.usePresentation>
  let cover!: ReturnType<typeof appearance.useCoverWidth>
  let sort!: ReturnType<typeof appearance.useDefaultSort>
  let unsaved = false
  function Window() {
    shown = reading.useReadingSettings(1)
    type = presentation.usePresentation()
    cover = appearance.useCoverWidth()
    sort = appearance.useDefaultSort()
    unsaved = saving.useUnsavedSettings()
    return null
  }
  const root = createRoot(document.createElement('div'))
  await act(async () => root.render(createElement(Window)))
  close.push(() => act(() => root.unmount()))
  return {
    ...input, ...eInk, ...presentation,
    reading: () => shown, type: () => type, cover: () => cover, sort: () => sort, unsaved: () => unsaved,
    do: (change: () => unknown) => act(async () => { change() }),
  }
}
const close: (() => void)[] = []

beforeEach(() => {
  localStorage.clear()
  // The desktop's library, which this test leaves out of reach.
  api.mockRejectedValue(new Error('offline'))
  vi.stubGlobal('matchMedia', () => ({ matches: false, addEventListener() {}, removeEventListener() {} }))
})
afterEach(() => {
  close.splice(0).forEach((end) => end())
  vi.restoreAllMocks()
  vi.unstubAllGlobals()
})

const saved = (key: string) => JSON.parse(localStorage.getItem(key) ?? 'null')

describe('settings in two windows', () => {
  it('keeps both changes when the windows change different settings', async () => {
    const one = await openWindow()
    const two = await openWindow()
    await one.do(() => one.reading().update({ warmth: 0.5 }))
    await two.do(() => two.reading().update({ layout: 'scroll' }))
    expect(saved('monterrey.reading.1').settings).toEqual({ warmth: 0.5, layout: 'scroll' })
    expect(two.reading().settings).toMatchObject({ warmth: 0.5, layout: 'scroll' })

    await one.do(() => one.changePresentation(undefined, { size: 26 }))
    await two.do(() => two.changePresentation('a', { size: 40 }))
    expect(saved('monterrey.desktop-reading.v1')).toMatchObject({ defaults: { size: 26 }, books: { a: { size: 40 } } })

    await one.do(() => one.setInputSettings({ wheel: 'off' }))
    await two.do(() => two.setInputSettings({ motion: 'reduced' }))
    expect(one.inputSettings()).toEqual({ wheel: 'off', arrows: 'sides', motion: 'reduced' })

    await one.do(() => one.setEInk({ on: true }))
    await two.do(() => two.setEInk({ every: 20 }))
    expect(one.eInk()).toEqual({ on: true, every: 20 })
  })

  it('shows the other window’s change', async () => {
    const one = await openWindow()
    const two = await openWindow()
    await one.do(() => { one.cover()[1](200); one.sort()[1]('title'); one.reading().update({ warmth: 0.3 }) })
    for (const key of ['monterrey.coverWidth', 'monterrey.shelfSort', 'monterrey.reading.1']) {
      await two.do(() => window.dispatchEvent(new StorageEvent('storage', { key })))
    }
    expect([two.cover()[0], two.sort()[0], two.reading().settings.warmth]).toEqual([200, 'title', 0.3])
  })

  it('doesn’t let an answer to an older change undo a newer one', async () => {
    const one = await openWindow()
    const two = await openWindow()
    let answer!: (value: unknown) => void
    api.mockImplementation((method) => method === 'PUT' ? new Promise((resolve) => { answer = resolve }) : Promise.reject(new Error('offline')))
    await one.do(() => one.reading().update({ warmth: 0.5 }))
    const first = answer
    const { updatedAt } = saved('monterrey.reading.1')
    await two.do(() => two.reading().update({ layout: 'scroll' }))
    await one.do(() => first({ settings: { warmth: 0.5 }, version: 2, updatedAt }))
    expect(saved('monterrey.reading.1').settings).toEqual({ warmth: 0.5, layout: 'scroll' })
  })
})

it('says when a change couldn’t be saved, keeps it in the window, and stops saying it once saved', async () => {
  const one = await openWindow()
  const full = vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => { throw new DOMException('full', 'QuotaExceededError') })
  await one.do(() => { one.cover()[1](210); one.setInputSettings({ arrows: 'all' }); one.changePresentation(undefined, { size: 26 }) })
  await one.do(() => one.reading().update({ warmth: 0.5 }))
  expect(one.unsaved()).toBe(true)
  expect(one.cover()[0]).toBe(210)
  expect(one.inputSettings().arrows).toBe('all')
  expect(one.type().defaults.size).toBe(26)
  expect(one.reading().settings.warmth).toBe(0.5)
  full.mockRestore()
  await one.do(() => { one.cover()[1](210); one.setInputSettings({}); one.changePresentation(undefined, {}) })
  await one.do(() => one.reading().update({}))
  expect(one.unsaved()).toBe(false)
  expect(saved('monterrey.input').arrows).toBe('all')
  expect(saved('monterrey.reading.1').settings).toEqual({ warmth: 0.5 })
})

describe('upgrades and resets, by scope', () => {
  it('upgrades the reading settings and leaves this computer’s and the books’ alone', async () => {
    localStorage.setItem('monterrey.reading.1', JSON.stringify({ settings: { textSize: 5, margins: 0, layout: 'paged', warmth: 0 }, updatedAt: 5, dirty: false }))
    localStorage.setItem('monterrey.desktop-reading.v1', JSON.stringify({ version: 1, defaults: { size: 26 }, books: { a: { size: 40 } }, presets: [] }))
    localStorage.setItem('monterrey.coverWidth', '185')
    const one = await openWindow()
    await one.do(() => one.reading().update({ hyphens: false }))
    expect(saved('monterrey.reading.1')).toMatchObject({ v: 2, settings: { textSize: 6, margins: 'narrow', hyphens: false } })
    expect(one.type()).toMatchObject({ defaults: { size: 26 }, books: { a: { size: 40 } } })
    expect(one.cover()[0]).toBe(185)
    // Profiles from before these settings existed.
    expect(one.sort()[0]).toBe('recent')
    expect(one.inputSettings()).toEqual({ wheel: 'turn', arrows: 'sides', motion: 'system' })
  })

  it('resets only what it says', async () => {
    const one = await openWindow()
    await one.do(() => {
      one.changePresentation(undefined, { size: 26 })
      one.changePresentation('a', { size: 40 })
      one.changePresentation('b', { size: 46 })
      one.cover()[1](185)
      one.setInputSettings({ wheel: 'off' })
      one.reading().update({ warmth: 0.5 })
    })
    await one.do(() => one.resetPresentation('a'))
    expect(one.type()).toMatchObject({ defaults: { size: 26 }, books: { b: { size: 46 } } })
    expect(one.type().books.a).toBeUndefined()
    await one.do(() => { one.reading().reset(); one.resetPresentation() })
    expect(one.reading().isDefault).toBe(true)
    expect(one.type()).toMatchObject({ defaults: {}, books: { b: { size: 46 } } })
    expect(one.cover()[0]).toBe(185)
    expect(one.inputSettings().wheel).toBe('off')
  })
})
