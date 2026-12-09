// Injected into the normal packaged desktop UI by the pdf-spike test build.
(() => {
  const workers = []
  const WorkerImpl = window.Worker
  window.Worker = class extends WorkerImpl {
    constructor(url, options) {
      super(url, options)
      workers.push(String(url))
    }
  }
  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
  const path = (id) => `/api/books/${id}`
  const pageSlider = () => document.querySelector('input[aria-label="Go to page"]')
  const viewport = () => document.querySelector('[data-layout][data-zoom]')
  const pageCanvas = (number) => document.querySelector(`[data-comic-page="${number}"] canvas`)
  const alertText = () => [...document.querySelectorAll('[role="alert"]')].map((alert) => alert.textContent).join(' ')

  function assert(condition, message) {
    if (!condition) throw new Error(message)
  }

  async function waitFor(check, description) {
    for (let attempt = 0; attempt < 240; attempt++) {
      const result = await check()
      if (result) return result
      await sleep(50)
    }
    throw new Error(`Timed out waiting for ${description}. Page: ${location.pathname}. ${document.body?.innerText}`)
  }

  async function request(url, body) {
    const response = await fetch(url, body === undefined ? {} : {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body),
    })
    const data = await response.json()
    assert(response.ok, `${url} returned ${response.status}: ${data.error}`)
    return data
  }

  function navigate(to) {
    history.pushState(null, '', to)
    dispatchEvent(new PopStateEvent('popstate'))
  }

  async function setLayout(value) {
    const settings = document.querySelector('button[aria-label="Reading settings"]')
    const selectLayout = () => [...document.querySelectorAll('select')].find((select) =>
      select.closest('label')?.textContent.includes('Page layout'))
    if (!selectLayout()) settings.click()
    const select = await waitFor(selectLayout, 'the PDF page layout control')
    select.value = value
    select.dispatchEvent(new Event('change', { bubbles: true }))
    await waitFor(() => viewport()?.dataset.layout === value, `${value} layout`)
    if (selectLayout()) settings.click()
  }

  async function firstRun() {
    const id = await waitFor(() => /^\/read\/([a-zA-Z0-9_-]+)$/.exec(location.pathname)?.[1], 'the guide reader route')
    await waitFor(() => pageCanvas(1), 'the field guide first page')
    navigate('/')
    await waitFor(() => document.querySelector('#opened-files')?.textContent.includes('empty.pdf'), 'the retained empty PDF error')
    navigate(`/read/${id}`)
    await waitFor(() => pageCanvas(1), 'the guide reader after reviewing the open results')
    const guide = await request(path(id))
    assert(guide.title === 'A Small Field Guide' && guide.pageCount === 12 && guide.cover === null, 'Incorrect guide detail')
    assert(workers.some((url) => url.includes('pdf.worker')), 'The PDF.js module worker never loaded')
    assert(document.querySelector('button[aria-label="Fullscreen"]'), 'Missing fullscreen control')
    await setLayout('spread')
    await setLayout('scroll')
    await setLayout('single')
    viewport().dispatchEvent(new WheelEvent('wheel', { deltaY: -150, ctrlKey: true, bubbles: true, cancelable: true }))
    await waitFor(() => Number(viewport()?.dataset.zoom) > 1, 'PDF zoom')

    const scan = await request('/api/local/folders', { path: '/books' })
    assert(scan.failed.some((entry) => entry.path.endsWith('empty.pdf')), 'Folder scan missed the empty PDF')
    dispatchEvent(new Event('monterrey:library-changed'))
    const records = await waitFor(async () => {
      const list = (await request('/api/books?limit=30')).items
      return list.length === 5 && list.every((book) => book.pdfImport?.state !== 'pending') && list
    }, 'the folder inspection to finish')
    assert(records.filter((book) => book.id === id).length === 1, 'Rescanning duplicated the guide')

    const bad = records.find((book) => book.title === 'corrupt')
    const locked = records.find((book) => book.title === 'locked')
    const scanBook = records.find((book) => book.title === 'rotated-scan')
    const untitled = records.find((book) => book.title === 'untitled')
    assert(bad?.pdfImport?.message.includes('damaged'), 'Corrupt PDF did not report damage')
    assert(locked?.pdfImport?.message.includes('password-protected'), 'Locked PDF did not report password protection')
    assert(untitled?.pageCount === 3, 'An uppercase PDF did not use its filename as its title')
    const layout = await request(`${path(scanBook.id)}/pages`)
    assert(layout.pages[1]?.width === 960 && layout.pages[1]?.height === 800, 'Wrong rotated and cropped page geometry')

    navigate(`/read/${locked.id}`)
    await waitFor(() => alertText().includes('password-protected'), 'the locked file open error')
    assert(document.querySelector('a[href="/"]'), 'The failed book has no route back to the library')
    navigate(`/read/${scanBook.id}?page=2`)
    const rendered = await waitFor(() => pageCanvas(2), 'page two of the JPEG 2000 scan')
    assert(rendered.width > rendered.height, 'The scan canvas was not rotated')
    navigate(`/read/${id}`)
    await waitFor(() => pageCanvas(1) && Number(pageSlider()?.value) === 1, 'the guide first page again')
    document.querySelector('button[aria-label="Next page"]').click()
    await waitFor(() => pageCanvas(2) && Number(pageSlider()?.value) === 2, 'the guide second page')
    const saved = await waitFor(async () => {
      const progress = await request(`${path(id)}/progress`)
      return progress.locator?.locations?.position === 2 && progress
    }, 'page two saved to the Rust store')
    assert(saved.locator.href === 'publication.pdf' && saved.locator.type === 'application/pdf', 'Incorrect PDF locator')
    localStorage.setItem('monterrey.pdf-smoke.reopen', id)
    return 'import, errors, rotation, layouts, zoom and save passed'
  }

  async function reopened(id) {
    assert(location.pathname === `/read/${id}`, 'The desktop session did not restore the reader')
    await waitFor(() => pageCanvas(2) && Number(pageSlider()?.value) === 2, 'the restored PDF page')
    const book = await request(path(id))
    assert(book.title === 'A Small Field Guide' && book.state.locator?.locations?.position === 2, 'PDF state did not survive restart')
    await fetch('/api/local/dev-log', { method: 'POST', body: 'PDF_READER_REMOVE' })
    await waitFor(() => alertText().includes('This PDF is missing'), 'the error after removing the open PDF')
    assert(document.querySelector('a[href="/"]'), 'The missing PDF has no route back to the library')
    return 'restored window, metadata, page two and removal recovery passed'
  }

  void (async () => {
    try {
      const id = localStorage.getItem('monterrey.pdf-smoke.reopen')
      const result = id ? await reopened(id) : await firstRun()
      await fetch('/api/local/dev-log', { method: 'POST', body: `PDF_READER_OK ${result}` })
    } catch (error) {
      await fetch('/api/local/dev-log', { method: 'POST', body: `PDF_READER_ERROR ${error.message}` })
    }
    await fetch('/api/local/perf/quit', { method: 'POST' })
  })()
})()
