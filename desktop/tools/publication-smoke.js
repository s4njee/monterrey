// Run only in the packaged WebKitGTK smoke build with the synthetic scripted EPUB.
;(async () => {
  const sleep = ms => new Promise(resolve => setTimeout(resolve, ms))
  const assert = (value, message) => { if (!value) throw new Error(message) }
  const log = body => fetch('/api/local/dev-log', { method: 'POST', body })
  const violations = []
  window.addEventListener('securitypolicyviolation', event => {
    violations.push(`${event.effectiveDirective}: ${event.blockedURI}`)
  })
  window.addEventListener('error', event => { if (event.message) violations.push(event.message) })

  try {
    let chapter
    for (let attempt = 0; attempt < 150; attempt++) {
      chapter = [...document.querySelectorAll('iframe')]
        .map(frame => frame.contentDocument)
        .find(doc => doc?.readyState === 'complete' && doc.getElementById('label'))
      if (chapter) break
      await sleep(100)
    }
    assert(chapter, `publication frame did not load (${[...document.querySelectorAll('iframe')].map(frame => frame.getAttribute('sandbox'))}): ${document.body?.innerText.slice(0, 300)}`)
    chapter.addEventListener('securitypolicyviolation', event => {
      violations.push(`frame ${event.effectiveDirective}: ${event.blockedURI}`)
    })

    const bookPath = `/api/books/${location.pathname.split('/').at(-1)}`
    const root = `${bookPath}/pub/`
    const shellResponse = await fetch(location.pathname)
    const resourceResponse = await fetch(`${root}OEBPS/chapter.xhtml`)
    assert(shellResponse.headers.get('Content-Security-Policy')?.includes('frame-src blob:'), 'shell policy missing')
    assert(resourceResponse.headers.get('Content-Security-Policy')?.includes('frame-ancestors'), 'resource policy missing')
    assert(resourceResponse.headers.get('X-Content-Type-Options') === 'nosniff', 'resource MIME protection missing')

    const policy = chapter.querySelector('meta[http-equiv="Content-Security-Policy"][data-monterrey]')?.getAttribute('content')
    const book = `${location.protocol}//${location.host}${root}`
    assert(policy?.includes("default-src 'none'"), 'frame default policy is not restrictive')
    assert(policy?.includes(`img-src ${book} data:`), 'frame image policy is not scoped to the book')
    assert(policy?.includes("connect-src 'none'"), 'frame connection policy is missing')
    assert(chapter.getElementById('label')?.textContent === 'Fixture text', 'publication script ran')
    assert(!chapter.querySelector('script[src="label.js"]'), 'publication script was retained')

    const local = chapter.getElementById('local')
    await local.decode()
    assert(local.naturalWidth === 48, 'local EPUB image failed')
    const sheet = [...chapter.styleSheets].find(candidate => candidate.href === `${book}OEBPS/chapter.css`)
    assert(sheet?.cssRules[0]?.style.borderLeftWidth === '3px', 'local EPUB CSS failed')
    const loaded = await chapter.fonts.load('16px Literata')
    assert(loaded.length && loaded.every(font => font.status === 'loaded'), 'bundled reader font did not load')

    const remote = chapter.getElementById('remote')
    assert(remote.complete && remote.naturalWidth === 0, 'remote EPUB image was not blocked')
    assert(!chapter.getElementById('external-link')?.hasAttribute('href'), 'external link retained navigation')
    assert(chapter.getElementById('internal-link')?.getAttribute('href') === '#label', 'internal link lost navigation')

    const { items } = await (await fetch('/api/books')).json()
    const other = items.find(item => item.title === 'An EPUB 3 Fixture')
    assert(other, 'the second synthetic publication was not imported')
    const blocked = []
    chapter.addEventListener('securitypolicyviolation', event => {
      if (event.effectiveDirective === 'img-src' && event.originalPolicy === policy) blocked.push(event.blockedURI)
    })
    // Add ordinary image elements from the trusted smoke harness and wait for
    // WebKit's policy decisions, independent of the offline network setup.
    const origin = `${location.protocol}//${location.host}`
    const outside = [
      `${origin}/api/info`,
      `${origin}/api/books/${other.id}/pub/OEBPS/ch1.xhtml`,
      'https://reader-fixture.invalid/pixel.png?check=1',
    ]
    for (const [index, url] of outside.entries()) {
      const image = chapter.createElementNS('http://www.w3.org/1999/xhtml', 'img')
      image.setAttribute('src', url)
      chapter.body.appendChild(image)
      for (let attempt = 0; attempt < 15 && blocked.length <= index; attempt++) await sleep(100)
      assert(blocked.length === index + 1, `WebKit did not report the publication policy blocking ${url}`)
    }
    // WebKit can refuse file: before dispatching a CSP event. The runner places
    // a valid, readable PNG at this exact path so decode failure tests that boundary.
    const localFile = chapter.createElementNS('http://www.w3.org/1999/xhtml', 'img')
    localFile.setAttribute('src', 'file:///fixtures/probe.png')
    chapter.body.appendChild(localFile)
    assert(await localFile.decode().then(() => false, () => true), 'a local file loaded inside the publication')

    const label = chapter.getElementById('label')
    const range = chapter.createRange()
    range.selectNodeContents(label)
    const selection = chapter.getSelection()
    selection.removeAllRanges()
    selection.addRange(range)
    label.dispatchEvent(new PointerEvent('pointerup', { bubbles: true, isPrimary: true, pointerType: 'mouse' }))
    const highlightButton = () => [...document.querySelectorAll('button')].find(button => button.textContent === 'Highlight')
    for (let attempt = 0; attempt < 40 && !highlightButton(); attempt++) await sleep(100)
    const button = highlightButton()
    assert(button, 'the navigator did not report a text selection')
    button.click()
    const decorated = () => chapter.defaultView.CSS?.highlights?.size > 0 ||
      [...chapter.body.children].some(element => element.shadowRoot?.querySelector('[data-highlight-id]'))
    for (let attempt = 0; attempt < 60 && !decorated(); attempt++) await sleep(100)
    assert(decorated(), 'the navigator did not render the saved highlight')
    const highlights = await (await fetch(`${bookPath}/highlights`)).json()
    assert(highlights.some(item => item.value.locator.text.highlight === 'Fixture text'), 'the highlight was not saved')
    await log('PUBLICATION_SMOKE_OK')
  } catch (error) {
    await log(`PUBLICATION_SMOKE_ERROR ${error.message}\n${violations.join('\n')}`)
  } finally {
    await fetch('/api/local/perf/quit', { method: 'POST' })
  }
})()
