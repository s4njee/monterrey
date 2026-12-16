// Perf-only instrumentation, injected before PDF.js captures the native Worker.
;(async () => {
  const { mode, files } = window.__MONTERREY_PAGED_PERF__
  const NativeWorker = window.Worker
  const live = new Set()
  let started = 0
  let terminated = 0
  const ids = new WeakMap()
  window.Worker = class extends NativeWorker {
    constructor(...args) {
      super(...args)
      const id = ++started
      ids.set(this, id)
      live.add(id)
    }
    terminate() {
      if (live.delete(ids.get(this))) terminated++
      return super.terminate()
    }
  }

  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const paint = () => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)))
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  async function wait(check, message, timeout = 15000, interval = 30) {
    const until = performance.now() + timeout
    while (performance.now() < until) {
      const found = await check()
      if (found) return found
      await sleep(interval)
    }
    // Say what the window shows, so a failure on CI explains itself.
    const heading = document.querySelector('main h1, h1')?.textContent ?? 'no heading'
    throw new Error(`${message} (at ${location.pathname}, showing "${heading}")`)
  }
  async function request(path, body) {
    const res = await fetch(path, body === undefined ? {} : { method: 'POST', body: JSON.stringify(body) })
    assert(res.ok, `${path}: HTTP ${res.status}`)
    return res.status === 204 ? undefined : res.json()
  }
  const probe = (name, body = {}) => request(`/api/local/perf/${name}`, body)
  const active = n => document.querySelector(`[data-comic-page="${n}"]`)
  const imageReady = (format, page) => {
    const box = active(page)
    if (format === 'pdf') return Boolean(box?.querySelector('canvas')?.width)
    const image = box?.querySelector('img')
    return Boolean(image?.complete && image.naturalWidth)
  }
  const go = path => {
    history.pushState(null, '', path)
    dispatchEvent(new PopStateEvent('popstate'))
  }
  const library = () => location.pathname === '/' && document.querySelector('main h1')?.textContent === 'Library'
  function checked(sample) {
    assert(sample.cacheBytes <= sample.cacheCapBytes && sample.cacheDiskBytes <= sample.cacheCapBytes,
      `cache exceeded its real cap: ${JSON.stringify(sample)}`)
    assert(sample.memoryMiB > 0, 'Linux process-tree RSS is unavailable')
    return sample
  }
  const settled = () => wait(async () => {
    const sample = checked(await probe('sample'))
    return !sample.rarWriting && sample
  }, 'archive extraction did not settle', 25000, 80)

  async function open(format, id) {
    const before = started
    const time = performance.now()
    // Use the same SPA reader route the app uses when Open forwards a file.
    go(`/read/${id}?page=1`)
    await wait(() => imageReady(format, 1), `${format} first page did not render`)
    await paint()
    assert(format !== 'pdf' || (started > before && live.size > 0), 'PDF.js did not use a real reader worker')
    return performance.now() - time
  }
  async function close() {
    go('/')
    await wait(() => library() && live.size === 0 && !active(1), 'the closed reader retained a worker or page')
  }

  try {
    assert(files && Object.keys(files).length, 'no benchmark fixtures configured')
    // Setup, not a measurement (timing starts when a book opens). The desktop opens on its
    // home page, Project Gutenberg; the benchmark starts from the library. A fresh profile's
    // first launch also builds font and WebKit caches, which can be slow on a CI runner.
    await wait(() => document.querySelector('main h1'), 'the app did not start', 60000)
    await paint() // let the first page's effects run before leaving it
    if (location.pathname !== '/') go('/')
    await wait(library, 'the installed library did not load')
    const imported = await request('/api/local/files', { paths: Object.values(files) })
    assert(imported.ids?.length === Object.keys(files).length && !imported.failed?.length,
      `could not register benchmark fixtures: ${JSON.stringify(imported.failed)}`)
    dispatchEvent(new Event('monterrey:library-changed'))
    const books = Object.entries(files).map(([format], i) => [format, imported.ids[i]])
    for (const [format, id] of books) {
      if (format !== 'pdf') continue
      await wait(async () => {
        const detail = await request(`/api/books/${id}`)
        assert(detail.pdfImport?.state !== 'failed', detail.pdfImport?.message)
        return !detail.pdfImport && live.size === 0
      }, 'PDF indexing did not finish or its worker was retained', 25000, 100)
    }
    const baseline = await settled()
    assert(baseline.solidCaches === 0 && baseline.cacheDiskBytes === 0, 'measurement did not start with a clean derived cache')

    if (mode === 'paged') {
      assert(books.length === 1, 'measure one format at a time')
      const [[format, id]] = books
      const firstPageMs = await open(format, id)
      await sleep(1500)
      const sample = await settled()
      if (format === 'cbr') assert(sample.solidCaches === 1 && sample.cacheDiskBytes > 0, 'solid CBR did not fill a cold cache')
      await close()
      await probe('paged-result', { format, firstPageMs: Math.round(firstPageMs), baseline, settled: sample })
    } else {
      const cycles = []
      // One persistent webview, 20 actual open / turn / close passes for each format.
      for (let n = 1; n <= 20; n++) {
        for (const [format, id] of books) {
          await open(format, id)
          // Check page 2 rather than recording repeated opens of a cover only.
          window.dispatchEvent(new KeyboardEvent('keydown', { key: 'PageDown', bubbles: true }))
          await wait(() => imageReady(format, 2), `${format} page 2 failed in cycle ${n}`)
          await paint()
          await close()
          cycles.push({ n, format, liveWorkers: live.size, ...await settled() })
        }
      }
      assert(started === terminated, `only ${terminated} of ${started} workers terminated`)
      await probe('paged-result', { baseline, cycles, workersStarted: started, workersTerminated: terminated })
    }
  } catch (error) {
    await probe('paged-result', { error: String(error?.message || error) })
  }
})()
