// Debug desktop probe with typography.epub in a fresh profile. Opens a second
// native window on the same book and verifies both preference scopes.
;(async () => {
  const phaseKey = 'monterrey.typography-scope-smoke'
  const primary = localStorage.getItem(phaseKey) === null
  if (primary) localStorage.setItem(phaseKey, 'starting')
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const until = async (check, failure) => {
    for (let i = 0; i < 180; i++) {
      const result = check()
      if (result) return result
      await new Promise((resolve) => setTimeout(resolve, 75))
    }
    throw new Error(failure)
  }
  const button = (root, name) => [...root.querySelectorAll('button')].find((item) =>
    item.textContent.trim() === name || item.getAttribute('aria-label') === name)
  const set = (control, value) => {
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(control), 'value').set.call(control, String(value))
    control.dispatchEvent(new Event('input', { bubbles: true }))
    control.dispatchEvent(new Event('change', { bubbles: true }))
  }
  const settings = () => document.querySelector('dialog[data-desktop-settings][open]')
  const aa = () => document.querySelector('#reading-settings, dialog[open]:has([aria-label="Page colour"])')
  const size = (root) => root?.querySelector('[data-setting="text-size"]')
  const paragraph = (root) => root?.querySelector('[data-setting="paragraph"]')
  const data = () => JSON.parse(localStorage.getItem('monterrey.desktop-reading.v1') ?? '{}')
  const openSettings = async () => {
    window.dispatchEvent(new CustomEvent('monterrey:settings', {detail: {reading: true}}))
    await until(() => size(settings()), 'Reading defaults did not open')
  }
  const openAa = async () => {
    const control = await until(() => button(document, 'Reading settings'), 'Aa is not available')
    if (control.getAttribute('aria-expanded') !== 'true') control.click()
    return until(() => size(aa()), 'Book typography did not open')
  }

  try {
    await until(() => button(document, 'Reading settings'), 'Book did not open')
    const id = location.pathname.split('/').at(-1)
    await openSettings()
    if (primary) {
      set(size(settings()), 26)
      await until(() => data().defaults?.size === 26, 'Default size did not save')
      const response = await fetch('/api/local/dev-menu?open-in-new-window', {method: 'POST'})
      if (!response.ok || (await response.json()).windows.length !== 2) throw new Error('Second window did not open')
      await until(() => localStorage.getItem(phaseKey) === 'ready', 'Second window did not observe the default')
      button(settings(), 'Close Settings').click()
      set(await openAa(), 40)
      await until(() => data().books?.[id]?.size === 40, 'Book size did not save')
      await until(() => localStorage.getItem(phaseKey) === 'edited-default', 'Second window did not apply the new default')
      await until(() => size(aa())?.value === '40' && paragraph(aa())?.value === '0.9',
        'This book did not retain its overridden size and inherit the new paragraph spacing')
      button(aa(), 'Reset text size').click()
      await until(() => localStorage.getItem(phaseKey) === 'reset-seen', 'Book reset did not reach the second window')
      if (data().defaults.size !== 26 || data().defaults.paragraph !== 0.9 || data().books?.[id]?.size !== undefined) {
        throw new Error('Editing or resetting a book field clobbered the device defaults')
      }
      await log('EPIC4_SCOPE_PASS')
    } else {
      if (size(settings()).value !== '26') throw new Error('New window did not inherit the device text size')
      const summary = [...settings().querySelectorAll('summary')].find((item) => item.textContent === 'Customize')
      summary.parentElement.open = true
      localStorage.setItem(phaseKey, 'ready')
      await until(() => data().books?.[id]?.size === 40, 'Existing window edit did not reach the new window')
      set(paragraph(settings()), 0.9)
      const apply = await until(() => {
        const item = button(settings(), 'Apply adjustments')
        return item && !item.disabled && item
      }, 'Spacing preview did not become available')
      apply.click()
      await until(() => data().defaults.paragraph === 0.9, 'Default spacing was not saved')
      button(settings(), 'Close Settings').click()
      const textSize = await openAa()
      if (textSize.value !== '40') throw new Error('Editing a default cleared the book override')
      localStorage.setItem(phaseKey, 'edited-default')
      await until(() => size(aa())?.value === '26', 'Aa did not inherit the default after Reset')
      localStorage.setItem(phaseKey, 'reset-seen')
    }
  } catch (error) {
    await log('EPIC4_SCOPE_FAIL ' + (primary ? 'first' : 'second') + ' window: ' + (error.message || error))
  }
})()
