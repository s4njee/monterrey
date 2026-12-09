// Loaded through MONTERREY_DEV_SCRIPT in a packaged Linux test build.
;(async () => {
  const mode = globalThis.monterreyCrashTest
  const point = 0.47
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const quit = () => { void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {}) }
  const get = async (path, init) => {
    const res = await fetch(path, init)
    assert(res.ok, `${path} returned ${res.status}`)
    return res.json()
  }
  const profile = () => get('/api/local/profile')
  const title = () => document.querySelector('h1')?.textContent
  async function until(check, message) {
    for (let i = 0; i < 100; i++) {
      if (await check()) return
      await sleep(100)
    }
    throw new Error(`${message}: ${document.body?.innerText.slice(0, 240)}`)
  }

  try {
    if (mode === 'seed' || mode === 'abrupt' || (mode === 'renderer' && location.pathname.startsWith('/read/'))) {
      assert(location.pathname.startsWith('/read/'), 'saved reader window did not open')
      await until(() => document.querySelector('iframe')?.contentDocument?.body, 'book content did not load')
      assert(!(await profile()).startup, 'a clean launch unexpectedly disabled restore')
      const path = `/api/books/${location.pathname.split('/').at(-1)}/progress`
      if (mode === 'seed') {
        const progress = {
          locator: { href: 'OEBPS/ch2.xhtml', type: 'application/xhtml+xml' },
          totalProgression: point,
          updatedAt: Date.now() + 300000,
        }
        assert((await get(path, {
          method: 'PUT',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(progress),
        })).totalProgression === point, 'could not save the reading position')
        await log('CRASH_OK seed')
        quit()
      } else {
        assert((await get(path)).totalProgression === point, 'reading position was not restored')
        await log(`CRASH_READY ${mode}`)
      }
      return
    }

    if (mode === 'stale') {
      assert(location.pathname.startsWith('/read/'), 'expected to restore the missing book window')
      await until(() => title() === 'Book unavailable', 'a stale restored window did not explain the problem')
      const link = [...document.querySelectorAll('a')].find(a => a.textContent.includes('Library'))
      assert(link, 'the stale window did not link to the library')
      link.click()
      return
    }
    if (mode === 'stale-library') {
      assert(location.pathname === '/', 'the library link did not work')
      await until(() => Boolean(title()), 'the library did not load')
      await log('CRASH_OK stale')
      quit()
      return
    }

    assert(location.pathname === '/', `safe startup opened ${location.pathname}`)
    const expected = mode === 'renderer' || mode === 'renderer-relaunch' ? 'rendererStopped' : 'unclean'
    assert((await profile()).startup === expected, `expected a ${expected} startup notice`)
    const reason = expected === 'unclean' ? 'did not close cleanly' : 'stopped unexpectedly'
    await until(() => document.body?.innerText.includes(reason), 'the library notice did not render')
    const { items } = await get('/api/books?limit=10')
    assert(items.length === 1, 'a startup file was opened during safe startup, or the library was lost')
    assert((await get(`/api/books/${items[0].id}/progress`)).totalProgression === point, 'last saved position was lost')
    await log(`CRASH_OK ${mode}`)
    if (mode !== 'retry-crash') quit()
  } catch (error) {
    await log(`CRASH_FAIL ${mode}: ${error.message || error}`)
  }
})()
