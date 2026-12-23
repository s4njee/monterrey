// Run in an isolated desktop probe with typography.epub, field-guide.pdf or nested.cbz.
// Repeat from the same scratch profile without a file argument and set bookmarkSmokeRestart.
;(async () => {
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  async function until(read, problem) {
    for (let i = 0; i < 240; i++) {
      const value = await read()
      if (value) return value
      await new Promise((resolve) => setTimeout(resolve, 65))
    }
    throw new Error(problem)
  }
  const app = () => document.querySelector('[data-reader-surface]')
  const sidebar = () => document.querySelector('[data-book-sidebar]')
  const active = () => sidebar()?.querySelector('[role=tab][aria-selected=true]')
  const pane = () => sidebar()?.querySelector('[aria-label="Saved bookmarks"]')
  const add = () => [...pane()?.querySelectorAll('button:enabled') ?? []].find((el) => el.textContent === 'Add bookmark')
  const current = () => Number(document.querySelector('input[aria-label="Go to page"]')?.value)
  const item = (page) => [...pane()?.querySelectorAll('button[title="Go to bookmark"]') ?? []]
    .find((control) => new RegExp(`Page ${page}\\b`).test(control.textContent))
  const surfaceReady = () => document.querySelector('input[aria-label="Go to page"]:enabled')
  const press = (key, target) => target.dispatchEvent(new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true }))
  async function openWithShortcut() {
    const trigger = document.querySelector('button[aria-label="Bookmarks"]')
    trigger.focus()
    press('b', trigger)
    await until(() => pane() && document.activeElement === active(), 'B did not select and focus the Bookmarks tab')
    assert(!document.querySelector('dialog[open]'), 'Bookmarks still opened a modal')
  }
  try {
    await until(surfaceReady, 'The book did not open')
    const kind = app().querySelector('iframe') ? 'EPUB'
      : app().querySelector('[aria-label="PDF pages"]') ? 'PDF' : 'COMIC'
    const path = '/api/books/' + location.pathname.split('/').at(-1) + '/marks'
    const saved = async () => (await (await fetch(path)).json()).filter(({ value }) => !value.deleted)
    await openWithShortcut()
    assert([...sidebar().querySelectorAll('[role=tab]')].map((tab) => tab.textContent.trim()).join(',') === 'Pages,Quotes,Notes,Bookmarks',
      'The bookmarks tab did not appear alongside the other tabs')
    if (globalThis.bookmarkSmokeRestart) {
      await until(() => item(1) && item(2), 'One of the bookmarks was lost after restarting')
      item(1).click()
      await until(() => current() === 1, 'The first bookmark did not restore page 1')
      assert(pane(), 'Jumping to a bookmark closed the wide sidebar')
      item(2).click()
      await until(() => current() === 2, 'The second bookmark did not restore page 2')
      const remove = [...pane().querySelectorAll('button[aria-label^="Remove bookmark:"]')]
        .find((control) => /Page 2\b/.test(control.getAttribute('aria-label')))
      remove.click()
      await until(async () => (await saved()).length === 1 && item(1) && !item(2), 'Removing one bookmark did not keep the other')
    } else {
      const addFirst = await until(add, 'The first position was not ready to bookmark')
      assert(current() === 1 && (await saved()).length === 0, 'The fresh profile is not on page 1')
      addFirst.click()
      await until(() => item(1), 'The first bookmark was not listed')
      const end = active()
      press('Home', end)
      await until(() => active()?.textContent === 'Pages', 'The Pages tab did not receive keyboard navigation')
      const go = await until(() => sidebar()?.querySelector('button[aria-label="Page 2"]'), 'Page 2 was missing from the page strip')
      go.click()
      await until(() => current() === 2, 'The page strip did not navigate to page 2')
      document.querySelector('button[aria-label="Bookmarks"]').click()
      ;(await until(add, 'The second position was not ready to bookmark')).click()
      await until(() => item(1) && item(2), 'Saving a second bookmark replaced the first one')
      const items = await saved()
      assert(items.length === 2 && items[0].id !== items[1].id, 'The API did not store two distinct bookmarks')
    }
    await log(`BOOKMARKS_SIDEBAR_PASS ${kind} ${globalThis.bookmarkSmokeRestart ? 'restart' : 'interactive'}`)
  } catch (error) {
    await log('BOOKMARKS_SIDEBAR_FAIL ' + error.message + '\n' + (error.stack ?? ''))
  } finally {
    void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
