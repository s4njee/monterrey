// Inject into the isolated desktop probe with typography.epub or field-guide.pdf.
// Repeat in the same profile without arguments and set quoteSmokeRestart.
;(async () => {
  const put = (path, method = 'GET', body) => fetch(path, {
    method, body: body === undefined ? undefined : JSON.stringify(body), headers: { 'X-Monterrey-CSRF': '1' },
  })
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const assert = (ok, detail) => { if (!ok) throw new Error(detail) }
  async function until(get, detail) {
    for (let i = 0; i < 290; i++) {
      const value = await get()
      if (value) return value
      await new Promise((resolve) => setTimeout(resolve, 75))
    }
    throw new Error(detail)
  }
  const bookFrame = () => [...document.querySelectorAll('main iframe')].find((el) => el.style.visibility !== 'hidden' &&
    el.getAttribute('aria-hidden') !== 'true' && el.contentDocument?.body?.textContent.trim())?.contentDocument
  const pdfText = () => document.querySelector('[data-reader-surface] [data-pdf-text] [data-quote-item]')
  const sidebar = () => document.querySelector('[aria-label="Book sidebar"]')
  const tab = (name) => [...sidebar().querySelectorAll('[role=tab]')].find((node) => node.textContent.trim() === name)
  const quoteInSidebar = () => sidebar().querySelector('button[title="Go to quote"]')
  const epubQuote = 'A reader can return to these distinctive words.'
  const pdfQuote = 'Field Guide'
  function findRange(doc, root, text) {
    const walk = doc.createTreeWalker(root, NodeFilter.SHOW_TEXT)
    for (let node = walk.nextNode(); node; node = walk.nextNode()) {
      const start = node.textContent.indexOf(text)
      if (start < 0) continue
      const range = doc.createRange()
      range.setStart(node, start)
      range.setEnd(node, start + text.length)
      const rect = Array.from(range.getClientRects()).find((rect) =>
        rect.width > 0 && rect.height > 0 && rect.left >= 0 && rect.right <= doc.defaultView.innerWidth &&
        rect.top >= 0 && rect.bottom <= doc.defaultView.innerHeight)
      if (rect) return { range, x: (rect.left + rect.right) / 2, y: (rect.top + rect.bottom) / 2 }
    }
  }
  function painted(kind, text) {
    if (kind === 'PDF') return Boolean(document.querySelector('[data-reader-surface] [data-pdf-highlight]'))
    const doc = bookFrame()
    const registry = doc?.defaultView.CSS.highlights
    const native = registry && [...registry.values()].some((highlight) => [...highlight].some((range) => range.toString() === text))
    const overlay = [...(doc?.body.children ?? [])].some((host) =>
      host.shadowRoot?.querySelector('[data-group="monterrey-highlights"]')?.childElementCount)
    return native || overlay
  }
  try {
    await until(() => bookFrame() || pdfText(), 'Reader did not render selectable text')
    const kind = bookFrame() ? 'EPUB' : 'PDF'
    const selectedText = kind === 'EPUB' ? epubQuote : pdfQuote
    const url = '/api/books/' + location.pathname.split('/').at(-1) + '/highlights'
    await until(sidebar, 'Book sidebar did not open')
    assert([...sidebar().querySelectorAll('[role=tab]')].map((button) => button.textContent.trim()).join(',') === 'Pages,Quotes,Notes,Bookmarks',
      'The sidebar did not provide all four tabs')
    if (globalThis.quoteSmokeRestart) {
      tab('Quotes').click()
      const row = await until(quoteInSidebar, 'No saved quote after restart')
      assert(row.textContent.includes(selectedText), 'Restart restored the wrong quotation')
      row.click()
      await until(() => painted(kind, selectedText), 'The saved quote did not repaint after jumping to it')
      const stored = await (await put(url)).json()
      assert(stored.length === 1 && stored[0].value.locator.text.highlight === selectedText, 'The profile did not return the same quote after restart')
      await log(`QUOTES_PASS ${kind} restart`)
      return
    }
    const first = await until(() => sidebar().querySelector('button[aria-label="Page 1"]'), 'No page list')
    assert(first.getAttribute('aria-current') === 'page', 'Page list did not mark the current page')
    if (kind === 'PDF') {
      await until(() => first.querySelector('canvas'), 'Preview-style PDF thumbnail did not render')
      const second = await until(() => sidebar().querySelector('button[aria-label="Page 2"]'), 'Second page is missing')
      second.click()
      await until(() => second.getAttribute('aria-current') === 'page', 'Selecting a thumbnail did not turn the PDF page')
      first.click()
    }
    const point = await until(() => {
      const doc = kind === 'EPUB' ? bookFrame() : document
      const root = kind === 'EPUB' ? doc?.body : document.querySelector('[data-reader-surface] [data-quote-page="1"]')
      if (!doc || !root) return
      const result = findRange(doc, root, selectedText)
      return result && { ...result, doc }
    }, 'Could not see the quote words on the first page')
    const selection = point.doc.getSelection()
    selection.removeAllRanges()
    selection.addRange(point.range)
    const target = point.doc.elementFromPoint(point.x, point.y)
    target.dispatchEvent(new point.doc.defaultView.MouseEvent('contextmenu', {
      bubbles: true, cancelable: true, button: 2, clientX: point.x, clientY: point.y,
    }))
    const action = await until(() => [...document.querySelectorAll('[role=menuitem]')].find((el) => el.textContent === 'Quote'),
      'Right-click on selected text did not offer Quote')
    action.click()
    const row = await until(quoteInSidebar, 'The new quote did not appear in the sidebar')
    assert(row.textContent.includes(selectedText), 'Sidebar changed the selected words')
    const stored = await (await put(url)).json()
    assert(stored.length === 1 && stored[0].value.locator.text.highlight === selectedText &&
      stored[0].value.locator.type === (kind === 'PDF' ? 'application/pdf' : 'application/xhtml+xml'),
      'The saved quote did not contain the selected text and anchor')
    await until(() => painted(kind, selectedText), 'Saving a quote did not visibly highlight the passage')
    tab('Notes').click()
    await until(() => sidebar().querySelector('button[aria-label="Note on this page"]'), 'The Notes tab is missing')
    tab('Quotes').click()
    ;(await until(quoteInSidebar, 'Quotes did not return after choosing the tab')).click()
    await log(`QUOTES_PASS ${kind} interactive`)
  } catch (error) {
    await log('QUOTES_FAIL ' + error.message + '\n' + (error.stack ?? ''))
    const doc = bookFrame()
    if (doc) {
      const entries = [...(doc.defaultView.CSS.highlights?.entries() ?? [])]
        .map(([name, ranges]) => [name, [...ranges].map((range) => range.toString().slice(0, 70))])
      await log('EPUB_QUOTE_RENDER ' + JSON.stringify({
        href: doc.defaultView.frameElement?.dataset.originalHref,
        native: entries,
        styles: [...doc.querySelectorAll('style[data-readium]')].map((node) => node.id),
        overlays: [...doc.body.children].flatMap((node) => [...(node.shadowRoot?.querySelectorAll('[data-group]') ?? [])]
          .map((group) => [group.dataset.group, group.childElementCount])),
      }))
    }
  } finally {
    void put('/api/local/perf/quit', 'POST').catch(() => {})
  }
})()
