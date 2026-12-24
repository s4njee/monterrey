// Run in a debug desktop build via MONTERREY_DEV_SCRIPT with a disposable profile. Serve any RSS or
// Atom file at http://127.0.0.1:8099/feed.xml first, such as with `python3 -m http.server` (B17.11).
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
  try {
    if (location.pathname !== '/catalogs') { location.href = '/catalogs'; return }
    ;(await check(() => button('News feeds…'), 'Not offered')).click()
    const dialog = await check(() => document.querySelector('dialog[open]'), 'No panel')
    const address = dialog.querySelector('input')
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(address, 'http://127.0.0.1:8099/feed.xml')
    address.dispatchEvent(new Event('input', { bubbles: true }))
    await delay(100)
    button('Subscribe', dialog).click()
    await check(() => /The first issue of/.test(dialog.textContent) || dialog.querySelector('[role=alert]'), 'No answer')
    await log(`NEWS_SAID ${dialog.querySelector('[role=alert], [role=status]').textContent}`)
    ;(await check(() => button('Look now', dialog), 'No feed')).click()
    await check(() => dialog.textContent.includes('Nothing new yet.'), 'The same news twice')
    const books = (await fetch('/api/books').then(r => r.json())).items
    if (books.length !== 1) throw new Error(`${books.length} books`)
    await log(`NEWS_PASS ${books[0].title}`)
  } catch (error) {
    await log(`NEWS_FAIL ${error.message || error}`)
  }
})()
