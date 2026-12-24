// "The place never moves" (backlog B2.3), in the web reader (which is also the desktop's reader):
//   an EPUB opened mid-chapter goes through 20 rounds of turning the window to portrait, back to
//   landscape, and opening and closing the sidebar, and ends on the passage it started on; a PDF, a
//   comic and a fixed-layout EPUB end on the page they started on. The saved place is not rewritten
//   along the way. Turning through a chapter of vertical text shows every line of it.
// Requires a disposable server whose library is make_fixtures.py's; tools/with-test-server.sh starts one:
//   tools/with-test-server.sh <server binary> node web/e2e/place-holds.mjs [rounds]
// BROWSER=firefox|webkit picks another engine.
import assert from 'node:assert/strict'
import { chromium, firefox, webkit } from 'playwright-core'

const base = process.env.MONTERREY_TEST_SERVER ?? 'http://127.0.0.1:18084'
const username = process.env.MONTERREY_TEST_USER ?? 'ada'
const password = process.env.MONTERREY_TEST_PASSWORD ?? 'a disposable password'
const rounds = Number(process.argv[2] ?? 20)
const landscape = { width: 1180, height: 820 }
const portrait = { width: 820, height: 1180 }
const engine = process.env.BROWSER ?? 'chromium'
const browser = await { chromium, firefox, webkit }[engine].launch(
  engine === 'chromium' && process.env.CHROME ? { executablePath: process.env.CHROME } : {})

const signIn = await browser.newContext()
const signedIn = await signIn.request.post(`${base}/api/auth/login`, { headers: { 'X-Monterrey-CSRF': '1' }, data: { username, password } })
assert.ok(signedIn.ok(), await signedIn.text())
const { items } = await (await signIn.request.get(`${base}/api/books?limit=200`)).json()
const storageState = await signIn.storageState()

/** Holds one book's place in a window of its own, so that the four can run at once. */
async function hold(kind, title, start) {
  const context = await browser.newContext({ storageState, viewport: landscape })
  const page = await context.newPage()
  const errors = []
  page.on('pageerror', (error) => errors.push(error.message))
  const settle = () => page.waitForTimeout(1200)
  const sidebarButton = page.getByRole('button', { name: 'Reading settings' })
  /** One round: portrait, landscape, the sidebar open, the sidebar closed. */
  const turns = [
    ['portrait', () => page.setViewportSize(portrait)],
    ['landscape', () => page.setViewportSize(landscape)],
    ['sidebar open', () => sidebarButton.click()],
    ['sidebar closed', async () => {
      if (await page.locator('dialog[open]').count()) await page.keyboard.press('Escape')
      else await sidebarButton.click()
    }],
  ]
  try {
    const book = items.find((book) => book.title === title)
    assert.ok(book, `${title} is not in the library`)
    const { check, end, at } = await start(page, book, settle)
    for (let round = 1; round <= rounds; round++) {
      for (const [name, turn] of turns) {
        await turn()
        await settle()
        await check(`round ${round}, ${name}`)
      }
    }
    await end?.()
    assert.deepEqual(errors, [])
    console.log(`ok   ${engine}, ${kind}: on ${at} after ${rounds} rounds`)
    return true
  } catch (error) {
    console.log(`FAIL ${engine}, ${kind}\n${error.stack}\n${errors.join('\n')}`)
    return false
  } finally {
    await context.close()
  }
}

/** Runs a function on the visible EPUB frame's document. */
const inFrame = (page, fn, arg) => page.evaluate(([source, arg]) => {
  const frame = [...document.querySelectorAll('iframe')].find((f) => f.style.visibility !== 'hidden' && f.contentDocument?.querySelector('p'))
  if (!frame) return null
  return new Function('doc', 'win', 'arg', `return (${source})(doc, win, arg)`)(frame.contentDocument, frame.contentWindow, arg)
}, [fn.toString(), arg])

/** Whether the start of a passage, found by the words before it too, is on the visible page. */
const isVisible = (page, { before, highlight }) => inFrame(page, (doc, win, { before, highlight }) => {
  const at = doc.body.textContent.indexOf(before + highlight)
  if (at < 0) return false
  let left = at + before.length
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    if (left >= n.data.length) {
      left -= n.data.length
      continue
    }
    const range = doc.createRange()
    range.setStart(n, left)
    range.setEnd(n, left + 1)
    const r = range.getClientRects()[0]
    return !!r && r.left >= 0 && r.right <= win.innerWidth && r.top >= 0 && r.bottom <= win.innerHeight
  }
  return false
}, { before, highlight })

const savedPosition = (page, id) => page.evaluate((book) => {
  const key = Object.keys(localStorage).find((name) => name.startsWith('monterrey.progress.') && name.endsWith('.' + book))
  return key ? JSON.parse(localStorage.getItem(key)) : null
}, id)

/** An EPUB, opened mid-chapter. No two of this book's sentences are alike, so its passage is found again. */
async function text(page, book, settle) {
  await page.goto(`${base}/read/${book.id}?chapter=OEBPS/one.xhtml`)
  await page.locator('input[aria-label="Go to page"]:enabled').waitFor()
  await settle()
  for (let i = 0; i < 2; i++) await page.keyboard.press('ArrowRight')
  await settle()
  const start = await savedPosition(page, book.id)
  const anchor = start?.locator?.text
  assert.ok(anchor?.highlight && await isVisible(page, anchor), 'the saved place marks the passage on the page')
  assert.ok(start.locator.locations.progression > 0, 'the book is open in the middle of the chapter')
  const words = `"${(anchor.before.slice(-12) + anchor.highlight).slice(0, 48)}…"`
  return {
    at: words,
    check: async (when) => assert.ok(await isVisible(page, anchor), `${when}: lost ${words}`),
    end: async () => assert.deepEqual((await savedPosition(page, book.id)).locator, start.locator, 'the saved place moved'),
  }
}

/** A book of fixed pages: the same page after `forward` turns. */
const pages = (forward) => async (page, book, settle) => {
  const label = async () => (await page.getByText(/Page \d+ of \d+/).first().textContent()).match(/Page \d+ of \d+/)[0]
  await page.goto(`${base}/read/${book.id}?restart=1`)
  await page.locator('input[aria-label="Go to page"]:enabled').waitFor()
  await settle()
  for (let i = 0; i < forward; i++) {
    await page.keyboard.press('ArrowRight')
    await page.waitForTimeout(300)
  }
  await settle()
  const start = await label()
  assert.notEqual(start.match(/\d+/)[0], '1', 'turned past the first page')
  return { at: start, check: async (when) => assert.equal(await label(), start, when) }
}

/** Turning on through a chapter of vertical text shows all of it before the next one. */
async function wholeChapter(title) {
  const context = await browser.newContext({ storageState, viewport: landscape })
  const page = await context.newPage()
  try {
    const book = items.find((book) => book.title === title)
    assert.ok(book, `${title} is not in the library`)
    await page.goto(`${base}/read/${book.id}?restart=1`)
    await page.locator('input[aria-label="Go to page"]:enabled').waitFor()
    await page.waitForTimeout(1200)
    /** The chapter on the screen, and how many of its lines are in view. */
    const look = async () => {
      for (const frame of page.frames().slice(1)) {
        const found = await frame.evaluate(() => frameElement.style.visibility !== 'hidden' && {
          chapter: document.baseURI,
          // Each line of each paragraph, by its place from the chapter's start.
          ...(() => {
            const lines = [...document.querySelectorAll('p')].flatMap((p) => {
              const range = document.createRange()
              range.selectNodeContents(p)
              return [...range.getClientRects()].filter((box) => box.width > 12) // not the small readings beside words
            })
            return { all: lines.length, seen: lines.flatMap((box, i) => box.left >= -1 && box.right <= innerWidth + 1 ? [i] : []) }
          })(),
        })
        if (found) return found
      }
    }
    const first = await look()
    const seen = new Set(first.seen)
    assert.ok(seen.size < first.all, 'the chapter is longer than the screen')
    for (let turn = 0; turn < 20; turn++) {
      await page.keyboard.press('ArrowLeft')
      await page.waitForTimeout(600)
      const now = await look()
      if (now.chapter !== first.chapter) break
      for (const i of now.seen) seen.add(i)
    }
    assert.equal(seen.size, first.all, `saw ${seen.size} of ${first.all} lines`)
    assert.notEqual((await look()).chapter, first.chapter, 'the next chapter follows')
    console.log(`ok   ${engine}, vertical text: every line is shown`)
    return true
  } catch (error) {
    console.error(`FAIL ${engine}, vertical text: ${error.message}`)
    return false
  } finally {
    await context.close()
  }
}

const results = await Promise.all([
  wholeChapter('縦書きの見本'),
  hold('EPUB', 'Printed Pages', text),
  hold('PDF', 'A Small Field Guide', pages(5)),
  hold('comic', 'Sample Series #1: The First One', pages(3)),
  hold('fixed-layout EPUB', 'A Fox in the Grass', pages(3)),
])
await browser.close()
process.exit(results.every(Boolean) ? 0 : 1)
