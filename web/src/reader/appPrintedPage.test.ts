import { describe, expect, it } from 'vitest'
// The app's script, run here because the app's own tests have no JavaScript.
import script from '../../../app/assets/reader/printed-page.js?raw'
import { placeMarkers, screenReport } from './screenReport'

type Item = { id?: string; name?: string; text?: string; heading?: boolean; x?: number; y?: number; hidden?: boolean; full?: boolean; picture?: boolean }

/**
 * A book's file as a flat list of elements with ids, pictures and pieces of text, each a 10 px
 * square at (x, y) in a window 800 × 600. An element is an empty marker unless it's `full`.
 * What the script asks of the page is answered from the list.
 */
type Options = { rtl?: boolean; late?: boolean; web?: boolean }
function measure(items: Item[], { rtl = false, late = false, web = false }: Options = {}) {
  const box = (item: Item) => (item.hidden || item.x === undefined ? []
    : [{ left: item.x, right: item.x + 10, top: item.y ?? 50 }])
  const nodes = items.map((item, index) => ({
    ...item, index, data: item.text ?? '',
    nodeType: item.text === undefined ? 1 : 3,
    textContent: item.full ? 'words' : '',
    matches: () => !!item.picture,
    querySelector: () => null,
    getBoundingClientRect: undefined as (() => { left: number }) | undefined,
    getAttribute: () => item.name ?? null,
    getClientRects: () => box(item),
    parentElement: { closest: () => (item.heading ? {} : null) },
    compareDocumentPosition: (other: { index: number }) => (other.index > index ? 4 : 2),
  }))
  const listeners = new Map<string, () => void>()
  const body = { index: -1 }
  const document = {
    readyState: late ? 'loading' : 'complete', body, documentElement: {},
    addEventListener: (type: string, run: () => void) => listeners.set(type, run),
    querySelectorAll: (query: string) => nodes.filter((n) => n.text === undefined && !n.picture && query.includes('[id]')),
    createTreeWalker: (_: unknown, show: number) => ({
      currentNode: body as { index: number },
      nextNode() {
        // From the current node on: a search from the start takes seconds with 1,000 ids.
        let at = this.currentNode.index + 1
        while (at < nodes.length && !(show & 1) && nodes[at].text === undefined) at++
        const next = nodes[at] ?? null
        if (next) this.currentNode = next
        return next
      },
    }),
    createRange: () => {
      let node: (typeof nodes)[number]
      return { selectNodeContents: (n: typeof node) => { node = n }, getClientRects: () => node.getClientRects() }
    },
  }
  const window: Record<string, unknown> = { innerWidth: 800, innerHeight: 600 }
  const style = (n: { hidden?: boolean }) => ({ direction: rtl ? 'rtl' : 'ltr', writingMode: 'horizontal-tb', display: n.hidden ? 'none' : 'inline' })
  const tools = () => ({ getPageInformation: () => ({ physicalPage: 'a guess', cssSelector: 'p' }) as Record<string, unknown> })
  const goes = () => nodes.map((n) => n.getBoundingClientRect?.().left)
  if (web) {
    const win = { ...window, getComputedStyle: style } as unknown as Window
    const doc = document as unknown as Document
    placeMarkers(doc, doc.querySelectorAll('body [id]'))
    return { ...screenReport(win, doc), goes: goes() }
  }
  if (!late) window.flutterReadium = tools()
  new Function('window', 'document', 'getComputedStyle', 'NodeFilter', 'Node', script)(
    window, document, style, { SHOW_ELEMENT: 1, SHOW_TEXT: 4 }, { DOCUMENT_POSITION_FOLLOWING: 4, TEXT_NODE: 3 })
  if (late) {
    expect(window.flutterReadium).toBeUndefined()
    listeners.get('DOMContentLoaded')?.()
    window.flutterReadium = tools()
  }
  const result = (window.flutterReadium as ReturnType<typeof tools>).getPageInformation()
  expect(result.cssSelector).toBe('p')
  const page = result.physicalPage as string
  expect(page.startsWith('cafe:')).toBe(true)
  return { ...JSON.parse(page.slice(5)), goes: goes() }
}

describe.each([['app', false], ['web reader', true]] as const)('the %s’s report of printed pages on the screen', (_, web) => {
  const report = (items: Item[], options: Options = {}) => measure(items, { ...options, web })

  it('lists the ids that start on the screen, and the nearest before it', () => {
    const r = report([
      { id: 'p1', x: -1500, full: true }, { id: 'p2', x: -700, full: true }, { text: 'end of two', x: 20 },
      { id: 'p3', x: 420 }, { text: 'three', x: 420 }, { id: 'p4', x: 820, full: true },
    ])
    expect(r).toMatchObject({ on: ['p3'], clear: 0, before: ['p2', 'p1'], more: false })
  })

  it('says when a page starts before any text on the screen', () => {
    const r = report([{ id: 'p1', x: -700 }, { text: 'one', x: -700 }, { id: 'p2', x: 20 }, { text: 'two', x: 20 }, { id: 'p3', x: 420 }, { text: 'three', x: 420 }])
    expect(r).toMatchObject({ on: ['p2', 'p3'], clear: 1 })
  })

  it('counts a heading with the page that starts after it', () => {
    const r = report([{ text: 'Chapter', heading: true, x: 20 }, { id: 'p2', x: 20 }, { text: 'two', x: 20, y: 90 }])
    expect(r).toMatchObject({ on: ['p2'], clear: 1, before: [] })
  })

  it('follows pages that run right to left', () => {
    const r = report([{ id: 'p1', x: 1500, full: true }, { id: 'p2', x: 700 }, { text: 'two', x: 700 }, { id: 'p3', x: -300 }], { rtl: true })
    expect(r).toMatchObject({ on: ['p2'], before: ['p1'] })
  })

  it('follows a scrolled page', () => {
    const r = report([{ id: 'p1', x: 20, y: -900, full: true }, { id: 'p2', x: 20, y: 0 }, { text: 'two', x: 20, y: 0 }, { id: 'p3', x: 20, y: 700 }])
    expect(r).toMatchObject({ on: ['p2'], clear: 1, before: ['p1'] })
  })

  it('takes plain anchors, and a hidden number from the text after it', () => {
    const r = report([{ name: 'p1', x: -700 }, { text: 'one', x: -700 }, { id: 'p2', hidden: true }, { text: 'two', x: 20 }])
    expect(r).toMatchObject({ on: ['p2'], clear: 1, before: ['p1'] })
    // Where Readium goes for each: the text of its page.
    expect(r.goes).toEqual([-700, undefined, 20, undefined])
  })

  it('takes a marker at the foot of a screen to the text or picture on the next', () => {
    const r = report([{ id: 'p1', x: 20 }, { text: 'one', x: 20 }, { id: 'p2', x: 420 }, { text: 'two', x: 820 }, { id: 'fig', x: 820 }, { picture: true, x: 1620 }])
    expect(r).toMatchObject({ on: ['p1'], before: [] })
    expect(r.goes.filter((x: number) => x !== undefined)).toEqual([20, 820, 1620])
  })

  it('leaves an element with words of its own where it is', () => {
    const r = report([{ id: 'p1', x: 20, full: true }, { text: 'one', x: 820 }])
    expect(r).toMatchObject({ on: ['p1'] })
    expect(r.goes[0]).toBeUndefined()
  })

  it('says when there are more ids than it lists', () => {
    const r = report(Array.from({ length: 1001 }, (_, i) => ({ id: `w${i}`, x: -700 })))
    expect(r.more).toBe(true)
    expect(r.before).toHaveLength(1000)
    expect(r.before[0]).toBe('w1000')
  })

  it.skipIf(web)('waits for Readium’s tools', () => {
    expect(report([{ id: 'p1', x: 20 }], { late: true })).toMatchObject({ on: ['p1'] })
  })
})
