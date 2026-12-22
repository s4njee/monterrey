import { describe, expect, it } from 'vitest'
// The app's script, run here because the app's own tests have no JavaScript.
import script from '../../../app/assets/reader/page-width.js?raw'

/** Runs the script in a page whose native view is `width` pixels wide. */
function page(android?: { getViewportWidth: () => number }) {
  const values = new Map<string, string>()
  let resized = () => {}
  let writes = 0
  const window = {
    Android: android, devicePixelRatio: 2,
    addEventListener: (type: string, run: () => void) => { if (type === 'resize') resized = run },
  }
  const document = { documentElement: { style: {
    getPropertyValue: (name: string) => values.get(name) ?? '',
    setProperty: (name: string, value: string) => { writes++; values.set(name, value) },
  } } }
  new Function('window', 'document', script)(window, document)
  return { resize: () => resized(), width: () => values.get('--RS__viewportWidth'), writes: () => writes }
}

describe('the app’s page width in Readium for Android', () => {
  it('follows every step of a resize, and writes only changes', () => {
    let width = 2464
    const p = page({ getViewportWidth: () => width })
    for (width of [1784, 1605, 1450]) p.resize()
    expect(p.width()).toBe('calc(1450px / 2)')
    p.resize()
    expect(p.writes()).toBe(3)
  })

  it('does nothing without Readium’s Android bridge', () => {
    const p = page()
    p.resize()
    expect(p.width()).toBeUndefined()
  })
})
