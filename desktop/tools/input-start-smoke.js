// Run in a debug desktop build via MONTERREY_DEV_SCRIPT with a disposable profile and a book of
// several pages (B17.1, B17.2). The first run, with the book, tries the wheel and arrow keys. Each
// later run, without files, reports the page it started on: see desktop/README.md.
;(async () => {
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = async (fn, message) => {
    for (let i = 0; i < 100; i++) {
      const value = await fn()
      if (value) return value
      await delay(65)
    }
    throw new Error(message)
  }
  const page = () => Number(document.querySelector('[data-reader-chrome] input[type=range]')?.value)
  const choose = async (change) => {
    const next = { wheel: 'turn', arrows: 'sides', motion: 'system', ...change }
    localStorage.setItem('monterrey.input', JSON.stringify(next))
    dispatchEvent(new StorageEvent('storage', { key: 'monterrey.input' }))
    await delay(120)
  }
  const press = key => window.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  const roll = deltaY => document.elementFromPoint(innerWidth * 0.6, innerHeight / 2)
    .dispatchEvent(new WheelEvent('wheel', { deltaY, bubbles: true, cancelable: true }))
  const moves = async (act, by, what) => {
    const from = page()
    act()
    await delay(700)
    // Two pages can show at once, so only the way it went is known.
    if (Math.sign(page() - from) !== by) throw new Error(`${what}: page ${from} went to ${page()}`)
  }
  try {
    if (location.pathname !== '/' || !new URLSearchParams(location.search).size) await check(() => document.querySelector('h1'), 'Nothing opened')
    if (sessionStorage.getItem('started')) return
    sessionStorage.setItem('started', '1')
    if (!location.pathname.startsWith('/read/') || localStorage.getItem('monterrey.input')) {
      await delay(500)
      await log(`START_PAGE ${location.pathname} ${document.body.innerText.includes('isn’t where it was') ? 'explained' : ''}`)
      return
    }
    await check(() => page() >= 1, 'The reader did not open')
    await delay(800)
    await choose({})
    await moves(() => press('ArrowRight'), 1, 'Right')
    await moves(() => press('ArrowDown'), 0, 'Down, not chosen')
    await moves(() => roll(120), 1, 'Wheel')
    await choose({ arrows: 'all', wheel: 'reverse' })
    await moves(() => press('ArrowDown'), 1, 'Down')
    await moves(() => press('ArrowUp'), -1, 'Up')
    await moves(() => roll(120), -1, 'Wheel the other way')
    await choose({ arrows: 'off', wheel: 'off' })
    await moves(() => press('ArrowRight'), 0, 'Right, turned off')
    await moves(() => roll(120), 0, 'Wheel, turned off')
    await moves(() => press('PageDown'), 1, 'Page Down')
    await log('INPUT_PASS')
  } catch (error) {
    await log(`INPUT_FAIL ${error.message || error}`)
  }
})()
