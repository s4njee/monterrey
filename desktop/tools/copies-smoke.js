// Run in a debug desktop build via MONTERREY_DEV_SCRIPT with a disposable profile, any books, and a
// file `copies-folder` in the profile's data folder that names an empty folder to copy to: the
// picker is the system's own, so a script can't use it (B17.6, B17.8).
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
  const choose = (select, value) => {
    Object.getOwnPropertyDescriptor(HTMLSelectElement.prototype, 'value').set.call(select, value)
    select.dispatchEvent(new Event('change', { bubbles: true }))
  }
  try {
    if (location.search !== '?shelf=all') { location.href = '/?shelf=all'; return }
    if (sessionStorage.getItem('started')) return
    sessionStorage.setItem('started', '1')
    ;(await check(() => button('Choose books'), 'Books could not be chosen')).click()
    ;(await check(() => button('Choose all shown'), 'No books are shown')).click()
    ;(await check(() => button('Save copies…'), 'Copies were not offered')).click()
    const dialog = await check(() => document.querySelector('dialog[open]'), 'The panel did not open')
    await check(() => button('Change folder', dialog), 'The folder is not remembered')
    const [preset, names] = dialog.querySelectorAll('select')
    choose(preset, 'cbz')
    choose(names, '{author}/{title}')
    await check(() => dialog.textContent.includes('For example'), 'No example names')
    await delay(400)
    await log(`COPIES_EXAMPLE ${dialog.textContent.split('For example: ')[1].split('Files that')[0]}`)
    button('Save ', dialog).click()
    const said = await check(() => /saved and checked|already there|not saved/.exec(document.querySelector('dialog[open] [role=status]')?.textContent)?.input, 'The copies were not finished')
    await log(`COPIES_PASS ${said}`)
  } catch (error) {
    await log(`COPIES_FAIL ${error.message || error}`)
  }
})()
