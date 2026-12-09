// Loaded through MONTERREY_DEV_SCRIPT in the packaged Linux test build.
;(async () => {
  const mode = globalThis.monterreyProfileTest
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const locator = { href: 'OEBPS/ch1.xhtml', type: 'application/xhtml+xml' }
  const call = (method, path, body) => fetch(path, {
    method,
    ...(body === undefined ? {} : { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }),
  })
  const json = async (method, path, body) => {
    const res = await call(method, path, body)
    assert(res.ok, `${method} ${path}: ${res.status} ${res.statusText}`)
    return res.status === 204 ? undefined : res.json()
  }
  const get = path => json('GET', path)
  const profile = () => get('/api/local/profile')
  const check = async (fn, message) => {
    for (let i = 0; i < 100; i++) {
      const ok = await fn()
      if (ok) return ok
      await sleep(100)
    }
    throw new Error(message)
  }
  const putProgress = (path, at, total) => json('PUT', `${path}/progress`, { locator, updatedAt: at, totalProgression: total })
  const putSettings = (theme, at) => call('PUT', '/api/me/settings', { settings: { theme }, updatedAt: at })

  try {
    if (mode === 'seed') {
      const added = await json('POST', '/api/local/files', { paths: ['/fixtures/epub3.epub'] })
      assert(added.ids.length === 1 && !added.failed.length, 'could not seed 0.1.0 library')
      const path = `/api/books/${added.ids[0]}`
      await putProgress(path, 100, 0.42)
      await json('PUT', `${path}/highlights/legacy`, {
        locator: { ...locator, text: { highlight: 'Legacy selected text' } },
        color: 'sage', note: 'Legacy note', updatedAt: 101,
      })
      await json('PUT', `${path}/collection`, { name: 'Legacy collection', updatedAt: 102 })
      assert((await putSettings('sepia', 103)).ok, 'could not seed 0.1.0 settings')
    } else if (mode === 'upgrade') {
      const query = new URLSearchParams(location.search)
      if (query.has('profile-peer')) {
        const path = `/api/books/${location.pathname.split('/').at(-1)}`
        await putProgress(path, Number(query.get('profile-peer')), 0.78)
        await log('PROFILE_PEER_OK')
        return
      }
      const book = (await get('/api/books?limit=5')).items[0]
      assert(book?.id, 'legacy title missing')
      const path = `/api/books/${book.id}`
      assert((await get(`${path}/progress`)).totalProgression === 0.42, 'legacy position missing')
      assert((await get(`${path}/highlights`)).some(h => h.value.note === 'Legacy note'), 'legacy highlight missing')
      assert((await get('/api/collections')).some(c => c.name === 'Legacy collection'), 'legacy collection missing')
      assert((await get('/api/me/settings')).settings.theme === 'sepia', 'legacy settings missing')
      assert((await get('/api/local/server')).account?.name === 'Legacy test server', 'legacy server account missing')
      await check(() => document.body?.innerText.includes(book.title), `upgraded library did not show ${book.title}`)
      await check(() => Math.abs(window.innerWidth - 900 / 1.1) <= 8, `legacy zoom or window size lost (viewport ${window.innerWidth})`)
      history.pushState(null, '', `/read/${book.id}`)
      dispatchEvent(new PopStateEvent('popstate'))
      await check(() => document.querySelector('iframe'), 'first window did not open the title')
      const clock = Date.now() + 60000
      await json('POST', '/api/local/windows', { page: `/read/${book.id}?profile-peer=${clock}` })
      await check(async () => (await get(`${path}/progress`)).totalProgression === 0.78, 'second window did not save')
      const stale = await putProgress(path, clock - 1, 0.1)
      assert(stale.totalProgression === 0.78, 'an older write from the first window won')
      assert((await putSettings('dark', clock)).ok, 'new settings not saved')
    } else if (mode === 'readonly' || mode === 'full') {
      const result = await putSettings('dark', Date.now())
      const failure = await result.json()
      assert(result.status === 507, `expected 507, got ${result.status}`)
      const reason = mode === 'full' ? 'No space left on device' : 'Permission denied'
      assert(failure.error?.includes(reason), `wrong save error: ${failure.error}`)
      assert((await get('/api/me/settings')).settings.theme === 'sepia', 'the failed write changed live settings')
      assert((await profile()).writes['state.json']?.includes(reason), 'no persistent write issue')
      await check(() => document.querySelector('aside[role="alert"]:not([hidden])')?.innerText.includes(reason), 'write notice not visible')
      await sleep(2000)
      assert(document.querySelector('aside[role="alert"]:not([hidden])')?.innerText.includes(reason), 'write notice disappeared')
    } else if (mode === 'recover') {
      assert((await profile()).recovery['state.json']?.backup, 'recovery status missing')
      assert((await call('GET', '/api/books')).status === 423, 'the corrupt profile was opened')
      const restore = await check(() => [...document.querySelectorAll('button')].find(el => el.textContent === 'Restore backup of state.json'),
        'restore button missing')
      restore.click()
      await check(() => document.querySelector('h1')?.textContent === 'Backup restored', 'completion screen missing')
      assert((await call('GET', '/api/books')).status === 423, 'stale in-memory profile was opened')
      await log('PROFILE_OK recover')
      const quit = [...document.querySelectorAll('button')].find(el => el.textContent === 'Quit Monterrey')
      assert(quit, 'quit button missing')
      quit.click()
      return
    } else if (mode === 'reopened') {
      assert((await get('/api/me/settings')).settings.theme === 'sepia', 'backup not loaded after quit and reopen')
      assert(Object.keys((await profile()).recovery).length === 0, 'profile is still blocked')
    } else if (mode === 'future') {
      assert((await profile()).recovery['windows.json']?.version === 999, 'future window schema not detected')
      await check(() => document.body?.innerText.includes('version 999'), 'future version is not visible')
      assert((await call('GET', '/api/books')).status === 423, 'future schema did not gate the library')
      assert(![...document.querySelectorAll('button')].some(el => el.textContent.includes('Restore backup')), 'cannot restore over newer data')
    } else {
      throw new Error(`unknown profile test mode ${mode}`)
    }
    await log(`PROFILE_OK ${mode}`)
  } catch (error) {
    await log(`PROFILE_FAIL ${mode}: ${error.message || error}\n${error.stack || ''}`)
  }
})()
