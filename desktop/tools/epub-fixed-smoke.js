// Probe the real reader controls, rendered frames and persisted API progress.
;(async () => {
  const { mode, fixture } = globalThis.monterreyFixedSmoke
  const pages = fixture === 'modern' ? 3 : 2
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const button = name => document.querySelector(`button[aria-label="${name}"]`)
  const select = name => [...document.querySelectorAll('label')].find(l => l.firstChild?.textContent.trim() === name)?.querySelector('select')
  const viewport = () => document.querySelector('[data-layout="fixed"]')
  const width = () => parseFloat(viewport()?.style.getPropertyValue('--fxl-width'))
  const height = () => parseFloat(viewport()?.style.getPropertyValue('--fxl-height'))
  const shown = page => {
    const frame = [...document.querySelectorAll('iframe[data-original-href]')]
      .find(el => el.dataset.originalHref?.endsWith(`/p${page}.xhtml`) || el.dataset.originalHref === `p${page}.xhtml`)
    const box = frame?.getBoundingClientRect()
    const region = viewport()?.getBoundingClientRect()
    if (!box || !region || box.width < 10 || box.height < 10) return
    if (box.right <= region.left + 1 || box.left >= region.right - 1
      || box.bottom <= region.top + 1 || box.top >= region.bottom - 1) return
    if (frame.contentDocument?.querySelector('meta[name="viewport"]')?.content !== 'width=600, height=800') return
    if (!frame.contentDocument?.body?.textContent.trim()) return
    return frame
  }
  const indicator = page => document.querySelector('[aria-label="Go to page"]')?.getAttribute('aria-valuetext') === `Page ${page} of ${pages}`
  async function until(check, message) {
    for (let i = 0; i < 120; i++) {
      const result = await check()
      if (result) return result
      await sleep(100)
    }
    const rect = element => {
      const r = element?.getBoundingClientRect()
      return r && [r.x, r.y, r.width, r.height].map(Math.round).join(',')
    }
    const frames = [...document.querySelectorAll('iframe')].map(frame =>
      `${frame.dataset.originalHref} [${rect(frame)}] ${frame.contentDocument?.body?.textContent.trim().slice(0, 16) ?? '<empty>'}`)
    throw new Error(`${message}. Viewport [${rect(viewport())}], frames ${frames.join('; ')}. Reader text: ${document.body?.innerText.slice(0, 320)}`)
  }
  async function api(path) {
    const response = await fetch(path)
    assert(response.ok, `${path} returned ${response.status}`)
    return response.json()
  }
  function choose(control, value) {
    control.value = value
    control.dispatchEvent(new Event('change', { bubbles: true }))
  }

  try {
    await until(() => location.pathname.startsWith('/read/'), 'reader did not open')
    const path = `/api/books/${location.pathname.split('/').at(-1)}`
    const detail = await api(path)
    assert(detail.layout === 'fixed' && detail.pageCount === pages, 'wrong local book layout or page count')
    const expected = mode === 'open' ? 1 : 2
    const frame = await until(() => indicator(expected) && shown(expected), `page ${expected} was not visible`)
    if (fixture === 'modern') {
      const image = frame.contentDocument.querySelector('img')
      await image.decode()
      assert(image.naturalWidth === 1200, 'fixed-layout artwork did not load')
    }
    button('Reading settings').click()
    const fit = await until(() => select('Fit'), 'fixed-layout Fit control is missing')
    const next = button('Zoom in')
    assert(next, 'fixed-layout zoom control is missing')

    if (mode === 'open') {
      const spreads = await until(() => select('Pages'), 'page count control is missing')
      choose(spreads, '1')
      await until(() => indicator(1) && width() > 0, 'whole-page geometry did not settle')
      assert(fit.value === 'page', 'unexpected default fit')
      choose(fit, 'width')
      await until(() => height() > viewport().clientHeight + 10, 'fitting to width did not make the page taller')
      const fitted = width()
      next.click()
      await until(() => width() > fitted * 1.2 && viewport().scrollWidth > viewport().clientWidth + 10,
        'zoom did not enlarge the actual reading area')

      button('Reading settings').click()
      const turn = await until(() => button('Next page'), 'next-page button is missing')
      turn.click()
      await until(() => indicator(2) && shown(2), 'page 2 did not turn into view')
      await until(async () => {
        const { locator } = await api(`${path}/progress`)
        return locator?.href === 'OEBPS/p2.xhtml' && locator.locations?.position === 2
      }, 'the reader did not save page 2')
    } else {
      assert(fit.value === 'width', 'saved fit was not restored')
      await until(() => width() > viewport().clientWidth * 1.2 && viewport().scrollWidth > viewport().clientWidth + 10,
        'saved zoom was not applied after restart')
      assert(document.body.innerText.includes('125%'), 'zoom indicator did not resume at 125%')
    }
    await log(`EPUB_FIXED_OK ${fixture} ${mode}`)
  } catch (error) {
    await log(`EPUB_FIXED_FAIL ${fixture} ${mode}: ${error.message || error}`)
  } finally {
    void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
