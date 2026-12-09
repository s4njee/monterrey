// Injected into the installed webview; native dialog, keyboard and drop input
// comes from folder-smoke-linux.sh.
;(async () => {
  const mode = globalThis.monterreyFolderSmoke
  const a = 'Étagère A 東京'
  const b = 'Étagère B ñ'
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const quit = () => { void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {}) }
  const title = () => document.querySelector('h1')?.textContent
  const slider = () => document.querySelector('input[aria-label="Go to page"]')
  const button = text => [...document.querySelectorAll('button')].find(el => el.textContent === text && !el.disabled)
  const get = async (path, init) => {
    const res = await fetch(path, init)
    assert(res.ok, `${path} returned ${res.status}`)
    return res.json()
  }
  const put = (path, body) => get(path, {
    method: 'PUT', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
  })
  function navigate(path) {
    history.pushState(null, '', path)
    dispatchEvent(new PopStateEvent('popstate'))
  }
  async function until(check, problem) {
    for (let i = 0; i < 150; i++) {
      const found = await check()
      if (found) return found
      await sleep(100)
    }
    throw new Error(`${problem}. Screen: ${document.body?.innerText.slice(0, 275)}`)
  }
  async function checkFolder(name, count) {
    await until(() => title() === name, `did not land on ${name}`)
    const id = new URLSearchParams(location.search).get('folder')
    assert(/^[a-f0-9]{32}$/.test(id ?? ''), 'folder route did not have a stable folder id')
    const { folders } = await get('/api/local')
    assert(folders.some(folder => folder.id === id && folder.name === name && folder.books === count), 'folder was not registered')
    const list = await get(`/api/books?folder=${id}`)
    assert(list.total === count && list.items.every(book => !['remote-only', 'outside'].includes(book.id)), 'other books leaked into the folder')
    await until(() => document.querySelectorAll('a[aria-label^="Details for "]').length === count, 'folder shelf was not scoped in the UI')
    return { id, books: list.items }
  }

  try {
    if (mode === 'welcome') {
      const server = await get('/api/local/server')
      assert(server.state === 'signed-out', 'fresh profile is not local by default')
      await until(() => button('Open File…') && button('Add Folder…'), 'fresh install did not show both native choices')
      assert((await get('/api/local')).books === 0, 'expected an empty library')
      await log('FOLDER_OK welcome')
      quit()
      return
    }

    const server = await get('/api/local/server')
    assert(server.state === 'expired', 'fixture did not start with an expired server account')
    if (mode === 'prepare') {
      ;(await until(() => button('Open…'), 'Open File unavailable with an expired account')).click()
      await log('FOLDER_READY file-picker')
      const outside = await until(() => /^\/read\/([a-zA-Z0-9_-]+)$/.exec(location.pathname)?.[1], 'local file did not open')
      await until(() => document.querySelector('iframe')?.contentDocument?.body, 'local book content did not render offline')
      navigate('/')
      ;(await until(() => button('Add folder'), 'Add Folder unavailable with an expired account')).click()
      await log('FOLDER_READY folder-picker')
      const folder = await checkFolder(a, 2)
      assert(!folder.books.some(book => book.id === outside), 'outside book was shown in the selected folder')
      const comic = folder.books.find(book => book.format === 'cbz')
      assert(comic?.pageCount >= 2, 'folder comic is missing')
      navigate(`/read/${comic.id}`)
      ;(await until(() => document.querySelector('button[aria-label="Next page"]:not([disabled])'), 'folder comic did not render')).click()
      await until(async () => (await get(`/api/books/${comic.id}/progress`)).locator?.locations?.position === 2, 'page two was not saved')
      await put(`/api/books/${outside}/state`, { opened: true, updatedAt: Date.now() + 10000 })
      assert((await get('/api/home')).continueReading.book.id === outside, 'outside book is not newer in the overall library')
      await log('FOLDER_OK prepare')
      quit()
      return
    }

    if (mode === 'resume') {
      if (location.pathname.startsWith('/read/')) {
        const expected = sessionStorage.getItem('folder-smoke.resume')
        assert(expected && location.pathname === expected, 'one Enter key did not open the advertised book')
        await until(() => Number(slider()?.value) === 2, 'the saved page was not restored')
        await log('FOLDER_OK enter')
        navigate(sessionStorage.getItem('folder-smoke.scope'))
        const before = await checkFolder(a, 2)
        await log('FOLDER_READY drop')
        const dropped = await checkFolder(b, 1)
        assert(before.id !== dropped.id && before.books.every(book => book.id !== dropped.books[0].id), 'drop did not change the folder scope')
        assert(!(await get(`/api/home?folder=${dropped.id}`)).continueReading, 'unread folder showed a Continue from another folder')
        const switcher = document.querySelector('select:has(option[value="' + before.id + '"])')
        assert(switcher, 'registered folders could not be revisited')
        switcher.value = before.id
        switcher.dispatchEvent(new Event('change', { bubbles: true }))
        await checkFolder(a, 2)
        await log('FOLDER_OK drop')
        quit()
        return
      }
      const folder = await checkFolder(a, 2)
      const comic = folder.books.find(book => book.format === 'cbz')
      const link = await until(() => document.querySelector('a[aria-label^="Continue reading "]'), 'folder had no Continue action')
      assert(link.getAttribute('href') === `/read/${comic.id}`, 'Continue picked a book from outside the folder')
      await until(() => document.activeElement === link, 'Continue was not keyboard-focused')
      sessionStorage.setItem('folder-smoke.resume', link.getAttribute('href'))
      sessionStorage.setItem('folder-smoke.scope', location.pathname + location.search)
      await log('FOLDER_READY enter')
      return
    }

    assert(mode === 'restore', 'unknown test mode')
    await checkFolder(a, 2)
    assert((await get('/api/local')).folders.length === 2, 'previously opened folders were not retained across launches')
    await log('FOLDER_OK restore')
    quit()
  } catch (error) {
    await log(`FOLDER_FAIL ${error.message || error}`)
  }
})()
