// Run in a debug desktop build via MONTERREY_DEV_SCRIPT with a disposable profile and, as files to
// open, EPUBs and a PDF that all have the word "lantern" inside and not in their titles (B17.5).
;(async () => {
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = async (fn, message, tries = 150) => {
    for (let i = 0; i < tries; i++) {
      const value = await fn()
      if (value) return value
      await delay(100)
    }
    throw new Error(message)
  }
  const text = () => document.body.innerText
  const button = name => [...document.querySelectorAll('button')].find(b => (b.getAttribute('aria-label') || b.textContent.trim()) === name)
  const json = path => fetch(path).then(r => r.json())
  try {
    const step = sessionStorage.getItem('step')
    if (step === 'read') {
      await check(() => location.pathname.startsWith('/read/'), 'A match did not open the reader')
      await check(() => Number(document.querySelector('[data-reader-chrome] input[type=range]')?.value) > 1, 'The book opened at its start')
      await delay(700)
      await log('TEXT_PASS')
      return
    }
    if (step) return
    sessionStorage.setItem('step', 'search')
    const books = (await json('/api/books')).items.length
    if (location.pathname !== '/' || !location.search) { sessionStorage.removeItem('step'); location.href = '/?q=lantern'; return }
    ;(await check(() => button('Search inside books'), 'The search inside books was not offered')).click()
    await check(async () => (await json('/api/local/text')).ready === books, 'Not every book was read')
    await check(() => document.querySelectorAll('mark').length >= books, 'Not every book was found')
    if (!text().includes('Page 3 ·')) throw new Error('The PDF has no page number')
    await log(`TEXT_FOUND ${document.querySelectorAll('mark').length}`)
    await delay(800)
    sessionStorage.setItem('step', 'read')
    ;[...document.querySelectorAll('a:has(mark)')].find(a => a.textContent.includes('midnight')).click()
  } catch (error) {
    await log(`TEXT_FAIL ${error.message || error}`)
  }
})()
