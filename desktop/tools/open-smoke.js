// Drives the packaged webview. Native desktop input is delivered by open-smoke-linux.sh.
;(async () => {
  const names = ['01 broken comic.cbz', '02 La nuit 東京.epub', '03 Issue 12 漫画.cbz', '04 Bad Book Ω.epub']
  const badPdf = 'PDF with a damaged interior Ω.pdf'
  const stageKey = 'monterrey.open-smoke.panel'
  const panel = () => document.querySelector('#opened-files')
  const nap = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (condition, message) => { if (!condition) throw new Error(message) }
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const snapshot = async () => {
    const res = await fetch('/api/local/open-events')
    assert(res.ok, 'open results endpoint failed')
    return res.json()
  }
  async function until(check, message) {
    for (let i = 0; i < 180; i++) {
      const found = await check()
      if (found) return found
      await nap(100)
    }
    throw new Error(`${message}. Screen: ${document.body?.innerText.slice(0, 260)}`)
  }
  function library() {
    history.pushState(null, '', '/#opened-files')
    dispatchEvent(new PopStateEvent('popstate'))
  }
  function openButton() {
    return [...document.querySelectorAll('button')].find(el => el.textContent === 'Open…')
  }
  async function checkReading(expected) {
    const entries = await until(async () => {
      const state = await snapshot()
      return state.batches.length === 1 && state.batches[0].entries.length === names.length && state.batches[0].entries
    }, `${expected} did not report all four selections`)
    assert(entries.map(e => e.name).sort().join() === [...names].sort().join(), 'filenames changed or went missing')
    assert(entries.filter(e => e.kind === 'failed').length === 2, 'both failed selections were not reported')
    const first = entries.find(e => e.kind === 'book')
    assert(first, 'no readable file was reported')
    // GTK can return its multi-selection in a different order from the list
    // displayed by the picker. CLI and the drag source supply an ordered list.
    if (expected !== 'picker' && expected !== 'menu') {
      assert(first.name === names[1], `the first successful file was ${first.name}, expected ${names[1]}`)
    }
    await until(() => location.pathname === `/read/${first.id}`, `${expected} did not open the first readable book`)
    await until(async () => !(await snapshot()).navigation, 'the reader route was not acknowledged')
  }
  async function checkPanel(expected, items = names, readCount = 2) {
    await until(() => panel()?.querySelectorAll('li').length === items.length, `${expected} panel was not visible`)
    assert(panel().querySelector('h2').textContent === 'Opened', 'missing Opened heading')
    const links = [...panel().querySelectorAll('li a[href^="/read/"]')]
    assert(links.length === readCount, 'not every successful file is actionable')
    const rows = [...panel().querySelectorAll('li')]
    for (const name of items) {
      const row = rows.find(li => li.textContent.includes(name))
      assert(row, `missing ${name} in the panel`)
      if (!row.querySelector('a[href^="/read/"]')) assert(row.querySelector('p')?.textContent.trim(), `missing reason for ${name}`)
    }
  }
  async function dismiss() {
    panel().querySelector('button').click()
    await until(() => !panel(), 'results could not be dismissed')
    assert(!(await snapshot()).batches.length, 'dismiss only hid the retained results')
  }
  try {
    if (!sessionStorage.getItem(stageKey)) {
      await checkReading('cold launch')
      const link = await until(() => [...document.querySelectorAll('a')].find(a => a.textContent === 'Opened files'),
        'the reader did not offer a link to results')
      sessionStorage.setItem(stageKey, 'library')
      link.click()
      return
    }
    assert(location.pathname === '/', 'the reader link did not return to the library')
    await checkPanel('cold launch after document reload')
    await nap(8300)
    await checkPanel('cold launch after old toast timeout')
    await dismiss()
    await log('OPEN_OK cold')

    for (const mode of ['second', 'picker', 'menu', 'drop']) {
      await until(openButton, 'the library controls did not appear')
      if (mode === 'picker') openButton().click()
      await log(`OPEN_READY ${mode}`)
      await checkReading(mode)
      library()
      await checkPanel(mode)
      await dismiss()
      await log(`OPEN_OK ${mode}`)
    }

    openButton().click()
    await log('OPEN_READY cancel')
    await until(() => openButton()?.disabled === false, 'cancelling left the library picker busy')
    assert(!(await snapshot()).batches.length && !panel(), 'a cancelled dialog produced a report')
    await log('OPEN_OK cancel')

    await log('OPEN_READY all-fail')
    await checkPanel('all-failure launch', [names[0]], 0)
    assert(location.pathname === '/', 'opening only an invalid file left the library')
    await dismiss()
    await log('OPEN_OK all-fail')

    await log('OPEN_READY pdf')
    const afterInspection = await until(async () => {
      const entries = (await snapshot()).batches[0]?.entries
      return entries?.length === 2 && entries[0].kind === 'failed' && entries
    }, 'the PDF inspection failure did not reach the retained report')
    assert(afterInspection[0].name === badPdf && afterInspection[0].error.includes('damaged'), 'missing PDF inspection error')
    await until(() => location.pathname === `/read/${afterInspection[1].id}`, 'a bad PDF prevented the next readable file opening')
    await until(async () => !(await snapshot()).navigation, 'the PDF batch navigation was not acknowledged')
    library()
    await checkPanel('after PDF inspection', [badPdf, names[1]], 1)
    assert(panel().querySelector('a[href^="/books/"]')?.getAttribute('href') === `/books/${afterInspection[0].retryId}`,
      'the failed PDF did not link to its recovery screen')
    await dismiss()
    await log('OPEN_OK pdf')
    void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  } catch (error) {
    await log(`OPEN_FAIL ${error.message || error}`)
  }
})()
