// Installed Linux app probe. The shell changes the actual mount namespace
// between runs while retaining the app profile and an empty mount-point path.
;(async () => {
  const mode = globalThis.monterreyLibraryFolderSmoke
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const panel = () => document.querySelector('section[aria-labelledby="desktop-folders-heading"]')
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const quit = () => { void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {}) }
  async function api(path, method = 'GET', body) {
    const res = await fetch(path, {
      method, ...(body === undefined ? {} : { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }),
    })
    assert(res.ok, `${method} ${path} returned ${res.status}`)
    return res.json()
  }
  async function until(check, problem) {
    for (let i = 0; i < 120; i++) {
      const value = await check()
      if (value) return value
      await sleep(100)
    }
    throw new Error(`${problem}. Screen: ${document.body?.innerText.slice(0, 280)}`)
  }
  async function click(action) {
    const button = await until(() => panel()?.querySelector(`button[aria-label^="${action} "]:not([disabled])`),
      `${action} was unavailable`)
    button.click()
  }

  try {
    const info = await api('/api/local')
    assert(info.folders.length === 1, 'expected one registered folder')
    const [folder] = info.folders
    const books = `/api/books?folder=${folder.id}`
    await until(() => panel()?.innerText.includes('2 books'), 'initial folder count was not visible')
    const original = (await api(books)).items.find(book => book.format === 'epub')
    assert(original, 'original novel missing from the scoped library')
    const progress = `/api/books/${original.id}/progress`

    if (mode === 'register') {
      assert(folder.available, 'mounted source reported unavailable')
      await api(progress, 'PUT', { locator: { href: 'OEBPS/ch2.xhtml' }, totalProgression: 0.43 })
    } else if (mode === 'disconnect') {
      assert(!folder.available && folder.unavailableReason.includes('not mounted'), 'empty mount-point passed as the original drive')
      assert(panel().innerText.includes('Unavailable'), 'disconnected state is not visible')
      await click('Rescan')
      await until(() => panel()?.querySelector('[role="alert"]')?.textContent.includes('unavailable'), 'rescan did not explain why it was skipped')
      const after = await api(books)
      assert(after.total === 2 && after.items.some(book => book.id === original.id), 'rescan lost books from the disconnected drive')
      assert((await api(progress)).totalProgression === 0.43, 'saved reading position was lost')
    } else if (mode === 'reconnect') {
      assert(folder.available, 'restored mount did not restore availability')
      await click('Rescan')
      await until(() => panel()?.querySelector('[role="status"]')?.textContent.includes('2 added · 1 checked · 1 removed'),
        'rescan counts were not visible')
      await until(() => panel()?.innerText.includes('3 books'), 'book count did not update after rescan')
      assert((await api(books)).total === 3, 'rescan did not update the library')
      await click('Remove')
      await until(() => panel()?.textContent.includes('was removed from the library'), 'remove did not confirm the result')
      await until(() => !new URLSearchParams(location.search).has('folder'), 'remove did not leave the removed shelf')
      const after = await api('/api/local')
      assert(after.folders.length === 0 && after.books === 0, 'removing the folder did not clear its index')
      await api('/api/local/folders', 'POST', { path: '/check/library' })
      assert((await api(progress)).totalProgression === 0.43, 'reattaching the folder lost the saved position')
    } else {
      throw new Error('unknown test mode')
    }
    await log(`LIBRARY_FOLDER_OK ${mode}`)
    quit()
  } catch (error) {
    await log(`LIBRARY_FOLDER_FAIL ${mode}: ${error.message || error}`)
  }
})()
