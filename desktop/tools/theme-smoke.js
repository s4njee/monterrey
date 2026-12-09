// Debug desktop smoke. Open epub3.epub, epub2-ncx-only.epub, fixed-layout.epub,
// field-guide.pdf, nested.cbz and scripted.epub in that order in a disposable profile.
;(async () => {
  if (!globalThis.themeReopen) localStorage.setItem('monterrey.theme', 'paper-night')
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const wait = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (condition, message) => { if (!condition) throw new Error(message) }
  const check = async (fn, message) => {
    for (let i = 0; i < 180; i++) {
      const value = await fn()
      if (value) return value
      await wait(70)
    }
    throw new Error(message)
  }
  async function call(path, method = 'GET', body) {
    const options = { method, headers: { 'X-Monterrey-CSRF': '1' } }
    if (body !== undefined) options.body = JSON.stringify(body)
    const response = await fetch(path, options)
    assert(response.ok, `${method} ${path}: ${response.status}`)
    return response.status === 204 ? undefined : response.json()
  }
  const set = (el, value) => {
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value').set.call(el, value)
    el.dispatchEvent(new Event('input', { bubbles: true }))
    el.dispatchEvent(new Event('change', { bubbles: true }))
  }
  const dialog = () => document.querySelector('dialog[data-desktop-settings][open]')
  const one = (selector, root = document) => root?.querySelector(selector)
  const button = (label, root = document) => [...(root?.querySelectorAll('button') ?? [])].find((el) =>
    el.getAttribute('aria-label') === label || el.textContent.trim() === label)
  const frame = () => [...document.querySelectorAll('main iframe')].find((f) =>
    f.style.visibility !== 'hidden' && f.contentDocument?.body?.textContent.trim())
  const pageNumber = () => one('input[aria-label="Go to page"]')?.getAttribute('aria-valuetext')
  const pageBg = () => one('main[data-sidebar], main:has([data-reader-surface])')?.style.getPropertyValue('--reader-view-bg').trim().toUpperCase()
  const appBg = () => getComputedStyle(document.documentElement).getPropertyValue('--color-bg').trim().toUpperCase()
  const themeChoice = () => one('[data-setting=theme]', dialog())
  const pageChoice = () => one('[data-setting=page-colour]', dialog())
  const selectedSwatch = () => one('[aria-label="Page colour"] [aria-checked=true]')?.getAttribute('aria-label')
  const applySwatch = label => button(label, one('[aria-label="Page colour"]')).click()
  const warmth = () => one('[aria-label="Page colour"]')?.parentElement.querySelector('[data-setting=warmth]')
  const read = id => {
    history.pushState(null, '', '/read/' + id)
    dispatchEvent(new PopStateEvent('popstate'))
  }
  async function aa() {
    const control = await check(() => button('Reading settings'), 'Missing Aa control')
    if (control.getAttribute('aria-expanded') !== 'true') control.click()
    await check(() => one('[aria-label="Page colour"]'), 'Aa appearance controls did not open')
  }
  async function settings() {
    await call('/api/local/dev-menu?settings', 'POST')
    await check(dialog, 'Desktop Settings did not open')
  }
  async function category(name) {
    button(name, one('nav', dialog())).click()
    await check(() => one('section > h3', dialog())?.textContent === name, `Missing ${name} panel`)
  }
  function chooseFile(palette) {
    const input = one('input[type=file]', dialog())
    const files = new DataTransfer()
    files.items.add(new File([JSON.stringify(palette)], 'test-palette.json', { type: 'application/json' }))
    input.files = files.files
    input.dispatchEvent(new Event('change', { bubbles: true }))
  }

  try {
    const publication = await check(frame, 'Reflowable EPUB did not render')
    const first = location.pathname.split('/').at(-1)
    const base = '/api/books/' + first
    if (globalThis.themeReopen) {
      assert(appBg() === '#102534', 'Custom palette did not survive restart')
      await aa()
      assert(selectedSwatch() === 'Night', 'Local page override did not survive restart')
      assert(pageBg() === '#110C09', 'Saved page override was not applied')
      await log('THEMES_PASS restart')
      return
    }
    assert(document.documentElement.dataset.theme === 'paper-night', 'Legacy Paper Night selection did not load')
    const details = await Promise.all((await call('/api/books?limit=20')).items.map(({ id }) => call('/api/books/' + id)))
    const fixture = name => details.find((b) => b.file.name === name)?.id
    await settings()
    await category('Appearance')
    set(themeChoice(), 'slate')
    await check(() => appBg() === '#171E29', 'Slate was not applied to the app')
    assert(one('figure', dialog()).textContent.includes('Slate'), 'Slate has no labelled preview')
    await category('Reading')
    assert(pageChoice().selectedOptions[0].textContent === 'Follow app', 'Auto is not labelled Follow app')
    const preview = one('figure[aria-label="Page colour preview"]', dialog())
    assert(preview?.querySelector('mark') && preview.textContent.includes('Follow app (Night)'), 'Reading preview did not follow the dark app')
    set(pageChoice(), 'paper')
    await check(() => pageBg() === '#F5EEE1', 'Light pages did not stay separate from the dark app')
    assert(appBg() === '#171E29', 'Changing the page changed the app palette')
    button('Close Settings', dialog()).click()
    await wait(450)
    button('Contents').click()
    const chapterTwo = await check(() => button('Chapter 2', one('dialog[open]')), 'Missing second chapter')
    chapterTwo.click()
    await check(() => frame()?.contentDocument?.querySelector('h1')?.textContent === 'Chapter 2', 'Could not jump in the EPUB')
    await aa()
    await wait(550)
    const place = pageNumber()
    const locator = { href: 'OEBPS/ch2.xhtml', type: 'application/xhtml+xml', text: { highlight: 'This is a generated fixture paragraph' } }
    await call(base + '/highlights/theme-test', 'PUT', { locator, color: 'sage', note: 'Theme test note', updatedAt: Date.now() })
    const savedHighlight = (await call(base + '/highlights')).find((h) => h.id === 'theme-test')
    assert(savedHighlight?.value.note === 'Theme test note', 'Could not create a theme test note')
    applySwatch('Night')
    await check(() => pageBg() === '#110C09' && frame()?.contentDocument?.documentElement.style
      .getPropertyValue('--USER__backgroundColor').trim().toUpperCase() === '#110C09', 'Night did not reach the reflowable page')
    await wait(550)
    assert(pageNumber() === place, `Changing colour moved the reader from ${place} to ${pageNumber()}`)
    assert((await call('/api/me/settings')).settings.pageTheme === 'paper', 'Aa overwrote the profile page default')
    assert(localStorage.getItem(`monterrey.page-theme.${first}`) === 'night', 'Per-book theme was not saved')
    set(warmth(), '0.5')
    await check(() => pageBg() !== '#110C09', 'Warmth did not reach the paper')
    assert(!one('[data-warmth]'), 'Reader placed a colour wash over book artwork')
    set(warmth(), '0')
    await check(() => pageBg() === '#110C09', 'Warmth did not reset')
    await wait(500)
    assert(pageNumber() === place && frame()?.contentDocument?.querySelector('h1')?.textContent === 'Chapter 2', 'Changing warmth moved the reader')
    const afterHighlight = (await call(base + '/highlights')).find((h) => h.id === 'theme-test')
    assert(JSON.stringify(afterHighlight) === JSON.stringify(savedHighlight), 'Changing palette or warmth rewrote a note or its anchor')

    const second = fixture('epub2-ncx-only.epub')
    assert(second, 'Missing second EPUB fixture')
    read(second)
    await check(() => frame() && frame() !== publication && pageBg() === '#F5EEE1', 'A second book did not inherit Paper')
    await aa()
    assert(selectedSwatch() === 'Paper', 'A second book picked up the local override')
    read(first)
    await check(() => pageBg() === '#110C09', 'The first book lost its override on reopen')
    await aa()
    button('Use reading default').click()
    await check(() => pageBg() === '#F5EEE1', 'Clearing a page override did not restore the Reading default')

    const illustrated = fixture('scripted.epub')
    assert(illustrated, 'Missing illustrated EPUB fixture')
    read(illustrated)
    const image = await check(() => {
      const img = frame()?.contentDocument?.querySelector('#local')
      return img?.complete && img.naturalWidth && img
    }, 'Reflowable EPUB illustration did not load')
    const pixels = (img) => {
      const canvas = img.ownerDocument.createElement('canvas')
      canvas.width = img.naturalWidth
      canvas.height = img.naturalHeight
      canvas.getContext('2d').drawImage(img, 0, 0)
      return canvas.toDataURL()
    }
    const illustrationPixels = pixels(image)
    await aa()
    applySwatch('Night')
    set(warmth(), '0.5')
    await check(() => frame()?.contentDocument?.documentElement.style.getPropertyValue('--USER__backgroundColor').toUpperCase() === '#2A1B0F',
      'Night and warmth did not reach the illustrated EPUB')
    const shadedImage = frame()?.contentDocument?.querySelector('#local')
    assert(pixels(shadedImage) === illustrationPixels && shadedImage.ownerDocument.defaultView.getComputedStyle(shadedImage).filter === 'none',
      'Palette or warmth recoloured a reflowable illustration')

    const fixed = fixture('fixed-layout.epub')
    assert(fixed, 'Missing fixed-layout fixture')
    read(fixed)
    const fixedPage = await check(() => location.pathname.endsWith(fixed) && frame() &&
      one('[data-layout=fixed]') && frame(), 'Fixed EPUB did not render')
    await aa()
    const fixedStyle = fixedPage.contentDocument.documentElement.style.cssText
    const fixedImage = await check(() => {
      const img = fixedPage.contentDocument.querySelector('img')
      return img?.complete && img.naturalWidth && img
    }, 'Fixed EPUB artwork did not load')
    const fixedImageUrl = fixedImage.src
    applySwatch('Dusk')
    await check(() => pageBg() === '#4A3A30', 'Fixed EPUB surround did not change')
    assert(fixedStyle === fixedPage.contentDocument.documentElement.style.cssText, 'Fixed EPUB page style was changed')
    assert(fixedImage.src === fixedImageUrl && fixedImage.ownerDocument.defaultView.getComputedStyle(fixedImage).filter === 'none', 'Fixed EPUB artwork was recoloured')

    const pdf = fixture('field-guide.pdf')
    assert(pdf, 'Missing PDF fixture')
    // Let the normal startup indexer finish the PDF before opening it.
    await check(async () => !(await call('/api/books/' + pdf)).pdfImport, 'PDF indexing did not finish')
    read(pdf)
    await check(() => button('Page text'), 'PDF Page text control did not appear')
    await aa()
    const canvas = await check(() => one('[data-pdf-canvas] canvas'), 'PDF canvas did not appear')
    await wait(500)
    const originalPixels = canvas.toDataURL()
    applySwatch('Night')
    await check(() => pageBg() === '#110C09', 'PDF surround did not change')
    await wait(300)
    assert(one('[data-pdf-canvas] canvas').toDataURL() === originalPixels, 'Switching palette changed PDF pixels')
    button('Page text').click()
    const text = await check(() => one('dialog[open] textarea'), 'PDF Page text was not readable')
    assert(getComputedStyle(text).backgroundColor === 'rgb(17, 12, 9)', 'PDF transcript did not use the page palette')
    button('Close dialog', one('dialog[open]')).click()

    const comic = fixture('nested.cbz')
    assert(comic, 'Missing comic fixture')
    read(comic)
    const comicImage = await check(() => one('[data-comic-page] img'), 'Comic artwork did not render')
    await aa()
    const imageSource = comicImage.src
    applySwatch('Sepia')
    await check(() => pageBg() === '#E6D2AE', 'Comic surround did not change')
    assert(comicImage.src === imageSource && getComputedStyle(comicImage).filter === 'none' && !one('[data-warmth]'), 'Comic artwork was recoloured')

    await settings()
    await category('Appearance')
    button('New palette…', dialog()).click()
    const name = await check(() => one('input[maxlength="48"]', dialog()), 'Custom editor did not open')
    const colour = (label) => [...dialog().querySelectorAll('label')].find((el) => el.textContent.trim().startsWith(label) &&
      el.querySelector('input[type=color]'))?.querySelector('input[type=color]')
    set(name, 'Storm glass')
    set(colour('Text'), '#171e29')
    await check(() => button('Save and use palette', dialog()).disabled, 'Unreadable palette could be applied')
    button('Revert changes', dialog()).click()
    await check(() => colour('Text').value === '#eff5ff', 'Revert did not restore the Slate text')
    set(name, 'Storm glass')
    set(colour('Window'), '#102534')
    await check(() => one('figure', dialog())?.style.getPropertyValue('--color-bg') === '#102534', 'Draft preview did not update')
    assert(appBg() === '#171E29', 'Editing a draft changed the actual app')
    button('Save and use palette', dialog()).click()
    await check(() => appBg() === '#102534', 'Saved custom palette was not applied')
    await log('THEMES_READY_FOR_EXPORT')
    button('Export palette…', dialog()).click()
    await check(() => dialog()?.textContent.includes('Palette exported.'), 'Native export did not complete')
    const stored = JSON.parse(localStorage.getItem('monterrey.palettes')).palettes[0]
    const { base: themeBase, colors } = stored
    chooseFile({ kind: 'monterrey-palette', version: 1, name: 'Bad', base: themeBase, colors, script: 'x' })
    await check(() => one('[role=alert]', dialog())?.textContent.includes('only'), 'Import accepted unexpected executable data')
    chooseFile({ kind: 'monterrey-palette', version: 1, name: 'Imported glass', base: themeBase, colors })
    await check(() => dialog().textContent.includes('Preview imported palette'), 'Import did not open a preview')
    assert(themeChoice().value === stored.id, 'Import applied without confirmation')
    button('Save and use palette', dialog()).click()
    await check(() => themeChoice().selectedOptions[0].textContent === 'Imported glass', 'Import could not be applied')
    const importedId = themeChoice().value
    button('Edit palette…', dialog()).click()
    const editName = await check(() => one('input[maxlength="48"]', dialog()), 'Saved palette could not be edited')
    set(editName, 'Edited glass')
    button('Save and use palette', dialog()).click()
    await check(() => themeChoice().selectedOptions[0].textContent === 'Edited glass', 'Edits were not applied')
    assert(themeChoice().value === importedId, 'Editing created a duplicate palette')
    button('Delete palette…', dialog()).click()
    await check(() => button('Delete this palette', dialog()), 'Delete confirmation was missing')
    button('Delete this palette', dialog()).click()
    await check(() => appBg() === '#F5EEE1' && themeChoice().value === 'paper', 'Deleting active palette did not recover Paper')
    set(themeChoice(), stored.id)
    await check(() => appBg() === '#102534', 'Previously saved palette could not be selected')
    button('Use Paper', dialog()).click()
    await check(() => appBg() === '#F5EEE1', 'Recovery action did not restore Paper')
    set(themeChoice(), stored.id)
    button('Close Settings', dialog()).click()
    read(first)
    await aa()
    applySwatch('Night')
    await check(() => pageBg() === '#110C09', 'Could not save a per-book theme for restart')
    await log('THEMES_PASS interactive')
  } catch (error) {
    await log(`THEMES_FAIL ${error.message || error}\n${error.stack || ''}`)
  }
})()
