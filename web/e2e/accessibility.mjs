// Every page, the readers and their panels against WCAG 2.2 AA with axe, and by keyboard alone (B15.3).
// Requires a disposable Monterrey server whose library is make_fixtures.py's.
//   node e2e/accessibility.mjs http://127.0.0.1:18084 [pages|readers]
// READING_TOOLS_USER and READING_TOOLS_PASSWORD sign in. CHROME names a browser.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://127.0.0.1:18084'
const axe = readFileSync(createRequire(import.meta.url).resolve('axe-core/axe.min.js'), 'utf8')
const levels = ['wcag2a', 'wcag2aa', 'wcag21a', 'wcag21aa', 'wcag22aa']
const problems = []
const browser = await chromium.launch(process.env.CHROME ? { executablePath: process.env.CHROME } : {})
const csrf = { 'X-Monterrey-CSRF': '1' }

const signedOut = await browser.newContext({ reducedMotion: 'reduce' })
const auth = await signedOut.newPage()
await auth.goto(base)
await auth.getByLabel('Username').waitFor()
await check(auth, 'sign in')
await signedOut.close()

const context = await browser.newContext({ viewport: { width: 1280, height: 860 }, reducedMotion: 'reduce' })
const signedIn = await context.request.post(`${base}/api/auth/login`, { headers: csrf, data: {
  username: process.env.READING_TOOLS_USER ?? 'ada', password: process.env.READING_TOOLS_PASSWORD ?? 'a disposable password' } })
assert.equal(signedIn.status(), 200)
const { items } = await (await context.request.get(`${base}/api/books?limit=200`)).json()
const books = Object.fromEntries(items.map((book) => [book.title, book.id]))
// Covers from other sites would make this depend on them.
await context.route((url) => url.origin !== new URL(base).origin && url.protocol.startsWith('http'), (route) => route.abort())
const page = await context.newPage()
page.setDefaultTimeout(15_000)
// Manga asks other sites, and the server gives slow ones up to 30 seconds in all.
const slowSites = { timeout: 60_000 }

/** axe on what's shown. A book's own text is its publisher's, so the frames it's in are left out. */
async function check(target, name) {
  if (!await target.evaluate(() => 'axe' in window)) await target.evaluate(axe)
  const { violations } = await target.evaluate((tags) => window.axe.run(
    { exclude: [['[data-reader-surface] iframe']] }, { runOnly: tags, resultTypes: ['violations'],
      // A drawn cover has the author on it, but the title is what the link is called.
      rules: { 'label-content-name-mismatch': { enabled: false } } }), levels)
  for (const { id, help, nodes } of violations) {
    problems.push(`${name}: ${id}, ${help}\n${nodes.slice(0, 4).map((n) => `    ${n.target.join(' ')}  ${n.any[0]?.message ?? ''}`).join('\n')}`)
  }
  console.log(violations.length ? 'FAIL' : 'ok  ', name)
}

/** Nothing is cut off at the side: what sticks out, if anything does. */
async function fits(what, name) {
  const wide = await what.evaluate((el) => {
    if (el.scrollWidth <= el.clientWidth + 1) return ''
    const edge = el.getBoundingClientRect().left + el.clientLeft + el.clientWidth
    const out = [...el.querySelectorAll('*')].filter((node) => node.getBoundingClientRect().right > edge + 1)
    return out.slice(0, 3).map((node) => `${node.tagName.toLowerCase()}.${node.className?.baseVal ?? node.className} "${node.textContent.trim().slice(0, 30)}"`).join(', ') || 'something'
  })
  if (wide) problems.push(`${name}: sticks out at the side: ${wide}`)
}

/**
 * Tabs through a page: every stop has to show where the focus is and be on the screen, and the way round
 * has to come back to the start.
 */
async function walk(name, most = 400) {
  await page.evaluate(() => { document.activeElement?.blur?.(); window.__seen = new Set() })
  let stops = 0, edges = 0
  for (; stops < most; stops++) {
    await page.keyboard.press('Tab')
    const at = await page.evaluate(() => {
      const el = document.activeElement
      if (!el || el === document.body) return { edge: true }
      const what = `${el.tagName.toLowerCase()} "${(el.getAttribute('aria-label') ?? el.labels?.[0]?.textContent ?? el.textContent ?? '').trim().slice(0, 40)}"`
      if (el.tagName === 'IFRAME') return { what } // The links in a book's page are stops of their own.
      if (window.__seen.has(el)) return { end: true }
      window.__seen.add(el)
      // The ring can be on the thing itself or on what it's in, as on a cover's link.
      const ringed = (node) => { const s = getComputedStyle(node); return s.outlineStyle !== 'none' && parseFloat(s.outlineWidth) > 0 || s.boxShadow !== 'none' }
      let shown = false
      for (let node = el, i = 0; node && i < 3; node = node.parentElement, i++) shown ||= ringed(node)
      shown ||= [...el.parentElement?.children ?? []].some(ringed)
      const box = el.getBoundingClientRect()
      const on = box.width > 0 && box.height > 0 && box.bottom > 0 && box.top < innerHeight && box.right > 0 && box.left < innerWidth
      const top = on && document.elementFromPoint(Math.min(innerWidth - 1, Math.max(0, box.x + box.width / 2)), Math.min(innerHeight - 1, Math.max(0, box.y + box.height / 2)))
      return { what, shown, on, under: top ? `${top.tagName} ${top.className}` : '', covered: on && !!top && !el.contains(top) && !top.contains(el) && !el.closest('label')?.contains(top) }
    })
    // Between the page's end and its start is the browser itself, once each way round.
    if (at.end || (at.edge && ++edges > 2)) break
    if (at.edge) { stops--; continue }
    if (at.shown === false) problems.push(`${name}: no focus ring on ${at.what}`)
    if (at.on === false) problems.push(`${name}: focus is off the screen on ${at.what}`)
    if (at.covered) problems.push(`${name}: ${at.under} covers ${at.what}`)
  }
  if (stops >= most) problems.push(`${name}: the focus never comes round`)
  console.log('tab ', name, stops)
}

const pages = {
  library: '/', book: `/books/${books['Sample Series #2']}`, browse: '/browse', lists: '/lists', statistics: '/stats',
  notes: '/notes', words: '/words', manga: '/manga', catalogs: '/catalogs', admin: '/admin', tasks: '/admin/tasks',
}
const only = process.argv[3]
assert.ok([undefined, 'pages', 'readers'].includes(only), 'the last word is pages or readers')
if (only !== 'readers') for (const scheme of ['light', 'dark']) {
  await page.emulateMedia({ colorScheme: scheme, reducedMotion: 'reduce' })
  for (const [name, path] of Object.entries(pages)) {
    await page.goto(base + path)
    await page.locator('h1').first().waitFor()
    await page.waitForLoadState('networkidle', slowSites)
    await check(page, `${name}, ${scheme}`)
    if (scheme === 'light') await walk(name)
  }
}
/** Opens a panel from the keyboard, checks it, and closes it again. */
async function panelOf(name, opener, closer) {
  await opener.focus()
  await page.keyboard.press('Enter')
  const panel = page.locator('dialog[open]')
  if (!closer) await panel.waitFor()
  await page.waitForTimeout(300)
  await check(page, name)
  if (!closer) {
    await walk(name)
    await fits(panel, name)
    await panel.locator('button').first().focus()
    await page.keyboard.press('Escape')
    await panel.waitFor({ state: 'detached' })
  } else await page.keyboard.press('Enter')
  if (!await opener.evaluate((el) => el === document.activeElement)) problems.push(`${name}: closing it loses the focus`)
}
if (only !== 'readers') {
  await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
  await page.goto(base)
  await panelOf('filters', page.getByRole('button', { name: /^Filters/ }), true)
  await page.goto(base + pages.book)
  await page.getByLabel('Book actions').waitFor()
  for (const more of await page.locator('summary').all()) { await more.focus(); await page.keyboard.press('Enter') }
  await check(page, 'book, with its menus open')
  await walk('book, with its menus open')
  for (const panel of ['Edit details…', 'Add to a reading list…']) await panelOf(panel, page.getByRole('button', { name: panel }))
  // The size of a phone, and of a window at 400% zoom (WCAG 1.4.10).
  await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
  await page.setViewportSize({ width: 320, height: 640 })
  for (const [name, path] of Object.entries(pages)) {
    await page.goto(base + path)
    await page.locator('h1').first().waitFor()
    await page.waitForLoadState('networkidle', slowSites)
    await fits(page.locator('html'), `${name}, 320 pixels wide`)
  }
  await page.setViewportSize({ width: 1280, height: 860 })
}
await page.emulateMedia({ colorScheme: 'light', reducedMotion: 'reduce' })
/** Opens a reader and checks it, the panels its buttons open, and the way round by keyboard. */
async function reader(name, title, buttons) {
  await page.goto(`${base}/read/${books[title]}?restart=1`)
  await page.getByRole('button', { name: /^Go to page/ }).waitFor()
  await page.waitForTimeout(500)
  await check(page, name)
  await walk(name)
  // A page turn is said once, in words, wherever the focus is.
  await page.evaluate(() => document.activeElement?.blur?.())
  const before = await page.locator('[data-page-announcement]').textContent()
  await page.keyboard.press('PageDown')
  await page.waitForFunction((was) => {
    const said = document.querySelector('[data-page-announcement]')?.textContent
    return said !== was && /^Page \d/.test(said)
  }, before, { timeout: 5000 }).catch(() => problems.push(`${name}: the page turn isn't announced`))
  for (const button of buttons) {
    const opener = page.getByRole('button', { name: button, exact: true })
    await opener.focus()
    await page.keyboard.press('Enter')
    const panel = page.locator('dialog[open], #reading-settings').last()
    await panel.waitFor().catch(() => problems.push(`${name}: Enter on ${button} opens nothing`))
    await page.waitForTimeout(300)
    await check(page, `${name}, ${button}`)
    await fits(panel, `${name}, ${button}`)
    await walk(`${name}, ${button}`)
    await panel.locator('button').first().focus()
    await page.keyboard.press('Escape')
    await panel.waitFor({ state: 'detached' }).catch(() => problems.push(`${name}: Escape doesn't close ${button}`))
    if (!await opener.evaluate((el) => el === document.activeElement)) problems.push(`${name}: closing ${button} loses the focus`)
  }
}
if (only !== 'pages') {
  await reader('EPUB', 'Notes and Links', ['Contents', 'Notes', 'Search', 'Bookmarks', 'Reading settings', 'Select passage'])
  // The controls take the page's colours, so they're read on each.
  for (const colour of ['Sepia', 'Dusk', 'Night']) {
    await page.getByRole('button', { name: 'Reading settings' }).click()
    await page.getByRole('radio', { name: colour, exact: true }).click()
    await page.waitForTimeout(500)
    await check(page, `EPUB, Reading settings on ${colour}`)
    await page.locator('#reading-settings').getByRole('button', { name: 'Done' }).click()
  }
  await page.getByRole('button', { name: 'Reading settings' }).click()
  await page.getByRole('radio', { name: 'Auto', exact: true }).click()
  await page.locator('#reading-settings').getByRole('button', { name: 'Done' }).click()
  await reader('PDF', 'A Small Field Guide', ['Contents', 'Notes', 'Search', 'Page text', 'Bookmarks', 'Reading settings'])
  await reader('comic', 'Sample Series #2', ['Thumbnails', 'Bookmarks', 'Reading settings'])
  await page.setViewportSize({ width: 390, height: 844 })
  await page.evaluate(() => localStorage.setItem('monterrey.reading-aids', '{"ruler":3,"scroll":true}'))
  await reader('EPUB on a phone', 'Notes and Links', ['Contents', 'Reading settings'])
  // A strip that scrolls by itself has its bar on the page (B3.11).
  await reader('comic on a phone', 'Sample Series #2', [])
  await page.getByRole('button', { name: 'Reading settings' }).click()
  await page.locator('select:has(option[value="scroll"])').selectOption('scroll')
  await page.keyboard.press('Escape')
  await page.getByRole('group', { name: 'Automatic scrolling' }).waitFor()
  await check(page, 'comic, automatic scrolling')
  await walk('comic, automatic scrolling')
}
await browser.close()
if (problems.length) {
  console.error(`\n${problems.length} problems\n${problems.join('\n')}`)
  process.exit(1)
}
