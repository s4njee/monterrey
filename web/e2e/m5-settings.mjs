// M5 reading settings in the web reader, against a disposable server with the sample library.
//
//   node e2e/m5-settings.mjs http://localhost:18090 ../docs/m5/out
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://localhost:18090'
const out = process.argv[3]
if (out) mkdirSync(out, { recursive: true })
const password = 'settings sheet password'
const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } })
const page = await ctx.newPage()
const errors = []
page.on('pageerror', (e) => errors.push(e.message))
const ok = (msg) => console.log('ok  ', msg)
const shot = async (name) => { if (out) await page.screenshot({ path: join(out, name + '.png') }) }

// First-run setup (or sign in if this server was set up already).
let res = await ctx.request.post(base + '/api/setup', { data: { username: 'ada', password, client: 'web' } })
if (res.status() === 409) res = await ctx.request.post(base + '/api/auth/login', { data: { username: 'ada', password, client: 'web' } })
assert.ok(res.ok(), await res.text())
// Start from the defaults (an earlier run on this server may have changed them).
const reset = await ctx.request.put(base + '/api/me/settings', {
  headers: { 'X-Monterrey-CSRF': '1' }, data: { settings: {}, version: 2, updatedAt: Date.now() },
})
assert.equal(reset.status(), 200, await reset.text())
const books = await (await ctx.request.get(base + '/api/books?q=middlemarch')).json()
const id = books.items[0].id

// Body style of the visible EPUB frame.
const pageStyle = () => page.evaluate(() => {
  const frame = [...document.querySelectorAll('iframe')].find((f) => f.style.visibility !== 'hidden' && f.contentDocument?.body)
  const doc = frame?.contentDocument
  if (!doc) return null
  const html = getComputedStyle(doc.documentElement)
  const p = doc.querySelector('p')
  return { bg: html.backgroundColor, font: p ? getComputedStyle(p).fontFamily : '', align: p ? getComputedStyle(p).textAlign : '' }
})

await page.goto(`${base}/read/${id}?chapter=epub/text/chapter-1.xhtml`)
await page.getByText(/Page \d+ of \d+/).waitFor({ timeout: 30_000 })
await page.waitForFunction(() => [...document.querySelectorAll('iframe')].some((f) => f.contentDocument?.querySelector('p')))
const before = await pageStyle()
assert.match(before.font, /Literata/)
ok(`default page: ${before.bg}, ${before.font.split(',')[0]}`)

await page.getByRole('button', { name: 'Reading settings' }).click()
await page.getByRole('radio', { name: /Sepia/ }).click()
// Keyboard, as a user would (fill() bypasses React's change tracking): 12 × 0.05.
const warmth = page.getByRole('slider', { name: /Warmth/ })
await warmth.focus()
for (let i = 0; i < 12; i++) await page.keyboard.press('ArrowRight')
assert.equal(await warmth.inputValue(), '0.6')
await page.getByRole('radiogroup', { name: 'Font' }).getByRole('radio', { name: 'Atkinson Hyperlegible' }).click()
await page.getByRole('radio', { name: 'Scroll' }).click()

await page.waitForFunction(() => {
  const frame = [...document.querySelectorAll('iframe')].find((f) => f.style.visibility !== 'hidden' && f.contentDocument?.querySelector('p'))
  return frame && getComputedStyle(frame.contentDocument.querySelector('p')).fontFamily.includes('Atkinson')
}, null, { timeout: 15_000 })
const after = await pageStyle()
assert.equal(after.bg, 'rgb(230, 210, 174)', 'sepia page')
assert.match(after.font, /Atkinson Hyperlegible Next/)
ok(`sepia + Atkinson applied: ${after.bg}, ${after.font.split(',')[0]}`)
await page.waitForTimeout(800)
await shot('web-settings-panel')
const wash = await page.evaluate(() => {
  const el = document.querySelector('[data-warmth]')
  return el ? getComputedStyle(el).backgroundColor : ''
})
assert.match(wash, /rgba\(224, 138, 58, 0\.14/)
ok(`warmth wash ${wash}`)
const chromeBg = await page.evaluate(() => getComputedStyle(document.querySelector('main')).backgroundColor)
assert.equal(chromeBg, 'rgb(230, 210, 174)', 'reader chrome follows the page palette')
ok('reader chrome uses the sepia palette')

// Stored on the server for other devices.
await page.waitForTimeout(500)
const saved = await (await ctx.request.get(base + '/api/me/settings')).json()
assert.deepEqual(
  [saved.settings.pageTheme, saved.settings.warmth, saved.settings.font, saved.settings.layout],
  ['sepia', 0.6, 'atkinson', 'scroll'],
)
assert.ok(saved.updatedAt > 0)
ok('server has the settings')

// A separate signed-in profile shares the same reading settings contract.
// Desktop-only typography cannot be saved into it, even with a newer timestamp.
const device = await browser.newContext()
const signedIn = await device.request.post(base + '/api/auth/login', { data: { username: 'ada', password, client: 'web' } })
assert.ok(signedIn.ok(), await signedIn.text())
const unsupported = await device.request.put(base + '/api/me/settings', {
  headers: { 'X-Monterrey-CSRF': '1' },
  data: { settings: { ...saved.settings, size: 64, letter: 0.12 }, version: 2, updatedAt: saved.updatedAt + 1 },
})
assert.equal(unsupported.status(), 400, await unsupported.text())
assert.deepEqual(await (await device.request.get(base + '/api/me/settings')).json(), saved)
ok('desktop-only typography cannot overwrite shared choices')

// A newer shared change from the second profile arrives on focus.
const other = await device.request.put(base + '/api/me/settings', {
  headers: { 'X-Monterrey-CSRF': '1' },
  data: { settings: { ...saved.settings, pageTheme: 'dusk', font: 'newsreader' }, version: 2, updatedAt: saved.updatedAt + 2 },
})
assert.equal(other.status(), 200)
await device.close()
await page.keyboard.press('Escape')
await page.evaluate(() => window.dispatchEvent(new Event('focus')))
await page.waitForFunction(() => getComputedStyle(document.querySelector('main')).backgroundColor === 'rgb(74, 58, 48)', null, { timeout: 10_000 })
ok('dusk from another device applied on focus')
await shot('web-dusk-newsreader')

// Survives a reload.
await page.reload()
await page.getByText(/Page \d+ of \d+/).waitFor({ timeout: 30_000 })
await page.getByRole('button', { name: 'Reading settings' }).click()
assert.equal(await page.getByRole('radio', { name: /Dusk/ }).getAttribute('aria-checked'), 'true')
ok('settings persist across reloads')

// In-book search: results list, then jump to a later match.
await page.keyboard.press('Escape')
await page.getByRole('button', { name: 'Search', exact: true }).click()
await page.getByRole('searchbox', { name: 'Search in book' }).fill('Casaubon')
await page.getByRole('status').filter({ hasText: /matches/ }).waitFor()
const count = await page.getByRole('status').filter({ hasText: /matches/ }).textContent()
const results = page.locator('ol li button')
assert.ok(await results.count() > 10, count)
const meta = await results.nth(40).locator('span').first().textContent()
const target = Number(/Page (\d+)/.exec(meta)[1])
await shot('web-search')
await results.nth(40).click()
await page.waitForFunction((t) => {
  const m = /Page (\d+) of/.exec(document.querySelector('footer')?.textContent ?? '')
  return m && Math.abs(Number(m[1]) - t) <= 1
}, target, { timeout: 15_000 })
ok(`search: ${count.trim()}; jumped to page ~${target}`)

assert.deepEqual(errors, [])
await browser.close()
console.log('M5 settings checks passed')
