import { describe, expect, it } from 'vitest'
// The app's scripts, run here because the app's own tests have no JavaScript.
import printed from '../../../app/assets/reader/printed-page.js?raw'
import script from '../../../app/assets/reader/screen-span.js?raw'

type Tools = { getPageInformation: () => Record<string, unknown> }
const tools = (): Tools => ({ getPageInformation: () => ({ physicalPage: null, cssSelector: 'p' }) })

/** What the page reports with the scripts, in a window 800 × 600, before or after Readium's tools. */
function report(root: { scrollWidth: number; scrollHeight: number }, { late = false, pages = false, ids = {} as Record<string, [number, number]> } = {}) {
  const window: Record<string, unknown> = { innerWidth: 800, innerHeight: 600 }
  const document = {
    readyState: 'complete', body: {}, documentElement: root, scrollingElement: root, addEventListener: () => {},
    querySelectorAll: (selector: string) => selector !== 'body [id]' ? [] : Object.entries(ids).map(([id, [left, top]]) => ({
      id, getClientRects: () => [{ left, top, right: left + 300, bottom: top + 20 }],
    })),
  }
  if (!late) window.flutterReadium = tools()
  for (const source of pages ? [printed, script, script] : [script]) {
    new Function('window', 'document', 'getComputedStyle', source)(window, document, () => ({ direction: 'ltr' }))
  }
  if (late) {
    expect(window.flutterReadium).toBeUndefined()
    window.flutterReadium = tools()
  }
  const result = (window.flutterReadium as Tools).getPageInformation()
  expect(result.cssSelector).toBe('p')
  return JSON.parse(String(result.physicalPage).replace(/^cafe:/, '')) as Record<string, unknown>
}

describe('the app’s report of how much of a file the screen shows', () => {
  it('counts across in pages, and down in a scrolled book', () => {
    expect(report({ scrollWidth: 3200, scrollHeight: 600 })).toEqual({ span: 0.25, ids: [] })
    expect(report({ scrollWidth: 800, scrollHeight: 6000 })).toEqual({ span: 0.1, ids: [] })
    expect(report({ scrollWidth: 800, scrollHeight: 400 })).toEqual({ span: 1, ids: [] })
  })
  it('says which ids start on the screen (B15.6)', () => {
    expect(report({ scrollWidth: 3200, scrollHeight: 600 }, {
      ids: { before: [-790, 40], first: [10, 40], last: [410, 500], after: [810, 40], below: [10, 640] },
    }).ids).toEqual(['first', 'last'])
  })
  it.each([false, true])('is added to the printed pages’ report (tools late: %s)', (late) => {
    expect(report({ scrollWidth: 1600, scrollHeight: 600 }, { late, pages: true }))
      .toEqual({ on: [], clear: 0, before: [], more: false, span: 0.5, ids: [] })
    expect(report({ scrollWidth: 1600, scrollHeight: 600 }, { late })).toEqual({ span: 0.5, ids: [] })
  })
})
