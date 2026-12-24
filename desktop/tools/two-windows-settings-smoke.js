// Run in a debug desktop build via MONTERREY_DEV_SCRIPT with a disposable profile and no files
// (B17.4). Two windows have Settings open, each changes something else, and both changes stay.
;(async () => {
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms))
  const check = async (fn, message) => {
    for (let i = 0; i < 150; i++) {
      const value = await fn()
      if (value) return value
      await delay(65)
    }
    throw new Error(message)
  }
  const field = name => document.querySelector(`dialog[open] [data-setting="${name}"]`)
  const set = (element, value) => {
    element.value = value
    element.dispatchEvent(new Event('change', { bubbles: true }))
  }
  const second = location.pathname === '/words'
  try {
    await check(() => document.querySelector('h1'), 'The window did not open')
    dispatchEvent(new CustomEvent('monterrey:settings', { detail: { reading: true } }))
    await check(() => field('wheel'), 'Settings did not open')
    if (second) {
      localStorage.setItem('test.second', 'open')
      await check(() => localStorage.getItem('test.first') === 'changed', 'The first window did not change')
      set(field('arrows'), 'all')
      set(field('page-colour'), 'sepia')
      localStorage.setItem('test.second', 'changed')
      return
    }
    await fetch('/api/local/windows', { method: 'POST', body: JSON.stringify({ page: '/words' }) })
    await check(() => localStorage.getItem('test.second') === 'open', 'The second window did not open')
    set(field('wheel'), 'off')
    set(field('layout'), 'scroll')
    localStorage.setItem('test.first', 'changed')
    await check(() => localStorage.getItem('test.second') === 'changed', 'The second window did not change')
    await check(() => field('arrows').value === 'all' && field('page-colour').value === 'sepia',
      'The first window does not show the second’s changes')
    if (field('wheel').value !== 'off' || field('layout').value !== 'scroll') throw new Error('The first window’s changes were lost')
    await delay(500)
    const kept = await (await fetch('/api/me/settings')).json()
    if (kept.settings.layout !== 'scroll' || kept.settings.pageTheme !== 'sepia') throw new Error(`Saved ${JSON.stringify(kept.settings)}`)
    await log('TWO_WINDOWS_PASS')
  } catch (error) {
    await log(`TWO_WINDOWS_FAIL ${second ? 'second' : 'first'}: ${error.message || error}`)
  }
})()
