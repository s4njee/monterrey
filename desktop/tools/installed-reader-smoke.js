// Runs inside a packaged reader. The Linux runner sends the physical keys.
;(async () => {
  const mode = globalThis.installedReaderMode
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (value, message) => { if (!value) throw new Error(message) }
  const byText = (text, root = document) => [...root.querySelectorAll('button')].find(b => b.textContent.trim() === text)
  const byLabel = name => document.querySelector(`button[aria-label="${name}"]`)
  const dialog = title => [...document.querySelectorAll('dialog[open]')].find(d => d.querySelector('h2')?.textContent === title)
  const pageSlider = () => document.querySelector('[aria-label="Go to page"]')
  const pageNumber = () => Number(pageSlider()?.value)
  const readerRoute = () => /^\/read\/([a-z0-9_-]+)$/.exec(location.pathname)?.[1]
  const image = index => document.querySelector(`[data-comic-page="${index}"] img`)
  const chapter = title => [...document.querySelectorAll('iframe')]
    .filter(frame => frame.getAttribute('aria-hidden') !== 'true')
    .map(frame => frame.contentDocument).find(doc => doc?.readyState === 'complete' && doc.querySelector('h1')?.textContent === title)
  const chapterTwo = () => chapter('Chapter 2')
  const passage = 'This is a generated fixture paragraph'
  const note = 'A note from the installed reader'
  const notesPath = () => '/api/local/books/' + readerRoute() + '/notes'
  const quotesPath = () => '/api/local/books/' + readerRoute() + '/quotes'
  const sidebar = () => document.querySelector('[data-book-sidebar]')
  const editNote = () => sidebar()?.querySelector('form[aria-label="New note"]')
  let book

  async function until(check, problem) {
    for (let i = 0; i < 160; i++) {
      const value = await check()
      if (value) return value
      await sleep(90)
    }
    throw new Error(`${problem}. Reader text: ${document.body?.innerText.slice(0, 430)}`)
  }

  async function json(path) {
    const response = await fetch(path)
    assert(response.ok, `${path} returned ${response.status}`)
    return response.json()
  }

  const hrefAt = async suffix => (await json(`${book}/progress`)).locator?.href.endsWith(suffix)
  const decorator = doc => doc?.defaultView.CSS?.highlights?.size ||
    [...doc?.body.children ?? []].some(element => element.shadowRoot?.querySelector('[data-highlight-id]'))

  function setValue(element, value) {
    const klass = element instanceof HTMLTextAreaElement ? HTMLTextAreaElement : HTMLInputElement
    Object.getOwnPropertyDescriptor(klass.prototype, 'value').set.call(element, value)
    element.dispatchEvent(new Event('input', { bubbles: true }))
  }

  async function readyForKeys(label) {
    await log(`READER_KEYS ${label}`)
  }

  async function readEpub() {
    const first = await until(() => chapter('Chapter 1'), 'the first EPUB chapter did not load')
    const contents = byText('Contents')
    assert(contents, 'the EPUB Contents control is missing')
    contents.focus()
    await readyForKeys('contents')
    await until(() => dialog('Contents'), 'T did not open Contents')
    await readyForKeys('dismiss')
    await until(() => !dialog('Contents') && document.activeElement === contents, 'Escape did not return focus to Contents')
    await readyForKeys('chapter')
    await until(() => chapterTwo() && !dialog('Contents'), 'keyboard selection did not open chapter two')
    await until(() => hrefAt('ch2.xhtml'), 'chapter navigation did not save the new chapter')

    await readyForKeys('passage')
    const excerpt = await until(() => dialog('Select passage')?.querySelector('textarea'), 'S did not open passage selection')
    await until(() => excerpt.value.slice(excerpt.selectionStart, excerpt.selectionEnd).trim() === 'Chapter 2',
      'Shift+End did not select EPUB text from the keyboard')
    await readyForKeys('close-passage')
    await until(() => !dialog('Select passage') && document.activeElement === contents, 'passage selection did not return focus')

    const measure = () => {
      const doc = chapterTwo()
      const text = doc?.querySelector('p')?.firstChild
      if (!text?.length) return 0
      const word = doc.createRange()
      word.setStart(text, 0)
      word.setEnd(text, 4)
      return word.getBoundingClientRect().width
    }
    byLabel('Reading settings').focus()
    await readyForKeys('settings')
    await until(() => byLabel('Larger text'), 'A did not open Reading settings')
    const before = await until(measure, 'the original text could not be measured')
    const bodyZoom = () => {
      const doc = chapterTwo()
      return doc ? Number(doc.defaultView.getComputedStyle(doc.body).zoom) || 1 : 0
    }
    const beforeZoom = bodyZoom()
    byLabel('Larger text').click()
    await until(() => bodyZoom() > beforeZoom || measure() > before + 0.25,
      'enlarging text did not change the rendered type')
    await readyForKeys('close-settings')
    await until(() => byLabel('Reading settings').getAttribute('aria-expanded') === 'false' &&
      document.activeElement === byLabel('Reading settings'), 'settings did not restore focus on close')

    function selectPassage() {
      const doc = chapterTwo()
      const p = doc.querySelector('p')
      const range = doc.createRange()
      range.setStart(p.firstChild, 0)
      range.setEnd(p.firstChild, passage.length)
      const selection = doc.getSelection()
      selection.removeAllRanges()
      selection.addRange(range)
      p.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, isPrimary: true, pointerType: 'mouse' }))
    }
    selectPassage()
    const highlight = await until(() => byText('Quote'), 'the EPUB selection could not be highlighted')
    highlight.click()
    await until(async () => (await json(quotesPath())).some(item => item.text === passage), 'the highlight was not stored')
    await until(() => decorator(chapterTwo()), 'the saved highlight was not rendered')

    selectPassage()
    ;(await until(() => byText('Note'), 'the selection did not offer a note')).click()
    const edit = await until(editNote, 'the note editor did not open')
    setValue(edit.querySelector('textarea'), note)
    byText('Save note', edit).click()
    await until(async () => (await json(notesPath())).some(item => item.body === note), 'the new note was not saved')
    byLabel('Hide book sidebar')?.click()
    await readyForKeys('notes-already-closed')

    await readyForKeys('search')
    const search = await until(() => dialog('Search in book'), 'Ctrl+F did not open in-book search')
    const input = search.querySelector('input[type=search]')
    await until(() => input === document.activeElement, 'search input did not receive focus')
    await readyForKeys('search-terms')
    await until(() => search.querySelector('mark')?.closest('button'), 'search did not find chapter three')
    await readyForKeys('search-match')
    await until(() => chapter('Chapter 3') && !dialog('Search in book'), 'opening a search match did not navigate')
    await until(() => hrefAt('ch3.xhtml'), 'search reached the wrong chapter')
    assert(first.body !== null, 'original EPUB document did not render')
  }

  async function resumeEpub() {
    await until(() => chapter('Chapter 3'), 'the search position did not resume after quit')
    if (!sidebar()) byText('Sidebar').click()
    ;(await until(() => byText('Notes', sidebar() ?? document), 'restored Notes tab not available')).click()
    const notes = await until(() => sidebar()?.querySelector('[aria-label="Saved notes"]'), 'restored notes could not open')
    assert(notes.innerText.includes(note) && notes.innerText.includes(passage), 'the highlight and note did not survive restart')
    notes.querySelector('button[title="Go to note"]').click()
    await until(chapterTwo, 'the restored note did not jump to its passage')
    await until(() => hrefAt('ch2.xhtml'), 'the restored note opened the wrong chapter')
    await until(() => decorator(chapterTwo()), 'the restored highlight was not drawn')
  }

  async function chooseLayout(value) {
    byLabel('Reading settings').click()
    const select = await until(() => [...document.querySelectorAll('label')].find(l => l.firstChild?.textContent.trim() === 'Comic layout')
      ?.querySelector('select'), 'comic layout control was missing')
    select.value = value
    select.dispatchEvent(new Event('change', { bubbles: true }))
    if (dialog('Reading settings')) byLabel('Close dialog').click()
    else byText('Done').click()
  }

  async function readComic() {
    const info = await json(book)
    const manifest = await json(`${book}/pages`)
    const expected = ['2.png', '10.jpg', '11.jpeg', '12.gif', '13.webp', '14.avif', '15.bmp']
    const types = ['png', 'jpeg', 'jpeg', 'gif', 'webp', 'avif', 'bmp']
    assert(info.title === 'Image Formats' && info.readingDirection === 'rtl', 'ComicInfo title or direction was lost')
    assert(manifest.pages.map(p => p.href).join() === expected.map(name => `Story/Pages/${name}`).join(), 'nested natural page order is wrong')
    for (const [i, kind] of types.entries()) {
      const original = await fetch(manifest.pages[i].url)
      assert(original.ok && original.headers.get('content-type') === `image/${kind}`, `the original ${kind} page was not correctly served`)
      await original.arrayBuffer()
    }

    const cover = new Image()
    cover.src = info.cover.medium
    await cover.decode()
    const canvas = document.createElement('canvas')
    canvas.width = cover.naturalWidth
    canvas.height = cover.naturalHeight
    const paint = canvas.getContext('2d')
    paint.drawImage(cover, 0, 0)
    const [red, green, blue] = paint.getImageData(canvas.width - 2, canvas.height - 2, 1, 1).data
    assert(red > 200 && green > 70 && blue < 80, 'the cover did not use the explicit orange ComicInfo page')

    await chooseLayout('spread')
    await readyForKeys('rtl-next')
    await until(() => document.querySelector('[data-paired="true"]') && image(2)?.naturalWidth && image(3)?.naturalWidth,
      'left arrow did not turn to an RTL spread')
    assert(image(2).getBoundingClientRect().left > image(3).getBoundingClientRect().left, 'the spread was not ordered right-to-left')
    await chooseLayout('scroll')
    const viewport = await until(() => document.querySelector('[data-layout="scroll"][data-zoom]'), 'vertical layout did not open')
    assert(viewport.scrollHeight > viewport.clientHeight, 'the vertical layout was not scrollable')
    for (const [i, kind] of types.entries()) {
      const next = await until(() => document.querySelector(`[data-comic-page="${i + 1}"]`),
        `page ${i + 1} was not mounted in vertical mode`)
      next.scrollIntoView({ block: 'center' })
      await until(() => image(i + 1)?.naturalWidth === 96 && image(i + 1)?.naturalHeight === 176,
        `${kind} did not decode in the packaged WebKit reader`)
    }
    await until(() => viewport.scrollTop > 0 && pageNumber() === expected.length, 'vertical scroll did not move the page indicator')
  }

  async function readRar(cold) {
    if (cold) {
      const first = await until(() => image(1)?.naturalWidth === 48, 'cold solid RAR first page did not render')
      assert(first, 'RAR first page missing')
      await readyForKeys('rar-next')
      await until(() => pageNumber() === 2 && image(2)?.naturalWidth === 96, 'cold solid RAR did not render page two')
      await until(() => hrefAt('10.png'), 'solid RAR position did not save')
    } else {
      await until(() => pageNumber() === 2 && image(2)?.naturalWidth === 96, 'warm solid RAR did not resume cached page two')
      assert((await json(`${book}/progress`)).locator?.href.endsWith('10.png'), 'the warm locator did not match the displayed page')
    }
  }

  try {
    const id = await until(readerRoute, 'no file was opened in the packaged reader')
    book = `/api/books/${id}`
    await until(() => pageSlider() && !pageSlider().disabled, 'the reader did not become ready')
    if (mode === 'epub') await readEpub()
    else if (mode === 'epub-resume') await resumeEpub()
    else if (mode === 'cbz') await readComic()
    else if (mode === 'cbr-cold' || mode === 'cbr-warm') await readRar(mode === 'cbr-cold')
    else throw new Error('unknown installed reader mode')
    await log(`INSTALLED_READER_OK ${mode}`)
  } catch (error) {
    await log(`INSTALLED_READER_FAIL ${mode} ${error.message || error}`)
  } finally {
    void fetch('/api/local/perf/quit', { method: 'POST' }).catch(() => {})
  }
})()
