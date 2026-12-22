// Async function body evaluated by the external WebKit test driver.
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
const query = selector => document.querySelector(selector)
const button = (text, root = document) => [...root.querySelectorAll('button:enabled')]
  .find(item => item.textContent.trim() === text)
const dialog = title => [...document.querySelectorAll('dialog[open]')]
  .find(item => item.querySelector('h2')?.textContent === title)

async function until(check, description) {
  for (let attempt = 0; attempt < 200; attempt++) {
    const result = await check()
    if (result) return result
    await sleep(100)
  }
  throw new Error(`Did not observe ${description} at ${location.pathname}. ${document.body?.innerText.slice(0, 550)}`)
}

const bookID = () => /^\/read\/([\w-]+)$/.exec(location.pathname)?.[1]
const byPage = number => query(`[data-comic-page="${number}"]`)
const epubDocument = number => [...document.querySelectorAll('iframe:not([aria-hidden="true"])')].find(frame => {
  const page = frame.contentDocument
  return page?.readyState === 'complete' && page.querySelector('h1')?.textContent === `Chapter ${number}`
})?.contentDocument

function visiblePage(number) {
  if (kind === 'epub') return !!epubDocument(number)
  if (Number(query('[aria-label="Go to page"]')?.value) !== number) return false
  if (kind === 'pdf') {
    const canvas = byPage(number)?.querySelector('[data-pdf-canvas] canvas')
    if (!canvas || !canvas.width || !canvas.height) return false
    // Check actual ink, not just a canvas element created ahead of rendering.
    const pixels = canvas.getContext('2d').getImageData(0, 0, canvas.width, canvas.height).data
    for (let index = 0; index < pixels.length; index += 4) {
      if (pixels[index + 3] === 255 && Math.min(pixels[index], pixels[index + 1], pixels[index + 2]) < 150) return true
    }
    return false
  }
  const image = byPage(number)?.querySelector('img')
  return image?.complete && image.naturalWidth > 0
}

async function checkReaderKeys() {
  const main = query('main')
  const header = query('[data-reader-chrome]')
  if (!main || !header) throw new Error('Missing reader chrome')
  const surface = query(kind === 'epub' ? '[aria-label="Book text"]' : '[aria-label="PDF pages"], [aria-label="Comic pages"]')
  if (!surface) throw new Error('Missing reading surface')
  const size = [surface.clientWidth, surface.clientHeight].join('x')
  const press = (key, modifiers = {}, node = document.activeElement) => {
    const view = node.ownerDocument.defaultView
    node.dispatchEvent(new view.KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...modifiers }))
  }
  const idle = () => main.dataset.chrome === 'idle'
  await until(() => idle() && getComputedStyle(header).opacity === '0', 'idle chrome to fade')
  if ([surface.clientWidth, surface.clientHeight].join('x') !== size) throw new Error('Chrome changed reading geometry')
  const frame = kind === 'epub' && query('iframe:not([aria-hidden="true"])')?.contentDocument
  const pointerTarget = frame?.body ?? surface
  pointerTarget.dispatchEvent(new MouseEvent('pointermove', { bubbles: true }))
  await until(() => !idle() && getComputedStyle(header).opacity === '1', 'pointer to reveal chrome')
  await until(idle, 'chrome to fade again')
  press('Control', {}, frame?.body ?? surface)
  await until(() => !idle(), 'a key to reveal chrome')
  if (kind === 'epub') return

  surface.focus()
  const zoom = () => Number(surface.dataset.zoom)
  press('+', { shiftKey: true })
  await until(() => zoom() > 1, 'plus to zoom the page')
  press('-')
  await until(() => zoom() === 1, 'minus to zoom back out')
  press('=')
  await until(() => zoom() > 1, 'equals to zoom the page')
  press('0')
  await until(() => zoom() === 1, 'zero to reset page zoom')

  const slider = query('[aria-label="Go to page"]')
  press('End')
  await until(() => Number(slider.value) === Number(slider.max), 'End to go to the last page')
  press('Home')
  await until(() => visiblePage(1), 'Home to go to the first page')
  press('g')
  const input = await until(() => query('dialog[open] input'), 'G to open the page dialog')
  await until(() => document.activeElement === input, 'page field focus')
  const form = input.form
  const setInput = Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set
  setInput.call(input, '0')
  input.dispatchEvent(new Event('input', { bubbles: true }))
  form.requestSubmit()
  await until(() => input.getAttribute('aria-invalid') === 'true', 'a bad page to be rejected')
  setInput.call(input, '2')
  input.dispatchEvent(new Event('input', { bubbles: true }))
  form.requestSubmit()
  await until(() => visiblePage(2) && !query('dialog[open]') && document.activeElement === surface, 'page 2 with focus restored')
  press('Home')
  await until(() => visiblePage(1), 'return to the first page')

  window.dispatchEvent(new CustomEvent('monterrey:command', { detail: 'shortcuts' }))
  const help = await until(() => query('dialog[open]'), 'shortcuts sheet to open')
  if (!help.textContent.includes('Comics and PDFs') || !help.textContent.includes('Reset page zoom')) {
    throw new Error('The shortcuts sheet does not show the paged controls')
  }
  press('Escape')
  await until(() => !query('dialog[open]'), 'shortcuts sheet to close')
}

if (phase === 'catalog') {
  const get = async path => {
    const response = await fetch(path, { cache: 'no-store' })
    if (!response.ok) throw new Error(`${path} returned ${response.status}`)
    return response.json()
  }
  const navigate = path => {
    history.pushState(null, '', path)
    dispatchEvent(new PopStateEvent('popstate'))
  }
  const list = await until(async () => {
    const result = await get('/api/books?format=epub')
    return result.total === 1 && result
  }, 'fixture EPUB in Library')
  const id = list.items[0].id
  navigate(`/books/${id}`)
  ;(await until(() => query('summary[aria-label="Book actions"]'), 'Book actions')).click()
  ;(await until(() => button('Edit metadata…'), 'metadata edit command')).click()
  const form = await until(() => dialog('Edit metadata'), 'metadata editor')
  const change = (field, text) => {
    const label = [...form.querySelectorAll('label')].find(item => item.textContent === field)
    const input = label?.querySelector('input, textarea')
    if (!input) throw new Error(`No metadata field ${field}`)
    const element = input.tagName === 'TEXTAREA' ? HTMLTextAreaElement : HTMLInputElement
    Object.getOwnPropertyDescriptor(element.prototype, 'value').set.call(input, text)
    input.dispatchEvent(new Event('input', { bubbles: true }))
  }
  change('Title', 'Catalog smoke title')
  change('Series', 'Smoke series')
  change('Tags, separated by commas', 'test-tag')
  button('Save metadata', form).click()
  await until(() => query('article h1')?.textContent === 'Catalog smoke title', 'changed title in book detail')
  const facets = await get('/api/books?format=epub&tag=test-tag&series=smoke+series')
  if (facets.total !== 1 || facets.items[0].id !== id) throw new Error('Metadata filters did not find the fixture')
  navigate('/')
  ;(await until(() => button('Back up library…'), 'Library backup button')).click()
  const backup = await until(() => dialog('Library backup'), 'Library backup panel')
  button('Export backup…', backup).click()
  await until(() => backup.innerText.includes('Library backup saved.'), 'backup native save and completion')
  button('Import backup…', backup).click()
  await until(() => backup.innerText.includes('Imported 1 book records'), 'backup native open and restore')
  const started = performance.now()
  await until(async () => {
    const current = await fetch(`/api/books/${id}`, { cache: 'no-store' })
    if (current.status === 404) return false
    if (!current.ok) throw new Error(`Watched book lookup returned ${current.status}`)
    const [book, list] = await Promise.all([current.json(), get('/api/books?format=cbz')])
    return book.file.name === 'Renamed.epub' && book.title === 'Catalog smoke title' && list.total === 1
  }, 'automatic rename and add after the backup')
  const watchMs = Math.round(performance.now() - started)
  if (watchMs > 5000) throw new Error(`Watched changes took ${watchMs} ms`)
  navigate(`/books/${id}`)
  ;(await until(() => query('summary[aria-label="Book actions"]'), 'reopened book actions')).click()
  ;(await until(() => button('Hide from library…'), 'hide command')).click()
  const hide = await until(() => dialog('Hide book from library'), 'hide confirmation')
  if (!hide.innerText.includes('/test/catalog-books/Renamed.epub')) throw new Error('Hide omitted the source path')
  button('Hide book', hide).click()
  await until(async () => (await get('/api/books?format=epub')).total === 0, 'hidden book removed from Library')
  const opened = await fetch('/api/local/files', { method: 'POST',
    headers: { 'Content-Type': 'application/json', 'X-Monterrey-CSRF': '1' },
    body: JSON.stringify({ paths: ['/test/catalog-books/Renamed.epub'] }) })
  if (!opened.ok) throw new Error('Could not reopen the hidden source')
  navigate(`/books/${id}`)
  const actions = await until(() => query('summary[aria-label="Book actions"]'), 'restored book actions')
  if (!actions.parentElement.open) actions.click()
  ;(await until(() => button('Reveal in file manager'), 'reveal command')).click()
  await sleep(500)
  const error = query('article [role="alert"]')
  if (error) throw new Error(error.textContent)
  return `Installed catalog edited metadata, filtered it, saved and restored a ZIP through native dialogs, watched changes in ${watchMs} ms, and hid the book without deleting it.`
}

if (phase === 'guard') {
  const control = await fetch('/api/local/profile')
  if (control.status !== 200) throw new Error(`Local API control returned ${control.status}`)
  const unexpected = []
  for (const path of ['/api/local/dev-log', '/api/local/perf/sample']) {
    const response = await fetch(path, { method: 'POST', body: 'release-smoke' })
    if (response.status !== 404) unexpected.push(`${path} returned HTTP ${response.status}`)
  }
  if (unexpected.length) throw new Error(`Test routes must return 404. ${unexpected.join(', ')}`)
  return 'guard normal API 200, dev-log and perf endpoints 404'
}

const id = await until(bookID, `${kind} reader route`)
const details = () => fetch(`/api/books/${id}`).then(response => response.json())

const comicViewport = () => query('[aria-label="Comic pages"]')
async function comicSource(source, page) {
  await until(async () => {
    const book = bookID()
    if (!book || !visiblePage(page)) return false
    const response = await fetch(`/api/books/${book}/pages`)
    return response.ok && (await response.json()).comicSource === source
  }, `${source} at page ${page}`)
}

async function comicThumbnail(page) {
  const trigger = await until(() => button('Thumbnails'), 'comic thumbnail button')
  trigger.click()
  const panel = await until(() => dialog('Page thumbnails'), 'thumbnail grid')
  const entry = await until(() => button(`Page ${page}`, panel), `thumbnail for page ${page}`)
  entry.click()
  await until(() => !dialog('Page thumbnails') && document.activeElement === trigger, 'grid jump and focus return')
}

async function comicSetting(label, value) {
  const settings = query('button[aria-label="Reading settings"]')
  if (settings.getAttribute('aria-expanded') !== 'true') settings.click()
  const select = await until(() => [...document.querySelectorAll('#reading-settings select, dialog[open] select')]
    .find(control => control.labels?.[0]?.firstChild?.textContent.trim() === label), label)
  select.value = value
  select.dispatchEvent(new Event('change', { bubbles: true }))
}

if (phase === 'comic-series') {
  await comicSource('CB7', 1)
  button('Thumbnails').click()
  const grid = await until(() => dialog('Page thumbnails'), 'CB7 thumbnail grid')
  await until(() => [...grid.querySelectorAll('img')].some(image => image.naturalWidth > 0), 'decoded archive thumbnails')
  button('Page 2', grid).click()
  await comicSource('CB7', 2)
  const visit = async (direction, source, page, filename) => {
    const sibling = await until(() => button(`${direction} comic`), `${direction} comic button`)
    if (sibling.title !== filename) throw new Error(`Wrong sibling order: ${sibling.title}`)
    sibling.click()
    await comicSource(source, page)
  }
  await visit('Next', 'CBT', 1, 'Issue 10.cbt')
  await comicThumbnail(2)
  await comicSource('CBT', 2)
  await visit('Previous', 'CB7', 2, 'Issue 2.cb7')
  await visit('Next', 'CBT', 2, 'Issue 10.cbt')
  await visit('Next', 'Image folder', 1, 'Issue 20')
  await comicThumbnail(2)
  await comicSource('Image folder', 2)
  await visit('Next', 'CBR', 1, 'Issue 30.cbr')
  await comicSetting('Comic layout', 'spread')
  await comicSetting('Reading direction', 'rtl')
  await comicSetting('Page fit', 'height')
  await comicSetting('Page fit', 'width')
  await comicSetting('Page fit', 'original')
  await until(() => comicViewport().dataset.fit === 'original' && comicViewport().dataset.direction === 'rtl', 'comic fit and direction')
  const settings = query('button[aria-label="Reading settings"]')
  if (settings.getAttribute('aria-expanded') === 'true') {
    const close = button('Done', query('#reading-settings') ?? document) ?? dialog('Reading settings')?.querySelector('button[aria-label="Close dialog"]')
    close.click()
  }
  await comicThumbnail(3)
  await comicSource('CBR', 3)
  const currentPages = () => [...comicViewport().querySelectorAll('[data-comic-page]')].map(element => Number(element.dataset.comicPage))
  if (currentPages().join(',') !== '3' || Math.abs(byPage(3).getBoundingClientRect().width - 640) > 1)
    throw new Error('The wide CBR page did not appear alone at its original width')
  await comicThumbnail(4)
  await comicSource('CBR', 4)
  await until(() => currentPages().join(',') === '5,4', 'the two CBR portrait pages in RTL order')
  comicViewport().dispatchEvent(new KeyboardEvent('keydown', { key: '+', bubbles: true, cancelable: true }))
  await until(async () => {
    const response = await fetch(`/api/local/comics/${bookID()}/view`)
    const view = await response.json()
    return view?.layout === 'spread' && view.direction === 'rtl' && view.fit === 'original' && view.zoom > 1
  }, 'comic view to save in the desktop profile')
  return 'Installed CB7, CBT and image folder opened in natural sibling order and resumed. CBR split wide pages and paired portraits in RTL order.'
}

if (phase === 'comic-resume') {
  await comicSource('CBR', 4)
  await until(() => Number(comicViewport().dataset.zoom) > 1 && comicViewport().dataset.fit === 'original' &&
    comicViewport().dataset.layout === 'spread' && comicViewport().dataset.direction === 'rtl', 'comic view to survive quit')
  return 'Comic page, layout, direction, fit and zoom survived restart.'
}

if (phase === 'comic-image') {
  await comicSource('Image folder', 1)
  return 'Opening an image folder directly opened its first comic page.'
}

if (phase === 'comic-formats') {
  await comicSource('CBZ', 1)
  const avif = await until(() => byPage(1)?.querySelector('img')?.naturalWidth && byPage(1).querySelector('img'), 'large AVIF page')
  if (!avif.currentSrc.startsWith('blob:') || avif.naturalWidth >= 2000 || avif.naturalWidth * avif.naturalHeight > 4_000_000)
    throw new Error('The installed reader did not downscale the AVIF page')
  await comicThumbnail(2)
  await comicSource('CBZ', 2)
  const bmp = await until(() => byPage(2)?.querySelector('img')?.naturalWidth && byPage(2).querySelector('img'), 'large BMP page')
  if (bmp.naturalWidth >= 1600) throw new Error('The installed reader did not downscale the BMP page')
  await comicThumbnail(3)
  await until(() => byPage(3)?.textContent.includes('TIFF images are not supported'), 'unsupported TIFF page message')
  await comicThumbnail(4)
  await comicSource('CBZ', 4)
  return 'Installed reader downscaled AVIF and BMP, identified unsupported TIFF, and continued to the next page.'
}

function setText(input, value) {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(input, value)
  input.dispatchEvent(new Event('input', { bubbles: true }))
}

async function checkPdfCover() {
  const cover = await until(async () => (await details()).cover, 'generated PDF cover URLs')
  for (const [url, width] of [[cover.small, 260], [cover.medium, 480]]) {
    const image = new Image()
    image.src = url
    await image.decode()
    if (image.naturalWidth < 2 || image.naturalWidth > width || image.naturalHeight > 640) {
      throw new Error(`PDF cover exceeded its bounds. ${image.naturalWidth} × ${image.naturalHeight}`)
    }
    const sample = document.createElement('canvas').getContext('2d')
    sample.drawImage(image, 5, 5, 1, 1, 0, 0, 1, 1)
    const [red, green, blue] = sample.getImageData(0, 0, 1, 1).data
    if (red < 130 || green < 45 || red - green < 45 || green - blue < 18) {
      throw new Error('The cached cover does not show the field guide’s coloured first page')
    }
  }
}

async function openPdfContents() {
  const contents = await until(() => button('Contents'), 'PDF Contents button')
  contents.click()
  return until(() => dialog('Contents'), 'PDF Contents panel')
}

async function pdfSearch(term) {
  const viewport = query('[aria-label="PDF pages"]')
  viewport.focus()
  viewport.dispatchEvent(new KeyboardEvent('keydown', { key: 'f', ctrlKey: true, bubbles: true, cancelable: true }))
  const panel = await until(() => dialog('Search in book'), 'Ctrl+F PDF search')
  const input = panel.querySelector('input[type=search]')
  await until(() => document.activeElement === input, 'search focus')
  setText(input, term)
  return panel
}

async function checkPdfFeatures() {
  await checkPdfCover()
  const text = await until(() => [...byPage(1).querySelectorAll('[data-pdf-text] span')]
    .find(span => span.textContent === 'A Small Field Guide'), 'the selectable PDF title')
  const range = document.createRange()
  range.selectNodeContents(text)
  getSelection().removeAllRanges()
  getSelection().addRange(range)
  const style = getComputedStyle(text)
  const selectable = style.userSelect || style.webkitUserSelect
  if (getSelection().toString() !== 'A Small Field Guide' || selectable !== 'text' ||
    text.closest('[aria-hidden="true"]') || range.getBoundingClientRect().width < 1) {
    throw new Error(`PDF title selection: "${getSelection().toString()}", ${selectable}, ${range.getBoundingClientRect().width}px`)
  }
  getSelection().removeAllRanges()
  button('Page text').click()
  const transcript = await until(() => dialog('Page text')?.querySelector('[data-page-text] [dir] p')?.closest('[data-page-text]'), 'accessible PDF page text')
  if (!transcript.textContent.includes('Ada Fixture')) throw new Error('Page text did not expose the PDF body')
  dialog('Page text').querySelector('button[aria-label="Close dialog"]').click()
  await until(() => !dialog('Page text') && document.activeElement === button('Page text'), 'page text focus return')
  const contents = await openPdfContents()
  const expand = await until(() => contents.querySelector('button[aria-label="Expand Part One"]'), 'a parent outline section')
  expand.click()
  const chapter = await until(() => button('Chapter 1: Hedgerows · Page 3', contents), 'the nested outline')
  chapter.click()
  await until(() => !dialog('Contents') && visiblePage(3), 'the nested destination page')
  const find = await pdfSearch('Chapter 3: Stone Walls')
  const hit = await until(() => find.querySelector('mark')?.closest('button'), 'the PDF search match')
  hit.click()
  await until(() => visiblePage(9) && !dialog('Search in book') && byPage(9).querySelector('[data-pdf-match]') &&
    document.activeElement === query('[aria-label="PDF pages"]'), 'the PDF match, highlight and reader focus')
  await (async () => {
    const slider = query('[aria-label="Go to page"]')
    const focus = query('[aria-label="PDF pages"]')
    focus.dispatchEvent(new KeyboardEvent('keydown', { key: 'Home', bubbles: true, cancelable: true }))
    await until(() => Number(slider.value) === 1 && visiblePage(1), 'return to the cover after testing find')
  })()
}

if (phase === 'pdf-plain') {
  await until(() => visiblePage(1), 'plain PDF first page')
  const contents = await openPdfContents()
  const list = await until(() => contents.querySelector('[aria-label="PDF page list"]'), 'no-outline page list')
  if (list.querySelectorAll('li').length !== 3) throw new Error('Expected three numbered pages')
  button('Page 3', list).click()
  await until(() => visiblePage(3), 'plain PDF page 3')
  return 'PDF page list jumps in a document without an outline'
}
if (phase === 'pdf-scan') {
  await until(() => byPage(1)?.textContent.includes('No searchable text on this page.'), 'image-only page notice')
  const find = await pdfSearch('moss')
  await until(() => find.textContent.includes('This PDF has no searchable text.'), 'image-only find notice')
  find.querySelector('button[aria-label="Close dialog"]').click()
  return 'PDF scanned pages explain that no searchable text is available'
}
if (phase === 'pdf-locked' || phase === 'pdf-relock') {
  let prompt = await until(() => dialog('Unlock PDF'), 'PDF password prompt')
  const info = await details()
  if (!info.pdfLocked || info.cover) throw new Error('The locked PDF exposed metadata or a cover')
  if (phase === 'pdf-relock') {
    prompt.querySelector('button[aria-label="Close dialog"]').click()
    await until(() => button('Enter password'), 'cancelling the password prompt after restart')
    return 'PDF password was requested again after restart'
  }
  button('Cancel', prompt).click()
  const enter = await until(() => button('Enter password'), 'cancelling the password prompt')
  enter.click()
  prompt = await until(() => dialog('Unlock PDF'), 'reopening the password prompt')
  const submit = value => {
    setText(prompt.querySelector('input[type=password]'), value)
    prompt.querySelector('form').requestSubmit()
  }
  submit('not-the-password')
  prompt = await until(() => dialog('Unlock PDF')?.textContent.includes('Incorrect password') && dialog('Unlock PDF'),
    'incorrect password feedback')
  await until(() => document.activeElement === prompt.querySelector('input[type=password]'), 'password retry focus')
  submit('fixture')
  await until(() => !dialog('Unlock PDF') && byPage(1)?.querySelector('[data-pdf-canvas] canvas')?.width > 0, 'unlocked PDF to render')
  if ((await details()).cover) throw new Error('A decrypted page was persisted as a cover')
  return 'PDF password accepted after an incorrect attempt'
}
async function advance() {
  if (kind === 'epub') {
    const contents = await until(() => [...document.querySelectorAll('button')]
      .find(button => button.textContent.trim() === 'Contents'), 'EPUB contents button')
    contents.click()
    const chapter = await until(() => [...document.querySelectorAll('dialog[open] button')]
      .find(button => button.textContent.trim() === 'Chapter 2'), 'EPUB chapter two in Contents')
    chapter.click()
  } else {
    const next = await until(() => query('button[aria-label="Next page"]:enabled'), 'Next page button')
    next.click()
  }
}

async function openBookmarks() {
  const trigger = await until(() => query('button[aria-label="Bookmarks"]:enabled'), 'Bookmarks button')
  trigger.click()
  const pane = await until(() => query('[data-book-sidebar] [aria-label="Saved bookmarks"]'), 'Bookmarks tab')
  if (!pane.textContent.includes('don’t sync with the server')) throw new Error('Local bookmark scope is not shown')
  return pane
}

function selectWords(number, words) {
  const page = epubDocument(number)
  const para = page.querySelector('p')
  const start = para.firstChild.textContent.indexOf(words)
  if (start < 0) throw new Error(`Missing test passage ${words}`)
  const range = page.createRange()
  range.setStart(para.firstChild, start)
  range.setEnd(para.firstChild, start + words.length)
  page.getSelection().removeAllRanges()
  page.getSelection().addRange(range)
  para.dispatchEvent(new page.defaultView.PointerEvent('pointerup', { bubbles: true, isPrimary: true, pointerType: 'mouse' }))
}

async function lookupWords(number, words) {
  await clearSelection()
  selectWords(number, words)
  await until(() => epubDocument(number).getSelection().toString() === words, 'selected text for lookup')
  const lookup = await until(() => button('Look up'), 'EPUB lookup button')
  lookup.click()
}

async function clearSelection() {
  query('button[aria-label="Clear selection"]')?.click()
  await until(() => !button('Look up'), 'previous selection to clear')
}

async function lookupFromPassage(words) {
  const select = await until(() => button('Select passage'), 'keyboard passage picker')
  select.click()
  const picker = await until(() => dialog('Select passage'), 'keyboard passage dialog')
  const input = picker.querySelector('textarea')
  const start = input.value.indexOf(words)
  if (start < 0) throw new Error(`Missing keyboard passage ${words}`)
  input.setSelectionRange(start, start + words.length)
  input.dispatchEvent(new KeyboardEvent('keyup', { key: 'ArrowRight', bubbles: true }))
  const lookup = await until(() => button('Look up in Wiktionary', picker), 'keyboard lookup button')
  lookup.click()
  await until(() => !dialog('Select passage'), 'keyboard passage picker to close')
}

async function checkDesktopNotes() {
  const title = 'Look up in Wiktionary'
  await lookupWords(1, 'progress')
  const notice = await until(() => dialog(title)?.querySelector('strong')?.textContent === 'progress' && dialog(title), 'first lookup notice')
  if (!notice.textContent.includes('Only this text is sent') || document.activeElement !== button('Cancel', notice)) {
    throw new Error('The lookup notice must explain the transfer and focus Cancel')
  }
  button('Cancel', notice).click()
  await until(() => !dialog(title), 'lookup notice to dismiss')
  await lookupWords(1, 'generated fixture')
  const confirm = await until(() => dialog(title)?.querySelector('strong')?.textContent === 'generated fixture' && dialog(title), 'notice to reappear after cancellation')
  button('Open browser', confirm).click()
  await until(() => !dialog(title) && button('Look up'), 'lookup request to finish')
  await lookupWords(1, 'position')
  await until(() => !dialog(title) && button('Look up'), 'second lookup without a notice')

  await clearSelection()
  selectWords(1, 'generated fixture')
  const note = await until(() => button('Note'), 'selection Note button')
  note.click()
  const notes = await until(() => document.querySelector('[data-book-sidebar]'), 'Notes sidebar')
  const edit = await until(() => notes.querySelector('form[aria-label="New note"]'), 'new note editor')
  Object.getOwnPropertyDescriptor(HTMLTextAreaElement.prototype, 'value').set.call(edit.querySelector('textarea'), 'Exported café 🧭')
  edit.querySelector('textarea').dispatchEvent(new Event('input', { bubbles: true }))
  button('Save note', edit).click()
  await until(() => notes.querySelector('[aria-label="Saved notes"]')?.textContent.includes('Exported café 🧭'), 'the note to be displayed')
  const exportNotes = () => button('Export Markdown', notes)
  // The native chooser can pause page painting. Observe its real response
  // rather than requiring WebKit to paint the transient disabled button.
  const fetchNormally = window.fetch
  let cancelled = false
  window.fetch = async (path, options) => {
    const response = await fetchNormally(path, options)
    if (path === '/api/local/notes/export' && response.ok) {
      cancelled = (await response.clone().json()).saved === false
    }
    return response
  }
  exportNotes().click()
  await until(() => cancelled && exportNotes(), 'native Save cancellation')
  window.fetch = fetchNormally
  if (notes.querySelector('[role="alert"]') || notes.textContent.includes('Notes saved as Markdown.')) {
    throw new Error('Cancellation should be silent')
  }
  exportNotes().click()
  await until(() => notes.textContent.includes('Notes saved as Markdown.'), 'native Save confirmation')
  notes.querySelector('button[aria-label="Hide book sidebar"]').click()
  await until(() => !document.querySelector('[data-book-sidebar]'), 'Notes sidebar to close')
}

if (['open', 'portal', 'launcher'].includes(phase)) {
  await until(() => visiblePage(1), `${kind} first rendered page`)
  if (pdfFeatures === '1' && kind === 'pdf' && phase === 'open') await checkPdfFeatures()
  if (readerKeys === '1' && phase === 'open') await checkReaderKeys()
  if (desktopNotes === '1' && kind === 'epub' && phase === 'open') await checkDesktopNotes()
  if (bookmarks === '1' && phase === 'open') {
    const dialog = await openBookmarks()
    await until(() => dialog.textContent.includes('No bookmarks yet.'), 'an empty bookmark list')
    const add = await until(() => [...dialog.querySelectorAll('button:enabled')]
      .find(button => button.textContent.trim() === 'Add bookmark'), 'Add bookmark button')
    add.click()
    await until(() => dialog.querySelector('li button'), 'saved bookmark to be listed')
    query('[aria-label="Hide book sidebar"]').click()
    await until(() => !query('[data-book-sidebar]'), 'Bookmarks sidebar to close')
  }
  await advance()
}
await until(() => visiblePage(2), `${kind} second rendered page (${phase})`)
if (pdfFeatures === '1' && kind === 'pdf' && phase === 'resume') await checkPdfCover()
if (desktopNotes === '1' && kind === 'epub' && phase === 'resume') {
  await lookupFromPassage('pagination')
  if (dialog('Look up in Wiktionary')) throw new Error('Lookup acceptance did not survive restart')
}
if (bookmarks === '1' && phase === 'resume') {
  const saved = await openBookmarks()
  const jump = await until(() => saved.querySelector('li button:enabled'), 'bookmark to survive restart')
  jump.click()
  await until(() => visiblePage(1), 'bookmark to reopen the saved page')
  const list = await openBookmarks()
  const remove = await until(() => list.querySelector('button[aria-label^="Remove bookmark:"]:enabled'), 'Remove bookmark button')
  remove.click()
  await until(() => list.textContent.includes('No bookmarks yet.'), 'bookmark to be removed')
  query('[aria-label="Hide book sidebar"]').click()
  await until(() => !query('[data-book-sidebar]'), 'Bookmarks sidebar to close after removal')
  await advance()
  await until(() => visiblePage(2), 'reader to advance again after testing bookmarks')
}
await until(async () => {
  const response = await fetch(`/api/books/${id}/progress`)
  if (!response.ok) throw new Error(`Progress returned HTTP ${response.status}`)
  const { locator } = await response.json()
  return kind === 'epub' ? locator?.href.endsWith('ch2.xhtml') : locator?.locations?.position === 2
}, `${kind} second page saved in the local library`)
return `${kind} ${phase} ${id} page 2`
