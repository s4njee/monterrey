// A test build injects this script into the packaged WKWebView.
(() => {
  const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const get = async (path) => {
    const res = await fetch(path)
    if (!res.ok) throw new Error(`${path} returned ${res.status}`)
    return res.json()
  }
  const canvas = (page) => document.querySelector(`[data-comic-page="${page}"] canvas`)
  const slider = () => Number(document.querySelector('input[aria-label="Go to page"]')?.value)
  const current = async () => {
    const id = /^\/read\/([^/]+)$/.exec(location.pathname)?.[1]
    if (!id) return undefined
    return get(`/api/books/${id}`)
  }

  async function waitFor(check, label) {
    for (let attempt = 0; attempt < 160; attempt++) {
      const result = await check()
      if (result) return result
      await sleep(100)
    }
    throw new Error(`Timed out waiting for ${label}. ${location.pathname} ${document.body?.innerText}`)
  }

  async function run() {
    if (window.__MONTERREY_MAC_SMOKE_RESUME__) {
      await waitFor(() => canvas(2) && slider() === 2, 'the saved PDF page after restart')
      await log('MACOS_SMOKE_RESTORED')
      return
    }
    await waitFor(() => canvas(1), 'the PDF opened by Launch Services on cold start')
    const pdf = await current()
    if (pdf?.format !== 'pdf' || pdf.title !== 'A Small Field Guide') throw new Error('Incorrect PDF metadata')
    const pages = await get(`/api/books/${pdf.id}/pages`)
    const res = await fetch(`/api/books/${pdf.id}/file?revision=${pages.localPdf.revision}`,
      { headers: { Range: 'bytes=0-7' } })
    if (res.status !== 206 || await res.text() !== '%PDF-1.4') throw new Error('PDF byte ranges failed in WKWebView')
    document.querySelector('button[aria-label="Next page"]').click()
    await waitFor(() => canvas(2) && slider() === 2, 'PDF page two')
    await waitFor(async () => (await get(`/api/books/${pdf.id}/progress`)).locator?.locations?.position === 2, 'saved PDF locator')
    await log('MACOS_SMOKE_SAVED')

    await waitFor(async () => (await current())?.format === 'epub' && [...document.querySelectorAll('iframe')].some((frame) => {
      try { return frame.contentDocument?.body?.innerText.trim().length > 0 } catch { return false }
    }), 'rendered EPUB from a warm file-open event')
    // The reader records the opening once it's ready, just after the text shows. The next file
    // is opened at the line below, and would close it before that.
    await waitFor(async () => (await current())?.state?.lastOpenedAt, 'EPUB last-opened time')
    await log('MACOS_SMOKE_EPUB')

    for (const [format, extension] of [['CBZ', '.cbz'], ['CBR', '.cbr']]) {
      await waitFor(async () => (await current())?.file?.name.endsWith(extension) &&
        [...document.querySelectorAll('[data-comic-page] img')].some((image) => image.complete && image.naturalWidth > 0),
      `rendered ${format} from a warm file-open event`)
      await log(`MACOS_SMOKE_${format}`)
    }
    await waitFor(async () => (await current())?.id === pdf.id && canvas(2) && slider() === 2, 'PDF page two after reopening the file')
    await log('MACOS_SMOKE_QUIT')
  }

  void run().catch((error) => log(`MACOS_SMOKE_ERROR ${error.message}`))
    .then(() => fetch('/api/local/perf/quit', { method: 'POST' }))
})()
