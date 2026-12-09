// Run with typography.epub, fixed-layout.epub, field-guide.pdf, rotated-scan.pdf
// and nested.cbz as startup files in a scratch profile.
;(async () => {
  const log = (body) => fetch('/api/local/dev-log', { method: 'POST', body })
  const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
  const assert = (ok, message) => { if (!ok) throw new Error(message) }
  const until = async (fn, message) => {
    for (let i = 0; i < 180; i++) {
      const value = await fn()
      if (value) return value
      await delay(75)
    }
    throw new Error(message)
  }
  const button = (text, root = document) => [...root.querySelectorAll('button')].find((el) =>
    el.textContent.trim() === text || el.getAttribute('aria-label') === text)
  const set = (el, value) => {
    Object.getOwnPropertyDescriptor(Object.getPrototypeOf(el), 'value').set.call(el, String(value))
    el.dispatchEvent(new Event('input', { bubbles: true }))
    el.dispatchEvent(new Event('change', { bubbles: true }))
  }
  const options = () => document.querySelector('#reading-settings, dialog[open]:has([aria-label="Page colour"])')
  const setting = (name, root = options()) => root?.querySelector(`[data-setting="${name}"]`)
  const frame = () => [...document.querySelectorAll('main iframe')].find((el) => el.style.visibility !== 'hidden' &&
    el.getAttribute('aria-hidden') !== 'true' && el.contentDocument?.body?.textContent.trim())?.contentDocument
  const css = (name) => frame()?.documentElement.style.getPropertyValue('--USER__' + name).trim()
  const sizeApplied = (px) => parseFloat(css('fontSize')) === Math.round(px / 16 * 100)
  const store = () => JSON.parse(localStorage.getItem('monterrey.desktop-reading.v1') ?? '{}')
  const target = 'Passage 17.'
  const targetOnPage = () => {
    const doc = frame()
    const node = doc?.querySelector('#passage-17')?.firstChild
    if (!node) return false
    const range = doc.createRange()
    range.setStart(node, 0)
    range.setEnd(node, target.length)
    const rect = range.getBoundingClientRect()
    return rect.width > 0 && rect.right > 0 && rect.left < doc.defaultView.innerWidth &&
      rect.bottom > 0 && rect.top < doc.defaultView.innerHeight
  }
  const progressWrites = []
  const fetchOriginal = window.fetch.bind(window)
  window.fetch = (resource, init) => {
    const path = typeof resource === 'string' ? resource : resource.url || resource.href
    if (/(?:\/api\/books\/)[^/]+\/progress$/.test(path) && (init?.method ?? resource.method)?.toUpperCase() === 'PUT') {
      progressWrites.push(JSON.parse(init.body))
    }
    return fetchOriginal(resource, init)
  }
  const reader = (id) => {
    history.pushState(null, '', '/read/' + id)
    dispatchEvent(new PopStateEvent('popstate'))
  }
  const call = async (path, method = 'GET', body) => {
    const res = await fetch(path, { method, headers: { 'X-Monterrey-CSRF': '1' }, body })
    assert(res.ok, `${method} ${path} returned ${res.status}`)
    return res.status === 204 ? undefined : res.json()
  }
  const aa = async () => {
    const toggle = await until(() => button('Reading settings'), 'Aa was unavailable')
    if (toggle.getAttribute('aria-expanded') !== 'true') toggle.click()
    return until(options, 'Aa did not open')
  }
  const closeAa = () => {
    const pane = options()
    const control = button('Done', pane) ?? button('Close dialog', pane)
    control.click()
  }
  const expand = (root, label) => {
    const item = [...root.querySelectorAll('summary')].find((el) => el.textContent.trim() === label)
    item.parentElement.open = true
    return item.parentElement
  }
  const dialog = (title) => [...document.querySelectorAll('dialog[open]')].find((el) => el.querySelector('h2')?.textContent === title)
  const typeSheet = () => options()?.querySelector('[data-setting="typography-mode"]')
  const resize = (size) => globalThis.typographyNativeProbe
    ? call(`/api/local/typography-probe/resize?${size}`, 'POST') : undefined
  const finish = async (result) => {
    await log('EPIC4_PASS ' + result)
    if (globalThis.typographyNativeProbe) void call('/api/local/perf/quit', 'POST').catch(() => {})
  }

  try {
    await until(() => frame()?.querySelector('#sample'), 'Mixed EPUB did not open')
    const id = location.pathname.split('/').at(-1)
    const progressPath = '/api/books/' + id + '/progress'
    const highlightPath = '/api/books/' + id + '/highlights'
    if (globalThis.typographyReopen) {
      await until(targetOnPage, 'Restart did not return to the same passage')
      const reopened = await aa()
      assert(setting('text-size', reopened).value === '26', 'Book typography did not survive restart')
      assert(store().defaults.size === 46, 'Device preset did not survive restart')
      assert((await call(highlightPath)).some((note) => note.id === 'typography-smoke-note' &&
        note.value.note === 'An annotation to preserve' && note.value.locator.text.highlight === target), 'Note anchor did not survive restart')
      await finish('restart')
      return
    }
    const profile = await call('/api/me/settings')
    const zoom = await call('/api/local/interface-zoom')
    let pane = await aa()
    const size = setting('text-size', pane)
    assert(size.value === '19' && [...size.options].some((option) => option.value === '64'), 'Missing legacy or large-print sizes')
    set(size, 64)
    await until(() => sizeApplied(64), 'Large print did not reach the EPUB')
    assert((await call('/api/local/interface-zoom')).zoom === zoom.zoom, 'Text size changed interface zoom')
    const fine = expand(pane, 'Customize')
    const previewStart = performance.now()
    const beforePreview = localStorage.getItem('monterrey.desktop-reading.v1')
    for (const value of [0.3, 0.8, 1.4, 0.7, 0.8]) set(setting('paragraph', fine), value)
    set(setting('letter', fine), 0.12)
    set(setting('word', fine), 0.22)
    await until(() => !button('Discard preview', fine).disabled, 'Spacing controls did not stage a preview')
    assert(localStorage.getItem('monterrey.desktop-reading.v1') === beforePreview, 'Preview was saved before Apply')
    await log('EPIC4_TIMING preview-ready-ms=' + Math.round(performance.now() - previewStart))
    button('Discard preview', fine).click()
    assert(store().books[id].letter === undefined, 'Discarded spacing was retained')
    await until(() => button('Apply adjustments', fine).disabled, 'Discard did not clear the preview')
    set(setting('paragraph', fine), 0.8)
    set(setting('letter', fine), 0.12)
    set(setting('word', fine), 0.22)
    await until(() => !button('Apply adjustments', fine).disabled, 'Spacing changes could not be applied')
    button('Apply adjustments', fine).click()
    await until(() => store().books[id].letter === 0.12 && store().books[id].word === 0.22 && store().books[id].paragraph === 0.8,
      'The applied spacing was not saved for this book')
    await until(() => css('letterSpacing') && css('wordSpacing') && css('paraSpacing'), 'Readium did not receive fine spacing')
    const manual = frame()
    for (const selector of ['em', 'a[href="#note"]', 'aside', 'table', 'pre', '#poem br', '[dir=rtl]', 'ruby rt']) {
      assert(manual.querySelector(selector), `Publication lost its ${selector} structure`)
    }
    const arabic = manual.querySelector('#sample [lang="ar"]')
    assert(manual.defaultView.getComputedStyle(arabic).direction === 'rtl', 'Arabic lost its right-to-left direction')
    assert(manual.documentElement.lang === 'en' && manual.querySelector('[lang="ja"] rt').textContent === 'とうきょう',
      'Book language or Japanese ruby disappeared')
    set(setting('justify', fine), 'justify')
    await until(() => css('textAlign') === 'justify', 'Justified alignment did not reach Readium')
    set(setting('justify', fine), 'start')
    await until(() => css('textAlign') === 'start', 'Start alignment did not reach Readium')
    const hyphenation = setting('hyphens', fine)
    if (!hyphenation.checked) hyphenation.click()
    await until(() => css('bodyHyphens') === 'auto', 'Language-aware hyphenation did not reach Readium')
    button('Reset letter spacing', fine).click()
    await until(() => !css('letterSpacing'), 'Reset did not remove the letter spacing override')
    set(setting('typography-mode', pane), 'publisher')
    await until(() => !css('fontFamily') && !css('paraSpacing') && !css('textAlign'), 'Publisher mode retained reader overrides')
    assert(css('fontSize'), 'Publisher mode disabled accessibility text scaling')
    set(setting('typography-mode', pane), 'reader')
    await until(() => css('fontFamily'), 'Reader typography did not return')

    const preset = expand(pane, 'Reading presets')
    assert(preset.querySelector('dl').textContent.includes('46 px'), 'Preset fields were not previewed')
    button('Apply to this book', preset).click()
    await until(() => store().books[id].size === 46, 'Preset was not copied to this book')
    button('Edit preset', preset).click()
    const name = await until(() => preset.querySelector('input[maxlength="60"]'), 'Preset editor was unavailable')
    set(name, 'Readable on this device')
    await delay(50)
    button('Save preset', preset).click()
    await until(() => store().presets.some((item) => item.name === 'Readable on this device'), 'Preset edit was not saved')
    assert(store().books[id].size === 46, 'Editing a named preset changed an existing book')
    button('Apply as reading default', preset).click()
    await until(() => store().defaults?.size === 46, 'Device default preset was not applied')
    set(setting('text-size', pane), 26)
    await until(() => store().books[id].size === 26, 'Book override did not replace the inherited size')
    button('Reset text size', pane).click()
    await until(() => store().books[id].size === undefined && setting('text-size', pane).value === '46', 'Reset did not restore the reading default')
    set(setting('text-size', pane), 26)

    await log('EPIC4_PICK_FONT')
    const managed = await call('/api/local/fonts', 'POST', '{}')
    assert(managed?.id, 'Native font picker did not import a font')
    await log('EPIC4_FONT_IMPORTED')
    dispatchEvent(new Event('monterrey:local-fonts'))
    const fontPicker = setting('font', pane)
    await until(() => [...fontPicker.options].some((option) => option.value === managed.id), 'Imported font was unavailable in Aa')
    set(fontPicker, managed.id)
    await until(() => css('fontFamily')?.includes(managed.id) && frame()?.querySelector('[data-monterrey-font]'),
      'Imported font did not load in the EPUB')
    const fontDoc = frame()
    const publicationText = fontDoc.querySelector('#sample')
    const localFamily = 'Monterrey-' + managed.id
    assert((await fontDoc.fonts.load('26px "' + localFamily + '"', 'Café')).length > 0,
      'The selected font could not draw text inside the publication')
    assert(publicationText.textContent.includes('مرحبًا') && publicationText.textContent.includes('日本語') &&
      publicationText.textContent.includes('😀'), 'Mixed scripts did not survive the local font change')
    await log('EPIC4_GLYPHS_READY')
    await delay(350)
    await call('/api/local/fonts/' + managed.id, 'DELETE')
    dispatchEvent(new Event('monterrey:local-fonts'))
    await until(() => !css('fontFamily')?.includes(managed.id) && css('fontFamily')?.includes('Literata'), 'Missing font did not fall back')
    assert(JSON.stringify((await call('/api/me/settings')).settings) === JSON.stringify(profile.settings),
      'Desktop-only typography was copied into shared settings')

    closeAa()
    button('Contents').click()
    const chapter = await until(() => button('Vertical Japanese'), 'Vertical chapter was not listed')
    chapter.click()
    await until(() => frame()?.querySelector('html.vertical'), 'Vertical chapter did not open')
    assert(frame().defaultView.getComputedStyle(frame().documentElement).writingMode === 'vertical-rl', 'Vertical writing was lost')
    button('Search').click()
    set(await until(() => dialog('Search in book')?.querySelector('input'), 'Book search was unavailable'), target)
    const result = await until(() => [...dialog('Search in book')?.querySelectorAll('li button') ?? []].find((item) =>
      item.querySelector('mark')?.textContent.includes('Passage 17')), 'The middle-of-chapter search hit was unavailable')
    result.click()
    await until(targetOnPage, 'Search did not show the exact passage')
    const savedPosition = await until(async () => {
      const progress = await call(progressPath)
      return progress.locator?.href.endsWith('mixed.xhtml') && progress.locator.text?.highlight.includes(target) && progress
    }, 'No text position was saved for the middle-of-chapter jump')
    const written = progressWrites.length
    const note = { locator: { href: savedPosition.locator.href, type: savedPosition.locator.type, text: { highlight: target } },
      color: 'sage', note: 'An annotation to preserve', updatedAt: Date.now() }
    const originalNote = await call(highlightPath + '/typography-smoke-note', 'PUT', JSON.stringify(note))
    const selectPassage = await until(() => button('Select passage'), 'No keyboard passage selector')
    selectPassage.click()
    const selection = await until(() => dialog('Select passage')?.querySelector('textarea'), 'Book passage dialog was unavailable')
    const paragraphPicker = dialog('Select passage').querySelector('select:has(option[value=""])')
    const paragraph = [...paragraphPicker.options].find((option) => option.textContent.includes(target)) ?? paragraphPicker.options[1]
    set(paragraphPicker, paragraph.value)
    const selectedText = selection.value.slice(selection.selectionStart, selection.selectionEnd)
    assert(selectedText.length > 0, 'No unfinished passage selection was created')
    await log('EPIC4_RESIZE_NARROW')
    await resize('narrow')
    await until(() => innerWidth < 850, 'Test must resize the app below 850 px')
    await delay(650)
    assert(targetOnPage(), 'Narrow window lost the current passage')
    assert(selection.value.slice(selection.selectionStart, selection.selectionEnd) === selectedText,
      'Narrow resize changed the unfinished passage selection')
    button('Note', dialog('Select passage')).click()
    const noteEditor = () => document.querySelector('[data-book-sidebar] form[aria-label="New note"]')
    const noteInput = await until(() => noteEditor()?.querySelector('textarea'), 'Unfinished selection did not transfer to the draft note')
    set(noteInput, 'Keep this unfinished draft')
    await log('EPIC4_RESIZE_WIDE')
    await resize('wide')
    await until(() => innerWidth >= 1200, 'Test must restore a wide app')
    await delay(650)
    assert(targetOnPage(), 'Widening lost the current passage')
    assert(noteInput.value === 'Keep this unfinished draft' && noteEditor().querySelector('blockquote')?.textContent.trim() === selectedText.trim(),
      'Widening lost the draft or its quoted passage')
    button('Cancel', noteEditor()).click()
    pane = await aa()
    await until(typeSheet, 'Aa did not restore the EPUB typography controls')
    set(setting('text-size', pane), 19)
    await until(() => sizeApplied(19), 'The test size for two columns did not apply')
    set(setting('epub-pages', pane), 1)
    await until(() => css('colCount') === '1', 'Readium did not switch to one column')
    await delay(400)
    assert(targetOnPage(), 'One-page layout lost the current passage')
    set(setting('epub-pages', pane), 2)
    await until(() => document.querySelector('[data-columns="2"]'), 'Two-page choice was not saved')
    closeAa()
    await until(() => css('colCount') === '2', 'Readium did not switch to two columns with the sidebar closed')
    await delay(400)
    assert(targetOnPage(), 'Two-page layout lost the current passage')
    pane = await aa()
    const reflowStart = performance.now()
    set(setting('text-size', pane), 40)
    await until(() => sizeApplied(40) && targetOnPage(), 'Large-print reflow lost the current passage')
    await log('EPIC4_TIMING size-and-position-ms=' + Math.round(performance.now() - reflowStart))
    set(setting('text-size', pane), 26)
    await until(() => sizeApplied(26) && targetOnPage(), 'Restoring earlier text size lost the current passage')
    await delay(450)
    assert(JSON.stringify(await call(progressPath)) === JSON.stringify(savedPosition) && progressWrites.length === written,
      'An intermediate reflow wrote reading progress')
    const afterNotes = await call(highlightPath)
    assert(afterNotes.length === 1 && JSON.stringify(afterNotes[0]) === JSON.stringify(originalNote),
      'Reflow or the discarded draft rewrote an annotation')

    const details = await Promise.all((await call('/api/books?limit=24')).items.map((book) => call('/api/books/' + book.id)))
    const find = (filename) => details.find((book) => book.file.name === filename)?.id
    const fixed = find('fixed-layout.epub')
    reader(fixed)
    await until(() => document.querySelector('[data-layout=fixed]'), 'Fixed-layout fixture did not open')
    pane = await aa()
    assert(!setting('text-size', pane) && pane.textContent.includes('Fit'), 'Fixed EPUB exposed text controls or lost fit')
    const pdf = find('field-guide.pdf')
    await until(async () => !(await call('/api/books/' + pdf)).pdfImport, 'PDF not indexed')
    reader(pdf)
    await until(() => document.querySelector('[data-pdf-canvas] canvas') && button('Page text'), 'Text PDF did not open')
    pane = await aa()
    set(setting('page-fit', pane), 'width')
    await until(() => document.querySelector('[data-fit=width]'), 'PDF Fit width did not apply')
    set(setting('page-fit', pane), 'page')
    await until(() => document.querySelector('[data-fit=page]'), 'PDF Whole page did not apply')
    const canvas = document.querySelector('[data-pdf-canvas] canvas')
    await delay(500)
    const pixels = canvas.toDataURL()
    set(setting('text-size', pane), 46)
    const pdfFine = expand(pane, 'Customize')
    assert(!setting('word', pdfFine) && !setting('letter', pdfFine), 'PDF exposed EPUB-only spacing')
    set(setting('line-spacing', pdfFine), 1.9)
    set(setting('measure', pdfFine), 42)
    set(setting('padding', pdfFine), 34)
    await until(() => !button('Apply adjustments', pdfFine).disabled, 'PDF text spacing preview was unavailable')
    button('Apply adjustments', pdfFine).click()
    button('Night', pane).click()
    await delay(400)
    assert(document.querySelector('[data-pdf-canvas] canvas').toDataURL() === pixels, 'Text appearance changed the PDF pixels')
    const textButton = button('Page text')
    textButton.focus()
    textButton.click()
    const transcript = await until(() => document.querySelector('dialog[open] textarea'), 'Page text did not appear')
    assert(getComputedStyle(transcript).fontSize === '46px', 'Page text did not use the selected size')
    assert(Math.abs(parseFloat(getComputedStyle(transcript).lineHeight) - 87.4) < 0.1 && transcript.style.maxInlineSize.includes('42ch') &&
      transcript.style.paddingInline.includes('34px'), 'Page text did not use line spacing, line width, or padding')
    assert(getComputedStyle(transcript).backgroundColor === 'rgb(17, 12, 9)', 'The transcript did not use the selected dark page colour')
    button('Larger text', document.querySelector('dialog[open]')).click()
    await until(() => getComputedStyle(transcript).fontSize === '52px', 'Page text controls did not change the open transcript')
    button('Close dialog').click()
    await until(() => document.activeElement === textButton, 'Closing the transcript did not restore focus')
    button('Search').click()
    set(await until(() => dialog('Search in book')?.querySelector('input'), 'PDF search was unavailable'), 'Ada Fixture')
    await until(() => dialog('Search in book')?.querySelector('mark')?.textContent.includes('Ada Fixture'),
      'PDF search stopped finding the original text after styling Page text')
    button('Close dialog', dialog('Search in book')).click()
    const scan = find('rotated-scan.pdf')
    await until(async () => !(await call('/api/books/' + scan)).pdfImport, 'Scan not indexed')
    reader(scan)
    const scanText = await until(() => {
      const control = button('Page text')
      return control && control !== textButton && document.querySelector('[data-pdf-canvas] canvas') && control
    }, 'Scan did not open')
    scanText.click()
    await until(() => document.querySelector('dialog[open]')?.textContent.includes('no searchable text'), 'Scan did not explain that text is unavailable')
    const comic = find('nested.cbz')
    reader(comic)
    await until(() => document.querySelector('[data-comic-page] img'), 'Comic did not open')
    pane = await aa()
    assert(!setting('text-size', pane) && pane.textContent.includes('Reading direction'), 'Comic controls did not reflect its capabilities')
    reader(id)
    await until(targetOnPage, 'Reopening EPUB after a different format lost the saved passage')
    assert(store().books[id].size === 26 && store().defaults.size === 46, 'Opening other formats overwrote EPUB settings')
    await finish('interactive')
  } catch (error) {
    await log(`EPIC4_FAIL ${error.message || error}\n${error.stack || ''}`)
  }
})()
