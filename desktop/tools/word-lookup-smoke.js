// Inject in a scratch desktop probe profile. Pass typography.epub or
// field-guide.pdf on launch, on Linux or Windows with no dictionaries added (macOS opens Dictionary). Capture the browser handoff without opening a browser.
;(async () => {
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const requests = []
  const fetchOriginal = window.fetch.bind(window)
  window.fetch = (resource, options) => {
    if (resource === '/api/local/wiktionary') {
      requests.push(JSON.parse(options.body))
      return Promise.resolve(new Response(null, { status: 204 }))
    }
    return fetchOriginal(resource, options)
  }
  const assert = (ok, text) => { if (!ok) throw new Error(text) }
  async function until(look, message) {
    for (let i = 0; i < 180; i++) {
      const result = look()
      if (result) return result
      await new Promise((resolve) => setTimeout(resolve, 80))
    }
    throw new Error(message)
  }
  const epub = () => [...document.querySelectorAll('iframe')].find((frame) => frame.style.visibility !== 'hidden' &&
    frame.getAttribute('aria-hidden') !== 'true' && frame.contentDocument?.querySelector('#sample'))?.contentDocument
  const pdf = () => document.querySelector('[data-pdf-text] span') && document
  const menu = () => document.querySelector('[role=menu][aria-label="Word actions"]')
  const dialog = () => [...document.querySelectorAll('dialog[open]')].find((el) => el.querySelector('h2')?.textContent === 'Look up in Wiktionary')
  function wordPoint(doc, content, term) {
    const walker = doc.createTreeWalker(content, NodeFilter.SHOW_TEXT)
    let text
    while ((text = walker.nextNode())) {
      const start = text.textContent.indexOf(term)
      if (start < 0) continue
      const range = doc.createRange()
      range.setStart(text, start)
      range.setEnd(text, start + term.length)
      const rect = range.getClientRects()[0]
      if (!rect || rect.width <= 0 || rect.height <= 0) continue
      const x = (rect.left + rect.right) / 2, y = (rect.top + rect.bottom) / 2
      const target = doc.elementFromPoint(x, y)
      if (target && content.contains(target)) return { target, x, y }
    }
  }
  function dispatch(doc, point, type, button) {
    const event = new doc.defaultView.MouseEvent(type, { bubbles: true, cancelable: true,
      view: doc.defaultView, button, clientX: point.x, clientY: point.y })
    point.target.dispatchEvent(event)
    return event
  }
  try {
    const doc = await until(() => epub() || pdf(), 'No rendered EPUB or PDF text appeared')
    const kind = doc === document ? 'PDF' : 'EPUB'
    const term = kind === 'PDF' ? 'Field' : 'Passage'
    const content = kind === 'PDF' ? document.querySelector('[data-pdf-text]') : doc.body
    const point = await until(() => wordPoint(doc, content, term), `Word ${term} is not visible`)

    assert(dispatch(doc, point, 'contextmenu', 2).defaultPrevented, 'Right-click on a word did not override the native menu')
    const item = await until(() => menu()?.querySelector('[role=menuitem]'), 'Look Up context action is missing')
    assert(item.textContent.includes(term), `Wrong word in context menu: ${item.textContent}`)
    assert(document.activeElement === item && requests.length === 0, 'Menu must focus Look Up without sending anything')
    item.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
    await until(() => !menu(), 'Escape did not dismiss the context menu')

    dispatch(doc, point, 'contextmenu', 2)
    const lookup = await until(() => menu()?.querySelector('[role=menuitem]'), 'Context menu did not reopen')
    lookup.click()
    const consent = await until(dialog, 'First right-click lookup did not show the consent dialog')
    assert(consent.querySelector('strong').textContent === term && requests.length === 0, 'Wrong lookup term or premature handoff')
    consent.querySelector('[data-cancel]').click()
    await until(() => !dialog(), 'Cancel did not close Look Up')

    dispatch(doc, point, 'dblclick', 0)
    const confirm = await until(dialog, 'Double-click did not open Look Up')
    assert(confirm.querySelector('strong').textContent === term && requests.length === 0, 'Double-click did not confirm the exact word')
    ;[...confirm.querySelectorAll('button')].find((button) => button.textContent === 'Open browser').click()
    await until(() => requests.length === 1 && !dialog(), 'Explicit confirmation did not hand off to the browser')
    assert(requests[0].term === term && requests[0].edition === 'en', 'Incorrect Wiktionary handoff')

    // Whitespace or controls should retain the normal right-click behaviour.
    const nonWord = kind === 'PDF' ? document.querySelector('[data-pdf-canvas]') : doc.body
    const blank = dispatch(doc, { target: nonWord, x: 0, y: 0 }, 'contextmenu', 2)
    assert(!blank.defaultPrevented && !menu(), 'Non-text opened a Look Up menu')
    await log(`WORD_LOOKUP_PASS ${kind}`)
  } catch (error) {
    await log('WORD_LOOKUP_FAIL ' + (error.stack ?? error))
  } finally {
    void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
