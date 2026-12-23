// Async function body executed by the test-only WebKit snapshot driver.
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
const assert = (value, message) => { if (!value) throw new Error(message) }
async function until(check, failure) {
  for (let i = 0; i < 180; i++) {
    const result = check()
    if (result) return result
    await sleep(75)
  }
  throw new Error(failure)
}

async function json(path, init) {
  const response = await fetch(path, init)
  assert(response.ok, `${path} returned ${response.status}`)
  return response.json()
}

if (surface === 'web' && !location.pathname.startsWith('/read/')) {
  await json('/api/auth/login', { method: 'POST', headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ username: 'fidelity-smoke', password, client: 'web' }) })
  const { items } = await json('/api/books')
  const book = items.find(({ title }) => title === (scenario === 'fixed' ? 'A Fixed Layout Fixture' : 'EPUB 3 Fidelity'))
  assert(book, 'Test publication was not found on the isolated server')
  setTimeout(() => location.replace('/read/' + book.id + '?restart=1'), 25)
  return 'boot'
}

const button = (text) => [...document.querySelectorAll('button:enabled')].find((el) => el.textContent.trim() === text)
function pageWith(selector) {
  return [...document.querySelectorAll('main iframe')].filter((frame) => frame.style.visibility !== 'hidden' &&
    frame.getAttribute('aria-hidden') !== 'true').map((frame) => frame.contentDocument)
    .find((doc) => doc?.querySelector(selector))
}
function bounds(el) { return el.getBoundingClientRect() }
function style(el) { return el.ownerDocument.defaultView.getComputedStyle(el) }
function dimensions(el) { return [Math.round(bounds(el).width), Math.round(bounds(el).height)] }
async function decodeArtwork(image) {
  try { await image.decode() }
  catch {
    const doc = image.ownerDocument
    const policy = [...doc.querySelectorAll('meta[http-equiv="Content-Security-Policy"]')].map((el) => el.content)
    const status = await fetch(image.src).then((response) => response.status, (error) => error.message)
    throw new Error('Image did not decode: ' + JSON.stringify({ src: image.src, base: doc.baseURI, status, policy }))
  }
}
function visible(el) {
  const box = bounds(el)
  const win = el.ownerDocument.defaultView
  return box.width > 0 && box.height > 0 && box.left >= 0 && box.right <= win.innerWidth &&
    box.top >= 0 && box.bottom <= win.innerHeight
}
async function settle(doc) {
  await doc.fonts.ready
  await new Promise((resolve) => requestAnimationFrame(() => requestAnimationFrame(resolve)))
  await sleep(140)
}

let data
if (scenario === 'fixed') {
  const doc = await until(() => pageWith('img[alt="P1"]'), 'Fixed cover did not render')
  const image = doc.querySelector('img')
  await decodeArtwork(image)
  await settle(doc)
  assert(image.naturalWidth === 1200 && image.naturalHeight === 1600, 'Fixed artwork resolution changed')
  const caption = doc.querySelector('p')
  const artwork = bounds(image)
  const text = bounds(caption)
  assert(artwork.width === 600 && artwork.height === 800 && text.left - artwork.left === 40 &&
    artwork.bottom - text.bottom === 40 && caption.textContent === 'The cover' && style(image).filter === 'none',
  'Fixed cover composition or artwork changed')
  data = { artwork: dimensions(image), source: [image.naturalWidth, image.naturalHeight], caption: dimensions(caption) }
} else {
  const doc = await until(() => pageWith('#composition'), 'Mixed composition did not render')
  if (scenario === 'vertical') {
    ;(await until(() => button('Contents'), 'Contents was unavailable')).click()
    ;(await until(() => button('Vertical Japanese'), 'Vertical chapter was unavailable')).click()
    const vertical = await until(() => pageWith('#vertical-ruby'), 'Vertical chapter did not open')
    await settle(vertical)
    const prose = vertical.querySelector('#vertical-prose')
    const ruby = vertical.querySelector('#vertical-ruby')
    const annotation = ruby.querySelector('rt')
    assert(style(prose).writingMode === 'vertical-rl' && style(heading(vertical)).writingMode === 'vertical-rl' &&
      style(annotation).display === 'ruby-text' && annotation.textContent === 'とうきょう' && visible(annotation) &&
      bounds(prose).height > bounds(prose).width,
    'Vertical writing or Japanese ruby was lost')
    data = { mode: style(prose).writingMode, prose: dimensions(prose), ruby: dimensions(annotation) }
  } else if (scenario === 'footnote') {
    await until(() => document.querySelector('input[aria-label="Go to page"]:enabled'), 'Navigator was not ready for the footnote')
    await settle(doc)
    const link = doc.querySelector('#note-reference a')
    assert(link.getAttribute('href')?.endsWith('notes.xhtml#local-note'), 'Authored footnote destination was removed')
    link.click()
    // A note opens over the page (B4.1); the book's own page of notes is a step further.
    ;(await until(() => button('Go to note'), 'The footnote did not open over the page')).click()
    const note = await until(() => {
      const chapter = pageWith('#footnote-text')
      const text = chapter?.querySelector('#footnote-text')
      return text && visible(text) && chapter
    }, 'Following the note link did not reach the footnote')
    await settle(note)
    const text = note.querySelector('#footnote-text')
    assert(text.textContent === 'The footnote belongs to this book.', 'Footnote content was lost')
    data = { fragment: text.parentElement.id, text: text.textContent }
  } else {
    const image = doc.querySelector('#external-svg')
    await decodeArtwork(image)
    await settle(doc)
    const fraction = doc.querySelector('#fraction')
    const numerator = doc.querySelector('#numerator')
    const denominator = doc.querySelector('#denominator')
    const svg = doc.querySelector('#graphics svg')
    const use = svg.querySelector('use')
    const arabic = doc.querySelector('#arabic')
    const sequence = arabic.querySelector('#first-arabic')
    const digits = arabic.querySelector('#arabic-number')
    assert(fraction.namespaceURI === 'http://www.w3.org/1998/Math/MathML' && visible(fraction) &&
      bounds(numerator).bottom <= bounds(denominator).top && bounds(fraction).height > bounds(numerator).height,
    'MathML did not lay out a stacked fraction')
    const svgStatus = { inline: visible(svg), useWidth: use.getBBox().width, linked: visible(image),
      natural: [image.naturalWidth, image.naturalHeight] }
    assert(svg.namespaceURI === 'http://www.w3.org/2000/svg' && svgStatus.inline && svgStatus.useWidth === 54 &&
      svgStatus.linked && Math.abs(image.naturalWidth / image.naturalHeight - 144 / 84) < 0.03,
      'Inline SVG reference or external SVG illustration was not rendered: ' + JSON.stringify(svgStatus))
    assert(style(arabic).direction === 'rtl' && style(digits).direction === 'ltr' &&
      visible(sequence) && bounds(sequence).left > bounds(digits).left,
    'Arabic or embedded left-to-right digits were reordered')
    assert(visible(heading(doc)) && style(doc.querySelector('em')).fontStyle === 'italic', 'Heading or emphasis styling was lost')
    data = { fraction: dimensions(fraction), inlineSvg: dimensions(svg), externalSvg: dimensions(image),
      rtl: style(arabic).direction, inlineDirection: style(digits).direction, arabic: dimensions(sequence) }
  }
}

function heading(doc) { return doc.querySelector('h1') }
return JSON.stringify({ surface, scenario, engine, ...data })
