// Run in a debug desktop build via MONTERREY_DEV_SCRIPT, with epub3.epub as
// the startup file and a disposable profile. See desktop/README.md.
;(async () => {
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const delay = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (condition, message) => { if (!condition) throw new Error(message) }
  const check = async (fn, message) => {
    for (let i = 0; i < 150; i++) {
      const value = await fn()
      if (value) return value
      await delay(65)
    }
    throw new Error(message)
  }
  const surface = () => document.querySelector('dialog[data-desktop-settings][open]')
  const search = () => surface()?.querySelector('input[type=search]')
  const button = (text, root = document) =>
    [...root.querySelectorAll('button')].find(el => el.textContent.trim() === text)
  const category = text => button(text, surface().querySelector('nav')).click()
  const focused = () => document.activeElement
  const call = async (path, method = 'GET', data) => {
    const response = await fetch(path, {
      method,
      headers: { 'X-Monterrey-CSRF': '1', ...(data === undefined ? {} : { 'Content-Type': 'application/json' }) },
      body: data === undefined ? undefined : JSON.stringify(data),
    })
    assert(response.ok, `${path}: ${response.status}`)
    return response.json()
  }
  const set = (element, value) => {
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(element), 'value').set.call(element, value)
    element.dispatchEvent(new Event('input', { bubbles: true }))
    element.dispatchEvent(new Event('change', { bubbles: true }))
  }
  const query = async (words, setting) => {
    set(await check(search, 'Settings search did not appear'), words)
    const result = await check(() => surface().querySelector('li button'), `No search result for ${words}`)
    result.focus()
    result.click()
    return check(() => focused()?.dataset?.setting === setting && focused(), `Search did not focus ${setting}`)
  }
  const esc = () => focused().dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true, cancelable: true }))
  try {
    const aa = await check(() => document.querySelector('button[title="Reading settings (A)"]'), 'EPUB reader did not open')
    await check(() => document.querySelector('iframe'), 'EPUB page did not render')
    aa.focus()
    await log('SETTINGS_READY_FOR_SHORTCUT')
    const original = await check(surface, 'Ctrl+, did not open Settings')
    assert(focused() === search(), 'Settings did not focus search')
    set(search(), 'dark mode')
    await check(() => surface().querySelectorAll('li button').length >= 2, 'Missing dark mode results')
    const windows = await call('/api/local/dev-menu?settings', 'POST')
    assert(windows.windows.length === 1, 'Settings opened an extra window')
    assert(surface() === original && search().value === 'dark mode' && focused() === search(),
      'Reopening Settings lost the existing surface, search query, or focus')

    const size = await query('font size', 'text-size')
    assert(size.options.length >= 16 && [...size.options].some((option) => option.value === '26'),
      'The existing text sizes or large-print choices were not available')
    set(size, '26')
    await check(() => JSON.parse(localStorage.getItem('monterrey.desktop-reading.v1')).defaults.size === 26, 'Text size was not saved')
    esc()
    await check(() => !surface() && focused() === aa, 'Escape did not restore focus to the reader')

    aa.click()
    const link = await check(() => button('Open Reading settings…'), 'Aa has no link to Settings')
    link.click()
    await check(() => surface()?.querySelector('[data-setting=text-size]')?.value === '26',
      'Aa did not open the same reading preferences')
    surface().querySelector('[aria-label="Close Settings"]').click()
    await check(() => !surface() && focused() === link, 'Close did not return focus to Aa')
    assert(document.querySelector('[aria-label="Text size, 26 pixels"]'), 'Aa did not reflect the Settings change')
    link.click()

    // How it starts, the wheel and arrow keys, motion and storage (B17.1 to B17.3).
    const start = await query('resume', 'start')
    await check(() => start.getAttribute('aria-busy') === 'false', 'The startup choice did not load')
    set(start, 'library')
    await check(async () => (await call('/api/local/start')).start === 'library', 'The startup choice was not saved')
    set(start, '')
    await check(async () => (await call('/api/local/start')).start === null, 'The startup choice was not cleared')
    set(await query('default sort', 'sort'), 'title')
    set(await query('wheel', 'wheel'), 'off')
    set(await query('arrow keys', 'arrows'), 'all')
    set(await query('motion', 'motion'), 'reduced')
    await check(() => document.documentElement.hasAttribute('data-reduce-motion'), 'Reduce motion was not applied')
    const input = JSON.parse(localStorage.getItem('monterrey.input'))
    assert(input.wheel === 'off' && input.arrows === 'all' && input.motion === 'reduced' &&
      localStorage.getItem('monterrey.shelfSort') === 'title', `Reading input was not saved: ${JSON.stringify(input)}`)
    set(surface().querySelector('[data-setting=motion]'), 'system')
    category('Storage & Sync')
    const caches = await check(() => surface().querySelector('[data-setting=caches]'), 'Storage was not measured')
    const pages = caches.parentElement.querySelector('[aria-label="Clear Comic pages…"]')
    assert(pages, 'The comic cache has no Clear button')
    if (!pages.disabled) {
      pages.click()
      const warning = await check(() => surface().querySelector('[role=alert]'), 'Clearing did not say what goes')
      assert(warning.textContent.includes('Your comics, places and notes stay'), warning.textContent)
      warning.parentElement.querySelector('button').click()
      await check(() => surface().querySelector('[aria-label="Clear Comic pages…"]')?.disabled, 'The comic cache was not cleared')
    }
    await log(`SETTINGS_STORAGE ${surface().querySelectorAll('[data-setting=caches] ~ ul li, [data-setting=storage] ~ ul li').length}`)
    const theme = await query('dark mode', 'theme')
    set(theme, 'paper-night')
    await check(() => document.documentElement.dataset.theme === 'paper-night' &&
      localStorage.getItem('monterrey.theme') === 'paper-night', 'App theme was not applied and saved')
    category('Accessibility')
    const zoom = await check(() => {
      const action = button('Zoom in', surface())
      return action?.getAttribute('aria-disabled') === 'false' && action
    }, 'Native zoom did not load')
    zoom.click()
    await check(() => surface().querySelector('output')?.textContent === '110%', 'Native zoom did not change')
    const resetZoom = await check(() => {
      const action = button('Actual size', surface())
      return action?.getAttribute('aria-disabled') === 'false' && action
    }, 'Native zoom reset did not become available')
    resetZoom.click()
    await check(() => surface().querySelector('output')?.textContent === '100%', 'Native zoom did not reset')
    category('Storage & Sync')
    await check(() => button('Export backup…', surface()) && button('Import backup…', surface()), 'Backup controls are missing')
    button('Open Server settings', surface()).click()
    await check(() => !surface() && location.pathname === '/server', 'Server link did not open the Server page')

    await call('/api/local/dev-menu?library', 'POST')
    const settings = await check(() => button('Settings'), 'The library has no Settings button')
    settings.click()
    await check(surface, 'Library button did not open Settings')
    const cover = await query('cover size', 'cover-size')
    set(cover, '185')
    esc()
    await check(() => !surface() && focused() === settings, 'Closing did not restore library focus')
    button('All books').click()
    await check(() => document.querySelector('input[aria-label="Cover size"]')?.value === '185' &&
      document.querySelector('select[aria-label="Sort shelf"]')?.value === 'title',
      'The shelf did not use the cover size and sort')
    await log('SETTINGS_PASS')
  } catch (error) {
    await log(`SETTINGS_FAIL ${error.message || error}\n${error.stack || ''}`)
  }
})()
