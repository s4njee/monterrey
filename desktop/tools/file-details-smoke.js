// Run in a debug desktop build via MONTERREY_DEV_SCRIPT with a disposable profile and a COPY of one
// EPUB, which this script changes and puts back (B17.7).
;(async () => {
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = async (fn, message) => {
    for (let i = 0; i < 150; i++) {
      const value = await fn()
      if (value) return value
      await delay(100)
    }
    throw new Error(message)
  }
  const button = (name, within = document) => [...within.querySelectorAll('button')].find(b => !b.disabled && b.textContent.trim().startsWith(name))
  const get = path => fetch(path).then(r => r.json())
  try {
    const book = (await check(async () => (await get('/api/books')).items, 'No books'))[0]
    const page = `/books/${encodeURIComponent(book.id)}`
    if (location.pathname !== page) { location.href = page; return }
    if (sessionStorage.getItem('started')) return
    sessionStorage.setItem('started', '1')
    await fetch(`/api/local/books/${book.id}/metadata`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json', 'X-Monterrey-CSRF': '1' },
      body: JSON.stringify({ metadata: { title: 'Written title', authors: ['New Author'], series: 'Smoke', seriesIndex: 2, tags: ['tried'] } }),
    })
    ;(await check(() => [...document.querySelectorAll('summary, button')].find(b => b.textContent === '•••'), 'No actions')).click()
    ;(await check(() => button('Details in the file…'), 'Not offered')).click()
    const dialog = await check(() => [...document.querySelectorAll('dialog[open]')].find(d => button('Write into', d)), 'No panel')
    await log(`FILE_PLAN ${dialog.textContent.match(/The file doesn’t have[^.]*/)?.[0]}`)
    button('Write into', dialog).click()
    await check(() => dialog.textContent.includes('The details are in the file.'), 'Not written')
    const after = (await get('/api/books')).items
    if (after.length !== 1 || after[0].id !== book.id) throw new Error('It became another book')
    if (!globalThis.keepWritten) {
      ;(await check(() => button('Put the original back', dialog), 'No original')).click()
      await check(() => dialog.textContent.includes('The original file is back'), 'Not put back')
    }
    await log('FILE_PASS')
  } catch (error) {
    await log(`FILE_FAIL ${error.message || error}`)
  }
})()
