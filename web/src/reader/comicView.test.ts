import { beforeEach, describe, expect, it, vi } from 'vitest'

const store = new Map<string, string>()
vi.stubGlobal('localStorage', {
  getItem: (key: string) => store.get(key) ?? null,
  setItem: (key: string, value: string) => { store.set(key, value) },
  removeItem: (key: string) => { store.delete(key) },
})
vi.mock('../platform', () => ({ desktop: false }))

const { loadComicView, rememberSeriesDirection, rememberSeriesView, seriesView } = await import('./comicView')
const { lookFilter, pageFailure, plainLook, sharpenKernel } = await import('./comicPages')
const signal = new AbortController().signal

describe('a direction chosen for one volume covers its series (B8.5)', () => {
  beforeEach(() => store.clear())
  const one = { libraryId: 3, series: 'Yotsuba&!' }

  it('applies to the other volumes that have no choice of their own', async () => {
    rememberSeriesDirection(one, 'rtl')
    expect(await loadComicView('volume-2', signal, { libraryId: 3, series: 'yotsuba&! ' }))
      .toEqual({ layout: 'auto', direction: 'rtl', fit: 'page', zoom: 1 })
    // Another library's series of the same name is its own.
    expect((await loadComicView('volume-2', signal, { libraryId: 4, series: 'Yotsuba&!' })).direction).toBe('book')
  })

  it("keeps a volume's own choice and the rest of its view", async () => {
    rememberSeriesDirection(one, 'rtl')
    store.set('monterrey.comic.view.volume-3', JSON.stringify({ layout: 'single', direction: 'ltr', fit: 'width', zoom: 1 }))
    expect((await loadComicView('volume-3', signal, one)).direction).toBe('ltr')
    store.set('monterrey.comic.view.volume-4', JSON.stringify({ layout: 'scroll', direction: 'book', fit: 'width', zoom: 1 }))
    expect(await loadComicView('volume-4', signal, one)).toEqual({ layout: 'scroll', direction: 'rtl', fit: 'width', zoom: 1 })
  })

  it('is forgotten by "as the book says", and needs a series', async () => {
    rememberSeriesDirection(one, 'rtl')
    rememberSeriesDirection(one, 'book')
    expect((await loadComicView('volume-2', signal, one)).direction).toBe('book')
    rememberSeriesDirection({ libraryId: 3 }, 'rtl')
    expect([...store.keys()]).toEqual([])
  })
})

describe('pages a browser may not show (B8.14)', () => {
  it('names JPEG XL and HEIC, and says which browser shows them', () => {
    expect(pageFailure('01/02.jxl')).toBe("This page is JPEG XL, which this browser can't show. Safari shows JPEG XL pages.")
    expect(pageFailure('a.HEIF')).toContain('This page is HEIC')
    expect(pageFailure('a.png')).toBe('Could not display this page (PNG).')
    expect(pageFailure(undefined, 'page 3')).toBe('Could not display page 3.')
  })
})

describe('the picture of a faded scan (B8.10)', () => {
  it('makes a CSS filter only of what was changed', () => {
    expect(lookFilter(plainLook)).toBeUndefined()
    expect(lookFilter({ ...plainLook, brightness: 20, greyscale: true })).toBe('brightness(1.20) grayscale(1)')
    expect(lookFilter({ brightness: -10, contrast: 30, sharpness: 2, greyscale: false }))
      .toBe('brightness(0.90) contrast(1.30) url(#comic-sharpen-2)')
  })
  it('sharpens with a kernel that keeps the page as bright', () => {
    expect(sharpenKernel(2)).toBe('0 -0.5 0 -0.5 3 -0.5 0 -0.5 0')
    for (const level of [0, 1, 2, 3]) {
      expect(sharpenKernel(level).split(' ').map(Number).reduce((a, b) => a + b)).toBeCloseTo(1)
    }
  })
})

describe('a series opens with the layout and fit last chosen in it (B8.1)', () => {
  beforeEach(() => store.clear())
  const one = { libraryId: 3, series: 'Saga' }

  it('for volumes without a view of their own', async () => {
    rememberSeriesView(one, { layout: 'spread' })
    rememberSeriesView(one, { fit: 'width', layout: undefined })
    expect(await loadComicView('volume-2', signal, { libraryId: 3, series: 'saga' }))
      .toEqual({ layout: 'spread', direction: 'book', fit: 'width', zoom: 1 })
    store.set('monterrey.comic.view.volume-3', JSON.stringify({ layout: 'single', direction: 'ltr', fit: 'height', zoom: 1 }))
    expect(await loadComicView('volume-3', signal, one))
      .toEqual({ layout: 'single', direction: 'ltr', fit: 'height', zoom: 1 })
    expect((await loadComicView('volume-2', signal, { libraryId: 4, series: 'Saga' })).layout).toBe('auto')
  })

  it('ignores what it cannot use', async () => {
    store.set('monterrey.comic.series.3.saga.view', JSON.stringify({ layout: 'carousel', fit: 'width' }))
    expect(seriesView(one)).toEqual({ fit: 'width' })
    rememberSeriesView({ libraryId: 3 }, { layout: 'single' })
    expect([...store.keys()]).toEqual(['monterrey.comic.series.3.saga.view'])
  })
})
