// Run in an isolated desktop probe with an LTR CBZ containing at least two
// pages. The driver selects native View menu entries and presses the keys.
// After MANGA_MENU_PASS interactive, reopen with mangaMenuRestart set.
;(async () => {
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  async function until(read, message) {
    for (let i = 0; i < 230; i++) {
      const result = await read()
      if (result) return result
      await new Promise((resolve) => setTimeout(resolve, 95))
    }
    throw new Error(message)
  }
  const viewport = () => document.querySelector('[aria-label="Comic pages"]')
  const page = () => Number(document.querySelector('input[aria-label="Go to page"]')?.value)
  const direction = () => viewport()?.dataset.direction
  const saved = async () => (await (await fetch('/api/local/comics/' + location.pathname.split('/').at(-1) + '/view')).json())?.direction
  const finished = () => fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})

  try {
    await until(() => viewport()?.querySelector('img') && page(), 'The test comic did not open')
    if (globalThis.mangaMenuRestart) {
      await until(async () => direction() === 'rtl' && await saved() === 'rtl', 'The right-to-left choice was lost after restart')
      await log('MANGA_MENU_READY_RESET')
      await until(async () => direction() === 'ltr' && await saved() === 'book', 'From the Comic did not restore metadata')
      await log('MANGA_MENU_PASS restart')
    } else {
      if (direction() !== 'ltr' || page() !== 1) throw new Error('Start with a fresh LTR comic at page one')
      await log('MANGA_MENU_READY_RTL')
      await until(async () => direction() === 'rtl' && await saved() === 'rtl', 'Right to Left did not apply and save')
      if (page() !== 1) throw new Error('Changing reading direction moved the current page')
      await log('MANGA_MENU_READY_LEFT_ARROW')
      await until(() => page() > 1, 'Left Arrow did not advance in manga mode')
      await log('MANGA_MENU_READY_LTR')
      await until(async () => direction() === 'ltr' && await saved() === 'ltr', 'Left to Right did not apply and save')
      await log('MANGA_MENU_READY_LTR_BACK')
      await until(() => page() === 1, 'Left Arrow did not go back in left-to-right mode')
      await log('MANGA_MENU_READY_RTL_AGAIN')
      await until(async () => direction() === 'rtl' && await saved() === 'rtl', 'The second Right to Left choice did not save')
      await log('MANGA_MENU_PASS interactive')
    }
  } catch (error) {
    await log('MANGA_MENU_FAIL ' + error.message + '\n' + (error.stack ?? ''))
  } finally { void finished() }
})()
