// Backlog group 1 (backlog.md R1, R2.1, R2.3, R3.3) in the web reader, against a
// disposable server with the sample library:
//   the settings sidebar beside the page, 11 text sizes, margins as line length,
//   keeping the reader's place through reflows, and Reset to defaults.
//
//   node e2e/reading-defaults.mjs http://localhost:18090 [screenshot-dir]
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://localhost:18090'
const out = process.argv[3]
if (out) mkdirSync(out, { recursive: true })
const password = 'settings sheet password'
const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 } })
const page = await ctx.newPage()
const errors = []
page.on('pageerror', (e) => errors.push(e.message))
const ok = (msg) => console.log('ok  ', msg)
const shot = async (name) => { if (out) await page.screenshot({ path: join(out, name + '.png') }) }

let res = await ctx.request.post(base + '/api/setup', { data: { username: 'ada', password, client: 'web' } })
if (res.status() === 409) res = await ctx.request.post(base + '/api/auth/login', { data: { username: 'ada', password, client: 'web' } })
assert.ok(res.ok(), await res.text())
const put = (settings) => ctx.request.put(base + '/api/me/settings', {
  headers: { 'X-Monterrey-CSRF': '1' }, data: { settings, version: 2, updatedAt: Date.now() },
})
assert.equal((await put({})).status(), 200)
const books = await (await ctx.request.get(base + '/api/books?q=middlemarch')).json()
const id = books.items[0].id

/** Runs fn(doc, win) in the visible EPUB frame. */
const inFrame = (fn, arg) => page.evaluate(([source, arg]) => {
  const frame = [...document.querySelectorAll('iframe')].find((f) => f.style.visibility !== 'hidden' && f.contentDocument?.querySelector('p'))
  if (!frame) return null
  return new Function('doc', 'win', 'arg', 'columns', `return (${source})(doc, win, arg, columns)`)(
    frame.contentDocument, frame.contentWindow, arg, Number(frame.closest('[data-columns]')?.dataset.columns) || 1,
  )
}, [fn.toString(), arg])

/** The exact locator the reader saved when the user last turned a page. */
const savedPosition = () => page.evaluate((book) => {
  const key = Object.keys(localStorage).find((name) => name.startsWith('monterrey.progress.') && name.endsWith('.' + book))
  return key ? JSON.parse(localStorage.getItem(key)) : null
}, id)

/** Whether a snippet of text is on the visible page. */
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

/** Median characters per line among the full lines visible on the page. */
const charsPerLine = () => inFrame((doc, win, _arg, columns) => {
  const lines = new Map()
  const range = doc.createRange()
  for (const p of doc.querySelectorAll('p')) {
    const box = p.getBoundingClientRect()
    if (box.right < 0 || box.left > win.innerWidth) continue
    const walker = doc.createTreeWalker(p, NodeFilter.SHOW_TEXT)
    for (let n = walker.nextNode(); n; n = walker.nextNode()) {
      for (let i = 0; i < n.textContent.length; i++) {
        range.setStart(n, i)
        range.setEnd(n, i + 1)
        const r = range.getClientRects()[0]
        if (!r || r.left < 0 || r.right > win.innerWidth || r.top < 0 || r.bottom > win.innerHeight) continue
        // Readium can put a two-page spread inside one iframe. Text from the
        // facing page may share a Y coordinate but is a different line.
        const column = Math.floor((r.left + r.right) * columns / (2 * win.innerWidth))
        const key = `${column}:${Math.round(r.top)}`
        lines.set(key, (lines.get(key) ?? 0) + 1)
      }
    }
  }
  const counts = [...lines.values()].sort((a, b) => a - b)
  return counts.length >= 5 ? counts[Math.floor(counts.length * 0.75)] : null // full lines, not paragraph ends
})

// ts-toolkit applies the text size as CSS zoom on the body: 16 px × 1.19 ≈ 19 px.

/** Waits for the reflow and the return to the anchor to settle. */
const settle = () => page.waitForTimeout(1500)

await page.goto(`${base}/read/${id}?chapter=epub/text/chapter-1.xhtml`)
await page.getByText(/Page \d+ of \d+/).waitFor({ timeout: 30_000 })
await page.waitForFunction(() => [...document.querySelectorAll('iframe')].some((f) => f.contentDocument?.querySelector('p')))
await settle()
// Read a couple of pages in, so the place is mid-chapter.
await page.keyboard.press('ArrowRight')
await page.keyboard.press('ArrowRight')
await settle()

// Defaults: 19 px text (step 5 of 11), normal margins ≈ 66 characters a line.
const size = await inFrame((doc) => parseFloat(getComputedStyle(doc.querySelector('p')).fontSize) * (parseFloat(getComputedStyle(doc.body).zoom) || 1))
assert.ok(Math.abs(size - 19) < 0.6, `default text ${size}px`)
const normal = await charsPerLine()
assert.ok(normal > 56 && normal < 76, `normal margins: ${normal} characters a line`)
ok(`defaults: ${size}px text, ${normal.toFixed(0)} characters a line`)

// The sidebar sits beside the page: the page narrows instead of being covered.
// The reading area (the EPUB container's parent) gets narrower; the text column
// itself only narrows if the line no longer fits.
const area = () => page.evaluate(() => document.querySelector('[data-columns]')?.parentElement?.getBoundingClientRect().width)
const before = await area()
const position = await savedPosition()
const anchor = position?.locator?.text?.highlight
assert.ok(anchor && await isVisible(anchor), 'the saved anchor marks the passage currently visible')
await page.getByRole('button', { name: 'Reading settings' }).click()
const sidebar = page.getByRole('complementary', { name: 'Reading settings' })
await sidebar.waitFor()
assert.equal(await page.locator('dialog[open]').count(), 0, 'not a modal dialog on a wide window')
await settle()
const after = await area()
const aside = await sidebar.boundingBox()
const content = await page.evaluate(() => document.querySelector('[data-columns]')?.getBoundingClientRect().right)
assert.ok(Math.abs(before - after - 340) < 2, `reading area narrowed from ${before} to ${after}`)
assert.ok(content <= aside.x + 1, 'the sidebar doesn’t cover the page')
assert.ok(await isVisible(anchor), `still on "${anchor}" after the sidebar opened`)
await shot('sidebar')
ok(`sidebar beside the page (reading area ${before}px → ${after}px), place kept`)

// Text size: 11 steps, and the place is kept through the reflow.
assert.equal(await sidebar.getByRole('group', { name: /Text size/ }).getAttribute('aria-label'), 'Text size, 5 of 11')
await sidebar.getByRole('button', { name: 'Larger text' }).click()
await sidebar.getByRole('button', { name: 'Larger text' }).click()
await settle()
const larger = await inFrame((doc) => parseFloat(getComputedStyle(doc.querySelector('p')).fontSize) * (parseFloat(getComputedStyle(doc.body).zoom) || 1))
assert.ok(Math.abs(larger - 23.5) < 0.6, `step 7 is 23.5 px, got ${larger}`)
assert.ok(await isVisible(anchor), `still on "${anchor}" after a larger size`)
ok(`text size 7 of 11 (${larger}px), place kept`)

// Margins are a line length.
await sidebar.getByRole('radio', { name: /Narrow/ }).click()
await settle()
const narrow = await charsPerLine()
await sidebar.getByRole('radio', { name: /Wide/ }).click()
await settle()
const wide = await charsPerLine()
assert.ok(narrow > wide + 12, `narrow ${narrow} vs wide ${wide}`)
assert.ok(Math.abs(narrow - 80) < 12 && Math.abs(wide - 55) < 9, `narrow ${narrow}, wide ${wide}`)
assert.ok(await isVisible(anchor), `still on "${anchor}" after margin changes`)
ok(`margins: narrow ${narrow.toFixed(0)}, wide ${wide.toFixed(0)} characters a line; place kept`)

// A different font, then closing the sidebar, both keep the place.
await sidebar.getByRole('radio', { name: 'Atkinson Hyperlegible' }).click()
await settle()
assert.ok(await isVisible(anchor), `still on "${anchor}" after a font change`)
await sidebar.getByRole('button', { name: 'Done' }).click()
await settle()
assert.equal(await sidebar.count(), 0)
assert.ok(await isVisible(anchor), `still on "${anchor}" after closing the sidebar`)
const afterReflows = await savedPosition()
assert.deepEqual(afterReflows.locator, position.locator, 'settings reflows did not move saved progress')
assert.equal(afterReflows.updatedAt, position.updatedAt, 'settings reflows did not rewrite saved progress')
ok('font change and closing the sidebar keep the place')

// Only the chosen values are stored; Reset clears them.
let saved = await (await ctx.request.get(base + '/api/me/settings')).json()
assert.deepEqual(saved.settings, { textSize: 6, margins: 'wide', font: 'atkinson' })
await page.keyboard.press('a')
await sidebar.waitFor()
await sidebar.getByRole('button', { name: 'Reset to defaults' }).click()
await settle()
assert.equal(await sidebar.getByRole('group', { name: /Text size/ }).getAttribute('aria-label'), 'Text size, 5 of 11')
assert.equal(await sidebar.getByRole('radio', { name: /Normal/ }).getAttribute('aria-checked'), 'true')
assert.equal(await sidebar.getByRole('button', { name: 'Reset to defaults' }).isDisabled(), true)
saved = await (await ctx.request.get(base + '/api/me/settings')).json()
assert.deepEqual(saved.settings, {})
await page.keyboard.press('Escape')
await sidebar.waitFor({ state: 'detached' })
ok('server stored only chosen values; Reset cleared them; Esc closes the sidebar')

// Narrow windows keep the bottom sheet.
await page.setViewportSize({ width: 800, height: 900 })
await page.getByRole('button', { name: 'Reading settings' }).click()
await page.locator('dialog[open]').getByText('Reading settings').waitFor()
assert.equal(await page.getByRole('complementary', { name: 'Reading settings' }).count(), 0)
await shot('narrow-sheet')
ok('narrow window: bottom sheet')

assert.deepEqual(errors, [])
await browser.close()
console.log('Reading defaults checks passed')
