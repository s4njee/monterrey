// Run in the isolated typography probe build with typography.epub.
// Repeat in the same scratch profile with googleFontsOffline set and networking disabled.
;(async () => {
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  async function until(get, message) {
    for (let i = 0; i < 440; i++) {
      const found = await get()
      if (found) return found
      await new Promise((resolve) => setTimeout(resolve, 80))
    }
    throw new Error(message)
  }
  const request = (path, method = 'GET', body) => fetch(path, {
    method, body: body === undefined ? undefined : JSON.stringify(body),
    headers: { 'X-Monterrey-CSRF': '1' },
  })
  const click = (root, label) => {
    const control = [...root.querySelectorAll('button')].find((el) =>
      el.getAttribute('aria-label') === label || el.textContent.trim() === label)
    if (!control || control.disabled) return false
    control.click()
    return true
  }
  const frame = () => [...document.querySelectorAll('main iframe')].find((el) => el.style.visibility !== 'hidden' &&
    el.getAttribute('aria-hidden') !== 'true' && el.contentDocument?.querySelector('#sample'))?.contentDocument
  const usesFont = (id) => frame()?.querySelector('style[data-monterrey-font]')?.textContent.includes(id) &&
    frame()?.documentElement.style.getPropertyValue('--USER__fontFamily').includes(id)
  const settings = () => JSON.parse(localStorage.getItem('monterrey.desktop-reading.v1') ?? '{}')
  async function result(root, name, action) {
    const summary = await until(() => root.querySelector('[data-setting="google-fonts"]'), 'No Google Fonts picker')
    summary.parentElement.open = true
    const input = summary.parentElement.querySelector('input[type=search]')
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, name.toLowerCase())
    input.dispatchEvent(new Event('input', { bubbles: true }))
    await until(() => click(summary.parentElement, `${action} ${name}`),
      `No ${action} result for ${name}: ${summary.parentElement.textContent}`)
  }
  try {
    await until(frame, 'Typography fixture did not open')
    const book = location.pathname.split('/').at(-1)
    const catalog = await (await request('/api/local/google-fonts')).json()
    const lora = catalog.fonts.find(({ name }) => name === 'Lora')
    const sans = catalog.fonts.find(({ name }) => name === 'Open Sans')
    assert(lora && sans && catalog.fonts.some(({ name }) => name === 'Noto Sans Arabic'), 'Public families were missing')
    if (!globalThis.googleFontsOffline) {
      assert((await fetch('/api/local/google-fonts', { method: 'POST', body: JSON.stringify(lora.id) })).status === 403,
        'Google font install did not require the shell’s request header')
      assert((await request('/api/local/google-fonts', 'POST', 'https://example.com/font')).status === 404,
        'Google font install accepted a non-catalog URL')
      await until(() => click(document, 'Reading settings'), 'Aa was unavailable')
      const aa = await until(() => document.querySelector('#reading-settings, dialog[open]:has([aria-label="Page colour"])'),
        'Aa did not open')
      await result(aa, 'Lora', 'Download & use')
      await until(() => usesFont(lora.id), 'Downloaded Lora was not applied to the EPUB')
      assert(settings().books[book].font === lora.id && !settings().defaults.font, 'Aa changed the default instead of the book')
      assert(click(aa, 'Done') || click(aa, 'Close dialog'), 'Aa did not close')
      window.dispatchEvent(new CustomEvent('monterrey:settings', { detail: { reading: true } }))
      const dialog = await until(() => document.querySelector('dialog[data-desktop-settings][open]'), 'Settings did not open')
      await result(dialog, 'Open Sans', 'Download & use')
      await until(() => settings().defaults.font === sans.id, 'Settings did not save the default')
      assert(settings().books[book].font === lora.id && usesFont(lora.id), 'Changing the default replaced the book font')
      assert(click(dialog, 'Close Settings'), 'Settings did not close')
      await log('GOOGLE_FONTS_PASS interactive')
    } else {
      await until(() => usesFont(lora.id), 'The saved book font was missing after an offline restart')
      assert(settings().defaults.font === sans.id, 'The Google reading default was missing after restart')
      const reused = await request('/api/local/google-fonts', 'POST', lora.id)
      assert(reused.ok && (await reused.json()).id === lora.id, 'The saved Google font could not be reused offline')
      const missing = catalog.fonts.find(({ name }) => name === 'Roboto')
      assert((await request('/api/local/google-fonts', 'POST', missing.id)).status === 502,
        'A missing font did not report its offline download failure')
      await log('GOOGLE_FONTS_PASS offline restart')
    }
  } catch (error) {
    await log('GOOGLE_FONTS_FAIL ' + (error.stack ?? error))
  } finally {
    void request('/api/local/perf/quit', 'POST').catch(() => {})
  }
})()
