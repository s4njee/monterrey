// Use the actual app and archive. For cancellation/crash the shell briefly
// substitutes a FIFO after the book detail has loaded, holding a native read
// until the probe has seen the "Extracting" UI.
;(async () => {
  const mode = globalThis.monterreyCbrSmoke
  const nativeFetch = window.fetch.bind(window)
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const log = body => nativeFetch('/api/local/dev-log', { method: 'POST', body })
  const button = text => [...document.querySelectorAll('button')].find(b => b.textContent === text && !b.disabled)
  async function until(check, description) {
    for (let i = 0; i < 160; i++) {
      const value = await check()
      if (value) return value
      await sleep(60)
    }
    throw new Error(`${description}: ${document.body?.innerText.slice(0, 350)}`)
  }
  const get = async path => {
    const response = await nativeFetch(path)
    assert(response.ok, `${path} returned ${response.status}`)
    return response.json()
  }
  try {
    if ((mode === 'resume' || mode === 'corrupt') && !location.pathname.startsWith('/read/')) {
      const books = await get('/api/books')
      assert(books.items.length === 1, 'expected a single imported CBR')
      location.assign(`/read/${books.items[0].id}?page=2`)
      return
    }
    if ((mode === 'resume' || mode === 'corrupt') && new URLSearchParams(location.search).get('page') !== '2') {
      location.replace(`${location.pathname}?page=2`)
      return
    }
    const hold = mode === 'cancel' || mode === 'interrupt'
    if (hold) {
      let gate
      window.fetch = async (input, opts) => {
        const url = new URL(typeof input === 'string' || input instanceof URL ? input : input.url, location.href)
        if (url.pathname.startsWith('/api/local/cbr/') && opts?.method === 'GET') {
          gate ??= (async () => {
            await log('CBR_GATE')
            const id = url.pathname.split('/').at(-2)
            await until(async () => (await nativeFetch(`/api/books/${id}`)).status === 404, 'source did not become a FIFO')
          })()
          await gate
        }
        return nativeFetch(input, opts)
      }
      await until(() => location.pathname.startsWith('/read/'), 'CBR did not open')
      await until(() => button('Cancel extraction'), 'no cancel control while reading from the held source')
      const progress = document.querySelector('progress[aria-label="CBR extraction progress"]')
      assert(progress?.max === 2 && progress.value === 0, 'expected visible progress at zero of two pages')
      assert(document.body.innerText.includes('0 of 2 pages extracted'), 'progress counts are missing')
      if (mode === 'interrupt') {
        await log('CBR_INTERRUPTED')
        return
      }
      button('Cancel extraction').click()
      await until(() => document.body.innerText.includes('Cancelling extraction'), 'cancel did not interrupt the active wait')
      await log('CBR_CANCEL_REQUESTED')
      await until(() => button('Retry page 1'), 'cancel did not settle with a usable retry action')
      const id = location.pathname.split('/').at(-1)
      await until(async () => (await nativeFetch(`/api/books/${id}`)).ok, 'source was not restored')
      button('Retry page 1').click()
      const page = await until(() => {
        const img = document.querySelector('img[alt="Comic page 1"]')
        return img?.naturalWidth === 48 && img
      }, 'retry did not render page 1')
      await page.decode()
    } else if (mode === 'corrupt') {
      await until(() => button('Retry page 2'), 'a corrupt archive did not offer a page retry')
      assert(document.querySelector('[data-comic-page="2"] [role="alert"]')?.textContent.includes('CBR'),
        'corruption did not produce an actionable page error')
      const id = location.pathname.split('/').at(-1)
      await log('CBR_NEEDS_REPAIR')
      await until(async () => (await nativeFetch(`/api/books/${id}`)).status === 404, 'failed source was not removed')
      await log('CBR_REPAIR_SEEN')
      await until(async () => (await nativeFetch(`/api/books/${id}`)).ok, 'intact source was not restored')
      button('Retry page 2').click()
      const image = await until(() => {
        const img = document.querySelector('img[alt="Comic page 2"]')
        return img?.naturalWidth === 96 && img
      }, 'repair did not render page 2')
      await image.decode()
    } else {
      await until(() => document.querySelector('[aria-label="Go to page"]')?.max === '2', 'reader controls did not load')
      const image = await until(() => {
        const img = document.querySelector('img[alt="Comic page 2"]')
        return img?.naturalWidth === 96 && img
      }, 'restarting did not replace the interrupted page')
      await image.decode()
    }
    await log(`CBR_RECOVERY_OK ${mode}`)
    void nativeFetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  } catch (error) {
    await log(`CBR_RECOVERY_FAIL ${mode}: ${error.message || error}`)
    void nativeFetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
