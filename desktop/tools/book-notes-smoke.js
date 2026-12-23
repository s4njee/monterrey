// Launch an isolated desktop probe with typography.epub, field-guide.pdf or nested.cbz.
// Quit and repeat with the same profile, no file argument, and bookNoteSmokeRestart set.
;(async () => {
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const assert = (ok, detail) => { if (!ok) throw new Error(detail) }
  async function until(read, failure) {
    for (let i = 0; i < 220; i++) {
      const value = await read()
      if (value) return value
      await new Promise((resolve) => setTimeout(resolve, 70))
    }
    throw new Error(failure)
  }
  const sidebar = () => document.querySelector('[data-book-sidebar]')
  const editor = () => sidebar()?.querySelector('form[aria-label$="note"]')
  const button = (word, root = sidebar()) => [...root?.querySelectorAll('button') ?? []].find((node) =>
    node.textContent.trim() === word || node.getAttribute('aria-label') === word)
  const bookPage = () => [...document.querySelectorAll('iframe')].find((frame) => frame.getAttribute('aria-hidden') !== 'true'
    && frame.style.visibility !== 'hidden' && frame.contentDocument?.querySelector('#sample'))?.contentDocument
  const pdfPage = () => document.querySelector('[data-reader-surface] [data-quote-page="1"] [data-quote-item]')
  const comicPage = () => document.querySelector('[aria-label="Comic pages"] img')
  const noteButtons = () => [...sidebar()?.querySelectorAll('button[title="Go to note"]') ?? []]
  const textBody = 'My note about these words.'
  const pageBody = 'Remember page two.'
  const set = (element, value) => {
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(element), 'value').set.call(element, value)
    element.dispatchEvent(new Event('input', { bubbles: true }))
    element.dispatchEvent(new Event('change', { bubbles: true }))
  }
  async function saved(path) {
    const response = await fetch(path)
    assert(response.ok, 'The Notes API could not read the saved notes')
    return response.json()
  }
  function point(doc, root, word) {
    const walker = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const start = node.textContent.indexOf(word)
      if (start < 0) continue
      const range = doc.createRange()
      range.setStart(node, start)
      range.setEnd(node, start + word.length)
      const rect = [...range.getClientRects()].find((r) => r.top > 0 && r.right <= doc.defaultView.innerWidth
        && r.left >= 0 && r.bottom < doc.defaultView.innerHeight && r.width && r.height)
      if (rect) return { range, x: (rect.left + rect.right) / 2, y: (rect.top + rect.bottom) / 2 }
    }
  }
  async function addText(kind) {
    const doc = kind === 'EPUB' ? bookPage() : document
    const words = kind === 'EPUB' ? 'Café and crème brûlée.' : 'Field Guide'
    const root = kind === 'EPUB' ? doc.body : pdfPage().closest('[data-pdf-text]')
    const { range, x, y } = await until(() => point(doc, root, words), 'The test selection was not visible')
    const selection = doc.getSelection()
    selection.removeAllRanges()
    selection.addRange(range)
    doc.elementFromPoint(x, y).dispatchEvent(new doc.defaultView.MouseEvent('contextmenu', {
      bubbles: true, cancelable: true, button: 2, clientX: x, clientY: y,
    }))
    const action = await until(() => document.querySelector('[role=menu]')?.textContent.includes('Add note')
      && button('Add note', document.querySelector('[role=menu]')), 'Selected text did not offer Add note')
    action.click()
    const form = await until(editor, 'Right-click did not open the Notes editor')
    assert(form.querySelector('blockquote')?.textContent === words, 'The draft was not attached to the selected words')
    const textbox = form.querySelector('textarea')
    await until(() => document.activeElement === textbox, 'The editor did not focus the note text')
    set(textbox, textBody)
    ;(await until(() => !button('Save note', form)?.disabled && button('Save note', form), 'Text note could not be saved')).click()
    await until(() => !editor() && noteButtons().some((node) => node.textContent.includes(textBody)), 'The text note was not added to the sidebar')
    return words
  }
  try {
    await until(() => bookPage() || pdfPage() || comicPage(), 'The test book did not open')
    const kind = bookPage() ? 'EPUB' : pdfPage() ? 'PDF' : 'COMIC'
    const id = location.pathname.split('/').at(-1)
    const path = '/api/local/books/' + id + '/notes'
    // Notes on a page are marks (B4.2); notes on text stay with the quotes.
    const pageNotes = async () => (await saved('/api/books/' + id + '/marks'))
      .filter(({ value }) => value.kind === 'pageNote' && !value.deleted)
    if (!sidebar()) button('Sidebar', document)?.click()
    const notesTab = await until(() => sidebar()?.querySelector('[role=tab][id$="-Notes"]'), 'Notes tab did not appear')
    if (globalThis.bookNoteSmokeRestart) {
      notesTab.click()
      const row = await until(() => noteButtons().find((node) => node.textContent.includes(pageBody)), 'The page note did not survive restart')
      row.click()
      await until(() => document.querySelector('[aria-label="Go to page"]')?.value === '2', 'Page note did not jump to page 2')
      const initial = await saved(path)
      const page = (await pageNotes())[0]
      assert(page?.value.locator.locations.position === 2, 'The saved page target changed')
      if (kind !== 'COMIC') {
        assert(initial.some((note) => note.target.kind === 'text' && note.body === textBody), 'The text note did not survive restart')
        noteButtons().find((node) => node.textContent.includes(textBody)).click()
        if (kind === 'PDF') await until(() => document.querySelector('[data-pdf-match]'), 'The PDF note did not reveal its passage')
      }
      button('Edit note on page 2', row.closest('li')).click()
      const edit = await until(editor, 'The saved note could not be edited')
      set(edit.querySelector('textarea'), 'Edited reading note.')
      button('Save note', edit).click()
      const edited = await until(() => noteButtons().find((node) => node.textContent.includes('Edited reading note.')), 'The edit was not reflected in the list')
      button('Remove this note', edited.closest('li')).click()
      ;(await until(() => button('Remove note', edited.closest('li')), 'The delete confirmation did not appear')).click()
      await until(async () => !(await pageNotes()).length, 'The removed page note is still there')
      assert(kind === 'COMIC' || (await saved(path)).some((note) => note.body === textBody), 'Removing a page note removed the other note')
    } else {
      assert((await fetch(path, { method: 'POST', body: '{}' })).status === 403, 'Adding notes did not require an app request header')
      assert((await fetch(path.replace(/notes$/, '%6eotes'), { method: 'POST', body: '{}' })).status === 403,
        'An encoded Notes route bypassed the app request header')
      const words = kind === 'COMIC' ? undefined : await addText(kind)
      notesTab.click()
      ;(await until(() => button('Note on this page'), 'Page-note action is missing')).click()
      const form = await until(editor, 'The page-note editor did not open')
      set(form.querySelector('input[type=number]'), '2')
      set(form.querySelector('textarea'), pageBody)
      ;(await until(() => !button('Save note', form)?.disabled && button('Save note', form), 'Page note could not be saved')).click()
      await until(() => noteButtons().some((node) => node.textContent.includes(pageBody)), 'The page note was not listed')
      const items = await saved(path)
      assert((await pageNotes()).some(({ value }) => value.note === pageBody && value.locator.locations.position === 2), 'The page note target was not stored')
      if (words) assert(items.some(({ body, target }) => body === textBody && target.kind === 'text' && target.text === words), 'The text note target was not stored')
      let exported
      const request = window.fetch
      window.fetch = (endpoint, options) => {
        if (endpoint === '/api/local/notes/export') {
          exported = JSON.parse(options.body).markdown
          return Promise.resolve(new Response(JSON.stringify({ saved: true }), { status: 200 }))
        }
        return request(endpoint, options)
      }
      button('Export Markdown').click()
      await until(() => exported?.includes('## Page 2') && exported.includes(pageBody), 'Export did not include the page note')
      if (words) assert(exported.includes('> ' + words), 'Export did not include the selected passage')
      window.fetch = request
    }
    await log(`BOOK_NOTES_PASS ${kind} ${globalThis.bookNoteSmokeRestart ? 'restart' : 'interactive'}`)
  } catch (error) {
    await log('BOOK_NOTES_FAIL ' + error.message + '\n' + (error.stack ?? ''))
  } finally {
    void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
