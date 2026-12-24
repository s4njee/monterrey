// Run in a debug desktop build via MONTERREY_DEV_SCRIPT with a disposable profile and at least one
// EPUB and one other book. Opens a saved filter as a library of its own (B17.10).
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
  const get = path => fetch(path).then(r => r.json())
  try {
    const scope = new URLSearchParams(location.search).get('folder')
    if (!scope) {
      if (location.search !== '?shelf=all') { location.href = '/?shelf=all'; return }
      await fetch('/api/me/items/filter/smoke', {
        method: 'PUT',
        headers: { 'Content-Type': 'application/json', 'X-Monterrey-CSRF': '1' },
        body: JSON.stringify({ updatedAt: Date.now(), value: { name: 'Just EPUBs', query: 'format=epub', series: false, pinned: false } }),
      })
      ;(await check(() => [...document.querySelectorAll('button')].find(b => /^Filter/.test(b.textContent.trim())), 'No filters')).click()
      const open = await check(() => [...document.querySelectorAll('a')].find(a => a.textContent === 'Open as library'), 'Not offered')
      await check(() => [...document.querySelectorAll('button')].some(b => b.textContent.startsWith('Export this list')), 'No CSV')
      open.click()
      return
    }
    const all = (await get('/api/books')).total
    const some = (await get(`/api/books?folder=${encodeURIComponent(scope)}`)).total
    if (!some || some >= all) throw new Error(`The filter finds ${some} of ${all}`)
    await check(() => /Just EPUBs/.test(document.querySelector('h1')?.textContent), 'Its name is not the title')
    await log(`FILTER_PASS ${some} of ${all} books`)
  } catch (error) {
    await log(`FILTER_FAIL ${error.message || error}`)
  }
})()
