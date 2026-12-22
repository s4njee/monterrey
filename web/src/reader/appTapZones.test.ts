import { describe, expect, it } from 'vitest'
// The app's script, run here because the app's own tests have no JavaScript.
import script from '../../../app/assets/reader/tap-zones.js?raw'

type Told = { type: string; clientX: number }
type Handler = (event: object) => void
type Zones = (mode: string, rtl: boolean) => void

/** A page 1000 px wide with the script in it; `told` is where Readium heard the taps were. */
function page({ ios = false, marks = [] as DOMRect[] } = {}) {
  const handlers: Record<string, Handler> = {}
  const told: number[] = []
  class Said {
    type: string
    clientX = 0
    constructor(type: string, init: Partial<Told>) { this.type = type; Object.assign(this, init) }
  }
  const window = {
    innerWidth: 1000, __cafeTapZones: undefined as Zones | undefined,
    webkit: ios ? { messageHandlers: {} } : undefined,
    getSelection: () => ({ isCollapsed: true }),
    addEventListener: (type: string, run: Handler) => { handlers[type] = run },
  }
  const document = {
    querySelectorAll: () => marks.map((box) => ({ getBoundingClientRect: () => box })),
  }
  new Function('window', 'document', 'MouseEvent', 'PointerEvent', script)(window, document, Said, Said)
  /** What the page's own listeners, Readium's among them, get after the script. */
  function send(type: string, x: number, link = false) {
    let stopped = false
    const target = {
      closest: () => link ? {} : null,
      dispatchEvent: (event: Told) => { deliver(event); return true },
    }
    const event = { type, clientX: x, clientY: 5, button: 0, target, stopImmediatePropagation: () => { stopped = true } }
    function deliver(sent: Told) {
      handlers[type]?.(Object.assign(sent, { target, stopImmediatePropagation: () => { stopped = true } }))
      if (type !== 'pointerdown') told.push(sent.clientX)
    }
    handlers[type]?.(event)
    if (!stopped && type !== 'pointerdown') told.push(x)
  }
  return {
    told, send,
    tap: (x: number, link = false) => send('click', x, link),
    zones: (...args: Parameters<Zones>) => window.__cafeTapZones!(...args),
  }
}

describe('tap zones in the app’s book pages', () => {
  it('leaves the usual zones alone', () => {
    const p = page()
    for (const x of [10, 500, 990]) p.tap(x)
    expect(p.told).toEqual([10, 500, 990])
  })

  it('turns forward on either side, in both directions', () => {
    const p = page()
    p.zones('forward', false)
    for (const x of [10, 500, 990]) p.tap(x)
    p.zones('forward', true)
    for (const x of [10, 500, 990]) p.tap(x)
    expect(p.told).toEqual([999, 500, 990, 10, 500, 1])
  })

  it('makes every tap one in the middle when off, and the usual again after', () => {
    const p = page()
    p.zones('off', false)
    for (const x of [10, 400, 990]) p.tap(x)
    p.zones('sides', false)
    p.tap(10)
    expect(p.told).toEqual([500, 400, 500, 10])
  })

  it('leaves links and highlights alone', () => {
    const p = page({ marks: [{ left: 5, right: 50, top: 0, bottom: 20 } as DOMRect] })
    p.zones('off', false)
    p.tap(990, true)
    p.tap(10)
    p.tap(60)
    expect(p.told).toEqual([990, 10, 500])
  })

  it('works from pointer events on iOS, but not at the end of a swipe', () => {
    const p = page({ ios: true })
    p.zones('off', false)
    p.send('pointerdown', 10)
    p.send('pointerup', 12)
    p.send('pointerdown', 400)
    p.send('pointerup', 10)
    expect(p.told).toEqual([500, 10])
  })
})
