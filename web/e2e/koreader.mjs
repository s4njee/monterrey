// KOReader's progress sync (B12.2), against a disposable server that has the EPUB:
//
//   node e2e/koreader.mjs http://localhost:8099 <user> <password> <book.epub> [screenshot-dir]
//
// It makes a KOReader password on the Account page, sends a place as KOReader does, and
// opens it from the book's page.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { mkdirSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { chromium } from 'playwright-core'

const [base, username, password, file, out] = process.argv.slice(2)
if (out) mkdirSync(out, { recursive: true })
const md5 = (data) => createHash('md5').update(data).digest('hex')
const book = readFileSync(file)
const blocks = [0, ...Array.from({ length: 11 }, (_, i) => 1024 * 4 ** i)].filter((at) => at < book.length)
const document = md5(Buffer.concat(blocks.map((at) => book.subarray(at, at + 1024))))

const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
const ctx = await browser.newContext({ viewport: { width: 1280, height: 900 } })
const page = await ctx.newPage()
const errors = []
page.on('pageerror', (e) => errors.push(e.message))
const shot = async (name) => { if (out) await page.screenshot({ path: join(out, name + '.png'), fullPage: true }) }

try {
  const login = await ctx.request.post(base + '/api/auth/login', { data: { username, password, client: 'web' } })
  assert.ok(login.ok(), await login.text())
  await page.goto(base + '/admin')
  await page.getByRole('button', { name: /Make a (KOReader|new) password/ }).click()
  const secret = await page.getByLabel(/Type this password in KOReader/).inputValue()
  await shot('account')

  const kosync = (method, path, data, key = md5(secret)) => ctx.request.fetch(base + '/kosync' + path, {
    method, data, headers: { 'x-auth-user': username, 'x-auth-key': key, accept: 'application/vnd.koreader.v1+json' },
  })
  assert.equal((await kosync('GET', '/users/auth')).status(), 200)
  assert.equal((await kosync('GET', '/users/auth', undefined, md5(password))).status(), 401, 'the Cafe password')
  const place = { document, progress: '/body/DocFragment[3]/body/p[1]/text().0', percentage: 0.7, device: 'Kobo Libra', device_id: 'E2E' }
  assert.equal((await kosync('PUT', '/syncs/progress', place)).status(), 200)
  assert.equal((await (await kosync('GET', `/syncs/progress/${document}`)).json()).progress, place.progress)

  const { items: books } = await (await ctx.request.get(base + '/api/books')).json()
  let id
  for (const b of books) {
    const found = await (await ctx.request.get(`${base}/api/books/${b.id}/koreader`)).json()
    if (found.place) id = b.id
  }
  assert.ok(id, 'the book is matched by its file')
  const before = await (await ctx.request.get(`${base}/api/books/${id}/progress`)).text()
  await page.goto(`${base}/books/${id}`)
  const offer = page.getByRole('region', { name: 'KOReader' })
  await offer.getByText('KOReader: 70% on Kobo Libra').waitFor()
  await shot('book')
  assert.equal(await (await ctx.request.get(`${base}/api/books/${id}/progress`)).text(), before, 'nothing moves by itself')
  await offer.getByRole('link', { name: 'Use this place' }).click()
  await page.waitForURL(/\/read\//)
  let at
  for (let i = 0; i < 50; i++) {
    at = (await (await ctx.request.get(`${base}/api/books/${id}/progress`)).json()).locator?.href
    if (at) break
    await page.waitForTimeout(200)
  }
  await shot('reader')
  console.log('opened at', at)
  assert.deepEqual(errors, [])
  console.log('KOREADER_PASS')
} finally {
  await browser.close()
}
