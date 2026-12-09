// Drive the installed desktop reader against a real Monterrey server in the
// same offline test container. No live server or personal library is used.
;(async () => {
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const quit = () => { void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {}) }
  async function request(path, method = 'GET', body) {
    return fetch(path, {
      method, ...(body === undefined ? {} : { headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) }),
    })
  }
  async function json(path, method, body) {
    const response = await request(path, method, body)
    const result = await response.json()
    assert(response.ok, `${method || 'GET'} ${path} returned ${response.status}: ${result.error ?? ''}`)
    return result
  }
  async function until(check, problem) {
    for (let i = 0; i < 140; i++) {
      const result = await check()
      if (result) return result
      await new Promise(resolve => setTimeout(resolve, 90))
    }
    throw new Error(`${problem}. Reader text: ${document.body?.innerText.slice(0, 320)}`)
  }
  function navigate(path) {
    history.pushState(null, '', path)
    dispatchEvent(new PopStateEvent('popstate'))
  }

  async function checkPdf(pdf) {
    const previous = document.querySelector('[data-pdf-canvas] canvas')
    navigate(`/read/${pdf.id}?page=2`)
    await until(() => {
      const canvas = document.querySelector('[data-pdf-canvas] canvas')
      return canvas && canvas !== previous && canvas.width > 0 && canvas.height > 0
    }, 'server PDF page did not render')
  }

  async function checkComic(book) {
    const pages = await json(`/api/books/${book.id}/pages`)
    assert(pages.pages.length === 2 && pages.pages[0].href.endsWith('2.png'), 'comic order or metadata changed')
    assert(!pages.localCbr, 'server comic attempted to use the local CBR extractor')
    navigate(`/read/${book.id}?page=2`)
    const bitmap = await until(() => {
      const img = document.querySelector('img[alt="Comic page 2"]')
      return img?.src.includes(`/api/books/${book.id}/pages/1`) && img.naturalWidth === 96 && img
    }, `second page of ${book.file.name} did not render`)
    await bitmap.decode()
  }

  try {
    await until(() => document.querySelector('main h1'), 'desktop library did not open')
    await json('/api/local/files', 'POST', { paths: ['/fixtures/epub2-ncx-only.epub'] })
    const before = await json('/api/books?source=computer')
    assert(before.total === 1, 'the preloaded EPUB was not imported')
    const status = await json('/api/local/server/sign-in', 'POST', {
      address: 'http://127.0.0.1:17888', username: 'format-smoke',
      password: globalThis.monterreySmokePassword,
    })
    assert(status.state === 'online', 'desktop could not reach the fixture server')
    const server = await json('/api/books?source=server')
    assert(server.total === 5, `expected two EPUBs, PDF, CBZ and CBR, got ${server.total} books`)
    const books = await Promise.all(server.items.map(item => json(`/api/books/${item.id}`)))
    const pdf = books.find(book => book.format === 'pdf')
    const epub = books.find(book => book.file.name === 'epub3.epub')
    const linked = books.find(book => book.file.name === 'epub2-ncx-only.epub')
    assert(linked?.desktop.local && linked.desktop.server && !linked.desktop.downloaded, 'the matching EPUB did not link')
    const cbz = books.find(book => book.file.name.endsWith('.cbz'))
    const cbr = books.find(book => book.file.name.endsWith('.cbr'))
    assert(pdf && epub && cbz && cbr, 'not all four fixture types were discoverable')

    const filePath = `/api/books/${pdf.id}/file`
    const file = await fetch(filePath, { headers: { Range: 'bytes=0-7' } })
    assert(file.status === 206 && file.headers.get('content-range')?.startsWith('bytes 0-7/'), 'PDF did not return the requested range')
    assert((await file.text()).startsWith('%PDF-'), 'PDF range contained unexpected bytes')
    assert((await request(filePath)).status === 416, 'unbounded PDF read was allowed')
    await checkPdf(pdf)
    const savedPdf = await json('/api/local/server/downloads', 'POST', { id: pdf.id })
    assert(savedPdf.path.endsWith('.pdf'), 'PDF was saved with the wrong extension')
    await until(async () => {
      const detail = await json(`/api/books/${pdf.id}`)
      assert(detail.pdfImport?.state !== 'failed', detail.pdfImport?.message || 'PDF importer failed')
      return detail.desktop.downloaded && !detail.pdfImport
    }, 'the new PDF copy was not indexed')
    navigate('/')
    await until(() => !document.querySelector('[data-pdf-canvas] canvas'), 'PDF reader did not close')
    await checkPdf(pdf)
    const removePdf = `/api/local/server/downloads/${pdf.id}`
    assert((await request(removePdf, 'DELETE')).status === 409, 'a download was removed without a confirmed path')
    assert((await request(removePdf, 'DELETE', { confirmPath: savedPdf.path })).status === 204, 'could not remove the PDF copy')
    await log('SERVER_FORMATS_PDF_READ')

    const manifest = await json(`/api/books/${epub.id}/pub/manifest.json`)
    assert(manifest.readingOrder[0].href.endsWith('ch1.xhtml'), 'server EPUB manifest did not load')
    navigate(`/read/${epub.id}`)
    await until(() => [...document.querySelectorAll('iframe')].some(frame =>
      frame.contentDocument?.body?.innerText.includes('This is a generated fixture paragraph')),
    'server EPUB text did not render')
    const contents = await until(() => [...document.querySelectorAll('button:enabled')]
      .find(button => button.textContent.trim() === 'Contents'), 'EPUB navigator did not become ready')
    contents.click()
    const chapter = await until(() => [...document.querySelectorAll('dialog[open] button:enabled')]
      .find(button => button.textContent.trim() === 'Chapter 2'), 'EPUB chapter jump was not available')
    chapter.click()
    const epubProgress = `/api/books/${epub.id}/progress`
    const savedEpub = await until(async () => {
      const current = await json(epubProgress)
      return current.locator?.href?.endsWith('ch2.xhtml') && current.locator.text?.highlight && current
    }, 'desktop EPUB did not save a text anchor from its rendered page')
    assert(savedEpub.locator.text.highlight.length >= 8, 'desktop anchor has no useful text')

    // A native-style Locator points at the heading even though its progression
    // would place the navigator near the end of a multi-page chapter.
    const first = manifest.readingOrder[0].href
    const result = await json(epubProgress, 'PUT', {
      locator: { href: first, type: 'application/xhtml+xml', locations: { progression: 0.98, totalProgression: 0.2 },
        text: { highlight: 'Chapter 1', after: 'This is a generated fixture paragraph' } },
      totalProgression: 0.2, updatedAt: Date.now() + 100,
    })
    assert(result.locator.text.highlight === 'Chapter 1', 'incoming text locator was changed')
    navigate('/')
    await until(() => !document.querySelector('iframe'), 'EPUB reader did not close')
    navigate(`/read/${epub.id}`)
    await until(() => {
      const jump = [...document.querySelectorAll('button:enabled')].find(button => button.textContent.trim() === 'Jump')
      if (jump) { jump.click(); return false }
      return [...document.querySelectorAll('iframe:not([aria-hidden="true"])')].some(frame => {
        const heading = frame.contentDocument?.querySelector('h1')
        const rect = heading?.getBoundingClientRect()
        return heading?.textContent === 'Chapter 1' && rect?.left >= 0 && rect.right <= frame.contentWindow.innerWidth &&
          rect.top >= 0 && rect.bottom <= frame.contentWindow.innerHeight
      })
    }, 'a native text locator did not resume at its visible sentence')
    await log('SERVER_FORMATS_EPUB_ANCHOR')
    await checkComic(cbz)
    await checkComic(cbr)
    await log('SERVER_FORMATS_STREAMED')

    // The format allowlist must preserve actual comic archive extensions.
    const download = await json('/api/local/server/downloads', 'POST', { id: cbr.id })
    assert(download.path.endsWith('.cbr'), 'the CBR download was saved with the wrong extension')
    const localCbr = await json(`/api/books/${cbr.id}`)
    assert(localCbr.desktop.local && localCbr.desktop.downloaded, 'the downloaded CBR is not available locally')
    assert((await request(`/api/local/server/downloads/${cbr.id}`, 'DELETE', { confirmPath: download.path })).status === 204, 'could not remove the test download')
    await log('SERVER_FORMATS_OK')
  } catch (error) {
    await log(`SERVER_FORMATS_FAIL ${error.message || error}`)
  } finally {
    quit()
  }
})()
