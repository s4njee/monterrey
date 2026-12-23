// Reading without the server (B12.1), against a disposable server with an EPUB, a PDF and a comic:
//
//   node e2e/offline.mjs http://localhost:8099 <user> <password> [screenshot-dir]
//
// The browser reaches it through a proxy in this script, which can go away and come back.
import assert from 'node:assert/strict'
import { mkdirSync } from 'node:fs'
import http from 'node:http'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const [target, username, password, out] = process.argv.slice(2)
if (out) mkdirSync(out, { recursive: true })
const ok = (what) => console.log('ok  ', what)

let away = false
const proxy = http.createServer((req, res) => {
  if (away) return req.socket.destroy()
  const to = http.request(target + req.url, { method: req.method, headers: req.headers }, (from) => {
    res.writeHead(from.statusCode, from.headers)
    from.pipe(res)
  })
  to.on('error', () => res.destroy())
  req.pipe(to)
})
await new Promise((resolve) => proxy.listen(0, '127.0.0.1', resolve))
const base = `http://127.0.0.1:${proxy.address().port}`

const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } })
const page = await ctx.newPage()
const errors = []
page.on('pageerror', (e) => errors.push(e.message))
const shot = async (name) => { if (out) await page.screenshot({ path: join(out, `offline-${name}.png`), fullPage: true }) }
/** The server's own answer, whatever the browser can reach. */
const direct = await browser.newContext()
const server = async (path) => (await direct.request.get(target + path)).json()
const until = async (what, check) => {
  for (let i = 0; i < 100; i++) {
    const found = await check()
    if (found) return found
    await page.waitForTimeout(200)
  }
  throw new Error(`Never: ${what}`)
}

try {
  const credentials = { data: { username, password, client: 'web' } }
  assert.ok((await ctx.request.post(base + '/api/auth/login', credentials)).ok())
  assert.ok((await direct.request.post(target + '/api/auth/login', credentials)).ok())
  const { items } = await server('/api/books')
  const books = ['epub', 'pdf', 'cbz'].map((format) => items.find((b) => b.format === format))
  assert.ok(books.every(Boolean), 'an EPUB, a PDF and a CBZ')

  await page.goto(base)
  const cdp = await ctx.newCDPSession(page)
  const { errors: refused } = await cdp.send('Page.getAppManifest')
  assert.deepEqual(refused, [])
  const { installabilityErrors } = await cdp.send('Page.getInstallabilityErrors')
  assert.deepEqual(installabilityErrors.filter((e) => e.errorId !== 'in-incognito'), [])
  ok('it can be installed')
  assert.equal(await page.evaluate(() => navigator.serviceWorker.getRegistrations().then((r) => r.length)), 0)
  ok('nothing runs in a browser that keeps no books')

  for (const book of books) {
    await page.goto(`${base}/books/${book.id}`)
    await page.getByRole('button', { name: 'Keep for offline' }).click()
    await page.getByRole('button', { name: 'Remove offline copy' }).waitFor({ timeout: 60_000 })
    ok(`kept: ${book.title}`)
  }
  await page.goto(base + '/offline')
  await page.getByText('3 books,').waitFor()
  await shot('list')

  away = true
  proxy.closeAllConnections()
  await page.goto(base)
  await page.getByText('The server can’t be reached').waitFor()
  assert.equal(await page.getByRole('row').count(), 4)
  await shot('away')
  ok('Cafe opens without the server, with the kept books')

  const [epub, pdf, comic] = books
  await page.goto(`${base}/books/${epub.id}`)
  await page.getByRole('heading', { name: epub.title }).waitFor()
  await page.goto(`${base}/read/${epub.id}`)
  const text = page.frameLocator('iframe:not([aria-hidden=true])').first().locator('body')
  await until('the EPUB’s text', async () => (await text.innerText().catch(() => '')).trim().length > 20)
  await page.keyboard.press('ArrowRight')
  await page.keyboard.press('ArrowRight')
  await page.waitForTimeout(1500)
  await shot('epub')
  const place = await until('the place to be saved here', () => page.evaluate(() =>
    Object.entries(localStorage).filter(([k]) => k.startsWith('monterrey.unsent')).map(([, v]) => JSON.parse(v))[0]))
  ok(`the EPUB opens, and ${Object.keys(place).length} changes wait`)

  await page.goto(`${base}/read/${pdf.id}`)
  await until('the PDF’s page', () => page.evaluate(() => [...document.querySelectorAll('canvas')].some((c) => {
    if (!c.width) return false
    const data = c.getContext('2d').getImageData(0, 0, c.width, c.height).data
    for (let i = 0; i < data.length; i += 4) if (data[i + 2] < 100 && data[i + 3]) return true
    return false
  })))
  await shot('pdf')
  ok('the PDF opens')
  await page.goto(`${base}/read/${comic.id}`)
  await until('the comic’s page', () => page.evaluate(() => [...document.querySelectorAll('img[data-comic-original]')].some((i) => i.naturalWidth > 0)))
  await shot('comic')
  ok('the comic opens')
  await page.getByRole('button', { name: 'Bookmarks', exact: true }).click()
  await page.getByRole('button', { name: /^(Add bookmark|Bookmark this page)/ }).click()
  await until('the bookmark to wait', () => page.evaluate(() => JSON.stringify({ ...localStorage }).includes('/marks/')))
  assert.equal((await server(`/api/books/${comic.id}/marks`)).length, 0)
  await page.reload()
  await page.getByRole('button', { name: 'Bookmarks', exact: true }).click()
  await page.getByRole('list', { name: 'Bookmarks' }).getByRole('listitem').waitFor()
  ok('a bookmark made without the server waits, and shows after a reload')
  assert.equal((await server(`/api/books/${epub.id}/progress`)).locator ?? null, null)

  away = false
  await page.goto(base)
  await page.getByRole('link', { name: 'Offline' }).waitFor()
  await until('the changes to reach the server', async () =>
    (await server(`/api/books/${comic.id}/marks`)).length === 1 && (await server(`/api/books/${epub.id}/progress`)).locator)
  const sent = (await server(`/api/books/${epub.id}/progress`)).progressUpdatedAt
  const waited = Object.entries(place).find(([path]) => path.endsWith(`${epub.id}/progress`))[1]
  assert.ok(sent >= waited.body.updatedAt)
  assert.equal(await page.evaluate(() => Object.keys(localStorage).filter((k) => k.startsWith('monterrey.unsent')).length), 0)
  ok('places and marks arrive, with the time they were made')

  const change = async (method, path, data) => assert.ok((await ctx.request.fetch(`${base}/api/me/private${path}`,
    { method, data, headers: { 'X-Monterrey-CSRF': '1' } })).ok())
  await change('PUT', '', { new: '2468' })
  await change('PATCH', '', { private: true, books: [epub.id] })
  await page.goto(base + '/offline')
  const listed = page.getByRole('link', { name: epub.title, exact: true })
  await listed.waitFor()
  await until('the kept copy to be marked', () => page.evaluate(() => localStorage.getItem('monterrey.offline').includes('"private":true')))
  await change('POST', '/lock')
  await page.reload()
  await page.getByText('Private books kept here').waitFor()
  await page.getByRole('link', { name: comic.title, exact: true }).waitFor()
  assert.equal(await listed.count(), 0)
  await shot('private')
  away = true
  await page.reload()
  await page.getByText('That needs the server').waitFor()
  assert.equal(await listed.count(), 0)
  away = false
  await change('POST', '/off', { pin: '2468' })
  ok('a private book is listed only while it is unlocked')

  await page.goto(base + '/offline')
  await listed.waitFor()
  for (const book of books) await page.getByRole('button', { name: `Remove ${book.title}` }).click()
  await page.getByText('No books are kept').waitFor()
  await until('everything to be removed', () => page.evaluate(async () =>
    (await caches.keys()).length + (await navigator.serviceWorker.getRegistrations()).length === 0))
  ok('removing the last book leaves nothing behind')

  await page.goto(`${base}/books/${epub.id}`)
  await page.getByRole('button', { name: 'Keep for offline' }).click()
  await page.getByRole('button', { name: 'Remove offline copy' }).waitFor({ timeout: 60_000 })
  await page.goto(base)
  page.once('dialog', (dialog) => dialog.accept())
  await page.getByRole('button', { name: 'Sign out' }).click()
  await page.getByRole('button', { name: 'Sign in' }).waitFor()
  assert.equal(await page.evaluate(async () => (await caches.keys()).length + Object.keys(localStorage)
    .filter((key) => key === 'monterrey.offline' || key.startsWith('monterrey.unsent')).length), 0)
  ok('signing out takes the books away')
  assert.deepEqual(errors, [])
  console.log('OFFLINE_PASS')
} catch (error) {
  await shot('failed')
  console.log(errors)
  throw error
} finally {
  await browser.close()
  proxy.closeAllConnections()
  proxy.close()
}
