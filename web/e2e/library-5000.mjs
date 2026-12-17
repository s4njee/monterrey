// backlog-v1.md L7.8, "A library of ordinary size", in the web client: how long
// the library takes to show its first books, and whether scrolling through
// the next pages stalls (main-thread tasks over 100 ms), on a server with
// thousands of books. Prints the numbers for the backlog.
//
//   node e2e/library-5000.mjs http://localhost:18090 [pages]
import assert from 'node:assert/strict'
import { chromium } from 'playwright-core'

const base = process.argv[2] ?? 'http://localhost:18090'
const pages = Number(process.argv[3] ?? 10)
const password = 'library size password'
const browser = await chromium.launch({ executablePath: process.env.CHROME ?? '/usr/bin/google-chrome-stable' })
const ctx = await browser.newContext({ viewport: { width: 1440, height: 900 } })
const page = await ctx.newPage()

let res = await ctx.request.post(base + '/api/setup', { data: { username: 'ada', password, client: 'web' } })
if (res.status() === 409) res = await ctx.request.post(base + '/api/auth/login', { data: { username: 'ada', password, client: 'web' } })
assert.ok(res.ok(), await res.text())
const total = (await (await ctx.request.get(base + '/api/books?limit=1')).json()).total

await page.addInitScript(() => {
  globalThis.__longTasks = []
  new PerformanceObserver((list) => {
    for (const e of list.getEntries()) globalThis.__longTasks.push(Math.round(e.duration))
  }).observe({ type: 'longtask', buffered: true })
})
const opened = Date.now()
await page.goto(base + '/')
await page.waitForFunction(() => document.querySelectorAll('main ul li').length >= 12, null, { timeout: 30_000 })
const firstBooks = Date.now() - opened
const shown = await page.evaluate(() => document.querySelectorAll('main ul li').length)
console.log(`library of ${total}: first ${shown} books on screen in ${firstBooks} ms`)
await page.evaluate(() => { globalThis.__longTasks = [] })

const loads = []
for (let i = 0; i < pages; i++) {
  const more = page.getByRole('button', { name: 'Load more books' })
  if (!(await more.count())) break
  const before = await page.evaluate(() => document.querySelectorAll('main ul li').length)
  await more.scrollIntoViewIfNeeded()
  const t = Date.now()
  await more.click()
  await page.waitForFunction((n) => document.querySelectorAll('main ul li').length > n, before, { timeout: 30_000 })
  loads.push(Date.now() - t)
  for (let s = 0; s < 6; s++) {
    await page.mouse.wheel(0, 600)
    await page.waitForTimeout(80)
  }
}
const longTasks = await page.evaluate(() => globalThis.__longTasks)
const stalls = longTasks.filter((d) => d > 100)
const listed = await page.evaluate(() => document.querySelectorAll('main ul li').length)
loads.sort((a, b) => a - b)
console.log(`load more ×${loads.length} to ${listed} books: median ${loads[loads.length >> 1]} ms, slowest ${loads.at(-1)} ms`)
console.log(`scrolling: ${longTasks.length} tasks over 50 ms, ${stalls.length} over 100 ms${stalls.length ? ` (${stalls.join(', ')} ms)` : ''}`)
await browser.close()
assert.ok(firstBooks < 2000, `the library took ${firstBooks} ms to show its first books (target < 2 s)`)
