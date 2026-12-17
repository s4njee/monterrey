// backlog-v1.md L7.3, "The place never moves", in the web reader (which is also
// the desktop's reader), against a disposable server with the sample library:
//   an EPUB opened mid-chapter goes through 20 rounds of turning the window to
//   portrait, back to landscape, and opening and closing the sidebar, and ends
//   on the passage it started on; a PDF, a comic and a fixed-layout EPUB end on
//   the page they started on. The saved place is not rewritten along the way.
//
//   node e2e/place-holds.mjs http://localhost:18090 [rounds]
import assert from 'node:assert/strict'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://localhost:18090'
const rounds = Number(process.argv[3] ?? 20)
const password = 'place holds password'
const landscape = { width: 1180, height: 820 }
const portrait = { width: 820, height: 1180 }
const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
const ctx = await browser.newContext({ viewport: landscape })
const page = await ctx.newPage()
const errors = []
page.on('pageerror', (e) => errors.push(e.message))
const ok = (msg) => console.log('ok  ', msg)

let res = await ctx.request.post(base + '/api/setup', { data: { username: 'ada', password, client: 'web' } })
if (res.status() === 409) res = await ctx.request.post(base + '/api/auth/login', { data: { username: 'ada', password, client: 'web' } })
assert.ok(res.ok(), await res.text())
const find = async (q) => (await (await ctx.request.get(base + '/api/books?q=' + encodeURIComponent(q))).json()).items[0]

const settle = () => page.waitForTimeout(1200)
const sidebarButton = () => page.getByRole('button', { name: 'Reading settings' })
/** One round: portrait, landscape, the sidebar open, the sidebar closed. */
const turns = [
  ['portrait', () => page.setViewportSize(portrait)],
  ['landscape', () => page.setViewportSize(landscape)],
  ['sidebar open', () => sidebarButton().click()],
  ['sidebar closed', async () => {
    if (await page.locator('dialog[open]').count()) await page.keyboard.press('Escape')
    else await sidebarButton().click()
  }],
]

/** The visible EPUB frame's document. */
const inFrame = (fn, arg) => page.evaluate(([source, arg]) => {
  const frame = [...document.querySelectorAll('iframe')].find((f) => f.style.visibility !== 'hidden' && f.contentDocument?.querySelector('p'))
  if (!frame) return null
  return new Function('doc', 'win', 'arg', `return (${source})(doc, win, arg)`)(frame.contentDocument, frame.contentWindow, arg)
}, [fn.toString(), arg])

/** Whether the start of a passage is on the visible page. */
const isVisible = (snippet) => inFrame((doc, win, snippet) => {
  const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
  for (let n = walker.nextNode(); n; n = walker.nextNode()) {
    const at = n.textContent.indexOf(snippet)
    if (at < 0) continue
    const range = doc.createRange()
    range.setStart(n, at)
    range.setEnd(n, at + 1)
    const r = range.getClientRects()[0]
    return !!r && r.left >= 0 && r.right <= win.innerWidth && r.top >= 0 && r.bottom <= win.innerHeight
  }
  return false
}, snippet)

const savedPosition = (id) => page.evaluate((book) => {
  const key = Object.keys(localStorage).find((name) => name.startsWith('monterrey.progress.') && name.endsWith('.' + book))
  return key ? JSON.parse(localStorage.getItem(key)) : null
}, id)

/** "Page 3 of 12" (or the reader's own words for it), as the page shows it. */
const pageLabel = async () => (await page.getByText(/Page \d+ of \d+/).first().textContent()).match(/Page \d+ of \d+/)[0]

// EPUB, mid-chapter.
{
  const book = await find('middlemarch')
  await page.goto(`${base}/read/${book.id}?chapter=epub/text/chapter-1.xhtml`)
  await page.getByText(/Page \d+ of \d+/).waitFor({ timeout: 30_000 })
  await page.waitForFunction(() => [...document.querySelectorAll('iframe')].some((f) => f.contentDocument?.querySelector('p')))
  await settle()
  for (let i = 0; i < 3; i++) await page.keyboard.press('ArrowRight')
  await settle()
  const start = await savedPosition(book.id)
  const anchor = start?.locator?.text?.highlight
  assert.ok(anchor && await isVisible(anchor), 'the saved place marks the passage on the page')
  for (let round = 1; round <= rounds; round++) {
    for (const [name, turn] of turns) {
      await turn()
      await settle()
      assert.ok(await isVisible(anchor), `EPUB round ${round}, ${name}: lost "${anchor.slice(0, 40)}"`)
    }
  }
  const end = await savedPosition(book.id)
  assert.deepEqual(end.locator, start.locator, 'the saved place did not move')
  ok(`EPUB: on "${anchor.slice(0, 40)}…" after ${rounds} rounds`)
}

// PDF, comic and fixed-layout EPUB: the same page.
for (const [kind, q, forward] of [['PDF', 'A Small Field Guide', 5], ['comic', 'The First One', 3], ['fixed-layout EPUB', 'A Fox in the Grass', 3]]) {
  const book = await find(q)
  assert.ok(book, `${kind}: ${q} is in the sample library`)
  await page.setViewportSize(landscape)
  await page.goto(`${base}/read/${book.id}`)
  await page.getByText(/Page \d+ of \d+/).first().waitFor({ timeout: 30_000 })
  await settle()
  for (let i = 0; i < forward; i++) {
    await page.keyboard.press('ArrowRight')
    await page.waitForTimeout(300)
  }
  await settle()
  const start = await pageLabel()
  assert.notEqual(start.match(/\d+/)[0], '1', `${kind}: turned past the first page`)
  for (let round = 1; round <= rounds; round++) {
    for (const [name, turn] of turns) {
      await turn()
      await settle()
      assert.equal(await pageLabel(), start, `${kind} round ${round}, ${name}`)
    }
  }
  ok(`${kind}: on ${start} after ${rounds} rounds`)
}

assert.deepEqual(errors, [], 'no page errors')
await browser.close()
