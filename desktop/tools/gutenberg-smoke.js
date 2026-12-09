// Run with MONTERREY_DEV_SCRIPT in a scratch profile, first online and again
// with globalThis.gutenbergOffline = true and the network unavailable.
;(async () => {
  const title = 'The Time Machine'
  const offline = Boolean(globalThis.gutenbergOffline)
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (condition, message) => { if (!condition) throw new Error(message) }
  const until = async (fn, description) => {
    for (let i = 0; i < 550; i++) {
      const value = await fn()
      if (value) return value
      const alert = document.querySelector('main [role=alert]')
      if (alert?.textContent) throw new Error(alert.textContent)
      await wait(100)
    }
    throw new Error(`Timeout waiting for ${description} at ${location.pathname}`)
  }
  const readButton = () => document.querySelector(`button[aria-label="Read ${title}"]`)
  async function command(name) {
    const response = await fetch(`/api/local/dev-menu?${name}`, { method: 'POST' })
    assert(response.ok, `Desktop command ${name} failed`)
  }

  try {
    assert(location.pathname === '/gutenberg', 'The gallery was not the launch view')
    await until(() => document.querySelector('main h1')?.textContent === 'Project Gutenberg', 'Gutenberg gallery')
    const search = await until(() => document.querySelector('input[type=search]'), 'title search')
    await command('find')
    assert(document.activeElement === search, 'Find did not focus the title search')
    const featured = await until(() => document.querySelector('[aria-labelledby=gutenberg-featured] li'), 'featured cover gallery')
    assert(featured.querySelector('button'), 'Featured title does not have a Read action')
    await until(() => {
      const image = featured.querySelector('img[data-loaded]')
      return image?.naturalWidth > 0 && image.src.endsWith('/api/local/gutenberg/cover/1342')
    }, 'featured cover from the thumbnail cache')
    const lastCover = document.querySelector('[aria-labelledby=gutenberg-featured] li:last-child')
    if (lastCover.getBoundingClientRect().top > window.innerHeight + 60) {
      assert(!lastCover.querySelector('img'), 'An offscreen cover was requested before scrolling')
      lastCover.scrollIntoView()
      await until(() => lastCover.querySelector('img[data-loaded]')?.naturalWidth > 0, 'cover fetched on scroll')
      window.scrollTo(0, 0)
    }
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(search, title)
    search.dispatchEvent(new Event('input', { bubbles: true }))
    await until(() => location.search.includes('q=The+Time+Machine'), 'title query in the desktop route')
    const result = await until(readButton, 'live catalog title outside the featured set')
    assert(result.closest('li').textContent.includes('Available offline') === offline, 'Incorrect offline status')
    if (!offline) {
      await until(() => {
        const image = result.closest('li').querySelector('img[data-loaded]')
        return image?.naturalWidth > 0 && image.src.endsWith('/api/local/gutenberg/cover/35')
      }, 'search result cover before downloading the EPUB')
    }
    result.click()
    const id = await until(() => /^\/read\/([a-zA-Z0-9_-]+)$/.exec(location.pathname)?.[1], 'local reader route')
    await until(() => document.querySelector('iframe'), 'an EPUB page rendered in the reader')
    const manifest = await fetch(`/api/books/${id}/pub/manifest.json`)
    assert(manifest.ok, 'Reader manifest is not available from the local library')

    await command('gutenberg')
    const saved = await until(() => document.querySelector('[aria-labelledby=gutenberg-saved]'), 'offline shelf')
    assert(saved.textContent.includes(title) && saved.querySelector('img'), 'Offline shelf is missing the downloaded book or its cover')
    const library = document.querySelector('a[href="/"]')
    assert(library?.textContent === 'My library', 'My library is no longer reachable from the gallery')
    library.click()
    await until(() => location.pathname === '/' && document.querySelector(`a[href="/books/${id}"]`), 'downloaded book in My library')
    await command('gutenberg')
    await until(() => location.pathname === '/gutenberg', 'return to gallery')
    await log(`GUTENBERG_PASS ${offline ? 'offline' : 'online'} ${id}`)
  } catch (error) {
    await log(`GUTENBERG_FAIL ${error.message || error}\n${error.stack || ''}`)
  }
})()
